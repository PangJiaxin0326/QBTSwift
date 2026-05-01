import Foundation
import Testing
@testable import QBTSwift

struct SearchCompatibilityPolicyTests {
    @Test func currentPolicyUsesSwiftNativeProvidersAndDisablesNovaPython() throws {
        let policy = SearchCompatibilityPolicy.current
        let swiftNativePolicy = try #require(policy.runtimePolicies.first { $0.runtime == .swiftNative })
        let novaPythonPolicy = try #require(policy.runtimePolicies.first { $0.runtime == .novaPython })

        #expect(policy.selectedProviderRuntime == .swiftNative)
        #expect(policy.usesSwiftNativeProviders == true)
        #expect(policy.allowsNovaPythonExecution == false)
        #expect(policy.status(for: .swiftNative) == .enabled)
        #expect(policy.status(for: .novaPython) == .disabledByPolicy)
        #expect(policy.allows(.swiftNative))
        #expect(policy.allows(.novaPython) == false)
        #expect(swiftNativePolicy.status == .enabled)
        #expect(swiftNativePolicy.reason == "Swift-native providers keep search inside the Swift service boundary and avoid launching plugin code from the UI process.")
        #expect(novaPythonPolicy.status == .disabledByPolicy)
        #expect(novaPythonPolicy.reason == "Nova/Python execution is deferred until packaging, sandboxing, plugin trust, and adapter contracts are designed.")
    }

    @Test func currentPolicyRecordsRetainedDeferredCapabilitiesAndBlockers() {
        let policy = SearchCompatibilityPolicy.current

        #expect(policy.retainedUpstreamCapabilities.map(\.id) == [
            "provider-selection",
            "job-lifecycle",
            "result-normalization",
            "result-filtering-sorting"
        ])
        #expect(policy.deferredUpstreamCapabilities.map(\.id) == [
            "nova-python-execution",
            "nova-plugin-discovery",
            "nova-plugin-management",
            "nova-engine-adapter"
        ])
        #expect(policy.blockers.map(\.id) == [
            "python-runtime-packaging",
            "sandboxed-process-execution",
            "plugin-trust",
            "nova-adapter-contract"
        ])
    }

    @Test func currentPolicyRoundTripsThroughCodable() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        let data = try encoder.encode(SearchCompatibilityPolicy.current)
        let decoded = try JSONDecoder().decode(SearchCompatibilityPolicy.self, from: data)

        #expect(decoded == SearchCompatibilityPolicy.current)
    }
}
