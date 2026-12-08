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
//
// Wann gezeigt und versteckt wird, entscheidet allein Hider.swift. Diese Datei liefert ihm
// Ereignisse (Timer, Benachrichtigungen, Menü, Befehle) und führt seine Aufträge aus.

import AppKit
import os
import ServiceManagement

private let spacerName = "tresen.separator"

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var spacer: NSStatusItem!
    private var bar: LiveBar!
    /// Alle Entscheidungen zum Zeigen und Verstecken (Hider.swift).
    private var hider = Hider()
    private var queue: [Hider.Event] = []
    private var draining = false
    private var wake: DispatchWorkItem?
    private var timer: Timer?
    private var lastCommand = -TimeInterval.infinity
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
        bar = LiveBar(item: spacer, defaults: defaults)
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

        // Benachrichtigungen und Timer lösen nur eine neue Entscheidung aus (send), sie verändern
        // selbst nichts.
        if let window = spacer.button?.window {
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    guard let self else { return }
                    self.bar.dividerChanged = self.bar.now
                    self.send(.recheck)
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.bar.dividerChanged = self.bar.now
            self.send(.screenChanged)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.send(.systemWake) }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.send(.appActivated) }

        // Fernsteuerung für Skripte und Kurzbefehle (siehe command(_:)). Sofort zustellen: Sonst hält
        // macOS die Befehle zurück, sobald Tresen einmal aktiv war (etwa für einen Dialog).
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(command(_:)), name: .init("local.tresen.command"), object: nil,
            suspensionBehavior: .deliverImmediately)

        // Läuft nur im normalen Modus: Bei offenem Menü oder Dialog zählt die Zeit ohne Benutzung nicht.
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.send(.second)
        }
        timer?.tolerance = 0.2

        if !defaults.bool(forKey: "onboarded") {
            defaults.set(true, forKey: "onboarded")
            send(.launch(firstRun: true))
            // Erst die Anleitung, danach (nicht gleichzeitig) die Frage nach den Bedienungshilfen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.showHelp()
                self?.askAccessibilityOnce()
            }
        } else {
            // Versteckt, sobald die Leiste den Strich platziert hat. Steht er auf einem Bildschirm ohne
            // Notch (zugeklappt am Monitor), sobald er wieder neben der Notch steht.
            send(.launch(firstRun: false))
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

    /// Ereignisse nacheinander abarbeiten, nie ineinander: Setzt ein Auftrag die Länge des Strichs,
    /// meldet AppKit die Größenänderung sofort, noch während die Aufträge laufen. Die Meldung wartet
    /// dann in der Schlange.
    private func send(_ event: Hider.Event) {
        queue.append(event)
        guard !draining else { return }
        draining = true
        while !queue.isEmpty {
            let next = queue.removeFirst()
            for effect in hider.step(next, bar) { apply(effect) }
        }
        draining = false
        scheduleWake()
    }

    private func apply(_ effect: Hider.Effect) {
        switch effect {
        case .show:
            bar.dividerChanged = bar.now
            spacer.button?.image = Self.separatorImage()
            spacer.button?.toolTip = tr("Tresen: Icons links vom Strich werden versteckt (Klick: Menü)",
                                         "Tresen: icons left of the divider are hidden (click for menu)")
            spacer.length = NSStatusItem.variableLength
        case .hide(let length):
            bar.dividerChanged = bar.now
            spacer.button?.image = nil
            spacer.button?.toolTip = nil
            spacer.length = length
        case .closeRow:
            MacOSRow.close()
        case .cannotHide(let noNotch):
            // Erst nach dem Abarbeiten: Ein Dialog hält die Ereignisse sonst mitten im Ablauf an.
            DispatchQueue.main.async { [weak self] in self?.explainCannotHide(noNotch: noNotch) }
        case .note(let text):
            logState(text)
        case .problem(let text):
            logState(text, problem: true)
        }
    }

    /// Höchstens eine geplante Nachprüfung zur Zeit. Sie tut nichts Bestimmtes, sondern lässt Hider
    /// neu entscheiden; was bis dahin überholt ist, fällt so von selbst weg.
    private func scheduleWake() {
        wake?.cancel()
        wake = nil
        guard let time = hider.nextWake else { return }
        let item = DispatchWorkItem { [weak self] in self?.send(.recheck) }
        wake = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, time - bar.now), execute: item)
    }

    /// Distributed Notification "local.tresen.command" mit Objekt "hide", "show", "toggle", "log"
    /// oder "notch-demo". Jedes Programm kann das senden, deshalb hier nichts, was dauerhaft etwas
    /// ändert, und höchstens ein Befehl pro halbe Sekunde.
    @objc private func command(_ note: Notification) {
        guard let command = Rules.command(note.object, last: lastCommand, now: bar.now) else { return }
        lastCommand = bar.now
        switch command {
        case "hide": send(.hideRequested(fromMenu: false))
        case "show": send(.showRequested)
        case "toggle": send(.toggle)
        case "log": logState("log")
        default: events.demo()
        }
    }

    private static let log = Logger(subsystem: "local.tresen", category: "state")

    /// Jede Entscheidung ins macOS-Log, damit sich ein Fehler im Nachhinein nachvollziehen lässt:
    /// `log show --last 1h --predicate 'subsystem == "local.tresen"'`. Wenige Zeilen pro Verstecken.
    private func logState(_ event: String, problem: Bool = false) {
        guard let window = spacer.button?.window else { return }
        // Dazu, was Tresen gerade an der Leiste sieht: So lässt sich jede Entscheidung im Nachhinein erklären.
        let busy = [bar.mouseInMenuBar ? "maus" : nil, bar.menuOpen ? "menü" : nil, bar.panelOpen ? "popover" : nil]
            .compactMap { $0 }.joined(separator: ",")
        let line = String(format: "%@ | %@ frame=%@ occl=%d «=%@ leiste=%@", event, hider.summary, NSStringFromRect(window.frame),
                          window.occlusionState.contains(.visible) ? 1 : 0, "\(bar.indicator)", busy.isEmpty ? "frei" : busy)
        if problem {
            Self.log.error("\(line, privacy: .public)")
        } else {
            Self.log.notice("\(line, privacy: .public)")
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

    func menuWillOpen(_ menu: NSMenu) {
        // Geplante Nachprüfungen laufen auch bei offenem Menü; dann wie bei jedem Menü nicht verstecken.
        bar.ownMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        bar.ownMenuOpen = false
        // Menü wieder lösen, damit der nächste Klick es frisch aufbaut.
        spacer.menu = nil
    }

    @objc private func hideFromMenu() {
        // Erst nachdem das Menü zu ist, sonst stimmt die Messung nicht.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.send(.hideRequested(fromMenu: true))
        }
    }

    /// Verstecken geht nur, wenn der Strich rechts neben der Notch steht. Nach der ersten
    /// Installation steht er oft ganz links, also selbst hinter «.
    private func explainCannotHide(noNotch: Bool) {
        let alert = NSAlert()
        if noNotch {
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
        send(.autoHideChanged)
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
