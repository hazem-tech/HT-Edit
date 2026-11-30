//
//  ContentView.swift
//  HT Edit
//
//  Created by Hazem on 10/31/26.
//

import AppKit
import CoreMedia
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var model: EditorViewModel
    @State private var isImporterPresented = false
    @State private var isInspectorPresented = true
    @State private var isExporting = false
    /// Where Export sends the edit; remembered across launches.
    @AppStorage(ExportSettings.targetKey) private var exportTarget = ExportTarget.finalCut
    /// What to tell the user after an export, when there's something to tell.
    @State private var exportNotice: String?
    /// The clip sidebar starts hidden; the sidebar button or ⌃⌘S shows it.
    @State private var columnVisibility = NavigationSplitViewVisibility.detailOnly

    init(model: EditorViewModel = EditorViewModel(projectStore: ProjectStore.isEnabledForThisProcess ? .shared : nil)) {
        _model = State(initialValue: model)
    }

    var body: some View {
        #if DEBUG
        let _ = BodyTrace.isEnabled ? Self._printChanges() : ()
        #endif
        NavigationSplitView(columnVisibility: $columnVisibility) {
            ClipListView(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
        } detail: {
            // Toolbar, file importer and alert live inside the detail column:
            // presentations attached outside a split view's columns may never show on macOS.
            Group {
                if model.hasMedia && model.repetition.phase == .reviewing {
                    RepetitionReviewView(model: model)
                } else if model.hasMedia {
                    editor
                } else {
                    emptyState
                }
            }
            .alert("Exported", isPresented: noticeBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportNotice ?? "")
            }
            .inspector(isPresented: inspectorBinding) {
                InspectorView(model: model)
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 460)
            }
            .toolbar { toolbar }
            .fileImporter(
                isPresented: $isImporterPresented,
                allowedContentTypes: [.audiovisualContent],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls): model.add(urls: urls)
                case .failure(let error): model.errorMessage = error.localizedDescription
                }
            }
            .alert("Something went wrong", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
        .navigationTitle("HT Edit")
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls: urls.filter(Self.isMediaFile))
        }
        // Space, M and ⌫ work whatever has focus, except while typing.
        .background { EditorKeyMonitor(model: model) }
        // File ▸ New Project and Open Recent act on this window's project.
        .focusedSceneValue(\.editorModel, model)
        // The last project reopens with its edits; edits are saved as they're made.
        .task { model.restoreLastProject() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.saveProjectNow()
        }
        #if DEBUG
        .task { await UITestSupport.importFixtureIfRequested(into: model) }
        #endif
    }

    // MARK: Sections

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Import Videos", systemImage: "film.stack")
        } description: {
            Text("Drop videos here or choose them to import. Silences are highlighted automatically.")
        } actions: {
            Button("Import Videos…") { isImporterPresented = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("importButton")
        }
    }

    /// Vertical video sits beside the timeline; landscape video sits above it.
    ///
    /// Sizes are computed explicitly from the space the editor is given (no
    /// flexible stack negotiation, no split views), so nothing inside the
    /// panes can feed back into the layout.
    private var editor: some View {
        GeometryReader { proxy in
            let size = CGSize(width: proxy.size.width.rounded(.down), height: proxy.size.height.rounded(.down))
            Group {
                if model.isPortrait {
                    let playerWidth = min(420, max(220, (size.width * 0.4).rounded(.down)))
                    HStack(spacing: 0) {
                        PlayerView(player: model.player)
                            .frame(width: playerWidth, height: size.height)
                        Divider()
                        timelinePane
                            .frame(width: max(0, size.width - playerWidth - 1), height: size.height)
                    }
                } else {
                    let timelineHeight = min(280, max(200, (size.height * 0.4).rounded(.down)))
                    VStack(spacing: 0) {
                        PlayerView(player: model.player)
                            .frame(width: size.width, height: max(0, size.height - timelineHeight - 1))
                        Divider()
                        timelinePane
                            .frame(width: size.width, height: timelineHeight)
                    }
                }
            }
            #if DEBUG
            .onChange(of: size, initial: true) { _, newSize in
                if BodyTrace.isEnabled { print("[layout] editor size \(newSize)") }
            }
            #endif
        }
    }

    private var timelinePane: some View {
        VStack(alignment: .leading, spacing: 10) {
            transportBar
            WaveformTimelineView(model: model)
        }
        .padding()
    }

    private var transportBar: some View {
        HStack(spacing: 12) {
            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                model.togglePlayback()
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("playPauseButton")

            TransportTimeLabel(model: model)

            Spacer()
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            RepetitionButton(model: model)
        }

        ToolbarItem(placement: .principal) {
            Picker("Layout", selection: $model.layout) {
                ForEach(EditorLayout.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!model.hasMedia)
            .help("Full shows removed parts dimmed; Clean leaves them out of the timeline and the transcript")
            .accessibilityIdentifier("layoutPicker")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button("Add Videos", systemImage: "plus") {
                isImporterPresented = true
            }
            .keyboardShortcut("o")
            .help("Add videos to the timeline (⌘O)")
            .accessibilityIdentifier("addButton")

            Picker("Export To", selection: $exportTarget) {
                ForEach(ExportTarget.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .help("The app the edit is exported to")
            .accessibilityIdentifier("exportTargetPicker")

            Button("Export", systemImage: "square.and.arrow.up") {
                export()
            }
            .disabled(model.placedClips.isEmpty || isExporting)
            .help("Save the edit to Downloads and open it in \(exportTarget.title)")
            .accessibilityIdentifier("exportButton")

            Button("Inspector", systemImage: "sidebar.trailing") {
                isInspectorPresented.toggle()
            }
            .disabled(!model.hasMedia)
            .help("Show or hide silence settings and the transcript")
        }
    }

    // MARK: Helpers

    /// Saves the edit to Downloads and opens it in the chosen app.
    private func export() {
        guard !isExporting else { return }
        isExporting = true
        let target = exportTarget
        Task {
            defer { isExporting = false }
            do {
                exportNotice = try await model.export(to: target).notice
            } catch {
                model.errorMessage = "Couldn't export: \(error.localizedDescription)"
            }
        }
    }

    private var noticeBinding: Binding<Bool> {
        Binding(
            get: { exportNotice != nil },
            set: { if !$0 { exportNotice = nil } }
        )
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: { isInspectorPresented && model.hasMedia },
            set: { isInspectorPresented = $0 }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    private static func isMediaFile(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .audiovisualContent)
    }
}

/// Opens the repetition screen. Shown once every clip is transcribed; turns
/// into a spinner while the search runs.
private struct RepetitionButton: View {
    let model: EditorViewModel

    var body: some View {
        if model.repetition.isSearching {
            ProgressView()
                .controlSize(.small)
                .frame(width: 28)
                .help("Looking for repeated sentences…")
                .accessibilityIdentifier("repetitionSearching")
        } else if model.canFindRepetition && model.repetition.phase == .idle {
            HStack(spacing: 8) {
                Button("Repetition", systemImage: "rectangle.split.2x1") {
                    model.findRepetition()
                }
                .labelStyle(.titleAndIcon)
                .help("Find sentences said more than once and pick the better take, two at a time")
                .accessibilityIdentifier("repetitionButton")
                if let message = model.repetition.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityIdentifier("repetitionMessage")
                }
            }
        }
    }
}

/// The playhead time. Its own view, so 30 Hz time updates redraw only this
/// label, never the editor around it. In Clean, it shows time in the edit.
private struct TransportTimeLabel: View {
    let model: EditorViewModel

    var body: some View {
        let now = model.currentTime.seconds
        let shown = now.isFinite ? model.displaySeconds(forSource: now) : 0
        Text("\(TimeFormatting.string(shown, fractionDigits: 2)) / \(TimeFormatting.string(model.displayDuration, fractionDigits: 2))")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("transportTime")
    }
}

#Preview {
    ContentView()
}
