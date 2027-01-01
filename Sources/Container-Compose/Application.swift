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
import ArgumentParser
import Rainbow

public struct Main: AsyncParsableCommand {
    private static let commandName: String = "container-compose"
    private static let version: String = "1.3.1"
    public static var versionString: String {
        "\(commandName) version \(version)"
    }
    public static let configuration: CommandConfiguration = .init(
        commandName: Self.commandName,
        abstract: "A tool to use and manage Docker Compose files with Apple Container",
        version: Self.versionString,
        subcommands: [
            ComposeUp.self,
            ComposeDown.self,
            ComposeBuild.self,
            ComposePull.self,
            ComposePs.self,
            ComposePort.self,
            ComposeImages.self,
            ComposeDoctor.self,
            Version.self
        ])
    
    @OptionGroup
    var composeFileOptions: ComposeFileOptions

    public init() {}

    package static func startupWarning(arguments: [String]) -> String? {
        guard let warning = startupWarning(arguments: arguments, versionOutput: ComposeDoctor.versionOutput) else {
            return nil
        }
        return isatty(STDERR_FILENO) == 1 ? warning.yellow : warning
    }

    static func startupWarning(
        arguments: [String],
        versionOutput: () throws -> String
    ) -> String? {
        // Doctor already reports version problems, including when project options precede it.
        if arguments.contains("doctor"), (try? parseAsRoot(arguments)) is ComposeDoctor {
            return nil
        }
        guard let result = try? ComposeDoctor.parseVersion(versionOutput()),
              let warning = result.warning else { return nil }
        return "Warning: \(warning)"
    }
}
