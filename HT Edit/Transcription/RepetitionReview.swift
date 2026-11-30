//
//  RepetitionReview.swift
//  HT Edit
//
//  Finds sentences said more than once (retakes, restarts) and lets the user
//  pick the better take of each pair, two at a time, side by side.
//

import Foundation
import Observation
import os

/// Two passages of the transcript that say the same thing: words
/// `firstA...lastA` and `firstB...lastB`, numbered as in the transcript sent
/// (`TranscriptReview.document`).
nonisolated struct RepetitionFinding: Equatable, Sendable {
    var firstA: Int
    var lastA: Int
    var firstB: Int
    var lastB: Int
}

/// Finds repeated sentences in a transcript.
nonisolated protocol RepetitionEngine: Sendable {
    /// - Parameter transcript: each word written `#N:word` (see `TranscriptReview.document`).
    func repetitions(transcript: String, model: String) async throws -> [RepetitionFinding]
}

/// One pair to choose between: the earlier take on the left.
nonisolated struct RepetitionPair: Equatable, Sendable, Identifiable {
    var left: [TimelineWord]
    var right: [TimelineWord]

    var id: String { (left.first?.id ?? "") + "|" + (right.first?.id ?? "") }
    var leftIDs: Set<String> { Set(left.map(\.id)) }
    var rightIDs: Set<String> { Set(right.map(\.id)) }
    var leftText: String { left.map(\.text).joined(separator: " ") }
    var rightText: String { right.map(\.text).joined(separator: " ") }
}

/// What the user decided for a pair.
nonisolated enum RepetitionChoice: Equatable, Sendable {
    case keepLeft
    case keepRight
    case deleteBoth
}

/// The repetition session: searching, then a queue of pairs to decide on.
@Observable
final class RepetitionReview {

    enum Phase: Equatable {
        case idle
        case searching
        case reviewing
    }

    private(set) var phase: Phase = .idle
    /// Pairs still to decide on; the first is shown.
    private(set) var queue: [RepetitionPair] = []
    /// Pairs found by the search that started this session.
    private(set) var total = 0
    /// Pairs decided on so far.
    private(set) var decided = 0
    /// Why the last search found nothing to show, if it didn't.
    private(set) var message: String?

    var current: RepetitionPair? { queue.first }
    /// Set by the repetition screen while it shows: the editor's key monitor
    /// hands it ←, →, ⌫, Esc and Space.
    @ObservationIgnored var keyHandler: ((RepetitionKeyCommand) -> Void)?
    var isSearching: Bool { phase == .searching }

    private let engine: any RepetitionEngine
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(engine: any RepetitionEngine) {
        self.engine = engine
    }

    /// The search the app uses: the installed Antigravity CLI, or a fake for UI tests.
    static func live() -> RepetitionReview {
        #if DEBUG
        if let engine = UITestSupport.fakeRepetitionEngine() {
            return RepetitionReview(engine: engine)
        }
        #endif
        return RepetitionReview(engine: AgyEngine())
    }

    // MARK: Actions

    /// Looks for repeated sentences among the kept words of `segments`, then
    /// shows the pairs. The model's answer is combined with a plain text
    /// comparison, which also stands in when the model can't be reached.
    func start(segments: [TimelineSegment], deleted: Set<String>, model: String) {
        task?.cancel()
        generation += 1
        let run = generation
        message = nil
        let words = segments.flatMap(\.words)
        let document = TranscriptReview.document(segments: segments, deleted: deleted)
        guard !document.isEmpty else {
            message = "There's no transcript to look through yet."
            return
        }
        phase = .searching
        let engine = engine
        let local = Self.similarSentences(segments: segments, deleted: deleted)
        task = Task {
            var findings: [RepetitionFinding] = []
            do {
                findings = try await engine.repetitions(transcript: document, model: model)
            } catch {
                guard run == generation, !(error is CancellationError), !Task.isCancelled else { return }
                Log.transcription.error("Repetition search failed: \(error.localizedDescription, privacy: .public)")
            }
            guard run == generation, !Task.isCancelled else { return }
            let pairs = Self.pairs(findings + local, words: words, deleted: deleted)
            Log.transcription.notice("Repetition: \(pairs.count) pair(s)")
            queue = pairs
            total = pairs.count
            decided = 0
            if pairs.isEmpty {
                message = "No repeated sentences found."
                phase = .idle
            } else {
                phase = .reviewing
            }
        }
    }

    /// Records `choice` for the pair shown and moves on. Returns the words to delete.
    @discardableResult
    func decide(_ choice: RepetitionChoice) -> Set<String> {
        guard let pair = queue.first else { return [] }
        queue.removeFirst()
        decided += 1
        if queue.isEmpty { phase = .idle }
        switch choice {
        case .keepLeft: return pair.rightIDs
        case .keepRight: return pair.leftIDs
        case .deleteBoth: return pair.leftIDs.union(pair.rightIDs)
        }
    }

    /// Puts off the pair shown: it's asked again after the others.
    func skip() {
        guard queue.count > 0 else { return }
        queue.append(queue.removeFirst())
    }

    /// Ends the session. Pairs not decided on are found again next time.
    func finish() {
        task?.cancel()
        generation += 1
        queue = []
        phase = .idle
    }

    // MARK: Pure helpers

    /// The pairs for `findings`: numbers clamped to the transcript, deleted
    /// words left out, the earlier take on the left. A pair whose takes
    /// overlap, or that shares words with a pair before it, is dropped.
    nonisolated static func pairs(_ findings: [RepetitionFinding], words: [TimelineWord], deleted: Set<String>) -> [RepetitionPair] {
        guard !words.isEmpty else { return [] }
        let upper = words.count - 1
        func passage(_ first: Int, _ last: Int) -> ClosedRange<Int>? {
            let low = max(0, min(first, last)), high = min(upper, max(first, last))
            return low <= high ? low...high : nil
        }
        var taken = IndexSet()
        var result: [(start: Int, pair: RepetitionPair)] = []
        for finding in findings {
            guard var a = passage(finding.firstA, finding.lastA), var b = passage(finding.firstB, finding.lastB) else { continue }
            if b.lowerBound < a.lowerBound { swap(&a, &b) }
            guard a.upperBound < b.lowerBound else { continue }
            let indices = IndexSet(integersIn: a).union(IndexSet(integersIn: b))
            guard taken.intersection(indices).isEmpty else { continue }
            let left = words[a].filter { !deleted.contains($0.id) }
            let right = words[b].filter { !deleted.contains($0.id) }
            guard !left.isEmpty, !right.isEmpty else { continue }
            taken.formUnion(indices)
            result.append((a.lowerBound, RepetitionPair(left: Array(left), right: Array(right))))
        }
        return result.sorted { $0.start < $1.start }.map(\.pair)
    }

    /// Sentences at least this alike (0...1) count as the same.
    nonisolated static let similarity = 0.7
    /// Sentences shorter than this (in words) aren't compared: too easy to match.
    nonisolated static let minimumWords = 3
    /// Retakes come soon after each other: only lines this close are compared.
    nonisolated static let reach = 4

    /// Lines of `segments` that say almost the same thing, by their words, as
    /// findings numbered like `TranscriptReview.document`.
    nonisolated static func similarSentences(segments: [TimelineSegment], deleted: Set<String>) -> [RepetitionFinding] {
        struct Line { var first: Int; var last: Int; var tokens: [String] }
        var lines: [Line] = []
        var index = 0
        for segment in segments {
            var first: Int?
            var last = 0
            var tokens: [String] = []
            for word in segment.words {
                defer { index += 1 }
                guard !deleted.contains(word.id) else { continue }
                let token = normalized(word.text)
                guard !token.isEmpty else { continue }
                if first == nil { first = index }
                last = index
                tokens.append(token)
            }
            if let first, tokens.count >= minimumWords { lines.append(Line(first: first, last: last, tokens: tokens)) }
        }
        var findings: [RepetitionFinding] = []
        var used = Set<Int>()
        for i in lines.indices where !used.contains(i) {
            for j in (i + 1)..<min(lines.count, i + 1 + reach) where !used.contains(j) {
                guard score(lines[i].tokens, lines[j].tokens) >= similarity else { continue }
                findings.append(RepetitionFinding(firstA: lines[i].first, lastA: lines[i].last, firstB: lines[j].first, lastB: lines[j].last))
                used.formUnion([i, j])
                break
            }
        }
        return findings
    }

    /// How alike two word lists are: twice their longest common subsequence
    /// over their total length.
    nonisolated static func score(_ a: [String], _ b: [String]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var row = [Int](repeating: 0, count: b.count + 1)
            for (j, y) in b.enumerated() {
                row[j + 1] = x == y ? previous[j] + 1 : max(previous[j + 1], row[j])
            }
            previous = row
        }
        return 2 * Double(previous[b.count]) / Double(a.count + b.count)
    }

    /// A word as compared: lowercased letters and digits only.
    nonisolated static func normalized(_ word: String) -> String {
        String(word.lowercased().unicodeScalars.filter {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }.map(Character.init))
    }
}
