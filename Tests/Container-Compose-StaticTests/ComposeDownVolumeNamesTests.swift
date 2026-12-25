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
import Yams
@testable import ContainerComposeCore

@Suite("Compose down volume names")
struct ComposeDownVolumeNamesTests {
    @Test("Named volumes use project prefixes and skip bind mounts and external volumes")
    func namedVolumeNamesSkipExternalAndBindMounts() throws {
        let compose = try YAMLDecoder().decode(
            DockerCompose.self,
            from: """
            services:
              db:
                image: postgres
                volumes:
                  - data:/var/lib/postgresql
                  - ./init:/docker-entrypoint-initdb.d
                  - extra:/extra
              app:
                image: alpine
                volumes:
                  - ext:/ext
            volumes:
              data:
              ext:
                external: true
                name: shared-ext
            """
        )

        let names = composeProjectNamedVolumeNames(compose: compose, projectName: "volume-names")
        #expect(names == ["volume-names_data", "volume-names_extra"])
    }

    private static let sharedVolumeCompose = """
        services:
          web:
            image: nginx
            volumes:
              - shared:/shared
              - web-cache:/cache
          db:
            image: postgres
            volumes:
              - shared:/shared
              - db-data:/var/lib/postgresql
        volumes:
          shared:
          web-cache:
          db-data:
          unused:
        """

    @Test("Down with named services keeps volumes other services still use")
    func namedServicesKeepSharedVolumes() throws {
        let compose = try YAMLDecoder().decode(DockerCompose.self, from: Self.sharedVolumeCompose)

        let (remove, kept) = ComposeDown.volumesToRemove(
            compose: compose,
            projectName: "p",
            selectedServices: ["web"],
            includeUnreferenced: false
        )
        #expect(remove == ["p_web-cache"])
        #expect(kept == ["p_shared"])
    }

    @Test("Whole-project down removes every named volume, including unreferenced ones")
    func wholeProjectRemovesAllVolumes() throws {
        let compose = try YAMLDecoder().decode(DockerCompose.self, from: Self.sharedVolumeCompose)

        let (remove, kept) = ComposeDown.volumesToRemove(
            compose: compose,
            projectName: "p",
            selectedServices: ["web", "db"],
            includeUnreferenced: true
        )
        #expect(remove == ["p_shared", "p_web-cache", "p_db-data", "p_unused"])
        #expect(kept.isEmpty)
    }

    @Test("Whole-project down keeps volumes of services skipped by an inactive profile")
    func wholeProjectKeepsVolumesOfUnselectedServices() throws {
        let compose = try YAMLDecoder().decode(DockerCompose.self, from: Self.sharedVolumeCompose)

        let (remove, kept) = ComposeDown.volumesToRemove(
            compose: compose,
            projectName: "p",
            selectedServices: ["web"],
            includeUnreferenced: true
        )
        #expect(remove == ["p_web-cache", "p_unused"])
        #expect(kept == ["p_shared", "p_db-data"])
    }
}
