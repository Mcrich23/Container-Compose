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
import Yams
import TerminalProgress
@testable import ContainerComposeCore

@Suite("Compose pull Tests")
struct ComposePullTests {

    /// A resolved project where the shared selection has already expanded
    /// `web`'s dependency on `db` (topological order: db before web).
    private func expandedProject() throws -> ComposeProject {
        let compose = try YAMLDecoder().decode(
            DockerCompose.self,
            from: """
            name: demo
            services:
              web:
                image: nginx
                depends_on: [db]
              db:
                image: postgres
            """)
        let targets = [
            ComposeProject.ServiceTarget(
                serviceName: "db", service: Service(image: "postgres"),
                candidateContainerNames: ["demo-db", "db.demo"]),
            ComposeProject.ServiceTarget(
                serviceName: "web", service: Service(image: "nginx"),
                candidateContainerNames: ["demo-web", "web.demo"]),
        ]
        return ComposeProject(compose: compose, projectName: "demo", services: targets)
    }

    // MARK: - Service selection

    @Test("Explicitly requested services do not pull their dependencies")
    func requestedServicesExcludeDependencies() throws {
        let targets = ComposePull.pullTargets(in: try expandedProject(), requested: ["web"], includeDeps: false)
        #expect(targets.map(\.serviceName) == ["web"])
    }

    @Test("--include-deps pulls the expanded dependency set")
    func includeDepsPullsDependencies() throws {
        let targets = ComposePull.pullTargets(in: try expandedProject(), requested: ["web"], includeDeps: true)
        #expect(targets.map(\.serviceName) == ["db", "web"])
    }

    @Test("No requested services pulls the whole selection")
    func defaultPullsEverything() throws {
        let targets = ComposePull.pullTargets(in: try expandedProject(), requested: [], includeDeps: false)
        #expect(targets.map(\.serviceName) == ["db", "web"])
    }

    // MARK: - Image reference resolution

    @Test("Variables in image references resolve from the environment")
    func imageVariableResolution() {
        let service = Service(image: "${REGISTRY}/app:${TAG}")
        let image = ComposePull.resolvedImage(for: service, environment: ["REGISTRY": "ghcr.io/acme", "TAG": "1.2"])
        #expect(image == "ghcr.io/acme/app:1.2")
    }

    @Test("Variable defaults apply when the variable is unset")
    func imageVariableDefault() {
        let service = Service(image: "nginx:${CC_PULL_TEST_UNSET:-latest}")
        #expect(ComposePull.resolvedImage(for: service, environment: [:]) == "nginx:latest")
    }

    @Test("Plain references pass through and build-only services resolve to nil")
    func imagePassthroughAndBuildOnly() throws {
        #expect(ComposePull.resolvedImage(for: Service(image: "nginx:1.27"), environment: [:]) == "nginx:1.27")
        let buildOnly = try YAMLDecoder().decode(Service.self, from: "build: .\n")
        #expect(ComposePull.resolvedImage(for: buildOnly, environment: [:]) == nil)
    }

    // MARK: - CLI parsing

    @Test("pull accepts service arguments alongside the project option group")
    func pullParsesArguments() throws {
        let cmd = try ComposePull.parse(["web", "db"])
        #expect(cmd.services == ["web", "db"])
        #expect(!cmd.includeDeps)
    }

    @Test("pull accepts --include-deps")
    func pullParsesIncludeDeps() throws {
        let cmd = try ComposePull.parse(["--include-deps", "web"])
        #expect(cmd.includeDeps)
    }

    @Test("pull accepts the shared -f/--cwd project options")
    func pullParsesProjectOptions() throws {
        let cmd = try ComposePull.parse(["-f", "my-compose.yaml", "--cwd", "/tmp"])
        #expect(cmd.project.composeFileOptions.composeFilename == "my-compose.yaml")
        #expect(cmd.project.cwd == "/tmp")
    }
}

extension ComposePullTests {

    private func target(_ name: String, image: String?) -> ComposeProject.ServiceTarget {
        ComposeProject.ServiceTarget(
            serviceName: name,
            service: Service(image: image),
            candidateContainerNames: ["demo-\(name)"])
    }

    @Test("Equivalent image names share a pull only on the same platform")
    func normalizedPulls() {
        let targets = ["linux/arm64", "linux/arm64", "linux/amd64"].enumerated().map { index, platform in
            ComposeProject.ServiceTarget(
                serviceName: "service\(index)",
                service: Service(image: index == 0 ? "alpine" : "docker.io/library/alpine:latest", platform: platform),
                candidateContainerNames: [])
        }
        let (items, _) = ComposePull.pullPlan(for: targets)
        #expect(items.map(\.services) == [["service0", "service1"], ["service2"]])
        #expect(items.first?.image == "alpine")
    }

    @Test("Progress rows leave space for the header and cursor")
    func terminalHeight() {
        #expect(PullProgressDisplay.fits(imageCount: 3, rows: 5))
        #expect(!PullProgressDisplay.fits(imageCount: 3, rows: 4))
        #expect(!PullProgressDisplay.fits(imageCount: 1, rows: 0))
    }

    @Test("Services sharing an image pull it once, order preserved")
    func planDeduplicatesSharedImages() {
        let (items, buildOnly) = ComposePull.pullPlan(
            for: [target("a", image: "alpine:3"), target("b", image: "nginx:1"), target("c", image: "alpine:3")])
        #expect(items.map(\.image) == ["alpine:3", "nginx:1"])
        #expect(items[0].services == ["a", "c"])
        #expect(buildOnly.isEmpty)
    }

    @Test("Build-only services are reported separately, not pulled")
    func planSeparatesBuildOnly() {
        let (items, buildOnly) = ComposePull.pullPlan(
            for: [target("web", image: "nginx:1"), target("builder", image: nil)])
        #expect(items.map(\.image) == ["nginx:1"])
        #expect(buildOnly == ["builder"])
    }

    // MARK: - Progress rendering

    @Test("Progress line shows a bar, percent and sizes")
    func renderSizeProgress() {
        var line = PullProgressDisplay.Line(label: "web (nginx:1)")
        line.phase = "Fetching"
        line.size = 50
        line.totalSize = 100
        line.started = 1
        let rows = PullProgressDisplay.render([line], width: 80, now: 3.5)
        #expect(rows[0] == "[+] Pulling 0/1")
        #expect(rows[1].contains("web (nginx:1) Fetching  [██████████░░░░░░░░░░] 50%"))
        #expect(rows[1].contains(" / "))
        #expect(rows[1].hasSuffix("2.5s"))
    }

    @Test("Shared images have one row and narrow terminals keep the bar")
    func renderSharedImage() {
        let (items, _) = ComposePull.pullPlan(for: [
            target("web", image: "app"), target("worker", image: "app"),
        ])
        let line = PullProgressDisplay.Line(
            label: items[0].label, phase: "Unpacking", items: 1, totalItems: 4, started: 0)
        let wide = PullProgressDisplay.render([line], width: 80, now: 1)
        #expect(wide[1].contains("web, worker (app) Unpacking"))
        #expect(wide[1].contains("25% 1 / 4"))
        let narrow = PullProgressDisplay.render([line], width: 48, now: 1)
        #expect(narrow[1].contains("… Unpacking ["))
        #expect(narrow[1].contains("25%"))
        #expect(narrow[1].hasSuffix("1.0s"))
    }

    @Test("Progress events accumulate into the line")
    func applyEvents() {
        var line = PullProgressDisplay.Line(label: "x")
        for event: ProgressUpdateEvent in [.addTotalSize(200), .addSize(50), .addSize(50), .setTotalItems(4), .addItems(1)] {
            PullProgressDisplay.apply(event, to: &line)
        }
        #expect(line.size == 100)
        #expect(line.totalSize == 200)
        #expect(line.items == 1 && line.totalItems == 4)
    }

    @Test("Finished and failed lines replace the bar")
    func renderTerminalStates() {
        let lines = [
            PullProgressDisplay.Line(label: "db", started: 1, finished: 2, done: true),
            PullProgressDisplay.Line(label: "cache", started: 1, finished: 3, done: true, error: "boom\nmore"),
            PullProgressDisplay.Line(label: "web"),
        ]
        let rows = PullProgressDisplay.render(lines, width: 60, now: 10)
        #expect(rows[0] == "[+] Pulling 2/3")
        #expect(rows[1].contains("db    Pulled"))
        #expect(rows[1].hasSuffix("1.0s"))
        #expect(rows[2].contains("cache Error"))
        #expect(rows[2].hasSuffix("2.0s"))
        #expect(!rows[2].contains("\n"))
        #expect(rows[3].contains("web   Waiting"))
    }
}
