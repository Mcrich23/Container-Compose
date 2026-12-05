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
import Foundation
import Darwin
@testable import ContainerComposeCore

@Suite("ComposeUp signal & stdin isolation")
struct ComposeUpSignalTests {

    @Test("streamCommand without -t isolates stdin to /dev/null")
    func streamCommandWithoutTtyUsesNullStdin() async throws {
        let composeUp = try ComposeUp.parse(["--cwd", FileManager.default.currentDirectoryPath])

        let exitCode = try await composeUp.streamCommand(
            "sh",
            args: ["-c", "test ! -t 0"],
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(exitCode == 0)
    }

    @Test("streamCommand with -t allocates a dedicated PTY without altering host TTY")
    func streamCommandWithTtyAllocatesIsolatedPty() async throws {
        let composeUp = try ComposeUp.parse(["--cwd", FileManager.default.currentDirectoryPath])

        var beforeTerm = termios()
        let hostIsTty = isatty(STDIN_FILENO) != 0
        if hostIsTty {
            tcgetattr(STDIN_FILENO, &beforeTerm)
        }

        // Include "-t" in args so streamCommand allocates an isolated PTY, and
        // disable isig inside the child to verify the host TTY is untouched.
        let exitCode = try await composeUp.streamCommand(
            "sh",
            args: ["-c", "test -t 0 && stty -isig", "--", "-t"],
            onStdout: { _ in },
            onStderr: { _ in }
        )
        #expect(exitCode == 0)

        if hostIsTty {
            var afterTerm = termios()
            tcgetattr(STDIN_FILENO, &afterTerm)
            #expect(beforeTerm.c_lflag == afterTerm.c_lflag)
        }
    }

    @Test("ActiveProcesses terminates running processes and rejects new ones on shutdown")
    func activeProcessesTerminateAll() async throws {
        let tracker = ActiveProcesses()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sleep")
        proc.arguments = ["30"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        let added = await tracker.add(proc)
        #expect(added == true)
        #expect(proc.isRunning == true)

        await tracker.terminateAll()
        proc.waitUntilExit()

        #expect(proc.isRunning == false)
        #expect(await tracker.isShuttingDown == true)

        let lateProc = Process()
        lateProc.executableURL = URL(fileURLWithPath: "/bin/sleep")
        lateProc.arguments = ["30"]
        lateProc.standardInput = FileHandle.nullDevice
        let addedAfterShutdown = await tracker.add(lateProc)
        #expect(addedAfterShutdown == false)
    }
}
