//
//  ExportTarget.swift
//  HT Edit
//
//  Where the edit goes: Final Cut Pro or DaVinci Resolve. The export is
//  written straight to the Downloads folder, then opened in that app.
//

import AppKit
import Foundation
import os

nonisolated enum ExportTarget: String, CaseIterable, Identifiable, Sendable {
    case finalCut
    case davinciResolve

    var id: Self { self }

    var title: String {
        switch self {
        case .finalCut: "Final Cut Pro"
        case .davinciResolve: "DaVinci Resolve"
        }
    }

    /// The app's bundle identifiers, the preferred one first.
    var bundleIdentifiers: [String] {
        switch self {
        case .finalCut: ["com.apple.FinalCut", "com.apple.FinalCutTrial"]
        case .davinciResolve: ["com.blackmagic-design.DaVinciResolve", "com.blackmagic-design.DaVinciResolveLite"]
        }
    }

    /// Resolve imports captions most reliably as a subtitle file.
    var writesSubtitles: Bool { self == .davinciResolve }

    /// The target remembered from last time (Final Cut by default).
    static func stored(_ defaults: UserDefaults = .standard) -> ExportTarget {
        defaults.string(forKey: ExportSettings.targetKey).flatMap(ExportTarget.init(rawValue:)) ?? .finalCut
    }
}

/// What an export wrote, and whether its app opened it.
nonisolated struct ExportResult: Equatable, Sendable {
    var target: ExportTarget
    var project: URL
    var subtitles: URL?
    var openedApp: Bool

    /// What to tell the user, or `nil` when the app simply opened the project.
    var notice: String? {
        let name = project.lastPathComponent
        guard openedApp else {
            return "\(target.title) isn't installed, so “\(name)” was saved to Downloads and shown in Finder."
        }
        switch target {
        case .finalCut:
            return nil
        case .davinciResolve:
            var text = "“\(name)” was saved to Downloads and DaVinci Resolve is opening. In Resolve, choose File ▸ Import ▸ Timeline… and pick it."
            if let subtitles {
                text += " The captions are in “\(subtitles.lastPathComponent)”: drag it onto the timeline for a subtitle track."
            }
            return text
        }
    }
}

nonisolated enum ExportWriter {

    /// The user's Downloads folder.
    static var downloads: URL {
        (try? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads", directoryHint: .isDirectory)
    }

    /// `folder/name.ext`, or `name 2.ext`, `name 3.ext`… when that's taken.
    static func uniqueURL(in folder: URL, name: String, extension ext: String, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }) -> URL {
        let base = safeName(name)
        var candidate = folder.appending(path: "\(base).\(ext)", directoryHint: .notDirectory)
        var number = 2
        while exists(candidate) {
            candidate = folder.appending(path: "\(base) \(number).\(ext)", directoryHint: .notDirectory)
            number += 1
        }
        return candidate
    }

    /// `name` without characters a file name can't hold.
    static func safeName(_ name: String) -> String {
        let cleaned = name.replacing("/", with: "-").replacing(":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "HT Edit" : cleaned
    }

    /// Captions as SubRip (`.srt`) text.
    static func srt(_ captions: [Caption]) -> String {
        captions.enumerated().map { index, caption in
            "\(index + 1)\n\(srtTime(caption.start)) --> \(srtTime(caption.end))\n\(caption.text)\n"
        }.joined(separator: "\n")
    }

    /// `HH:MM:SS,mmm`.
    static func srtTime(_ seconds: Double) -> String {
        let total = Int((max(0, seconds.isFinite ? seconds : 0) * 1000).rounded())
        let ms = total % 1000, s = (total / 1000) % 60, m = (total / 60_000) % 60, h = total / 3_600_000
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }

    /// Writes `document` (and, for Resolve, `captions` as subtitles) to
    /// Downloads, then opens it in `target`'s app; shows it in Finder if the
    /// app isn't installed.
    @MainActor
    static func write(document: String, captions: [Caption], name: String, target: ExportTarget, folder: URL = downloads) async throws -> ExportResult {
        let project = uniqueURL(in: folder, name: name, extension: "fcpxml")
        try Data(document.utf8).write(to: project, options: .atomic)
        var subtitles: URL?
        if target.writesSubtitles, !captions.isEmpty {
            let url = uniqueURL(in: folder, name: project.deletingPathExtension().lastPathComponent, extension: "srt")
            try Data(srt(captions).utf8).write(to: url, options: .atomic)
            subtitles = url
        }
        let opened = await open(project, in: target)
        if !opened {
            NSWorkspace.shared.activateFileViewerSelecting([project])
        }
        return ExportResult(target: target, project: project, subtitles: subtitles, openedApp: opened)
    }

    /// Opens `file` with `target`'s app; `false` if it isn't installed or didn't open.
    @MainActor
    static func open(_ file: URL, in target: ExportTarget) async -> Bool {
        let workspace = NSWorkspace.shared
        guard let app = target.bundleIdentifiers.lazy.compactMap(workspace.urlForApplication(withBundleIdentifier:)).first else {
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            _ = try await workspace.open([file], withApplicationAt: app, configuration: configuration)
            return true
        } catch {
            Log.importing.error("Couldn't open the export in \(target.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
