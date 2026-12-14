//
//  ControllersSearchField.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import SwiftUI

/// The Preferences pane's first key view. The SwiftUI host creates the
/// underlying `NSSearchField`, so the controller keeps a weak reference for
/// `initialKeyView()`.
final class ControllersSearchFieldReference {
    weak var field: NSSearchField?
}

/// `NSSearchField` with the native clear button and an accessibility identifier
/// stable across SwiftUI rebuilds.
struct ControllersSearchField: NSViewRepresentable {

    @Binding var text: String
    let reference: ControllersSearchFieldReference?

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = BSLocalizedString(
            "Filter",
            "Controllers pane search field placeholder"
        )
        field.setAccessibilityIdentifier("controllers.search")
        field.setAccessibilityLabel(
            BSLocalizedString("Filter", "Controllers pane search field accessibility label")
        )
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        reference?.field = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text {
            field.stringValue = text
        }
    }

    static func dismantleNSView(_ field: NSSearchField, coordinator: Coordinator) {
        field.delegate = nil
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {

        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else {
                return
            }
            text.wrappedValue = field.stringValue
        }
    }
}
