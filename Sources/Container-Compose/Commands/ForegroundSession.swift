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

import ArgumentParser
import ContainerAPIClient
import Foundation
import os

/// Owns the signal handlers and attached processes for one foreground `up`.
/// The lock serializes process launch with shutdown, including the interval
/// between starting a child and recording its container name.
struct ForegroundSession: Sendable {
    struct Target: Sendable {
        let name: String
        let timeout: Int32
    }

    @TaskLocal static var current: ForegroundSession?
    static let label = "io.container-compose.run"
    let id = UUID().uuidString

    private struct State: Sendable {
        var stopping = false
        var targets: [Target] = []
        var launchers: [String: Process] = [:]
        var probes: Set<Process> = []
    }

    // Copies of the session share the same lock and its protected state.
    private let state = OSAllocatedUnfairLock(initialState: State())

    var isStopping: Bool { state.withLock { $0.stopping } }

    /// A child without a target is a health probe.
    func launch(_ process: Process, target: Target?) throws {
        try state.withLock { state in
            guard !state.stopping else { throw CancellationError() }
            try process.run()
            if let target {
                state.targets.append(target)
                state.launchers[target.name] = process
            } else {
                state.probes.insert(process)
            }
        }
    }

    func finished(_ process: Process) {
        state.withLock { state in
            state.probes.remove(process)
            state.launchers = state.launchers.filter { $0.value !== process }
        }
    }

    private enum Event: Sendable {
        case interrupt
        case completed(Result<Void, Error>)
        case stopped
        case forced
    }

    /// A single consumer decides the exit status, even when the last service
    /// exits while a stop request is in flight.
    func run(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        let (events, continuation) = AsyncStream<Event>.makeStream()
        let sources = [SIGINT, SIGTERM].map { number in
            let previous = signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                for _ in 0..<source.data { continuation.yield(.interrupt) }
            }
            source.resume()
            return (number, previous, source)
        }
        let startup = Task {
            do {
                try await Self.$current.withValue(self, operation: operation)
                continuation.yield(.completed(.success(())))
            } catch {
                continuation.yield(.completed(.failure(error)))
            }
        }
        var graceful: Task<Void, Never>?
        var forced: Task<Void, Never>?
        defer {
            startup.cancel()
            graceful?.cancel()
            forced?.cancel()
            continuation.finish()
            for (number, previous, source) in sources {
                source.cancel()
                signal(number, previous)
            }
        }

        for await event in events {
            switch event {
            case .completed(let result):
                if graceful == nil { return try result.get() }
            case .interrupt where graceful == nil:
                state.withLock { $0.stopping = true }
                startup.cancel()
                print("\nGracefully stopping... (press Ctrl+C again to force)")
                fflush(stdout)
                graceful = Task {
                    await stop(force: false)
                    continuation.yield(.stopped)
                }
            case .interrupt where forced == nil:
                graceful?.cancel()
                print("\nForcing stop.")
                fflush(stdout)
                forced = Task {
                    await stop(force: true)
                    continuation.yield(.forced)
                }
            case .stopped where forced == nil:
                return
            case .forced:
                throw ExitCode(130)
            default:
                break
            }
        }
        throw CancellationError()
    }

    func waitForContainers() async throws {
        let names = state.withLock { $0.targets.map(\.name) }
        let client = ContainerClient()
        while true {
            try await Task.sleep(for: .seconds(1))
            var running = false
            for name in names {
                if let container = try? await client.get(id: name),
                   container.configuration.labels[Self.label] == id, container.status == .running {
                    running = true
                    break
                }
            }
            if !running && !names.isEmpty { return }
        }
    }

    private func stop(force: Bool) async {
        let snapshot = state.withLock { $0 }
        let client = ContainerClient()
        for child in snapshot.probes where child.isRunning {
            child.terminate()
        }
        for target in snapshot.targets.reversed() {
            guard !Task.isCancelled else { return }
            // A run still fetching its image may have no container to stop yet.
            // Stop that launcher before looking up the final runtime state.
            if let child = snapshot.launchers[target.name],
               child.isRunning {
                let container = try? await client.get(id: target.name)
                if container?.status != .running || container?.configuration.labels[Self.label] != id {
                    if child.isRunning { child.terminate() }
                    for _ in 0..<20 where child.isRunning && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    if child.isRunning && !Task.isCancelled { kill(child.processIdentifier, SIGKILL) }
                }
            }
            guard !Task.isCancelled, let container = try? await client.get(id: target.name),
                  container.configuration.labels[Self.label] == id else { continue }
            do {
                if force {
                    try await client.kill(id: container.id, signal: "SIGKILL")
                } else {
                    try await client.stop(id: container.id, opts: ComposeStopOptions.resolve(timeoutInSeconds: target.timeout))
                }
            } catch {
                print("Error stopping container \(target.name): \(error)")
            }
        }
    }
}
