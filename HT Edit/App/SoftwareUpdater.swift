//
//  SoftwareUpdater.swift
//  HT Edit
//
//  Updates through Sparkle: the app reads the latest GitHub release's
//  appcast.xml (SUFeedURL in Config/HT-Edit-Info.plist), checks the update's
//  EdDSA signature against SUPublicEDKey, then installs it and relaunches.
//  The release workflow signs every update and writes the appcast.
//

import Combine
import Foundation
import Observation
import Sparkle

/// Checks for updates in the background, and on demand from
/// Settings ▸ Updates.
@Observable
final class SoftwareUpdater {
    /// Debug builds (and every test run) never check or show update windows.
    #if DEBUG
    static let isEnabled = false
    #else
    static let isEnabled = true
    #endif

    /// `false` while a check is already going on (and in debug builds).
    private(set) var canCheckForUpdates = false

    @ObservationIgnored private let controller = SPUStandardUpdaterController(
        startingUpdater: SoftwareUpdater.isEnabled,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )
    @ObservationIgnored private var observation: AnyCancellable?

    init() {
        guard Self.isEnabled else { return }
        observation = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.canCheckForUpdates = value }
    }

    /// Whether Sparkle looks for updates by itself, once a day.
    var automaticallyChecksForUpdates: Bool {
        get {
            access(keyPath: \.automaticallyChecksForUpdates)
            return controller.updater.automaticallyChecksForUpdates
        }
        set {
            withMutation(keyPath: \.automaticallyChecksForUpdates) {
                controller.updater.automaticallyChecksForUpdates = newValue
            }
        }
    }

    func checkForUpdates() {
        guard Self.isEnabled else { return }
        controller.checkForUpdates(nil)
    }
}
