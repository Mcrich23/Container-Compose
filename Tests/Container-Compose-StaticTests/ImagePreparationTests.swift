import Testing
import Yams
@testable import ContainerComposeCore

struct ImagePreparationTests {
    enum PullFailure: Error { case unavailable }

    @Test(arguments: [nil, "missing", "if_not_present"] as [String?])
    func failedPullBuilds(policy: String?) async throws {
        for cached in [false, true] {
            let service = try YAMLDecoder().decode(Service.self, from:
                "image: example:latest\nbuild: .\n" + (policy.map { "pull_policy: \($0)\n" } ?? ""))
            var calls: [String] = []
            let result = try await ComposeUp.prepareServiceImage(service, serviceName: "app", rebuild: false,
                isLocal: { _ in cached },
                pull: { _ in calls.append("pull"); throw PullFailure.unavailable },
                build: { _, force in calls.append("build:\(force)"); return "built" })
            #expect(result == "built")
            #expect(calls == ["pull", "build:true"])
        }
    }

    @Test(arguments: ["always", "never", "build"])
    func otherPolicies(policy: String) async throws {
        let service = try YAMLDecoder().decode(Service.self, from:
            "image: example:latest\nbuild: .\npull_policy: \(policy)\n")
        var calls: [String] = []
        do {
            _ = try await ComposeUp.prepareServiceImage(service, serviceName: "app", rebuild: false,
                isLocal: { _ in true },
                pull: { _ in calls.append("pull"); throw PullFailure.unavailable },
                build: { _, force in calls.append("build:\(force)"); return "built" })
            #expect(policy != "always")
        } catch is PullFailure {
            #expect(policy == "always")
        }
        #expect(calls == (policy == "always" ? ["pull"] : policy == "build" ? ["build:true"] : []))
    }

    @Test func cancelledPullDoesNotStartBuild() async throws {
        let service = try YAMLDecoder().decode(Service.self, from: "image: example:latest\nbuild: .")
        await #expect(throws: CancellationError.self) {
            try await ComposeUp.prepareServiceImage(service, serviceName: "app", rebuild: false,
                isLocal: { _ in false }, pull: { _ in throw CancellationError() },
                build: { _, _ in Issue.record("Unexpected fallback build"); return "built" })
        }
    }
}
