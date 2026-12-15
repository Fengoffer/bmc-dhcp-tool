import Foundation

public enum HelperClientAuthorizationDecision: Equatable, Sendable {
    case requireCodeSigningRequirement(String)
    case rejectMissingTeamIdentifier
}

public enum HelperClientAuthorizationPolicy {
    public static func decision(
        teamIdentifier: String?,
        overrideRequirement: String?
    ) -> HelperClientAuthorizationDecision {
        if let overrideRequirement = normalized(overrideRequirement) {
            return .requireCodeSigningRequirement(overrideRequirement)
        }
        guard let teamIdentifier = normalized(teamIdentifier) else {
            return .rejectMissingTeamIdentifier
        }
        return .requireCodeSigningRequirement(
            "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
        )
    }

    private static func normalized(_ value: String?) -> String? {
        let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized?.isEmpty == false ? normalized : nil
    }
}
