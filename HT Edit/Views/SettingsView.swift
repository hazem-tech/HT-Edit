//
//  SettingsView.swift
//  HT Edit
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// HT Edit ▸ Settings (⌘,): the appearance, updates, and the caption title.
struct SettingsView: View {
    var updater: SoftwareUpdater?
    @AppStorage(AppAppearance.defaultsKey) private var appearance = AppAppearance.default.rawValue
    @AppStorage(ExportSettings.captionTitleUIDKey) private var titleUID = ""
    @AppStorage(ExportSettings.captionTitleNameKey) private var titleName = ""
    @State private var titleError: String?
    @State private var isDropTargeted = false

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: appearanceSelection) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("appearancePicker")
            }

            Section {
                LabeledContent("Version", value: Self.version)
                if let updater, SoftwareUpdater.isEnabled {
                    Toggle("Check for updates automatically", isOn: Binding(
                        get: { updater.automaticallyChecksForUpdates },
                        set: { updater.automaticallyChecksForUpdates = $0 }
                    ))
                    LabeledContent("Updates") {
                        Button("Check for Updates…") { updater.checkForUpdates() }
                            .disabled(!updater.canCheckForUpdates)
                            .accessibilityIdentifier("checkForUpdatesButton")
                    }
                } else {
                    Text("Updates are off in development builds. Install a release to get updates.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Updates")
            }

            Section {
                LabeledContent("Caption title") {
                    HStack {
                        Text(titleUID.isEmpty ? FCPXMLTitle.basic.name : titleName)
                            .foregroundStyle(.secondary)
                        Button("Choose…", action: chooseTitle)
                        Button("Reset") {
                            ExportSettings.setCaptionTitle(nil)
                            titleError = nil
                        }
                        .disabled(titleUID.isEmpty)
                    }
                }
                .padding(4)
                .background(isDropTargeted ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 6))
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first else { return false }
                    useTitle(at: url)
                    return true
                } isTargeted: { isDropTargeted = $0 }
                if let titleError {
                    Text(titleError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Advanced")
            } footer: {
                Text("Every export has the kept words as captions. In Final Cut they use the Basic Title. To use your own, choose or drop its .moti file. It has to be in Movies ▸ Motion Templates, where Final Cut finds it.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String
        return build.map { $0 == short ? short : "\(short) (\($0))" } ?? short
    }

    private var appearanceSelection: Binding<AppAppearance> {
        Binding(
            get: { AppAppearance(storedValue: appearance) },
            set: { choice in
                appearance = choice.rawValue
                choice.apply()
            }
        )
    }

    private func chooseTitle() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "moti") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL.moviesDirectory.appending(path: "Motion Templates.localized/Titles.localized", directoryHint: .isDirectory)
        panel.message = "Choose a Motion title template (.moti)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        useTitle(at: url)
    }

    private func useTitle(at url: URL) {
        guard let title = FCPXMLTitle.template(at: url) else {
            titleError = "That isn't a title template Final Cut can find. Pick a .moti file in Movies ▸ Motion Templates."
            return
        }
        titleError = nil
        ExportSettings.setCaptionTitle(title)
    }
}
