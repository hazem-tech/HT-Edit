//
//  NonSpeech.swift
//  HT Edit
//

import Foundation

/// Finds what isn't speech in a clip: stretches outside its transcribed
/// words that are also quiet on the audio.
///
/// Used once a clip's transcript is complete and its word times are measured,
/// so the edit keeps only speech: no silences, and no noises that aren't words.
///
/// Word times alone aren't trusted: the aligner can miss a word (digits, a
/// mumble, a word the model left out) or place one a little early or late.
/// So a gap between words is only cut where the audio is quiet compared with
/// the clip's speech; anything loud in it is kept as speech the transcript
/// missed (a click shorter than `minimumSound` doesn't count). Cut edges keep
/// a margin around words (more around words whose time is only estimated) and
/// snap to the quietest point nearby.
nonisolated enum NonSpeechPlanner {
    /// Pauses shorter than this are kept, so speech flows naturally.
    static let minimumGap = 0.5
    /// Audio kept before each word starts.
    static let leadPadding = 0.15
    /// Audio kept after each word ends: word ends trail off.
    static let tailPadding = 0.2
    /// Next to a word whose time is estimated, the padding is this many times larger.
    static let approximateFactor = 2.0
    /// Sounds in a pause shorter than this are clicks, not speech: they don't break the cut.
    static let minimumSound = 0.05
    /// How far a cut edge may move to land on the quietest point.
    static let snapReach = 0.04
    /// Quiet is this far below the clip's typical speech level...
    static let quietBelowSpeech: Float = 25
    /// ...and never louder than this (dBFS).
    static let quietCeiling: Float = -35

    /// Clip-second ranges without speech, sorted and non-overlapping: before
    /// the first word, after the last, and long pauses between words, where
    /// the audio is quiet. A clip without words gets none (nothing to tell
    /// speech from), and neither does one whose audio isn't analyzed yet.
    /// `levels: nil` uses the word gaps as they are, without checking the audio.
    static func ranges(words: [TimelineWord], clipDuration: Double, levels: AudioLevels? = nil) -> [Range<Double>] {
        guard clipDuration.isFinite, clipDuration > 0 else { return [] }
        // Nothing to check the gaps against yet: cut nothing rather than speech.
        if let levels, levels.windowCount == 0 || levels.windowSeconds <= 0 { return [] }
        let spoken = words
            .filter { $0.clipStart.isFinite && $0.clipEnd.isFinite }
            .sorted { $0.clipStart < $1.clipStart }
        guard let first = spoken.first else { return [] }

        // 1. Gaps between words, with a margin kept around each word.
        func lead(_ word: TimelineWord) -> Double { word.isApproximate ? leadPadding * approximateFactor : leadPadding }
        func tail(_ word: TimelineWord) -> Double { word.isApproximate ? tailPadding * approximateFactor : tailPadding }
        var gaps: [Range<Double>] = []
        func addGap(_ lower: Double, _ upper: Double) {
            let lower = max(0, lower), upper = min(clipDuration, upper)
            guard upper - lower >= minimumGap else { return }
            gaps.append(lower..<upper)
        }
        addGap(0, first.clipStart - lead(first))
        var last = first
        for word in spoken.dropFirst() {
            addGap(last.clipEnd + tail(last), word.clipStart - lead(word))
            if word.clipEnd >= last.clipEnd { last = word }
        }
        addGap(last.clipEnd + tail(last), clipDuration)

        // 2. Only the quiet parts of each gap.
        var cuts: [Range<Double>] = []
        if let levels {
            let threshold = quietThreshold(words: spoken, levels: levels)
            for gap in gaps {
                cuts += quietParts(of: gap, levels: levels, thresholdDB: threshold)
            }
        } else {
            cuts = gaps
        }

        // 3. Edges on the quietest point nearby, never closer to a word.
        guard let levels else { return cuts }
        return cuts.compactMap { cut in
            let lower = cut.lowerBound <= 0 ? 0
                : WordCutPlanner.quietest(in: cut.lowerBound...(cut.lowerBound + snapReach), preferring: cut.lowerBound, levels: levels)
            let upper = cut.upperBound >= clipDuration ? clipDuration
                : WordCutPlanner.quietest(in: (cut.upperBound - snapReach)...cut.upperBound, preferring: cut.upperBound, levels: levels)
            return upper > lower ? lower..<upper : nil
        }
    }

    /// The level (dBFS) below which a gap counts as quiet: well below the
    /// clip's typical speech, measured inside its words.
    static func quietThreshold(words: [TimelineWord], levels: AudioLevels) -> Float {
        let seconds = levels.windowSeconds
        var inside: [Float] = []
        for word in words where !word.isApproximate {
            let first = max(0, Int(word.clipStart / seconds))
            let last = min(levels.windowCount, Int((word.clipEnd / seconds).rounded(.up)))
            guard first < last else { continue }
            for index in first..<last where levels.rmsDB[index].isFinite {
                inside.append(levels.rmsDB[index])
            }
        }
        guard !inside.isEmpty else { return quietCeiling }
        // An hour of speech is ~300k windows: a spread-out sample is plenty for a median.
        if inside.count > 20_000 {
            let step = inside.count / 20_000 + 1
            inside = stride(from: 0, to: inside.count, by: step).map { inside[$0] }
        }
        inside.sort()
        let speech = inside[inside.count / 2]
        return min(quietCeiling, speech - quietBelowSpeech)
    }

    /// The parts of `gap` (clip seconds) quieter than `thresholdDB` for at
    /// least `minimumGap`, keeping a margin around anything loud in it.
    /// Unanalyzed windows are never quiet.
    static func quietParts(of gap: Range<Double>, levels: AudioLevels, thresholdDB: Float) -> [Range<Double>] {
        let seconds = levels.windowSeconds
        let firstWindow = max(0, Int((gap.lowerBound / seconds).rounded(.up)))
        let endWindow = min(levels.windowCount, Int(gap.upperBound / seconds))
        guard firstWindow < endWindow else { return [] }
        let slice = Array(levels.rmsDB[firstWindow..<endWindow])
        // Quiet runs split only by a click are one run.
        let click = Int((minimumSound / seconds).rounded())
        var runs: [Range<Int>] = []
        for run in SilenceDetector.silentRuns(in: slice, thresholdDB: thresholdDB) {
            if let previous = runs.last, run.lowerBound - previous.upperBound < click {
                runs[runs.count - 1] = previous.lowerBound..<run.upperBound
            } else {
                runs.append(run)
            }
        }
        var result: [Range<Double>] = []
        for run in runs {
            let startsAtGap = run.lowerBound == 0
            let endsAtGap = run.upperBound == slice.count
            // Sound inside the gap is treated like a word: margins around it.
            var lower = startsAtGap ? gap.lowerBound : Double(firstWindow + run.lowerBound) * seconds + tailPadding
            var upper = endsAtGap ? gap.upperBound : Double(firstWindow + run.upperBound) * seconds - leadPadding
            lower = max(lower, gap.lowerBound)
            upper = min(upper, gap.upperBound)
            guard upper - lower >= minimumGap else { continue }
            result.append(lower..<upper)
        }
        return result
    }
}
