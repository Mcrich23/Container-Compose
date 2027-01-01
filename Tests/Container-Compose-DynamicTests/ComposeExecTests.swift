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

@Suite("Compose exec integration", .containerDependent, .serialized)
struct ComposeExecIntegrationTests {
    private final class BundleToken {}

    private func exec(in directory: URL, arguments: [String], captureError: Bool = false) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = Bundle(for: BundleToken.self).bundleURL
            .deletingLastPathComponent().appending(path: "container-compose")
        process.currentDirectoryURL = directory
        process.arguments = ["exec"] + arguments
        let pipe = Pipe()
        if captureError {
            process.standardError = pipe
        } else {
            process.standardOutput = pipe
        }
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationReason == .exit)
        return (process.terminationStatus, output)
    }

    @Test("exec forwards arguments, output and the command's exit status to the caller")
    func commandExitStatus() async throws {
        let name = "exec-\(UUID().uuidString.lowercased())"
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: """
            services:
              app:
                image: alpine:3.22
                container_name: \(name)
                stop_grace_period: 1s
                command: ["sleep", "120"]
            """)
        defer { await removeComposeProject(at: project.base) }
        var up = try ComposeUp.parse(["-d", "--cwd", project.base.path(percentEncoded: false)])
        try await up.run()

        let success = try exec(in: project.base, arguments: [
            "--env", "MESSAGE=hello world", "app", "sh", "-c", #"printf '%s' "$MESSAGE""#,
        ])
        #expect(success.status == 0)
        #expect(success.output == "hello world")

        let failure = try exec(in: project.base, arguments: ["app", "sh", "-c", "echo before-exit; exit 42"])
        #expect(failure.status == 42)
        #expect(failure.output == "before-exit\n")

        try await ContainerClient().stop(id: name, opts: ComposeStopOptions.resolve(timeoutInSeconds: 1))
        let stopped = try exec(in: project.base, arguments: ["app", "true"], captureError: true)
        #expect(stopped.status != 0)
        #expect(stopped.output.contains("is not running"))
    }
}
