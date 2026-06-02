import DHCPToolAppCore
import DHCPToolShared

let statusPresentationTests: [TestCase] = [
    TestCase(name: "StatusPresentationTests.mapsServiceStatusToChineseLabels") {
        try expectEqual(ServiceStatusPresentation(status: .stopped).title, "未运行")
        try expectEqual(ServiceStatusPresentation(status: .starting).title, "启动中")
        try expectEqual(ServiceStatusPresentation(status: .running).title, "运行中")
        try expectEqual(ServiceStatusPresentation(status: .stopping).title, "停止中")
        try expectEqual(ServiceStatusPresentation(status: .error("失败")).title, "错误")
    },
    TestCase(name: "StatusPresentationTests.runningStatusUsesPrimaryActionTone") {
        let presentation = ServiceStatusPresentation(status: .running)

        try expectEqual(presentation.symbolName, "antenna.radiowaves.left.and.right")
        try expectEqual(presentation.tone, .success)
    }
]
