//
//  ProjectStore.swift
//  HT Edit
//

import Foundation

/// Everything needed to open a project again as it was left: its clips (with
/// their ids, which word ids are made from), the edits, and the finished
/// transcripts, so nothing is transcribed again.
nonisolated struct ProjectFile: Codable, Equatable, Sendable {
    static let formatVersion = 1

    struct SavedClip: Codable, Equatable, Sendable {
        var id: UUID
        var url: URL
    }

    var version = formatVersion
    var id: UUID
    var name: String
    var savedAt: Date
    var clips: [SavedClip]
    var deletedWordIDs: [String]
    var markers: [Marker]
    var settings: SilenceSettings
    var cutsNonSpeech: Bool
    /// `EditorLayout.rawValue`.
    var layout: String
    /// Finished transcripts, by clip id (`UUID.uuidString`).
    var transcripts: [String: [TranscriptSegment]]
}

/// A project in File ▸ Open Recent.
nonisolated struct RecentProject: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var name: String
    var savedAt: Date
}

/// Saved projects, in Application Support: one JSON file per project, and an
/// index of the recent ones. Writes are atomic and happen one at a time, off
/// the main thread unless asked to finish now (when the app quits).
nonisolated struct ProjectStore: Sendable {
    static let shared = ProjectStore(
        directory: URL.applicationSupportDirectory.appending(path: "HT Edit/Projects", directoryHint: .isDirectory)
    )

    /// Recent projects kept in the index.
    static let recentLimit = 15

    let directory: URL
    private let queue = DispatchQueue(label: "HT Edit project store")

    init(directory: URL) {
        self.directory = directory
    }

    /// Whether this run of the app saves and restores projects: not while
    /// tests drive it, so they never see or change the user's projects.
    static var isEnabledForThisProcess: Bool {
        let info = ProcessInfo.processInfo
        if info.environment["XCTestConfigurationFilePath"] != nil { return false }
        return !info.arguments.contains { $0.hasPrefix("-UITest") }
    }

    // MARK: Saving

    /// Saves `project` in the background.
    func save(_ project: ProjectFile) {
        queue.async { try? write(project) }
    }

    /// Saves `project` before returning.
    func saveNow(_ project: ProjectFile) {
        queue.sync { try? write(project) }
    }

    /// Forgets the project `id`: an empty project isn't worth reopening.
    func remove(_ id: UUID) {
        queue.async {
            try? FileManager.default.removeItem(at: fileURL(for: id))
            var recent = readIndex()
            recent.removeAll { $0.id == id }
            try? writeIndex(recent)
        }
    }

    private func write(_ project: ProjectFile) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(project).write(to: fileURL(for: project.id), options: .atomic)

        var recent = readIndex()
        recent.removeAll { $0.id == project.id }
        recent.insert(RecentProject(id: project.id, name: project.name, savedAt: project.savedAt), at: 0)
        for dropped in recent.dropFirst(Self.recentLimit) {
            try? FileManager.default.removeItem(at: fileURL(for: dropped.id))
        }
        try writeIndex(Array(recent.prefix(Self.recentLimit)))
    }

    // MARK: Loading

    /// Recent projects, most recent first.
    func recentProjects() -> [RecentProject] {
        queue.sync { readIndex() }
    }

    func load(_ id: UUID) -> ProjectFile? {
        queue.sync {
            guard let data = try? Data(contentsOf: fileURL(for: id)) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let project = try? decoder.decode(ProjectFile.self, from: data),
                  project.version <= ProjectFile.formatVersion else { return nil }
            return project
        }
    }

    /// The project saved last, if any.
    func mostRecent() -> ProjectFile? {
        recentProjects().lazy.compactMap { load($0.id) }.first
    }

    // MARK: Files

    private var indexURL: URL {
        directory.appending(path: "recent.json", directoryHint: .notDirectory)
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json", directoryHint: .notDirectory)
    }

    private func readIndex() -> [RecentProject] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([RecentProject].self, from: data)) ?? []
    }

    private func writeIndex(_ recent: [RecentProject]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(recent).write(to: indexURL, options: .atomic)
    }
}
