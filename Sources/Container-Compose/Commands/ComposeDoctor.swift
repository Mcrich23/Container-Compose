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

// limitations under the License.

import ArgumentParser
import Foundation

struct ComposeDoctor: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Check the installed Apple Container CLI version"
    )

    /// The oldest Apple Container release this build supports.
    ///
    /// - Important: Keep this in sync with the `container` version in
    ///   `Package.resolved`.
    static let minimumVersion = "1.7.1"

    func run() throws {
        print(Main.versionString)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["container", "--version"]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let response = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw ValidationError("Could not run container --version. \(response)")
        }
        let version = try Self.checkVersion(response)
        print("Apple Container \(version) meets the minimum version, \(Self.minimumVersion).")
    }

    /// Reads the version from `container --version` output and checks it
    /// against ``minimumVersion``.
    ///
    /// Newer releases pass. A prerelease of the minimum version, such as
    /// `1.7.1-rc.1`, fails because it predates that release.
    ///
    /// - Returns: The installed version as printed, including any suffix.
    /// - Throws: A `ValidationError` when the output has no readable version
    ///   or the version is older than ``minimumVersion``.
    static func checkVersion(_ response: String) throws -> String {
        guard let match = response.wholeMatch(
            of: /container CLI version ([0-9]+\.[0-9]+\.[0-9]+[^\s]*)(?: \([^\r\n]*\))?/
        ), let installed = SemanticVersion(String(match.1)),
              let minimum = SemanticVersion(Self.minimumVersion)
        else {
            throw ValidationError("Could not read the Apple Container version from: \(response)")
        }

        guard installed >= minimum else {
            throw ValidationError(
                "Found Apple Container \(match.1). Container-Compose requires \(Self.minimumVersion) or later."
            )
        }

        return String(match.1)
    }
}

/// The parts of a semantic version that decide ordering.
///
/// Build metadata after `+` is ignored, as semantic versioning specifies.
/// Prereleases sort before their release, but two prereleases of the same
/// version compare equal because ``ComposeDoctor`` only needs to know whether
/// a version is at least a stable release.
struct SemanticVersion: Comparable {
    var components: [Int]
    var isPrerelease: Bool

    /// Parses `major.minor.patch` with an optional `-prerelease` or
    /// `+build` suffix.
    ///
    /// - Returns: `nil` when the version doesn't have exactly three numeric
    ///   components.
    init?(_ string: String) {
        let withoutBuild = string.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let parts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let fields = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { Int($0) }
        guard fields.count == 3, numbers.count == 3 else { return nil }
        components = numbers
        isPrerelease = parts.count > 1
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.components != rhs.components {
            return lhs.components.lexicographicallyPrecedes(rhs.components)
        }
        return lhs.isPrerelease && !rhs.isPrerelease
    }
}
