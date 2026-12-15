import Foundation

@objc public protocol DHCPHelperXPC {
    func start(_ requestData: Data, withReply reply: @escaping (Data) -> Void)
    func stop(_ requestData: Data, withReply reply: @escaping (Data) -> Void)
}

@objc public protocol DHCPHelperClientXPC {
    func helperEvent(_ eventData: Data)
}
