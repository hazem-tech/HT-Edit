//
//  NonSpeech.swift
//  HT Edit
//

import Foundation

/// Finds what isn't speech in a clip: everything outside its transcribed words.
///
/// Used once a clip's transcript is complete and its word times are measured,
/// so the edit keeps only the words: no silences, breaths, noises, or speech
/// too unclear to be transcribed, however loud. Only the transcript decides
/// what's kept.
///
/// Word times can be a little early or late, so a safety margin is kept
/// around every word (wider around words whose time is only estimated) and
/// real speech is never clipped. The audio is only used to move each cut
/// edge to the quietest point nearby, and to leave alone what isn't analyzed yet.
nonisolated enum NonSpeechPlanner {
    /// Pauses shorter than this are kept, so speech flows naturally.
    static let minimumGap = 0.5
    /// Audio kept before each word starts.
    static let leadPadding = 0.15
    /// Audio kept after each word ends: word ends trail off.
    static let tailPadding = 0.2
    /// Next to a word whose time is estimated, the padding is this many times larger.
    static let approximateFactor = 2.0
    /// Unanalyzed stretches shorter than this don't break a cut.
    static let minimumSound = 0.05
    /// How far a cut edge may move to land on the quietest point.
    static let snapReach = 0.04
    /// Clip-second ranges without speech, sorted and non-overlapping: before
    /// the first word, after the last, and long pauses between words. A clip without words gets none (nothing to tell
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

        // 2. All of each gap, loud or not, except what isn't analyzed yet.
        var cuts: [Range<Double>] = []
        if let levels {
            for gap in gaps {
                cuts += analyzedParts(of: gap, levels: levels)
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

    /// The parts of `gap` (clip seconds) whose audio is analyzed, at least
    /// `minimumGap` long, with a margin kept next to what isn't analyzed yet
    /// (it may hold speech).
    static func analyzedParts(of gap: Range<Double>, levels: AudioLevels) -> [Range<Double>] {
        let seconds = levels.windowSeconds
        let firstWindow = max(0, Int((gap.lowerBound / seconds).rounded(.up)))
        let endWindow = min(levels.windowCount, Int(gap.upperBound / seconds))
        guard firstWindow < endWindow else { return [] }
        let slice = Array(levels.rmsDB[firstWindow..<endWindow])
        // Unanalyzed windows hold +∞, so they're the only ones never "silent".
        let thresholdDB = Float.greatestFiniteMagnitude
        // Runs split only by a moment of unanalyzed audio are one run.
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
            // Unanalyzed audio inside the gap is treated like a word: margins around it.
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
