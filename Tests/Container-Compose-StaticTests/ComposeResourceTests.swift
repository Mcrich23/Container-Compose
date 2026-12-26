import Testing
import Yams
@testable import ContainerComposeCore

struct ComposeResourceTests {
    @Test func ownershipRequiresBothLabels() {
        #expect(!ComposeResources.owns(["com.docker.compose.project": "app"], project: "app"))
        #expect(ComposeResources.owns(ComposeResources.labels(project: "app"), project: "app"))
        #expect(!ComposeResources.owns(ComposeResources.labels(project: "other"), project: "app"))
    }

    @Test func networkNamesMatchCreationAndAttachment() throws {
        #expect(ComposeResources.networkName("default", config: nil, project: "app") == "app_default")
        let external = try YAMLDecoder().decode(Network.self, from: "external: true")
        #expect(ComposeResources.networkName("shared", config: external, project: "app") == "shared")
        let explicit = try YAMLDecoder().decode(Network.self, from: "name: custom")
        #expect(ComposeResources.networkName("net", config: explicit, project: "app") == "custom")
    }

    @Test func signalsDecodeAndValidate() throws {
        for value in ["SIGUSR1", "USR1", "10"] {
            let service = try YAMLDecoder().decode(Service.self, from: "image: alpine\nstop_signal: '\(value)'")
            #expect(ComposeStopOptions.resolve(for: service).signal == value)
        }
        for value in ["INVALID", "0", "999", ""] {
            #expect(throws: (any Error).self) {
                _ = try YAMLDecoder().decode(Service.self, from: "image: alpine\nstop_signal: '\(value)'")
            }
        }
    }

    @Test("Volume selection protects shared and inactive services even without containers")
    func volumeSelection() throws {
        let compose = try YAMLDecoder().decode(DockerCompose.self, from: """
            services:
              web:
                image: alpine
                volumes: ["cache:/cache", "shared:/shared", "./local:/bind", "/tmp"]
              db:
                image: alpine
                profiles: [database]
                volumes: ["data:/data", "alias:/shared"]
            volumes:
              cache:
              shared: {name: common}
              alias: {name: common}
              data:
              unused:
            """)
        func selection(_ services: Set<String>, wholeProject: Bool) -> ComposeResources.VolumeSelection {
            .init(compose: compose, projectName: "p", selectedServices: services, wholeProject: wholeProject)
        }

        let web = selection(["web"], wholeProject: false)
        #expect(web.includes("p_cache", anonymousService: nil))
        #expect(!web.includes("common", anonymousService: nil))
        #expect(!web.includes("p_data", anonymousService: nil))
        #expect(!web.includes("p_unused", anonymousService: nil))
        #expect(web.includes("anon", anonymousService: "web"))
        #expect(!web.includes("anon", anonymousService: "db"))

        let active = selection(["web"], wholeProject: true)
        #expect(active.includes("p_unused", anonymousService: nil))
        #expect(!active.includes("common", anonymousService: nil))
        #expect(!active.includes("p_data", anonymousService: nil))
        #expect(!active.includes("anon", anonymousService: "db"))

        let all = selection(["web", "db"], wholeProject: true)
        for name in ["p_cache", "common", "p_data", "p_unused"] {
            #expect(all.includes(name, anonymousService: nil))
        }
    }
}
