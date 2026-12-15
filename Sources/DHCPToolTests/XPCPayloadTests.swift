import Foundation
import DHCPToolShared

let xpcPayloadTests: [TestCase] = [
    TestCase(name: "XPCPayloadTests.encodesAndDecodesStartRequest") {
        let request = HelperStartRequest(config: DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.254"),
            releaseOnDisconnect: true
        ))

        let data = try XPCPayloadCodec.encode(request)
        let decoded = try XPCPayloadCodec.decode(HelperStartRequest.self, from: data)

        try expectEqual(decoded, request)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        try expect(object?["requestID"] as? String != nil, "Every start request needs a cancellation identity")
    },
    TestCase(name: "XPCPayloadTests.disconnectNotificationRoundTrips") {
        let data = try XPCPayloadCodec.encode(HelperEvent.leasesClearedOnDisconnect)
        try expectEqual(try XPCPayloadCodec.decode(HelperEvent.self, from: data), .leasesClearedOnDisconnect)
    },
    TestCase(name: "XPCPayloadTests.encodesLeaseEvent") {
        let event = HelperEvent.leaseAssigned(DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:56",
            assignedAddress: try IPv4Address("192.168.8.50"),
            assignedAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date(timeIntervalSince1970: 3700),
            state: .acknowledged
        ))

        let data = try XPCPayloadCodec.encode(event)
        let decoded = try XPCPayloadCodec.decode(HelperEvent.self, from: data)

        try expectEqual(decoded, event)
    }
]
