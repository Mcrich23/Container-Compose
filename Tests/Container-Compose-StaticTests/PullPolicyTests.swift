import Testing
import Yams
@testable import ContainerComposeCore

@Suite("Pull policies")
struct PullPolicyTests {
    @Test func decisions() {
        #expect(PullPolicy.always.shouldPull(image: "app:1", local: true))
        #expect(!PullPolicy.never.shouldPull(image: "app:1", local: false))
        #expect(!PullPolicy.build.shouldPull(image: "app:1", local: false))
        for policy in [PullPolicy.missing, .ifNotPresent] {
            #expect(!policy.shouldPull(image: "app:1", local: true))
            #expect(policy.shouldPull(image: "app:1", local: false))
            #expect(policy.shouldPull(image: "localhost:5000/app", local: true))
            #expect(policy.shouldPull(image: "app:latest", local: true))
            #expect(!policy.shouldPull(image: "app@sha256:abc", local: true))
        }
    }
    @Test func decoding() throws {
        for value in ["always", "never", "missing", "if_not_present", "build"] {
            let service = try YAMLDecoder().decode(Service.self, from: "image: app:1\npull_policy: \(value)\n")
            #expect(service.pull_policy?.rawValue == value)
        }
        for value in ["latest", "daily", "weekly", "every_12h", "invalid"] {
            #expect(throws: (any Error).self) {
                try YAMLDecoder().decode(Service.self, from: "image: app:1\npull_policy: \(value)\n")
            }
        }
    }

    @Test func pullOverridesServicePolicy() throws {
        let service = try YAMLDecoder().decode(Service.self, from: "image: app:1\npull_policy: never")
        let plain = try YAMLDecoder().decode(Service.self, from: "image: app:1")
        let defaults = try ComposePull.parse([])
        #expect(defaults.effectivePolicy(for: service) == .never)
        #expect(defaults.effectivePolicy(for: plain) == .always)
        for value in ["always", "missing"] {
            let command = try ComposePull.parse(["--policy", value, "web"])
            #expect(command.effectivePolicy(for: service).rawValue == value)
            #expect(command.services == ["web"])
        }
    }

    @Test(arguments: ["always", "missing", "never"])
    func upOverridesServicePolicy(value: String) async throws {
        let service = try YAMLDecoder().decode(Service.self, from: "image: app:1\npull_policy: build\nbuild: .")
        let command = try ComposeUp.parse(["--pull=\(value)", "web"])
        #expect(command.pull?.rawValue == value)
        #expect(command.services == ["web"])
        var calls: [String] = []
        _ = try await ComposeUp.prepareServiceImage(
            service, serviceName: "web", rebuild: false, policyOverride: command.pull,
            isLocal: { _ in calls.append("local"); return true },
            pull: { _ in calls.append("pull") },
            build: { _, _ in calls.append("build"); return "built" })
        #expect(calls == (value == "always" ? ["pull"] : ["local"]))
    }

    @Test func rejectsUnsupportedOverrides() {
        for value in ["build", "if_not_present", "invalid"] {
            #expect(throws: (any Error).self) { try ComposeUp.parse(["--pull", value]) }
            #expect(throws: (any Error).self) { try ComposePull.parse(["--policy", value]) }
        }
        #expect(throws: (any Error).self) { try ComposePull.parse(["--policy", "never"]) }
    }
}
