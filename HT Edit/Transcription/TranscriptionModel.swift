//
//  TranscriptionModel.swift
//  HT Edit
//

import Foundation

/// A Gemini model Antigravity can run: it hears audio and returns timestamps.
nonisolated struct TranscriptionModel: Identifiable, Hashable, Sendable {
    /// The slug passed to `agy --model`.
    let id: String
    let displayName: String

    init(id: String, displayName: String? = nil) {
        self.id = id
        self.displayName = displayName ?? Self.displayName(for: id)
    }

    /// Offered first, and picked by default, whenever `agy models` lists it.
    static let preferredFirst = "gemini-3.8-flash-low"

    /// What the picker offers when `agy models` can't be read: the default
    /// model at each effort.
    static let catalog: [TranscriptionModel] = [
        TranscriptionModel(id: "gemini-3.8-flash-low"),
        TranscriptionModel(id: "gemini-3.8-flash-medium"),
        TranscriptionModel(id: "gemini-3.8-flash-high"),
    ]

    /// The effort levels, in the order the picker lists them.
    static let efforts = ["low", "medium", "high"]

    /// Every Gemini model in `agy models` output, in the picker's order:
    /// `preferredFirst`, then every Low model, every Medium one, every High
    /// one, then any without an effort, each group in the order `agy` lists
    /// them. Other makers' models (Claude, GPT…) are left out: only Gemini
    /// hears audio.
    ///
    /// The output format isn't documented, so slugs (`gemini-3.8-flash-low`)
    /// and display names (`Gemini 3.8 Flash (Low)`) are both recognized.
    static func available(inModelList output: String) -> [TranscriptionModel] {
        let ids = geminiIDs(in: output)
        var groups = [[String]](repeating: [], count: efforts.count + 1)
        for id in ids where id != preferredFirst {
            let index = effort(of: id).flatMap { efforts.firstIndex(of: $0) } ?? efforts.count
            groups[index].append(id)
        }
        let ordered = (ids.contains(preferredFirst) ? [preferredFirst] : []) + groups.flatMap { $0 }
        return ordered.map { TranscriptionModel(id: $0) }
    }

    /// The Gemini model slugs in `output`, first appearance first, without repeats.
    static func geminiIDs(in output: String) -> [String] {
        let text = output.lowercased()
        var found: [(position: String.Index, id: String)] = []
        // Slugs: gemini-3.8-flash-low, gemini-2.5-pro…
        for match in text.matches(of: /gemini-[0-9][a-z0-9.\-]*/) {
            var id = String(match.output)
            while let last = id.last, last == "-" || last == "." { id.removeLast() }
            found.append((match.range.lowerBound, id))
        }
        // Display names: Gemini 3.8 Flash (Low), Gemini 2.5 Pro…
        for match in text.matches(of: /gemini ([0-9][0-9.]*(?: (?:flash|pro|lite|preview|ultra|nano|thinking|exp|experimental))*)(?: \((low|medium|high)\))?/) {
            let words = match.output.1.split(separator: " ").map(String.init)
            let effort = match.output.2.map { ["\($0)"] } ?? []
            found.append((match.range.lowerBound, (["gemini"] + words + effort).joined(separator: "-")))
        }
        var seen = Set<String>()
        return found.sorted { $0.position < $1.position }.map(\.id).filter { seen.insert($0).inserted }
    }

    /// The effort a slug ends with (`low`, `medium`, `high`), if any.
    static func effort(of id: String) -> String? {
        guard let last = id.split(separator: "-").last.map(String.init), efforts.contains(last) else { return nil }
        return last
    }

    /// `gemini-3.8-flash-low` → `Gemini 3.8 Flash (Low)`.
    static func displayName(for id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        var suffix = ""
        if let effort = effort(of: id) {
            parts.removeLast()
            suffix = " (\(effort.capitalized))"
        }
        let words = parts.map { part in
            part.first?.isLetter == true ? part.prefix(1).uppercased() + part.dropFirst() : part
        }
        return words.joined(separator: " ") + suffix
    }
}
