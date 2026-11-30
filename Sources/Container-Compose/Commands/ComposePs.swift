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
//  ComposePs.swift
//  Container-Compose
//
//  Implements the `ps` subcommand, which lists the state of a compose
//  project's containers.
//

import ArgumentParser
import ContainerCommands
import ContainerAPIClient
import Foundation
import Yams

public struct ComposePs: AsyncParsableCommand {
    public init() {}

    public static let configuration: CommandConfiguration = .init(
        commandName: "ps",
        abstract: "List containers for this compose project"
    )

    @Argument(help: "Specify the services to list")
    var services: [String] = []

    @Flag(
        name: [.customShort("a"), .customLong("all")],
        help: "Show all containers (default shows just running)")
    var all: Bool = false

    @Option(help: "Format the output")
    var format: OutputFormat = .table

    @OptionGroup
    var project: ComposeProjectOptions

    public func run() async throws {
        let resolved = try project.resolve(filteringBy: services)
        try Self.validateRequestedServices(services, in: resolved)

        let client = ContainerClient()
        let snapshots = try await client.list()

        let visible = Self.select(
            snapshots,
            for: resolved,
            all: all,
            id: { $0.id },
            labels: { $0.configuration.labels },
            isRunning: { $0.status == .running })

        let entries = visible.map { snapshot in
            Entry(
                name: snapshot.id,
                image: snapshot.configuration.image.reference,
                project: resolved.projectName,
                service: Self.serviceName(
                    containerID: snapshot.id,
                    labels: snapshot.configuration.labels,
                    in: resolved),
                state: snapshot.status.rawValue,
                labels: snapshot.configuration.labels,
                // Avoids naming the `PublishPort` type (not re-exported into
                // this module) by mapping inline.
                publishers: snapshot.configuration.publishedPorts.map {
                    Publisher(
                        url: "\($0.hostAddress)",
                        targetPort: Int($0.containerPort),
                        publishedPort: Int($0.hostPort),
                        protocol: $0.proto.rawValue)
                })
        }
        // JSON output for an empty listing is empty, like Docker's.
        let output = try Self.render(entries, as: format)
        if !output.isEmpty {
            print(output)
        }
    }
}

extension ComposePs {
    /// One row of `ps` output.
    ///
    /// The JSON keys match the fields `docker compose ps --format json` emits
    /// for the same data. Docker fields this tool can't report, such as
    /// `Health` and `ExitCode`, are omitted rather than filled with guesses.
    struct Entry: Encodable, Equatable {
        var name: String
        var image: String
        var project: String
        /// The compose service the container belongs to, or `nil` when an
        /// unlabeled container can't be traced back to one.
        var service: String?
        var state: String
        var labels: [String: String]
        var publishers: [Publisher]

        enum CodingKeys: String, CodingKey {
            case id = "ID"
            case name = "Name"
            case image = "Image"
            case project = "Project"
            case service = "Service"
            case state = "State"
            case status = "Status"
            case labels = "Labels"
            case publishers = "Publishers"
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            // Apple Container identifies containers by name, so the name is
            // also the ID.
            try container.encode(name, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encode(image, forKey: .image)
            try container.encode(project, forKey: .project)
            try container.encode(service ?? "", forKey: .service)
            try container.encode(state, forKey: .state)
            // Docker's `Status` is a sentence like "Up 2 minutes". The daemon
            // reports only the state, so both keys carry it.
            try container.encode(state, forKey: .status)
            try container.encode(labels, forKey: .labels)
            try container.encode(publishers, forKey: .publishers)
        }

        /// Published ports in `docker compose ps` table form, like
        /// `0.0.0.0:8080->80/tcp`.
        var portsDescription: String {
            publishers
                .map { "\($0.url):\($0.publishedPort)->\($0.targetPort)/\($0.protocol)" }
                .joined(separator: ", ")
        }
    }

    /// A published port, keyed like Docker Compose's `Publishers` entries.
    struct Publisher: Encodable, Equatable {
        var url: String
        var targetPort: Int
        var publishedPort: Int
        var `protocol`: String

        enum CodingKeys: String, CodingKey {
            case url = "URL"
            case targetPort = "TargetPort"
            case publishedPort = "PublishedPort"
            case `protocol` = "Protocol"
        }
    }

    /// Renders `entries` in the requested format.
    ///
    /// - Returns: An aligned table for `.table`. For `.json`, one JSON object
    ///   per line, matching `docker compose ps --format json`; an empty
    ///   listing produces an empty string.
    static func render(_ entries: [Entry], as format: OutputFormat) throws -> String {
        switch format {
        case .table:
            return TableFormatter.render(
                header: ["NAME", "IMAGE", "STATUS", "PORTS"],
                rows: entries.map { [$0.name, $0.image, $0.state, $0.portsDescription] })
        case .json:
            return try entries.map(OutputFormat.jsonLine).joined(separator: "\n")
        }
    }

    /// The compose service a container belongs to.
    ///
    /// Uses the `com.docker.compose.service` label when present. Unlabeled
    /// containers from older runs are matched by candidate name instead.
    ///
    /// - Returns: The service name, or `nil` when neither the label nor a
    ///   candidate name identifies one.
    static func serviceName(containerID: String, labels: [String: String], in project: ComposeProject) -> String? {
        if let service = labels["com.docker.compose.service"] {
            return service
        }
        return project.services.first { $0.candidateContainerNames.contains(containerID) }?.serviceName
    }
}

extension ComposePs {
    /// Fail fast on a typo'd/unknown service name, matching
    /// `docker compose ps <svc>` ("no such service: <svc>") — same contract
    /// #139 established for `up`.
    static func validateRequestedServices(_ requested: [String], in project: ComposeProject) throws {
        let defined: [(serviceName: String, service: Service)] = project.compose.services.compactMap { name, service in
            service.map { (name, $0) }
        }
        try Service.validateRequestedServices(requested, against: defined)
    }

    /// Selects and orders the containers `ps` shows: each resolved service's
    /// matches in the project's dependency order, filtered to running
    /// containers unless `all` is set. Generic over the container
    /// representation so the selection is unit-testable without daemon types.
    static func select<Container>(
        _ containers: [Container],
        for project: ComposeProject,
        all: Bool,
        id: (Container) -> String,
        labels: (Container) -> [String: String],
        isRunning: (Container) -> Bool
    ) -> [Container] {
        let ordered = project.services.flatMap { target in
            containers.filter {
                target.matches(containerID: id($0), labels: labels($0), projectName: project.projectName)
            }
        }
        return all ? ordered : ordered.filter(isRunning)
    }
}
