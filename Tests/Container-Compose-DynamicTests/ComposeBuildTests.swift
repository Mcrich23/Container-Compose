//===----------------------------------------------------------------------===//
// Copyright © 2025 Morris Richman and the Container-Compose project authors. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//   https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//===----------------------------------------------------------------------===//

import Testing
import Foundation
import ContainerCommands
import ContainerAPIClient
import TestHelpers
@testable import ContainerComposeCore

@Suite("Compose Build Tests", .containerDependent, .serialized)
struct ComposeBuildTests {

    // MARK: - Helpers

    private func writeBuildProject(yaml: String, dockerfile: String = "FROM alpine:latest") throws -> DockerComposeYamlFiles.TemporaryProject {
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        let dockerfilePath = project.base.appending(path: "Dockerfile").path(percentEncoded: false)
        try dockerfile.write(toFile: dockerfilePath, atomically: false, encoding: .utf8)
        return project
    }

    private func imageExists(named tag: String) async throws -> Bool {
        let images = try await ClientImage.list()
        return images.contains { $0.description.reference.hasSuffix(tag) }
    }

    // MARK: - Tests

    @Test("up builds a missing image when the registry is unreachable")
    func missingImageBuildFallback() async throws {
        let image = "127.0.0.1:1/compose-fallback-\(makeUID().lowercased()):latest"
        let yaml = """
        services:
          app:
            image: \(image)
            pull_policy: missing
            build: .
            command: ["sleep", "60"]
        """
        let project = try writeBuildProject(yaml: yaml, dockerfile: "FROM alpine:3.20")
        defer { await removeComposeProject(at: project.base, images: [image]) }
        var up = try ComposeUp.parse(["-d", "--cwd", project.base.path(percentEncoded: false)])
        try await up.run()
        let container = try await ContainerClient().get(id: "\(project.name)-app")
        #expect(container.status == .running)
        #expect(try await imageExists(named: image))
    }

    @Test("build preserves the platform architecture and variant")
    func buildPreservesPlatformVariant() async throws {
        let image = "compose-platform-\(UUID().uuidString.lowercased()):latest"
        let yaml = """
        services:
          app:
            image: \(image)
            platform: linux/arm64/v8
            build: .
        """
        // BuildKit normalizes arm64/v8 to arm64, so TARGETVARIANT is empty.
        let dockerfile = """
        FROM alpine:3.20
        ARG TARGETOS
        ARG TARGETARCH
        ARG TARGETVARIANT
        RUN test "$TARGETOS" = linux && test "$TARGETARCH" = arm64 && test -z "$TARGETVARIANT"
        """
        let project = try writeBuildProject(yaml: yaml, dockerfile: dockerfile)
        defer { await removeComposeProject(at: project.base, images: [image]) }
        var build = try ComposeBuild.parse(["--cwd", project.base.path(percentEncoded: false)])
        try await build.run()
        #expect(try await imageExists(named: image))
    }

    @Test("build arguments reach the native builder")
    func buildArgumentsReachBuilder() async throws {
        let image = "compose-args-\(UUID().uuidString.lowercased()):latest"
        let yaml = """
        services:
          app:
            image: \(image)
            build:
              args: [VALUE=file, EMPTY=, DEFAULT, LITERAL=$$cash]
        """
        let dockerfile = """
        FROM alpine:3.20
        ARG VALUE
        ARG EMPTY=nonempty
        ARG DEFAULT=default
        ARG LITERAL
        RUN test "$VALUE" = 'cli=a=b$cash' && test -z "$EMPTY" && test "$DEFAULT" = default && test "$LITERAL" = '$cash'
        """
        let project = try writeBuildProject(yaml: yaml, dockerfile: dockerfile)
        defer { await removeComposeProject(at: project.base, images: [image]) }
        var build = try ComposeBuild.parse(["--cwd", project.base.path(percentEncoded: false), "--build-arg", "VALUE=first", "--build-arg", "VALUE=cli=a=b$cash"])
        try await build.run()
        #expect(try await imageExists(named: image))
    }

    @Test("Build produces an image in the local store")
    func buildProducesImageInLocalStore() async throws {
        let yaml = """
        services:
          simple:
            build:
              context: .
              dockerfile: Dockerfile
        """

        let project = try writeBuildProject(yaml: yaml)
        defer { await removeComposeProject(at: project.base, images: ["simple:latest"]) }

        var composeBuild = try ComposeBuild.parse([
            "--cwd", project.base.path(percentEncoded: false),
        ])
        try await composeBuild.run()

        #expect(try await imageExists(named: "simple:latest"))
    }

    @Test("Build uses explicit image tag from compose file")
    func buildUsesExplicitImageTag() async throws {
        let yaml = """
        services:
          app:
            image: compose-build-test-tagged:latest
            build:
              context: .
              dockerfile: Dockerfile
        """

        let project = try writeBuildProject(yaml: yaml)
        defer { await removeComposeProject(at: project.base, images: ["compose-build-test-tagged:latest"]) }

        var composeBuild = try ComposeBuild.parse([
            "--cwd", project.base.path(percentEncoded: false),
        ])
        try await composeBuild.run()

        #expect(try await imageExists(named: "compose-build-test-tagged:latest"))
    }

    @Test("Build with service filter only builds specified service")
    func buildWithServiceFilterOnlyBuildsSpecifiedService() async throws {
        let yaml = """
        services:
          included:
            build:
              context: .
              dockerfile: Dockerfile
          excluded:
            build:
              context: .
              dockerfile: Dockerfile
        """

        let project = try writeBuildProject(yaml: yaml)
        defer { await removeComposeProject(at: project.base, images: ["included:latest"]) }

        var composeBuild = try ComposeBuild.parse([
            "--cwd", project.base.path(percentEncoded: false),
            "included",
        ])
        try await composeBuild.run()

        #expect(try await imageExists(named: "included:latest"))
        #expect(try await !imageExists(named: "excluded:latest"))
    }

    @Test("Build with explicit service filter also builds its depends_on dependency")
    func buildWithServiceFilterAlsoBuildsDependency() async throws {
        let yaml = """
        services:
          app:
            depends_on:
              - worker
            build:
              context: .
              dockerfile: Dockerfile
          worker:
            build:
              context: .
              dockerfile: Dockerfile
          unrelated:
            build:
              context: .
              dockerfile: Dockerfile
        """

        let project = try writeBuildProject(yaml: yaml)
        defer { await removeComposeProject(at: project.base, images: ["app:latest", "worker:latest"]) }

        var composeBuild = try ComposeBuild.parse([
            "--cwd", project.base.path(percentEncoded: false),
            "app",
        ])
        try await composeBuild.run()

        #expect(try await imageExists(named: "app:latest"))
        #expect(try await imageExists(named: "worker:latest"))
        #expect(try await !imageExists(named: "unrelated:latest"))
    }

    @Test("Build passes build args to Dockerfile")
    func buildPassesBuildArgsToDockerfile() async throws {
        let dockerfile = """
        ARG BUILD_VERSION=unset
        FROM alpine:latest
        LABEL build.version=$BUILD_VERSION
        """

        let yaml = """
        services:
          app:
            image: compose-build-test-args:latest
            build:
              context: .
              dockerfile: Dockerfile
              args:
                BUILD_VERSION: "1.2.3"
        """

        let project = try writeBuildProject(yaml: yaml, dockerfile: dockerfile)
        defer { await removeComposeProject(at: project.base, images: ["compose-build-test-args:latest"]) }

        var composeBuild = try ComposeBuild.parse([
            "--cwd", project.base.path(percentEncoded: false),
        ])
        try await composeBuild.run()

        #expect(try await imageExists(named: "compose-build-test-args:latest"))
    }

    @Test("Build with no buildable services prints message and exits cleanly")
    func buildWithNoBuildableServicesExitsCleanly() async throws {
        let yaml = """
        services:
          cache:
            image: redis:alpine
          db:
            image: postgres:14
        """

        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        defer { await removeComposeProject(at: project.base) }

        var composeBuild = try ComposeBuild.parse([
            "--cwd", project.base.path(percentEncoded: false),
        ])

        // Should complete without throwing even though nothing is built
        try await composeBuild.run()
    }

    // Per Compose spec: `dockerfile:` is resolved relative to the build `context:`,
    // not relative to the compose file's directory. See issue #34, PR #37.
    @Test("Build with subdirectory context resolves default Dockerfile inside the context")
    func buildContextSubdirResolvesDockerfileInsideContext() async throws {
        let yaml = """
        services:
          ctxsub:
            build:
              context: ./sub
        """

        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        defer { await removeComposeProject(at: project.base, images: ["ctxsub:latest"]) }

        // Dockerfile lives inside the context dir, NOT next to the compose file.
        let subDir = project.base.appending(path: "sub")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try "FROM alpine:latest"
            .write(to: subDir.appending(path: "Dockerfile"), atomically: false, encoding: .utf8)

        var composeBuild = try ComposeBuild.parse([
            "--cwd", project.base.path(percentEncoded: false),
        ])
        try await composeBuild.run()

        #expect(try await imageExists(named: "ctxsub:latest"))
    }

    // Same intent as above but with a sibling/parent-relative context, which is
    // the shape every real-world monorepo compose file uses.
    @Test("Build with parent-relative context resolves Dockerfile in the sibling dir")
    func buildContextParentRelativeResolvesDockerfileInContext() async throws {
        let yaml = """
        services:
          ctxsibling:
            build:
              context: ../sub
        """

        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)

        // Move the compose file one level deeper so `../sub` is meaningful.
        let composeDir = project.base.appending(path: "compose-dir")
        try FileManager.default.createDirectory(at: composeDir, withIntermediateDirectories: true)
        let movedCompose = composeDir.appending(path: "docker-compose.yaml")
        defer {
            await removeComposeProject(
                arguments: ["--cwd", composeDir.path(percentEncoded: false)],
                images: ["ctxsibling:latest"], directory: project.base)
        }
        try FileManager.default.moveItem(at: project.url, to: movedCompose)

        let subDir = project.base.appending(path: "sub")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try "FROM alpine:latest"
            .write(to: subDir.appending(path: "Dockerfile"), atomically: false, encoding: .utf8)

        var composeBuild = try ComposeBuild.parse([
            "--cwd", composeDir.path(percentEncoded: false),
        ])
        try await composeBuild.run()

        #expect(try await imageExists(named: "ctxsibling:latest"))
    }

    // Custom dockerfile name, still must be resolved relative to context.
    @Test("Build with custom dockerfile filename resolves it inside the context")
    func buildContextCustomDockerfileResolvesInsideContext() async throws {
        let yaml = """
        services:
          ctxcustom:
            build:
              context: ./build
              dockerfile: Dockerfile.dev
        """

        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        defer { await removeComposeProject(at: project.base, images: ["ctxcustom:latest"]) }

        let buildDir = project.base.appending(path: "build")
        try FileManager.default.createDirectory(at: buildDir, withIntermediateDirectories: true)
        try "FROM alpine:latest"
            .write(to: buildDir.appending(path: "Dockerfile.dev"), atomically: false, encoding: .utf8)

        var composeBuild = try ComposeBuild.parse([
            "--cwd", project.base.path(percentEncoded: false),
        ])
        try await composeBuild.run()

        #expect(try await imageExists(named: "ctxcustom:latest"))
    }
}
