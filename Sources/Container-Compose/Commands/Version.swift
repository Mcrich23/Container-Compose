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
//  Version.swift
//  Container-Compose
//
//  Created by Container Compose Contributors
//

import ArgumentParser
import Foundation

public struct Version: ParsableCommand {

    public static let configuration: CommandConfiguration = .init(
        commandName: "version",
        abstract: "Display the version information"
    )

    @Option(help: "Format the output")
    var format: Format = .pretty

    @Flag(help: "Show only the version number")
    var short: Bool = false

    /// Output styles for `version`, matching `docker compose version --format`.
    enum Format: String, CaseIterable, ExpressibleByArgument {
        case pretty
        case json
    }

    public func run() throws {
        print(try Self.render(format: format, short: short))
    }

    /// Renders the version in the requested style.
    ///
    /// - Returns: The bare version number when `short` is set, which takes
    ///   precedence over `format`, like `docker compose version --short`.
    ///   Otherwise the full version line for `.pretty`, or
    ///   `{"version":"<number>"}` for `.json`.
    static func render(format: Format, short: Bool) throws -> String {
        if short {
            return Main.version
        }
        switch format {
        case .pretty:
            return Main.versionString
        case .json:
            return try OutputFormat.jsonLine(["version": Main.version])
        }
    }
    
    public init() {}
}
