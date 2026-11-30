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
//  ProjectCleanup.swift
//  Container-Compose
//
//  Cleanup shared by the dynamic test suites.
//

import ContainerAPIClient
import Foundation

@testable import ContainerComposeCore

/// Tears down everything a dynamic test created for a compose project.
///
/// Runs `down` with `arguments`, then deletes, in order:
///
/// 1. The project's containers, which `down` only stops. They're found by the
///    compose project label or by the names `up` gives each service,
///    including `container_name`.
/// 2. The project's named volumes, using the names `up` creates them under.
/// 3. The project's top-level networks.
/// 4. `images`, then `directory` when given.
///
/// External volumes and networks are left alone, as is the `default` network.
/// Every step ignores failures so a test can call this from `defer` after a
/// failed expectation, or after `up` never created anything.
///
/// - Important: Network names aren't scoped to the project, so a network the
///   compose file declares is deleted even if it existed before the test.
///   Give test networks unique names.
///
/// - Parameters:
///   - arguments: The project options the test passed to `up`, such as
///     `["--cwd", path]`.
///   - images: Image references the test built and should remove, as
///     written in the compose file.
///   - directory: A temporary directory to delete afterward.
func removeComposeProject(arguments: [String], images: [String] = [], directory: URL? = nil) async {
    // Resolve before `down` so the names match what `up` used.
    let project = try? ComposeProjectOptions.parse(arguments).resolve()

    var down = try? ComposeDown.parse(arguments)
    try? await down?.run()

    if let project {
        let client = ContainerClient()
        let containers = (try? await client.list()) ?? []
        for container in containers where project.services.contains(where: {
            $0.matches(containerID: container.id, labels: container.configuration.labels, projectName: project.projectName)
        }) {
            try? await client.delete(id: container.id, force: true)
        }

        // Volumes and networks can't be deleted while a container uses them,
        // so they go after the containers.
        for volume in namedVolumes(of: project) {
            try? await ClientVolume.delete(name: volume)
        }
        let networks = NetworkClient()
        for network in networkNames(of: project) {
            try? await networks.delete(id: network)
        }
    }

    for image in images {
        try? await ClientImage.delete(reference: normalizedImageReference(image))
    }

    if let directory {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Expands a short image reference the way the image store keys it, so
/// `app:latest` becomes `docker.io/library/app:latest` and `org/app:latest`
/// becomes `docker.io/org/app:latest`.
///
/// Matching exactly, rather than by name suffix, keeps cleanup from deleting
/// an unrelated image like `someorg/app:latest`.
private func normalizedImageReference(_ reference: String) -> String {
    let components = reference.split(separator: "/")
    guard components.count > 1 else {
        return "docker.io/library/\(reference)"
    }
    // A first component with a `.` or `:`, or `localhost`, is a registry host.
    let first = components[0]
    if first.contains(".") || first.contains(":") || first == "localhost" {
        return reference
    }
    return "docker.io/\(reference)"
}

/// The names `up` creates the project's named volumes under: every
/// non-external top-level volume, plus named sources in service `volumes`
/// entries. Bind mounts are skipped.
private func namedVolumes(of project: ComposeProject) -> Set<String> {
    let definitions = project.compose.volumes ?? [:]
    var sources = Set(definitions.keys)
    for service in project.compose.services.values.compactMap({ $0 }) {
        for entry in service.volumes ?? [] {
            guard let source = entry.split(separator: ":", maxSplits: 1).first.map(String.init) else { continue }
            // Matches how `up` tells bind mounts from named volumes.
            if !source.contains("/"), !source.hasPrefix(".") {
                sources.insert(source)
            }
        }
    }
    return Set(sources.compactMap { source in
        let definition = definitions[source] ?? nil
        guard definition?.external?.isExternal != true else { return nil }
        return composeNamedVolumeName(source: source, projectName: project.projectName, volumeDefinition: definition)
    })
}

/// The names `up` creates the project's top-level networks under: each
/// network's `name`, or its key. External networks and `default` are
/// excluded.
private func networkNames(of project: ComposeProject) -> Set<String> {
    Set((project.compose.networks ?? [:]).compactMap { key, network in
        guard network?.external?.isExternal != true else { return nil }
        let name = network?.name ?? key
        return name == "default" ? nil : name
    })
}

/// Tears down a project created with `DockerComposeYamlFiles.copyYamlToTemporaryLocation`,
/// including its temporary directory.
func removeComposeProject(at base: URL, images: [String] = []) async {
    await removeComposeProject(
        arguments: ["--cwd", base.path(percentEncoded: false)], images: images, directory: base)
}
