//
//  RepetitionReviewView.swift
//  HT Edit
//
//  The repetition screen: two takes of the same sentence side by side. The
//  left one plays, then the right; each can be played again on its own. The
//  user keeps the better one (← or →), deletes both (⌫) or decides later (Esc).
//

import AppKit
import AVFoundation
import SwiftUI

/// A key press on the repetition screen.
nonisolated enum RepetitionKeyCommand: Equatable, Sendable {
    case choose(RepetitionChoice)
    case skip
    /// Space: play or pause the take that's playing (or the left one).
    case togglePlayback

    static let leftArrowKeyCode: UInt16 = 123
    static let rightArrowKeyCode: UInt16 = 124
    static let escapeKeyCode: UInt16 = 53

    static func command(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> RepetitionKeyCommand? {
        guard modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return nil }
        switch keyCode {
        case leftArrowKeyCode: return .choose(.keepLeft)
        case rightArrowKeyCode: return .choose(.keepRight)
        case EditorKeyCommand.deleteKeyCode, EditorKeyCommand.forwardDeleteKeyCode: return .choose(.deleteBoth)
        case escapeKeyCode: return .skip
        case EditorKeyCommand.spaceKeyCode: return .togglePlayback
        default: return nil
        }
    }
}

/// Plays one take: a stretch of a clip, on its own player.
@Observable
final class TakePlayer {
    let player = AVPlayer()
    private(set) var isPlaying = false
    /// Where the playhead is within the take, 0...1.
    private(set) var progress = 0.0
    private(set) var range: Range<Double> = 0..<0
    /// Called when the take plays to its end.
    @ObservationIgnored var onFinish: (() -> Void)?

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: Any?

    /// Audio kept around a take, so its first and last sounds aren't clipped.
    static let lead = 0.1
    static let tail = 0.2

    init() {
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.update(time.seconds) }
        }
    }

    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { player.removeTimeObserver(endObserver) }
    }

    /// Shows `words` of `url`, paused at their start.
    func load(url: URL, words: [TimelineWord], duration: Double) {
        guard let first = words.first, let last = words.last else { return }
        let start = max(0, first.clipStart - Self.lead)
        let end = min(duration.isFinite && duration > 0 ? duration : .infinity, last.clipEnd + Self.tail)
        pause()
        if url != self.url {
            self.url = url
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
        }
        range = start..<max(end, start + 0.05)
        progress = 0
        if let endObserver { player.removeTimeObserver(endObserver) }
        endObserver = player.addBoundaryTimeObserver(
            forTimes: [NSValue(time: CMTime(seconds: range.upperBound, preferredTimescale: 600))], queue: .main
        ) { [weak self] in
            MainActor.assumeIsolated { self?.reachedEnd() }
        }
        seek(toFraction: 0)
    }

    func play() {
        if progress >= 0.999 { seek(toFraction: 0) }
        isPlaying = true
        player.play()
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    func seek(toFraction fraction: Double) {
        let fraction = min(max(fraction, 0), 1)
        progress = fraction
        let seconds = range.lowerBound + (range.upperBound - range.lowerBound) * fraction
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func update(_ seconds: Double) {
        guard seconds.isFinite, range.upperBound > range.lowerBound else { return }
        progress = min(max((seconds - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }

    private func reachedEnd() {
        guard isPlaying else { return }
        pause()
        progress = 1
        onFinish?()
    }
}

struct RepetitionReviewView: View {
    let model: EditorViewModel
    @State private var left = TakePlayer()
    @State private var right = TakePlayer()

    private var repetition: RepetitionReview { model.repetition }

    var body: some View {
        VStack(spacing: 16) {
            header
            if let pair = repetition.current {
                HStack(spacing: 16) {
                    TakeView(title: "Left", text: pair.leftText, take: left, keyHint: "←", identifier: "repetitionLeft")
                    TakeView(title: "Right", text: pair.rightText, take: right, keyHint: "→", identifier: "repetitionRight")
                }
                choices
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .task(id: repetition.current?.id) { load(repetition.current) }
        // The editor's key monitor hands key presses here while this shows.
        .onAppear { repetition.keyHandler = { perform($0) } }
        .onDisappear {
            repetition.keyHandler = nil
            left.pause()
            right.pause()
        }
        // A container, so the takes and buttons keep identifiers of their own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("repetitionScreen")
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Repetition")
                    .font(.title2.bold())
                Text("Pick the better take. ← keeps the left, → keeps the right, ⌫ deletes both, Esc asks again later.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("Pair \(min(repetition.decided + 1, repetition.total)) of \(repetition.total)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("repetitionProgress")
            Button("Done") { repetition.finish() }
                .keyboardShortcut(.return, modifiers: .command)
                .help("Close the repetition screen. Pairs left are found again next time.")
                .accessibilityIdentifier("repetitionDoneButton")
        }
    }

    private var choices: some View {
        HStack(spacing: 12) {
            Button("Keep Left", systemImage: "arrow.left") { perform(.choose(.keepLeft)) }
                .help("Keep the left take and delete the right one (←)")
                .accessibilityIdentifier("repetitionKeepLeft")
            Button("Delete Both", systemImage: "trash") { perform(.choose(.deleteBoth)) }
                .help("Delete both takes (⌫)")
                .accessibilityIdentifier("repetitionDeleteBoth")
            Button("Keep Right", systemImage: "arrow.right") { perform(.choose(.keepRight)) }
                .help("Keep the right take and delete the left one (→)")
                .accessibilityIdentifier("repetitionKeepRight")
            Button("Skip") { perform(.skip) }
                .help("Decide later: this pair is asked again after the others (Esc)")
                .accessibilityIdentifier("repetitionSkip")
        }
        .controlSize(.large)
    }

    /// Runs a key press or button.
    func perform(_ command: RepetitionKeyCommand) {
        switch command {
        case .choose(let choice):
            model.resolveRepetition(choice)
        case .skip:
            repetition.skip()
            // A lone pair stays on screen: play it again.
            if repetition.queue.count == 1 { load(repetition.current) }
        case .togglePlayback:
            if right.isPlaying { right.pause() } else if left.isPlaying { left.pause() } else { left.play() }
        }
    }

    /// Shows `pair`: the left take plays, then the right one.
    private func load(_ pair: RepetitionPair?) {
        left.pause()
        right.pause()
        left.onFinish = nil
        guard let pair, let leftClip = pair.left.first.flatMap(model.clip(for:)),
              let rightClip = pair.right.first.flatMap(model.clip(for:)) else { return }
        left.load(url: leftClip.url, words: pair.left, duration: leftClip.duration.seconds)
        right.load(url: rightClip.url, words: pair.right, duration: rightClip.duration.seconds)
        let first = left, second = right
        first.onFinish = { [weak first] in
            first?.onFinish = nil
            second.play()
        }
        first.play()
    }
}

/// One take: its video, its words, and play controls of its own.
private struct TakeView: View {
    let title: String
    let text: String
    let take: TakePlayer
    let keyHint: String
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PlayerView(player: take.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(.rect(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    Text("\(keyHint) \(title)")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.thinMaterial, in: .capsule)
                        .padding(8)
                }
            HStack(spacing: 8) {
                Button(take.isPlaying ? "Pause" : "Play", systemImage: take.isPlaying ? "pause.fill" : "play.fill") {
                    take.togglePlayback()
                }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("\(identifier)PlayButton")
                Slider(value: Binding(get: { take.progress }, set: { take.seek(toFraction: $0) }), in: 0...1)
                    .controlSize(.small)
                    .accessibilityIdentifier("\(identifier)Scrubber")
            }
            Text(text)
                .font(.body)
                .lineLimit(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("\(identifier)Text")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
