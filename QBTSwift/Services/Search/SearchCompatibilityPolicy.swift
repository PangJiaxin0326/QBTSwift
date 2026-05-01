import Foundation

struct SearchCompatibilityPolicy: Codable, Equatable, Sendable {
    var selectedProviderRuntime: SearchProviderRuntime
    var runtimePolicies: [SearchProviderRuntimePolicy]
    var retainedUpstreamCapabilities: [SearchCompatibilityCapability]
    var deferredUpstreamCapabilities: [SearchCompatibilityCapability]
    var blockers: [SearchCompatibilityBlocker]

    static let current = SearchCompatibilityPolicy(
        selectedProviderRuntime: .swiftNative,
        runtimePolicies: [
            SearchProviderRuntimePolicy(
                runtime: .swiftNative,
                status: .enabled,
                reason: "Swift-native providers keep search inside the Swift service boundary and avoid launching plugin code from the UI process."
            ),
            SearchProviderRuntimePolicy(
                runtime: .novaPython,
                status: .disabledByPolicy,
                reason: "Nova/Python execution is deferred until packaging, sandboxing, plugin trust, and adapter contracts are designed."
            )
        ],
        retainedUpstreamCapabilities: [
            SearchCompatibilityCapability(
                id: "provider-selection",
                title: "Provider selection",
                note: "Search requests can target enabled providers and categories."
            ),
            SearchCompatibilityCapability(
                id: "job-lifecycle",
                title: "Search job lifecycle",
                note: "Search jobs retain queued, running, finished, failed, and cancelled states."
            ),
            SearchCompatibilityCapability(
                id: "result-normalization",
                title: "Result normalization",
                note: "Results preserve title, size, seed/leech counts, provider identity, links, and dates."
            ),
            SearchCompatibilityCapability(
                id: "result-filtering-sorting",
                title: "Result filtering and sorting",
                note: "Search results can be filtered and sorted using qBittorrent-style table fields."
            )
        ],
        deferredUpstreamCapabilities: [
            SearchCompatibilityCapability(
                id: "nova-python-execution",
                title: "Nova Python execution",
                note: "Running upstream Nova Python plugins is disabled by policy."
            ),
            SearchCompatibilityCapability(
                id: "nova-plugin-discovery",
                title: "Nova plugin discovery",
                note: "Discovering installed or bundled Nova plugins is deferred."
            ),
            SearchCompatibilityCapability(
                id: "nova-plugin-management",
                title: "Nova plugin management",
                note: "Installing, updating, and deleting Nova plugins is deferred."
            ),
            SearchCompatibilityCapability(
                id: "nova-engine-adapter",
                title: "Nova engine adapter",
                note: "Mapping Nova script output and errors into Swift search results is deferred."
            )
        ],
        blockers: [
            SearchCompatibilityBlocker(
                id: "python-runtime-packaging",
                title: "Python runtime packaging",
                detail: "The app does not yet define how Python is bundled, discovered, or versioned on supported macOS releases."
            ),
            SearchCompatibilityBlocker(
                id: "sandboxed-process-execution",
                title: "Sandboxed process execution",
                detail: "Launching plugin processes needs a macOS sandbox, entitlement, and cancellation policy."
            ),
            SearchCompatibilityBlocker(
                id: "plugin-trust",
                title: "Plugin trust",
                detail: "Downloaded or user-installed search plugins need trust, signing, update, and consent rules."
            ),
            SearchCompatibilityBlocker(
                id: "nova-adapter-contract",
                title: "Nova adapter contract",
                detail: "The Swift search service does not yet have a stable adapter contract for Nova input, output, and errors."
            )
        ]
    )

    var usesSwiftNativeProviders: Bool {
        selectedProviderRuntime == .swiftNative
    }

    var allowsNovaPythonExecution: Bool {
        runtimePolicies.contains { policy in
            policy.runtime == .novaPython && policy.status == .enabled
        }
    }

    func status(for runtime: SearchProviderRuntime) -> SearchProviderRuntimeStatus? {
        runtimePolicies.first { $0.runtime == runtime }?.status
    }

    func allows(_ runtime: SearchProviderRuntime) -> Bool {
        status(for: runtime) == .enabled
    }
}

enum SearchProviderRuntime: String, Codable, Equatable, Hashable, Sendable {
    case swiftNative
    case novaPython
}

enum SearchProviderRuntimeStatus: String, Codable, Equatable, Sendable {
    case enabled
    case disabledByPolicy
}

struct SearchProviderRuntimePolicy: Codable, Equatable, Identifiable, Sendable {
    var runtime: SearchProviderRuntime
    var status: SearchProviderRuntimeStatus
    var reason: String

    var id: SearchProviderRuntime { runtime }
}

struct SearchCompatibilityCapability: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var note: String
}

struct SearchCompatibilityBlocker: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var detail: String
}
