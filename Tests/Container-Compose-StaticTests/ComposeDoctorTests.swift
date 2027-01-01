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
//===----------------------------------------------------------------------===//

import ArgumentParser
import Testing
@testable import ContainerComposeCore

struct ComposeDoctorTests {
    @Test(arguments: [
        ("container CLI version 1.7.1 (build: release, commit: abc1234)", "1.7.1"),
        ("container CLI version 1.7.2", "1.7.2"),
        ("container CLI version 1.10.0", "1.10.0"),
        ("container CLI version 2.0.0-rc.1", "2.0.0-rc.1"),
        ("container CLI version 1.7.1+build.5", "1.7.1+build.5"),
    ])
    func acceptsMinimumOrNewer(_ response: String, _ expected: String) throws {
        #expect(try ComposeDoctor.checkVersion(response) == expected)
    }

    @Test(arguments: [
        "container CLI version 1.5.0 (build: release, commit: unspeci)",
        "container CLI version 1.7.0",
        "container CLI version 1.7.1-rc.1",
        "container CLI version 0.9.9",
        "container CLI version 1.8.0+",
        "container CLI version 1.8.0-rc..1",
        "container CLI version 1.8.0-01",
        "container CLI version 1.08.0",
        "container CLI version 1.8.0+bad!",
        "unexpected output",
    ])
    func rejectsOlderOrUnreadableVersions(_ response: String) {
        #expect(throws: ValidationError.self) {
            try ComposeDoctor.checkVersion(response)
        }
    }

    @Test("The minimum version parses")
    func minimumVersionParses() {
        #expect(SemanticVersion(ComposeDoctor.minimumVersion) != nil)
    }

    @Test("Only an older Container version triggers a startup warning")
    func startupWarning() {
        let minimum = ComposeDoctor.minimumVersion
        let warning = Main.startupWarning(arguments: ["version"]) { "container CLI version 1.5.0" }
        #expect(warning == "Warning: Apple Container 1.5.0 may not be fully compatible with this version of Container-Compose. Update to \(minimum) or later.")

        for response in ["container CLI version \(minimum)", "container CLI version 2.0.0", "unknown"] {
            #expect(Main.startupWarning(arguments: ["version"]) { response } == nil)
        }
        #expect(Main.startupWarning(arguments: ["version"]) { throw ExitCode.failure } == nil)
    }

    @Test("Doctor checks the version itself", arguments: [["doctor"], ["-p", "app", "doctor"]])
    func doctorSkipsStartupCheck(arguments: [String]) {
        let warning = Main.startupWarning(arguments: arguments) {
            Issue.record("Unexpected version check")
            return ""
        }
        #expect(warning == nil)
    }
}
