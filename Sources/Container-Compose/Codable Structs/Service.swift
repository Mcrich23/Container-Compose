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
//  Service.swift
//  container-compose-app
//
//  Created by Morris Richman on 6/17/25.
//

import Foundation


/// Represents a single service definition within the `services` section.
/// One `ulimits:` entry.
///
/// Compose accepts either a single value (`nofile: 65535`) or a soft/hard pair
/// (`nofile: {soft: 20000, hard: 40000}`). `container run --ulimit` takes
/// `<type>=<soft>[:<hard>]`, so both forms are normalised to that string here.
///
/// Decoding is deliberately throwing: an entry this cannot understand fails the
/// whole file rather than nilling the map, which would drop the sibling entries
/// with it and give no sign that anything was lost.
private struct UlimitValue: Decodable {
    let flagValue: String

    private enum CodingKeys: String, CodingKey {
        case soft, hard
    }

    init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if let intValue = try? single.decode(Int.self) {
                flagValue = "\(intValue)"
                return
            }
            if let stringValue = try? single.decode(String.self) {
                flagValue = stringValue
                return
            }
        }

        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        let soft = try keyed.decode(Int.self, forKey: .soft)
        let hard = try keyed.decode(Int.self, forKey: .hard)
        flagValue = "\(soft):\(hard)"
    }
}

public struct Service: Codable, Hashable {
    /// Docker image name
    public let image: String?

    /// Build configuration if the service is built from a Dockerfile
    public let build: Build?

    /// Deployment configuration (primarily for Swarm)
    public let deploy: Deploy?

    /// Restart policy (e.g., 'unless-stopped', 'always')
    public let restart: String?

    /// Time Compose waits for the container to stop before sending SIGKILL.
    public let stop_grace_period: StopGracePeriod?

    /// Signal sent before the shutdown timeout expires.
    public let stop_signal: String?

    /// Healthcheck configuration
    public let healthcheck: Healthcheck?

    /// List of volume mounts (e.g., "hostPath:containerPath", "namedVolume:/path")
    public let volumes: [String]?

    /// Environment variables to set in the container
    public let environment: [String: String]?

    /// List of .env files to load environment variables from
    public let env_file: [String]?

    /// Port mappings (e.g., "hostPort:containerPort")
    public let ports: [String]?

    /// Command to execute in the container, overriding the image's default
    public let command: [String]?

    /// Services this service depends on (for startup order)
    public let depends_on: [String]?

    /// Service dependency options keyed by dependency service name.
    public let dependencyConditions: [String: ServiceDependency]?

    /// User or UID to run the container as
    public let user: String?

    /// Explicit name for the container instance
    public let container_name: String?

    /// User-defined labels applied to the container (e.g. `{ "foo": "bar" }`).
    /// Passed through as `--label key=value`; the `com.docker.compose.project` and
    /// `com.docker.compose.service` labels are additionally stamped by `ComposeUp`
    /// and take precedence over any user value for those keys.
    public let labels: [String: String]?

    /// List of networks the service will connect to
    public let networks: [String]?

    /// Service network options keyed by network name.
    public let networkConfigurations: [String: ServiceNetwork]?

    /// Container hostname
    public let hostname: String?

    /// Entrypoint to execute in the container, overriding the image's default
    public let entrypoint: [String]?

    /// Run container in privileged mode
    public let privileged: Bool?

    /// Mount container's root filesystem as read-only
    public let read_only: Bool?

    /// Linux capabilities to add, e.g. `NET_BIND_SERVICE`
    public let cap_add: [String]?

    /// Linux capabilities to drop, e.g. `ALL`
    public let cap_drop: [String]?

    /// Size of `/dev/shm`, e.g. `256m`
    public let shm_size: String?

    /// Compose `init:` — run an init process that reaps zombies.
    /// Named `runInit` because `init` is a Swift keyword; the wire name is
    /// restored by the `init` CodingKey below.
    public let runInit: Bool?

    /// Resource limits, e.g. `["nofile": "65535"]`
    public let ulimits: [String: String]?

    /// tmpfs mounts, Compose list form: `["/run:noexec,nosuid", "/tmp"]`
    public let tmpfs: [String]?

    /// Compose `network_mode`. Parsed so it can be reported; `container run`
    /// has no equivalent, see `ComposeUp.unsupportedOptionWarnings`.
    public let network_mode: String?

    /// Working directory inside the container
    public let working_dir: String?

    /// Platform architecture for the service
    public let platform: String?

    /// Service-specific config usage (primarily for Swarm)
    public let configs: [ServiceConfig]?

    /// Service-specific secret usage (primarily for Swarm)
    public let secrets: [ServiceSecret]?

    /// Keep STDIN open (-i flag for `container run`)
    public let stdin_open: Bool?

    /// Allocate a pseudo-TTY (-t flag for `container run`)
    public let tty: Bool?
    
    /// Memory limit shorthand (e.g., "512m", "1g") — top-level alternative to
    /// `deploy.resources.limits.memory`. Takes precedence when both are set.
    public let mem_limit: String?

    /// Additional `/etc/hosts` entries injected into the container. Each entry is a
    /// `"hostname:IP"` string. The special token `host-gateway` resolves to the host
    /// machine's IP as seen from inside the container.
    public let extra_hosts: [String]?

    /// Profile names that gate this service (per the Compose spec `profiles` key).
    /// A service with no profiles (nil/empty) is always eligible. A service with
    /// profiles is only eligible when at least one of them is active — unless the
    /// service is named explicitly on the command line, or is a dependency of an
    /// eligible service, both of which bypass the profile gate per the Compose spec.
    public let profiles: [String]?

    /// Other services that depend on this service
    public var dependedBy: [String] = []

    // Defines custom coding keys to map YAML keys to Swift properties
    enum CodingKeys: String, CodingKey {
        case image, build, deploy, restart, stop_signal, stop_grace_period, healthcheck, volumes, environment, env_file, ports, command, depends_on, user,
             container_name, labels, networks, hostname, entrypoint, privileged, read_only, working_dir, configs, secrets, stdin_open, tty, platform,
             mem_limit, extra_hosts, profiles, cap_add, cap_drop, shm_size, ulimits, tmpfs, network_mode
        case runInit = "init"
    }
    
    /// Public memberwise initializer for testing
    public init(
        image: String? = nil,
        build: Build? = nil,
        deploy: Deploy? = nil,
        restart: String? = nil,
        stop_grace_period: StopGracePeriod? = nil,
        stop_signal: String? = nil,
        healthcheck: Healthcheck? = nil,
        volumes: [String]? = nil,
        environment: [String: String]? = nil,
        env_file: [String]? = nil,
        ports: [String]? = nil,
        command: [String]? = nil,
        depends_on: [String]? = nil,
        dependencyConditions: [String: ServiceDependency]? = nil,
        user: String? = nil,
        container_name: String? = nil,
        labels: [String: String]? = nil,
        networks: [String]? = nil,
        networkConfigurations: [String: ServiceNetwork]? = nil,
        hostname: String? = nil,
        entrypoint: [String]? = nil,
        privileged: Bool? = nil,
        read_only: Bool? = nil,
        cap_add: [String]? = nil,
        cap_drop: [String]? = nil,
        shm_size: String? = nil,
        runInit: Bool? = nil,
        ulimits: [String: String]? = nil,
        tmpfs: [String]? = nil,
        network_mode: String? = nil,
        working_dir: String? = nil,
        platform: String? = nil,
        configs: [ServiceConfig]? = nil,
        secrets: [ServiceSecret]? = nil,
        stdin_open: Bool? = nil,
        tty: Bool? = nil,
        mem_limit: String? = nil,
        extra_hosts: [String]? = nil,
        profiles: [String]? = nil,
        dependedBy: [String] = []
    ) {
        self.image = image
        self.build = build
        self.deploy = deploy
        self.restart = restart
        self.stop_grace_period = stop_grace_period
        self.stop_signal = stop_signal
        self.healthcheck = healthcheck
        self.volumes = volumes
        self.environment = environment
        self.env_file = env_file
        self.ports = ports
        self.command = command
        self.depends_on = depends_on
        self.dependencyConditions = dependencyConditions
        self.user = user
        self.container_name = container_name
        self.labels = labels
        self.networks = networks
        self.networkConfigurations = networkConfigurations
        self.hostname = hostname
        self.entrypoint = entrypoint
        self.privileged = privileged
        self.read_only = read_only
        self.cap_add = cap_add
        self.cap_drop = cap_drop
        self.shm_size = shm_size
        self.runInit = runInit
        self.ulimits = ulimits
        self.tmpfs = tmpfs
        self.network_mode = network_mode
        self.working_dir = working_dir
        self.platform = platform
        self.configs = configs
        self.secrets = secrets
        self.stdin_open = stdin_open
        self.tty = tty
        self.mem_limit = mem_limit
        self.extra_hosts = extra_hosts
        self.profiles = profiles
        self.dependedBy = dependedBy
    }

    /// Custom initializer to handle decoding and basic validation.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        build = try container.decodeIfPresent(Build.self, forKey: .build)
        deploy = try container.decodeIfPresent(Deploy.self, forKey: .deploy)
        
        // Ensure that a service has either an image or a build context.
        guard image != nil || build != nil else {
            throw DecodingError.dataCorruptedError(forKey: .image, in: container, debugDescription: "Service must have either 'image' or 'build' specified.")
        }

        restart = try container.decodeIfPresent(String.self, forKey: .restart)
        stop_signal = try container.decodeIfPresent(String.self, forKey: .stop_signal)
        if let stop_signal {
            do { _ = try ComposeStopOptions.validateSignal(stop_signal) }
            catch { throw DecodingError.dataCorruptedError(forKey: .stop_signal, in: container, debugDescription: "Invalid stop_signal: \(stop_signal)") }
        }
        stop_grace_period = try container.decodeIfPresent(StopGracePeriod.self, forKey: .stop_grace_period)
        healthcheck = try container.decodeIfPresent(Healthcheck.self, forKey: .healthcheck)
        volumes = try container.decodeIfPresent([String].self, forKey: .volumes)

        // `environment:` accepts both forms per the Compose spec:
        //   environment:                          environment:
        //     KEY: value                            - KEY=value
        //     OTHER: value          equivalent       - OTHER=value
        //                                            - INHERIT_FROM_HOST
        // Try the map form first; fall back to list form.
        if let asMap = try? container.decodeIfPresent([String: String].self, forKey: .environment) {
            environment = asMap
        } else if let asList = try? container.decodeIfPresent([String].self, forKey: .environment) {
            environment = Service.parseEnvironmentList(asList)
        } else {
            environment = nil
        }

        // `env_file` accepts three forms per the Compose spec:
        //   env_file: path.env               → single string
        //   env_file: [path1.env, path2.env] → array of strings
        //   env_file:                         → array of {path:, required:?} dicts (Compose 2.x extended form)
        //     - path: optional.env
        //       required: false
        // Arrays may also mix plain strings and dict entries.
        // Missing optional files (required: false) are loaded silently as empty — loadEnvFile
        // already suppresses read errors, which is the correct behaviour for optional files.
        struct EnvFileEntry: Decodable {
            let path: String
            init(from decoder: Decoder) throws {
                if let s = try? decoder.singleValueContainer().decode(String.self) {
                    path = s
                } else {
                    enum Keys: String, CodingKey { case path }
                    let c = try decoder.container(keyedBy: Keys.self)
                    path = try c.decode(String.self, forKey: .path)
                }
            }
        }
        if let entries = try? container.decodeIfPresent([EnvFileEntry].self, forKey: .env_file) {
            env_file = entries.map(\.path)
        } else if let single = try? container.decodeIfPresent(String.self, forKey: .env_file) {
            env_file = [single]
        } else {
            env_file = nil
        }

        ports = try container.decodeIfPresent([String].self, forKey: .ports)

        // Decode 'command' which can be either a single string or an array of
        // strings. Per the Compose spec, the string form is shorthand for the
        // equivalent word-split list — not a single argv entry — so it's tokenized
        // with ShellWords rather than kept as one element (see ShellWords.swift).
        if let cmdArray = try? container.decodeIfPresent([String].self, forKey: .command) {
            command = cmdArray
        } else if let cmdString = try? container.decodeIfPresent(String.self, forKey: .command) {
            command = ShellWords.split(cmdString)
        } else {
            command = nil
        }
        
        if let dependsOnString = try? container.decodeIfPresent(String.self, forKey: .depends_on) {
            depends_on = [dependsOnString]
            dependencyConditions = [dependsOnString: ServiceDependency()]
        } else if let dependsOnArray = try? container.decodeIfPresent([String].self, forKey: .depends_on) {
            depends_on = dependsOnArray
            dependencyConditions = Dictionary(uniqueKeysWithValues: dependsOnArray.map { ($0, ServiceDependency()) })
        } else if let dependsOnMap = try? container.decodeIfPresent([String: ServiceDependency?].self, forKey: .depends_on) {
            let normalized = dependsOnMap.mapValues { $0 ?? ServiceDependency() }
            depends_on = normalized.keys.sorted()
            dependencyConditions = normalized
        } else {
            depends_on = nil
            dependencyConditions = nil
        }
        user = try container.decodeIfPresent(String.self, forKey: .user)

        container_name = try container.decodeIfPresent(String.self, forKey: .container_name)
        if try !container.contains(.labels) || container.decodeNil(forKey: .labels) {
            labels = nil
        } else if let map = try? container.decode([String: String].self, forKey: .labels) {
            labels = map
        } else {
            let entries = try container.decode([String].self, forKey: .labels)
            labels = entries.reduce(into: [:]) { result, entry in
                let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                result[String(parts[0])] = parts.count == 2 ? String(parts[1]) : ""
            }
        }
        if let networkArray = try? container.decodeIfPresent([String].self, forKey: .networks) {
            networks = networkArray
            networkConfigurations = Dictionary(uniqueKeysWithValues: networkArray.map { ($0, ServiceNetwork()) })
        } else if let networkMap = try? container.decodeIfPresent([String: ServiceNetwork?].self, forKey: .networks) {
            let normalized = networkMap.mapValues { $0 ?? ServiceNetwork() }
            networks = normalized.keys.sorted()
            networkConfigurations = normalized
        } else {
            networks = nil
            networkConfigurations = nil
        }
        hostname = try container.decodeIfPresent(String.self, forKey: .hostname)
        
        // Decode 'entrypoint' which can be either a single string or an array of
        // strings; the string form is word-split the same way as 'command' above.
        if let entrypointArray = try? container.decodeIfPresent([String].self, forKey: .entrypoint) {
            entrypoint = entrypointArray
        } else if let entrypointString = try? container.decodeIfPresent(String.self, forKey: .entrypoint) {
            entrypoint = ShellWords.split(entrypointString)
        } else {
            entrypoint = nil
        }

        privileged = try container.decodeIfPresent(Bool.self, forKey: .privileged)
        read_only = try container.decodeIfPresent(Bool.self, forKey: .read_only)
        cap_add = try container.decodeIfPresent([String].self, forKey: .cap_add)
        cap_drop = try container.decodeIfPresent([String].self, forKey: .cap_drop)
        shm_size = try container.decodeIfPresent(String.self, forKey: .shm_size)
        runInit = try container.decodeIfPresent(Bool.self, forKey: .runInit)
        ulimits = try container
            .decodeIfPresent([String: UlimitValue].self, forKey: .ulimits)?
            .mapValues(\.flagValue)

        // List form is the common one; a bare string is also legal. Anything else
        // throws rather than silently becoming nil.
        if !container.contains(.tmpfs) {
            tmpfs = nil
        } else if let list = try? container.decode([String].self, forKey: .tmpfs) {
            tmpfs = list
        } else {
            tmpfs = [try container.decode(String.self, forKey: .tmpfs)]
        }
        network_mode = try container.decodeIfPresent(String.self, forKey: .network_mode)
        working_dir = try container.decodeIfPresent(String.self, forKey: .working_dir)
        configs = try container.decodeIfPresent([ServiceConfig].self, forKey: .configs)
        secrets = try container.decodeIfPresent([ServiceSecret].self, forKey: .secrets)
        stdin_open = try container.decodeIfPresent(Bool.self, forKey: .stdin_open)
        tty = try container.decodeIfPresent(Bool.self, forKey: .tty)
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        if let s = try? container.decodeIfPresent(String.self, forKey: .mem_limit) {
            mem_limit = s
        } else if let i = try? container.decodeIfPresent(Int.self, forKey: .mem_limit) {
            mem_limit = "\(i)"
        } else {
            mem_limit = nil
        }

        // `extra_hosts` accepts two forms per the Compose spec:
        //   extra_hosts:               extra_hosts:
        //     - "hostname:IP"    or      hostname: IP
        //     - "other:host-gateway"
        // The list form is most common; the map form is normalised to list form here.
        if let list = try? container.decodeIfPresent([String].self, forKey: .extra_hosts) {
            extra_hosts = list
        } else if let map = try? container.decodeIfPresent([String: String].self, forKey: .extra_hosts) {
            extra_hosts = map.map { "\($0.key):\($0.value)" }
        } else {
            extra_hosts = nil
        }

        // `profiles` is a plain list of strings per the Compose spec (no shorthand
        // single-string form).
        profiles = try container.decodeIfPresent([String].self, forKey: .profiles)
    }

    /// True when this service should be included by default given the currently
    /// active profiles. Per the Compose spec: a service with no `profiles` is
    /// always eligible; a service with `profiles` is eligible only when at least
    /// one of them is active. This gate is bypassed entirely for services named
    /// explicitly on the command line and for dependencies of an eligible service
    /// (see `selectServices(from:requestedServices:activeProfiles:)`).
    public func isProfileEligible(activeProfiles: Set<String>) -> Bool {
        guard let profiles, !profiles.isEmpty else { return true }
        return !Set(profiles).isDisjoint(with: activeProfiles)
    }

    /// The stop timeout passed to Apple Container, using Compose's 10-second
    /// default when the service does not specify `stop_grace_period`.
    public var stopTimeoutInSeconds: Int32 {
        stop_grace_period?.timeoutInSeconds ?? StopGracePeriod.defaultTimeoutInSeconds
    }
    
    /// Translates the list-form of `environment:` into the same `[String: String]`
    /// shape produced by the map form. Handles two cases:
    ///   - `KEY=value`  → `KEY: value`  (split on first `=`; later `=` chars
    ///                                   stay in the value, so DSN-style values
    ///                                   like `postgres://u:p@h/db?sslmode=req`
    ///                                   round-trip correctly)
    ///   - `KEY`        → `KEY: <process env value, or "">`  (Compose's
    ///                                   "inherit from host" shorthand; if
    ///                                   the host doesn't define it, falls
    ///                                   back to an empty string)
    static func parseEnvironmentList(_ entries: [String]) -> [String: String] {
        var dict: [String: String] = [:]
        for entry in entries {
            if let eqIdx = entry.firstIndex(of: "=") {
                let key = String(entry[..<eqIdx])
                let value = String(entry[entry.index(after: eqIdx)...])
                dict[key] = value
            } else {
                dict[entry] = ProcessInfo.processInfo.environment[entry] ?? ""
            }
        }
        return dict
    }

    /// Returns the services in topological order based on `depends_on` relationships.
    public static func topoSortConfiguredServices(
        _ services: [(serviceName: String, service: Service)]
    ) throws -> [(serviceName: String, service: Service)] {
        
        var visited = Set<String>()
        var visiting = Set<String>()
        var sorted: [(String, Service)] = []

        func visit(_ name: String, from service: String? = nil) throws {
            guard var serviceTuple = services.first(where: { $0.serviceName == name }) else { return }
            if let service {
                serviceTuple.service.dependedBy.append(service)
            }
            
            if visiting.contains(name) {
                throw NSError(domain: "ComposeError", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Cyclic dependency detected involving '\(name)'"
                ])
            }
            guard !visited.contains(name) else { return }

            visiting.insert(name)
            for depName in serviceTuple.service.depends_on ?? [] {
                try visit(depName, from: name)
            }
            visiting.remove(name)
            visited.insert(name)
            sorted.append(serviceTuple)
        }

        for (serviceName, _) in services {
            if !visited.contains(serviceName) {
                try visit(serviceName)
            }
        }

        return sorted
    }

    /// Groups the selected services into launch WAVES for a parallel `up`. Every
    /// service in `levels[k]` has all of its in-set `depends_on` dependencies in
    /// some earlier wave, so every service in one wave can be `container run`
    /// launched concurrently (issue #128). Level 0 (no in-set dependencies)
    /// comes first.
    ///
    /// - `depends_on` entries naming a service that is not in `services` are
    ///   ignored — mirroring `topoSortConfiguredServices` and the way
    ///   profile-excluded dependencies are tolerated.
    /// - Throws (same `NSError`/"ComposeError" shape as `topoSortConfiguredServices`)
    ///   on a dependency cycle, including a self-dependency, *before* returning —
    ///   so a cyclic graph can never deadlock the concurrent launch.
    /// - Order within a wave follows the caller's service order but is otherwise
    ///   unspecified (the services in a wave are meant to start concurrently).
    static func dependencyLevels(
        _ services: [(serviceName: String, service: Service)]
    ) throws -> [[String]] {
        let byName = Dictionary(uniqueKeysWithValues: services.map { ($0.serviceName, $0.service) })

        var level: [String: Int] = [:]
        var visiting: Set<String> = []

        func computeLevel(_ name: String) throws -> Int {
            if let cached = level[name] { return cached }
            guard let service = byName[name] else { return 0 }  // out-of-set dep → already satisfied
            if visiting.contains(name) {
                throw NSError(domain: "ComposeError", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Cyclic dependency detected involving '\(name)'"
                ])
            }
            visiting.insert(name)
            var maxDepLevel = -1
            for dep in service.depends_on ?? [] where byName[dep] != nil {
                maxDepLevel = max(maxDepLevel, try computeLevel(dep))
            }
            visiting.remove(name)
            let resolved = maxDepLevel + 1
            level[name] = resolved
            return resolved
        }

        var waves: [[String]] = []
        for (name, _) in services {
            let lvl = try computeLevel(name)
            while waves.count <= lvl { waves.append([]) }
            waves[lvl].append(name)
        }
        return waves
    }

    /// Validates that every explicitly requested service name exists among the
    /// services defined in the compose file. Mirrors `docker compose up <svc>`,
    /// which fails with "no such service: <svc>" rather than silently selecting
    /// nothing — the latter previously left a foreground `up` hanging forever.
    /// - Parameters:
    ///   - requested: Service names passed on the command line (may be empty).
    ///   - defined: All services declared in the compose file.
    /// - Throws: `ComposeError.noSuchService` for the first requested name that
    ///   is not defined.
    static func validateRequestedServices(
        _ requested: [String],
        against defined: [(serviceName: String, service: Service)]
    ) throws {
        let definedNames = Set(defined.map(\.serviceName))
        for name in requested where !definedNames.contains(name) {
            throw ComposeError.noSuchService(name)
        }
    }

    /// Selects the services `up`, `build`, and `down` should act on by default,
    /// applying both explicit service-name filtering and Compose `profiles` gating.
    ///
    /// Per the Compose spec, `profiles` gating is bypassed in two cases:
    ///   - a service named explicitly in `requestedServices`
    ///   - a service reached only as a `depends_on` dependency of an eligible
    ///     service (its own `profiles` are ignored)
    /// When `requestedServices` is empty, the seed set is every service that
    /// is profile-eligible for `activeProfiles` (unprofiled, or one of its
    /// profiles is active); dependencies of that seed are then pulled in
    /// regardless of their own profile.
    static func selectServices(
        from services: [(serviceName: String, service: Service)],
        requestedServices: [String],
        activeProfiles: Set<String> = []
    ) -> [(serviceName: String, service: Service)] {
        let servicesByName = Dictionary(uniqueKeysWithValues: services.map { ($0.serviceName, $0.service) })

        let seedNames: [String]
        if !requestedServices.isEmpty {
            seedNames = requestedServices
        } else {
            seedNames = services
                .filter { $0.service.isProfileEligible(activeProfiles: activeProfiles) }
                .map(\.serviceName)
        }

        var selected = Set<String>()

        func include(_ serviceName: String) {
            guard let service = servicesByName[serviceName], selected.insert(serviceName).inserted else {
                return
            }

            for dependency in service.depends_on ?? [] {
                include(dependency)
            }
        }

        for serviceName in seedNames {
            include(serviceName)
        }

        return services.filter { selected.contains($0.serviceName) }
    }
}

extension Service {
    /// Resolves the platform to pull this service's image for.
    ///
    /// The service's explicit `platform:` key takes precedence. When the key
    /// is absent and `CONTAINER_DEFAULT_PLATFORM` is set in `environment`,
    /// resolution is deferred to `container image pull`, which honors that
    /// variable itself. Otherwise the host platform (`linux/arm64`) is used.
    ///
    /// - Parameter environment: The environment to consult for
    ///   `CONTAINER_DEFAULT_PLATFORM`. Defaults to the process environment;
    ///   injectable for testing.
    /// - Returns: A platform string to pass to `container image pull`, or
    ///   `nil` to let `container` resolve the platform itself.
    /// - Important: Temporary workaround. Upstream is converging on
    ///   host-platform-by-default pull semantics (apple/container#913, the
    ///   umbrella for #83/#455). Once a `container` release ships that, the
    ///   nil path behaves correctly natively: delete this method and pass
    ///   `service.platform` straight through at its two call sites (`up`'s
    ///   implicit pull and `pull`).
    public func effectivePullPlatform(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let platform { return platform }
        if environment["CONTAINER_DEFAULT_PLATFORM"]?.isEmpty == false { return nil }
        return "linux/arm64"
    }
}
