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
import Foundation
import Rainbow
import TerminalProgress
import Yams

public struct ComposePull: AsyncParsableCommand {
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
    var logging: Flags.Logging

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

        let (items, buildOnly) = Self.pullPlan(for: targets)
        for serviceName in buildOnly {
            // Build-only services have no image to pull; compose builds these.
            print("Skipping \(serviceName) (no image, built from a Dockerfile)")
        }
        guard !items.isEmpty else {
            if lookupFailed { throw ExitCode.failure }
            return
        }

        let display = PullProgressDisplay(labels: items.map(\.label), interactive: isatty(STDOUT_FILENO) == 1)
        await display.start()
        async let animation: Void = display.animate()

        await withTaskGroup(of: Void.self) { group in
            var remaining = items.enumerated().makeIterator()

            func startNext() {
                guard let (index, item) = remaining.next() else { return }
                group.addTask {
                    do {
                        try await Self.pull(item) { await display.update(index, $0) }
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
    static func pullPlan(for targets: [ComposeProject.ServiceTarget]) -> (items: [PullItem], buildOnly: [String]) {
        var items: [PullItem] = []
        var buildOnly: [String] = []
        var indexByKey: [String: Int] = [:]

        for target in targets {
            guard let image = target.service.image else {
                buildOnly.append(target.serviceName)
                continue
            }
            let platform = target.service.effectivePullPlatform()
            let key = "\(image)|\(platform ?? "")"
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
        _ item: PullItem,
        progress: @escaping @Sendable (PullProgressDisplay.Update) async -> Void
    ) async throws {
        await progress(.phase("Fetching"))
        let config = try await ClientHealthCheck.loadContainerSystemConfig()
        let platform = try DefaultPlatform.resolve(platform: item.platform, os: nil, arch: nil)

        let image = try await ClientImage.pull(
            reference: item.image, platform: platform, scheme: .https, containerSystemConfig: config,
            progressUpdate: { await progress(.events($0)) })

        await progress(.phase("Unpacking"))
        try await image.unpack(platform: platform, progressUpdate: { await progress(.events($0)) })
    }
}

/// Renders one progress line per concurrent pull. On a terminal the lines are
/// redrawn in place; otherwise only start and finish lines are printed.
actor PullProgressDisplay {
    enum Update: Sendable {
        case phase(String)
        case events([ProgressUpdateEvent])
    }

    struct Line {
        var label: String
        var phase = "Waiting"
        var size: Int64 = 0
        var totalSize: Int64 = 0
        var items = 0
        var totalItems = 0
        var started: TimeInterval?
        var finished: TimeInterval?
        var done = false
        var error: String?
    }

    private var lines: [Line]
    private let interactive: Bool
    private var frame = 0
    private(set) var hasFailures = false

    init(labels: [String], interactive: Bool) {
        self.lines = labels.map { Line(label: $0) }
        self.interactive = interactive
    }

    func start() {
        guard interactive else { return }
        draw(initial: true)
    }

    func animate() async {
        guard interactive else { return }
        while lines.contains(where: { !$0.done }) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard lines.contains(where: { !$0.done }) else { return }
            frame += 1
            draw()
        }
    }

    func update(_ index: Int, _ update: Update) {
        switch update {
        case .phase(let phase):
            if !interactive && phase == "Fetching" { print("Pulling \(lines[index].label)...") }
            if lines[index].started == nil { lines[index].started = ProcessInfo.processInfo.systemUptime }
            lines[index].phase = phase
            lines[index].size = 0
            lines[index].totalSize = 0
            lines[index].items = 0
            lines[index].totalItems = 0
        case .events(let events):
            for event in events { Self.apply(event, to: &lines[index]) }
        }
    }

    func finish(_ index: Int, error: Error?) {
        lines[index].done = true
        lines[index].finished = ProcessInfo.processInfo.systemUptime
        if let error {
            lines[index].error = String(describing: error)
            hasFailures = true
        }
        if interactive {
            if lines.allSatisfy(\.done) {
                draw()
                for line in lines {
                    if let error = line.error { print("Error pulling \(line.label): \(error)") }
                }
            }
        } else if let message = lines[index].error {
            print("Error pulling \(lines[index].label): \(message)")
        } else {
            print("Pulled \(lines[index].label)")
        }
    }

    static func apply(_ event: ProgressUpdateEvent, to line: inout Line) {
        switch event {
        case .addSize(let n): line.size += n
        case .setSize(let n): line.size = n
        case .addTotalSize(let n): line.totalSize += n
        case .setTotalSize(let n): line.totalSize = n
        case .addItems(let n): line.items += n
        case .setItems(let n): line.items = n
        case .addTotalItems(let n): line.totalItems += n
        case .setTotalItems(let n): line.totalItems = n
        default: break
        }
    }

    private func draw(initial: Bool = false) {
        var size = winsize()
        _ = ioctl(STDOUT_FILENO, TIOCGWINSZ, &size)
        let width = size.ws_col > 0 ? Int(size.ws_col) - 1 : 79
        let rows = Self.render(lines, width: width, now: ProcessInfo.processInfo.systemUptime, frame: frame)
        var out = initial ? "" : "\u{1B}[\(rows.count)A"
        for row in rows { out += "\u{1B}[2K" + row + "\n" }
        FileHandle.standardOutput.write(Data(out.utf8))
    }

    static func render(_ lines: [Line], width: Int, now: TimeInterval, frame: Int = 0) -> [String] {
        let completed = lines.count(where: \.done)
        let header = "[+] Pulling \(completed)/\(lines.count)"
        let spinner = Array("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")
        let labelWidth = min(lines.map(\.label.count).max() ?? 0, max(1, width / 3))
        let rows = lines.map { line in
            let icon: String
            let status: String
            if line.error != nil {
                icon = "✘".red
                status = "Error"
            } else if line.done {
                icon = "✔".green
                status = "Pulled"
            } else {
                icon = line.started == nil ? "○" : String(spinner[frame % spinner.count]).cyan
                status = line.phase
            }
            let label = line.label.count > labelWidth
                ? String(line.label.prefix(labelWidth - 1)) + "…"
                : line.label.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
            let elapsed = line.started.map { String(format: "%.1fs", (line.finished ?? now) - $0) } ?? ""
            let available = width - 3 - elapsed.count
            var body = "\(label) \(status)"
            if !line.done {
                let prefix = "\(label) " + status.padding(toLength: 10, withPad: " ", startingAt: 0)
                let progress = Self.progress(line, width: available - prefix.count - 1)
                if !progress.isEmpty { body = prefix + progress }
            }
            if body.count >= available { return " \(icon) " + body.prefix(max(0, width - 3)) }
            return " \(icon) " + body.padding(toLength: available, withPad: " ", startingAt: 0) + elapsed
        }
        return [String(header.prefix(width))] + rows
    }

    private static func progress(_ line: Line, width: Int) -> String {
        let fraction: Double?
        let detail: String
        if line.totalSize > 0 {
            fraction = Double(line.size) / Double(line.totalSize)
            detail = "\(Self.bytes(line.size)) / \(Self.bytes(line.totalSize))"
        } else if line.totalItems > 0 {
            fraction = Double(line.items) / Double(line.totalItems)
            detail = "\(line.items) / \(line.totalItems)"
        } else {
            fraction = nil
            detail = ""
        }
        guard let fraction else { return "" }
        let clamped = min(max(fraction, 0), 1)
        let percent = "\(Int(clamped * 100))%"
        guard width >= 12 else { return width >= percent.count ? percent : "" }
        let size = width >= 21 + detail.count ? " \(detail)" : ""
        let length = min(20, width - 7 - size.count)
        let filled = Int(clamped * Double(length))
        let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: length - filled)
        return "[\(bar)] \(percent)\(size)"
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
