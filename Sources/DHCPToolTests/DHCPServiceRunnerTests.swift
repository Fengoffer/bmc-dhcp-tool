import DHCPServerCore
import DHCPToolShared
import Darwin
import Foundation

let dhcpServiceRunnerTests: [TestCase] = [
    TestCase(name: "DHCPServiceRunnerTests.interfaceAndTimestampAreReadInEitherControlMessageOrder") {
        func record<T>(level: Int32, type: Int32, value: T) -> [UInt8] {
            var header = cmsghdr()
            header.cmsg_level = level
            header.cmsg_type = type
            header.cmsg_len = socklen_t(MemoryLayout<cmsghdr>.size + MemoryLayout<T>.size)
            return withUnsafeBytes(of: header, Array.init) + withUnsafeBytes(of: value, Array.init)
        }
        var link = sockaddr_dl()
        link.sdl_index = 7
        let interface = record(level: IPPROTO_IP, type: 20, value: link)
        let timestamp = record(level: SOL_SOCKET, type: SCM_TIMESTAMP, value: timeval(tv_sec: 120, tv_usec: 250_000))
        for var bytes in [interface + timestamp, timestamp + interface, interface, Array(interface.prefix(13))] {
            let count = bytes.count
            let result = bytes.withUnsafeMutableBytes { control in
                var message = msghdr()
                message.msg_control = control.baseAddress
                message.msg_controllen = socklen_t(control.count)
                return DHCPUdpTransport.metadata(from: message)
            }
            try expectEqual(result.interface, count >= interface.count ? 7 : nil)
            try expectEqual(result.receivedAt, count > interface.count ? Date(timeIntervalSince1970: 120.25) : nil)
        }
    },
    TestCase(name: "DHCPServiceRunnerTests.discoverUsesLimitedBroadcastAndDoesNotEmitAssignedLease") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.254")
        )
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [discover])
        let runner = DHCPServiceRunner(config: config, transport: transport)

        var events: [HelperEvent] = []
        await runner.start { event in
            events.append(event)
        }
        runner.stop()

        try expect(events.contains(.statusChanged(.running)), "Runner did not emit running status")
        try expect(events.contains(.logEvent("收到 Discover：3C:EC:EF:12:34:56")), "Runner did not emit Discover log")
        try expect(events.contains(.logEvent("已发送 Offer：3C:EC:EF:12:34:56 -> 192.168.8.50")), "Runner did not emit Offer log")
        try expect(
            !events.contains { if case .leaseAssigned = $0 { return true }; return false },
            "OFFER is not an assigned lease and must not update the assigned list"
        )
        try expectEqual(transport.sentPackets.count, 1)
        try expectEqual(transport.sentDestinations.first?.description, "255.255.255.255")
    },
    TestCase(name: "DHCPServiceRunnerTests.runnerEmitsAckAndNakLogs") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020305,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x57],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50]
            ]
        ).encode()
        let staleRequest = DHCPPacket(
            op: 1,
            transactionId: 0x01020306,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x58],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 200]
            ]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [request, staleRequest])
        let runner = DHCPServiceRunner(config: config, transport: transport)

        var events: [HelperEvent] = []
        await runner.start { event in
            events.append(event)
        }
        runner.stop()

        try expect(events.contains(.logEvent("已发送 ACK：3C:EC:EF:12:34:57 -> 192.168.8.50")), "Runner did not emit ACK log")
        try expect(events.contains(.logEvent("已发送 NAK：3C:EC:EF:12:34:58，请求地址 192.168.8.200 不在地址池内")), "Runner did not emit NAK log")
        try expectEqual(transport.sentPackets.count, 2)
        let assignedLeaseEvents = events.compactMap { event -> DHCPLease? in
            if case .leaseAssigned(let lease) = event { return lease }
            return nil
        }
        try expectEqual(assignedLeaseEvents.count, 1)
        try expectEqual(assignedLeaseEvents.first?.state, .acknowledged)
        try expectEqual(transport.sentDestinations.map(\.description), ["255.255.255.255", "255.255.255.255"])
    },
    TestCase(name: "DHCPServiceRunnerTests.reusesSeededLeaseForSameMacAcrossRestart") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let seed = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:57",
            assignedAddress: try IPv4Address("192.168.8.55"),
            assignedAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date().addingTimeInterval(600),
            state: .acknowledged
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020305,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x57],
            clientIPAddress: try IPv4Address("192.168.8.55"),
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue]]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [request])
        let runner = DHCPServiceRunner(config: config, transport: transport, retainedLeases: [seed])

        var events: [HelperEvent] = []
        await runner.start { event in
            events.append(event)
        }
        runner.stop()

        let assignedLeaseEvents = events.compactMap { event -> DHCPLease? in
            if case .leaseAssigned(let lease) = event { return lease }
            return nil
        }
        try expectEqual(assignedLeaseEvents.first?.assignedAddress.description, "192.168.8.55")
    },
    TestCase(name: "DHCPServiceRunnerTests.configuresServerAddressBeforeOpeningTransport") {
        let config = DHCPConfig(
            interfaceId: "en7",
            serverAddress: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("10.10.10.101"),
            poolEnd: try IPv4Address("10.10.10.254")
        )
        let recorder = RunnerOperationRecorder()
        let transport = FakeDHCPTransport(inboundPackets: [], operationRecorder: recorder)
        let configurator = RecordingInterfaceAddressConfigurator(operationRecorder: recorder)
        let runner = DHCPServiceRunner(config: config, transport: transport, interfaceAddressConfigurator: configurator)

        await runner.start { _ in }
        runner.stop()

        try expectEqual(recorder.snapshot(), [
            "address:en7:10.10.10.100:255.255.255.0",
            "open:en7"
        ])
    },
    TestCase(name: "DHCPUdpTransportTests.openFailureClosesCreatedSocket") {
        let transport = DHCPUdpTransport()
        let descriptorsBefore = openFileDescriptorCount()
        var didThrow = false

        do {
            try transport.open(interfaceId: "definitely-missing-interface")
        } catch {
            didThrow = true
        }
        let descriptorsAfter = openFileDescriptorCount()
        transport.close()

        try expect(didThrow, "Opening on a missing interface should fail")
        try expectEqual(
            descriptorsAfter,
            descriptorsBefore,
            "A socket created before a later open failure must be closed"
        )
    },
    TestCase(name: "DHCPServiceRunnerTests.renewingRequestUsesClientIPAddressAsReplyDestination") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        var requestPacket = DHCPPacket(
            op: 1,
            transactionId: 0x01020305,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x57],
            clientIPAddress: try IPv4Address("192.168.8.55"),
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue]]
        )
        let transport = FakeDHCPTransport(inboundPackets: [requestPacket.encode()])
        let runner = DHCPServiceRunner(config: config, transport: transport)

        await runner.start { _ in }
        runner.stop()

        try expectEqual(transport.sentPackets.count, 1)
        try expectEqual(transport.sentDestinations.first?.description, "192.168.8.55")
    },
    TestCase(name: "DHCPServiceRunnerTests.nakIsBroadcastEvenWhenUnknownClientHasClientIPAddress") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020307,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x70],
            clientIPAddress: try IPv4Address("192.168.8.200"),
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue]]
        )
        let transport = FakeDHCPTransport(inboundPackets: [request.encode()])
        let runner = DHCPServiceRunner(config: config, transport: transport)

        await runner.start { _ in }
        runner.stop()

        try expectEqual(transport.sentPackets.count, 1)
        try expectEqual(try replyMessageType(transport.sentPackets[0]), .nak)
        try expectEqual(transport.sentDestinations.first?.description, "255.255.255.255")
    },
    TestCase(name: "DHCPServiceRunnerTests.runnerSurvivesGarbageAndUnsupportedPackets") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        // A truncated packet, a server-origin OFFER, and a RELEASE all precede a
        // valid DISCOVER. None of the first three may stop the serve loop.
        let garbage: [UInt8] = [0x01, 0x02, 0x03]
        let offer = DHCPPacket(
            op: 2,
            transactionId: 0x0A,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x59],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.offer.rawValue]]
        ).encode()
        let release = DHCPPacket(
            op: 1,
            transactionId: 0x0B,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x5A],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.release.rawValue]]
        ).encode()
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x0C,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [garbage, offer, release, discover])
        let runner = DHCPServiceRunner(config: config, transport: transport)

        var events: [HelperEvent] = []
        await runner.start { event in
            events.append(event)
        }
        runner.stop()

        // The DISCOVER after the noise must still produce an Offer, proving the
        // loop kept running.
        try expect(
            events.contains(.logEvent("已发送 Offer：3C:EC:EF:12:34:56 -> 192.168.8.50")),
            "Runner must keep serving after garbage/unsupported packets"
        )
        // No error status should ever be emitted.
        try expect(
            !events.contains { if case .statusChanged(.error) = $0 { return true }; return false },
            "Runner must not enter error state on bad packets"
        )
    },
    TestCase(name: "DHCPServiceRunnerTests.skipsARPConflictBeforeOffer") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.52")
        )
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x02030405,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x60],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [discover])
        let conflictProbe = StubAddressConflictProbe(inUse: ["192.168.8.50"])
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            addressConflictProbe: conflictProbe
        )

        var events: [HelperEvent] = []
        await runner.start { events.append($0) }
        runner.stop()

        try expectEqual(conflictProbe.addresses, ["192.168.8.50", "192.168.8.51"])
        try expectEqual(conflictProbe.interfaceIds, ["en5", "en5"])
        try expectEqual(transport.sentPackets.count, 1)
        try expectEqual(try replyYourAddress(transport.sentPackets[0]).description, "192.168.8.51")
        try expect(
            events.contains(.logEvent("ARP 冲突：192.168.8.50 已被占用，已隔离并尝试下一个地址")),
            "The rejected address should be explained in the service log"
        )
        try expect(
            events.contains(.logEvent("已发送 Offer：3C:EC:EF:12:34:60 -> 192.168.8.51")),
            "The next safe address should be offered"
        )
    },
    TestCase(name: "DHCPServiceRunnerTests.sendsNoOfferWhenEveryAddressHasARPConflict") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.51")
        )
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x02030406,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x61],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [discover])
        let conflictProbe = StubAddressConflictProbe(inUse: ["192.168.8.50", "192.168.8.51"])
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            addressConflictProbe: conflictProbe
        )

        await runner.start { _ in }
        runner.stop()

        try expectEqual(conflictProbe.addresses, ["192.168.8.50", "192.168.8.51"])
        try expectEqual(transport.sentPackets.count, 0, "No occupied address may be offered")
    },
    TestCase(name: "DHCPServiceRunnerTests.sendsNoOfferWhenConflictProbeFails") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.51")
        )
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x02030410,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x71],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [discover])
        let conflictProbe = StubAddressConflictProbe(
            inUse: [],
            failure: .interfaceUnavailable("en5")
        )
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            addressConflictProbe: conflictProbe
        )
        var events: [HelperEvent] = []

        await runner.start { events.append($0) }
        runner.stop()

        try expectEqual(transport.sentPackets.count, 0, "An indeterminate address must never be offered")
        try expect(
            events.contains { if case .logEvent(let message) = $0 { return message.contains("冲突探测失败") }; return false },
            "Probe failure should be visible in the service log"
        )
    },
    TestCase(name: "DHCPServiceRunnerTests.reusesVerifiedOfferForSelectingAck") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let hardwareAddress: [UInt8] = [0x3c, 0xec, 0xef, 0x12, 0x34, 0x62]
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x02030407,
            clientHardwareAddress: hardwareAddress,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        ).encode()
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x02030408,
            clientHardwareAddress: hardwareAddress,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50],
                DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 1]
            ]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [discover, request])
        let conflictProbe = StubAddressConflictProbe(inUse: [])
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            addressConflictProbe: conflictProbe
        )

        await runner.start { _ in }
        runner.stop()

        try expectEqual(conflictProbe.addresses, ["192.168.8.50"], "A verified OFFER must not be probed again before ACK")
        try expectEqual(transport.sentPackets.count, 2)
        try expectEqual(try replyMessageType(transport.sentPackets[1]), .ack)
    },
    TestCase(name: "DHCPServiceRunnerTests.naksDirectRequestWhenAddressHasARPConflict") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x02030409,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x63],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50]
            ]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [request])
        let conflictProbe = StubAddressConflictProbe(inUse: ["192.168.8.50"])
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            addressConflictProbe: conflictProbe
        )
        var events: [HelperEvent] = []

        await runner.start { events.append($0) }
        runner.stop()

        try expectEqual(conflictProbe.addresses, ["192.168.8.50"])
        try expectEqual(transport.sentPackets.count, 1)
        try expectEqual(try replyMessageType(transport.sentPackets[0]), .nak)
        try expect(
            !events.contains { if case .leaseAssigned = $0 { return true }; return false },
            "A conflicted direct request must not emit an assigned lease"
        )
    },
    TestCase(name: "DHCPServiceRunnerTests.sendsNoAckWhenConflictProbeFails") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x02030411,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x72],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50]
            ]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [request])
        let conflictProbe = StubAddressConflictProbe(
            inUse: [],
            failure: .interfaceUnavailable("en5")
        )
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            addressConflictProbe: conflictProbe
        )
        var events: [HelperEvent] = []

        await runner.start { events.append($0) }
        runner.stop()

        try expectEqual(transport.sentPackets.count, 0, "An indeterminate address must never be acknowledged")
        try expect(
            !events.contains { if case .leaseAssigned = $0 { return true }; return false },
            "Probe failure must not publish an assigned lease"
        )
    },
    TestCase(name: "DHCPServiceRunnerTests.probeFailureDoesNotCommitLeaseBeforeRetry") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x02030412,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x73],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50]
            ]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [request, request])
        let conflictProbe = StubAddressConflictProbe(
            inUse: [],
            failure: .interfaceUnavailable("en5")
        )
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            addressConflictProbe: conflictProbe
        )

        await runner.start { _ in }
        runner.stop()

        try expectEqual(
            conflictProbe.addresses,
            ["192.168.8.50", "192.168.8.50"],
            "A failed probe must leave no acknowledged lease that can bypass the retry probe"
        )
        try expectEqual(
            transport.sentPackets.count,
            0,
            "Repeated requests must remain unanswered while conflict status is indeterminate"
        )
    },
    TestCase(name: "DHCPServiceRunnerTests.probesRestoredBindingOnceAndReusesLiveRenewal") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let seed = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:64",
            assignedAddress: try IPv4Address("192.168.8.55"),
            assignedAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date().addingTimeInterval(600),
            state: .acknowledged
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x0203040A,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x64],
            clientIPAddress: try IPv4Address("192.168.8.55"),
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue]]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [request, request])
        let conflictProbe = StubAddressConflictProbe(inUse: [])
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            retainedLeases: [seed],
            addressConflictProbe: conflictProbe
        )

        await runner.start { _ in }
        runner.stop()

        try expectEqual(conflictProbe.addresses, ["192.168.8.55"], "Only the initial restored binding needs verification")
        try expectEqual(try transport.sentPackets.map(replyMessageType), [.ack, .ack])
    },
    TestCase(name: "DHCPServiceRunnerTests.clientIdentifierPreventsFalseARPConflictAfterMacChange") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let clientIdentifier = "01:DE:AD:BE:EF:00:01"
        let seed = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:64",
            assignedAddress: try IPv4Address("192.168.8.55"),
            assignedAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date().addingTimeInterval(600),
            state: .acknowledged,
            clientIdentifier: clientIdentifier
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x0203040B,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x99],
            clientIPAddress: try IPv4Address("192.168.8.55"),
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.clientIdentifier.rawValue: [1, 0xDE, 0xAD, 0xBE, 0xEF, 0, 1]
            ]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [request])
        let snapshots = ARPSnapshotSequence(["", "? (192.168.8.55) at 3c:ec:ef:12:34:99 on en5 ifscope [ethernet]"])
        let conflictProbe = ARPAddressConflictProbe(
            neighborTableReader: { _ in snapshots.next() }, probeTrigger: { _, _ in },
            sleeper: { _ in }, neighborEntryRemover: { _, _ in }
        )
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            retainedLeases: [seed],
            addressConflictProbe: conflictProbe
        )

        await runner.start { _ in }
        runner.stop()

        try expectEqual(try replyYourAddress(transport.sentPackets[0]), seed.assignedAddress)
        try expectEqual(transport.sentPackets.count, 1)
        try expectEqual(try replyMessageType(transport.sentPackets[0]), .ack)
    },
    TestCase(name: "DHCPServiceRunnerTests.verifiedOfferCacheRemovesExpiredEntries") {
        let now = Date(timeIntervalSince1970: 1_000)
        let firstAddress = try IPv4Address("192.168.8.50")
        let secondAddress = try IPv4Address("192.168.8.51")
        var cache = VerifiedOfferCache()
        cache.record(identity: "first", address: firstAddress, expiresAt: now.addingTimeInterval(15))
        cache.record(identity: "second", address: secondAddress, expiresAt: now.addingTimeInterval(30))

        let removedCount = cache.removeExpired(at: now.addingTimeInterval(16))

        try expectEqual(removedCount, 1)
        try expect(
            !cache.contains(identity: "first", address: firstAddress, at: now.addingTimeInterval(16)),
            "Expired entries must not remain verified"
        )
        try expect(
            cache.contains(identity: "second", address: secondAddress, at: now.addingTimeInterval(16)),
            "Unexpired entries must be retained"
        )
    },
    TestCase(name: "DHCPServiceRunnerTests.expiredVerifiedOfferIsProbedAgainUsingInjectedClock") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let firstDiscover = DHCPPacket(
            op: 1,
            transactionId: 0x02030420,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x80],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        ).encode()
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x02030421,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x80],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50],
                DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 1]
            ]
        ).encode()
        let clock = RunnerClock()
        let conflictProbe = StubAddressConflictProbe(inUse: [])
        let transport = FakeDHCPTransport(inboundPackets: [firstDiscover, request])
        transport.beforeReceive = { remaining in if remaining == 1 { clock.advance(16) } }
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            addressConflictProbe: conflictProbe,
            clock: { clock.now() }
        )

        await runner.start { _ in }
        runner.stop()

        try expectEqual(conflictProbe.addresses, ["192.168.8.50", "192.168.8.50"])
        try expectEqual(transport.sentPackets.count, 2)
        try expectEqual(try replyMessageType(transport.sentPackets[1]), .ack)
    },
    TestCase(name: "DHCPServiceRunnerTests.receiveErrorsUseBoundedBackoff") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let transport = FakeDHCPTransport(inboundPackets: [], receiveFailures: 9)
        let backoffs = RunnerBackoffRecorder()
        let runner = DHCPServiceRunner(
            config: config,
            transport: transport,
            sleeper: { nanoseconds in
                await backoffs.append(nanoseconds)
            }
        )

        await runner.start { _ in }
        runner.stop()

        try await expectEqual(backoffs.snapshot(), [
            10_000_000,
            20_000_000,
            40_000_000,
            80_000_000,
            160_000_000,
            320_000_000,
            640_000_000,
            1_000_000_000,
            1_000_000_000
        ])
    },
    TestCase(name: "DHCPServiceRunnerTests.encodedReplyMeetsBootpMinimumLength") {
        let packet = DHCPPacket.reply(
            transactionId: 0x01020304,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: try IPv4Address("192.168.8.50"),
            serverIPAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            leaseSeconds: 60,
            messageType: .offer
        ).encode()
        try expect(packet.count >= 300, "Encoded DHCP reply must be padded to the 300-byte BOOTP minimum")
        try expectEqual(packet[2], 6)
    }
]

private final class FakeDHCPTransport: DHCPTransport {
    var inboundPackets: [[UInt8]]
    var beforeReceive: ((Int) -> Void)?
    var sentPackets: [[UInt8]] = []
    var sentDestinations: [IPv4Address] = []
    private let operationRecorder: RunnerOperationRecorder?
    private var receiveFailures: Int

    init(
        inboundPackets: [[UInt8]],
        operationRecorder: RunnerOperationRecorder? = nil,
        receiveFailures: Int = 0
    ) {
        self.inboundPackets = inboundPackets
        self.operationRecorder = operationRecorder
        self.receiveFailures = receiveFailures
    }

    func open(interfaceId: String) throws {
        operationRecorder?.append("open:\(interfaceId)")
    }

    func receive() async throws -> [UInt8]? {
        if receiveFailures > 0 {
            receiveFailures -= 1
            throw RunnerTransportTestError.receiveFailed
        }
        beforeReceive?(inboundPackets.count)
        return inboundPackets.isEmpty ? nil : inboundPackets.removeFirst()
    }

    func send(_ packet: [UInt8], to destination: IPv4Address) throws {
        sentPackets.append(packet)
        sentDestinations.append(destination)
    }

    func close() {}
}

private enum RunnerTransportTestError: Error {
    case receiveFailed
}

private final class RunnerClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_000)

    func advance(_ seconds: TimeInterval) { lock.withLock { time.addTimeInterval(seconds) } }
    func now() -> Date { lock.withLock { time } }
}

private actor RunnerBackoffRecorder {
    private var nanoseconds: [UInt64] = []

    func append(_ value: UInt64) {
        nanoseconds.append(value)
    }

    func snapshot() -> [UInt64] {
        nanoseconds
    }
}

private struct RecordingInterfaceAddressConfigurator: DHCPInterfaceAddressConfiguring {
    let operationRecorder: RunnerOperationRecorder

    func ensureAddress(_ address: IPv4Address, subnetMask: IPv4Address, on interfaceId: String) throws {
        operationRecorder.append("address:\(interfaceId):\(address.description):\(subnetMask.description)")
    }
}

private final class RunnerOperationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var operations: [String] = []

    func append(_ operation: String) {
        lock.lock()
        defer { lock.unlock() }
        operations.append(operation)
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return operations
    }
}

private final class StubAddressConflictProbe: DHCPAddressConflictProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let inUse: Set<String>
    private let failure: DHCPAddressConflictProbeError?
    private var calls: [(address: String, interfaceId: String)] = []

    init(inUse: Set<String>, failure: DHCPAddressConflictProbeError? = nil) {
        self.inUse = inUse
        self.failure = failure
    }

    func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool {
        let inUse = recordAndCheck(address: address, interfaceId: interfaceId)
        if let failure {
            throw failure
        }
        return inUse
    }

    private func recordAndCheck(address: IPv4Address, interfaceId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        calls.append((address.description, interfaceId))
        return inUse.contains(address.description)
    }

    var addresses: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls.map(\.address)
    }

    var interfaceIds: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls.map(\.interfaceId)
    }
}

func replyYourAddress(_ packet: [UInt8]) throws -> IPv4Address {
    guard packet.count >= 20 else {
        throw TestFailure.failed("DHCP reply is too short to contain yiaddr")
    }
    let rawValue = packet[16...19].reduce(UInt32(0)) { value, byte in
        (value << 8) | UInt32(byte)
    }
    return IPv4Address(rawValue: rawValue)
}

func replyMessageType(_ packet: [UInt8]) throws -> DHCPMessageType {
    guard packet.count > 240 else {
        throw TestFailure.failed("DHCP reply is too short to contain options")
    }
    var index = 240
    while index < packet.count {
        let code = packet[index]
        index += 1
        if code == 255 { break }
        if code == 0 { continue }
        guard index < packet.count else { break }
        let length = Int(packet[index])
        index += 1
        guard index + length <= packet.count else { break }
        if code == DHCPOptionCode.messageType.rawValue,
           length == 1,
           let messageType = DHCPMessageType(rawValue: packet[index]) {
            return messageType
        }
        index += length
    }
    throw TestFailure.failed("DHCP reply has no message type option")
}

private func openFileDescriptorCount() -> Int {
    (0..<Int(getdtablesize())).reduce(into: 0) { count, descriptor in
        if fcntl(Int32(descriptor), F_GETFD) != -1 || errno != EBADF {
            count += 1
        }
    }
}
