import Foundation
import Observation

/// Projects live as one JSON file each, so they are easy to back up, sync, or inspect.
@Observable
final class ProjectStore {
    private(set) var projects: [Project] = []

    let directory: URL
    @ObservationIgnored private var pendingSaves: [UUID: Task<Void, Never>] = [:]

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    static var defaultDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["DELINEATE_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Delineate/Projects", isDirectory: true)
    }

    func project(_ id: UUID?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    @discardableResult
    func create(name: String, blocks: [Block] = []) -> Project {
        let project = Project(name: name, blocks: blocks)
        projects.insert(project, at: 0)
        write(project)
        return project
    }

    /// Applies a change and schedules a save. `touch` marks the project as edited.
    func update(_ id: UUID, touch: Bool = true, _ change: (inout Project) -> Void) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        var project = projects[index]
        change(&project)
        guard project != projects[index] else { return }
        if touch { project.updatedAt = Date() }
        projects[index] = project
        scheduleSave(id)
    }

    func updateBlock(_ blockID: UUID, in projectID: UUID, _ change: (inout Block) -> Void) {
        update(projectID) { project in
            guard let index = project.blocks.firstIndex(where: { $0.id == blockID }) else { return }
            change(&project.blocks[index])
        }
    }

    func delete(_ id: UUID) {
        pendingSaves.removeValue(forKey: id)?.cancel()
        projects.removeAll { $0.id == id }
        let url = fileURL(id)
        // Deleted projects go to the Trash so a slip is recoverable.
        if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) == nil {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Writes anything still waiting on the save timer. Called when the app quits.
    func flush() {
        let waiting = Array(pendingSaves.keys)
        pendingSaves.values.forEach { $0.cancel() }
        pendingSaves.removeAll()
        waiting.compactMap(project).forEach(write)
    }

    // MARK: Files

    private func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        projects = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(Project.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func scheduleSave(_ id: UUID) {
        pendingSaves[id]?.cancel()
        pendingSaves[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.pendingSaves[id] = nil
            if let project = self.project(id) { self.write(project) }
        }
    }

    private func write(_ project: Project) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(project).write(to: fileURL(project.id), options: .atomic)
        } catch {
            NSLog("Delineate could not save project %@: %@", project.name, String(describing: error))
        }
    }
}
