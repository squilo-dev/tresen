import AppKit
// Prüfungen für die Logik von Tresen, ohne Hardware und ohne Rechte: ./build.sh test
// Die Notch-Warteschlange braucht einen Bildschirm und wird ohne ihn übersprungen.

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print(condition ? "ok    \(name)" : "FEHLER \(name)")
    if !condition { failures += 1 }
}

// MARK: Lautstärke- und Helligkeitsschritte

check(SystemEvents.nextLevel(0.5, up: true, fine: false) == 0.5625, "Schritt nach oben um 1/16")
check(SystemEvents.nextLevel(0.5, up: false, fine: true) == 0.484375, "feiner Schritt nach unten um 1/64")
check(SystemEvents.nextLevel(1, up: true, fine: false) == 1, "über 100 % bleibt 100 %")
check(SystemEvents.nextLevel(0, up: false, fine: false) == 0, "unter 0 % bleibt 0 %")
check(SystemEvents.nextLevel(0.53, up: true, fine: false) == 0.5625, "krummer Wert rastet ein")
check(SystemEvents.nextLevel(.nan, up: false, fine: false) == 0, "ungültiger Stand wird nicht zu 100 %")
check(SystemEvents.nextLevel(.infinity, up: true, fine: false) == 0.0625, "unendlicher Stand zählt als 0")

// MARK: Strom und Akku

func power(_ onAC: Bool, _ percent: Int, charged: Bool = false) -> PowerState {
    PowerState(onAC: onAC, percent: percent, charged: charged)
}
func events(_ old: PowerState, _ new: PowerState, shown: Bool = false) -> [NotchEventKind] {
    SystemEvents.powerEvents(from: old, to: new, chargedShown: shown)
}
check(events(power(false, 50), power(true, 50)) == [.power], "Netzteil eingesteckt")
check(events(power(true, 50), power(false, 50)) == [.power], "Netzteil abgezogen")
check(events(power(true, 99), power(true, 100, charged: true)) == [.charged], "Akku voll")
check(events(power(true, 99), power(true, 100, charged: true), shown: true) == [], "Akku voll nur einmal pro Einstecken")
check(events(power(false, 21), power(false, 20)) == [.lowBattery], "unter 20 %")
check(events(power(false, 20), power(false, 19)) == [], "nach 20 % nicht bei jedem Prozent")
check(events(power(false, 11), power(false, 10)) == [.lowBattery], "unter 10 %")
check(events(power(true, 21), power(true, 20)) == [], "am Netzteil keine Akkuwarnung")
check(events(power(true, 21), power(false, 20)) == [.power, .lowBattery], "Abziehen und 20 % zugleich")

// MARK: Anschlag-Feder

/// Hält die Lauter-Taste bei 100 % und misst, wie weit der Balken überschwingt.
func bouncePeak(interval: Double, presses: Int) -> CGFloat {
    let geometry = NotchGeometry(screenFrame: NSRect(x: 0, y: 0, width: 1470, height: 956),
                                 notchMinX: 645.5, notchMaxX: 824.5, height: 32)
    let view = NotchHUDView(frame: NSRect(x: 0, y: 0, width: 600, height: 32), geometry: geometry)
    view.reduceMotion = { false } // auch auf Rechnern mit „Bewegung reduzieren“ (z. B. GitHub)
    view.setContent(SystemEvents.volumeContent(1, muted: false, previous: 0.9375, wasMuted: false))
    view.expand()
    for _ in 0..<60 { view.advance(by: 1.0 / 120) }
    let atEnd = SystemEvents.volumeContent(1, muted: false, previous: 1, wasMuted: false)
    var peak: CGFloat = 0, t = 0.0, next = 0.0, count = 0
    while t < Double(presses) * interval + 1.5 {
        if count < presses && t >= next { view.setContent(atEnd); count += 1; next += interval }
        view.advance(by: 1.0 / 120)
        t += 1.0 / 120
        peak = max(peak, abs(view.stretch))
    }
    return peak
}
let single = bouncePeak(interval: 0.5, presses: 1)
check(single > 1, "Anschlag federt sichtbar (\(String(format: "%.1f", single)) pt)")
for interval in [0.083, 0.05, 0.033] {
    let held = bouncePeak(interval: interval, presses: 20)
    check(held <= single + 0.5, "gehaltene Taste (\(Int(interval * 1000)) ms) schaukelt nicht auf (\(String(format: "%.1f", held)) pt)")
}

/// Erst `first` zeigen und ausschwingen lassen, dann `second`: Wie weit federt der Balken?
func stretchPeak(_ first: NotchContent, then second: NotchContent) -> CGFloat {
    let geometry = NotchGeometry(screenFrame: NSRect(x: 0, y: 0, width: 1470, height: 956),
                                 notchMinX: 645.5, notchMaxX: 824.5, height: 32)
    let view = NotchHUDView(frame: NSRect(x: 0, y: 0, width: 600, height: 32), geometry: geometry)
    view.reduceMotion = { false }
    view.setContent(first)
    view.expand()
    for _ in 0..<240 { view.advance(by: 1.0 / 120) }
    view.setContent(second)
    var peak: CGFloat = 0
    for _ in 0..<120 {
        view.advance(by: 1.0 / 120)
        peak = max(peak, abs(view.stretch))
    }
    return peak
}
check(stretchPeak(SystemEvents.volumeContent(1, muted: false, previous: 1, wasMuted: false),
                  then: SystemEvents.volumeContent(1, muted: true, previous: 1, wasMuted: false)) < 0.5,
      "Stummschalten bei 100 % federt nicht")
check(stretchPeak(SystemEvents.volumeContent(0, muted: false, previous: 0, wasMuted: false),
                  then: SystemEvents.volumeContent(0, muted: false, previous: 0, wasMuted: false)) > 1,
      "leiser bei 0 % federt")

// MARK: Akku voll einmal pro Einstecken

do {
    let events = SystemEvents()
    var kinds: [String] = []
    events.show = { kinds.append($0.kind) }
    // Laden bis voll, Ladegrenze kippt, abziehen, wieder einstecken, wieder voll.
    for state in [power(true, 99), power(true, 100, charged: true), power(true, 99), power(true, 100, charged: true),
                  power(false, 100), power(true, 100), power(true, 100, charged: true)] {
        events.powerChanged(to: state)
    }
    check(kinds == ["charged", "power", "power", "charged"],
          "„Geladen“ einmal pro Einstecken, nach neuem Einstecken wieder (\(kinds.joined(separator: ", ")))")
}

// MARK: Medientasten

/// data1 einer Medientaste: Taste, gedrückt oder losgelassen, Wiederholung.
func data1(_ key: Int, down: Bool = true, repeating: Bool = false) -> Int {
    key << 16 | (down ? 0xA : 0xB) << 8 | (repeating ? 1 : 0)
}
check(SystemEvents.mediaKey(data1: data1(0), flags: []) == .volume(key: 0, act: true, fine: false, shift: false),
      "lauter")
check(SystemEvents.mediaKey(data1: data1(0, down: false), flags: []) == .volume(key: 0, act: false, fine: false, shift: false),
      "Loslassen ändert nichts")
check(SystemEvents.mediaKey(data1: data1(1), flags: .option) == .toMacOS, "⌥ geht an macOS")
check(SystemEvents.mediaKey(data1: data1(1), flags: [.option, .shift]) == .volume(key: 1, act: true, fine: true, shift: true),
      "⌥⇧ feine Schritte")
check(SystemEvents.mediaKey(data1: data1(0), flags: .shift) == .volume(key: 0, act: true, fine: false, shift: true),
      "⇧ allein: normale Schritte, Klick umgekehrt")
check(SystemEvents.mediaKey(data1: data1(7), flags: []) == .volume(key: 7, act: true, fine: false, shift: false),
      "Stummtaste schaltet")
check(SystemEvents.mediaKey(data1: data1(7, repeating: true), flags: []) == .volume(key: 7, act: false, fine: false, shift: false),
      "gehaltene Stummtaste schaltet nicht hin und her")
check(SystemEvents.mediaKey(data1: data1(3), flags: []) == .brightness(up: false, act: true, fine: false), "dunkler")
check(SystemEvents.mediaKey(data1: data1(2), flags: []) == .brightness(up: true, act: true, fine: false), "heller")
check(SystemEvents.mediaKey(data1: data1(0, repeating: true), flags: []) == .volume(key: 0, act: true, fine: false, shift: false),
      "gehaltene Lauter-Taste wiederholt")
check(SystemEvents.mediaKey(data1: data1(16), flags: []) == .toMacOS, "Wiedergabetaste geht an macOS")

// MARK: Regeln

let now = Date()
check(Rules.isOlder(now.addingTimeInterval(-5), pid: 900, than: now, myPid: 100), "frühere Kopie ist die ältere")
check(!Rules.isOlder(now, pid: 100, than: now.addingTimeInterval(-5), myPid: 900), "neuere Kopie wird nicht beendet")
check(Rules.isOlder(now, pid: 100, than: now, myPid: 200) != Rules.isOlder(now, pid: 200, than: now, myPid: 100),
      "zwei gleichzeitige Starts: genau eine Kopie bleibt")
check(Rules.spacingPoints(spacing: nil, padding: nil) == 16, "ohne Werte: wie Apple")
check(Rules.spacingPoints(spacing: 8, padding: 8) == 8, "Mittel")
check(Rules.spacingPoints(spacing: nil, padding: 4) == nil, "fremder Innenabstand: kein Häkchen bei „Wie Apple“")
check(Rules.spacingPoints(spacing: "8", padding: "8") == nil, "Abstand als Text: unbekannt")
check(Rules.spacingPoints(spacing: 8, padding: 3) == nil, "ungleiche Werte: unbekannt")
check(Rules.spacingPoints(spacing: 8, padding: nil) == nil, "nur Abstand gesetzt: unbekannt")
check(Rules.spacingPoints(spacing: NSNumber(value: 3), padding: NSNumber(value: 3)) == 3, "Werte aus den Einstellungen (NSNumber)")
do {
    func reader(_ byHost: [String: Any], _ anyHost: [String: Any]) -> (String, Bool) -> Any? {
        { key, any in (any ? anyHost : byHost)[key] }
    }
    let plain: [String: Any] = ["NSStatusItemSpacing": 6, "NSStatusItemSelectionPadding": 6]
    let medium: [String: Any] = ["NSStatusItemSpacing": 8, "NSStatusItemSelectionPadding": 8]
    check(Rules.spacingPoints(read: reader([:], plain)) == 6, "Wert ohne -currentHost zählt auch: kein Häkchen bei „Wie Apple“")
    check(Rules.spacingPoints(read: reader(medium, plain)) == 8, "Wert für diesen Mac geht vor")
    check(Rules.spacingPoints(read: reader([:], [:])) == 16, "nirgends ein Wert: wie Apple")
}
check(Rules.isOlder(nil, pid: 100, than: now, myPid: 200) != Rules.isOlder(now, pid: 200, than: nil, myPid: 100),
      "ohne Startzeit: genau eine Kopie bleibt")
check(Rules.isOlder(nil, pid: 200, than: now, myPid: 100) != Rules.isOlder(now, pid: 100, than: nil, myPid: 200),
      "ohne Startzeit, größere Nummer: genau eine Kopie bleibt")
do {
    // Drei Kopien gleichzeitig, eine ohne Startzeit: Jede beendet die älteren, genau eine bleibt.
    let copies: [(Date?, Int32)] = [(now.addingTimeInterval(-10), 300), (now, 100), (nil, 200)]
    let survivors = copies.indices.filter { i in
        !copies.indices.contains { j in
            j != i && Rules.isOlder(copies[i].0, pid: copies[i].1, than: copies[j].0, myPid: copies[j].1)
        }
    }
    check(survivors == [1], "drei Kopien, eine ohne Startzeit: genau die neueste bleibt")
}
do {
    // Startzeit vom Kernel, auch ohne LaunchServices: Ein später gestarteter Prozess beendet diesen.
    let mine = Processes.started(pid: getpid())
    check(mine.map { $0 <= Date() && $0 > Date(timeIntervalSinceNow: -3600) } == true, "Startzeit dieses Prozesses bekannt")
    check(Processes.started(pid: 999_999) == nil, "Prozess gibt es nicht: keine Startzeit")
    let later = Process()
    later.executableURL = URL(fileURLWithPath: "/bin/sleep")
    later.arguments = ["5"]
    if (try? later.run()) != nil {
        let laterStart = Processes.started(pid: later.processIdentifier)
        if let mine, let laterStart {
            check(laterStart > mine, "später gestartet: spätere Startzeit")
        } else {
            check(false, "später gestartet: spätere Startzeit")
        }
        check(Rules.isOlder(mine, pid: getpid(), than: laterStart, myPid: later.processIdentifier),
              "direkt gestartete neue Kopie beendet die laufende")
        later.terminate()
    } else {
        check(false, "Testprozess startet")
    }
}
let up: TimeInterval = 1000 // Sekunden seit dem Systemstart
check(Rules.command("hide", last: -.infinity, now: up) == "hide", "bekannter Befehl")
check(Rules.command("quatsch", last: -.infinity, now: up) == nil, "unbekannter Befehl wird ignoriert")
check(Rules.command(42, last: -.infinity, now: up) == nil && Rules.command(nil, last: -.infinity, now: up) == nil,
      "Befehl ohne Text wird ignoriert")
check(Rules.command("show", last: up, now: up + 0.2) == nil, "zweiter Befehl in 0,5 s wird ignoriert")
check(Rules.command("show", last: up, now: up + 0.6) == "show", "nach 0,5 s wieder angenommen")

// MARK: Breite beim Verstecken

check(Rules.hiddenLength(free: 300, margin: 12, extra: 0, limit: 599) == 312, "Breite: frei plus Rand")
check(Rules.hiddenLength(free: 300, margin: -40, extra: 0, limit: 599) == 300, "negativer Rand zählt als 0")
check(Rules.hiddenLength(free: 0, margin: -2, extra: 0, limit: 599) >= 1, "nie unter 1 pt (keine Sonderwerte -1, -2)")
check(Rules.hiddenLength(free: 300, margin: .nan, extra: 0, limit: 599) == 312, "ungültiger Rand zählt als 12")
check(Rules.hiddenLength(free: 300, margin: 12, extra: 400, limit: 499) == 499, "nie breiter als der Platz rechts der Notch")
check(Rules.isCapped(free: 300, margin: 12, extra: 200, limit: 499), "an der Grenze: mehr Breite hilft nicht")
check(Rules.isCapped(free: 300, margin: 12, extra: 187, limit: 499), "genau an der Grenze: begrenzt")
check(Rules.hiddenLength(free: 100, margin: 1000, extra: 0, limit: 599) == 300, "Rand über 200 zählt als 200")
check(!Rules.isCapped(free: 300, margin: 12, extra: 0, limit: 499), "unter der Grenze")
check(Rules.maxHiddenLength(right: 645.5, left: 645.5, appNameEnd: nil) == 395.5,
      "Name unbekannt: Platz für einen Namen bis 200 pt")
check(Rules.maxHiddenLength(right: 300, left: 645.5, appNameEnd: 98) == 299, "wenig Platz rechts: der begrenzt")
check(Rules.maxHiddenLength(right: 645.5, left: 645.5, appNameEnd: 98) == 497.5, "App mit kurzem Namen (endet bei 98 pt) vorne: bis 497,5 pt (gemessen: 500 geht, 505 nicht)")
check(Rules.maxHiddenLength(right: 645.5, left: 645.5, appNameEnd: 200) == 395.5,
      "Systemeinstellungen vorne: bis 395,5 pt (gemessen: 400 geht, 440 nicht)")
check(Rules.hiddenLength(free: 588, margin: 12, extra: 0, limit: Rules.maxHiddenLength(right: 645.5, left: 645.5, appNameEnd: nil)) == 395,
      "auch nach dem Runden nicht über der Grenze (395,5 → 395)")
check(Rules.hiddenLength(free: 588, margin: 12, extra: 0, limit: Rules.maxHiddenLength(right: 645.5, left: 645.5, appNameEnd: nil)) <= 401,
      "fast der ganze Platz rechts gemessen: « bleibt trotzdem (höchstens 401 pt bei den Systemeinstellungen)")
check(Rules.retryPause(failures: 1) == 300 && Rules.retryPause(failures: 2) == 600 && Rules.retryPause(failures: 9) == 3600,
      "Pause nach dem Aufgeben: 5 Minuten, dann doppelt, höchstens 1 Stunde")

// MARK: Ablauf gegen das nachgebaute macOS (tests/Sim.swift)

/// Ein benannter Ablauf. Schlägt er fehl oder verletzt er eine Regel, steht der Verlauf dabei.
func scenario(_ name: String, _ configure: (SimBar) -> Void = { _ in }, _ body: (SimRun) -> Bool) {
    let run = SimRun(configure)
    let ok = body(run) && run.violations.isEmpty
    check(ok, name + (run.violations.isEmpty ? "" : " (" + run.violations.joined(separator: "; ") + ")"))
    if !ok { print(run.trace.suffix(40).map { "        " + $0 }.joined(separator: "\n")) }
}

scenario("Start: nach gut einer Sekunde versteckt, 303 pt wie an der echten Leiste, « da") { run in
    run.launch()
    run.wait(1.5)
    return run.isHidden && run.bar.length == 303 && run.hides.count == 1
}

scenario("Klick auf «: Icons erscheinen rechts, danach wird wieder versteckt und macOS' Reihe geschlossen") { run in
    run.launch()
    run.wait(3)
    run.clickIndicator()
    run.wait(1.5)
    let revealed = run.isShown
    run.mouse(inMenuBar: false)
    run.wait(12)
    return revealed && run.isHidden && !run.bar.shown.rowOpen
}

scenario("macOS schließt seine Reihe, weil ein Menü aufgeht: rechts wird gleich mitversteckt") { run in
    run.launch()
    run.wait(3)
    run.clickIndicator()
    run.wait(1.5)
    run.menu(open: true)
    run.wait(2)
    run.menu(open: false)
    run.mouse(inMenuBar: false)
    run.wait(2.5)
    return run.isHidden
}

scenario("Bildschirm neu eingestellt, macOS ordnet langsam an: einmal 303 pt, nie fast der ganze Platz", { $0.delay = 0.8 }) { run in
    run.launch()
    run.wait(4)
    run.displaySettingsChanged()
    run.wait(5)
    return run.isHidden && run.bar.length == 303 && run.hides.count == 2
}

scenario("Systemeinstellungen vorne (Name bis 200 pt): bleibt versteckt, « bleibt") { run in
    run.launch()
    run.wait(3)
    run.switchApp(nameEnd: 200)
    run.wait(5)
    return run.isHidden && run.problems.isEmpty
}

scenario("App mit langem Namen vorne: Tresen misst neu, der Strich wird schmaler, « bleibt") { run in
    run.launch()
    run.wait(3)
    run.switchApp(nameEnd: 330)
    run.wait(4)
    return run.isHidden && (run.bar.length ?? 999) <= 645.5 - 330 - 44 && run.problems.isEmpty
}

scenario("App mit sehr langem Namen vorne: alles sichtbar, nach dem App-Wechsel wieder versteckt") { run in
    run.launch()
    run.wait(3)
    run.switchApp(nameEnd: 400)
    run.wait(4)
    let shown = run.isShown && run.hider.blockedByApp && run.problems.isEmpty
    run.wait(60)
    let stillShown = run.isShown
    run.switchApp(nameEnd: 98)
    run.wait(3)
    return shown && stillShown && run.isHidden && run.bar.length == 303
}

scenario("App-Name über die Bedienungshilfen gelesen: Auch wenn die Schätzung zu kurz läge, bleibt «",
         { $0.nameEstimateError = -60 }) { run in
    run.launch()
    run.wait(3)
    run.switchApp(nameEnd: 330)
    run.wait(5)
    return run.isHidden && run.problems.isEmpty
}

scenario("App gibt ihren Namen nicht heraus, Schätzung zu kurz: « fehlt, Tresen zeigt alles und versucht es später",
         { $0.nameEstimateError = -60; $0.nameReadable = false }) { run in
    run.launch()
    run.wait(20)
    run.switchApp(nameEnd: 330)
    run.wait(5)
    return run.isShown && run.problems == ["« fehlt"] && run.hider.isPaused(at: run.now)
}

scenario("Bildschirm ohne Notch: alles sichtbar, zurück an der Notch wieder versteckt") { run in
    run.launch()
    run.wait(3)
    run.display(external: true)
    run.wait(3)
    let visible = run.bar.length == nil
    run.wait(30)
    let stillVisible = run.bar.length == nil && run.hides.count == 1
    run.display(external: false)
    run.wait(3)
    return visible && stillVisible && run.isHidden
}

scenario("Menüleiste wandert ohne Meldung auf einen Monitor: alles sichtbar, zurück wieder versteckt") { run in
    run.launch()
    run.wait(3)
    run.menuBarMoves(external: true)
    run.wait(3)
    let visible = run.bar.length == nil
    run.menuBarMoves(external: false)
    run.wait(3)
    return visible && run.isHidden && run.bar.length == 303
}

scenario("Sichtbare Icons verschwinden: Tresen misst neu und versteckt breiter, ohne zu flackern") { run in
    run.launch()
    run.wait(3)
    for _ in 0..<3 { run.appQuits(visible: true, index: 3) }
    run.wait(5)
    return run.isHidden && run.hides.count == 2 && run.bar.length == 445
}

scenario("Icons verschwinden, macOS ordnet langsam an: Tresen misst erst danach, flackert nicht",
         { $0.delay = 0.7 }) { run in
    run.launch()
    run.wait(3)
    for _ in 0..<3 { run.appQuits(visible: true, index: 3) }
    run.wait(8)
    return run.isHidden && run.hides.count == 2 && run.bar.length == 445
}

scenario("Zu wenig Platz rechts der Notch: Tresen gibt auf und versucht es nach 5 Minuten noch einmal",
         { $0.visibleItems = [60] }) { run in
    run.launch()
    run.wait(5)
    let gaveUp = run.isShown && run.hider.failures == 1
    run.wait(Rules.retryPause(failures: 1) + 15)
    return gaveUp && run.hider.failures == 2 && run.isShown
}

scenario("Ohne Bedienungshilfen, macOS' Reihe bleibt offen: Tresen zeigt nach 3 s alles, nach einem Menü versteckt es wieder",
         { $0.axAllowed = false }) { run in
    run.launch()
    run.wait(3)
    run.clickIndicator()
    run.wait(1.5)
    run.mouse(inMenuBar: false)
    run.wait(15)
    let shown = run.isShown && run.hider.waitingForRow && run.problems.isEmpty
    run.menu(open: true)
    run.wait(1.5)
    run.menu(open: false)
    run.wait(12)
    return shown && run.isHidden && !run.bar.shown.rowOpen
}

scenario("Ohne Bedienungshilfen, Reihe per Klick woanders geschlossen: spätestens nach 15 s und der Wartezeit wieder versteckt",
         { $0.axAllowed = false }) { run in
    run.launch()
    run.wait(3)
    run.clickIndicator()
    run.wait(1.5)
    run.mouse(inMenuBar: false)
    run.wait(15)
    run.clickElsewhere()
    let paused = run.hider.isPaused(at: run.now)
    run.wait(15 + 10 + 2)
    return paused && run.isHidden && run.hider.failures == 0
}

scenario("Ohne Bedienungshilfen, Reihe bleibt minutenlang offen: kein Flackern, höchstens ein Versuch pro Minute",
         { $0.axAllowed = false }) { run in
    run.launch()
    run.wait(3)
    run.clickIndicator()
    run.wait(1.5)
    run.mouse(inMenuBar: false)
    run.wait(300)
    return run.isShown && run.hides.count <= 2 + 300 / 60
}

scenario("MenuBarAgent stockt eine Sekunde und liefert die Leiste ohne «: Tresen bleibt versteckt") { run in
    run.launch()
    run.wait(20)
    run.switchApp(nameEnd: 105)
    run.wait(0.8)
    run.agentStalls(for: 1, missing: true)
    run.wait(20)
    return run.isHidden && run.problems.isEmpty && run.hider.failures == 0
}

scenario("AppKit meldet den geparkten Strich kurz als sichtbar: kein Klick auf « erkannt, bleibt versteckt") { run in
    run.launch()
    run.wait(5)
    let shows = run.shows.count
    run.occlusionFlickers()
    run.wait(5)
    return run.isHidden && run.shows.count == shows
}

scenario("MenuBarAgent antwortet nicht: zählt nicht als fehlendes «") { run in
    run.launch()
    run.wait(3)
    run.switchApp(nameEnd: 105)
    run.agentStalls(for: 30, missing: false)
    run.wait(40)
    return run.isHidden && run.problems.isEmpty
}

scenario("Versteckt und nichts passiert: « wird höchstens alle 10 s gelesen") { run in
    run.launch()
    run.wait(10)
    let before = run.bar.indicatorReads
    run.wait(60)
    return run.isHidden && run.bar.indicatorReads - before <= 7
}

scenario("Rechts viel Platz, App mit langem Namen vorne: einmal zeigen, keine breite Lücke, beim Zurückwechseln kein neuer Versuch",
         { $0.visibleItems = [32, 105] }) { run in
    run.launch()
    run.wait(3)
    let hiddenWide = run.isHidden && (run.bar.length ?? 0) > 450
    let before = run.hides.count
    run.switchApp(nameEnd: 200)
    run.wait(5)
    let shown = run.isShown && run.hider.blockedByApp && run.hides.count == before
    run.switchApp(nameEnd: 98)
    run.wait(3)
    let again = run.isHidden
    run.switchApp(nameEnd: 200)
    run.wait(5)
    return hiddenWide && shown && again && run.isShown && run.hides.count == before + 1
}

scenario("Nach dem Zeigen geplante Nachprüfung bleibt, auch wenn gleich danach eine Meldung kommt") { run in
    run.launch()
    run.wait(3)
    run.command(.showRequested)
    return run.hider.nextWake != nil
}

for (name, lags) in [("Lage vor Sichtbarkeit", (0.0, 0.3, 0.15)), ("Sichtbarkeit vor Lage", (0.3, 0.0, 0.3)),
                     ("MenuBarAgent zuletzt", (0.1, 0.05, 0.5))] {
    scenario("Meldungen kommen getrennt an (\(name)): Start, Klick auf «, Verstecken und Reihe ohne Fehlalarm",
             { $0.lagFrame = lags.0; $0.lagVisible = lags.1; $0.lagAX = lags.2 }) { run in
        run.launch()
        run.wait(3)
        let hidden = run.isHidden && run.bar.length == 303
        run.clickIndicator()
        run.wait(2)
        let revealed = run.isShown
        run.mouse(inMenuBar: false)
        run.wait(12)
        let again = run.isHidden && !run.bar.shown.rowOpen
        run.clickIndicator()
        run.wait(1.5)
        run.menu(open: true)
        run.wait(1)
        run.menu(open: false)
        run.mouse(inMenuBar: false)
        run.wait(4)
        return hidden && revealed && again && run.isHidden && run.problems.isEmpty && run.hider.failures == 0
    }
}

scenario("„Jetzt verstecken“, während der Strich selbst hinter « steht: Tresen erklärt es",
         { $0.visibleItems = [32, 43, 32, 38, 42, 42, 105, 200, 200] }) { run in
    run.launch()
    run.wait(2)
    run.command(.hideRequested(fromMenu: true))
    run.wait(1)
    return run.cannotHide == 1 && run.bar.length == nil
}

scenario("Erster Start: bleibt offen, bis der Nutzer selbst versteckt") { run in
    run.launch(firstRun: true)
    run.wait(60)
    let open = run.isShown && run.hides.isEmpty
    run.command(.hideRequested(fromMenu: true))
    run.wait(2)
    return open && run.isHidden
}

scenario("Befehle im Halbsekundentakt: einmal gemessen, nie doppelt so breit") { run in
    run.launch()
    run.wait(3)
    run.command(.showRequested)
    run.wait(0.6)
    for event in [Hider.Event.hideRequested(fromMenu: false), .hideRequested(fromMenu: false), .toggle, .toggle] {
        run.command(event)
        run.wait(0.5)
    }
    run.wait(3)
    return run.isHidden && run.bar.length == 303
}

scenario("Popover offen und Maus darin: nicht verstecken, danach schon") { run in
    run.launch()
    run.wait(3)
    run.clickIndicator()
    run.wait(1.5)
    run.panel(open: true, mouseInside: true)
    run.mouse(inMenuBar: false)
    run.wait(30)
    let stays = run.isShown
    run.panel(open: false)
    run.wait(12)
    return stays && run.isHidden
}

/// Ein zufälliger Ablauf: Startwert → Leiste, Einstellungen und 40 bis 90 Handlungen in zufälliger
/// Reihenfolge und mit zufälligen Pausen; zum Schluss lässt der Nutzer die Leiste zwei Minuten in Ruhe.
func randomRun(seed: UInt64) -> SimRun {
    var random = SeededRandom(seed)
    let run = SimRun { bar in
        bar.delay = random.double(0.05...0.6)
        if random.chance(0.5) {
            bar.lagFrame = random.double(0...0.3)
            bar.lagVisible = random.double(0...0.3)
            bar.lagAX = random.double(0...0.5)
        }
        bar.axAllowed = random.chance(0.85)
        bar.nameReadable = random.chance(0.9)
        bar.autoHideSeconds = random.pick([5, 10, 10, 30, 60, 0])
        bar.appMenuEnd = random.pick([60, 98, 105, 150, 200])
        bar.nameEstimateError = CGFloat(random.int(-4...8))
        bar.visibleItems = (0..<random.int(2...7)).map { _ in CGFloat(random.int(22...60)) } + [105]
        bar.hiddenItems = (0..<random.int(0...9)).map { _ in CGFloat(random.int(22...60)) }
    }
    run.launch(firstRun: random.chance(0.05))
    var external = false
    for _ in 0..<random.int(40...90) {
        switch random.int(0...99) {
        case 0..<35: run.wait(random.double(0.05...12))
        case 35..<43: run.clickIndicator()
        case 43..<53: run.mouse(inMenuBar: random.chance(0.4))
        case 53..<58: run.menu(open: !run.bar.menuOpen)
        case 58..<62: run.panel(open: random.chance(0.5), mouseInside: random.chance(0.5))
        case 62..<69: run.switchApp(nameEnd: random.pick([60, 98, 105, 150, 200, 200, 330]))
        case 69..<72:
            external.toggle()
            if random.chance(0.5) { run.display(external: external) } else { run.menuBarMoves(external: external) }
        case 72..<74: run.displaySettingsChanged()
        case 74..<76: run.systemWake()
        case 76..<79: run.appQuits(visible: random.chance(0.5), index: random.int(0...9))
        case 79..<82: run.appLaunches(width: CGFloat(random.int(22...60)))
        case 82..<87: run.command(random.pick([.hideRequested(fromMenu: false), .showRequested, .toggle]))
        case 87..<89: run.command(.hideRequested(fromMenu: true))
        case 89..<91: run.setAutoHide(random.pick([5, 10, 30, 0]))
        case 91..<94: run.bar.delay = random.double(0.05...0.8)
        case 94..<96: run.clickElsewhere()
        case 96..<98: run.agentStalls(for: random.double(0.1...1), missing: random.chance(0.5))
        case 98: run.occlusionFlickers()
        default: run.wait(random.double(10...90))
        }
    }
    run.menu(open: false)
    run.panel(open: false)
    run.mouse(inMenuBar: false)
    run.wait(120)
    return run
}

// Mehr Abläufe: TRESEN_RUNS=20000 build/tests. Einen nachstellen: TRESEN_SEED=<Startwert> TRESEN_RUNS=1 build/tests
let environment = ProcessInfo.processInfo.environment
let runCount = Int(environment["TRESEN_RUNS"] ?? "") ?? 300
let firstSeed = UInt64(environment["TRESEN_SEED"] ?? "") ?? 1
var broken: [(seed: UInt64, run: SimRun)] = []
var caught: [String: Int] = [:]
for seed in firstSeed..<(firstSeed + UInt64(runCount)) {
    let run = randomRun(seed: seed)
    for problem in Set(run.problems) { caught[problem, default: 0] += 1 }
    if !run.violations.isEmpty { broken.append((seed, run)) }
}
let caughtText = caught.sorted { $0.value > $1.value }.map { "\($0.value)× \($0.key)" }.joined(separator: ", ")
check(broken.isEmpty, "\(runCount) zufällige Abläufe ohne Regelverstoß" + (caught.isEmpty ? "" : " (abgefangen: \(caughtText))")
      + (broken.isEmpty ? "" : ": \(broken.count) mit Verstoß, zuerst Startwert \(broken[0].seed): "
         + broken[0].run.violations.joined(separator: "; ")))
if let first = broken.first {
    var byRule: [String: [UInt64]] = [:]
    for (seed, run) in broken {
        for violation in run.violations { byRule[String(violation.prefix { $0 != "(" }), default: []].append(seed) }
    }
    for (rule, seeds) in byRule.sorted(by: { $0.value.count > $1.value.count }) {
        print("        \(seeds.count)× \(rule) z. B. \(seeds.prefix(5).map(String.init).joined(separator: ", "))")
    }
    print("        nachstellen: TRESEN_SEED=\(first.seed) TRESEN_RUNS=1 build/tests")
    print(first.run.trace.suffix(runCount == 1 ? 600 : 60).map { "        " + $0 }.joined(separator: "\n"))
}

// MARK: Loslassen folgt dem Drücken

do {
    var keys = Rules.KeyFollow()
    keys.pressed(0, taken: true)
    check(keys.follow(0, released: true), "übernommenes Drücken: Loslassen wird geschluckt")
    check(!keys.follow(0, released: true), "danach ist die Taste wieder frei")
    keys.pressed(1, taken: false)
    check(!keys.follow(1, released: true), "an macOS gegebenes Drücken: Loslassen geht auch an macOS")
    keys.pressed(7, taken: true)
    check(keys.follow(7, released: false) && keys.follow(7, released: false), "gehaltene Stummtaste bleibt bei Tresen")
    check(!keys.follow(3, released: true), "Loslassen ohne Drücken geht an macOS")
}

// MARK: Weg der Medientasten (mit ⌥ mitten im Drücken)

do {
    func key(_ code: Int, down: Bool = true, repeating: Bool = false) -> Int {
        code << 16 | (down ? 0xA : 0xB) << 8 | (repeating ? 1 : 0)
    }
    var keys = Rules.KeyFollow()
    check(SystemEvents.route(data1: key(0), flags: [], keys: &keys) == .volume(key: 0, fine: false, shift: false),
          "Drücken ohne ⌥: Tresen ändert die Lautstärke")
    keys.pressed(0, taken: true)
    check(SystemEvents.route(data1: key(0, down: false), flags: .option, keys: &keys) == .swallow,
          "übernommenes Drücken, Loslassen mit ⌥: wird geschluckt")
    check(SystemEvents.route(data1: key(0), flags: .option, keys: &keys) == .pass, "Drücken mit ⌥ geht an macOS")
    check(SystemEvents.route(data1: key(0, down: false), flags: [], keys: &keys) == .pass,
          "Drücken mit ⌥, Loslassen ohne ⌥: geht auch an macOS")
    check(SystemEvents.route(data1: key(7, repeating: true), flags: [], keys: &keys) == .pass,
          "gehaltene Stummtaste ohne übernommenes Drücken geht an macOS")
    check(SystemEvents.route(data1: key(16), flags: [], keys: &keys) == .pass, "andere Medientaste geht an macOS")
    check(SystemEvents.route(data1: key(2), flags: [.option, .shift], keys: &keys) == .brightness(up: true, fine: true),
          "⌥⇧ heller: feine Schritte")
}

// MARK: Gehaltene Tasten (Wiederholungen folgen dem Drücken)

do {
    func key(_ code: Int, down: Bool = true, repeating: Bool = false) -> Int {
        code << 16 | (down ? 0xA : 0xB) << 8 | (repeating ? 1 : 0)
    }
    var keys = Rules.KeyFollow()
    _ = SystemEvents.route(data1: key(0), flags: .option, keys: &keys)
    check(SystemEvents.route(data1: key(0, repeating: true), flags: [], keys: &keys) == .pass,
          "Drücken mit ⌥, ⌥ losgelassen: Wiederholung geht weiter an macOS")
    check(SystemEvents.route(data1: key(0, down: false), flags: [], keys: &keys) == .pass,
          "… und das Loslassen auch")

    keys = Rules.KeyFollow()
    keys.pressed(1, taken: true)
    check(SystemEvents.route(data1: key(1, repeating: true), flags: [], keys: &keys) == .volume(key: 1, fine: false, shift: false),
          "übernommenes Drücken: Wiederholung ändert weiter die Lautstärke")
    check(SystemEvents.route(data1: key(1, repeating: true), flags: .option, keys: &keys) == .swallow,
          "übernommenes Drücken, ⌥ dazu: Wiederholung wird geschluckt")
    check(SystemEvents.route(data1: key(1, down: false), flags: [], keys: &keys) == .swallow,
          "übernommenes Drücken: Loslassen wird geschluckt")

    keys.pressed(2, taken: true)
    check(SystemEvents.route(data1: key(2, repeating: true), flags: [], keys: &keys) == .brightness(up: true, fine: false),
          "übernommenes Drücken heller: Wiederholung ändert weiter die Helligkeit")
    check(SystemEvents.route(data1: key(2, repeating: true), flags: .option, keys: &keys) == .swallow,
          "übernommenes Drücken heller, ⌥ dazu: Wiederholung wird geschluckt")

    keys.pressed(7, taken: true)
    check(SystemEvents.route(data1: key(7, repeating: true), flags: [], keys: &keys) == .swallow,
          "gehaltene Stummtaste nach übernommenem Drücken: geschluckt, kein Hin und Her")

    keys = Rules.KeyFollow()
    keys.pressed(3, taken: true) // Loslassen ging verloren, etwa weil der Event Tap kurz aus war
    check(SystemEvents.route(data1: key(3), flags: .option, keys: &keys) == .pass, "Drücken mit ⌥ geht an macOS")
    check(SystemEvents.route(data1: key(3, down: false), flags: [], keys: &keys) == .pass,
          "Drücken mit ⌥ löscht ein altes Übernehmen: Loslassen geht an macOS")
}
check(SystemEvents.mediaKey(data1: data1(2, down: false), flags: []) == .brightness(up: true, act: false, fine: false),
      "Loslassen heller ändert nichts")
check(["hide", "show", "toggle", "log", "notch-demo"].allSatisfy { Rules.command($0, last: -.infinity, now: up) == $0 }
      && Rules.command("login", last: -.infinity, now: up) == nil,
      "alle dokumentierten Befehle angenommen, login abgelehnt")

/// Fenster wie in CGWindowListCopyWindowInfo.
func window(_ rect: CGRect, layer: Int = 101, pid: Int = 42, alpha: Double = 1, owner: String = "Wetter") -> [String: Any] {
    [kCGWindowLayer as String: layer, kCGWindowOwnerPID as String: pid, kCGWindowAlpha as String: alpha,
     kCGWindowBounds as String: rect.dictionaryRepresentation, kCGWindowOwnerName as String: owner]
}
let screenRect = CGRect(x: 0, y: 0, width: 1470, height: 956)
let popover = CGRect(x: 1100, y: 37, width: 300, height: 400)
func inPanel(_ point: CGPoint, _ windows: [[String: Any]]) -> Bool {
    Rules.pointIsInMenuBarPanel(point, screen: screenRect, menuBarHeight: 37, windows: windows, me: 7)
}
check(inPanel(CGPoint(x: 1200, y: 200), [window(popover)]), "Maus im Popover eines Icons")
check(!inPanel(CGPoint(x: 600, y: 600), [window(popover)]), "Maus daneben")
check(!inPanel(CGPoint(x: 1200, y: 200), [window(popover, layer: 0)]), "normales App-Fenster zählt nicht")
check(!inPanel(CGPoint(x: 1200, y: 200), [window(popover, pid: 7)]), "eigenes Fenster zählt nicht")
check(!inPanel(CGPoint(x: 1200, y: 600), [window(CGRect(x: 1100, y: 500, width: 300, height: 300))]),
      "Fenster weit unter der Menüleiste zählt nicht")
check(!inPanel(CGPoint(x: 700, y: 400), [window(screenRect)]), "bildschirmfüllendes Overlay zählt nicht")
check(!inPanel(CGPoint(x: 1200, y: 200), [window(popover, alpha: 0)]), "unsichtbares Fenster zählt nicht")
check(inPanel(CGPoint(x: 1200, y: 200), [window(CGRect(x: 1100, y: 70, width: 300, height: 400))]),
      "Popover etwas unter der Menüleiste zählt")
check(Rules.pointIsInMenuBarPanel(CGPoint(x: 1200, y: 1300), screen: CGRect(x: 0, y: 1080, width: 1470, height: 956),
                                  menuBarHeight: 37, windows: [window(CGRect(x: 1100, y: 1123, width: 300, height: 400))], me: 7),
      "Popover auf einem Bildschirm, der nicht oben links liegt")
func panels(_ windows: [[String: Any]]) -> [CGRect] {
    Rules.menuBarPanels(screen: screenRect, menuBarHeight: 37, windows: windows, me: 7)
}
check(panels([window(popover)]) == [popover], "offenes Popover zählt auch ohne Maus darin")
check(panels([window(screenRect), window(popover, layer: 0), window(popover, pid: 7)]).isEmpty,
      "ohne Popover: Overlay, App-Fenster und eigenes Fenster zählen nicht")
check(panels([window(CGRect(x: 1600, y: 37, width: 300, height: 400))]).isEmpty, "Popover auf einem anderen Bildschirm zählt hier nicht")
check(panels([window(CGRect(x: 1443, y: 1, width: 28, height: 28), layer: 2147483630, pid: 150, owner: "Window Server")]).isEmpty,
      "Punkt für Mikrofon oder Kamera in Benutzung (gemessen: Window Server, 28 × 28 oben rechts) ist kein Popover")

// MARK: macOS' Reihe links der Notch

check(Rules.macOSRow(identifier: "menu-bar-overflow-indicator-expanded") == .open
      && Rules.macOSRow(identifier: "menu-bar-overflow-indicator") == .closed
      && Rules.macOSRow(identifier: nil) == nil && Rules.macOSRow(identifier: "") == nil,
      "Zustand der Reihe aus der Kennung des «-Knopfs")
var follow = Rules.RowFollow()
check(!follow.closedByMacOS(.closed), "zu, ohne vorher offen gewesen zu sein: nichts tun")
check(!follow.closedByMacOS(.open) && !follow.closedByMacOS(nil) && !follow.closedByMacOS(.open),
      "offen und unlesbar: nichts tun")
check(follow.closedByMacOS(.closed), "macOS hat die Reihe geschlossen")
check(!follow.closedByMacOS(.closed), "nur einmal pro Öffnen")
follow = Rules.RowFollow()
check(!follow.closedByMacOS(nil) && !follow.closedByMacOS(.closed), "Knopf weg, dann zu: nichts tun")

// MARK: Notch-Warteschlange

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

func finish() -> Never {
    print(failures == 0 ? "\nalle Prüfungen bestanden" : "\n\(failures) Prüfung(en) fehlgeschlagen")
    exit(failures == 0 ? 0 : 1)
}

guard NotchGeometry.current() != nil else {
    print("skip  Notch-Warteschlange (kein Bildschirm)")
    finish()
}

// Strom ab läuft, Stromsparmodus und Akku warten. Genau in der kurzen Pause nach dem
// Zuklappen kommt die Lautstärke: Danach müssen beide wartenden Anzeigen noch kommen.
let hud = NotchHUD()
hud.show(SystemEvents.powerContent(power(false, 19)))
hud.show(SystemEvents.lowPowerContent(true))
hud.show(SystemEvents.lowBatteryContent(19))
var shown: [String] = []
var injected = false
let started = Date()
let poll = Timer(timeInterval: 0.005, repeats: true) { _ in
    if let kind = hud.current?.kind, shown.last != kind { shown.append(kind) }
    if !injected, hud.current == nil, !hud.queue.isEmpty {
        injected = true
        hud.show(SystemEvents.volumeContent(0.5, muted: false, previous: 0.4375))
    }
    let done = injected && hud.current == nil && hud.queue.isEmpty
    if done || Date().timeIntervalSince(started) > 20 {
        check(shown == ["power", "volume", "lowPowerMode", "lowBattery"],
              "Warteschlange verliert nichts, wenn eine Taste in die Pause fällt (\(shown.joined(separator: ", ")))")
        poll.invalidate()
        placementTest()
    }
}
RunLoop.main.add(poll, forMode: .common)

// Kommt eine Darstellung dazu (iPad per Sidecar, Monitor), verschiebt AppKit jedes Fenster, das ganz im
// Menüleistenstreifen liegt: ein sichtbares sofort, ein verstecktes beim nächsten Einblenden. Gemessen
// 15.12. mit einer virtuellen Darstellung: immer an den unteren Rand über dem Dock, egal wie groß die neue
// Darstellung ist. Auf anderen Macs kann das Ziel anders sein, deshalb hier mehrere Richtungen und Weiten.
// Das Verschieben beim Einblenden bildet ein Ersatz für orderFrontRegardless nach, der nur NotchPanel betrifft.
var displaceOnOrderIn: CGVector?
do {
    let selector = #selector(NSWindow.orderFrontRegardless)
    let original = method_getImplementation(class_getInstanceMethod(NSWindow.self, selector)!)
    typealias Order = @convention(c) (NSWindow, Selector) -> Void
    let orderFront = unsafeBitCast(original, to: Order.self)
    let replacement: @convention(block) (NSWindow) -> Void = { window in
        orderFront(window, selector)
        if let shift = displaceOnOrderIn {
            displaceOnOrderIn = nil
            window.setFrameOrigin(NSPoint(x: window.frame.minX + shift.dx, y: window.frame.minY + shift.dy))
        }
    }
    class_addMethod(NotchPanel.self, selector, imp_implementationWithBlock(replacement),
                    method_getTypeEncoding(class_getInstanceMethod(NSWindow.self, selector)!))
}

enum Moment { case hidden, orderIn, visible }
let displacements: [(String, Moment, CGVector)] = [
    ("versteckt nach unten (wie mit dem iPad)", .hidden, CGVector(dx: 0, dy: -832)),
    ("versteckt nach oben aus dem Bildschirm", .hidden, CGVector(dx: 0, dy: 300)),
    ("beim Einblenden nach unten", .orderIn, CGVector(dx: 0, dy: -832)),
    ("beim Einblenden schräg", .orderIn, CGVector(dx: 211, dy: -417)),
    ("während der Anzeige nach unten", .visible, CGVector(dx: 0, dy: -832)),
    ("während der Anzeige zur Seite", .visible, CGVector(dx: -350, dy: 0)),
]
let placed = NotchHUD()

func placementTest() {
    var step = -1          // -1: erste Anzeige, legt das Fenster an
    var phase = 0          // 0: warten bis frei, 1: Anzeige läuft
    var shownAt = Date()
    var checked = false
    let started = Date()
    let wait = Timer(timeInterval: 0.01, repeats: true) { timer in
        MainActor.assumeIsolated {
            guard let expected = NotchGeometry.current()?.panelFrame else { finish() }
            let frame = { placed.panel?.frame ?? .zero }
            if Date().timeIntervalSince(started) > 60 {
                check(false, "Notch-Fenster: Zeit abgelaufen bei Schritt \(step)")
                timer.invalidate()
                finish()
            }
            if phase == 0 {
                guard placed.current == nil else { return }
                step += 1
                if step > displacements.count { timer.invalidate(); finish() }
                let content = SystemEvents.lowPowerContent(step % 2 == 0)
                if step == 0 {
                    placed.show(content)
                    check(NotchGeometry.isPlaced(frame(), at: expected), "Notch-Fenster sitzt an der Notch (\(frame()) statt \(expected))")
                    phase = 1
                    return
                }
                let (name, moment, shift) = displacements[step - 1]
                switch moment {
                case .hidden:
                    if let panel = placed.panel { panel.setFrameOrigin(NSPoint(x: panel.frame.minX + shift.dx, y: panel.frame.minY + shift.dy)) }
                    placed.show(content)
                    check(NotchGeometry.isPlaced(frame(), at: expected), "Bildschirme geändert, \(name): Anzeige an der Notch (\(frame()))")
                    checked = true
                case .orderIn:
                    displaceOnOrderIn = shift
                    placed.show(content)
                    check(displaceOnOrderIn == nil, "Nachbau hat beim Einblenden verschoben")
                    check(NotchGeometry.isPlaced(frame(), at: expected), "Bildschirme geändert, \(name): Anzeige an der Notch (\(frame()))")
                    checked = true
                case .visible:
                    placed.show(content)
                    if let panel = placed.panel { panel.setFrameOrigin(NSPoint(x: panel.frame.minX + shift.dx, y: panel.frame.minY + shift.dy)) }
                    checked = false
                }
                shownAt = Date()
                phase = 1
                return
            }
            // Anzeige läuft
            if !checked, step > 0, Date().timeIntervalSince(shownAt) > 0.1 {
                checked = true
                check(NotchGeometry.isPlaced(frame(), at: expected),
                      "Bildschirme geändert, \(displacements[step - 1].0): nach 0,1 s wieder an der Notch (\(frame()))")
            }
            if placed.current == nil { phase = 0 }
        }
    }
    RunLoop.main.add(wait, forMode: .common)
}
app.run()
