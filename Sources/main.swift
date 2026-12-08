// Tresen – schlanker Menüleisten-Verstecker für macOS 27 (Bartender-Ersatz).
//
// macOS 27 legt Icons, die rechts neben der Notch keinen Platz finden, selbst
// hinter sein «-Symbol (MenuBarAgent). Tresen nutzt das mit einem einzigen
// eigenen Icon, dem Platzhalter, der direkt links von den sichtbaren Icons steht:
//
// Versteckt: Der Platzhalter ist einen Tick breiter als der freie Platz bis
//   zur Notch. Er passt nicht mehr hin, also legt macOS ihn und alle Icons links
//   davon hinter «. Das « steht damit direkt neben den sichtbaren Icons.
// Klick auf «: macOS klappt seine Reihe auf, der Platzhalter taucht darin auf.
//   Tresen merkt das und schrumpft sofort auf einen schmalen Strich. Dann haben
//   die versteckten Icons wieder Platz und erscheinen rechts in der Leiste.
// Nach ein paar Sekunden ohne Maus in der Menüleiste wird wieder versteckt.
//   Steht macOS' Reihe dann noch offen (weil nicht alles rechts hinpasste), schließt
//   Tresen sie mit; schließt macOS sie zuerst, versteckt Tresen gleich mit.
//
// Sortieren: wenn alles gezeigt wird, Icons mit ⌘ links (versteckt) oder
// rechts (sichtbar) vom Strich ablegen.
//
// Hinweis: Der 10 000-pt-Trick älterer Tools schiebt unter macOS 27 nichts mehr
// weg; macOS legt dann nur das breite Icon selbst in den Überlauf.

import AppKit
import os
import ServiceManagement

private let spacerName = "tresen.separator"

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Mode { case hidden, shown }

    private var spacer: NSStatusItem!
    private var mode: Mode = .shown
    private var timer: Timer?
    private var idleSeconds = 0.0
    /// Beim ersten Start offen bleiben, bis der Nutzer selbst versteckt.
    private var holdOpen = false
    /// Nach dem Aufgeben erst später wieder automatisch verstecken (oder nach Bildschirmwechsel/Aufwachen).
    private var pausedUntil: TimeInterval?
    /// Vergebliche Versuche seit dem letzten echten Verstecken; jede Pause wird doppelt so lang.
    private var failedRetries = 0
    /// Begrenzte schon der ganze Platz rechts der Notch die letzte Breite? Dann hilft mehr nichts.
    private var lastHideCapped = false
    private var lastCommand = -TimeInterval.infinity
    /// Nach einem Bildschirmwechsel wieder verstecken, sobald Maus und Menüs weg sind.
    private var rehidePending = false
    /// Seit wann der Platzhalter im Überlauf liegt (also wirklich versteckt ist).
    private var hiddenSince: TimeInterval?
    private var lastHide = -TimeInterval.infinity
    /// Folgt macOS' Reihe links der Notch: Schließt macOS sie selbst, versteckt Tresen mit.
    private var rowFollow = Rules.RowFollow()
    private var rowClosed = false
    private var indicatorCheck: DispatchWorkItem?
    /// Zeit für alle Abstände oben: Sekunden seit dem Systemstart. Läuft nicht rückwärts, wenn
    /// jemand die Uhr verstellt (mit `Date()` blieben Befehle und das Aufklappen per « so lange hängen).
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// Zusatzbreite, falls der Platzhalter trotz Messung noch rechts hineinpasst.
    private var extra: CGFloat = 0
    private let defaults = UserDefaults.standard
    private let hud = NotchHUD()
    private let events = SystemEvents()

    private var autoHideSeconds: Double {
        get { defaults.double(forKey: "autoHideSeconds") }
        set { defaults.set(newValue, forKey: "autoHideSeconds") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Nur eine Kopie: Die neueste gewinnt (z. B. nach einem Update aus dem Download-Ordner).
        // Nur ältere beenden, sonst beenden sich zwei gleichzeitig gestartete gegenseitig.
        // Startzeit vom Kernel: `launchDate` fehlt bei Kopien, die nicht über LaunchServices starten.
        if let id = Bundle.main.bundleIdentifier {
            let me = NSRunningApplication.current, myPid = ProcessInfo.processInfo.processIdentifier
            let myStart = Processes.started(pid: myPid)
            for other in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where other != me && Rules.isOlder(Processes.started(pid: other.processIdentifier), pid: other.processIdentifier,
                                               than: myStart, myPid: myPid) {
                other.terminate()
                // Hängt die alte Kopie (z. B. an einem offenen Dialog), nach drei Sekunden hart beenden.
                afterDelay(3) { if !other.isTerminated { other.forceTerminate() } }
            }
        }
        var initial: [String: Any] = ["autoHideSeconds": 10.0, "overflowMargin": 12.0]
        for kind in NotchEventKind.allCases { initial[kind.defaultsKey] = true }
        defaults.register(defaults: initial)
        // Frühere Versionen haben die Wahl gespeichert und bei jedem Start neu gesetzt.
        defaults.removeObject(forKey: "itemSpacing")
        startNotchEvents()

        spacer = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        spacer.autosaveName = spacerName
        spacer.isVisible = true
        if let button = spacer.button {
            // Auch versteckt (ohne Bild) braucht der Platzhalter einen Namen für VoiceOver.
            button.setAccessibilityLabel(tr("Tresen-Trenner", "Tresen divider"))
            button.target = self
            button.action = #selector(spacerClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.image = Self.separatorImage()
        }

        // Sofort reagieren, wenn macOS den Platzhalter ein- oder ausblendet.
        if let window = spacer.button?.window {
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.check()
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.pausedUntil = nil
            guard self.mode == .hidden else { return }
            self.rehidePending = true
            self.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                // Nicht unter der Maus oder einem offenen Menü wegziehen; dann holt tick()
                // das nach, auch wenn automatisches Verstecken aus ist.
                guard let self, !self.mouseIsInMenuBar(), !self.aMenuIsOpen() else { return }
                self.hide()
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.pausedUntil = nil }
        // Mit dem Namen der aktiven App ändert sich der Platz für macOS' Reihe (siehe Rules.maxHiddenLength).
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            if self?.mode == .hidden { self?.verifyIndicatorSoon() }
        }

        // Fernsteuerung für Skripte und Kurzbefehle (siehe command(_:)). Sofort zustellen: Sonst hält
        // macOS die Befehle zurück, sobald Tresen einmal aktiv war (etwa für einen Dialog).
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(command(_:)), name: .init("local.tresen.command"), object: nil,
            suspensionBehavior: .deliverImmediately)

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        timer?.tolerance = 0.2

        if !defaults.bool(forKey: "onboarded") {
            defaults.set(true, forKey: "onboarded")
            holdOpen = true
            show()
            // Erst die Anleitung, danach (nicht gleichzeitig) die Frage nach den Bedienungshilfen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.showHelp()
                self?.askAccessibilityOnce()
            }
        } else {
            show()
            // Kurz warten, bis die Leiste den Strich platziert hat, dann messen und verstecken. Steht der
            // Strich auf einem Bildschirm ohne Notch (zugeklappt am Monitor), holt tick() das nach, sobald
            // er wieder neben der Notch steht, auch wenn automatisches Verstecken aus ist.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, !self.hide(), !self.spacerIsOnNotchScreen() else { return }
                self.rehidePending = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.askAccessibilityOnce() }
        }
    }

    // MARK: - Abstände der Icons

    /// Abstand zwischen den Menüleisten-Icons anderer Apps. AppKit liest die
    /// globalen Werte NSStatusItemSpacing und NSStatusItemSelectionPadding (zuerst
    /// ByHost, sonst ohne -currentHost geschriebene) beim Start jeder App; ein Icon ist
    /// so breit wie sein Bild plus dieser Wert.
    /// Apples eigene Symbole (WLAN, Akku, Uhr …) setzt MenuBarAgent unter macOS 27
    /// mit fest eingebauten 16 pt Abstand. Ohne beide Werte nimmt AppKit ebenfalls
    /// 16; „Wie Apple“ entfernt beide Werte, dann stehen alle Icons gleich weit.
    /// Tresen ändert die Werte nur, wenn im Menü ein Abstand gewählt wird.
    private enum Spacing: Int { case tight = 3, medium = 8, system = 16 }

    /// Was gerade global gilt; nil bei fremden Werten (dann kein Häkchen, und „Wie Apple“ räumt auf).
    private var spacing: Spacing? {
        Rules.spacingPoints { key, anyHost in
            CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
                                   anyHost ? kCFPreferencesAnyHost : kCFPreferencesCurrentHost)
        }.flatMap(Spacing.init(rawValue:))
    }

    /// Gibt false zurück, wenn macOS die Werte nicht gespeichert hat.
    private func applySpacing(_ spacing: Spacing) -> Bool {
        // „Wie Apple“ entfernt beide Werte, auch ohne -currentHost geschriebene (AppKit nimmt dann 16).
        let value: CFNumber? = spacing == .system ? nil : spacing.rawValue as CFNumber
        for key in ["NSStatusItemSpacing", "NSStatusItemSelectionPadding"] {
            CFPreferencesSetValue(key as CFString, value, kCFPreferencesAnyApplication,
                                  kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            if spacing == .system {
                CFPreferencesSetValue(key as CFString, nil, kCFPreferencesAnyApplication,
                                      kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            }
        }
        let savedHere = CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        let savedAll = spacing != .system
            || CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return savedHere && savedAll
    }

    @objc private func setSpacing(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int, let new = Spacing(rawValue: raw), new != spacing else { return }
        let alert = NSAlert()
        if applySpacing(new) {
            alert.messageText = tr("Abstand geändert", "Spacing Changed")
            alert.informativeText = tr("Jede App übernimmt den neuen Abstand erst beim nächsten Start. Am einfachsten: einmal ab- und wieder anmelden.",
                                       "Each app picks up the new spacing the next time it starts. Easiest: log out and back in.")
        } else {
            alert.messageText = tr("Der Abstand konnte nicht gespeichert werden.", "The spacing couldn’t be saved.")
            alert.informativeText = tr("macOS hat die Einstellung nicht übernommen. Bitte noch einmal versuchen.",
                                       "macOS didn’t accept the setting. Please try again.")
        }
        NSApp.activate()
        alert.runModal()
    }

    // MARK: - Notch-Anzeigen

    private func startNotchEvents() {
        events.show = { [weak self] in self?.hud.show($0) }
        events.isEnabled = { [weak self] in self?.defaults.bool(forKey: $0.defaultsKey) ?? false }
        events.start()
    }

    /// Einmal pro Version nach der Erlaubnis fragen, danach nur noch über das Menü. Jede neue
    /// Version hat eine neue Ad-hoc-Signatur, die alte Erlaubnis gilt dann nicht mehr.
    private func askAccessibilityOnce() {
        // Nur fragen, wenn die Erlaubnis überhaupt gebraucht wird.
        guard !events.hasKeyAccess, events.isEnabled(.volume) || events.isEnabled(.brightness) else { return }
        let build = Self.buildIdentity
        guard defaults.string(forKey: "notch.askedAccessibilityBuild") != build else { return }
        defaults.set(build, forKey: "notch.askedAccessibilityBuild")
        defaults.removeObject(forKey: "notch.askedAccessibility")
        events.requestAccessibility()
    }

    /// Version, Build und Zeitpunkt des Programms: ändert sich mit jedem Release und jedem Neubau.
    private static var buildIdentity: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let built = (try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(info["CFBundleShortVersionString"] ?? "?")-\(info["CFBundleVersion"] ?? "?")-\(Int(built))"
    }

    @objc private func toggleNotchEvent(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = NotchEventKind(rawValue: raw) else { return }
        defaults.set(!defaults.bool(forKey: kind.defaultsKey), forKey: kind.defaultsKey)
        events.updateTap()
    }

    @objc private func allowAccessibility() {
        events.requestAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func notchPreview() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.events.demo() }
    }

    // MARK: - Zeigen und Verstecken

    private func show() {
        mode = .shown
        idleSeconds = 0
        spacer.button?.image = Self.separatorImage()
        spacer.button?.toolTip = tr("Tresen: Icons links vom Strich werden versteckt (Klick: Menü)",
                                     "Tresen: icons left of the divider are hidden (click for menu)")
        spacer.length = NSStatusItem.variableLength
        rowFollow = Rules.RowFollow()
        rowClosed = false
        logState("show")
    }

    /// Gibt false zurück, wenn gerade nicht gemessen werden kann.
    @discardableResult
    private func hide() -> Bool {
        holdOpen = false
        // Schon versteckt: nicht neu messen. Direkt nach dem Verstecken steht der Strich noch kurz an
        // seinem alten Platz, aber schon in voller Breite. Eine Messung dann ergäbe fast den ganzen
        // Platz rechts der Notch, und bei so viel Breite blendet macOS « aus.
        guard mode == .shown else { return true }
        guard let window = spacer.button?.window, let screen = window.screen ?? NSScreen.main else { return false }
        // Ohne Notch fehlt die Grenze, an der macOS die Icons in den Überlauf legt.
        guard screen.auxiliaryTopRightArea != nil else { return false }
        // Messen geht nur, solange der Platzhalter rechts in der Leiste steht.
        let frame = window.frame
        guard window.occlusionState.contains(.visible), !isInRevealRow(frame, on: screen) else { return false }
        let free = frame.maxX - leftLimit(on: screen)
        let right = screen.frame.maxX - leftLimit(on: screen)
        let limit = Rules.maxHiddenLength(right: right, left: screen.auxiliaryTopLeftArea?.width ?? right)
        mode = .hidden
        rehidePending = false
        pausedUntil = nil
        hiddenSince = nil
        lastHide = now
        rowFollow = Rules.RowFollow()
        rowClosed = false
        // Steht macOS' Reihe noch offen (nach einem Klick auf «), zuerst schließen. Sonst landen
        // der Strich und die Icons darin links der Notch statt hinter «.
        if MacOSRow.close() { logState("Reihe geschlossen") }
        spacer.button?.image = nil
        spacer.button?.toolTip = nil
        let margin = defaults.double(forKey: "overflowMargin")
        spacer.length = Rules.hiddenLength(free: free, margin: margin, extra: extra, limit: limit)
        lastHideCapped = Rules.isCapped(free: free, margin: margin, extra: extra, limit: limit)
        logState("hide")
        verifyIndicatorSoon()
        return true
    }

    /// Ohne macOS' « wären die versteckten Icons und der Strich nicht mehr erreichbar, etwa wenn
    /// vorne eine App mit sehr langem Namen steht. Kurz nach dem Verstecken und nach jedem
    /// App-Wechsel nachsehen (zweimal, falls macOS gerade umbaut); fehlt «, alles zeigen und
    /// später neu versuchen.
    private func verifyIndicatorSoon() {
        indicatorCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .hidden, MacOSRow.indicatorIsMissing else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.mode == .hidden, MacOSRow.indicatorIsMissing else { return }
                self.logState("« fehlt")
                self.failedRetries += 1
                self.show()
                self.pausedUntil = self.now + Rules.retryPause(failures: self.failedRetries)
            }
        }
        indicatorCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Wird bei jeder Fensteränderung des Platzhalters und jede Sekunde aufgerufen.
    /// Distributed Notification "local.tresen.command" mit Objekt "hide", "show", "toggle", "log"
    /// oder "notch-demo". Jedes Programm kann das senden, deshalb hier nichts, was dauerhaft etwas
    /// ändert, und höchstens ein Befehl pro halbe Sekunde.
    @objc private func command(_ note: Notification) {
        guard let command = Rules.command(note.object, last: lastCommand, now: now) else { return }
        lastCommand = now
        switch command {
        case "hide": hide()
        case "show": show()
        case "toggle": if mode == .hidden { show() } else { hide() }
        case "log": logState("log")
        default: events.demo()
        }
    }

    private func check() {
        guard mode == .hidden, let window = spacer.button?.window,
              let screen = window.screen ?? NSScreen.main else { return }
        guard window.occlusionState.contains(.visible) else {
            if hiddenSince == nil {
                hiddenSince = now
                failedRetries = 0
            }
            return
        }
        // Steht der Strich jetzt auf einem Bildschirm ohne Notch (z. B. die aktive Menüleiste ist
        // auf einen Monitor gewechselt): alles zeigen, bis er wieder neben der Notch steht.
        guard screen.auxiliaryTopRightArea != nil else {
            logState("ohne Notch")
            extra = 0
            rehidePending = true
            show()
            return
        }
        let fitsRightOfNotch = window.frame.minX >= leftLimit(on: screen) - 1
        if !fitsRightOfNotch {
            // Nutzer hat « geklickt: macOS zeigt seine Reihe, der Platzhalter ist
            // darin (oder mitten in der Einblend-Animation). Nur reagieren, wenn er
            // vorher wirklich versteckt war; direkt nach dem eigenen Verstecken kann
            // macOS seine Reihe noch offen haben (sonst Endlosschleife).
            if let since = hiddenSince, now - since > 0.6 {
                logState("reveal erkannt")
                extra = 0
                show()
            } else if hiddenSince == nil, MacOSRow.close() {
                // Seit dem Verstecken nie hinter «, sondern gleich in macOS' offener Reihe gelandet.
                logState("Reihe geschlossen")
            }
        } else if now - lastHide > 0.5 {
            guard extra < 400, !lastHideCapped else {
                // Hilft alles nicht: sichtbar lassen und später einmal mit derselben Breite neu
                // versuchen (erst nach 5 Minuten, dann immer seltener, oder nach Bildschirmwechsel
                // und Aufwachen), statt jedes Mal wieder bei 0 anzufangen und zu flackern.
                logState("gebe auf")
                failedRetries += 1
                show()
                pausedUntil = now + Rules.retryPause(failures: failedRetries)
                return
            }
            // Passt trotz Messung rechts hinein (z. B. ist ein sichtbares Icon
            // verschwunden): schmal machen, neu messen, etwas breiter verstecken.
            extra = min(extra + 20, 400)
            logState("passt noch rein")
            show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.hide() }
        }
    }

    private func tick() {
        check()
        // Ohne Notch-Bildschirm kann nicht versteckt werden: dann auch die Fensterliste nicht abfragen.
        guard spacerIsOnNotchScreen() else { return }
        if rehidePending, mode == .shown, !mouseIsInMenuBar(), !aMenuIsOpen(), !mouseIsInMenuBarPanel() {
            hide()
            return
        }
        guard mode == .shown, !holdOpen, autoHideSeconds > 0, pausedUntil.map({ now >= $0 }) ?? true else { return }
        // Hat macOS seine Reihe links der Notch selbst geschlossen (etwa weil ein Menü aufging),
        // auch die rechte Seite verstecken, sobald nichts mehr benutzt wird, statt erst nach der
        // ganzen Wartezeit.
        if rowFollow.closedByMacOS(MacOSRow.state) {
            rowClosed = true
            logState("Reihe von macOS geschlossen")
        }
        // Nicht verstecken, solange die Maus in der Menüleiste oder im Popover eines Icons ist
        // oder ein Menü offen steht: Sonst rückt das Icon weg, an dem das Popover hängt.
        if mouseIsInMenuBar() || aMenuIsOpen() || mouseIsInMenuBarPanel() {
            idleSeconds = 0
            return
        }
        idleSeconds += 1
        // Vorzeitig nur, wenn auch kein Popover eines Icons mehr offen ist, selbst ohne Maus darin.
        let followRow = rowClosed && !aMenuBarPanelIsOpen()
        // Geht es gerade nicht (z. B. steht der Strich hinter «), erst nach der nächsten Wartezeit
        // wieder versuchen statt jede Sekunde.
        if idleSeconds >= autoHideSeconds || followRow, !hide() {
            idleSeconds = 0
            rowClosed = false
        }
    }

    private func spacerIsOnNotchScreen() -> Bool {
        (spacer.button?.window?.screen ?? NSScreen.main)?.auxiliaryTopRightArea != nil
    }

    /// Rechter Rand der Notch. Über die Breiten gerechnet (die Flächen liegen an den
    /// Bildschirmrändern), damit es auch neben einem zweiten Bildschirm stimmt.
    private func leftLimit(on screen: NSScreen) -> CGFloat {
        guard let right = screen.auxiliaryTopRightArea else { return screen.frame.midX }
        return screen.frame.maxX - right.width
    }

    /// Liegt der Platzhalter in macOS' aufgeklappter Reihe links der Notch?
    private func isInRevealRow(_ frame: NSRect, on screen: NSScreen) -> Bool {
        if let left = screen.auxiliaryTopLeftArea { return frame.maxX <= screen.frame.minX + left.width + 1 }
        return frame.maxX < screen.frame.midX
    }

    private func mouseIsInMenuBar() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return false }
        let barHeight = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
        return mouse.y >= screen.frame.maxY - barHeight - 2
    }

    /// Steht irgendwo unter einer Menüleiste ein Popover oder Panel eines Icons offen?
    private func aMenuBarPanelIsOpen() -> Bool {
        guard let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        let top = primary.frame.maxY
        return NSScreen.screens.contains { screen in
            let frame = CGRect(x: screen.frame.minX, y: top - screen.frame.maxY,
                               width: screen.frame.width, height: screen.frame.height)
            let barHeight = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
            return !Rules.menuBarPanels(screen: frame, menuBarHeight: barHeight, windows: list, me: Int(getpid())).isEmpty
        }
    }

    /// Maus in einem Fenster, das ein Menüleisten-Icon geöffnet hat (Popover oder Panel).
    private func mouseIsInMenuBarPanel() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
              let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        // Die Fensterliste rechnet von oben links des Hauptbildschirms, AppKit von unten links.
        let top = primary.frame.maxY
        let frame = CGRect(x: screen.frame.minX, y: top - screen.frame.maxY,
                           width: screen.frame.width, height: screen.frame.height)
        let barHeight = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
        return Rules.pointIsInMenuBarPanel(CGPoint(x: mouse.x, y: top - mouse.y), screen: frame,
                                           menuBarHeight: barHeight, windows: list, me: Int(getpid()))
    }

    private func aMenuIsOpen() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let me = Int(getpid())
        return list.contains {
            ($0[kCGWindowLayer as String] as? Int) == menuLevel && ($0[kCGWindowOwnerPID as String] as? Int) != me
        }
    }

    private static let log = Logger(subsystem: "local.tresen", category: "state")

    /// Ins macOS-Log (Konsole), nur mit `defaults write local.tresen debug -bool true`.
    private func logState(_ event: String) {
        guard defaults.bool(forKey: "debug"), let window = spacer.button?.window else { return }
        let line = String(format: "%@ mode=%@ length=%.0f extra=%.0f frame=%@ occl=%d", event,
                          mode == .hidden ? "hidden" : "shown", spacer.length, extra,
                          NSStringFromRect(window.frame), window.occlusionState.contains(.visible) ? 1 : 0)
        Self.log.notice("\(line, privacy: .public)")
    }

    // MARK: - Menü

    @objc private func spacerClicked() {
        let menu = NSMenu()
        menu.delegate = self

        let hideNow = NSMenuItem(title: tr("Icons jetzt verstecken", "Hide Icons Now"), action: #selector(hideFromMenu), keyEquivalent: "")
        hideNow.target = self
        menu.addItem(hideNow)
        menu.addItem(.separator())

        let autoHide = NSMenuItem(title: tr("Automatisch verstecken", "Auto-Hide"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (title, seconds) in [(tr("Nach 5 Sekunden", "After 5 Seconds"), 5.0), (tr("Nach 10 Sekunden", "After 10 Seconds"), 10),
                               (tr("Nach 30 Sekunden", "After 30 Seconds"), 30), (tr("Nach 1 Minute", "After 1 Minute"), 60),
                               (tr("Nie", "Never"), 0)] {
            let entry = NSMenuItem(title: title, action: #selector(setAutoHide(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = seconds
            entry.state = autoHideSeconds == seconds ? .on : .off
            sub.addItem(entry)
        }
        autoHide.submenu = sub
        menu.addItem(autoHide)

        let spacingItem = NSMenuItem(title: tr("Abstand der Icons", "Icon Spacing"), action: nil, keyEquivalent: "")
        let spacingMenu = NSMenu()
        for (title, value) in [(tr("Wie Apple (16 pt)", "Like Apple (16 pt)"), Spacing.system), (tr("Mittel", "Medium"), .medium),
                              (tr("Eng", "Tight"), .tight)] {
            let entry = NSMenuItem(title: title, action: #selector(setSpacing(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = value.rawValue
            entry.state = spacing == value ? .on : .off
            spacingMenu.addItem(entry)
        }
        spacingMenu.addItem(.separator())
        let note = NSMenuItem(title: tr("Apples Symbole (WLAN, Akku, Uhr …) haben immer 16 pt",
                                     "Apple’s icons (Wi-Fi, battery, clock and more) always use 16 pt"), action: nil, keyEquivalent: "")
        note.isEnabled = false
        spacingMenu.addItem(note)
        spacingItem.submenu = spacingMenu
        menu.addItem(spacingItem)

        let notchItem = NSMenuItem(title: tr("Notch-Anzeigen", "Notch Displays"), action: nil, keyEquivalent: "")
        let notchMenu = NSMenu()
        for kind in NotchEventKind.allCases {
            let entry = NSMenuItem(title: kind.title, action: #selector(toggleNotchEvent(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = kind.rawValue
            entry.state = defaults.bool(forKey: kind.defaultsKey) ? .on : .off
            notchMenu.addItem(entry)
        }
        notchMenu.addItem(.separator())
        if !events.hasKeyAccess {
            let allow = NSMenuItem(title: tr("Für Lautstärke und Helligkeit: Bedienungshilfen erlauben …",
                                      "Allow Accessibility for Volume and Brightness…"),
                                   action: #selector(allowAccessibility), keyEquivalent: "")
            allow.target = self
            notchMenu.addItem(allow)
        } else if events.keysUnavailable {
            let hint = NSMenuItem(title: tr("Medientasten nicht verfügbar (Tresen neu starten)",
                                         "Media Keys Unavailable (Restart Tresen)"), action: nil, keyEquivalent: "")
            hint.isEnabled = false
            notchMenu.addItem(hint)
        }
        let preview = NSMenuItem(title: tr("Vorschau zeigen", "Show Preview"), action: #selector(notchPreview), keyEquivalent: "")
        preview.target = self
        notchMenu.addItem(preview)
        notchItem.submenu = notchMenu
        menu.addItem(notchItem)

        let login = NSMenuItem(title: tr("Beim Anmelden starten", "Launch at Login"), action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .mixed
        default: .off
        }
        menu.addItem(login)

        let help = NSMenuItem(title: tr("So funktioniert’s …", "How It Works…"), action: #selector(showHelp), keyEquivalent: "")
        help.target = self
        menu.addItem(help)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: tr("Tresen beenden", "Quit Tresen"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        spacer.menu = menu
        spacer.button?.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        // Menü wieder lösen, damit der nächste Klick es frisch aufbaut.
        spacer.menu = nil
    }

    @objc private func hideFromMenu() {
        // Erst nachdem das Menü zu ist, sonst stimmt die Messung nicht.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            self.extra = 0
            if !self.hide() { self.explainCannotHide() }
        }
    }

    /// Verstecken geht nur, wenn der Strich rechts neben der Notch steht. Nach der ersten
    /// Installation steht er oft ganz links, also selbst hinter «.
    private func explainCannotHide() {
        let alert = NSAlert()
        if let screen = spacer.button?.window?.screen, screen.auxiliaryTopRightArea == nil {
            alert.messageText = tr("Hier gibt es keine Notch.", "This display has no notch.")
            alert.informativeText = tr("Tresen versteckt Icons nur auf dem eingebauten Bildschirm mit Notch. Auf anderen Bildschirmen bleiben alle Icons sichtbar.",
                                       "Tresen only hides icons on a built-in display with a notch. On other displays, all icons stay visible.")
            NSApp.activate()
            alert.runModal()
            return
        }
        alert.messageText = tr("Der Strich steht nicht rechts neben der Notch.", "The divider isn’t right of the notch.")
        alert.informativeText = tr("Tresen kann nur verstecken, wenn der Strich rechts neben der Notch in der Menüleiste steht. Auf « klicken und den Strich mit gedrückter ⌘-Taste nach rechts neben die Notch ziehen.",
                                   "Tresen can only hide icons while the divider sits in the menu bar right of the notch. Click «, then hold ⌘ and drag the divider to the right of the notch.")
        NSApp.activate()
        alert.runModal()
    }

    @objc private func setAutoHide(_ sender: NSMenuItem) {
        autoHideSeconds = (sender.representedObject as? Double) ?? 10
        idleSeconds = 0
        pausedUntil = nil
    }

    @objc private func toggleLoginItem() {
        // Wartet auf Freigabe in den Systemeinstellungen: dorthin statt erneut anzumelden.
        if SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = tr("Das Anmeldeobjekt konnte nicht geändert werden.", "The login item couldn’t be changed.")
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
        }
    }

    @objc private func showHelp() {
        let alert = NSAlert()
        alert.messageText = tr("So funktioniert Tresen", "How Tresen Works")
        alert.informativeText = tr("""
        Alle Icons links vom Tresen-Strich sind versteckt, alle rechts davon bleiben sichtbar.

        Versteckte Icons zeigen: auf « klicken. Sie erscheinen dann direkt in der Leiste, zusammen mit dem Strich. Nach ein paar Sekunden ohne Maus in der Menüleiste wird wieder versteckt.

        Sortieren: solange alles gezeigt wird, mit gedrückter ⌘-Taste Icons links (versteckt) oder rechts (sichtbar) vom Strich ablegen.

        Klick auf den Strich: Menü mit „Icons jetzt verstecken“, Zeit fürs automatische Verstecken, Abstand, Notch-Anzeigen, Autostart und Beenden.

        Notch: Bei Lautstärke, Helligkeit, Strom an/ab, vollem oder niedrigem Akku und Stromsparmodus geht die Notch kurz auf. Für Lautstärke und Helligkeit übernimmt Tresen die Tasten selbst (dafür braucht es die Bedienungshilfen). Mit ⌥ öffnen die Tasten wie gewohnt die Einstellungen, mit ⌥⇧ gibt es feine Schritte.
        """, """
        Icons to the left of the Tresen divider are hidden, everything to its right stays visible.

        Show hidden icons: click «. They appear right in the menu bar, together with the divider. After a few seconds without the mouse in the menu bar, they are hidden again.

        Arrange: while everything is shown, hold ⌘ and drag icons to the left (hidden) or right (visible) of the divider.

        Click the divider for the menu: hide icons now, auto-hide delay, icon spacing, notch displays, launch at login, and quit.

        Notch: volume, brightness, power connected or disconnected, battery full or low, and Low Power Mode briefly open the notch. For volume and brightness, Tresen handles the keys itself (this needs Accessibility access). With ⌥ the keys open System Settings as usual; ⌥⇧ gives fine steps.
        """)
        NSApp.activate()
        alert.runModal()
    }

    @objc private func quit() {
        spacer.length = NSStatusItem.variableLength
        NSApp.terminate(nil)
    }

    // MARK: - Grafik

    private static func separatorImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 6, height: 16), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.midX - 0.75, y: 1, width: 1.5, height: rect.height - 2),
                         xRadius: 0.75, yRadius: 0.75).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = tr("Tresen-Trenner", "Tresen divider")
        return image
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
