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

@Suite("Compose Up Tests - Real-World Compose Files", .containerDependent, .serialized)
struct ComposeUpTests {
    
    @Test("Test WordPress with MySQL compose file")
    func testWordPressCompose() async throws {
        let yaml = DockerComposeYamlFiles.dockerComposeYaml1
        
        let tempLocation = URL.temporaryDirectory.appending(path: "\(makeContainerName())/docker-compose.yaml")
        try? FileManager.default.createDirectory(at: tempLocation.deletingLastPathComponent(), withIntermediateDirectories: true)
        try yaml.write(to: tempLocation, atomically: false, encoding: .utf8)
        let folderName = tempLocation.deletingLastPathComponent().lastPathComponent
        defer { await removeComposeProject(at: tempLocation.deletingLastPathComponent()) }
        
        var composeUp = try ComposeUp.parse(["-d", "--cwd", tempLocation.deletingLastPathComponent().path(percentEncoded: false)])
        try await composeUp.run()
        
        // Get these containers
        let client = ContainerClient()
        
        let containers = try await client.list()
            .filter({
                $0.configuration.id.contains(tempLocation.deletingLastPathComponent().lastPathComponent)
            })
        
        // Assert correct wordpress container information
        guard let wordpressContainer = containers.first(where: { $0.configuration.id == "\(folderName)-wordpress" }),
              let dbContainer = containers.first(where: { $0.configuration.id == "\(folderName)-db" })
        else {
            throw Errors.containerNotFound
        }
        
        // Check Ports
        #expect(wordpressContainer.configuration.publishedPorts.map({ "\($0.hostAddress):\($0.hostPort):\($0.containerPort)" }) == ["0.0.0.0:8080:80"])
        
        // Check Image
        #expect(wordpressContainer.configuration.image.reference == "docker.io/library/wordpress:latest")
        
        // Check Environment
        let wpEnv = parseEnvToDict(wordpressContainer.configuration.initProcess.environment)
        #expect(wpEnv["WORDPRESS_DB_HOST"] == dbContainer.networks.compactMap { $0.ipv4Address.address.description }.first)
        #expect(wpEnv["WORDPRESS_DB_USER"] == "wordpress")
        #expect(wpEnv["WORDPRESS_DB_PASSWORD"] == "wordpress")
        #expect(wpEnv["WORDPRESS_DB_NAME"] == "wordpress")
        
        // Check Volume
        #expect(wordpressContainer.configuration.mounts.map(\.destination) == ["/var/www/html"])
        
        // Assert correct db container information
        
        // Check Image
        #expect(dbContainer.configuration.image.reference == "docker.io/library/mysql:8.0")
        
        // Check Environment
        let dbEnv = parseEnvToDict(dbContainer.configuration.initProcess.environment)
        #expect(dbEnv["MYSQL_ROOT_PASSWORD"] == "rootpassword")
        #expect(dbEnv["MYSQL_DATABASE"] == "wordpress")
        #expect(dbEnv["MYSQL_USER"] == "wordpress")
        #expect(dbEnv["MYSQL_PASSWORD"] == "wordpress")
        
        // Check Volume
        #expect(dbContainer.configuration.mounts.map(\.destination) == ["/var/lib/mysql"])
    }

    @Test("Relative bind mount resolves from the compose file when up runs from the project root")
    func testRelativeBindMountUsesComposeFileDirectory() async throws {
        let projectRoot = URL.temporaryDirectory.appending(path: makeContainerName())
        let arguments = ["--cwd", projectRoot.path, "-f", "deploy/docker-compose.yaml"]
        defer { await removeComposeProject(arguments: arguments, directory: projectRoot) }
        let composeDirectory = projectRoot.appending(path: "deploy")
        let dataDirectory = projectRoot.appending(path: "data")
        try FileManager.default.createDirectory(at: composeDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try "mounted".write(to: dataDirectory.appending(path: "marker.txt"), atomically: true, encoding: .utf8)

        let yaml = """
            name: \(projectRoot.lastPathComponent)
            services:
              app:
                image: alpine:3.20
                command: ["sleep", "3600"]
                volumes: ["../data:/data"]
                healthcheck:
                  test: ["CMD-SHELL", 'test "$(cat /data/marker.txt)" = mounted']
                  interval: "1s"
                  timeout: "2s"
                  retries: 5
            """
        try yaml.write(to: composeDirectory.appending(path: "docker-compose.yaml"), atomically: true, encoding: .utf8)

        var composeUp = try ComposeUp.parse(["-d"] + arguments)
        try await composeUp.run()

        let container = try await ContainerClient().get(id: "\(projectRoot.lastPathComponent)-app")
        #expect(container.status == .running)
    }

    @Test("Test three-tier web application with multiple networks")
    func testThreeTierWebAppWithNetworks() async throws {
        // Network names aren't scoped to the project, and cleanup deletes the
        // networks a compose file declares, so these must not collide with
        // networks already on the machine.
        let id = UUID().uuidString.prefix(8).lowercased()
        let frontend = "cc-test-\(id)-frontend"
        let backend = "cc-test-\(id)-backend"
        let yaml = """
            services:
              nginx:
                image: nginx:alpine
                ports:
                  - "127.0.0.1:18083:80"
                depends_on:
                  - app
                networks:
                  - frontend
              app:
                image: node:18-alpine
                command: ["node", "-e", "setInterval(() => {}, 1000)"]
                environment:
                  NODE_ENV: production
                  DATABASE_URL: postgres://db:5432/myapp
                depends_on:
                  - db
                  - redis
                networks:
                  - frontend
                  - backend
              db:
                image: postgres:14-alpine
                environment:
                  POSTGRES_DB: myapp
                  POSTGRES_USER: user
                  POSTGRES_PASSWORD: password
                  # Container volumes have a lost+found directory at their
                  # root, and initdb refuses a non-empty data directory.
                  PGDATA: /var/lib/postgresql/data/pgdata
                volumes:
                  - db-data:/var/lib/postgresql/data
                networks:
                  - backend
              redis:
                image: redis:alpine
                networks:
                  - backend
            volumes:
              db-data:
            networks:
              frontend:
                name: \(frontend)
              backend:
                name: \(backend)
            """
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        defer { await removeComposeProject(at: project.base) }

        var composeUp = try ComposeUp.parse(["-d", "--cwd", project.base.path(percentEncoded: false)])
        try await composeUp.run()

        let client = ContainerClient()
        let nginx = try await client.get(id: "\(project.name)-nginx")
        let app = try await client.get(id: "\(project.name)-app")
        let db = try await client.get(id: "\(project.name)-db")
        let redis = try await client.get(id: "\(project.name)-redis")

        // Each service joins only the networks it lists, under their `name`.
        #expect(nginx.networks.map(\.network) == [frontend])
        #expect(app.networks.map(\.network).sorted() == [backend, frontend])
        #expect(db.networks.map(\.network) == [backend])
        #expect(redis.networks.map(\.network) == [backend])

        #expect(nginx.configuration.publishedPorts.map { "\($0.hostAddress):\($0.hostPort):\($0.containerPort)" } == ["127.0.0.1:18083:80"])

        let appEnv = parseEnvToDict(app.configuration.initProcess.environment)
        #expect(appEnv["NODE_ENV"] == "production")
        #expect(appEnv["DATABASE_URL"] == "postgres://db:5432/myapp")

        #expect(db.configuration.mounts.map(\.destination) == ["/var/lib/postgresql/data"])

        for container in [nginx, app, db, redis] {
            #expect(container.status == .running, "\(container.id) is \(container.status)")
        }

        // Clean up now rather than only in `defer` so the test can check that
        // the networks and volume are gone. The deferred call is then a no-op.
        await removeComposeProject(at: project.base)
        let networks = try await NetworkClient().list().map(\.id)
        #expect(!networks.contains(frontend))
        #expect(!networks.contains(backend))
        let volumes = try await ClientVolume.list().map(\.name)
        #expect(!volumes.contains("\(project.name)_db-data"))
    }
    
    //    @Test("Parse development environment with build")
    //    func parseDevelopmentEnvironment() throws {
    //        let yaml = DockerComposeYamlFiles.dockerComposeYaml4
    //
    //        let decoder = YAMLDecoder()
    //        let compose = try decoder.decode(DockerCompose.self, from: yaml)
    //
    //        #expect(compose.services["app"]??.build != nil)
    //        #expect(compose.services["app"]??.build?.context == ".")
    //        #expect(compose.services["app"]??.volumes?.count == 2)
    //    }
    
    //    @Test("Parse compose with secrets and configs")
    //    func parseComposeWithSecretsAndConfigs() throws {
    //        let yaml = DockerComposeYamlFiles.dockerComposeYaml5
    //
    //        let decoder = YAMLDecoder()
    //        let compose = try decoder.decode(DockerCompose.self, from: yaml)
    //
    //        #expect(compose.configs != nil)
    //        #expect(compose.secrets != nil)
    //    }
    
    //    @Test("Parse compose with healthchecks and restart policies")
    //    func parseComposeWithHealthchecksAndRestart() async throws {
    //        let yaml = DockerComposeYamlFiles.dockerComposeYaml6
    //
    //        let tempLocation = URL.temporaryDirectory.appending(path: "\(makeContainerName())/docker-compose.yaml")
    //        try? FileManager.default.createDirectory(at: tempLocation.deletingLastPathComponent(), withIntermediateDirectories: true)
    //        try yaml.write(to: tempLocation, atomically: false, encoding: .utf8)
    //        let folderName = tempLocation.deletingLastPathComponent().lastPathComponent
    //
    //        var composeUp = try ComposeUp.parse(["-d", "--cwd", tempLocation.deletingLastPathComponent().path(percentEncoded: false)])
    //        try await composeUp.run()
    //
    //        // Get the containers created by this compose file
    //        let containers = try await ContainerClient().list()
    //            .filter({
    //                $0.configuration.id.contains(folderName)
    //            })
    //        dump(containers)
    //    }
    
    @Test("Test compose with complex dependency chain")
    func TestComplexDependencyChain() async throws {
        let yaml = DockerComposeYamlFiles.dockerComposeYaml8
        
        let tempLocation = URL.temporaryDirectory.appending(path: "\(makeContainerName())/docker-compose.yaml")
        try? FileManager.default.createDirectory(at: tempLocation.deletingLastPathComponent(), withIntermediateDirectories: true)
        try yaml.write(to: tempLocation, atomically: false, encoding: .utf8)
        let folderName = tempLocation.deletingLastPathComponent().lastPathComponent
        defer { await removeComposeProject(at: tempLocation.deletingLastPathComponent()) }
        
        var composeUp = try ComposeUp.parse(["-d", "--cwd", tempLocation.deletingLastPathComponent().path(percentEncoded: false)])
        try await composeUp.run()
        
        // Get the containers created by this compose file
        let containers = try await ContainerClient().list()
            .filter {
                $0.configuration.id.contains(folderName)
            }
        
        guard let webContainer = containers.first(where: { $0.configuration.id == "\(folderName)-web" }),
              let appContainer = containers.first(where: { $0.configuration.id == "\(folderName)-app" }),
              let dbContainer = containers.first(where: { $0.configuration.id == "\(folderName)-db" })
        else {
            throw Errors.containerNotFound
        }
        
        // --- WEB Container ---
        #expect(webContainer.configuration.image.reference == "docker.io/library/nginx:alpine")
        #expect(webContainer.configuration.publishedPorts.map { "\($0.hostAddress):\($0.hostPort):\($0.containerPort)" } == ["0.0.0.0:8082:80"])
        
        // --- APP Container ---
        #expect(appContainer.configuration.image.reference == "docker.io/library/python:3.12-alpine")
        let appEnv = parseEnvToDict(appContainer.configuration.initProcess.environment)
        #expect(appEnv["DATABASE_URL"] == "postgres://postgres:postgres@db:5432/appdb")
        #expect(appContainer.configuration.initProcess.executable == "python")
        #expect(appContainer.configuration.initProcess.arguments == ["-m", "http.server", "8000"])
        #expect(appContainer.configuration.platform.architecture == "arm64")
        #expect(appContainer.configuration.platform.os == "linux")
        
        // --- DB Container ---
        #expect(dbContainer.configuration.image.reference == "docker.io/library/postgres:14")
        let dbEnv = parseEnvToDict(dbContainer.configuration.initProcess.environment)
        #expect(dbEnv["POSTGRES_DB"] == "appdb")
        #expect(dbEnv["POSTGRES_USER"] == "postgres")
        #expect(dbEnv["POSTGRES_PASSWORD"] == "postgres")
        
        // --- Dependency Verification ---
        // The dependency chain should reflect: web → app → db
        // i.e., app depends on db, web depends on app
        // We can verify indirectly by container states and environment linkage.
        // App isn't set to run long term
        #expect(webContainer.status == .running)
        #expect(dbContainer.status == .running)
    }
    
    @Test("Test container created with non-default CPU and memory limits")
    func testCpuAndMemoryLimits() async throws {
        let yaml = """
                version: "3.8"
                services:
                    app:
                        image: nginx:alpine
                        deploy:
                            resources:
                                limits:
                                    cpus: "1"
                                    memory: "512MB"
                """
        
        let tempLocation = URL.temporaryDirectory.appending(path: "\(makeContainerName())/docker-compose.yaml")
        try? FileManager.default.createDirectory(at: tempLocation.deletingLastPathComponent(), withIntermediateDirectories: true)
        try yaml.write(to: tempLocation, atomically: false, encoding: .utf8)
        let folderName = tempLocation.deletingLastPathComponent().lastPathComponent
        defer { await removeComposeProject(at: tempLocation.deletingLastPathComponent()) }
        
        var composeUp = try ComposeUp.parse(["-d", "--cwd", tempLocation.deletingLastPathComponent().path(percentEncoded: false)])
        try await composeUp.run()
        
        let containers = try await ContainerClient().list()
            .filter { $0.configuration.id.contains(folderName) }
        
        guard let appContainer = containers.first(where: { $0.configuration.id == "\(folderName)-app" }) else {
            throw Errors.containerNotFound
        }
        
        #expect(appContainer.configuration.resources.cpus == 1)
        #expect(appContainer.configuration.resources.memoryInBytes == 512.mib())
    }
    
    @Test("Test compose up with explicit IP port mapping")
    func testComposeUpWithExplicitIPPortMapping() async throws {
        let yaml = """
            version: "3.8"
            services:
                web:
                    image: nginx:alpine
                    ports:
                        - "127.0.0.1:18081:80"
            """
        
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        defer { await removeComposeProject(at: project.base) }
        
        var composeUp = try ComposeUp.parse(["-d", "--cwd", project.base.path(percentEncoded: false)])
        try await composeUp.run()
        
        var containers = try await ContainerClient().list()
            .filter({
                $0.configuration.id.contains(project.name)
            })
        
        guard let webContainer = containers.first(where: { $0.configuration.id == "\(project.name)-web" }) else {
            throw Errors.containerNotFound
        }
        
        #expect(webContainer.status == .running)
        #expect(webContainer.configuration.publishedPorts.map({ "\($0.hostAddress):\($0.hostPort):\($0.containerPort)" }) == ["127.0.0.1:18081:80"])
        
        var composeDown = try ComposeDown.parse(["--cwd", project.base.path(percentEncoded: false)])
        try await composeDown.run()
        
        containers = try await ContainerClient().list()
            .filter({
                $0.configuration.id.contains(project.name)
            })
        
        #expect(containers.count == 1)
        #expect(containers.filter({ $0.status == .stopped }).count == 1)
    }
    
    // A locally-built image whose reference contains a `/` (e.g. `myorg/foo:local`)
    // must not trigger a registry pull when referenced from a compose file.
    // Regression test for the issue where `pullImage`'s match check only compared
    // the last `/`-separated path component of the stored image reference against
    // the requested image name, missing exact and registry-prefixed matches.
    @Test("Compose up with a locally-built multi-path image does not attempt a registry pull")
    func composeUpUsesLocalMultiPathImage() async throws {
        let imageRef = "containercompose-localpullttest/foo:local"

        // Step 1: build the image locally with a multi-path tag.
        let buildYaml = """
        services:
          foo:
            image: \(imageRef)
            build:
              context: .
              dockerfile: Dockerfile
        """
        let buildProject = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: buildYaml)
        defer { await removeComposeProject(at: buildProject.base, images: [imageRef]) }
        let dockerfilePath = buildProject.base.appending(path: "Dockerfile").path(percentEncoded: false)
        try "FROM alpine:latest".write(toFile: dockerfilePath, atomically: false, encoding: .utf8)

        var composeBuild = try ComposeBuild.parse([
            "--cwd", buildProject.base.path(percentEncoded: false),
        ])
        try await composeBuild.run()

        // Step 2: in a different project dir, run `up` referencing that image by name.
        // On the bug, `pullImage` does not recognize the local image and tries to
        // pull `containercompose-localpullttest/foo:local` from the default registry,
        // which fails 401.
        let upYaml = """
        services:
          app:
            image: \(imageRef)
            command: ["sleep", "30"]
        """
        let upProject = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: upYaml)
        defer { await removeComposeProject(at: upProject.base) }

        var composeUp = try ComposeUp.parse([
            "-d", "--cwd", upProject.base.path(percentEncoded: false),
        ])
        try await composeUp.run()

        let containers = try await ContainerClient().list()
            .filter { $0.configuration.id == "\(upProject.name)-app" }
        #expect(containers.count == 1)
    }

    @Test("up builds the selected Dockerfile stage")
    func composeUpUsesBuildTarget() async throws {
        let identifier = "compose-target-\(UUID().uuidString.lowercased())"
        let image = "\(identifier):latest"
        let yaml = """
        services:
          app:
            container_name: \(identifier)
            image: \(image)
            build:
              context: .
              target: selected
        """
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        defer { await removeComposeProject(at: project.base, images: [image]) }
        let dockerfile = """
        FROM alpine:3.20 AS selected
        CMD ["sleep", "600"]
        FROM alpine:3.20 AS final
        CMD ["sleep", "601"]
        """
        try dockerfile.write(to: project.base.appending(path: "Dockerfile"), atomically: true, encoding: .utf8)

        var up = try ComposeUp.parse(["-d", "--build", "--cwd", project.base.path(percentEncoded: false)])
        try await up.run()

        let container = try await ContainerClient().get(id: identifier)
        #expect(container.status == .running)
        #expect(container.configuration.initProcess.arguments.contains("600"))
        #expect(!container.configuration.initProcess.arguments.contains("601"))
    }

    @Test("up stamps compose project/service labels and passes user labels through")
    func testUpStampsComposeLabels() async throws {
        let explicitName = "container-compose-test-\(makeContainerName())"
        let yaml = DockerComposeYamlFiles.dockerComposeYaml10(containerName: explicitName)
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        defer { await removeComposeProject(at: project.base) }

        var composeUp = try ComposeUp.parse([
            "-d", "--cwd", project.base.path(percentEncoded: false),
        ])
        try await composeUp.run()

        let container = try await ContainerClient().get(id: explicitName)
        let labels = container.configuration.labels

        // Compose labels are stamped with the resolved project/service name.
        #expect(
            labels["com.docker.compose.project"] == project.name,
            "Expected com.docker.compose.project='\(project.name)', got '\(labels["com.docker.compose.project"] ?? "nil")'"
        )
        #expect(
            labels["com.docker.compose.service"] == "web",
            "Expected com.docker.compose.service='web', got '\(labels["com.docker.compose.service"] ?? "nil")'"
        )
        // User-defined labels pass through to the container.
        #expect(
            labels["app"] == "container-compose-tests",
            "Expected user label app='container-compose-tests', got '\(labels["app"] ?? "nil")'"
        )
        // The stamped compose label wins over a user value for the same key.
        #expect(
            labels["com.docker.compose.service"] != "should-be-overridden",
            "com.docker.compose.service should be overridden by the stamped value"
        )
    }

    // Regression: `waitUntilServiceIsHealthy` used to rebuild its target as
    // `<project>-<service>`, so a service created under an explicit
    // `container_name` (or the dotted DNS-mode name) health-checked a
    // nonexistent container, burned every retry, and `up` threw
    // `healthcheckFailed` even though the container was healthy.
    @Test("healthcheck execs against the resolved container name, not <project>-<service>")
    func testHealthcheckUsesResolvedContainerName() async throws {
        let explicitName = "container-compose-test-\(makeContainerName())"
        let yaml = """
        services:
          web:
            image: nginx:alpine
            container_name: \(explicitName)
            healthcheck:
              test: ["CMD-SHELL", "true"]
              interval: "1"
              retries: 2
        """
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        defer { await removeComposeProject(at: project.base) }

        var composeUp = try ComposeUp.parse(["-d", "--cwd", project.base.path(percentEncoded: false)])
        // On the bug this throws healthcheckFailed("web") after exhausting retries.
        try await composeUp.run()

        let container = try await ContainerClient().get(id: explicitName)
        #expect(container.status == .running)
    }

    enum Errors: Error {
        case containerNotFound
    }
    
    private func parseEnvToDict(_ envArray: [String]) -> [String: String] {
        let array = envArray.map({ (String($0.split(separator: "=")[0]), String($0.split(separator: "=")[1])) })
        let dict = Dictionary(uniqueKeysWithValues: array)
        
        return dict
    }
}

struct ContainerDependentTrait: TestScoping, TestTrait, SuiteTrait {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: () async throws -> Void) async throws {
        // `Application.SystemStart.run()` resolves the `container-apiserver` binary
        // relative to `CommandLine.executablePath` — correct when invoked as the real
        // `container` CLI, but when called in-process from this test binary that
        // path resolves to the test runner itself, which has no `container-apiserver`
        // sibling ("No such file or directory"). Shell out to the real installed
        // `container` binary instead, the same way the rest of this codebase talks
        // to `container`/`container-compose`.
        let process = Process()
        process.launchPath = "/usr/bin/env"
        process.arguments = ["container", "system", "start", "--enable-kernel-install"]
        try process.run()
        process.waitUntilExit()

        // Run Test
        try await function()
    }
}

extension Trait where Self == ContainerDependentTrait {
    static var containerDependent: ContainerDependentTrait { .init() }
}
