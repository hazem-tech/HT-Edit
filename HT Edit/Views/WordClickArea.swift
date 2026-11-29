//
//  WordClickArea.swift
//  HT Edit
//

import AppKit
import SwiftUI

/// Marks where transcript words can be clicked, so Shift- and Command-clicks
/// there select words on the first click.
///
/// The transcript sits in the inspector's `Form`, a table underneath: the
/// table takes a Shift- or Command-click for its own row selection, and the
/// word's link only saw the second one. `EditorKeyMonitor` sees mouse clicks
/// before the table does: for a click inside one of these areas it keeps the
/// modifiers here and sends the click on without them, so the table leaves it
/// alone and the word's link handles it as Shift- or Command-click.
struct WordClickArea: NSViewRepresentable {
    /// Shift or Command held for the click being handled, taken by the word's link.
    static var pendingModifiers: NSEvent.ModifierFlags?
    /// The areas in windows right now.
    private static let areas = NSHashTable<NSView>.weakObjects()

    func makeNSView(context: Context) -> NSView {
        MarkerView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    /// The modifiers of the click a word's link is handling: the ones kept
    /// from the click if it was rewritten, otherwise the keys held now.
    static func takeModifiers() -> NSEvent.ModifierFlags {
        defer { pendingModifiers = nil }
        return pendingModifiers ?? NSEvent.modifierFlags
    }

    /// Whether `point` (window coordinates) is inside an area in `window`.
    static func contains(_ point: NSPoint, in window: NSWindow) -> Bool {
        areas.allObjects.contains { view in
            view.window === window && view.convert(view.bounds, to: nil).contains(point)
        }
    }

    /// `event` without Shift and Command, if it's a click inside an area;
    /// the modifiers are kept in `pendingModifiers` for the word's link.
    static func rewrite(_ event: NSEvent) -> NSEvent {
        if event.type == .leftMouseDown { pendingModifiers = nil }
        let held = event.modifierFlags.intersection([.shift, .command])
        guard !held.isEmpty, let window = event.window, contains(event.locationInWindow, in: window) else { return event }
        if event.type == .leftMouseDown {
            pendingModifiers = held
        } else if pendingModifiers == nil {
            return event
        }
        return NSEvent.mouseEvent(
            with: event.type,
            location: event.locationInWindow,
            modifierFlags: event.modifierFlags.subtracting([.shift, .command]),
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            eventNumber: event.eventNumber,
            clickCount: event.clickCount,
            pressure: event.pressure
        ) ?? event
    }

    private final class MarkerView: NSView {
        /// Only marks the area: clicks go to the views underneath.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                WordClickArea.areas.remove(self)
            } else {
                WordClickArea.areas.add(self)
            }
        }
    }
}
