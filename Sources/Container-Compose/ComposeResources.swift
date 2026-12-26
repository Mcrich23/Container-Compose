import ContainerAPIClient
import ContainerResource

/// Shares resource names and ownership rules between creation and teardown.
enum ComposeResources {
    static let ownerKey = "io.container-compose.managed"
    static let projectKey = "com.docker.compose.project"

    static func labels(project: String, existing: [String: String] = [:]) -> [String: String] {
        var labels = existing
        labels[anonymousServiceKey] = nil
        labels[ownerKey] = "true"
        labels[projectKey] = project
        return labels
    }

    static func owns(_ labels: [String: String], project: String) -> Bool {
        labels[ownerKey] == "true" && labels[projectKey] == project
    }

    static func networkName(_ key: String, config: Network?, project: String) -> String {
        if config?.external?.isExternal == true {
            return config?.external?.name ?? config?.name ?? key
        }
        return config?.name ?? "\(project)_\(key)".lowercased()
    }

    static let anonymousServiceKey = "io.container-compose.anonymous-volume-service"

    /// An inactive service can still need its data even when it has no container.
    /// Compare resolved names so two keys pointing to the same volume stay together.
    struct VolumeSelection {
        private let selectedServices: Set<String>
        private let selected: Set<String>
        private let protected: Set<String>

        init(compose: DockerCompose, projectName: String, selectedServices: Set<String>, wholeProject: Bool) {
            self.selectedServices = selectedServices
            let names = ComposeDown.volumesToRemove(
                compose: compose, projectName: projectName, selectedServices: selectedServices,
                includeUnreferenced: wholeProject)
            selected = names.remove
            protected = names.kept
        }

        func includes(_ name: String, anonymousService: String?) -> Bool {
            guard !protected.contains(name) else { return false }
            if let anonymousService {
                return selectedServices.contains(anonymousService)
            }
            return selected.contains(name)
        }
    }

    static func cleanup(project: ComposeProject, volumes: Bool, wholeProject: Bool = true) async throws {
        let survivors = try await ContainerClient().list()
        let attachedNetworks = Set(survivors.flatMap { $0.configuration.networks.map(\.network) })
        let attachedVolumes = Set(survivors.flatMap { container in
            container.configuration.mounts.compactMap { mount -> String? in
                if case .volume(let name, _, _, _) = mount.type { return name }
                return nil
            }
        })
        let mountSources = Set(survivors.flatMap { $0.configuration.mounts.map(\.source) })
        let externalNetworks = Set((project.compose.networks ?? [:]).compactMap { key, config -> String? in
            guard config?.external?.isExternal == true else { return nil }
            return networkName(key, config: config, project: project.projectName)
        })
        let networkClient = NetworkClient()
        for network in try await networkClient.list() {
            guard !network.isBuiltin, network.id != NetworkClient.defaultNetworkName,
                  !externalNetworks.contains(network.id), !attachedNetworks.contains(network.id) else { continue }
            guard owns(network.configuration.labels.dictionary, project: project.projectName) else {
                if network.id.hasPrefix(project.projectName + "_") || project.compose.networks?[network.id] != nil {
                    print("Preserving network '\(network.id)': ownership is unproven.")
                }
                continue
            }
            try await networkClient.delete(id: network.id)
        }
        guard volumes else { return }
        let externalVolumes = Set((project.compose.volumes ?? [:]).compactMap { key, config -> String? in
            guard config?.external?.isExternal == true else { return nil }
            return composeNamedVolumeName(source: key, projectName: project.projectName, volumeDefinition: config)
        })
        let configuredVolumes = composeProjectNamedVolumeNames(compose: project.compose, projectName: project.projectName)
        let selection = VolumeSelection(
            compose: project.compose, projectName: project.projectName,
            selectedServices: Set(project.services.map(\.serviceName)), wholeProject: wholeProject)
        for volume in try await ClientVolume.list() {
            guard selection.includes(volume.name, anonymousService: volume.labels[anonymousServiceKey]) else { continue }
            guard !externalVolumes.contains(volume.name), !attachedVolumes.contains(volume.name), !mountSources.contains(volume.source) else { continue }
            guard owns(volume.labels, project: project.projectName) else {
                if volume.name.hasPrefix(project.projectName + "_") || configuredVolumes.contains(volume.name) {
                    print("Preserving volume '\(volume.name)': ownership is unproven.")
                }
                continue
            }
            try await ClientVolume.delete(name: volume.name)
        }
    }
}
