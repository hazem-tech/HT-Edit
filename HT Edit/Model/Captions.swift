//
//  Captions.swift
//  HT Edit
//

import Foundation

/// One caption: a few words shown together, in edited seconds.
nonisolated struct Caption: Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

/// Turns the words kept in the edit into short captions, timed by the
/// aligner's word times.
///
/// A caption holds at most `maxWords` words and spans at most `maxDuration`.
/// It never runs past the end of a sentence, a pause, a cut (deleted words or
/// anything removed between two words) or the end of a clip, so each caption
/// stays with the words being said.
nonisolated enum CaptionPlanner {
    static let maxWords = 3
    static let maxDuration = 1.5
    /// A pause this long in the edit ends a caption.
    static let pause = 0.4
    /// How long a caption stays up after its last word, when the next one isn't right after.
    static let hold = 0.1
    /// Characters that end a sentence (Arabic "؟" and "۔" included).
    static let sentenceEnds: Set<Character> = [".", "?", "!", "…", "؟", "۔", "。"]

    /// Captions for `words` (every word on the timeline, in order) once
    /// `deleted` words are cut, in the edit's time (`map`).
    static func captions(words: [TimelineWord], deleted: Set<String>, map: EditMap) -> [Caption] {
        struct Placed {
            var word: TimelineWord
            var start: Double
            var end: Double
        }
        var groups: [[Placed]] = []
        var current: [Placed] = []
        for word in words where !deleted.contains(word.id) {
            guard word.start.isFinite, word.end.isFinite else { continue }
            let start = map.edited(fromSource: word.start)
            let end = map.edited(fromSource: word.end)
            // A word removed with what isn't speech isn't in the edit.
            guard end - start > 0.001 else { continue }
            let placed = Placed(word: word, start: start, end: end)
            if let last = current.last, let first = current.first {
                let editedGap = start - last.end
                let sourceGap = word.start - last.word.end
                let breaks = current.count >= maxWords
                    || end - first.start > maxDuration
                    || endsSentence(last.word.text)
                    || editedGap >= pause
                    || sourceGap - editedGap > 0.01
                    || last.word.clipID != word.clipID
                if breaks {
                    groups.append(current)
                    current = []
                }
            }
            current.append(placed)
        }
        if !current.isEmpty { groups.append(current) }

        var captions: [Caption] = []
        for (index, group) in groups.enumerated() {
            guard let first = group.first, let last = group.last else { continue }
            var end = last.end + hold
            if index + 1 < groups.count, let next = groups[index + 1].first {
                end = next.start - last.end < pause ? next.start : min(end, next.start)
            }
            end = min(end, map.editedDuration)
            guard end > first.start else { continue }
            captions.append(Caption(start: first.start, end: end, text: group.map(\.word.text).joined(separator: " ")))
        }
        return captions
    }

    /// Whether `word` ends a sentence, ignoring closing quotes and brackets.
    static func endsSentence(_ word: String) -> Bool {
        let closing: Set<Character> = ["\"", "'", "”", "’", ")", "]", "»"]
        guard let last = word.last(where: { !closing.contains($0) }) else { return false }
        return sentenceEnds.contains(last)
    }
}
