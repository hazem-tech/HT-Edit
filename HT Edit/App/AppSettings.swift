//
//  AppSettings.swift
//  HT Edit
//

import AppKit
import SwiftUI

/// How the app looks: dark unless the user picks otherwise.
nonisolated enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case dark
    case light
    case system

    static let defaultsKey = "appearance"
    static let `default` = AppAppearance.dark

    var id: Self { self }

    var title: String {
        switch self {
        case .dark: "Dark"
        case .light: "Light"
        case .system: "System"
        }
    }

    /// The stored choice; anything unknown is the default.
    init(storedValue: String?) {
        self = storedValue.flatMap(AppAppearance.init(rawValue:)) ?? .default
    }

    /// The AppKit appearance for every window, or `nil` to follow the system.
    var appearanceName: NSAppearance.Name? {
        switch self {
        case .dark: .darkAqua
        case .light: .aqua
        case .system: nil
        }
    }

    /// Applies the choice stored in `defaults` to the whole app.
    @MainActor
    static func applyStored(_ defaults: UserDefaults = .standard) {
        AppAppearance(storedValue: defaults.string(forKey: defaultsKey)).apply()
    }

    @MainActor
    func apply() {
        NSApp?.appearance = appearanceName.flatMap(NSAppearance.init(named:))
    }
}

/// What the FCPXML export adds besides the edit, remembered across launches.
nonisolated enum ExportSettings {
    static let includesCaptionsKey = "exportIncludesCaptions"
    static let captionTitleUIDKey = "captionTitleUID"
    static let captionTitleNameKey = "captionTitleName"

    static func includesCaptions(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: includesCaptionsKey) as? Bool ?? true
    }

    /// The title captions are written with: Basic Title unless one was picked.
    static func captionTitle(_ defaults: UserDefaults = .standard) -> FCPXMLTitle {
        guard let uid = defaults.string(forKey: captionTitleUIDKey), !uid.isEmpty else { return .basic }
        return FCPXMLTitle(uid: uid, name: defaults.string(forKey: captionTitleNameKey) ?? "Caption")
    }

    static func setCaptionTitle(_ title: FCPXMLTitle?, _ defaults: UserDefaults = .standard) {
        if let title, !title.isBasic {
            defaults.set(title.uid, forKey: captionTitleUIDKey)
            defaults.set(title.name, forKey: captionTitleNameKey)
        } else {
            defaults.removeObject(forKey: captionTitleUIDKey)
            defaults.removeObject(forKey: captionTitleNameKey)
        }
    }
}
