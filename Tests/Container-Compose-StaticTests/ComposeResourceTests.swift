import Testing
import Yams
@testable import ContainerComposeCore

struct ComposeResourceTests {
    @Test func signalsDecodeAndValidate() throws {
        for value in ["SIGUSR1", "USR1", "10"] {
            let service = try YAMLDecoder().decode(Service.self, from: "image: alpine\nstop_signal: '\(value)'")
            #expect(ComposeStopOptions.resolve(for: service).signal == value)
        }
        for value in ["INVALID", "0", "999", ""] {
            #expect(throws: (any Error).self) {
                _ = try YAMLDecoder().decode(Service.self, from: "image: alpine\nstop_signal: '\(value)'")
            }
        }
    }
}
