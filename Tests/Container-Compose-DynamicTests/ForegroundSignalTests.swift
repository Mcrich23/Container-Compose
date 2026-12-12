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

@Suite("Foreground up interrupts", .containerDependent, .serialized)
struct ForegroundSignalTests {
    private final class BundleToken {}

    private func wait(until ready: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(45)
        while try !ready() {
            try #require(ContinuousClock.now < deadline, "Timed out waiting for foreground up")
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test("Interrupting a health check stops the service and prevents the next launch",
          arguments: [[SIGINT], [SIGTERM], [SIGINT, SIGINT]])
    func interruptStartup(signals: [Int32]) async throws {
        let name = makeContainerName()
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: """
        services:
          first:
            container_name: \(name)
            image: alpine:latest
            command: ["sh", "-c", "trap '' TERM; sleep 120"]
            stop_grace_period: 3s
            healthcheck:
              test: ["CMD", "true"]
              start_period: 90s
          second:
            container_name: \(name)-second
            image: alpine:latest
            depends_on:
              first:
                condition: service_healthy
        """)
        let client = ContainerClient()
        let process = Process()
        let log = project.base.appending(path: "output")
        try Data().write(to: log)
        let output = try FileHandle(forWritingTo: log)
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? output.close()
            try? FileManager.default.removeItem(at: project.base)
        }
        process.executableURL = Bundle(for: BundleToken.self).bundleURL
            .deletingLastPathComponent().appending(path: "container-compose")
        process.arguments = ["up", "--cwd", project.base.path(percentEncoded: false)]
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            try await wait {
                let text = try String(contentsOf: log, encoding: .utf8)
                try #require(process.isRunning, "up exited before its health check: \(text)")
                return text.contains("Waiting for the health check for first")
            }
            for (index, signal) in signals.enumerated() {
                if index > 0 {
                    try await wait { try String(contentsOf: log, encoding: .utf8).contains("Gracefully stopping") }
                }
                try #require(kill(process.processIdentifier, signal) == 0)
            }
            try await wait { !process.isRunning }
            let logText = try String(contentsOf: log, encoding: .utf8)
            #expect(!logText.contains("Error: Service"))
            #expect(process.terminationReason == .exit)
            #expect(process.terminationStatus == (signals.count == 1 ? 0 : 130))
            let containers = try await client.list()
            #expect(containers.first { $0.id == name }?.status == .stopped)
            #expect(!containers.contains { $0.id == name + "-second" })
        } catch {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? await client.delete(id: name, force: true)
            try? await client.delete(id: name + "-second", force: true)
            throw error
        }
        try? await client.delete(id: name, force: true)
        try? await client.delete(id: name + "-second", force: true)
    }
}
