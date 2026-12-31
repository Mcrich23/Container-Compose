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
import TestHelpers
import Testing

@Suite("Concurrent pulls", .containerDependent, .serialized)
struct ComposePullTests {
    private final class BundleToken {}

    @Test("A failed pull leaves other images running to completion and returns failure")
    func partialFailure() throws {
        let project = try DockerComposeYamlFiles.copyYamlToTemporaryLocation(yaml: """
            services:
              first:
                image: docker.io/library/alpine:latest
              second:
                image: docker.io/library/nginx:alpine
              broken:
                image: "invalid image"
            """)
        defer { try? FileManager.default.removeItem(at: project.base) }
        let process = Process()
        process.executableURL = Bundle(for: BundleToken.self).bundleURL
            .deletingLastPathComponent().appending(path: "container-compose")
        process.arguments = ["pull", "--cwd", project.base.path(percentEncoded: false)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 1)
        #expect(output.contains("Error pulling broken"))
        #expect(output.contains("Pulled first"))
        #expect(output.contains("Pulled second"))
        #expect(!output.contains("\u{1B}["))
    }
}
