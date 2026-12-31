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

/// Splits string-form Compose commands and entrypoints into arguments without running a shell.
public enum ShellWords {
    public enum ParseError: String, Error {
        case unterminatedSingleQuote = "Unterminated single quote"
        case unterminatedDoubleQuote = "Unterminated double quote"
        case trailingEscape = "Expected a character after the trailing backslash"
    }

    /// Splits on unquoted whitespace and preserves quoted empty arguments.
    ///
    /// - Throws: A parsing error for an unmatched quote or an incomplete escape.
    public static func split(_ input: String) throws(ParseError) -> [String] {
        var words: [String] = []
        var current = ""
        var hasCurrent = false

        enum Quote {
            case none, single, double
        }
        var quote: Quote = .none

        var iterator = input.makeIterator()
        while let char = iterator.next() {
            switch quote {
            case .none:
                switch char {
                case " ", "\t", "\n", "\r":
                    if hasCurrent {
                        words.append(current)
                        current = ""
                        hasCurrent = false
                    }
                case "'":
                    quote = .single
                    hasCurrent = true
                case "\"":
                    quote = .double
                    hasCurrent = true
                case "\\":
                    guard let escaped = iterator.next() else { throw .trailingEscape }
                    current.append(escaped)
                    hasCurrent = true
                default:
                    current.append(char)
                    hasCurrent = true
                }
            case .single:
                if char == "'" {
                    quote = .none
                } else {
                    current.append(char)
                }
            case .double:
                if char == "\"" {
                    quote = .none
                } else if char == "\\" {
                    if let escaped = iterator.next() {
                        if "\"\\$`".contains(escaped) {
                            current.append(escaped)
                        } else {
                            current.append(char)
                            current.append(escaped)
                        }
                    } else {
                        current.append(char)
                    }
                } else {
                    current.append(char)
                }
            }
        }

        switch quote {
        case .single: throw .unterminatedSingleQuote
        case .double: throw .unterminatedDoubleQuote
        case .none: break
        }

        if hasCurrent {
            words.append(current)
        }

        return words
    }
}
