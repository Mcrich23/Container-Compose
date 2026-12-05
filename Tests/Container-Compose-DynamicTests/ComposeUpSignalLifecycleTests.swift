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
import Darwin
import ContainerAPIClient
import TestHelpers
@testable import ContainerComposeCore

@Suite("Compose Up Signal Lifecycle Tests", .containerDependent, .serialized)
struct ComposeUpSignalLifecycleTests {

    private final class BundleToken {}

    private func executableURL() throws -> URL {
        let bundleDir = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        let sibling = bundleDir.appending(path: "container-compose")
        if FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling
        }
        let fallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build/debug/container-compose")
        if FileManager.default.isExecutableFile(atPath: fallback.path) {
            return fallback
        }
        throw CocoaError(.fileNoSuchFile)
    }

    private final class OutputBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = ""

        func append(_ chunk: String) {
            lock.lock()
            storage.append(chunk)
            lock.unlock()
        }

        func snapshot() -> String {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private func createTempProject(yaml: String) throws -> (dir: URL, projectName: String) {
        let name = makeContainerName()
        let dir = URL.temporaryDirectory.appending(path: name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try yaml.write(to: dir.appending(path: "docker-compose.yaml"), atomically: false, encoding: .utf8)
        return (dir, name)
    }

    private func cleanupProject(at dir: URL) async {
        if let composeDown = try? ComposeDown.parse(["--cwd", dir.path(percentEncoded: false)]) {
            try? await composeDown.run()
        }
        try? FileManager.default.removeItem(at: dir)
    }

    private func spawnComposeUp(at dir: URL) throws -> (process: Process, getOutput: () -> String) {
        let process = Process()
        process.executableURL = try executableURL()
        process.arguments = ["up", "--cwd", dir.path(percentEncoded: false)]
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let output = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            output.append(chunk)
        }

        try process.run()
        return (process, { output.snapshot() })
    }

    @Test("SIGINT during startup (healthcheck start_period) with tty stops container and exits 130")
    func sigintDuringStartupStopsContainer() async throws {
        let yaml = """
        services:
          sleeper:
            image: alpine:latest
            command: ["sleep", "60"]
            stdin_open: true
            tty: true
            healthcheck:
              test: ["CMD", "true"]
              interval: 2s
              start_period: 15s
              retries: 3
        """
        let (dir, projectName) = try createTempProject(yaml: yaml)
        defer { Task { await cleanupProject(at: dir) } }

        let (proc, getOutput) = try spawnComposeUp(at: dir)

        // Wait until container startup begins, then interrupt during start_period.
        for _ in 0..<60 {
            if getOutput().contains("Starting service: sleeper") {
                break
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)

        kill(proc.processIdentifier, SIGINT)
        proc.waitUntilExit()

        let output = getOutput()
        #expect(proc.terminationStatus == 130)
        #expect(output.contains("Gracefully stopping..."))

        let client = ContainerClient()
        let container = try await client.get(id: "\(projectName)-sleeper")
        #expect(container.status != .running)

        await cleanupProject(at: dir)
    }

    @Test("SIGINT during foreground wait with tty stops container and exits 130")
    func sigintDuringForegroundWaitStopsContainer() async throws {
        let yaml = """
        services:
          sleeper:
            image: alpine:latest
            command: ["sleep", "60"]
            stdin_open: true
            tty: true
        """
        let (dir, projectName) = try createTempProject(yaml: yaml)
        let (proc, getOutput) = try spawnComposeUp(at: dir)

        let client = ContainerClient()
        for _ in 0..<60 {
            if let c = try? await client.get(id: "\(projectName)-sleeper"), c.status == .running {
                break
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)

        kill(proc.processIdentifier, SIGINT)
        proc.waitUntilExit()

        let output = getOutput()
        #expect(proc.terminationStatus == 130)
        #expect(output.contains("Gracefully stopping..."))

        let container = try await client.get(id: "\(projectName)-sleeper")
        #expect(container.status != .running)

        await cleanupProject(at: dir)
    }

    @Test("SIGTERM during foreground wait stops container and exits 143")
    func sigtermDuringForegroundWaitStopsContainer() async throws {
        let yaml = """
        services:
          sleeper:
            image: alpine:latest
            command: ["sleep", "60"]
            stdin_open: true
            tty: true
        """
        let (dir, projectName) = try createTempProject(yaml: yaml)
        let (proc, getOutput) = try spawnComposeUp(at: dir)

        let client = ContainerClient()
        for _ in 0..<60 {
            if let c = try? await client.get(id: "\(projectName)-sleeper"), c.status == .running {
                break
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)

        kill(proc.processIdentifier, SIGTERM)
        proc.waitUntilExit()

        let output = getOutput()
        #expect(proc.terminationStatus == 143)
        #expect(output.contains("Gracefully stopping..."))

        let container = try await client.get(id: "\(projectName)-sleeper")
        #expect(container.status != .running)

        await cleanupProject(at: dir)
    }
}
