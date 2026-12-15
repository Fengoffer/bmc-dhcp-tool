import Foundation
import DHCPToolShared
import BMCDiscoveryCore

public protocol BrowserOpening {
    func url(for address: IPv4Address) -> URL?
    func url(for result: DiscoveryResult) -> URL?
}

public struct BrowserOpener: BrowserOpening {
    public init() {}

    public func url(for address: IPv4Address) -> URL? {
        URL(string: "http://\(address.description)/")
    }

    /// Chooses the scheme based on how the device was discovered: an HTTPS-only
    /// BMC found on port 443 must open with `https://`, otherwise `http://`.
    public func url(for result: DiscoveryResult) -> URL? {
        let scheme: String
        if case .tcpPort(443) = result.source {
            scheme = "https"
        } else {
            scheme = "http"
        }
        return URL(string: "\(scheme)://\(result.ipAddress.description)/")
    }
}

