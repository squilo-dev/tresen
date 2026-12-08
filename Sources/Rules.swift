// Entscheidungen ohne Systemzugriff, damit tests/main.swift sie prüfen kann.

import CoreGraphics
import Foundation

enum Rules {
    /// Ist die andere Kopie älter als diese? Starten zwei gleichzeitig, darf nur die ältere
    /// beendet werden, sonst beenden sie sich gegenseitig. Gleichstand: kleinere Prozessnummer.
    /// Ohne Startzeit (Prozess schon beendet) gilt eine Kopie als die älteste, damit die
    /// Reihenfolge auch bei mehr als zwei Kopien eindeutig ist.
    static func isOlder(_ launch: Date?, pid: Int32, than myLaunch: Date?, myPid: Int32) -> Bool {
        let launch = launch ?? .distantPast, myLaunch = myLaunch ?? .distantPast
        return launch != myLaunch ? launch < myLaunch : pid < myPid
    }

    /// Steuerbefehl über „local.tresen.command“: nur bekannte Befehle, höchstens einer pro halbe
    /// Sekunde (jedes Programm kann senden). Zeiten in Sekunden seit dem Systemstart. nil = ignorieren.
    static func command(_ object: Any?, last: TimeInterval, now: TimeInterval) -> String? {
        guard let command = object as? String, ["hide", "show", "toggle", "log", "notch-demo"].contains(command),
              now - last >= 0.5 else { return nil }
        return command
    }

    /// Welcher Abstand gerade global gilt, aus den Werten von NSStatusItemSpacing und
    /// NSStatusItemSelectionPadding: 16 (wie Apple), wenn beide fehlen, sonst der gemeinsame
    /// Wert. nil bei fremden oder ungleichen Werten: Dann hat kein Eintrag ein Häkchen, und
    /// jede Wahl im Menü schreibt beide Werte neu.
    static func spacingPoints(spacing: Any?, padding: Any?) -> Int? {
        if spacing == nil && padding == nil { return 16 }
        guard let spacing = spacing as? Int, let padding = padding as? Int, spacing == padding else { return nil }
        return spacing
    }

    /// Dasselbe aus beiden globalen Bereichen. `read(key, anyHost)` liefert den Wert für diesen Mac
    /// (`defaults -currentHost write -g`) oder mit anyHost den allgemeinen (`defaults write -g`).
    /// Wie bei AppKit gilt der Wert für diesen Mac vor dem allgemeinen.
    static func spacingPoints(read: (_ key: String, _ anyHost: Bool) -> Any?) -> Int? {
        func value(_ key: String) -> Any? { read(key, false) ?? read(key, true) }
        return spacingPoints(spacing: value("NSStatusItemSpacing"), padding: value("NSStatusItemSelectionPadding"))
    }

    /// Breite des Platzhalters beim Verstecken: einen Tick breiter als der freie Platz, höchstens
    /// `limit` (siehe maxHiddenLength, auch nach dem Runden) und nie unter 1 pt (-1 und -2 sind bei
    /// NSStatusItem Sonderwerte). Der Rand aus den Einstellungen gilt nur von 0 bis 200 pt.
    static func hiddenLength(free: CGFloat, margin: Double, extra: CGFloat, limit: CGFloat) -> CGFloat {
        max(1, min((free + validMargin(margin) + extra).rounded(), limit.rounded(.down)))
    }

    /// Begrenzt schon `limit` die Breite? Dann ändert mehr Zusatzbreite nichts mehr.
    static func isCapped(free: CGFloat, margin: Double, extra: CGFloat, limit: CGFloat) -> Bool {
        free + validMargin(margin) + extra >= limit
    }

    /// Größte Breite des Platzhalters beim Verstecken; `right` ist der Platz rechts der Notch,
    /// `left` der links davon, `appNameEnd` das rechte Ende des Namens der aktiven App.
    /// - Nie so breit wie der ganze Platz rechts: Was dort nie passen kann, legt macOS allein in
    ///   den Überlauf, und die Icons links davon blieben sichtbar.
    /// - macOS zeigt seine Reihe zwischen dem Namen der aktiven App und der Notch. Ist der
    ///   Platzhalter dafür zu breit, blendet macOS « ganz aus, und die versteckten Icons wären
    ///   nicht mehr erreichbar. Gemessen unter macOS 27.2: höchstens Platz links minus Ende des
    ///   App-Namens minus 44 pt (Name endet bei 98 pt: 503; Finder, 105: 496;
    ///   Systemeinstellungen, 200: 401). Hier mit 6 pt Sicherheit; ohne Namen wie bei 200 pt.
    static func maxHiddenLength(right: CGFloat, left: CGFloat, appNameEnd: CGFloat?) -> CGFloat {
        min(right - 1, left - (appNameEnd ?? 200) - 50)
    }

    private static func validMargin(_ margin: Double) -> CGFloat {
        margin.isFinite ? CGFloat(max(0, min(200, margin))) : 12
    }

    /// Pause nach dem Aufgeben: 5 Minuten, nach jedem weiteren vergeblichen Versuch doppelt so lang,
    /// höchstens eine Stunde.
    static func retryPause(failures: Int) -> TimeInterval {
        min(3600, 300 * pow(2, Double(max(0, failures - 1))))
    }

    /// Pause, wenn macOS' Reihe offen blieb und Tresen sie nicht schließen konnte: 15 s, dann doppelt,
    /// höchstens eine Minute. Ein Menü, ein App-Wechsel oder « als zu gelesen beenden sie früher.
    static func rowRetryPause(waits: Int) -> TimeInterval {
        min(60, 15 * pow(2, Double(max(0, waits - 1))))
    }

    /// Bleibt ein versteckter Strich dieser Länge sicher rechts der Notch stehen? Er ist höchstens
    /// 16 pt breiter als seine Länge, und « braucht rechts der Notch 29,5 pt (docs/macos-menu-bar.md,
    /// Punkte 1 und 2). Dann drängt er nichts hinter «, und Verstecken ist zwecklos.
    static func staysRightOfNotch(length: CGFloat, free: CGFloat) -> Bool {
        length + 16 + 29.5 <= free
    }

    /// Loslassen folgt dem Drücken: Hat Tresen das Drücken einer Taste übernommen, bleiben ihre
    /// Wiederholungen und ihr Loslassen bei Tresen, sonst gehen sie an macOS.
    struct KeyFollow {
        private var taken: Set<Int> = []

        mutating func pressed(_ key: Int, taken didTake: Bool) {
            if didTake { taken.insert(key) } else { taken.remove(key) }
        }

        /// Gehört diese Wiederholung oder dieses Loslassen zu einem übernommenen Drücken?
        mutating func follow(_ key: Int, released: Bool) -> Bool {
            defer { if released { taken.remove(key) } }
            return taken.contains(key)
        }
    }

    /// Fenster anderer Apps, die über normalen Fenstern direkt unter der Menüleiste hängen, etwa
    /// das Popover eines Menüleisten-Icons. Koordinaten wie bei CGWindowListCopyWindowInfo
    /// (Ursprung oben links des Hauptbildschirms); `screen` ist der Bildschirm, `menuBarHeight`
    /// die Höhe seiner Menüleiste.
    static func menuBarPanels(screen: CGRect, menuBarHeight: CGFloat, windows: [[String: Any]], me: Int) -> [CGRect] {
        windows.compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer > 0,
                  (info[kCGWindowOwnerPID as String] as? Int) != me,
                  // Der Punkt für Mikrofon, Kamera oder Bildschirmaufnahme oben rechts gehört dem Window
                  // Server und ist kein Popover (docs/macos-menu-bar.md, Punkt 14).
                  (info[kCGWindowOwnerName as String] as? String) != "Window Server",
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            // Oben an der Menüleiste dieses Bildschirms und kein bildschirmbreites Overlay
            // (sonst würde nie versteckt).
            guard rect.intersects(screen), rect.minY <= screen.minY + menuBarHeight + 40,
                  rect.width < screen.width * 0.8 else { return nil }
            return rect
        }
    }

    /// Liegt der Punkt in einem solchen Fenster? `screen` ist der Bildschirm des Punkts.
    static func pointIsInMenuBarPanel(_ point: CGPoint, screen: CGRect, menuBarHeight: CGFloat,
                                      windows: [[String: Any]], me: Int) -> Bool {
        menuBarPanels(screen: screen, menuBarHeight: menuBarHeight, windows: windows, me: me)
            .contains { $0.contains(point) }
    }

    /// Zustand von macOS' Reihe links der Notch, gelesen an der Kennung des «-Knopfs
    /// (MenuBarAgent, über die Bedienungshilfen). nil: Knopf nicht gefunden oder unbekannt.
    enum RowState { case open, closed }

    static func macOSRow(identifier: String?) -> RowState? {
        switch identifier {
        case "menu-bar-overflow-indicator-expanded": .open
        case "menu-bar-overflow-indicator": .closed
        default: nil
        }
    }

    /// Hat macOS seine Reihe selbst geschlossen? Nach einem Klick auf « steht sie offen, und
    /// macOS schließt sie, sobald etwas anderes benutzt wird. Zählt nur, wenn sie seit dem
    /// Zeigen offen war; ein unlesbarer Zustand (nil) ändert nichts.
    struct RowFollow {
        private var sawOpen = false

        mutating func closedByMacOS(_ row: RowState?) -> Bool {
            if row == .open { sawOpen = true }
            guard sawOpen, row == .closed else { return false }
            sawOpen = false
            return true
        }
    }
}
