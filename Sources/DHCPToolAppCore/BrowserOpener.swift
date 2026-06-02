import Foundation
import DHCPToolShared

public protocol BrowserOpening {
    func url(for address: IPv4Address) -> URL?
}

public struct BrowserOpener: BrowserOpening {
    public init() {}

    public func url(for address: IPv4Address) -> URL? {
        URL(string: "http://\(address.description)/")
    }
}

