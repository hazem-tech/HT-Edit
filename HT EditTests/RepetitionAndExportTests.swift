//
//  RepetitionAndExportTests.swift
//  HT EditTests
//

import AppKit
import CoreMedia
import Foundation
import Testing
@testable import HT_Edit

/// A repetition engine that answers with fixed pairs (or fails).
nonisolated struct StubRepetitionEngine: RepetitionEngine {
    var findings: [RepetitionFinding] = []
    var error: AgyError?

    func repetitions(transcript: String, model: String) async throws -> [RepetitionFinding] {
        if let error { throw error }
        return findings
    }
}

private func words(_ texts: [String]) -> [TimelineWord] {
    let clip = UUID()
    return texts.enumerated().map { index, text in
        let start = Double(index) * 0.5
        return TimelineWord(id: "w\(index)", clipID: clip, start: start, end: start + 0.4, clipStart: start, clipEnd: start + 0.4, text: text, isApproximate: false)
    }
}

struct RepetitionPairTests {

    @Test func pairsAreClampedOrderedAndDontOverlap() {
        let all = words(["a", "b", "c", "d", "e", "f", "g", "h"])
        let pairs = RepetitionReview.pairs([
            RepetitionFinding(firstA: 4, lastA: 5, firstB: 0, lastB: 1),   // later take first: swapped
            RepetitionFinding(firstA: 1, lastA: 2, firstB: 6, lastB: 7),   // shares word 1: dropped
            RepetitionFinding(firstA: 2, lastA: 3, firstB: 3, lastB: 4),   // takes overlap: dropped
            RepetitionFinding(firstA: 6, lastA: 6, firstB: 7, lastB: 99),  // clamped to the transcript
        ], words: all, deleted: [])
        #expect(pairs.map(\.leftText) == ["a b", "g"])
        #expect(pairs.map(\.rightText) == ["e f", "h"])
    }

    @Test func deletedWordsAreLeftOut() {
        let all = words(["a", "b", "c", "d"])
        let pairs = RepetitionReview.pairs([
            RepetitionFinding(firstA: 0, lastA: 1, firstB: 2, lastB: 3),
        ], words: all, deleted: ["w1"])
        #expect(pairs.first?.leftText == "a")
        let gone = RepetitionReview.pairs([RepetitionFinding(firstA: 0, lastA: 0, firstB: 2, lastB: 3)], words: all, deleted: ["w0"])
        #expect(gone.isEmpty, "a take with nothing left isn't a pair")
    }

    @Test func nearlyTheSameSentenceIsFoundWithoutTheModel() {
        let clip = UUID()
        func segment(_ id: Int, _ text: String, at start: Double) -> TimelineSegment {
            let tokens = text.split(separator: " ").map(String.init)
            let words = tokens.enumerated().map { index, token in
                TimelineWord(id: "\(id)-\(index)", clipID: clip, start: start + Double(index) * 0.3, end: start + Double(index) * 0.3 + 0.2,
                             clipStart: start + Double(index) * 0.3, clipEnd: start + Double(index) * 0.3 + 0.2, text: token, isApproximate: false)
            }
            return TimelineSegment(id: "\(id)", clipID: clip, start: start, end: start + 2, text: text, words: words)
        }
        let segments = [
            segment(0, "Today we look at the new editor.", at: 0),
            segment(1, "Today we look at the brand new editor!", at: 3),
            segment(2, "It cuts silences for you.", at: 6),
            segment(3, "Thanks.", at: 9),
        ]
        let findings = RepetitionReview.similarSentences(segments: segments, deleted: [])
        #expect(findings == [RepetitionFinding(firstA: 0, lastA: 6, firstB: 7, lastB: 14)])
        #expect(RepetitionReview.score(["a", "b", "c"], ["x", "y", "z"]) == 0)
        #expect(RepetitionReview.normalized("Editor!") == "editor")
    }
}

@MainActor
struct RepetitionSessionTests {

    @Test func keysMapToChoices() {
        #expect(RepetitionKeyCommand.command(keyCode: 123, modifiers: []) == .choose(.keepLeft))
        #expect(RepetitionKeyCommand.command(keyCode: 124, modifiers: []) == .choose(.keepRight))
        #expect(RepetitionKeyCommand.command(keyCode: 51, modifiers: []) == .choose(.deleteBoth))
        #expect(RepetitionKeyCommand.command(keyCode: 53, modifiers: []) == .skip)
        #expect(RepetitionKeyCommand.command(keyCode: 49, modifiers: []) == .togglePlayback)
        #expect(RepetitionKeyCommand.command(keyCode: 123, modifiers: .command) == nil)
    }

    @Test func choosingDeletesTheOtherTakeAndSkippingAsksAgainLater() async throws {
        let directory = makeTemporaryDirectory("repetition")
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = try await MediaFixtures.make(.audioOnly, in: directory, duration: 3)
        let engine = ScriptedEngine { _, _ in
            [
                TranscriptSegment(start: 0.1, end: 0.6, text: "one"),
                TranscriptSegment(start: 0.7, end: 1.2, text: "one"),
                TranscriptSegment(start: 1.3, end: 1.8, text: "two"),
                TranscriptSegment(start: 1.9, end: 2.4, text: "two"),
            ]
        }
        let controller = TranscriptionController(engine: engine, cache: nil, defaults: nil, chunkLength: 3)
        let repetition = RepetitionReview(engine: StubRepetitionEngine(findings: [
            RepetitionFinding(firstA: 0, lastA: 0, firstB: 1, lastB: 1),
            RepetitionFinding(firstA: 2, lastA: 2, firstB: 3, lastB: 3),
        ]))
        let clip = Clip(url: audio, duration: CMTime(seconds: 3, preferredTimescale: 600))
        let model = EditorViewModel(analyzedClips: [(clip, makeLevels(loud(3)))], transcription: controller, repetition: repetition)
        model.cutsNonSpeech = false
        #expect(!model.canFindRepetition, "not before the transcript is done")
        model.transcribeAll()
        #expect(await waitUntil { controller.phase == .finished && model.timelineWords.count == 4 })
        #expect(model.canFindRepetition)
        let words = model.timelineWords

        model.findRepetition()
        #expect(repetition.isSearching)
        #expect(await waitUntil { repetition.phase == .reviewing })
        #expect(repetition.total == 2)

        repetition.skip()
        #expect(repetition.current?.leftIDs == [words[2].id], "the skipped pair goes to the back")
        model.resolveRepetition(.keepRight)
        #expect(model.deletedWordIDs == [words[2].id])
        #expect(repetition.current?.leftIDs == [words[0].id], "and is asked again")
        model.resolveRepetition(.deleteBoth)
        #expect(model.deletedWordIDs == Set([words[0].id, words[1].id, words[2].id]))
        #expect(repetition.phase == .idle, "the screen closes when every pair is decided")
    }

    @Test func nothingFoundSaysSo() async throws {
        let repetition = RepetitionReview(engine: StubRepetitionEngine(error: .notSignedIn))
        let clip = UUID()
        let word = TimelineWord(id: "x", clipID: clip, start: 0, end: 1, clipStart: 0, clipEnd: 1, text: "hello", isApproximate: false)
        repetition.start(segments: [TimelineSegment(id: "0", clipID: clip, start: 0, end: 1, text: "hello", words: [word])], deleted: [], model: testModelID)
        #expect(await waitUntil { repetition.phase == .idle })
        #expect(repetition.message == "No repeated sentences found.")
    }
}

struct RepetitionParsingTests {

    @Test func pairsAreReadFromStructuredAndTextReplies() throws {
        let structured = ##"{"status":"SUCCESS","structured_output":{"pairs":[{"firstA":1,"lastA":3,"firstB":"#4","lastB":6.0}]}}"##
        #expect(try AgyOutputParser.repetitions(from: structured) == [RepetitionFinding(firstA: 1, lastA: 3, firstB: 4, lastB: 6)])
        let text = "Here you go:\n```json\n{\"pairs\":[{\"firstA\":0,\"lastA\":2,\"firstB\":3,\"lastB\":5}]}\n```"
        #expect(try AgyOutputParser.repetitions(from: text) == [RepetitionFinding(firstA: 0, lastA: 2, firstB: 3, lastB: 5)])
    }

    @Test func theRepetitionCommandAsksForPairs() {
        let arguments = AgyCommand.repetition(fileName: "transcript.txt", model: testModelID, timeout: .seconds(300))
        #expect(arguments.contains(AgyCommand.repetitionSchema))
        #expect(arguments.contains(testModelID))
        #expect(AgyCommand.repetitionPrompt(fileName: "transcript.txt").contains("@transcript.txt"))
    }
}

struct ExportTargetTests {

    private let frame30 = CMTime(value: 1, timescale: 30)

    private var clip: FCPXMLClip {
        FCPXMLClip(media: FCPXMLMedia(
            url: URL(filePath: "/tmp/a.mov"), name: "a.mov", duration: 10,
            videoSize: CGSize(width: 1080, height: 1920), frameDuration: frame30
        ), pieces: [KeptPiece(range: 0..<2)])
    }

    @Test func resolveGetsAnOlderVersionWithoutFinalCutsAdjustmentClip() throws {
        let captions = [Caption(start: 0.2, end: 1, text: "Hello")]
        let xml = FCPXMLExporter.document(projectName: "P", clips: [clip], captions: captions, target: .davinciResolve)
        let document = try XMLDocument(xmlString: xml)
        #expect(document.rootElement()?.attribute(forName: "version")?.stringValue == "1.10")
        let effects = try document.nodes(forXPath: "//resources/effect/@uid").compactMap(\.stringValue)
        #expect(effects == [FCPXMLTitle.basic.uid], "captions only, as Basic Title")
        #expect(try document.nodes(forXPath: "//title").count == 1)

        let finalCut = try XMLDocument(xmlString: FCPXMLExporter.document(projectName: "P", clips: [clip], captions: captions, target: .finalCut))
        #expect(finalCut.rootElement()?.attribute(forName: "version")?.stringValue == FCPXMLExporter.version)
        #expect(try finalCut.nodes(forXPath: "//resources/effect").count == 2)
    }

    @Test func captionsAreWrittenAsSubRip() {
        let srt = ExportWriter.srt([
            Caption(start: 0.25, end: 1.5, text: "Hello there"),
            Caption(start: 3661.001, end: 3662, text: "Later"),
        ])
        #expect(srt == "1\n00:00:00,250 --> 00:00:01,500\nHello there\n\n2\n01:01:01,001 --> 01:01:02,000\nLater\n")
    }

    @Test func aTakenNameGetsANumber() {
        let folder = URL(filePath: "/tmp/Downloads", directoryHint: .isDirectory)
        let taken: Set<String> = ["Talk Edit.fcpxml", "Talk Edit 2.fcpxml"]
        let url = ExportWriter.uniqueURL(in: folder, name: "Talk Edit", extension: "fcpxml") { taken.contains($0.lastPathComponent) }
        #expect(url.lastPathComponent == "Talk Edit 3.fcpxml")
        #expect(ExportWriter.uniqueURL(in: folder, name: "a/b: c", extension: "srt") { _ in false }.lastPathComponent == "a-b- c.srt")
    }

    @Test func exportsGoToFinalCutUnlessResolveWasPicked() {
        let defaults = UserDefaults(suiteName: "export-target-\(UUID().uuidString)")!
        #expect(ExportTarget.stored(defaults) == .finalCut)
        defaults.set(ExportTarget.davinciResolve.rawValue, forKey: ExportSettings.targetKey)
        #expect(ExportTarget.stored(defaults) == .davinciResolve)
    }

    @Test @MainActor func writingSavesTheProjectAndSubtitlesForResolve() async throws {
        let folder = makeTemporaryDirectory("export-write")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Opening the app can't be tested here; only what's written.
        let project = ExportWriter.uniqueURL(in: folder, name: "Talk", extension: "fcpxml")
        try Data("<fcpxml/>".utf8).write(to: project)
        #expect(ExportWriter.uniqueURL(in: folder, name: "Talk", extension: "fcpxml").lastPathComponent == "Talk 2.fcpxml")
        let result = ExportResult(target: .davinciResolve, project: project, subtitles: folder.appending(path: "Talk.srt"), openedApp: true)
        #expect(result.notice?.contains("File ▸ Import ▸ Timeline") == true)
        #expect(ExportResult(target: .finalCut, project: project, subtitles: nil, openedApp: true).notice == nil)
        #expect(ExportResult(target: .finalCut, project: project, subtitles: nil, openedApp: false).notice?.contains("isn't installed") == true)
    }
}
