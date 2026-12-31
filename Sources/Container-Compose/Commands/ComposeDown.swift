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

//
//  ComposeDown.swift
//  Container-Compose
//
//  Created by Morris Richman on 6/19/25.
//

import ArgumentParser
import ContainerCommands
import ContainerAPIClient
import ContainerResource
import Foundation
import Yams

public struct ComposeDown: AsyncParsableCommand {
    public init() {}

    public static let configuration: CommandConfiguration = .init(
        commandName: "down",
        abstract: "Stop and remove Compose containers"
    )

    @Argument(help: "Specify the services to stop")
    var services: [String] = []

    @OptionGroup
    var projectOptions: ComposeProjectOptions

    @Flag(
        name: [.customShort("v"), .customLong("volumes")],
        help: "Remove unused named and anonymous volumes owned by the project")
    var volumes: Bool = false

    @Flag(
        name: .customLong("remove-orphans"),
        help: "Remove containers for services not defined in the Compose file")
    var removeOrphans: Bool = false

    @Option(name: .long, help: "Shutdown timeout in seconds")
    var timeout: Int32?

    public func validate() throws {
        if let timeout, timeout < 0 {
            throw ValidationError("Timeout must be nonnegative")
        }
    }

    private var fileManager: FileManager { FileManager.default }

    public func run() async throws {
        let project = try projectOptions.resolve(filteringBy: services)

        if project.compose.name != nil {
            print("Info: Docker Compose project name parsed as: \(project.projectName)")

        } else {
            print("Info: No 'name' field found in docker-compose.yml. Using directory name as project name: \(project.projectName)")
        }

        // A service excluded by an inactive profile may still be running from a
        // previous `up --profile ...` that isn't repeated on this `down` — warn
        // instead of silently skipping it.
        if services.isEmpty {
            let selectedNames = Set(project.services.map(\.serviceName))
            let skipped = project.compose.services.keys.filter { !selectedNames.contains($0) }
            if !skipped.isEmpty {
                print(
                    "Note: not stopping '\(skipped.sorted().joined(separator: "', '"))' — gated by an inactive Compose profile. "
                        + "Pass --profile <name> (or name the service explicitly) to also stop them."
                )
            }
        }

        try await stop(project)
        try await ComposeResources.cleanup(project: project, volumes: volumes, wholeProject: services.isEmpty)
    }

    private func stop(_ project: ComposeProject) async throws {
        let client = ContainerClient()
        let snapshots = try await client.list()
        for target in project.services.reversed() {
            let matches = snapshots.filter {
                target.matches(containerID: $0.configuration.id,
                               labels: $0.configuration.labels,
                               projectName: project.projectName)
            }
            for container in matches {
                let id = container.configuration.id
                if container.status == .running {
                    print("Stopping container: \(id)")
                    try await client.stop(id: id, opts: .init(timeoutInSeconds: timeout ?? target.service.stopTimeoutInSeconds, signal: target.service.stop_signal))
                }
                // A failed stop must leave both the container and its bind source intact.
                try await client.delete(id: id)
                print("Removed container: \(id)")
            }
            if !matches.isEmpty {
                try? fileManager.removeItem(atPath: ComposeUp.extraHostsFilePath(
                    projectName: project.projectName, serviceName: target.serviceName))
            }
        }
        if removeOrphans {
            if services.isEmpty {
                try await removeOrphanContainers(
                    project: project,
                    client: client,
                    snapshots: snapshots
                )
            } else {
                print("Note: --remove-orphans is ignored when services are named. Run 'down --remove-orphans' without service names to remove orphan containers.")
            }
        }
    }

    /// Removes project-labeled containers whose service is no longer defined
    /// in the Compose file. Unlabeled containers are left alone: without a
    /// service label they cannot be identified as orphans.
    private func removeOrphanContainers(
        project: ComposeProject,
        client: ContainerClient,
        snapshots: [ContainerSnapshot]
    ) async throws {
        let definedServices = Set(project.compose.services.keys)
        let defaultStop = ComposeStopOptions.resolve(timeoutInSeconds: timeout ?? StopGracePeriod.defaultTimeoutInSeconds)

        for snapshot in snapshots {
            let labels = snapshot.configuration.labels
            guard labels["com.docker.compose.project"] == project.projectName else { continue }
            guard let serviceName = labels["com.docker.compose.service"] else { continue }
            guard !definedServices.contains(serviceName) else { continue }

            print("Removing orphan container: \(snapshot.id)")
            if snapshot.status == .running {
                try await client.stop(id: snapshot.id, opts: defaultStop)
            }
            try await client.delete(id: snapshot.id)
        }
    }

    /// Splits the named volumes `down --volumes` may remove into those to
    /// delete and those to keep because a service outside `selectedServices`
    /// still references them.
    ///
    /// - Parameter includeUnreferenced: Also remove top-level volumes no
    ///   service references. Pass `true` only for a whole-project `down`.
    static func volumesToRemove(
        compose: DockerCompose,
        projectName: String,
        selectedServices: Set<String>,
        includeUnreferenced: Bool
    ) -> (remove: Set<String>, kept: Set<String>) {
        var selectedSources = Set<String>()
        var otherSources = Set<String>()
        for (serviceName, service) in compose.services {
            guard let service else { continue }
            let sources = composeNamedVolumeSources(of: service)
            if selectedServices.contains(serviceName) {
                selectedSources.formUnion(sources)
            } else {
                otherSources.formUnion(sources)
            }
        }
        if includeUnreferenced {
            selectedSources.formUnion((compose.volumes ?? [:]).keys)
        }

        let candidates = composeNamedVolumeNames(sources: selectedSources, compose: compose, projectName: projectName)
        let usedElsewhere = composeNamedVolumeNames(sources: otherSources, compose: compose, projectName: projectName)
        return (candidates.subtracting(usedElsewhere), candidates.intersection(usedElsewhere))
    }
}
