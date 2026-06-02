import Foundation

public enum BMCFingerprint: Sendable {
    public static func identify(texts: [String?]) -> String? {
        let normalized = texts
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")

        guard !normalized.isEmpty else {
            return nil
        }

        let rules: [(hint: String, tokens: [String])] = [
            ("Dell iDRAC", ["idrac", "integrated dell remote access controller", "dell remote access"]),
            ("HPE iLO", ["ilo", "integrated lights-out", "hpe ilo", "hp ilo"]),
            ("Lenovo XClarity / IMM", ["xclarity", "imm2", "integrated management module", "lenovo bmc"]),
            ("H3C HDM", [" hdm", "h3c hdm", "new h3c"]),
            ("Huawei iBMC", ["ibmc", "huawei bmc", "huawei"]),
            ("xFusion iBMC", ["xfusion", "super fusion"]),
            ("Inspur BMC", ["inspur", "langchao"]),
            ("PowerLeader BMC", ["powerleader", "baode"]),
            ("Supermicro IPMI", ["supermicro", "super micro"]),
            ("IPMI / BMC", ["ipmi", "baseboard management controller", "bmc"])
        ]

        return rules.first { rule in
            rule.tokens.contains { token in
                normalized.contains(token)
            }
        }?.hint
    }
}
