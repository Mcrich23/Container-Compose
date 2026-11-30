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

import ContainerAPIClient
import Foundation
import TestHelpers
import Testing

@testable import ContainerComposeCore

@Suite("Compose Port Tests", .containerDependent, .serialized)
struct ComposePortTests {

    func stopInstance(location: URL) async throws {
        var composeDown = try ComposeDown.parse(["--cwd", location.path(percentEncoded: false)])
        try await composeDown.run()
    }

    @Test("port reports the published endpoint of a running service")
    func reportsPublishedEndpoint() async throws {
        let yaml = """
            services:
              web:
                image: nginx:alpine
                ports:
                  - "127.0.0.1:18082:80"
            """
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: yaml)
        let cwd = project.base.path(percentEncoded: false)

        var composeUp = try ComposeUp.parse(["-d", "--cwd", cwd])
        try await composeUp.run()

        let tcp = try ComposePort.parse(["web", "80", "--cwd", cwd])
        #expect(try await tcp.publishedEndpoint() == "127.0.0.1:18082")

        let unpublished = try ComposePort.parse(["web", "443", "--cwd", cwd])
        await #expect(throws: (any Error).self) { try await unpublished.publishedEndpoint() }

        let udp = try ComposePort.parse(["web", "80", "--protocol", "udp", "--cwd", cwd])
        await #expect(throws: (any Error).self) { try await udp.publishedEndpoint() }

        try? await stopInstance(location: project.base)

        // A stopped service has no running container to report.
        await #expect(throws: (any Error).self) { try await tcp.publishedEndpoint() }
    }
}
