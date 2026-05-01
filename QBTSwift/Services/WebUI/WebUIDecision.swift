import Foundation

enum WebUIDecision: Equatable, Sendable {
    case blockedByCurrentScope(reason: String)

    static let current = WebUIDecision.blockedByCurrentScope(
        reason: "AGENTS.md marks WebUI/API as reference-only for v1; implement after explicit scope expansion."
    )
}
