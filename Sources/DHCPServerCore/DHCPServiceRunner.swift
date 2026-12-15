import Darwin
import Foundation
import DHCPToolShared

public protocol DHCPTransport: AnyObject {
    func open(interfaceId: String) throws
    func receive() async throws -> [UInt8]?
    func receiveDatagram() async throws -> (bytes: [UInt8], receivedAt: Date?)?
    func send(_ packet: [UInt8], to destination: IPv4Address) throws
    func close()
}

public extension DHCPTransport {
    func receiveDatagram() async throws -> (bytes: [UInt8], receivedAt: Date?)? {
        guard let bytes = try await receive() else { return nil }
        return (bytes, nil)
    }
}

public protocol DHCPInterfaceAddressConfiguring: Sendable {
    func ensureAddress(_ address: IPv4Address, subnetMask: IPv4Address, on interfaceId: String) throws
}

public struct NoopDHCPInterfaceAddressConfigurator: DHCPInterfaceAddressConfiguring {
    public init() {}
    public func ensureAddress(_ address: IPv4Address, subnetMask: IPv4Address, on interfaceId: String) throws {}
}

public final class DHCPInterfaceAddressConfigurator: DHCPInterfaceAddressConfiguring, @unchecked Sendable {
    public init() {}

    public func ensureAddress(_ address: IPv4Address, subnetMask: IPv4Address, on interfaceId: String) throws {
        guard !interfaceHasAddress(address, on: interfaceId) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        process.arguments = [
            interfaceId,
            "alias",
            address.description,
            subnetMask.description
        ]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DHCPInterfaceAddressConfiguratorError.ifconfigFailed(interfaceId, address.description)
        }
    }

    private func interfaceHasAddress(_ address: IPv4Address, on interfaceId: String) -> Bool {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else {
            return false
        }
        defer { freeifaddrs(interfaces) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let item = current.pointee
            guard String(cString: item.ifa_name) == interfaceId,
                  item.ifa_addr.pointee.sa_family == UInt8(AF_INET) else {
                pointer = item.ifa_next
                continue
            }
            var addressBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(
                item.ifa_addr,
                socklen_t(item.ifa_addr.pointee.sa_len),
                &addressBuffer,
                socklen_t(addressBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if String(cString: addressBuffer) == address.description {
                return true
            }
            pointer = item.ifa_next
        }
        return false
    }
}

public enum DHCPInterfaceAddressConfiguratorError: Error, LocalizedError, Sendable {
    case ifconfigFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .ifconfigFailed(let interfaceId, let address):
            return "无法在网卡 \(interfaceId) 上配置本机地址 \(address)，请确认管理员权限"
        }
    }
}

package struct VerifiedOfferCache: Sendable {
    private struct Entry: Sendable {
        let address: IPv4Address
        let expiresAt: Date
    }

    private var entriesByIdentity: [String: Entry] = [:]

    package init() {}

    package mutating func record(
        identity: String,
        address: IPv4Address,
        expiresAt: Date
    ) {
        entriesByIdentity[identity] = Entry(address: address, expiresAt: expiresAt)
    }

    package func contains(
        identity: String,
        address: IPv4Address,
        at date: Date
    ) -> Bool {
        guard let entry = entriesByIdentity[identity] else { return false }
        return entry.address == address && entry.expiresAt > date
    }

    package mutating func remove(identity: String) {
        entriesByIdentity.removeValue(forKey: identity)
    }

    package mutating func remove(address: IPv4Address) {
        entriesByIdentity = entriesByIdentity.filter { $0.value.address != address }
    }

    @discardableResult
    package mutating func removeExpired(at date: Date) -> Int {
        let originalCount = entriesByIdentity.count
        entriesByIdentity = entriesByIdentity.filter { $0.value.expiresAt > date }
        return originalCount - entriesByIdentity.count
    }

    package mutating func removeAll() {
        entriesByIdentity.removeAll(keepingCapacity: true)
    }
}

private struct OfferTiming: Sendable {
    let transactionId: UInt32
    let address: IPv4Address
    let sentAt: Date
}

public final class DHCPServiceRunner {
    public typealias Clock = @Sendable () -> Date
    public typealias Sleeper = @Sendable (UInt64) async -> Void

    private let config: DHCPConfig
    private let transport: DHCPTransport
    private let interfaceAddressConfigurator: DHCPInterfaceAddressConfiguring
    private let retainedLeases: [DHCPLease]
    private let addressConflictProbe: DHCPAddressConflictProbing
    private let clock: Clock
    private let sleeper: Sleeper
    private let linkStates: DHCPLinkMonitor.States?
    private let stateLock = NSLock()
    private var running = false
    private var linkTask: Task<Void, Never>?
    private var isRunning: Bool { stateLock.withLock { running } }

    public convenience init(
        config: DHCPConfig,
        transport: DHCPTransport,
        interfaceAddressConfigurator: DHCPInterfaceAddressConfiguring = NoopDHCPInterfaceAddressConfigurator(),
        retainedLeases: [DHCPLease] = [],
        clock: @escaping Clock = { Date() },
        sleeper: @escaping Sleeper = { nanoseconds in
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    ) {
        self.init(
            config: config,
            transport: transport,
            interfaceAddressConfigurator: interfaceAddressConfigurator,
            retainedLeases: retainedLeases,
            addressConflictProbe: NoopDHCPAddressConflictProbe(),
            clock: clock,
            sleeper: sleeper
        )
    }

    public init(
        config: DHCPConfig,
        transport: DHCPTransport,
        interfaceAddressConfigurator: DHCPInterfaceAddressConfiguring = NoopDHCPInterfaceAddressConfigurator(),
        retainedLeases: [DHCPLease] = [],
        addressConflictProbe: DHCPAddressConflictProbing,
        linkStates: DHCPLinkMonitor.States? = nil,
        clock: @escaping Clock = { Date() },
        sleeper: @escaping Sleeper = { nanoseconds in
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    ) {
        self.config = config
        self.transport = transport
        self.interfaceAddressConfigurator = interfaceAddressConfigurator
        self.retainedLeases = retainedLeases
        self.addressConflictProbe = addressConflictProbe
        self.linkStates = linkStates ?? (transport is DHCPUdpTransport ? DHCPLinkMonitor.system : nil)
        self.clock = clock
        self.sleeper = sleeper
    }

    public func start(eventHandler: @escaping (HelperEvent) -> Void) async {
        do {
            try open()
        } catch {
            eventHandler(.statusChanged(.error(error.localizedDescription)))
            return
        }
        await serve(eventHandler: eventHandler)
    }

    /// Opens the transport (binds the DHCP socket). Throws synchronously on
    /// failure so callers can report a real bind error before claiming success.
    public func open() throws {
        try interfaceAddressConfigurator.ensureAddress(config.serverAddress, subnetMask: config.subnetMask, on: config.interfaceId)
        try transport.open(interfaceId: config.interfaceId)
        stateLock.withLock { running = true }
    }

    /// Runs the receive loop. The transport must already be open via `open()`.
    public func serve(eventHandler: @escaping (HelperEvent) -> Void) async {
        guard isRunning else { return }
        eventHandler(.statusChanged(.running))
        let session = DHCPServingSession(
            config: config, retainedLeases: retainedLeases, probe: addressConflictProbe,
            clock: clock, eventHandler: { [weak self] event in
                guard self?.isRunning == true else { return }
                eventHandler(event)
            }, send: { [weak self] bytes, destination in
                guard let self else { throw CancellationError() }
                try self.stateLock.withLock {
                    guard self.running else { throw CancellationError() }
                    try self.transport.send(bytes, to: destination)
                }
            }
        )
        let observation = linkStates.map { states in
            Task { [interfaceId = config.interfaceId] in
                for await active in states(interfaceId) {
                    guard !Task.isCancelled else { break }
                    await session.linkChanged(active)
                }
                if Task.isCancelled { await session.finish() }
            }
        }
        stateLock.withLock {
            if running { linkTask = observation } else { observation?.cancel() }
        }
        var consecutiveReceiveErrors = 0

        while isRunning {
            let datagram: (bytes: [UInt8], receivedAt: Date?)?
            do {
                datagram = try await transport.receiveDatagram()
                consecutiveReceiveErrors = 0
            } catch {
                // A transient receive error must not kill the service; the
                // socket is still open, so log and keep listening.
                if consecutiveReceiveErrors < Int.max {
                    consecutiveReceiveErrors += 1
                }
                if consecutiveReceiveErrors == 1 || consecutiveReceiveErrors % 10 == 0 {
                    eventHandler(.logEvent("接收数据出错，已忽略并继续等待网卡恢复：\(error.localizedDescription)"))
                }
                guard isRunning else { break }
                await sleeper(Self.receiveErrorBackoffNanoseconds(
                    consecutiveErrorCount: consecutiveReceiveErrors
                ))
                continue
            }

            guard let datagram else { break }

            guard isRunning else { break }
            // Keep draining the socket while ARP is pending. Transports without
            // link observation retain their synchronous delivery semantics.
            await session.enqueue(datagram.bytes, receivedAt: datagram.receivedAt)
            if observation == nil { await session.drain() }
        }
        if isRunning { await session.drain() }
        observation?.cancel()
        await session.finish()
    }

    public func stop() {
        stateLock.withLock {
            running = false
            linkTask?.cancel()
            linkTask = nil
            transport.close()
        }
    }

    private static func receiveErrorBackoffNanoseconds(consecutiveErrorCount: Int) -> UInt64 {
        let exponent = min(max(consecutiveErrorCount - 1, 0), 7)
        let delay = 10_000_000 * (UInt64(1) << exponent)
        return min(delay, 1_000_000_000)
    }
}

/// One owner for leases, link transitions and outstanding offers. Datagrams are
/// processed in order. A disconnect can invalidate a probe while it is suspended.
private actor DHCPServingSession {
    private let config: DHCPConfig
    private let probe: DHCPAddressConflictProbing
    private let clock: DHCPServiceRunner.Clock
    private let eventHandler: (HelperEvent) -> Void
    private let send: ([UInt8], IPv4Address) throws -> Void
    private var engine: DHCPResponseEngine
    private var verifiedOffers = VerifiedOfferCache()
    private var verifiedOwners: [String: IPv4Address] = [:]
    private var lastOfferSentAtByIdentity: [String: OfferTiming] = [:]
    private var linkActive: Bool?
    private var lastDisconnect: Date?
    private var waitingForClientSince: Date?
    private var generation: UInt64 = 0
    private var reconnectTask: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private struct QueuedPacket {
        let bytes: [UInt8]
        let receivedAt: Date
        var requiredLease: DHCPLease?
        var verification: DHCPAddressStatus?
        var initialRetryID: UUID?
        var retryAttempt = 0

        var retryDeadline: Date { receivedAt.addingTimeInterval(15) }

        // Both packets have already resolved to the same reserved lease. Some
        // BMCs omit Option 61 on repeats. Distinct explicit IDs stay separate.
        func matchesTransaction(_ packet: DHCPPacket) -> Bool {
            guard let first = try? DHCPPacket.decode(bytes) else { return false }
            if let a = first.clientIdentifier, let b = packet.clientIdentifier, a != b { return false }
            return first.transactionId == packet.transactionId && first.messageType == packet.messageType
                && first.clientMacAddress == packet.clientMacAddress
                && first.clientIPAddress == packet.clientIPAddress && first.requestedIPAddress == packet.requestedIPAddress
                && first.serverIdentifier == packet.serverIdentifier
        }

        func canRetry(at time: Date) -> Bool {
            // Bound a deferred transaction to the same window as a verified offer.
            time >= receivedAt && time < retryDeadline
        }
    }

    // A failed attempt does not reserve an address. Retry off the receive
    // queue, and revalidate the candidate when the FIFO consumes it.
    private struct InitialRetry {
        let request: DHCPPacket
        var address: IPv4Address
        let task: Task<Void, Never>
    }

    private var initialRetries: [UUID: InitialRetry] = [:]
    private var pendingPackets: [QueuedPacket] = []
    private var awaitingConfirmation: [String: QueuedPacket] = [:]
    private var retryTasks: [String: Task<Void, Never>] = [:]
    private var currentPacket: [UInt8]?
    private var interruptedPacket: [UInt8]?
    private var processing = false
    private var pendingSightings: [(lease: DHCPLease, observedAt: Date)] = []
    private var checks: [IPv4Address: (mac: String, task: Task<DHCPAddressStatus, Error>)] = [:]

    init(config: DHCPConfig, retainedLeases: [DHCPLease], probe: DHCPAddressConflictProbing,
         clock: @escaping DHCPServiceRunner.Clock, eventHandler: @escaping (HelperEvent) -> Void,
         send: @escaping ([UInt8], IPv4Address) throws -> Void) {
        self.config = config
        self.probe = probe
        self.clock = clock
        self.eventHandler = eventHandler
        self.send = send
        self.engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(
            config: config, retainedLeases: retainedLeases, now: clock
        ))
    }

    func enqueue(_ bytes: [UInt8], receivedAt: Date?) {
        // recvmsg can dequeue a datagram that the kernel accepted on the
        // previous cable. The kernel timestamp uses wall time, not lease time.
        if let lastDisconnect, let receivedAt, receivedAt <= lastDisconnect { return }
        // A transport without kernel timestamps may deliver a retransmission
        // just after carrier loss. Keep a new peer's first DISCOVER if it
        // beats the link-up notification, but never replay the cancelled one.
        if receivedAt == nil, linkActive == false, bytes == interruptedPacket { return }
        guard pendingPackets.count < 256 else { return }
        let queuedAt = clock()
        pendingPackets.append(QueuedPacket(bytes: bytes, receivedAt: min(receivedAt ?? queuedAt, queuedAt)))
        startWorkerIfNeeded()
    }

    private func startWorkerIfNeeded() {
        guard linkActive != false, worker == nil, !pendingPackets.isEmpty else { return }
        worker = Task { [weak self, generation] in
            await self?.processQueue(generation: generation)
        }
    }

    private func processQueue(generation: UInt64) async {
        while generation == self.generation, !pendingPackets.isEmpty {
            let packet = pendingPackets.removeFirst()
            if let expected = packet.requiredLease {
                // The verified packet now owns the queue. Its original arrival
                // still identifies the lease, so the allocation hold can end.
                engine.cancelVerification(for: expected.id)
                // A newer ACK, release or reassignment may have won the race.
                guard packet.canRetry(at: clock()),
                      engine.activeLease(for: expected.clientMacAddress, clientIdentifier: expected.clientIdentifier,
                                         at: packet.receivedAt) == expected
                else { continue }
            }
            currentPacket = packet.bytes
            await process(packet)
            if generation == self.generation { currentPacket = nil }
        }
        if generation == self.generation { worker = nil }
    }

    func drain() async {
        while let next = worker ?? retryTasks.values.first ?? initialRetries.values.first?.task { await next.value }
    }

    func finish() {
        generation &+= 1
        worker?.cancel()
        worker = nil
        currentPacket = nil
        pendingPackets.removeAll(keepingCapacity: true)
        awaitingConfirmation.removeAll()
        for retry in initialRetries.values { retry.task.cancel() }
        initialRetries.removeAll()
        for retry in retryTasks.values { retry.cancel() }
        retryTasks.removeAll()
        processing = false
        reconnectTask?.cancel()
        reconnectTask = nil
        for check in checks.values { check.task.cancel() }
        checks.removeAll()
        pendingSightings.removeAll()
    }

    func linkChanged(_ active: Bool) {
        guard linkActive != active else { return }
        linkActive = active
        waitingForClientSince = active ? clock() : nil
        if !active {
            lastDisconnect = Date()
            interruptedPacket = currentPacket
            finish()
            engine.disconnect()
            verifiedOwners.removeAll()
            verifiedOffers.removeAll()
            lastOfferSentAtByIdentity.removeAll()
            if config.releaseOnDisconnect {
                eventHandler(.leasesClearedOnDisconnect)
            } else {
                eventHandler(.logEvent("网线已断开，保留未到期的租约并继续监听"))
            }
            return
        }
        interruptedPacket = nil
        startWorkerIfNeeded()
        // The first carrier sample can already be up after a retained restart.
        // Only a fresh response may extend a silent client's reservation.
        guard !config.releaseOnDisconnect else { return }
        let now = clock()
        // Every device eligible at carrier-up gets a first check, including
        // devices that wait for a slot in the bounded group of four.
        let leases = engine.leases.filter { $0.state == .acknowledged && $0.expiresAt > now }
            .sorted { $0.expiresAt < $1.expiresAt }
        guard !leases.isEmpty else { return }
        // A direct-connected BMC may need several seconds after carrier to
        // restore IPv4. Back off while we have neither a new DHCP owner nor
        // a fresh response. Never keep probing confirmed or expired leases.
        reconnectTask = Task { [weak self, generation, clock] in
            var delay: UInt64 = 500_000_000
            var roundStart = now
            while !Task.isCancelled {
                let eligibleAt = roundStart
                guard let candidates = await self?.reconnectCandidates(leases, at: eligibleAt, generation: generation),
                      !candidates.isEmpty else { return }
                await withTaskGroup(of: Void.self) { group in
                    for (index, lease) in candidates.enumerated() {
                        if index >= 4 { await group.next() }
                        guard !Task.isCancelled else { break }
                        group.addTask { [weak self] in
                            await self?.checkReconnect(lease, eligibleAt: eligibleAt, generation: generation)
                        }
                    }
                }
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                roundStart = clock()
                delay = min(delay * 2, 15_000_000_000)
            }
        }
    }

    private func reconnectCandidates(_ leases: [DHCPLease], at time: Date, generation: UInt64) -> [DHCPLease] {
        guard generation == self.generation, verifiedOwners.isEmpty else { return [] }
        return leases.filter {
            engine.activeLease(for: $0.clientMacAddress, clientIdentifier: $0.clientIdentifier, at: time) == $0
        }
    }

    private func checkReconnect(_ lease: DHCPLease, eligibleAt: Date, generation: UInt64) async {
        guard self.generation == generation, !Task.isCancelled,
              verifiedOwners[lease.id] == nil,
              awaitingConfirmation[lease.id]?.canRetry(at: clock()) != true,
              !pendingPackets.contains(where: { $0.requiredLease == lease }),
              engine.activeLease(for: lease.clientMacAddress, clientIdentifier: lease.clientIdentifier, at: eligibleAt) == lease,
              let result = try? await check(lease.assignedAddress, mac: lease.clientMacAddress),
              result == .respondingClient, self.generation == generation else { return }
        // Do not overwrite the candidate engine while a DHCP reply is in flight.
        let observedAt = clock()
        if processing { pendingSightings.append((lease, observedAt)) } else { extend(lease, observedAt: observedAt) }
    }

    private func extend(_ lease: DHCPLease, observedAt: Date) {
        let updated = engine.extendReservation(matching: lease, observedAt: observedAt) ?? lease
        guard engine.activeLease(for: updated.clientMacAddress, clientIdentifier: updated.clientIdentifier) == updated
        else { return }
        verifiedOwners[updated.id] = updated.assignedAddress
        if awaitingConfirmation[lease.id]?.requiredLease == lease {
            enqueueVerifiedRequest(for: updated, status: .respondingClient)
        }
        guard updated != lease else { return }
        eventHandler(.leaseAssigned(updated))
        eventHandler(.logEvent("已确认原设备 \(updated.clientMacAddress)，继续保留 \(updated.assignedAddress) 至 \(updated.expiresAt.formatted(date: .omitted, time: .standard))"))
    }

    private func cancelInitialRetry(_ token: UUID) {
        guard let retry = initialRetries.removeValue(forKey: token) else { return }
        retry.task.cancel()
        pendingPackets.removeAll { $0.initialRetryID == token }
        if checks[retry.address]?.mac == retry.request.clientMacAddress {
            checks.removeValue(forKey: retry.address)?.task.cancel()
        }
    }

    private func supersedeInitialRetries(with packet: DHCPPacket, at arrival: Date) {
        guard !initialRetries.isEmpty, packet.serverIdentifier == nil || packet.serverIdentifier == config.serverAddress else { return }
        switch packet.messageType {
        case .request:
            var preview = engine
            guard preview.handle(packet, receivedAt: arrival).response != nil else { return }
        case .discover, .release, .decline: break
        default: return
        }
        for (token, retry) in initialRetries {
            if let a = retry.request.clientIdentifier, let b = packet.clientIdentifier {
                guard a == b else { continue }
            } else if retry.request.clientMacAddress != packet.clientMacAddress {
                continue
            }
            if packet.messageType == .release || packet.messageType == .decline {
                let address = packet.clientIPAddress.rawValue == 0 ? packet.requestedIPAddress : packet.clientIPAddress
                guard address == retry.address else { continue }
            }
            cancelInitialRetry(token)
        }
    }

    private func retryInitial(_ queued: QueuedPacket, request: DHCPPacket, address: IPv4Address) -> Bool {
        // Probe failures and send failures share one budget for this datagram.
        let delays: [UInt64] = [120, 380, 1_000]
        guard initialRetries.count < 64, queued.canRetry(at: clock()),
              queued.retryAttempt < delays.count else { return false }
        let token = UUID()
        let task = Task { [weak self] in
            for index in queued.retryAttempt..<delays.count {
                do { try await Task.sleep(nanoseconds: delays[index] * 1_000_000) } catch { return }
                var attempt = QueuedPacket(bytes: queued.bytes, receivedAt: queued.receivedAt)
                attempt.retryAttempt = index + 1
                guard await self?.retryInitialProbe(token, queued: attempt) == true else { return }
            }
            await self?.cancelInitialRetry(token)
        }
        initialRetries[token] = InitialRetry(request: request, address: address, task: task)
        return true
    }

    private func retryInitialProbe(_ token: UUID, queued: QueuedPacket) async -> Bool {
        guard var retry = initialRetries[token], !Task.isCancelled else { return false }
        guard queued.canRetry(at: clock()) else {
            cancelInitialRetry(token)
            return false
        }
        // A different device may have received the old candidate. Do not
        // touch its ARP entry or discard this client's unanswered DISCOVER.
        var preview = engine
        let response = preview.handle(retry.request, receivedAt: queued.receivedAt).response
        var verified = queued
        if let address = response?.lease?.assignedAddress {
            retry.address = address
            initialRetries[token] = retry
            let result = try? await check(address, mac: retry.request.clientMacAddress)
            guard initialRetries[token] != nil, !Task.isCancelled else { return false }
            guard let result, result != .unverifiedNeighbor else { return true }
            verified.verification = result
        } else if response == nil {
            cancelInitialRetry(token)
            return false
        }
        guard queued.canRetry(at: clock()), pendingPackets.count < 256 else {
            cancelInitialRetry(token)
            return false
        }
        verified.initialRetryID = token
        pendingPackets.append(verified)
        startWorkerIfNeeded()
        return false
    }

    private func discardPending(for id: String) {
        retryTasks.removeValue(forKey: id)?.cancel()
        if let owner = awaitingConfirmation.removeValue(forKey: id)?.requiredLease,
           checks[owner.assignedAddress]?.mac == owner.clientMacAddress {
            checks.removeValue(forKey: owner.assignedAddress)?.task.cancel()
        }
        pendingPackets.removeAll { $0.requiredLease?.id == id }
        engine.cancelVerification(for: id)
    }

    private func discardExpiredVerifications(at time: Date) {
        for (id, waiting) in awaitingConfirmation where !waiting.canRetry(at: time) {
            discardPending(for: id)
        }
    }

    private func enqueueVerifiedRequest(for lease: DHCPLease, status: DHCPAddressStatus) {
        guard var waiting = awaitingConfirmation.removeValue(forKey: lease.id) else { return }
        retryTasks.removeValue(forKey: lease.id)?.cancel()
        guard waiting.canRetry(at: clock()), pendingPackets.count < 256 else {
            engine.cancelVerification(for: lease.id)
            return
        }
        // Transfer the hold to the verified packet until the FIFO consumes it.
        waiting.requiredLease = lease
        waiting.verification = status
        pendingPackets.append(waiting)
        startWorkerIfNeeded()
    }

    private func waitForConfirmation(_ packet: QueuedPacket, owner: DHCPLease) {
        guard packet.canRetry(at: clock()) else { return }
        // The original packet arrived in time. Keep this one address reserved
        // while verifying it without renewing the lease or blocking other peers.
        engine.holdForVerification(owner, until: packet.retryDeadline)
        awaitingConfirmation[owner.id] = packet
        retryTasks[owner.id] = Task { [weak self] in
            // Retry a live DHCP transaction independently of the silent-peer
            // sweep. A BMC without an IP cannot answer ARP until it gets an ACK.
            for delay in [120, 380, 1_000, 2_000, 4_000, 6_000] {
                do { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) } catch { return }
                guard await self?.retryVerification(owner) == true else { return }
            }
            await self?.endVerification(owner, startedAt: packet.receivedAt)
        }
    }

    private func endVerification(_ owner: DHCPLease, startedAt: Date? = nil) {
        guard !Task.isCancelled else { return }
        let latest = awaitingConfirmation[owner.id]
        discardPending(for: owner.id)
        // A client can repeat just before the last attempt. Give that valid
        // packet a bounded retry budget of its own if the attempt was inconclusive.
        if let startedAt, let latest, latest.receivedAt > startedAt,
           latest.canRetry(at: clock()),
           engine.activeLease(for: owner.clientMacAddress, clientIdentifier: owner.clientIdentifier,
                              at: latest.receivedAt) == owner {
            waitForConfirmation(latest, owner: owner)
        }
    }

    private func retryVerification(_ owner: DHCPLease) async -> Bool {
        func stillPending() -> Bool {
            guard !Task.isCancelled, let packet = awaitingConfirmation[owner.id],
                  packet.requiredLease == owner, packet.canRetry(at: clock()) else { return false }
            return engine.activeLease(for: owner.clientMacAddress, clientIdentifier: owner.clientIdentifier,
                                      at: packet.receivedAt) == owner
        }
        guard stillPending() else {
            endVerification(owner)
            return false
        }
        let status = try? await check(owner.assignedAddress, mac: owner.clientMacAddress)
        guard stillPending() else {
            endVerification(owner)
            return false
        }
        guard let status, status != .unverifiedNeighbor else { return true }
        enqueueVerifiedRequest(for: owner, status: status)
        return false
    }

    // A returning client can send DHCP while its reconnect check is in flight.
    // Share the result so the two paths cannot evict one another's ARP entries.
    private func check(_ address: IPv4Address, mac: String) async throws -> DHCPAddressStatus {
        if let pending = checks[address] {
            if pending.mac == mac { return try await pending.task.value }
            return .unverifiedNeighbor
        }
        let task = Task { [probe, config] in
            try await probe.checkedStatus(of: address, on: config.interfaceId, clientMAC: mac)
        }
        checks[address] = (mac, task)
        defer { if checks[address]?.task == task { checks[address] = nil } }
        return try await task.value
    }

    private func process(_ queued: QueuedPacket) async {
        guard linkActive != false, !Task.isCancelled, let packet = try? DHCPPacket.decode(queued.bytes) else { return }
        let isRetry = queued.requiredLease != nil || queued.initialRetryID != nil
        let initialCandidate: IPv4Address?
        if let token = queued.initialRetryID {
            guard let retry = initialRetries.removeValue(forKey: token), queued.canRetry(at: clock()) else { return }
            initialCandidate = retry.address
        } else {
            initialCandidate = nil
            if !isRetry { supersedeInitialRetries(with: packet, at: queued.receivedAt) }
        }
        let packetGeneration = generation
        processing = true
        defer {
            if packetGeneration == generation {
                processing = false
                for sighting in pendingSightings { extend(sighting.lease, observedAt: sighting.observedAt) }
                pendingSightings.removeAll()
            }
        }
        let currentTime = clock()
        let arrival = queued.receivedAt
        discardExpiredVerifications(at: currentTime)
        if let start = waitingForClientSince, packet.messageType == .discover || packet.messageType == .request {
            waitingForClientSince = nil
            let elapsed = max(0, Int(arrival.timeIntervalSince(start) * 1_000))
            eventHandler(.logEvent("网线接通后 \(elapsed) 毫秒收到首个 DHCP 请求，客户端 \(packet.clientMacAddress)"))
        }
        verifiedOffers.removeExpired(at: currentTime)
        lastOfferSentAtByIdentity = lastOfferSentAtByIdentity.filter {
            currentTime >= $0.value.sentAt && currentTime.timeIntervalSince($0.value.sentAt) <= 120
        }
        let clientIdentityKey = packet.clientIdentityKey
        if isRetry {
            eventHandler(.logEvent("重新处理待核实的 DHCP 请求：\(packet.clientMacAddress)"))
        } else if packet.messageType == .discover {
            if let lastOffer = lastOfferSentAtByIdentity[clientIdentityKey],
               lastOffer.transactionId == packet.transactionId {
                logIfSlowDHCPOperation(
                    "收到重复 Discover，距上次 Offer",
                    startedAt: lastOffer.sentAt,
                    clientMacAddress: packet.clientMacAddress,
                    eventHandler: eventHandler
                )
            }
            let identity = [packet.hostName, packet.vendorClassIdentifier]
                .compactMap { $0 }
                .joined(separator: " · ")
            let suffix = identity.isEmpty ? "" : "（\(identity)）"
            eventHandler(.logEvent("收到 Discover：\(packet.clientMacAddress)\(suffix)"))
        } else if packet.messageType == .request,
                  packet.clientIPAddress.rawValue == 0,
                  packet.serverIdentifier == config.serverAddress,
                  let requestedAddress = packet.requestedIPAddress,
                  let lastOffer = lastOfferSentAtByIdentity[clientIdentityKey],
                  lastOffer.transactionId == packet.transactionId,
                  lastOffer.address == requestedAddress {
            logIfSlowDHCPOperation(
                "收到 Request，距上次 Offer",
                startedAt: lastOffer.sentAt,
                clientMacAddress: packet.clientMacAddress,
                eventHandler: eventHandler
            )
        }

        // Do this before copying the allocator. A superseding transaction must
        // never inherit the old temporary hold, even when the new reply is a NAK.
        if !isRetry, packet.messageType == .request || packet.messageType == .discover,
           let owner = engine.reservedLease(for: packet, at: arrival),
           let waiting = awaitingConfirmation[owner.id] ?? pendingPackets.first(where: { $0.requiredLease?.id == owner.id }) {
            if waiting.canRetry(at: currentTime), waiting.matchesTransaction(packet) {
                // Share the running verification. Only a repeat that was itself
                // on time can replace the packet and get a fresh 15-second window.
                // An allocation hold alone never entitles a late repeat to renew.
                if arrival > waiting.receivedAt, arrival < owner.expiresAt {
                    let latest = QueuedPacket(bytes: queued.bytes, receivedAt: arrival,
                                              requiredLease: owner, verification: waiting.verification)
                    engine.holdForVerification(owner, until: latest.retryDeadline)
                    if awaitingConfirmation[owner.id] != nil {
                        awaitingConfirmation[owner.id] = latest
                    } else if let index = pendingPackets.firstIndex(where: { $0.requiredLease == owner }) {
                        pendingPackets[index] = latest
                    }
                }
                return
            }
            // A malformed request or one addressed to another server cannot cancel us.
            var preview = engine
            guard preview.handle(packet, receivedAt: arrival).response != nil else { return }
            discardPending(for: owner.id)
        }
        let normalizedMac = packet.clientMacAddress.uppercased()
        let existingLeaseBeforeHandling = engine.activeLease(
            for: normalizedMac,
            clientIdentifier: packet.clientIdentifier, at: arrival
        )
        // Key verification by the resolved binding even if Option 61 appeared
        // only in DISCOVER. Keep the MAC in the key when an ID moves hardware.
        let offerKey = (existingLeaseBeforeHandling?.id ?? clientIdentityKey) + "/" + normalizedMac
        // Only commit a new binding after both verification and delivery succeed.
        var candidateEngine = engine
        var handlingResult = candidateEngine.handle(packet, receivedAt: arrival)
        var attempted = Set<IPv4Address>()
        while case .reply(let response) = handlingResult, let lease = response.lease {
            let address = lease.assignedAddress
            let returningOwner = existingLeaseBeforeHandling?.state == .acknowledged
                && existingLeaseBeforeHandling?.assignedAddress == address
                && existingLeaseBeforeHandling?.clientMacAddress == normalizedMac
            if returningOwner, let prior = existingLeaseBeforeHandling, verifiedOwners[prior.id] == address { break }
            if verifiedOffers.contains(identity: offerKey, address: address, at: currentTime) { break }
            guard attempted.insert(address).inserted else { return }
            let probeStartedAt = clock()
            let status: DHCPAddressStatus
            do {
                if let verified = queued.verification,
                   initialCandidate == address || (returningOwner && queued.requiredLease?.assignedAddress == address) {
                    status = verified
                } else {
                    // A background first probe has no reservation. Let the FIFO
                    // verify this peer first, then recompute the deferred offer.
                    // A busy probe alone must never quarantine a free address.
                    if let pending = checks[address], pending.mac != normalizedMac,
                       initialRetries.values.contains(where: { $0.address == address && $0.request.clientMacAddress == pending.mac }) {
                        checks.removeValue(forKey: address)?.task.cancel()
                    }
                    status = try await check(address, mac: normalizedMac)
                }
            } catch let error as DHCPAddressConflictProbeError where returningOwner && error.canRetryAfterLinkChange {
                // Retry a confirmed owner independently. A timeout never proves
                // a new candidate is free or that an existing lease conflicts.
                status = .unverifiedNeighbor
            } catch let error as DHCPAddressConflictProbeError where error.canRetryAfterLinkChange {
                guard packetGeneration == generation else { return }
                let retrying = retryInitial(queued, request: packet, address: address)
                let next = retrying ? "稍后重新核实" : "停止重试"
                eventHandler(.logEvent("\(error.localizedDescription)，\(next) \(address)"))
                return
            } catch {
                guard packetGeneration == generation else { return }
                eventHandler(.logEvent("ARP 冲突探测失败，已停止响应 \(packet.clientMacAddress)：\(error.localizedDescription)"))
                return
            }
            guard packetGeneration == generation, !isRetry || queued.canRetry(at: clock()) else { return }
            logIfSlowDHCPOperation("地址冲突探测", startedAt: probeStartedAt,
                                   clientMacAddress: packet.clientMacAddress, eventHandler: eventHandler)
            if status == .available || status == .respondingClient || (status == .cachedClient && returningOwner) { break }

            // Keep a confirmed conflict quarantined even if the next attempt fails.
            // A neighbor we could not refresh gets only a short skip, not a full DECLINE.
            let uncertain = status == .unverifiedNeighbor || status == .cachedClient
            if uncertain, existingLeaseBeforeHandling?.state == .acknowledged,
               existingLeaseBeforeHandling?.assignedAddress == address {
                // A failed cache refresh is insufficient evidence to revoke
                // a confirmed binding or to grant it to a different device.
                if returningOwner, let prior = existingLeaseBeforeHandling {
                    let request = QueuedPacket(bytes: queued.bytes, receivedAt: arrival, requiredLease: prior)
                    waitForConfirmation(request, owner: prior)
                }
                eventHandler(.logEvent("无法确认 \(address) 的 ARP 记录，保留原租约，等待重新核实"))
                return
            }
            let removed = candidateEngine.quarantineConflictingAddress(address, duration: uncertain ? 5 : nil)
            let quarantined = candidateEngine
            let next = candidateEngine.handle(packet, receivedAt: arrival)
            if uncertain, next.response?.lease == nil {
                // There is no alternative for a specific REQUEST or the last
                // free slot. An inconclusive lookup alone cannot justify a NAK.
                // Keep the original engine so this address can be verified again.
                let retrying = retryInitial(queued, request: packet, address: address)
                let action = retrying ? "稍后重新核实" : "停止重试"
                eventHandler(.logEvent("无法核实 \(address) 的 ARP 缓存，\(action)"))
                return
            }
            engine = quarantined
            verifiedOffers.remove(address: address)
            verifiedOwners[lease.id] = nil
            if let prior = existingLeaseBeforeHandling, prior.state == .acknowledged,
               removed?.assignedAddress == prior.assignedAddress {
                eventHandler(.leaseReleased(prior))
            }
            if uncertain {
                eventHandler(.logEvent("无法核实 \(address) 的 ARP 缓存，暂时跳过该地址"))
            } else if packet.messageType == .discover {
                eventHandler(.logEvent("ARP 冲突：\(address) 已被占用，已隔离并尝试下一个地址"))
            } else {
                eventHandler(.logEvent("ARP 冲突：请求地址 \(address) 已被占用，已隔离并改发 NAK"))
            }
            handlingResult = next
        }
        if packet.messageType == .request || packet.messageType == .release || packet.messageType == .decline {
            verifiedOffers.remove(identity: offerKey)
        }

        switch handlingResult {
        case .reply(let response):
            guard !isRetry || queued.canRetry(at: clock()) else { return }
            do {
                try send(
                    response.response.encode(),
                    replyDestination(for: packet, responseType: response.messageType)
                )
            } catch {
                // No binding was committed. Re-evaluate the request against
                // current ownership before attempting another delivery.
                if case DHCPUdpTransportError.sendFailed = error, let lease = response.lease,
                   retryInitial(queued, request: packet, address: lease.assignedAddress) {
                    eventHandler(.logEvent("发送 DHCP 响应失败，稍后重试：\(error.localizedDescription)"))
                } else {
                    eventHandler(.logEvent("发送 DHCP 响应失败，已忽略：\(error.localizedDescription)"))
                }
                return
            }
            logIfSlowDHCPOperation(
                "DHCP 报文处理",
                startedAt: currentTime,
                clientMacAddress: packet.clientMacAddress,
                eventHandler: eventHandler
            )
            let deliveredAt = clock()
            let binding = response.lease.flatMap {
                candidateEngine.delivered($0, at: deliveredAt, requestHadIdentifier: packet.clientIdentifier != nil)
            }
            engine = candidateEngine
            if let lease = binding {
                if let prior = existingLeaseBeforeHandling, prior.id != lease.id { verifiedOwners[prior.id] = nil }
                switch response.messageType {
                case .offer:
                    verifiedOffers.record(identity: lease.id + "/" + normalizedMac, address: lease.assignedAddress,
                                          expiresAt: min(lease.expiresAt, deliveredAt.addingTimeInterval(15)))
                    if lease.state == .acknowledged, lease.clientMacAddress == normalizedMac {
                        verifiedOwners[lease.id] = lease.assignedAddress
                        if lease != existingLeaseBeforeHandling { eventHandler(.leaseAssigned(lease)) }
                    }
                    lastOfferSentAtByIdentity[clientIdentityKey] = OfferTiming(
                        transactionId: packet.transactionId,
                        address: lease.assignedAddress,
                        sentAt: clock()
                    )
                    eventHandler(.logEvent("已发送 Offer：\(packet.clientMacAddress) -> \(lease.assignedAddress.description)"))
                case .ack:
                    verifiedOffers.remove(address: lease.assignedAddress)
                    verifiedOwners[lease.id] = lease.assignedAddress
                    lastOfferSentAtByIdentity.removeValue(forKey: clientIdentityKey)
                    eventHandler(.leaseAssigned(lease))
                    eventHandler(.logEvent("已发送 ACK：\(packet.clientMacAddress) -> \(lease.assignedAddress.description)"))
                default:
                    break
                }
            } else if response.messageType == .nak {
                let requested = packet.requestedIPAddress ?? packet.clientIPAddress
                let reason = requested < config.poolStart || requested > config.poolEnd ? "不在地址池内" : "不可用"
                eventHandler(.logEvent("已发送 NAK：\(packet.clientMacAddress)，请求地址 \(requested) \(reason)"))
            }
        case .released(let lease):
            verifiedOffers.remove(address: lease.assignedAddress)
            lastOfferSentAtByIdentity.removeValue(forKey: clientIdentityKey)
            engine = candidateEngine
            discardPending(for: lease.id)
            // The old owner's in-flight ARP must not make this address look
            // uncertain when the next peer immediately asks for it.
            checks.removeValue(forKey: lease.assignedAddress)?.task.cancel()
            verifiedOwners[lease.id] = nil
            eventHandler(.leaseReleased(lease))
            if packet.messageType == .decline {
                eventHandler(.logEvent("收到 DECLINE：\(packet.clientMacAddress) -> \(lease.assignedAddress.description) 已隔离，暂不重新分配"))
            } else {
                eventHandler(.logEvent("收到释放：\(packet.clientMacAddress) -> \(lease.assignedAddress.description) 已回收"))
            }
        case .ignored:
            engine = candidateEngine
        }
    }

    private func logIfSlowDHCPOperation(
        _ operation: String,
        startedAt: Date,
        clientMacAddress: String,
        eventHandler: (HelperEvent) -> Void
    ) {
        let elapsedMilliseconds = max(0, Int(clock().timeIntervalSince(startedAt) * 1_000))
        guard elapsedMilliseconds >= 1_000 else { return }
        eventHandler(.logEvent(
            "\(operation)耗时 \(elapsedMilliseconds) 毫秒，客户端 \(clientMacAddress)"
        ))
    }

    private func replyDestination(for packet: DHCPPacket, responseType: DHCPMessageType) -> IPv4Address {
        if responseType == .nak {
            return IPv4Address(rawValue: 0xffffffff)
        }
        if !packet.requestsBroadcastReply, packet.clientIPAddress.rawValue != 0 {
            return packet.clientIPAddress
        }
        return IPv4Address(rawValue: 0xffffffff)
    }
}
