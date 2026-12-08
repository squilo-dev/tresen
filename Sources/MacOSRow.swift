// macOS' Reihe links der Notch, die ein Klick auf « öffnet, über die Bedienungshilfen lesen und
// schließen. Ohne die Erlaubnis liefert das nichts, Tresen versteckt dann wie bisher.

import AppKit

enum MacOSRow {
    static var state: Rules.RowState? { button()?.row }

    /// Schließt die Reihe, falls sie offen ist. Steht sie noch offen, wenn Tresen versteckt,
    /// landen die Icons darin links der Notch statt hinter «.
    @discardableResult
    static func close() -> Bool {
        guard let button = button(), button.row == .open else { return false }
        return AXUIElementPerformAction(button.element, kAXPressAction as CFString) == .success
    }

    /// Fehlt « in der Leiste, obwohl sie sich lesen lässt? Ohne Erlaubnis: false.
    static var indicatorIsMissing: Bool {
        guard let items = items(), !items.isEmpty else { return false }
        return !items.contains { Rules.macOSRow(identifier: value($0, kAXIdentifierAttribute) as? String) != nil }
    }

    private static func button() -> (element: AXUIElement, row: Rules.RowState)? {
        for item in items() ?? [] {
            if let row = Rules.macOSRow(identifier: value(item, kAXIdentifierAttribute) as? String) {
                return (item, row)
            }
        }
        return nil
    }

    /// Die Icons rechts in der Leiste, die MenuBarAgent selbst zeichnet (Apples Symbole und «).
    private static func items() -> [AXUIElement]? {
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first,
              let bar = value(AXUIElementCreateApplication(agent.processIdentifier), "AXExtrasMenuBar"),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        return value(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        // Hängt MenuBarAgent, nicht eine Sekunde oder länger den Hauptthread blockieren.
        AXUIElementSetMessagingTimeout(element, 0.25)
        var result: AnyObject?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }
}
