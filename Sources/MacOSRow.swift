// macOS' Reihe links der Notch, die ein Klick auf « öffnet, über die Bedienungshilfen lesen und
// schließen. Ohne die Erlaubnis liefert das nichts, Tresen versteckt dann wie bisher.

import AppKit

enum MacOSRow {
    /// Zustand des «-Knopfs. Ohne Erlaubnis oder wenn MenuBarAgent nicht antwortet: unknown. Fehlt «
    /// nur, weil eine Antwort ausblieb, ist das ebenfalls unknown, nicht missing.
    static var indicator: Indicator {
        guard let items = items(), !items.isEmpty else { return .unknown }
        var unanswered = false
        for item in items {
            let (identifier, error) = read(item, kAXIdentifierAttribute)
            if let row = Rules.macOSRow(identifier: identifier as? String) {
                return row == .open ? .open : .closed
            }
            if error != .success, error != .noValue, error != .attributeUnsupported { unanswered = true }
        }
        return unanswered ? .unknown : .missing
    }

    /// Rechtes Ende des App-Menüs (des fett gesetzten Namens) in der Menüleiste dieser App, als x in
    /// AppKit-Koordinaten. nil ohne Erlaubnis oder wenn die App nicht antwortet.
    static func appMenuEnd(of app: NSRunningApplication) -> CGFloat? {
        guard AXIsProcessTrusted(),
              let bar = read(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute).value,
              CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let menus = read(bar as! AXUIElement, kAXChildrenAttribute).value as? [AXUIElement], menus.count > 1,
              let position = read(menus[1], kAXPositionAttribute).value, CFGetTypeID(position) == AXValueGetTypeID(),
              let size = read(menus[1], kAXSizeAttribute).value, CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent), extent.width > 0 else { return nil }
        return point.x + extent.width
    }

    /// Schließt die Reihe, falls sie offen ist. Steht sie noch offen, wenn Tresen versteckt,
    /// landen die Icons darin links der Notch statt hinter «.
    @discardableResult
    static func close() -> Bool {
        for item in items() ?? [] where Rules.macOSRow(identifier: read(item, kAXIdentifierAttribute).value as? String) == .open {
            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        }
        return false
    }

    /// Die Icons rechts in der Leiste, die MenuBarAgent selbst zeichnet (Apples Symbole und «).
    private static func items() -> [AXUIElement]? {
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first,
              let bar = read(AXUIElementCreateApplication(agent.processIdentifier), "AXExtrasMenuBar").value,
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        return read(bar as! AXUIElement, kAXChildrenAttribute).value as? [AXUIElement]
    }

    private static func read(_ element: AXUIElement, _ attribute: String) -> (value: AnyObject?, error: AXError) {
        // Hängt die andere Seite, nicht eine Sekunde oder länger den Hauptthread blockieren.
        AXUIElementSetMessagingTimeout(element, 0.25)
        var result: AnyObject?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        return (error == .success ? result : nil, error)
    }
}
