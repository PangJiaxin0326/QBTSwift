import Foundation

struct PackagingReadinessReport: Equatable, Sendable {
    var issues: [String]
    var warnings: [String]

    var isReadyForNotarization: Bool {
        issues.isEmpty
    }
}

struct PackagingReadinessAuditor {
    func audit(entitlements: [String: Bool], updateCheckEnabled: Bool) -> PackagingReadinessReport {
        var issues: [String] = []
        var warnings: [String] = []

        if entitlements["com.apple.security.app-sandbox"] != true {
            issues.append("App Sandbox entitlement is required for distribution.")
        }

        if entitlements["com.apple.security.network.client"] != true {
            issues.append("Network client entitlement is required for torrent and RSS traffic.")
        }

        if entitlements["com.apple.security.files.downloads.read-write"] != true {
            warnings.append("Downloads read-write entitlement is not enabled; user-selected save locations must be used.")
        }

        if updateCheckEnabled {
            warnings.append("Update checks need a signed, HTTPS distribution policy before release.")
        }

        return PackagingReadinessReport(issues: issues, warnings: warnings)
    }
}
