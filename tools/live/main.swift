// Prüft das laufende Tresen an der echten Menüleiste: ./build.sh live
//
// Braucht einen Mac mit Notch, ein laufendes Tresen und die Bedienungshilfen für das Terminal
// (liest MenuBarAgent und drückt «). Bewegt weder Maus noch Tastatur und öffnet keine Apps; holt
// am Ende die App wieder nach vorne, die vorher vorne war. Dauert etwa eine Minute. Die Maus muss
// dabei außerhalb der Menüleiste bleiben, sonst wartet Tresen zu Recht mit dem Verstecken.
//
// Die Prüfungen in tests/ laufen gegen ein nachgebautes macOS (tests/Sim.swift). Diese hier
// zeigen, ob das echte macOS sich noch so verhält; nach jedem macOS-Update und vor jedem Release.

import AppKit

var failures = 0
func report(_ ok: Bool, _ name: String, _ detail: String = "") {
    print((ok ? "ok    " : "FEHLER ") + name + (detail.isEmpty ? "" : " (\(detail))"))
    if !ok { failures += 1 }
}
func skip(_ name: String, _ why: String) { print("skip  \(name) (\(why))") }

func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
    AXUIElementSetMessagingTimeout(element, 0.5)
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func frame(_ element: AXUIElement) -> CGRect? {
    guard let position = attr(element, kAXPositionAttribute), let size = attr(element, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero, extent = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &point)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    return CGRect(origin: point, size: extent)
}

func statusItems(bundle: String) -> [AXUIElement] {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first,
          let bar = attr(AXUIElementCreateApplication(app.processIdentifier), "AXExtrasMenuBar") else { return [] }
    return attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

/// macOS' «-Knopf: offen (Reihe links der Notch sichtbar), zu, oder nil, wenn er fehlt.
func indicator() -> (element: AXUIElement, open: Bool)? {
    for item in statusItems(bundle: "com.apple.MenuBarAgent") {
        switch attr(item, kAXIdentifierAttribute) as? String {
        case "menu-bar-overflow-indicator": return (item, false)
        case "menu-bar-overflow-indicator-expanded": return (item, true)
        default: continue
        }
    }
    return nil
}

guard AXIsProcessTrusted() else {
    print("Das Terminal braucht die Bedienungshilfen: Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen.")
    exit(2)
}
guard !NSRunningApplication.runningApplications(withBundleIdentifier: "local.tresen").isEmpty else {
    print("Tresen läuft nicht.")
    exit(2)
}
guard let screen = NSScreen.screens.first(where: { $0.auxiliaryTopRightArea != nil }),
      let rightArea = screen.auxiliaryTopRightArea, let leftArea = screen.auxiliaryTopLeftArea else {
    print("Kein Bildschirm mit Notch.")
    exit(2)
}
let notchLeft = screen.frame.minX + leftArea.width
let notchRight = screen.frame.maxX - rightArea.width

/// Wo der Strich gerade steht. Was hinter « liegt, führt macOS in den Bedienungshilfen gar nicht.
enum Divider: Equatable { case shown, hidden, inRow, wideRightOfNotch, unknown }
func divider() -> Divider {
    guard let item = statusItems(bundle: "local.tresen").first else { return .hidden }
    guard let rect = frame(item) else { return .unknown }
    if rect.maxX <= notchLeft + 1 { return .inRow }
    if rect.minX < notchRight - 1 { return .unknown }
    return rect.width < 40 ? .shown : .wideRightOfNotch
}

func send(_ command: String) {
    DistributedNotificationCenter.default().postNotificationName(.init("local.tresen.command"), object: command,
                                                                 userInfo: nil, deliverImmediately: true)
    pause(0.6) // Tresen nimmt höchstens einen Befehl pro halbe Sekunde an.
}

func pause(_ seconds: Double) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }

/// Wartet höchstens `seconds`, bis die Bedingung gilt.
func within(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let end = Date(timeIntervalSinceNow: seconds)
    while Date() < end {
        if condition() { return true }
        pause(0.1)
    }
    return condition()
}

func mouseInMenuBar() -> Bool {
    let mouse = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return false }
    return mouse.y >= screen.frame.maxY - max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY) - 2
}

func activate(_ bundle: String) {
    let script = Process()
    script.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    script.arguments = ["-e", "tell application id \"\(bundle)\" to activate"]
    try? script.run()
    script.waitUntilExit()
}

pause(0.2)
let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
let started = Date()
let autoHide = UserDefaults(suiteName: "local.tresen")?.object(forKey: "autoHideSeconds") as? Double ?? 10
if mouseInMenuBar() {
    print("Bitte die Maus aus der Menüleiste nehmen …")
    guard within(15, { !mouseInMenuBar() }) else {
        print("Maus bleibt in der Menüleiste, abgebrochen.")
        exit(2)
    }
}

func runLog(_ predicate: String) -> [String] {
    let log = Process()
    let output = Pipe()
    log.executableURL = URL(fileURLWithPath: "/usr/bin/log")
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    log.arguments = ["show", "--start", formatter.string(from: started.addingTimeInterval(-1)), "--style", "compact",
                     "--predicate", "subsystem == \"local.tresen\"" + predicate]
    log.standardOutput = output
    try? log.run()
    log.waitUntilExit()
    return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(separator: "\n").map(String.init).filter { !$0.hasPrefix("Timestamp") && !$0.hasPrefix("Filtering") }
}

/// Breite, mit der Tresen zuletzt versteckt hat (aus seinem Protokoll).
func lastHiddenLength() -> Int? {
    guard let line = runLog("").last(where: { $0.contains(" hide | ") }),
          let range = line.range(of: #"length=(\d+)"#, options: .regularExpression) else { return nil }
    return Int(line[range].dropFirst("length=".count))
}

// 1. Verstecken: Der Strich liegt danach hinter «, und « ist da.
send("show")
_ = within(2) { divider() == .shown }
send("hide")
let hidden = within(3) { divider() == .hidden && indicator()?.open == false }
report(hidden, "Verstecken: Strich hinter «, « da", "Strich \(divider()), \(lastHiddenLength() ?? 0) pt breit")

// 2. Klick auf «: Tresen zeigt alles rechts der Notch.
if let button = indicator()?.element {
    AXUIElementPerformAction(button, kAXPressAction as CFString)
    report(within(2.5) { divider() == .shown }, "Klick auf «: alles sichtbar", "Strich \(divider())")

    // 3. Danach versteckt Tresen von selbst wieder und schließt macOS' Reihe.
    if autoHide > 0 {
        let again = within(autoHide + 5) { divider() == .hidden && indicator()?.open == false }
        report(again, "Nach \(Int(autoHide)) s wieder versteckt, macOS' Reihe zu",
               "Strich \(divider()), Reihe \(indicator().map { $0.open ? "offen" : "zu" } ?? "ohne «")")
    } else {
        skip("Automatisch wieder verstecken", "in Tresen ausgeschaltet")
    }
} else {
    report(false, "Klick auf «", "« fehlt")
}

// 4. Schließt macOS seine Reihe (hier: wir), versteckt Tresen gleich mit, statt die ganze Zeit zu warten.
send("hide")
if let button = indicator()?.element, autoHide > 3 {
    AXUIElementPerformAction(button, kAXPressAction as CFString)
    _ = within(2.5) { divider() == .shown }
    if let open = indicator(), open.open {
        pause(1.2) // Tresen muss die offene Reihe einmal gesehen haben.
        AXUIElementPerformAction(open.element, kAXPressAction as CFString)
        let quick = within(3) { divider() == .hidden }
        report(quick, "macOS' Reihe geschlossen: Tresen versteckt gleich mit", "Strich \(divider())")
    } else {
        skip("macOS' Reihe geschlossen", "alle Icons passen rechts der Notch, macOS' Reihe bleibt nicht offen")
    }
} else {
    skip("macOS' Reihe geschlossen", "kein « oder Wartezeit zu kurz")
}

// 5. Eine laufende App mit langem Namen vorne: « bleibt, oder Tresen zeigt alles. Holt kurz eine andere
// App nach vorne, deshalb nur, wenn gerade niemand am Mac tippt oder klickt.
send("hide")
let longNames = ["com.apple.systempreferences", "com.apple.ActivityMonitor", "com.apple.FontBook"]
let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
if idle < 20 {
    skip("App mit langem Namen", "am Mac wird gerade gearbeitet, keine App nach vorne holen")
} else if let long = longNames.first(where: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }) {
    activate(long)
    pause(3)
    let reachable = indicator() != nil || divider() == .shown
    report(reachable, "App mit langem Namen vorne: versteckte Icons bleiben erreichbar",
           "\(long), Strich \(divider()), « \(indicator() == nil ? "fehlt" : "da")")
    if let front { activate(front) }
    pause(1)
} else {
    skip("App mit langem Namen", "keine davon läuft (Systemeinstellungen, Aktivitätsanzeige, Schriftsammlung)")
}

// 6. Befehle im Halbsekundentakt: einmal gemessen, nie doppelt so breit.
send("show")
_ = within(2) { divider() == .shown }
for command in ["hide", "hide", "toggle", "toggle"] { send(command) }
let settled = within(3) { divider() == .hidden && indicator() != nil }
let width = lastHiddenLength() ?? 0
report(settled && width > 0 && width < 500, "Befehle schnell hintereinander: versteckt, Breite normal",
       "Strich \(divider()), \(width) pt breit")

// 7. Kommt eine Darstellung dazu (iPad per Sidecar, Monitor), verschiebt AppKit Fenster im Menüleistenstreifen.
// Die Notch-Anzeige muss trotzdem an der Notch erscheinen, beim nächsten Einblenden und während sie läuft.
// Legt dafür kurz eine leere virtuelle Darstellung an, wie Sidecar es intern auch tut, deshalb nur, wenn
// gerade niemand am Mac arbeitet.
/// Rahmen von Tresens Notch-Fenster in Bildschirmkoordinaten (oben links), dazu ob es gerade zu sehen ist.
func notchWindow() -> (rect: CGRect, visible: Bool)? {
    guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "local.tresen").first?.processIdentifier else { return nil }
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in list where window[kCGWindowOwnerPID as String] as? pid_t == pid
        && window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)) {
        guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
        return (rect, window[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }
    return nil
}

/// Leere virtuelle Darstellung (CGVirtualDisplay, nicht öffentlich). Verschwindet, sobald das Objekt freigegeben wird.
func addVirtualDisplay() -> NSObject? {
    guard let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
          let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
          let displayClass: AnyClass = NSClassFromString("CGVirtualDisplay"),
          let modeClass: AnyClass = NSClassFromString("CGVirtualDisplayMode"),
          let send = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend") else { return nil }
    typealias Alloc = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
    typealias InitWith = @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject) -> UnsafeMutableRawPointer?
    typealias InitMode = @convention(c) (UnsafeMutableRawPointer, Selector, UInt32, UInt32, Double) -> UnsafeMutableRawPointer?
    typealias Apply = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
    let alloc = unsafeBitCast(send, to: Alloc.self)
    let descriptor = descriptorClass.init()
    descriptor.setValue(DispatchQueue.main, forKey: "queue")
    descriptor.setValue("Tresen-Prüfung", forKey: "name")
    descriptor.setValue(1024, forKey: "maxPixelsWide")
    descriptor.setValue(768, forKey: "maxPixelsHigh")
    descriptor.setValue(NSValue(size: NSSize(width: 200, height: 150)), forKey: "sizeInMillimeters")
    for (key, value) in [("productID", 0x7e5e), ("vendorID", 0x7e5e), ("serialNum", 1)] { descriptor.setValue(value, forKey: key) }
    guard let rawDisplay = alloc(displayClass, NSSelectorFromString("alloc")),
          let initialized = unsafeBitCast(send, to: InitWith.self)(rawDisplay, NSSelectorFromString("initWithDescriptor:"), descriptor),
          let rawMode = alloc(modeClass, NSSelectorFromString("alloc")),
          let mode = unsafeBitCast(send, to: InitMode.self)(rawMode, NSSelectorFromString("initWithWidth:height:refreshRate:"), 1024, 768, 60)
    else { return nil }
    let display = Unmanaged<NSObject>.fromOpaque(initialized).takeRetainedValue()
    let settings = settingsClass.init()
    settings.setValue([Unmanaged<NSObject>.fromOpaque(mode).takeRetainedValue()], forKey: "modes")
    settings.setValue(0, forKey: "hiDPI")
    return unsafeBitCast(send, to: Apply.self)(display, NSSelectorFromString("applySettings:"), settings) ? display : nil
}

let primaryHeight = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
let notchTop = primaryHeight - screen.frame.maxY
func atNotch(_ rect: CGRect) -> Bool { abs(rect.minY - notchTop) <= 1 && abs(rect.midX - (notchLeft + notchRight) / 2) <= 1 }
let quiet = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
if quiet < 20 {
    skip("Darstellung dazu: Notch-Anzeige an der Notch", "am Mac wird gerade gearbeitet, keine Darstellung anlegen")
} else {
    _ = within(20) { notchWindow()?.visible != true }
    var extra = addVirtualDisplay()
    if extra == nil {
        skip("Darstellung dazu: Notch-Anzeige an der Notch", "virtuelle Darstellung lässt sich nicht anlegen")
    } else {
        pause(2)
        send("notch-demo")
        let next = notchWindow()
        report(next.map { atNotch($0.rect) } ?? false, "Darstellung dazu: nächste Notch-Anzeige an der Notch",
               next.map { "\($0.rect)" } ?? "kein Fenster")
        extra = nil
        pause(0.5)
        extra = addVirtualDisplay()
        pause(1)
        if let during = notchWindow(), during.visible {
            report(atNotch(during.rect), "Darstellung dazu während einer Anzeige: bleibt an der Notch", "\(during.rect)")
        } else {
            skip("Darstellung dazu während einer Anzeige", "Anzeige schon wieder zu")
        }
        extra = nil
        _ = within(20) { notchWindow()?.visible != true }
        pause(1)
    }
    _ = extra
}

// 8. Tresen hat währenddessen nichts abfangen müssen.
let problems = runLog(" AND messageType == error")
report(problems.isEmpty, "Protokoll: nichts abgefangen", problems.first ?? "")

if let front, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != front { activate(front) }
print(failures == 0 ? "\nalles in Ordnung" : "\n\(failures) Prüfung(en) fehlgeschlagen")
exit(failures == 0 ? 0 : 1)
