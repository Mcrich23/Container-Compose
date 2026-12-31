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

import Foundation
import Rainbow
import TerminalProgress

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
    private var interactive: Bool
    private var frame = 0
    private(set) var hasFailures = false

    init(labels: [String]) {
        self.lines = labels.map { Line(label: $0) }
        self.interactive = isatty(STDOUT_FILENO) == 1
    }

    func start() {
        guard interactive else { return }
        draw(initial: true)
    }

    func animate() async {
        guard interactive else { return }
        while interactive && lines.contains(where: { !$0.done }) {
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
                guard interactive else { return }
                for line in lines where line.error != nil { printResult(line) }
            }
        } else {
            printResult(lines[index])
        }
    }

    private func printResult(_ line: Line) {
        if let error = line.error {
            print("Error pulling \(line.label): \(error)")
        } else {
            print("Pulled \(line.label)")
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

    /// Leave room for the header and the cursor below the last image.
    static func fits(imageCount: Int, rows: Int) -> Bool {
        imageCount + 2 <= rows
    }

    private func draw(initial: Bool = false) {
        var size = winsize()
        _ = ioctl(STDOUT_FILENO, TIOCGWINSZ, &size)
        guard Self.fits(imageCount: lines.count, rows: Int(size.ws_row)) else {
            interactive = false
            for line in lines where line.done { printResult(line) }
            return
        }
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
