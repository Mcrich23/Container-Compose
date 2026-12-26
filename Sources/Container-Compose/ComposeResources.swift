import ContainerAPIClient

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

    static let anonymousServiceKey = "io.container-compose.anonymous-volume-service"

    /// An inactive service can still need its data even when it has no container.
    /// Compare resolved names so two keys pointing to the same volume stay together.
    struct VolumeSelection {
        private let selectedServices: Set<String>
        private let wholeProject: Bool
        private var selected = Set<String>()
        private var protected = Set<String>()

        init(compose: DockerCompose, projectName: String, selectedServices: Set<String>, wholeProject: Bool) {
            self.selectedServices = selectedServices
            self.wholeProject = wholeProject
            for (serviceName, service) in compose.services {
                for mount in service?.volumes ?? [] {
                    guard let separator = mount.firstIndex(of: ":") else { continue }
                    let source = String(mount[..<separator])
                    guard !source.isEmpty, !source.contains("/"), !source.hasPrefix(".") else { continue }
                    let name = composeNamedVolumeName(
                        source: source, projectName: projectName, volumeDefinition: compose.volumes?[source] ?? nil)
                    if selectedServices.contains(serviceName) {
                        selected.insert(name)
                    } else {
                        protected.insert(name)
                    }
                }
            }
        }

        func includes(_ name: String, anonymousService: String?) -> Bool {
            guard !protected.contains(name) else { return false }
            if let anonymousService {
                return selectedServices.contains(anonymousService)
            }
            return wholeProject || selected.contains(name)
        }
    }

    static func cleanup(project: ComposeProject, volumes: Bool, wholeProject: Bool = true) async throws {
        guard volumes else { return }
        let survivors = try await ContainerClient().list()
        let attachedVolumes = Set(survivors.flatMap { container in
            container.configuration.mounts.compactMap { mount -> String? in
                if case .volume(let name, _, _, _) = mount.type { return name }
                return nil
            }
        })
        let mountSources = Set(survivors.flatMap { $0.configuration.mounts.map(\.source) })
        let externalVolumes = Set((project.compose.volumes ?? [:]).compactMap { key, config -> String? in
            guard config?.external?.isExternal == true else { return nil }
            return composeNamedVolumeName(source: key, projectName: project.projectName, volumeDefinition: config)
        })
        let configuredVolumes = Set((project.compose.volumes ?? [:]).map { key, config in
            composeNamedVolumeName(source: key, projectName: project.projectName, volumeDefinition: config)
        })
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
