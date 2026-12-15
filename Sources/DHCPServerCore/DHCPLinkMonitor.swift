import Foundation
@preconcurrency import SystemConfiguration

/// Observe only the serving interface. UI refreshes may coalesce down/up events.
public enum DHCPLinkMonitor {
    public typealias States = @Sendable (String) -> AsyncStream<Bool>

    public static let system: States = { interfaceId in
        AsyncStream { continuation in
            let queue = DispatchQueue(label: "com.dhcp-tool.link")
            let subscription = Subscription(interfaceId: interfaceId, continuation: continuation, queue: queue)
            var context = SCDynamicStoreContext(
                version: 0,
                info: Unmanaged.passUnretained(subscription).toOpaque(),
                retain: { info in
                    _ = Unmanaged<Subscription>.fromOpaque(info).retain()
                    return info
                },
                release: { Unmanaged<Subscription>.fromOpaque($0).release() },
                copyDescription: nil
            )
            let store = SCDynamicStoreCreate(nil, "DHCPTool.Link" as CFString, { store, _, info in
                guard let info else { return }
                Unmanaged<Subscription>.fromOpaque(info).takeUnretainedValue().sample(store)
            }, &context)
            let watching = store.map {
                SCDynamicStoreSetNotificationKeys($0, [subscription.key] as CFArray, nil)
                    && SCDynamicStoreSetDispatchQueue($0, queue)
            } ?? false
            continuation.onTermination = { _ in
                queue.async {
                    if watching, let store { SCDynamicStoreSetDispatchQueue(store, nil) }
                    subscription.stop()
                }
            }
            queue.async { subscription.sample(watching ? store : nil) }
        }
    }

    private final class Subscription: @unchecked Sendable {
        let interfaceId: String
        let key: CFString
        let continuation: AsyncStream<Bool>.Continuation
        private let queue: DispatchQueue
        private var timer: DispatchSourceTimer?
        private var stopped = false
        private var last: Bool?

        init(interfaceId: String, continuation: AsyncStream<Bool>.Continuation, queue: DispatchQueue) {
            self.queue = queue
            self.interfaceId = interfaceId
            self.key = "State:/Network/Interface/\(interfaceId)/Link" as CFString
            self.continuation = continuation
        }

        // Called only on the monitor's serial queue. Never interpret an unknown state as down.
        func sample(_ store: SCDynamicStore?) {
            guard !stopped else { return }
            let values = SCDynamicStoreCopyValue(store, key) as? [String: Any]
            let reported = values?[kSCPropNetLinkActive as String] as? Bool
            if store != nil, reported != nil {
                timer?.cancel()
                timer = nil
            } else if timer == nil {
                // Notification registration can succeed for a missing Link key.
                // Poll only until the selected adapter starts publishing state.
                let fallback = DispatchSource.makeTimerSource(queue: queue)
                fallback.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
                fallback.setEventHandler { [weak self] in self?.sample(store) }
                timer = fallback
                fallback.resume()
            }
            guard let active = reported ?? readMediaStatus(), active != last else { return }
            last = active
            continuation.yield(active)
        }

        func stop() {
            stopped = true
            timer?.cancel()
            timer = nil
        }

        private func readMediaStatus() -> Bool? {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
            process.arguments = [interfaceId]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                switch line.trimmingCharacters(in: .whitespaces) {
                case "status: active": return true
                case "status: inactive": return false
                default: continue
                }
            }
            return nil
        }
    }
}
