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
import Rainbow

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

        do {
            let version = try Self.checkVersion(Self.versionOutput())
            print("[✓]".green, "Apple Container \(version) is compatible.")
        } catch {
            print("[✗]".red, error)
            throw ExitCode.failure
        }
    }

    static func versionOutput() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["container", "--version"]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            throw ValidationError("Couldn’t run `container --version`. \(error.localizedDescription)")
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let response = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus == 127 {
            throw ValidationError("Couldn’t find Apple Container. Install version \(minimumVersion) or later and make sure `container` is on your PATH.")
        }
        guard process.terminationStatus == 0 else {
            throw ValidationError("Couldn’t run `container --version`. \(response)")
        }
        return response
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
        let result = try parseVersion(response)
        if let warning = result.warning {
            throw ValidationError(warning)
        }
        return result.version
    }

    static func parseVersion(_ response: String) throws -> (version: String, warning: String?) {
        guard let match = response.wholeMatch(
            of: /container CLI version (\S+)(?: \([^\r\n]*\))?/
        ), let installed = SemanticVersion(String(match.1)),
              let minimum = SemanticVersion(Self.minimumVersion)
        else {
            throw ValidationError("Couldn’t read the Apple Container version. Run `container --version` to check the output.")
        }

        let version = String(match.1)
        let warning = installed < minimum
            ? "Apple Container \(version) may not be fully compatible with this version of Container-Compose. Update to \(minimumVersion) or later."
            : nil
        return (version, warning)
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
        let sections = string.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        let version = sections[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard version.dropFirst().allSatisfy({ Self.validIdentifiers($0, prerelease: true) }),
              sections.dropFirst().allSatisfy({ Self.validIdentifiers($0, prerelease: false) }) else { return nil }
        let fields = version[0].split(separator: ".", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { Int($0) }
        guard fields.count == 3, numbers.count == 3,
              numbers.map(String.init).joined(separator: ".") == version[0] else { return nil }
        components = numbers
        isPrerelease = version.count > 1
    }

    private static func validIdentifiers(_ suffix: Substring, prerelease: Bool) -> Bool {
        suffix.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            guard part.wholeMatch(of: /[0-9A-Za-z-]+/) != nil else { return false }
            if prerelease, part.count > 1, part.first == "0", part.allSatisfy(\.isNumber) {
                return false
            }
            return true
        }
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.components != rhs.components {
            return lhs.components.lexicographicallyPrecedes(rhs.components)
        }
        return lhs.isPrerelease && !rhs.isPrerelease
    }
}
