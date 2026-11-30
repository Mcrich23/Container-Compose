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
@testable import ContainerComposeCore

@Suite("Version Format Tests")
struct VersionFormatTests {

    @Test("Pretty output is the full version line")
    func pretty() throws {
        #expect(try Version.render(format: .pretty, short: false) == Main.versionString)
    }

    @Test("JSON output carries the bare version number")
    func json() throws {
        #expect(try Version.render(format: .json, short: false) == #"{"version":"\#(Main.version)"}"#)
    }

    @Test("--short prints only the version number regardless of format")
    func short() throws {
        #expect(try Version.render(format: .json, short: true) == Main.version)
        #expect(try Version.parse(["--short"]).short)
        #expect(try Version.parse(["--format", "json"]).format == .json)
    }
}
