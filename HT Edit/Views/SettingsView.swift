//
//  SettingsView.swift
//  HT Edit
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// HT Edit ▸ Settings (⌘,): the appearance, and what the export adds.
struct SettingsView: View {
    @AppStorage(AppAppearance.defaultsKey) private var appearance = AppAppearance.default.rawValue
    @AppStorage(ExportSettings.includesCaptionsKey) private var includesCaptions = true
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
                Toggle("Add captions to the FCPXML export", isOn: $includesCaptions)
                    .help("Writes the kept words as titles above the video, a few words at a time, timed by the word aligner.")
            } header: {
                Text("Export")
            } footer: {
                Text("The export also adds a disabled Adjustment Clip over the whole edit, under the captions.")
                    .foregroundStyle(.secondary)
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
                Text("Captions use Final Cut's Basic Title. To use your own, choose or drop its .moti file. It has to be in Movies ▸ Motion Templates, where Final Cut finds it.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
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
