import AppKit
import ApexCore

/// SwiftUI commands use the selected locale directly. Standard AppKit menu items
/// are rebuilt by the system, so their known titles are refreshed after a switch.
@MainActor
enum NativeMenuLocalization {
    private static var trackingObserver: (any NSObjectProtocol)?
    private static let titles = [
        "About OBDVektor", "Services", "Hide OBDVektor", "Hide Others", "Show All", "Quit OBDVektor",
        "File", "Edit", "View", "Window", "Help", "Undo", "Redo", "Cut", "Copy", "Paste",
        "Paste and Match Style", "Delete", "Select All", "Start Dictation…", "Emoji & Symbols",
        "Minimize", "Zoom", "Bring All to Front", "Enter Full Screen", "Exit Full Screen",
        "Show Tab Bar", "Show All Tabs", "Close Window", "Close", "New Window", "Find",
        "Find…", "Find Next", "Find Previous", "Use Selection for Find", "Jump to Selection",
        "Substitutions", "Show Substitutions", "Smart Copy/Paste", "Smart Quotes", "Smart Dashes",
        "Smart Links", "Data Detectors", "Text Replacement", "Transformations", "Make Upper Case",
        "Make Lower Case", "Capitalize", "Speech", "Start Speaking", "Stop Speaking",
        "Spelling and Grammar", "Show Spelling and Grammar", "Check Document Now",
        "Check Spelling While Typing", "Check Grammar With Spelling", "Correct Spelling Automatically",
        "Open", "Save", "Save As:", "Where:", "Tags:", "Cancel"
    ]

    static func apply() {
        if trackingObserver == nil {
            trackingObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in refresh() }
            }
        }
        refresh()
    }

    private static func refresh() {
        if let menu = NSApp.mainMenu { localize(menu, using: translations) }
    }

    static func localizePanel(_ panel: NSSavePanel) {
        if panel is NSOpenPanel {
            panel.prompt = L10n.text("menu.Open")
        } else {
            panel.prompt = L10n.text("Export")
            panel.nameFieldLabel = L10n.text("menu.Save As:")
        }
        let lookup = translations
        DispatchQueue.main.async { if let content = panel.contentView { localize(content, using: lookup) } }
    }

    private static var translations: [String: String] {
        var lookup: [String: String] = [:]
        for key in titles {
            let selected = L10n.text("menu." + key)
            lookup[key] = selected
            for language in AppLanguage.allCases {
                lookup[L10n.text("menu." + key, language: language)] = selected
            }
        }
        return lookup
    }

    private static func localize(_ menu: NSMenu, using lookup: [String: String]) {
        menu.title = lookup[menu.title] ?? menu.title
        for item in menu.items {
            item.title = lookup[item.title] ?? item.title
            if let submenu = item.submenu { localize(submenu, using: lookup) }
        }
    }

    private static func localize(_ view: NSView, using lookup: [String: String]) {
        if let button = view as? NSButton { button.title = lookup[button.title] ?? button.title }
        if let field = view as? NSTextField, !field.isEditable { field.stringValue = lookup[field.stringValue] ?? field.stringValue }
        for child in view.subviews { localize(child, using: lookup) }
    }
}
