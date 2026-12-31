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
/// Runs `down` first, then retries cleanup for any remaining containers
/// and unused project-owned networks and volumes. Each step is best effort
/// so a failed setup can still release the resources it created.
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

    let down = try? ComposeDown.parse(arguments)
    try? await down?.run()

    if let project {
        let client = ContainerClient()
        let containers = (try? await client.list()) ?? []
        for container in containers where project.services.contains(where: {
            $0.matches(containerID: container.id, labels: container.configuration.labels, projectName: project.projectName)
        }) {
            try? await client.delete(id: container.id, force: true)
        }

        try? await ComposeResources.cleanup(project: project, volumes: true)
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

/// Tears down a project created with `DockerComposeYamlFiles.copyYamlToTemporaryLocation`,
/// including its temporary directory.
func removeComposeProject(at base: URL, images: [String] = []) async {
    await removeComposeProject(
        arguments: ["--cwd", base.path(percentEncoded: false)], images: images, directory: base)
}
