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
//  OutputFormat.swift
//  Container-Compose
//
//  The `--format` option shared by subcommands that print listings.
//

import ArgumentParser
import Foundation

/// The output styles a listing subcommand accepts through `--format`.
///
/// `table` prints aligned columns for people. `json` prints the same data with
/// the field names Docker Compose uses, so scripts written against
/// `docker compose … --format json` can read it.
enum OutputFormat: String, CaseIterable, ExpressibleByArgument {
    case table
    case json
}

extension OutputFormat {
    /// Encodes `value` as a single line of JSON with sorted keys.
    ///
    /// Sorted keys keep the output stable across runs. Slashes are left
    /// unescaped so image references stay readable.
    static func jsonLine<Value: Encodable>(_ value: Value) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }
}
