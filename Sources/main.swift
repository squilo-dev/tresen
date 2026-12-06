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
//
// Sortieren: wenn alles gezeigt wird, Icons mit ⌘ links (versteckt) oder
// rechts (sichtbar) vom Strich ablegen.
//
// Hinweis: Der 10 000-pt-Trick älterer Tools schiebt unter macOS 27 nichts mehr
// weg; macOS legt dann nur das breite Icon selbst in den Überlauf.

import AppKit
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
    /// Seit wann der Platzhalter im Überlauf liegt (also wirklich versteckt ist).
    private var hiddenSince: Date?
    private var lastHide = Date.distantPast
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
        var initial: [String: Any] = ["autoHideSeconds": 10.0, "overflowMargin": 12.0]
        for kind in NotchEventKind.allCases { initial[kind.defaultsKey] = true }
        defaults.register(defaults: initial)
        // Globale Abstandswerte nur anfassen, wenn sie im Tresen-Menü gewählt wurden.
        if let raw = defaults.string(forKey: "itemSpacing"), let chosen = Spacing(rawValue: raw) {
            applySpacing(chosen)
        }
        startNotchEvents()

        spacer = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        spacer.autosaveName = spacerName
        spacer.isVisible = true
        if let button = spacer.button {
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
            guard let self, self.mode == .hidden else { return }
            self.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.hide() }
        }

        // Fernsteuerung für Skripte und Kurzbefehle: Distributed Notification
        // "local.tresen.command" mit Objekt "hide", "show", "login", "log" oder "notch-demo".
        DistributedNotificationCenter.default().addObserver(
            forName: .init("local.tresen.command"), object: nil, queue: .main
        ) { [weak self] note in
            guard let self else { return }
            switch note.object as? String {
            case "hide": self.hide()
            case "show": self.show()
            case "log": self.logState("log")
            case "login": try? SMAppService.mainApp.register()
            case "notch-demo": self.events.demo()
            default: self.mode == .hidden ? self.show() : self.hide()
            }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }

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
            // Kurz warten, bis die Leiste den Strich platziert hat, dann messen und verstecken.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.hide() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.askAccessibilityOnce() }
        }
    }

    // MARK: - Abstände der Icons

    /// Abstand zwischen den Menüleisten-Icons anderer Apps. AppKit liest die
    /// globalen (ByHost) Werte NSStatusItemSpacing und NSStatusItemSelectionPadding
    /// beim Start jeder App; ein Icon ist so breit wie sein Bild plus dieser Wert.
    /// Apples eigene Symbole (WLAN, Akku, Uhr …) setzt MenuBarAgent unter macOS 27
    /// mit fest eingebauten 16 pt Abstand. Ohne beide Werte nimmt AppKit ebenfalls
    /// 16; „Wie Apple“ entfernt beide Werte, dann stehen alle Icons gleich weit.
    /// Tresen ändert die Werte nur, wenn im Menü ein Abstand gewählt wird.
    private enum Spacing: String { case tight, medium, system }

    /// Was gerade gilt: die Wahl im Menü, sonst der vorhandene globale Wert.
    private var spacing: Spacing? {
        if let raw = defaults.string(forKey: "itemSpacing") { return Spacing(rawValue: raw) }
        let current = CFPreferencesCopyValue("NSStatusItemSpacing" as CFString, kCFPreferencesAnyApplication,
                                             kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? Int
        switch current {
        case nil: return .system
        case 8: return .medium
        case 3: return .tight
        default: return nil
        }
    }

    private func applySpacing(_ spacing: Spacing) {
        let value: CFNumber? = switch spacing {
        case .tight: 3 as CFNumber
        case .medium: 8 as CFNumber
        case .system: nil
        }
        for key in ["NSStatusItemSpacing", "NSStatusItemSelectionPadding"] {
            CFPreferencesSetValue(key as CFString, value, kCFPreferencesAnyApplication,
                                  kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        }
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }

    @objc private func setSpacing(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let new = Spacing(rawValue: raw), new != spacing else { return }
        defaults.set(new.rawValue, forKey: "itemSpacing")
        applySpacing(new)
        let alert = NSAlert()
        alert.messageText = tr("Abstand geändert", "Spacing changed")
        alert.informativeText = tr("Jede App übernimmt den neuen Abstand erst beim nächsten Start. Am einfachsten: einmal ab- und wieder anmelden.",
                                   "Each app picks up the new spacing the next time it starts. Easiest: log out and back in.")
        NSApp.activate()
        alert.runModal()
    }

    // MARK: - Notch-Anzeigen

    private func startNotchEvents() {
        events.show = { [weak self] in self?.hud.show($0) }
        events.isEnabled = { [weak self] in self?.defaults.bool(forKey: $0.defaultsKey) ?? false }
        events.start()
    }

    /// Einmal nach der Erlaubnis fragen; danach nur noch über das Menü.
    private func askAccessibilityOnce() {
        guard !events.hasKeyAccess, !defaults.bool(forKey: "notch.askedAccessibility") else { return }
        defaults.set(true, forKey: "notch.askedAccessibility")
        events.requestAccessibility()
    }

    @objc private func toggleNotchEvent(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = NotchEventKind(rawValue: raw) else { return }
        defaults.set(!defaults.bool(forKey: kind.defaultsKey), forKey: kind.defaultsKey)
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
        logState("show")
    }

    private func hide() {
        holdOpen = false
        guard let window = spacer.button?.window, let screen = window.screen ?? NSScreen.main else { return }
        // Messen geht nur, solange der Platzhalter rechts in der Leiste steht.
        let frame = window.frame
        guard window.occlusionState.contains(.visible), !isInRevealRow(frame, on: screen) else { return }
        let free = frame.maxX - leftLimit(on: screen)
        mode = .hidden
        hiddenSince = nil
        lastHide = Date()
        spacer.button?.image = nil
        spacer.button?.toolTip = nil
        spacer.length = (free + defaults.double(forKey: "overflowMargin") + extra).rounded()
        logState("hide")
    }

    /// Wird bei jeder Fensteränderung des Platzhalters und jede Sekunde aufgerufen.
    private func check() {
        guard mode == .hidden, let window = spacer.button?.window,
              let screen = window.screen ?? NSScreen.main else { return }
        guard window.occlusionState.contains(.visible) else {
            if hiddenSince == nil { hiddenSince = Date() }
            return
        }
        let fitsRightOfNotch = window.frame.minX >= leftLimit(on: screen) - 1
        if !fitsRightOfNotch {
            // Nutzer hat « geklickt: macOS zeigt seine Reihe, der Platzhalter ist
            // darin (oder mitten in der Einblend-Animation). Nur reagieren, wenn er
            // vorher wirklich versteckt war; direkt nach dem eigenen Verstecken kann
            // macOS seine Reihe noch offen haben (sonst Endlosschleife).
            if let since = hiddenSince, Date().timeIntervalSince(since) > 0.6 {
                logState("reveal erkannt")
                extra = 0
                show()
            }
        } else if Date().timeIntervalSince(lastHide) > 0.5 {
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
        guard mode == .shown, !holdOpen, autoHideSeconds > 0 else { return }
        // Nicht verstecken, solange die Maus in der Menüleiste ist oder ein Menü offen steht.
        if mouseIsInMenuBar() || aMenuIsOpen() {
            idleSeconds = 0
            return
        }
        idleSeconds += 1
        if idleSeconds >= autoHideSeconds { hide() }
    }

    private func leftLimit(on screen: NSScreen) -> CGFloat {
        screen.auxiliaryTopRightArea?.minX ?? screen.frame.midX
    }

    /// Liegt der Platzhalter in macOS' aufgeklappter Reihe links der Notch?
    private func isInRevealRow(_ frame: NSRect, on screen: NSScreen) -> Bool {
        if let left = screen.auxiliaryTopLeftArea { return frame.maxX <= left.maxX + 1 }
        return frame.maxX < screen.frame.midX
    }

    private func mouseIsInMenuBar() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return false }
        let barHeight = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
        return mouse.y >= screen.frame.maxY - barHeight - 2
    }

    private func aMenuIsOpen() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let me = Int(getpid())
        return list.contains {
            ($0[kCGWindowLayer as String] as? Int) == menuLevel && ($0[kCGWindowOwnerPID as String] as? Int) != me
        }
    }

    private func logState(_ event: String) {
        guard defaults.bool(forKey: "debug"), let window = spacer.button?.window else { return }
        let line = String(format: "%@ mode=%@ length=%.0f extra=%.0f frame=%@ occl=%d", event,
                          mode == .hidden ? "hidden" : "shown", spacer.length, extra,
                          NSStringFromRect(window.frame), window.occlusionState.contains(.visible) ? 1 : 0)
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Tresen.log")
        let text = "\(Date()) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); try? h.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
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
        for (title, seconds) in [(tr("nach 5 Sekunden", "After 5 Seconds"), 5.0), (tr("nach 10 Sekunden", "After 10 Seconds"), 10),
                               (tr("nach 30 Sekunden", "After 30 Seconds"), 30), (tr("nach 1 Minute", "After 1 Minute"), 60),
                               (tr("nie", "Never"), 0)] {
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
                                     "Apple’s icons (Wi-Fi, battery, clock …) always use 16 pt"), action: nil, keyEquivalent: "")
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
                                      "Allow Accessibility for Volume and Brightness …"),
                                   action: #selector(allowAccessibility), keyEquivalent: "")
            allow.target = self
            notchMenu.addItem(allow)
        }
        let preview = NSMenuItem(title: tr("Vorschau zeigen", "Show Preview"), action: #selector(notchPreview), keyEquivalent: "")
        preview.target = self
        notchMenu.addItem(preview)
        notchItem.submenu = notchMenu
        menu.addItem(notchItem)

        let login = NSMenuItem(title: tr("Beim Anmelden starten", "Launch at Login"), action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        let help = NSMenuItem(title: tr("So funktioniert’s …", "How It Works …"), action: #selector(showHelp), keyEquivalent: "")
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.hide() }
    }

    @objc private func setAutoHide(_ sender: NSMenuItem) {
        autoHideSeconds = (sender.representedObject as? Double) ?? 10
        idleSeconds = 0
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = tr("Anmeldeobjekt konnte nicht geändert werden", "Couldn’t change the login item")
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
