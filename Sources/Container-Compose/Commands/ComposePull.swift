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
//  ComposePull.swift
//  Container-Compose
//

import ArgumentParser
import ContainerAPIClient
import ContainerCommands
import ContainerPersistence
import Foundation
import TerminalProgress
import Yams

public struct ComposePull: AsyncLoggableCommand {
    public init() {}

    public static let configuration: CommandConfiguration = .init(
        commandName: "pull",
        abstract: "Pull images for services defined in a compose file"
    )

    @Argument(help: "Services to pull (pulls all if omitted)")
    var services: [String] = []

    @Flag(name: .long, help: "Also pull images for the services that requested services depend on")
    var includeDeps: Bool = false

    @Option(name: .long, help: "Override pull_policy for service images (always, missing).",
            transform: { try PullPolicy.cliValue($0, allowed: [.always, .missing]) })
    var policy: PullPolicy?

    func effectivePolicy(for service: Service) -> PullPolicy {
        policy ?? service.pull_policy ?? .always
    }

    @OptionGroup
    var project: ComposeProjectOptions

    @OptionGroup
    public var logOptions: Flags.Logging

    public mutating func run() async throws {
        let resolved = try project.resolve(filteringBy: services)

        // Fail fast on a typo'd/unknown service name — same contract #139
        // established for `up` ("no such service: <svc>").
        let defined: [(serviceName: String, service: Service)] = resolved.compose.services.compactMap { name, service in
            service.map { (name, $0) }
        }
        try Service.validateRequestedServices(services, against: defined)

        let selected = Self.pullTargets(in: resolved, requested: services, includeDeps: includeDeps)
        var targets: [ComposeProject.ServiceTarget] = []
        var lookupFailed = false
        // Services sharing an image can have different pull policies.
        for target in selected {
            do {
                if try await includeInPullPlan(target.service) { targets.append(target) }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                print("Error checking image for \(target.serviceName): \(error)")
                lookupFailed = true
            }
        }

        // Build-only projects can skip the pull without a running Container service.
        let config = targets.contains { $0.service.image != nil }
            ? try await ClientHealthCheck.loadContainerSystemConfig()
            : ContainerSystemConfig()
        let (items, buildOnly) = Self.pullPlan(for: targets, config: config)
        for serviceName in buildOnly {
            // Build-only services have no image to pull; compose builds these.
            print("Skipping \(serviceName) (no image, built from a Dockerfile)")
        }
        guard !items.isEmpty else {
            if lookupFailed { throw ExitCode.failure }
            return
        }

        log.debug("Pulling \(items.count) distinct images for \(targets.count) services")
        let display = PullProgressDisplay(labels: items.map(\.label))
        await display.start()
        async let animation: Void = display.animate()

        await withTaskGroup(of: Void.self) { group in
            var remaining = items.enumerated().makeIterator()

            func startNext() {
                guard let (index, item) = remaining.next() else { return }
                group.addTask {
                    do {
                        try await Self.pull(item, config: config) { await display.update(index, $0) }
                        await display.finish(index, error: nil)
                    } catch {
                        await display.finish(index, error: error)
                    }
                }
            }

            for _ in 0..<Self.maxConcurrentPulls { startNext() }
            for await _ in group { startNext() }
        }
        await animation
        if await display.hasFailures || lookupFailed {
            throw ExitCode.failure
        }
    }

    private func includeInPullPlan(_ service: Service) async throws -> Bool {
        // Keep build-only services in the plan so it can report why they were skipped.
        guard let image = service.image else { return true }
        let policy = effectivePolicy(for: service)
        switch policy {
        case .never, .build: return false
        case .always: return true
        case .missing, .ifNotPresent:
            let local = try await PullPolicy.isLocal(image, platform: service.effectivePullPlatform())
            return policy.shouldPull(image: image, local: local)
        }
    }

    /// The services `pull` acts on. The shared selection expands `depends_on`
    /// (which `up` needs to start dependencies), but `docker compose pull
    /// <svc>` pulls only the named services unless `--include-deps` is passed —
    /// so explicit requests are narrowed back to the requested names.
    static func pullTargets(
        in project: ComposeProject,
        requested: [String],
        includeDeps: Bool
    ) -> [ComposeProject.ServiceTarget] {
        guard !requested.isEmpty, !includeDeps else { return project.services }
        return project.services.filter { requested.contains($0.serviceName) }
    }

    /// The image reference to pull for a service, with `${VAR}` /
    /// `${VAR:-default}` placeholders resolved from the environment file —
    /// a literal `${...}` is not a valid registry reference. `nil` for
    /// build-only services (no `image:` key).
    static func resolvedImage(for service: Service, environment: [String: String]) -> String? {
        service.image.map { resolveVariable($0, with: environment) }
    }

    /// Maximum simultaneous pulls. Each pull downloads up to three layers at
    /// once, so this bounds total registry connections.
    static let maxConcurrentPulls = 3

    /// One deduplicated pull and the services that use it.
    struct PullItem: Equatable, Sendable {
        let image: String
        let platform: String?
        var services: [String]

        var label: String { "\(services.joined(separator: ", ")) (\(image))" }
    }

    /// Groups targets into pull items, one per distinct image and platform, in
    /// service order.
    ///
    /// - Returns: The pull items, and the build-only services (no `image:`).
    static func pullPlan(
        for targets: [ComposeProject.ServiceTarget], config: ContainerSystemConfig = .init()
    ) -> (items: [PullItem], buildOnly: [String]) {
        var items: [PullItem] = []
        var buildOnly: [String] = []
        var indexByKey: [String: Int] = [:]

        for target in targets {
            guard let image = target.service.image else {
                buildOnly.append(target.serviceName)
                continue
            }
            let platform = target.service.effectivePullPlatform()
            // Invalid references still get their own failure without aborting the other pulls.
            let reference = (try? ClientImage.normalizeReference(image, containerSystemConfig: config)) ?? image
            let key = "\(reference)|\(platform ?? "")"
            if let index = indexByKey[key] {
                items[index].services.append(target.serviceName)
            } else {
                indexByKey[key] = items.count
                items.append(PullItem(image: image, platform: platform, services: [target.serviceName]))
            }
        }
        return (items, buildOnly)
    }

    /// Pulls and unpacks one image, reporting progress. Always pulls, even when
    /// the image exists locally: refreshing a moving tag like `:latest` is the
    /// point of an explicit `pull`.
    ///
    /// Calls the client API directly rather than `container image pull`, whose
    /// single-line progress bar can't share the terminal with concurrent pulls.
    private static func pull(
        _ item: PullItem, config: ContainerSystemConfig,
        progress: @escaping @Sendable (PullProgressDisplay.Update) async -> Void
    ) async throws {
        await progress(.phase("Fetching"))
        let platform = try DefaultPlatform.resolve(platform: item.platform, os: nil, arch: nil)

        let image = try await ClientImage.pull(
            reference: item.image, platform: platform, scheme: .https, containerSystemConfig: config,
            progressUpdate: { await progress(.events($0)) })

        await progress(.phase("Unpacking"))
        try await image.unpack(platform: platform, progressUpdate: { await progress(.events($0)) })
    }
}
