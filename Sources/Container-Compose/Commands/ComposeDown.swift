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
        abstract: "Stop and remove containers with compose"
    )

    @Argument(help: "Specify the services to stop")
    var services: [String] = []

    @Flag(
        name: [.customShort("v"), .customLong("volumes")],
        help: "Remove named volumes declared in the Compose file")
    var volumes: Bool = false

    @Flag(
        name: .customLong("remove-orphans"),
        help: "Remove containers for services not defined in the Compose file")
    var removeOrphans: Bool = false

    @OptionGroup
    var projectOptions: ComposeProjectOptions

    private var fileManager: FileManager { FileManager.default }

    public func run() async throws {
        let project = try projectOptions.resolve(filteringBy: services)

        if project.compose.name != nil {
            print("Info: Docker Compose project name parsed as: \(project.projectName)")
            print(
                "Note: The 'name' field currently only affects container naming (e.g., '\(project.projectName)-serviceName'). Full project-level isolation for other resources (networks, implicit volumes) is not implemented by this tool."
            )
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

        try await tearDown(project)
    }

    private func tearDown(_ project: ComposeProject) async throws {
        let client = ContainerClient()
        var handledIDs = Set<String>()

        for target in project.services {
            let matches = await matchingContainers(
                for: target,
                projectName: project.projectName,
                client: client
            )
            if matches.isEmpty {
                print("Warning: No container found for service '\(target.serviceName)' (tried: \(target.candidateContainerNames.joined(separator: ", "))).")
            }

            for container in matches {
                guard handledIDs.insert(container.id).inserted else { continue }
                await stopAndDelete(
                    client: client,
                    id: container.id,
                    stopOptions: ComposeStopOptions.resolve(for: target.service)
                )
            }

            // Best-effort: the extra_hosts bind-mount source (if any) is only safe
            // to remove once the container that had it mounted is stopped.
            try? fileManager.removeItem(atPath: ComposeUp.extraHostsFilePath(projectName: project.projectName, serviceName: target.serviceName))
        }

        if removeOrphans {
            if services.isEmpty {
                await removeOrphanContainers(
                    project: project,
                    client: client,
                    handledIDs: &handledIDs
                )
            } else {
                print("Note: --remove-orphans is ignored when services are named. Run 'down --remove-orphans' without service names to remove orphan containers.")
            }
        }

        if volumes {
            await removeNamedVolumes(project: project)
        }
    }

    /// Finds every container that belongs to `target`: labeled matches from a
    /// project-wide list, plus unlabeled leftovers under any candidate name.
    private func matchingContainers(
        for target: ComposeProject.ServiceTarget,
        projectName: String,
        client: ContainerClient
    ) async -> [ContainerSnapshot] {
        var found: [String: ContainerSnapshot] = [:]
        let snapshots = (try? await client.list()) ?? []
        for snapshot in snapshots where target.matches(
            containerID: snapshot.id,
            labels: snapshot.configuration.labels,
            projectName: projectName
        ) {
            found[snapshot.id] = snapshot
        }

        for name in target.candidateContainerNames where found[name] == nil {
            guard let container = try? await client.get(id: name) else { continue }
            guard ComposeProject.ownsContainer(labels: container.configuration.labels, projectName: projectName) else {
                let owner = container.configuration.labels["com.docker.compose.project"] ?? "?"
                print("Warning: not stopping container '\(name)' — its labels identify it as project '\(owner)'.")
                continue
            }
            found[container.id] = container
        }

        return Array(found.values)
    }

    /// Removes project-labeled containers whose service is no longer defined
    /// in the Compose file. Unlabeled containers are left alone: without a
    /// service label they cannot be identified as orphans.
    private func removeOrphanContainers(
        project: ComposeProject,
        client: ContainerClient,
        handledIDs: inout Set<String>
    ) async {
        let definedServices = Set(project.compose.services.keys)
        let snapshots = (try? await client.list()) ?? []
        let defaultStop = ComposeStopOptions.resolve(timeoutInSeconds: StopGracePeriod.defaultTimeoutInSeconds)

        for snapshot in snapshots {
            let labels = snapshot.configuration.labels
            guard labels["com.docker.compose.project"] == project.projectName else { continue }
            guard let serviceName = labels["com.docker.compose.service"] else { continue }
            guard !definedServices.contains(serviceName) else { continue }
            guard handledIDs.insert(snapshot.id).inserted else { continue }

            print("Removing orphan container: \(snapshot.id)")
            await stopAndDelete(client: client, id: snapshot.id, stopOptions: defaultStop)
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

    private func removeNamedVolumes(project: ComposeProject) async {
        let (remove, kept) = Self.volumesToRemove(
            compose: project.compose,
            projectName: project.projectName,
            selectedServices: Set(project.services.map(\.serviceName)),
            includeUnreferenced: services.isEmpty
        )

        if !kept.isEmpty {
            print("Note: not removing volume(s) '\(kept.sorted().joined(separator: "', '"))' — still used by services that weren't taken down.")
        }

        for name in remove.sorted() {
            guard (try? await ClientVolume.inspect(name)) != nil else {
                print("Warning: Volume '\(name)' not found")
                continue
            }
            print("Removing volume: \(name)")
            do {
                try await ClientVolume.delete(name: name)
                print("Successfully removed volume: \(name)")
            } catch {
                print("Error Removing Volume: \(error)")
            }
        }
    }

    private func stopAndDelete(
        client: ContainerClient,
        id: String,
        stopOptions: ContainerStopOptions
    ) async {
        print("Stopping container: \(id)")
        do {
            try await client.stop(id: id, opts: stopOptions)
            print("Successfully stopped container: \(id)")
        } catch {
            print("Error Stopping Container: \(error)")
        }

        print("Removing container: \(id)")
        do {
            try await client.delete(id: id)
            print("Successfully removed container: \(id)")
        } catch {
            do {
                try await client.delete(id: id, force: true)
                print("Successfully removed container: \(id)")
            } catch {
                print("Error Removing Container: \(error)")
            }
        }
    }
}
