//
//  ProjectCommands.swift
//  HT Edit
//

import SwiftUI

extension FocusedValues {
    /// The editor of the window in front.
    @Entry var editorModel: EditorViewModel?
}

/// File ▸ New Project and Open Recent. Projects save themselves as they're
/// edited, so there's no Save.
struct ProjectCommands: Commands {
    @FocusedValue(\.editorModel) private var model

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Project") { model?.newProject() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(model == nil)

            Menu("Open Recent") {
                let recent = model?.recentProjects ?? []
                ForEach(recent) { project in
                    Button(project.name) { model?.openProject(project.id) }
                        .disabled(project.id == model?.projectID && model?.hasMedia == true)
                }
                if recent.isEmpty {
                    Text("No Recent Projects")
                }
            }
            .disabled(model == nil)
        }
    }
}
