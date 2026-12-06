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
