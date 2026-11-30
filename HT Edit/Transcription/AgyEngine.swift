//
//  AgyEngine.swift
//  HT Edit
//
//  Transcribes audio with the user's own Antigravity CLI (`agy`): it runs under
//  their Google sign-in and subscription, so HT Edit holds no API key and pays
//  nothing per call. `scripts/agy-probe.sh` runs the same command by hand.
//

import Foundation
import os

/// Whether transcription can run, as far as the engine can tell.
nonisolated enum EngineStatus: Equatable, Sendable {
    case unknown
    case checking
    /// Ready, with the models the picker should offer, in order.
    case ready([TranscriptionModel])
    case notInstalled
    case notSignedIn
    case failed(String)
}

/// Turns one audio file into timed segments (seconds from the start of that file).
nonisolated protocol TranscriptionEngine: Sendable {
    func checkStatus() async -> EngineStatus
    func transcribe(audio: URL, duration: Double, model: String, context: String) async throws -> [TranscriptSegment]
}

/// A passage of the transcript the review points at: words `first...last`,
/// numbered as in the transcript it was sent (`TranscriptReview.document`).
nonisolated struct ReviewFinding: Equatable, Sendable {
    var first: Int
    var last: Int
    var reason: String
}

/// Answers a question about a transcript ("fact check", "pick the worst
/// parts"…) by pointing at its words.
nonisolated protocol TranscriptReviewEngine: Sendable {
    /// - Parameters:
    ///   - transcript: the transcript, each word written `#N:word` (see `TranscriptReview.document`).
    ///   - instruction: what the user asked.
    func review(transcript: String, instruction: String, model: String) async throws -> [ReviewFinding]
}

nonisolated enum AgyError: LocalizedError, Equatable {
    case notInstalled
    case notSignedIn
    case timedOut
    case failed(String)
    case invalidOutput(String)

    /// Errors that will fail every chunk the same way: stop instead of retrying.
    var isFatal: Bool {
        switch self {
        case .notInstalled, .notSignedIn: true
        case .timedOut, .failed, .invalidOutput: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notInstalled: "Antigravity CLI (agy) isn't installed."
        case .notSignedIn: "Antigravity CLI isn't signed in. Run agy in Terminal once to sign in."
        case .timedOut: "Antigravity didn't answer in time."
        case .failed(let reason): "Antigravity failed: \(reason)"
        case .invalidOutput(let excerpt): "Antigravity returned something that isn't a transcript: \(excerpt)"
        }
    }

    /// Classifies a non-zero exit from `agy`.
    static func from(_ output: ProcessOutput) -> AgyError {
        let message = [output.stderr, output.stdout]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "exit status \(output.status)"
        return looksLikeSignInProblem(message) ? .notSignedIn : .failed(String(message.prefix(300)))
    }

    static func looksLikeSignInProblem(_ message: String) -> Bool {
        let text = message.lowercased()
        return ["not signed in", "sign in", "signed out", "log in", "login", "not logged in",
                "unauthenticated", "authenticate", "authentication", "credentials", "oauth"]
            .contains { text.contains($0) }
    }
}

// MARK: - Command

/// The exact `agy` invocations HT Edit makes (kept in sync with `scripts/agy-probe.sh`).
nonisolated enum AgyCommand {
    static let listModels = ["models"]

    /// JSON Schema for the answer, passed with `--json-schema` so the reply
    /// comes back as structured output instead of free text.
    static let transcriptSchema = #"{"type":"object","properties":{"segments":{"type":"array","items":{"type":"object","properties":{"start":{"type":"number"},"end":{"type":"number"},"text":{"type":"string"}},"required":["start","end","text"]}}},"required":["segments"]}"#

    /// Headless transcription of `fileName`, which must be in the working directory.
    static func transcribe(fileName: String, duration: Double, model: String, context: String, timeout: Duration) -> [String] {
        [
            "-p", prompt(fileName: fileName, duration: duration, context: context),
            "--output-format", "json",
            "--json-schema", transcriptSchema,
            "--model", model,
            "--print-timeout", "\(Int(timeout.components.seconds))s",
        ]
    }

    /// JSON Schema for a transcript review's answer.
    static let reviewSchema = #"{"type":"object","properties":{"highlights":{"type":"array","items":{"type":"object","properties":{"first":{"type":"integer"},"last":{"type":"integer"},"reason":{"type":"string"}},"required":["first","last","reason"]}}},"required":["highlights"]}"#

    /// Headless review of the transcript in `fileName`, which must be in the working directory.
    static func review(fileName: String, instruction: String, model: String, timeout: Duration) -> [String] {
        [
            "-p", reviewPrompt(fileName: fileName, instruction: instruction),
            "--output-format", "json",
            "--json-schema", reviewSchema,
            "--model", model,
            "--print-timeout", "\(Int(timeout.components.seconds))s",
        ]
    }

    static func reviewPrompt(fileName: String, instruction: String) -> String {
        [
            "The file @\(fileName) is the transcript of a video, one spoken line per row, with the time it starts in brackets.",
            "Every word is written as #N:word, where N is the word's number.",
            "Task from the user: \(instruction.trimmingCharacters(in: .whitespacesAndNewlines))",
            "Answer by pointing at the passages the task is about. For each one, give the number of its first and last word, and a short reason (one sentence) saying why it was picked.",
            "Only use word numbers that are in the file. If nothing matches, return an empty list.",
            "Only read that file: don't run commands or change any files.",
            #"Reply only with JSON of the form {"highlights":[{"first":12,"last":15,"reason":"..."}]}."#,
        ].joined(separator: "\n")
    }

    /// JSON Schema for the repetition search's answer.
    static let repetitionSchema = #"{"type":"object","properties":{"pairs":{"type":"array","items":{"type":"object","properties":{"firstA":{"type":"integer"},"lastA":{"type":"integer"},"firstB":{"type":"integer"},"lastB":{"type":"integer"}},"required":["firstA","lastA","firstB","lastB"]}}},"required":["pairs"]}"#

    /// Headless search for repeated sentences in the transcript in `fileName`.
    static func repetition(fileName: String, model: String, timeout: Duration) -> [String] {
        [
            "-p", repetitionPrompt(fileName: fileName),
            "--output-format", "json",
            "--json-schema", repetitionSchema,
            "--model", model,
            "--print-timeout", "\(Int(timeout.components.seconds))s",
        ]
    }

    static func repetitionPrompt(fileName: String) -> String {
        [
            "The file @\(fileName) is the transcript of a video, one spoken line per row, with the time it starts in brackets.",
            "Every word is written as #N:word, where N is the word's number.",
            "Find every sentence or phrase the speaker said more than once: retakes, restarts and false starts, where the same thing (or almost the same thing) is said again.",
            "Answer with pairs of takes. For each pair give the numbers of the first and last word of take A (the earlier one) and take B (the later one). Each take should cover the whole sentence or phrase that was repeated, nothing more.",
            "If something was said three times, give the first and second as one pair, and the second and third as another.",
            "Only use word numbers that are in the file. If nothing was repeated, return an empty list.",
            "Only read that file: don't run commands or change any files.",
            #"Reply only with JSON of the form {"pairs":[{"firstA":3,"lastA":9,"firstB":10,"lastB":17}]}."#,
        ].joined(separator: "\n")
    }

    static func prompt(fileName: String, duration: Double, context: String) -> String {
        var lines = [
            "Transcribe the speech in the audio file @\(fileName) verbatim, in the language that is spoken.",
            "The file is \(String(format: "%.1f", duration)) seconds long.",
            "Split the speech into short segments at sentence or phrase boundaries, each at most about 10 seconds.",
            "For each segment give start and end in seconds from the beginning of this file, and the text.",
            "If there is no speech, return an empty list.",
            "Only read that file: don't run commands or change any files.",
        ]
        let context = context.trimmingCharacters(in: .whitespacesAndNewlines)
        if !context.isEmpty {
            lines.append("Context from the user, to get names, terms and spellings right: \(context)")
        }
        lines.append(#"Reply only with JSON of the form {"segments":[{"start":0.0,"end":2.5,"text":"..."}]}."#)
        return lines.joined(separator: "\n")
    }
}

// MARK: - Output

/// Reads `agy --output-format json` output, and tolerates the model replying
/// in plain text (with or without a code fence) when structured output isn't used.
nonisolated enum AgyOutputParser {
    static func segments(from stdout: String) throws -> [TranscriptSegment] {
        try reply(SegmentList.self, from: stdout, structured: { $0.segments }, text: { try segments(fromText: $0) })
    }

    /// The passages a transcript review points at.
    static func findings(from stdout: String) throws -> [ReviewFinding] {
        try reply(FindingList.self, from: stdout, structured: { $0.highlights }, text: { try findings(fromText: $0) })
    }

    /// The pairs of repeated passages the repetition search found.
    static func repetitions(from stdout: String) throws -> [RepetitionFinding] {
        try reply(RepetitionList.self, from: stdout, structured: { $0.pairs }, text: { try repetitions(fromText: $0) })
    }

    /// Finds the JSON in a repetition reply: `{"pairs": [...]}` or a bare `[...]`.
    static func repetitions(fromText text: String) throws -> [RepetitionFinding] {
        let decoder = JSONDecoder()
        for opener in ["{", "["] {
            guard let start = text.firstIndex(of: Character(opener)),
                  let end = text.lastIndex(of: opener == "{" ? "}" : "]"), start < end else { continue }
            let data = Data(text[start...end].utf8)
            if let list = try? decoder.decode(RepetitionList.self, from: data) { return list.pairs }
            if let array = try? decoder.decode([RawRepetition].self, from: data) { return array.map(\.finding) }
        }
        throw AgyError.invalidOutput(String(text.prefix(200)))
    }

    /// Reads `agy --output-format json` output: the structured output if
    /// there is one, otherwise the model's text reply (or the whole output).
    private static func reply<Output: Decodable, Result>(
        _ type: Output.Type,
        from stdout: String,
        structured: (Output) -> Result,
        text: (String) throws -> Result
    ) throws -> Result {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if let envelope = try? JSONDecoder().decode(Envelope<Output>.self, from: Data(trimmed.utf8)) {
            if let status = envelope.status, status.uppercased() != "SUCCESS" {
                let reason = envelope.error ?? envelope.response ?? status
                throw AgyError.looksLikeSignInProblem(reason) ? AgyError.notSignedIn : AgyError.failed(reason)
            }
            if let output = envelope.structuredOutput { return structured(output) }
            if let response = envelope.response { return try text(response) }
        }
        return try text(trimmed)
    }

    /// Finds the JSON in a review reply: `{"highlights": [...]}` or a bare `[...]`.
    static func findings(fromText text: String) throws -> [ReviewFinding] {
        let decoder = JSONDecoder()
        for opener in ["{", "["] {
            guard let start = text.firstIndex(of: Character(opener)),
                  let end = text.lastIndex(of: opener == "{" ? "}" : "]"), start < end else { continue }
            let data = Data(text[start...end].utf8)
            if let list = try? decoder.decode(FindingList.self, from: data) { return list.highlights }
            if let array = try? decoder.decode([RawFinding].self, from: data) { return array.map(\.finding) }
        }
        throw AgyError.invalidOutput(String(text.prefix(200)))
    }

    /// Finds the JSON in a model reply: `{"segments": [...]}` or a bare `[...]`.
    static func segments(fromText text: String) throws -> [TranscriptSegment] {
        let decoder = JSONDecoder()
        for opener in ["{", "["] {
            guard let start = text.firstIndex(of: Character(opener)),
                  let end = text.lastIndex(of: opener == "{" ? "}" : "]"), start < end else { continue }
            let data = Data(text[start...end].utf8)
            if let list = try? decoder.decode(SegmentList.self, from: data) { return list.segments }
            if let array = try? decoder.decode([RawSegment].self, from: data) { return array.map(\.segment) }
        }
        throw AgyError.invalidOutput(String(text.prefix(200)))
    }

    private struct Envelope<Output: Decodable>: Decodable {
        var status: String?
        var response: String?
        var error: String?
        var structuredOutput: Output?

        enum CodingKeys: String, CodingKey {
            case status, response, error
            case structuredOutput = "structured_output"
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try? container.decode(String.self, forKey: .status)
            response = try? container.decode(String.self, forKey: .response)
            error = try? container.decode(String.self, forKey: .error)
            structuredOutput = try? container.decode(Output.self, forKey: .structuredOutput)
            guard status != nil || response != nil || structuredOutput != nil else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Not an agy envelope"))
            }
        }
    }

    private struct SegmentList: Decodable {
        var segments: [TranscriptSegment]

        enum CodingKeys: String, CodingKey { case segments }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            segments = try container.decode([RawSegment].self, forKey: .segments).map(\.segment)
        }
    }

    private struct FindingList: Decodable {
        var highlights: [ReviewFinding]

        enum CodingKeys: String, CodingKey { case highlights }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            highlights = try container.decode([RawFinding].self, forKey: .highlights).map(\.finding)
        }
    }

    private struct RepetitionList: Decodable {
        var pairs: [RepetitionFinding]

        enum CodingKeys: String, CodingKey { case pairs }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pairs = try container.decode([RawRepetition].self, forKey: .pairs).map(\.finding)
        }
    }

    /// A pair whose word numbers may be integers, decimals or strings.
    private struct RawRepetition: Decodable {
        var finding: RepetitionFinding

        enum CodingKeys: String, CodingKey { case firstA, lastA, firstB, lastB }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func number(_ key: CodingKeys) throws -> Int {
                try AgyOutputParser.wordNumber(in: container, forKey: key)
            }
            let firstA = try number(.firstA), firstB = try number(.firstB)
            finding = RepetitionFinding(
                firstA: firstA, lastA: (try? number(.lastA)) ?? firstA,
                firstB: firstB, lastB: (try? number(.lastB)) ?? firstB
            )
        }
    }

    /// A word number written as an integer, a decimal or a string like `"#12"`.
    fileprivate static func wordNumber<Key: CodingKey>(in container: KeyedDecodingContainer<Key>, forKey key: Key) throws -> Int {
        if let value = try? container.decode(Int.self, forKey: key) { return value }
        if let value = try? container.decode(Double.self, forKey: key), value.isFinite, abs(value) < 1e9 { return Int(value) }
        let string = try container.decode(String.self, forKey: key)
        guard let value = Int(string.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Bad word number \(string)")
        }
        return value
    }

    /// A finding whose word numbers may be integers, decimals or strings.
    private struct RawFinding: Decodable {
        var finding: ReviewFinding

        enum CodingKeys: String, CodingKey { case first, last, reason }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func number(_ key: CodingKeys) throws -> Int {
                try AgyOutputParser.wordNumber(in: container, forKey: key)
            }
            let first = try number(.first)
            let last = (try? number(.last)) ?? first
            let reason = (try? container.decode(String.self, forKey: .reason)) ?? ""
            finding = ReviewFinding(first: first, last: last, reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// A segment whose times may be numbers or strings like `"1:02.5"`, `"00:01:02,500"` or `"62.5s"`.
    private struct RawSegment: Decodable {
        var segment: TranscriptSegment

        enum CodingKeys: String, CodingKey { case start, end, text }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func seconds(_ key: CodingKeys) throws -> Double {
                if let value = try? container.decode(Double.self, forKey: key) { return value }
                let string = try container.decode(String.self, forKey: key)
                guard let value = AgyOutputParser.seconds(from: string) else {
                    throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Bad time \(string)")
                }
                return value
            }
            segment = TranscriptSegment(
                start: try seconds(.start),
                end: try seconds(.end),
                text: try container.decode(String.self, forKey: .text)
            )
        }
    }

    /// Parses `"62.5"`, `"62.5s"`, `"1:02.5"` and `"00:01:02,500"` into seconds.
    static func seconds(from string: String) -> Double? {
        var text = string.trimmingCharacters(in: .whitespaces).replacing(",", with: ".")
        if text.hasSuffix("s") { text.removeLast() }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part), value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }
}

// MARK: - Engine

/// Runs the installed `agy`. Finding it is cached; everything else runs per call.
actor AgyEngine: TranscriptionEngine, TranscriptReviewEngine, RepetitionEngine {
    private let fixedExecutable: URL?
    private let chunkTimeout: Duration
    private var located: URL?

    /// - Parameter executable: a specific `agy` to run (tests); `nil` finds the installed one.
    init(executable: URL? = nil, chunkTimeout: Duration = .seconds(300)) {
        self.fixedExecutable = executable
        self.chunkTimeout = chunkTimeout
    }

    func checkStatus() async -> EngineStatus {
        guard let agy = await executable() else { return .notInstalled }
        do {
            let output = try await ProcessRunner.run(agy, arguments: AgyCommand.listModels, environment: environment(for: agy), timeout: .seconds(30))
            guard output.status == 0 else {
                let error = AgyError.from(output)
                Log.transcription.error("agy models failed: \(error.localizedDescription, privacy: .public)")
                return error == .notSignedIn ? .notSignedIn : .failed(error.localizedDescription)
            }
            let models = TranscriptionModel.available(inModelList: output.stdout)
            Log.transcription.notice("agy models: \(models.map(\.id).joined(separator: ", "), privacy: .public)")
            // An unrecognized list format shouldn't block transcription: offer the whole catalog.
            return .ready(models.isEmpty ? TranscriptionModel.catalog : models)
        } catch {
            return .failed("agy didn't answer. If you haven't signed in yet, run agy in Terminal once.")
        }
    }

    func transcribe(audio: URL, duration: Double, model: String, context: String) async throws -> [TranscriptSegment] {
        guard let agy = await executable() else { throw AgyError.notInstalled }
        let arguments = AgyCommand.transcribe(
            fileName: audio.lastPathComponent, duration: duration, model: model, context: context, timeout: chunkTimeout
        )
        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                agy,
                arguments: arguments,
                currentDirectory: audio.deletingLastPathComponent(),
                environment: environment(for: agy),
                timeout: chunkTimeout + .seconds(30)
            )
        } catch ProcessRunnerError.timedOut {
            throw AgyError.timedOut
        }
        guard output.status == 0 else { throw AgyError.from(output) }
        return try AgyOutputParser.segments(from: output.stdout)
    }

    // MARK: Reviewing a transcript

    /// Runs the review in a folder of its own that holds only the transcript,
    /// so `agy` has nothing else to read.
    func review(transcript: String, instruction: String, model: String) async throws -> [ReviewFinding] {
        let stdout = try await runOnTranscript(transcript) { fileName in
            AgyCommand.review(fileName: fileName, instruction: instruction, model: model, timeout: chunkTimeout)
        }
        return try AgyOutputParser.findings(from: stdout)
    }

    func repetitions(transcript: String, model: String) async throws -> [RepetitionFinding] {
        let stdout = try await runOnTranscript(transcript) { fileName in
            AgyCommand.repetition(fileName: fileName, model: model, timeout: chunkTimeout)
        }
        return try AgyOutputParser.repetitions(from: stdout)
    }

    /// Runs `agy` with `arguments(fileName)` in a temporary folder holding only
    /// `transcript`, and returns what it printed.
    private func runOnTranscript(_ transcript: String, arguments: (String) -> [String]) async throws -> String {
        guard let agy = await executable() else { throw AgyError.notInstalled }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "htedit-review-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileName = "transcript.txt"
        try transcript.write(to: folder.appending(path: fileName, directoryHint: .notDirectory), atomically: true, encoding: .utf8)

        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                agy,
                arguments: arguments(fileName),
                currentDirectory: folder,
                environment: environment(for: agy),
                timeout: chunkTimeout + .seconds(30)
            )
        } catch ProcessRunnerError.timedOut {
            throw AgyError.timedOut
        }
        guard output.status == 0 else { throw AgyError.from(output) }
        return output.stdout
    }

    // MARK: Locating agy

    private func executable() async -> URL? {
        if let fixedExecutable { return fixedExecutable }
        if let located, FileManager.default.isExecutableFile(atPath: located.path) { return located }
        located = await Self.locate()
        return located
    }

    private static func locate() async -> URL? {
        await ExecutableLocator.locate("agy")
    }

    /// The app's environment with `agy`'s folder and the usual tool folders on `PATH`.
    private nonisolated func environment(for agy: URL) -> [String: String] {
        ExecutableLocator.environment(for: agy)
    }
}
