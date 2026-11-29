//
//  ProjectStoreTests.swift
//  HT EditTests
//
//  Autosaved projects: what's written, and opening one again as it was left.
//

import CoreMedia
import Foundation
import Testing
@testable import HT_Edit

struct ProjectStoreTests {

    private func project(_ name: String, id: UUID = UUID(), savedAt: Date = .now) -> ProjectFile {
        let clip = UUID()
        return ProjectFile(
            id: id,
            name: name,
            savedAt: savedAt,
            clips: [ProjectFile.SavedClip(id: clip, url: URL(filePath: "/tmp/\(name).mov"))],
            deletedWordIDs: ["a", "b"],
            markers: [Marker(clipID: clip, clipTime: 1.5)],
            settings: SilenceSettings(thresholdDB: -50, paddingStart: 0.1, paddingEnd: 0.2, minimumSilenceDuration: 0.3),
            cutsNonSpeech: false,
            layout: EditorLayout.clean.rawValue,
            transcripts: [clip.uuidString: [TranscriptSegment(start: 0, end: 1, text: "hi", words: [TranscriptWord(start: 0, end: 1, text: "hi")])]]
        )
    }

    @Test func savedProjectsReadBackAsTheyWere() throws {
        let directory = makeTemporaryDirectory("projects")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProjectStore(directory: directory)
        // Whole seconds: dates are stored to the second.
        let saved = project("talk", savedAt: Date(timeIntervalSince1970: 1_800_000_000))

        store.saveNow(saved)
        #expect(store.load(saved.id) == saved)
        #expect(store.mostRecent() == saved)
        #expect(store.recentProjects().map(\.name) == ["talk"])
    }

    @Test func theLastSavedIsMostRecentAndRemovedOnesAreForgotten() throws {
        let directory = makeTemporaryDirectory("projects-recent")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProjectStore(directory: directory)
        let first = project("first")
        let second = project("second")
        store.saveNow(first)
        store.saveNow(second)
        store.saveNow(first)
        #expect(store.recentProjects().map(\.name) == ["first", "second"])

        store.remove(first.id)
        #expect(store.recentProjects().map(\.name) == ["second"], "removing waits for earlier writes")
        #expect(store.load(first.id) == nil)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ProjectRestoreTests {

    @Test func aRestoredProjectKeepsItsEditsWithoutTranscribingAgain() async throws {
        let directory = makeTemporaryDirectory("restore")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try await MediaFixtures.make(.audioOnly, in: directory, duration: 3)
        let store = ProjectStore(directory: directory.appending(path: "projects"))
        func makeModel(_ engine: ScriptedEngine) -> EditorViewModel {
            var analyzer = AudioLevelAnalyzer(cache: LevelsCache(directory: directory.appending(path: "levels")))
            analyzer.stallTimeout = .seconds(5)
            let controller = TranscriptionController(engine: engine, cache: nil, defaults: nil, chunkLength: 3)
            return EditorViewModel(analyzer: analyzer, transcription: controller, review: TranscriptReview(engine: StubReviewEngine()), projectStore: store)
        }
        let reply: @Sendable (Int, Double) throws -> [TranscriptSegment] = { _, _ in
            [TranscriptSegment(start: 0.2, end: 1.2, text: "one two three")]
        }

        let engine = ScriptedEngine(reply: reply)
        let model = makeModel(engine)
        model.add(urls: [url])
        #expect(await waitUntil { model.transcription.phase == .finished && model.timelineWords.count == 3 })
        model.settings.thresholdDB = -55
        model.layout = .clean
        model.toggleDeletion(of: [model.timelineWords[1].id])
        let deleted = model.deletedWordIDs
        model.saveProjectNow()

        let again = ScriptedEngine(reply: reply)
        let restored = makeModel(again)
        restored.restoreLastProject()
        #expect(await waitUntil { restored.placedClips.count == 1 && restored.timelineWords.count == 3 })
        #expect(restored.projectID == model.projectID)
        #expect(restored.clips.map(\.id) == model.clips.map(\.id))
        #expect(restored.deletedWordIDs == deleted)
        #expect(restored.settings.thresholdDB == -55)
        #expect(restored.layout == .clean)
        #expect(restored.wordCuts.count == 1, "the cut is made again")
        #expect(again.calls.isEmpty, "the saved transcript is used")
    }

    @Test func editsAreAutosavedAMomentAfterTheyreMade() async throws {
        let directory = makeTemporaryDirectory("autosave")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProjectStore(directory: directory)
        let model = EditorViewModel(analyzedClips: [makeClip(loud(1), name: "a")], projectStore: store)
        model.settings.thresholdDB = -42
        #expect(store.load(model.projectID) == nil, "not right away")
        #expect(await waitUntil(timeout: .seconds(6)) { store.load(model.projectID)?.settings.thresholdDB == -42 })
    }
}
