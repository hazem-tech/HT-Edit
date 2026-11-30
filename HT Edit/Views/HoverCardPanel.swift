//
//  HoverCardPanel.swift
//  HT Edit
//

import AppKit
import SwiftUI

/// A small card shown under the view it's attached to, in a borderless panel
/// above the window.
///
/// It never takes a click: the panel ignores the mouse, so clicks go straight
/// to the window underneath (a popover would take the first click just to
/// close itself). It doesn't become key either, so shortcuts keep working.
struct HoverCardPanel: NSViewRepresentable {
    let text: String
    let isShown: Bool

    func makeNSView(context: Context) -> AnchorView {
        AnchorView()
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.update(text: text, isShown: isShown)
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        view.hide()
    }

    final class AnchorView: NSView {
        private var panel: NSPanel?
        private var host: NSHostingController<HoverCardContent>?
        private static let maxWidth: CGFloat = 300
        private static let gap: CGFloat = 4

        /// Only marks where the card goes: clicks go to the views underneath.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { hide() }
        }

        func update(text: String, isShown: Bool) {
            guard isShown, let window else {
                hide()
                return
            }
            let panel = panel ?? makePanel()
            let content = HoverCardContent(text: text)
            let host: NSHostingController<HoverCardContent>
            if let existing = self.host {
                existing.rootView = content
                host = existing
            } else {
                host = NSHostingController(rootView: content)
                panel.contentView = host.view
                self.host = host
            }
            let size = host.sizeThatFits(in: CGSize(width: Self.maxWidth, height: .greatestFiniteMagnitude))

            // Under the anchor, kept on screen; above it if there's no room below.
            let anchor = window.convertToScreen(convert(bounds, to: nil))
            var origin = NSPoint(x: anchor.minX, y: anchor.minY - Self.gap - size.height)
            if let screen = window.screen?.visibleFrame {
                origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
                if origin.y < screen.minY { origin.y = anchor.maxY + Self.gap }
            }
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            if panel.parent !== window {
                panel.parent?.removeChildWindow(panel)
                window.addChildWindow(panel, ordered: .above)
            }
            panel.orderFront(nil)
        }

        func hide() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }

        private func makePanel() -> NSPanel {
            let panel = NSPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: true
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            panel.becomesKeyOnlyIfNeeded = true
            self.panel = panel
            return panel
        }
    }
}

/// What the hover card shows.
struct HoverCardContent: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 280, alignment: .leading)
            .padding(10)
            .background(.regularMaterial, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 0.5))
            .accessibilityIdentifier("highlightReason")
    }
}
