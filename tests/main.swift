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
check(Rules.maxHiddenLength(right: 645.5, left: 645.5) == 395.5,
      "13-Zoll-Notch: Platz für macOS' Reihe begrenzt, nicht der Platz rechts")
check(Rules.maxHiddenLength(right: 300, left: 645.5) == 299, "wenig Platz rechts: der begrenzt")
check(Rules.hiddenLength(free: 588, margin: 12, extra: 0, limit: Rules.maxHiddenLength(right: 645.5, left: 645.5)) <= 401,
      "fast der ganze Platz rechts gemessen: « bleibt trotzdem (höchstens 401 pt bei den Systemeinstellungen)")
check(Rules.retryPause(failures: 1) == 300 && Rules.retryPause(failures: 2) == 600 && Rules.retryPause(failures: 9) == 3600,
      "Pause nach dem Aufgeben: 5 Minuten, dann doppelt, höchstens 1 Stunde")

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
func window(_ rect: CGRect, layer: Int = 101, pid: Int = 42, alpha: Double = 1) -> [String: Any] {
    [kCGWindowLayer as String: layer, kCGWindowOwnerPID as String: pid, kCGWindowAlpha as String: alpha,
     kCGWindowBounds as String: rect.dictionaryRepresentation]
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
        finish()
    }
}
RunLoop.main.add(poll, forMode: .common)
app.run()
