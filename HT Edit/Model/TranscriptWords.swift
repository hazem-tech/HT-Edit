//
//  TranscriptWords.swift
//  HT Edit
//

import Foundation

/// Pure helpers for the words of a transcript line: splitting text into
/// words, estimating times when the aligner can't measure them, and filling
/// in what it couldn't place.
nonisolated enum TranscriptWords {

    /// The words of `text`, as they are shown and selected.
    ///
    /// Splits on whitespace. Punctuation written apart from a word (Arabic
    /// "،" or "؟", a dash, a lone quote) is joined to the word before it, so
    /// every token has letters or digits to say.
    static func tokenize(_ text: String) -> [String] {
        var words: [String] = []
        for token in text.split(whereSeparator: \.isWhitespace).map(String.init) {
            if !token.contains(where: { $0.isLetter || $0.isNumber }), let last = words.indices.last {
                words[last] += " " + token
            } else {
                words.append(token)
            }
        }
        return words
    }

    /// The words of `segment` spread over its time, by length: an estimate for
    /// a line the aligner hasn't measured. Every word is marked approximate.
    static func evenlySpread(_ segment: TranscriptSegment) -> [TranscriptWord] {
        let words = tokenize(segment.text)
        guard !words.isEmpty else { return [] }
        let weights = words.map { Double(max(1, spokenLength($0))) }
        let total = weights.reduce(0, +)
        let span = max(0, segment.end - segment.start)
        var start = segment.start
        return withLength(zip(words, weights).map { word, weight in
            let end = start + span * weight / total
            defer { start = end }
            return TranscriptWord(start: start, end: end, text: word, isApproximate: true)
        })
    }

    /// Shortest time a word is given. A word with no length can't be
    /// highlighted while it plays and is left out of the captions.
    static let minimumDuration = 0.04

    /// Combines `words` with the aligner's times for them (in the same order;
    /// `nil` for a word it couldn't place, such as digits).
    ///
    /// The aligner's times are trusted over the line's own: the model only
    /// guesses when a line starts and ends, so measured words may fall outside
    /// it and the line is stretched to hold them (see `bounds`). A missing time
    /// is filled from the neighbors: the word gets the gap between them. Times
    /// are kept in order and every word gets at least `minimumDuration`.
    static func filling(_ words: [String], times: [TranscriptWord?], in segment: TranscriptSegment) -> [TranscriptWord] {
        precondition(words.count == times.count)
        let measured = times.compactMap { $0 }
        let lower = min(segment.start, measured.map(\.start).min() ?? segment.start)
        let upper = max(lower, segment.end, measured.map(\.end).max() ?? segment.end)
        var result: [TranscriptWord] = []
        result.reserveCapacity(words.count)
        for (index, text) in words.enumerated() {
            let floor = result.last?.end ?? lower
            if let measured = times[index] {
                let start = min(max(measured.start, floor), upper)
                let end = min(max(measured.end, start), upper)
                result.append(TranscriptWord(start: start, end: end, text: text, isApproximate: false))
            } else {
                let next = times[(index + 1)...].lazy.compactMap { $0 }.first?.start ?? upper
                let end = min(max(next, floor), upper)
                result.append(TranscriptWord(start: floor, end: end, text: text, isApproximate: true))
            }
        }
        return withLength(result)
    }

    /// The time a line takes: its own, stretched to hold all of its words.
    static func bounds(of segment: TranscriptSegment, words: [TranscriptWord]) -> (start: Double, end: Double) {
        let start = min(segment.start, words.first?.start ?? segment.start)
        let end = max(segment.end, words.last?.end ?? segment.end, start)
        return (start, end)
    }

    /// `words` (in time order) with every word at least `minimumDuration`
    /// long. Words squeezed to nothing at the same point are laid one after
    /// another from that point.
    static func withLength(_ words: [TranscriptWord]) -> [TranscriptWord] {
        var result = words
        var index = 0
        while index < result.count {
            guard result[index].end - result[index].start < minimumDuration else { index += 1; continue }
            // The run of too-short words starting here.
            var runEnd = index + 1
            while runEnd < result.count, result[runEnd].end - result[runEnd].start < minimumDuration,
                  result[runEnd].start - result[runEnd - 1].end < minimumDuration {
                runEnd += 1
            }
            let count = runEnd - index
            let start = result[index].start
            for offset in 0..<count {
                result[index + offset].start = start + minimumDuration * Double(offset)
                result[index + offset].end = start + minimumDuration * Double(offset + 1)
            }
            index = runEnd
        }
        return result
    }

    /// A word's identity on the timeline: the clip, where the word starts (ms) and its text.
    static func id(clipID: UUID, word: TranscriptWord) -> String {
        "\(clipID.uuidString)@\(Int((word.start * 1000).rounded()))#\(word.text)"
    }

    /// Letters and digits in `word`, ignoring Arabic diacritics and tatweel,
    /// which take no time to say.
    static func spokenLength(_ word: String) -> Int {
        word.unicodeScalars.count(where: { scalar in
            guard CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) else { return false }
            return !isArabicMark(scalar)
        })
    }

    private static func isArabicMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0610...0x061A, 0x064B...0x065F, 0x0670, 0x06D6...0x06ED, 0x0640: true
        default: false
        }
    }
}
