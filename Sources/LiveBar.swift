// Die Leiste, wie AppKit, die Fensterliste und die Bedienungshilfen sie gerade zeigen. Hider
// entscheidet allein daraus; in den Prüfungen tritt das nachgebaute macOS an diese Stelle.

import AppKit

final class LiveBar: BarSensors {
    private let item: NSStatusItem
    private let defaults: UserDefaults
    /// Setzt AppDelegate bei jeder Fensteränderung des Strichs und bei jedem eigenen Auftrag.
    var dividerChanged: TimeInterval
    /// Tresens eigenes Menü ist offen (setzt AppDelegate). Zählt wie jedes andere Menü.
    var ownMenuOpen = false
    private var cachedIndicator: (time: TimeInterval, value: Indicator)?
    private var cachedNameEnd: (time: TimeInterval, value: CGFloat?)?

    init(item: NSStatusItem, defaults: UserDefaults) {
        self.item = item
        self.defaults = defaults
        dividerChanged = ProcessInfo.processInfo.systemUptime
    }

    /// Sekunden seit dem Systemstart. Läuft nicht rückwärts, wenn jemand die Uhr verstellt (mit
    /// `Date()` blieben Befehle und das Aufklappen per « so lange hängen).
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var divider: (frame: CGRect, visible: Bool)? {
        guard let window = item.button?.window else { return nil }
        return (window.frame, window.occlusionState.contains(.visible))
    }

    var screen: BarScreen? {
        guard let screen = item.button?.window?.screen ?? NSScreen.main else { return nil }
        return BarScreen(frame: screen.frame, notchLeft: screen.auxiliaryTopLeftArea?.width,
                         notchRight: screen.auxiliaryTopRightArea?.width)
    }

    var indicator: Indicator {
        // Innerhalb einer Entscheidung nur einmal bei MenuBarAgent fragen.
        if let cachedIndicator, now - cachedIndicator.time < 0.05 { return cachedIndicator.value }
        let value = MacOSRow.indicator
        cachedIndicator = (now, value)
        return value
    }

    /// Von der App, der die Menüleiste gerade gehört (nicht unbedingt die vorderste: Apps ohne eigene
    /// Menüleiste lassen die der vorigen stehen). Der größere Wert aus zwei Quellen, damit « nicht
    /// verschwindet, wenn eine davon zu kurz liegt:
    /// - gelesen über die Bedienungshilfen: das rechte Ende des App-Menüs;
    /// - geschätzt aus dem Namen in fetter Menüschrift: Der Name beginnt bei 43 pt, dahinter folgen
    ///   21 bis 23 pt (gemessen an 17 Apps). Zeigt eine App einen kürzeren Titel als ihren Namen
    ///   (Microsoft-Apps zeigen nur „PowerPoint“), fällt die Schätzung größer aus, also vorsichtiger.
    var appNameEnd: CGFloat? {
        if let cachedNameEnd, now - cachedNameEnd.time < 0.05 { return cachedNameEnd.value }
        let workspace = NSWorkspace.shared
        var value: CGFloat?
        if let app = workspace.menuBarOwningApplication ?? workspace.frontmostApplication {
            let left = item.button?.window?.screen?.frame.minX ?? 0
            let measured = MacOSRow.appMenuEnd(of: app).map { $0 - left }.flatMap { (40...800).contains($0) ? $0 : nil }
            let estimated = app.localizedName.map { name -> CGFloat in
                let font = NSFontManager.shared.convert(NSFont.menuBarFont(ofSize: 0), toHaveTrait: .boldFontMask)
                return 43 + (name as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 24
            }
            value = [measured, estimated].compactMap { $0 }.max()
        }
        cachedNameEnd = (now, value)
        return value
    }

    var autoHideSeconds: Double { defaults.double(forKey: "autoHideSeconds") }
    var overflowMargin: Double { defaults.double(forKey: "overflowMargin") }

    var mouseInMenuBar: Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return false }
        return mouse.y >= screen.frame.maxY - Self.barHeight(screen) - 2
    }

    var menuOpen: Bool {
        if ownMenuOpen { return true }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let me = Int(getpid())
        return list.contains {
            ($0[kCGWindowLayer as String] as? Int) == menuLevel && ($0[kCGWindowOwnerPID as String] as? Int) != me
        }
    }

    var panelOpen: Bool {
        guard let primary = NSScreen.screens.first, let list = Self.windows() else { return false }
        return NSScreen.screens.contains { screen in
            !Rules.menuBarPanels(screen: Self.windowListRect(screen, primary: primary), menuBarHeight: Self.barHeight(screen),
                                 windows: list, me: Int(getpid())).isEmpty
        }
    }

    var mouseInPanel: Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
              let primary = NSScreen.screens.first, let list = Self.windows() else { return false }
        return Rules.pointIsInMenuBarPanel(CGPoint(x: mouse.x, y: primary.frame.maxY - mouse.y),
                                           screen: Self.windowListRect(screen, primary: primary),
                                           menuBarHeight: Self.barHeight(screen), windows: list, me: Int(getpid()))
    }

    private static func windows() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    }

    private static func barHeight(_ screen: NSScreen) -> CGFloat {
        max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
    }

    /// Die Fensterliste rechnet von oben links des Hauptbildschirms, AppKit von unten links.
    private static func windowListRect(_ screen: NSScreen, primary: NSScreen) -> CGRect {
        CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY,
               width: screen.frame.width, height: screen.frame.height)
    }
}
