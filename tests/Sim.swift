// Nachgebautes macOS 27 für die Prüfungen: die Menüleiste eines 13-Zoll-MacBook mit Notch, der
// Überlauf hinter «, macOS' Reihe links der Notch und die Verzögerung, mit der macOS neu anordnet.
// Die Zahlen sind an der echten Leiste gemessen (docs/macos-menu-bar.md). Ändert macOS sein
// Verhalten, gehört das zuerst hierher; dann zeigen die Prüfungen, was in Tresen nicht mehr passt.

import CoreGraphics
import Foundation

final class SimBar: BarSensors {
    static let builtIn = BarScreen(frame: CGRect(x: 0, y: 0, width: 1470, height: 956), notchLeft: 645.5, notchRight: 645.5)
    static let externalScreen = BarScreen(frame: CGRect(x: 1470, y: 0, width: 1920, height: 1080), notchLeft: nil, notchRight: nil)
    static let barHeight: CGFloat = 33
    /// Das letzte Icon (die Uhr) endet 21 pt vor dem rechten Rand.
    static let rightPadding: CGFloat = 21
    /// Rechts der Notch bleibt Platz für « (gemessen: « bei 854, die Notch endet bei 824,5).
    static let indicatorSpace: CGFloat = 29.5
    /// Auf einem Bildschirm ohne Notch beginnen die Icons erst rechts der App-Menüs.
    static let appMenusWidth: CGFloat = 700
    /// Breite des Strichs: Länge (oder das 6 pt breite Bild) plus 16 pt Abstand.
    static func dividerWidth(_ length: CGFloat?) -> CGFloat { (length ?? 6) + 16 }

    var now: TimeInterval = 1000
    var dividerChanged: TimeInterval = 1000

    // Was gerade gilt; macOS zeigt es erst nach `delay` (siehe shown).
    var external = false
    /// Icons links vom Strich (versteckt) und rechts davon (immer sichtbar), je von links nach rechts.
    /// Wie an der gemessenen Leiste: Der Strich steht gezeigt bei x = 1093, das linke Icon passt nie.
    var hiddenItems: [CGFloat] = [30, 40, 30, 32, 38, 37, 37]
    var visibleItems: [CGFloat] = [32, 43, 32, 38, 42, 42, 105]
    var length: CGFloat?
    /// Rechtes Ende des Namens der aktiven App (kurzer Name: 98, Finder: 105, Systemeinstellungen: 200).
    var appMenuEnd: CGFloat = 98
    /// Um so viel schätzt Tresen das Ende zu weit rechts (LiveBar.appNameEnd: bis 3 pt).
    var nameEstimateError: CGFloat = 2
    /// Die App gibt ihr Menü über die Bedienungshilfen heraus; dann liest Tresen das Ende genau.
    var nameReadable = true
    var appNameEnd: CGFloat? {
        let estimated = appMenuEnd + nameEstimateError
        return axAllowed && nameReadable ? max(appMenuEnd, estimated) : estimated
    }
    var rowOpen = false
    var axAllowed = true
    /// MenuBarAgent antwortet bis dahin nicht (unknown) oder liefert die Leiste ohne « (missing).
    var stall: (until: TimeInterval, value: Indicator)?
    /// So oft hat Tresen « gelesen.
    private(set) var indicatorReads = 0
    var mouseInMenuBar = false
    var menuOpen = false
    var mouseInPanel = false
    var panelOpen = false
    var autoHideSeconds: Double = 10
    var overflowMargin: Double = 12
    /// Bis macOS nach einer Änderung neu anordnet.
    var delay: TimeInterval = 0.2
    /// Bis AppKit Tresen die neue Lage, die neue Sichtbarkeit und MenuBarAgent den neuen «-Zustand
    /// meldet. Die drei kommen getrennt an, in beliebiger Reihenfolge.
    var lagFrame: TimeInterval = 0
    var lagVisible: TimeInterval = 0
    var lagAX: TimeInterval = 0

    /// Was macOS gerade zeigt.
    struct Layout: Equatable {
        var external = false
        var divider = CGRect.zero
        var dividerVisible = false
        var dividerOverflowed = false
        var dividerInRow = false
        /// Icons hinter « (ohne den Strich).
        var overflowCount = 0
        var indicator = false
        var rowOpen = false
    }
    /// Was auf dem Bildschirm steht (danach richten sich die Regeln aus Sicht des Nutzers).
    private(set) var shown = Layout()
    /// Was davon bei Tresen schon angekommen ist (danach entscheidet Tresen).
    private(set) var seen = Layout()
    private(set) var pendingAt: TimeInterval?
    private var dueFrame: TimeInterval?
    private var dueVisible: TimeInterval?
    private var dueAX: TimeInterval?

    var screen: BarScreen? { seen.external ? Self.externalScreen : Self.builtIn }
    var divider: (frame: CGRect, visible: Bool)? { (seen.divider, seen.dividerVisible) }
    var indicator: Indicator {
        guard axAllowed else { return .unknown }
        indicatorReads += 1
        if let stall, now < stall.until { return stall.value }
        guard seen.indicator else { return .missing }
        return seen.rowOpen ? .open : .closed
    }

    /// Nächster Zeitpunkt, zu dem sich an der Leiste oder an Tresens Sicht darauf etwas ändert.
    var nextChange: TimeInterval? { [pendingAt, dueFrame, dueVisible, dueAX].compactMap { $0 }.min() }

    /// Sofort so zeigen, wie es gerade gilt (zu Beginn einer Prüfung).
    func settleNow() {
        shown = target()
        seen = shown
        pendingAt = nil
        (dueFrame, dueVisible, dueAX) = (nil, nil, nil)
    }

    func target() -> Layout {
        let screen = external ? Self.externalScreen : Self.builtIn
        var layout = Layout()
        layout.external = external
        let y = screen.frame.maxY - Self.barHeight
        let leftEdge = screen.hasNotch ? screen.notchRightEdge + Self.indicatorSpace : screen.frame.minX + Self.appMenusWidth
        let width = Self.dividerWidth(length)
        var x = screen.frame.maxX - Self.rightPadding
        var overflow = false
        var overflowedRightOfDivider: CGFloat = 0
        // Von rechts nach links; was nicht mehr passt, kommt mit allem links davon hinter «.
        for item in visibleItems.reversed() {
            x -= item
            if x < leftEdge { overflow = true }
            if overflow {
                layout.overflowCount += 1
                overflowedRightOfDivider += item
            }
        }
        x -= width
        if x < leftEdge { overflow = true }
        if overflow {
            layout.dividerOverflowed = true
        } else {
            layout.divider = CGRect(x: x, y: y, width: width, height: Self.barHeight)
            layout.dividerVisible = true
        }
        for item in hiddenItems.reversed() {
            x -= item
            if x < leftEdge { overflow = true }
            if overflow { layout.overflowCount += 1 }
        }
        // « fehlt ganz, wenn der Strich im Überlauf breiter ist, als macOS' Reihe zwischen dem Namen
        // der aktiven App und der Notch zeigen kann (gemessen: Platz links − Ende des Namens − 44 pt).
        let tooWide = layout.dividerOverflowed && screen.hasNotch
            && (length ?? 6) > (screen.notchLeft ?? 0) - appMenuEnd - 44
        layout.indicator = (layout.overflowCount > 0 || layout.dividerOverflowed) && !tooWide
        layout.rowOpen = rowOpen && layout.indicator
        if layout.dividerOverflowed {
            if layout.rowOpen {
                // In macOS' Reihe in derselben Reihenfolge, das Rechteste direkt links der Notch.
                let rowRight = screen.frame.minX + (screen.notchLeft ?? 0) - 4
                layout.divider = CGRect(x: rowRight - overflowedRightOfDivider - width, y: y, width: width, height: Self.barHeight)
                layout.dividerVisible = true
                layout.dividerInRow = true
            } else {
                // Unsichtbar unter der Notch geparkt (gemessen: x = 788).
                layout.divider = CGRect(x: screen.notchRightEdge - 36.5, y: y, width: width, height: Self.barHeight)
            }
        }
        return layout
    }

    /// Tresen setzt die Länge. macOS bringt die neue Breite sofort am alten Platz an (der Strich ragt
    /// dann nach rechts) und ordnet erst nach `delay` neu an. true, wenn sich am Strich etwas änderte.
    func setLength(_ new: CGFloat?) -> Bool {
        guard new != length else { return false }
        length = new
        // Die Größe setzt AppKit selbst, sie kommt sofort an.
        shown.divider.size.width = Self.dividerWidth(new)
        seen.divider.size.width = Self.dividerWidth(new)
        dividerChanged = now
        relayout()
        return true
    }

    /// macOS ordnet nach `delay` neu an; Änderungen kurz hintereinander auf einmal.
    func relayout() {
        if pendingAt == nil { pendingAt = now + delay }
    }

    /// Für occlusionFlickers: meldet den geparkten Strich als sichtbar und plant die Rücknahme.
    func flickerVisible() -> Bool {
        guard !shown.dividerVisible, !seen.dividerVisible else { return false }
        seen.dividerVisible = true
        seen.divider = shown.divider
        dividerChanged = now
        dueVisible = now + 0.3
        return true
    }

    /// Was jetzt fällig ist: macOS ordnet neu an, oder eine Meldung kommt bei Tresen an. true, wenn
    /// AppKit Tresen dabei eine Änderung am Strich meldet (Lage oder Sichtbarkeit).
    func advance() -> Bool {
        if let pending = pendingAt, pending <= now {
            pendingAt = nil
            let new = target()
            if !new.indicator { rowOpen = false }
            shown = new
            if dueFrame == nil, seen.divider != shown.divider || seen.dividerInRow != shown.dividerInRow || seen.external != shown.external {
                dueFrame = now + lagFrame
            }
            if dueVisible == nil, seen.dividerVisible != shown.dividerVisible { dueVisible = now + lagVisible }
            if dueAX == nil, seen.indicator != shown.indicator || seen.rowOpen != shown.rowOpen { dueAX = now + lagAX }
        }
        var changed = false
        if let due = dueFrame, due <= now {
            dueFrame = nil
            changed = seen.divider != shown.divider
            seen.divider = shown.divider
            seen.dividerInRow = shown.dividerInRow
            seen.external = shown.external
        }
        if let due = dueVisible, due <= now {
            dueVisible = nil
            changed = changed || seen.dividerVisible != shown.dividerVisible
            seen.dividerVisible = shown.dividerVisible
        }
        if let due = dueAX, due <= now {
            dueAX = nil
            seen.indicator = shown.indicator
            seen.rowOpen = shown.rowOpen
        }
        if changed { dividerChanged = now }
        return changed
    }

    /// Klick auf « oder »: öffnet oder schließt macOS' Reihe.
    func pressIndicator() {
        guard shown.indicator else { return }
        rowOpen = !shown.rowOpen
        relayout()
    }

    /// Über die Bedienungshilfen, wie MacOSRow.close: nur mit Erlaubnis und nur, wenn offen.
    func axClose() {
        guard axAllowed, shown.rowOpen else { return }
        rowOpen = false
        relayout()
    }

    /// Breite, die Tresen zum Verstecken messen würde, wenn der Strich gerade gezeigt wäre.
    func neededLength() -> CGFloat? {
        let saved = (length, rowOpen)
        length = nil
        rowOpen = false
        defer { (length, rowOpen) = saved }
        let layout = target()
        guard !external, layout.dividerVisible else { return nil }
        return layout.divider.maxX - Self.builtIn.notchRightEdge + overflowMargin
    }
}

/// Tresen (Hider) an der nachgebauten Leiste: Sekundentakt, geplante Nachprüfungen und eine Schlange
/// für Ereignisse wie in main.swift, dazu die Regeln, die aus Sicht des Nutzers immer gelten müssen.
final class SimRun {
    let bar = SimBar()
    private(set) var hider = Hider()
    private var queue: [Hider.Event] = []
    private var nextSecond: TimeInterval
    private var wakeAt: TimeInterval?
    private let start: TimeInterval
    private(set) var trace: [String] = []
    private(set) var violations: [String] = []
    private(set) var problems: [String] = []
    private(set) var hides: [TimeInterval] = []
    private(set) var shows: [TimeInterval] = []
    private(set) var cannotHide = 0
    private var lastUser: TimeInterval
    private var lastShow: TimeInterval
    private var idleSince: TimeInterval
    private var lastPaused: TimeInterval
    private var lastSetting: TimeInterval
    private var lastIndicatorClick: TimeInterval
    private var lastStall: TimeInterval = -.infinity
    private var badSince: [String: TimeInterval] = [:]

    init(_ configure: (SimBar) -> Void = { _ in }) {
        configure(bar)
        bar.settleNow()
        start = bar.now
        nextSecond = bar.now + 1
        lastUser = bar.now
        lastShow = bar.now
        idleSince = bar.now
        lastPaused = -.infinity
        lastSetting = -.infinity
        lastIndicatorClick = -.infinity
    }

    var now: TimeInterval { bar.now }
    /// Der Strich liegt hinter «, und « ist da.
    var isHidden: Bool { bar.length != nil && !bar.shown.dividerVisible && bar.shown.indicator }
    /// Alles gezeigt: Strich schmal und rechts der Notch.
    var isShown: Bool { bar.length == nil && bar.shown.dividerVisible && !bar.shown.dividerInRow }

    func launch(firstRun: Bool = false) {
        log("Start")
        send(.launch(firstRun: firstRun))
    }

    func send(_ event: Hider.Event) {
        queue.append(event)
        while !queue.isEmpty {
            let next = queue.removeFirst()
            let failures = hider.failures
            let waiting = hider.waitingForRow
            let effects = hider.step(next, bar)
            for effect in effects { apply(effect) }
            if hider.failures > failures { auditGiveUp() }
            if hider.waitingForRow, !waiting { auditRowWait() }
            wakeAt = hider.nextWake
        }
        audit()
    }

    private func apply(_ effect: Hider.Effect) {
        switch effect {
        case .show:
            shows.append(now)
            lastShow = now
            if bar.setLength(nil) { queue.append(.recheck) }
        case .hide(let length):
            hides.append(now)
            if bar.setLength(length) { queue.append(.recheck) }
        case .closeRow:
            bar.axClose()
        case .cannotHide:
            cannotHide += 1
        case .note(let text):
            log("Tresen: \(text) | \(hider.summary)")
        case .problem(let text):
            problems.append(text)
            log("Tresen, abgefangen: \(text)")
        }
    }

    /// Zeit vergehen lassen: Sekundentakt, geplante Nachprüfungen und macOS' Neuanordnung in ihrer
    /// zeitlichen Reihenfolge.
    func wait(_ seconds: TimeInterval) {
        let end = now + seconds
        while true {
            let next = min(nextSecond, wakeAt ?? .infinity, bar.nextChange ?? .infinity)
            guard next <= end else { break }
            bar.now = next
            if let change = bar.nextChange, change <= next {
                // AppKit meldet Lage und Sichtbarkeit (Tresen entscheidet neu), MenuBarAgent meldet nichts.
                if bar.advance() { send(.recheck) } else { audit() }
            } else if let wake = wakeAt, wake <= next {
                wakeAt = nil
                send(.recheck)
            } else {
                nextSecond += 1
                send(.second)
            }
        }
        bar.now = end
        audit()
    }

    // MARK: Was der Nutzer tut

    private func user(_ what: String, _ change: () -> Void = {}) {
        lastUser = now
        log("Nutzer: \(what)")
        change()
        audit()
    }

    func clickIndicator() {
        user("klickt «") {
            lastIndicatorClick = now
            bar.mouseInMenuBar = true
            bar.pressIndicator()
        }
    }

    func mouse(inMenuBar: Bool) {
        user(inMenuBar ? "Maus in die Leiste" : "Maus aus der Leiste") { bar.mouseInMenuBar = inMenuBar }
    }

    /// Klick irgendwohin außerhalb der Leiste; macOS schließt dabei seine Reihe, Tresen erfährt nichts.
    func clickElsewhere() {
        user("klickt woanders hin") {
            if bar.rowOpen {
                bar.rowOpen = false
                bar.relayout()
            }
        }
    }

    /// MenuBarAgent ist kurz beschäftigt: Abfragen bleiben ohne Antwort oder liefern die Leiste ohne «.
    func agentStalls(for seconds: TimeInterval, missing: Bool) {
        user("MenuBarAgent stockt \(String(format: "%.1f", seconds)) s" + (missing ? ", ohne «" : "")) {
            bar.stall = (now + seconds, missing ? .missing : .unknown)
            lastStall = now + seconds
        }
    }

    /// AppKit meldet den versteckten, unter der Notch geparkten Strich kurz als sichtbar. An der echten
    /// Leiste nicht beobachtet; angenommen, weil AppKit Lage und Sichtbarkeit getrennt meldet.
    func occlusionFlickers() {
        user("AppKit meldet den geparkten Strich kurz als sichtbar")
        guard bar.flickerVisible() else { return }
        send(.recheck)
        wait(0.3)
        if bar.advance() { send(.recheck) }
    }

    /// Ein Menü geht auf; macOS schließt dabei seine Reihe.
    func menu(open: Bool) {
        user(open ? "Menü auf" : "Menü zu") {
            bar.menuOpen = open
            if open, bar.rowOpen {
                bar.rowOpen = false
                bar.relayout()
            }
        }
    }

    func panel(open: Bool, mouseInside: Bool = false) {
        user(open ? "Popover auf" + (mouseInside ? ", Maus darin" : "") : "Popover zu") {
            bar.panelOpen = open
            bar.mouseInPanel = open && mouseInside
        }
    }

    func switchApp(nameEnd: CGFloat) {
        user("App vorne, Name endet bei \(Int(nameEnd))") {
            bar.appMenuEnd = nameEnd
            bar.relayout()
        }
        send(.appActivated)
    }

    /// Die Menüleiste wechselt auf einen Bildschirm ohne Notch oder zurück.
    func display(external: Bool) {
        user(external ? "Monitor ohne Notch" : "zurück an der Notch") {
            bar.external = external
            bar.relayout()
        }
        bar.dividerChanged = now
        send(.screenChanged)
    }

    /// Mit getrennten Spaces wandert die aktive Menüleiste samt Strich auf den Bildschirm, auf dem der
    /// Nutzer klickt. macOS meldet dabei keinen Bildschirmwechsel.
    func menuBarMoves(external: Bool) {
        user(external ? "Menüleiste wandert auf den Monitor" : "Menüleiste wandert zurück") {
            bar.external = external
            bar.relayout()
        }
    }

    /// Auflösung oder Anordnung geändert, die Leiste bleibt, wo sie ist.
    func displaySettingsChanged() {
        user("Bildschirm neu eingestellt") { bar.relayout() }
        bar.dividerChanged = now
        send(.screenChanged)
    }

    func systemWake() {
        user("Aufwachen")
        send(.systemWake)
    }

    /// Ein Programm mit Menüleisten-Icon startet; das neue Icon steht ganz links.
    func appLaunches(width: CGFloat) {
        user("Icon kommt dazu") {
            bar.hiddenItems.insert(width, at: 0)
            bar.relayout()
        }
    }

    /// Ein Programm mit Menüleisten-Icon endet.
    func appQuits(visible: Bool, index: Int) {
        user("Icon verschwindet (\(visible ? "sichtbar" : "versteckt"))") {
            if visible, bar.visibleItems.count > 1 {
                bar.visibleItems.remove(at: index % (bar.visibleItems.count - 1))
            } else if !visible, !bar.hiddenItems.isEmpty {
                bar.hiddenItems.remove(at: index % bar.hiddenItems.count)
            }
            bar.relayout()
        }
    }

    func command(_ event: Hider.Event) {
        user("\(event)")
        send(event)
    }

    func setAutoHide(_ seconds: Double) {
        user("Automatisch verstecken: \(Int(seconds)) s") {
            bar.autoHideSeconds = seconds
            lastSetting = now
        }
        send(.autoHideChanged)
    }

    // MARK: Regeln aus Sicht des Nutzers

    /// Jede Regel hat eine Frist, weil macOS und Tresen kurz brauchen.
    private func audit() {
        let s = bar.shown
        let screen = s.external ? SimBar.externalScreen : SimBar.builtIn
        if bar.mouseInMenuBar || bar.menuOpen || bar.mouseInPanel { idleSince = now }
        // Nach einer Pause (oder solange die App vorne zu langen Namen hat) wartet Tresen wieder die
        // ganze Zeit fürs automatische Verstecken ab.
        if hider.isPaused(at: now) || hider.blockedByApp || !screen.hasNotch { lastPaused = now }
        hold("versteckte Icons unerreichbar, « fehlt",
             screen.hasNotch && (s.overflowCount > 0 || s.dividerOverflowed) && !s.indicator, grace: 4)
        hold("breiter Strich in macOS' Reihe links der Notch", s.dividerInRow && (bar.length ?? 0) > 50, grace: 4)
        hold("breiter Strich rechts der Notch",
             s.dividerVisible && !s.dividerInRow && (bar.length ?? 0) > 50, grace: 2.5)
        hold("versteckt auf einem Bildschirm ohne Notch", !screen.hasNotch && bar.length != nil, grace: 2.5)
        if screen.hasNotch, let length = bar.length {
            let right = screen.frame.maxX - screen.notchRightEdge
            if length > right - 1 {
                violate("Strich breiter als erlaubt (\(Int(length)) pt)")
            }
        }
        let shouldHide = screen.hasNotch && bar.autoHideSeconds > 0 && !hider.holdOpen && !hider.isPaused(at: now)
            && !hider.blockedByApp
            && bar.length == nil && s.dividerVisible && !s.dividerInRow
        hold("versteckt nicht, obwohl niemand die Leiste benutzt",
             shouldHide && now - max(idleSince, lastShow, lastPaused, lastSetting) > bar.autoHideSeconds + 1, grace: 3)
        let quiet = hides.filter { $0 > max(lastUser, now - 30) }.count
        if quiet > 3 { violate("flackert: \(quiet)-mal versteckt in 30 s ohne Zutun") }
    }

    /// Aufgeben (5 Minuten Pause und mehr) ist nur richtig, wenn Verstecken gerade wirklich nicht geht.
    private func auditGiveUp() {
        let reason = hider.pauseReason ?? "?"
        let legit: Bool
        switch reason {
        case "passt nie":
            // Der nötige Strich wäre breiter als erlaubt, oder es lässt sich gerade nicht messen.
            let screen = SimBar.builtIn
            let right = screen.frame.maxX - screen.notchRightEdge
            let limit = Rules.maxHiddenLength(right: right, left: screen.notchLeft ?? right, appNameEnd: 90)
            legit = bar.neededLength().map { $0 + 1 > limit } ?? true
        case "« fehlt":
            // Nur wenn Tresen den Namen der App zu kurz angenommen hat; ein kurzes Stocken von
            // MenuBarAgent reicht nicht.
            legit = (bar.appNameEnd ?? 200) < bar.appMenuEnd
        default:
            // „macOS ordnet nicht neu an“: Hier ordnet macOS immer in unter einer Sekunde neu an.
            legit = false
        }
        if !legit { violate("unnötig aufgegeben (\(reason))") }
    }

    /// Warten, bis macOS' Reihe zu ist, ist nur richtig, wenn Tresen sie nicht schließen konnte.
    private func auditRowWait() {
        let legit = !bar.axAllowed || now - lastIndicatorClick < 5 || now - lastStall < 4
        if !legit { violate("unnötig gewartet (Reihe offen)") }
    }

    private func hold(_ rule: String, _ bad: Bool, grace: TimeInterval) {
        guard bad else {
            badSince[rule] = nil
            return
        }
        let since = badSince[rule] ?? now
        badSince[rule] = since
        if now - since > grace { violate(rule) }
    }

    private func violate(_ rule: String) {
        guard !violations.contains(where: { $0.hasPrefix(rule) }) else { return }
        violations.append("\(rule) (bei \(String(format: "%.1f", now - start)) s)")
        log("REGEL VERLETZT: \(rule)")
    }

    private func log(_ text: String) {
        trace.append(String(format: "%7.2f  ", now - start) + text)
        if trace.count > 600 { trace.removeFirst(trace.count - 600) }
    }
}

/// Wiederholbarer Zufall (SplitMix64): Derselbe Startwert ergibt denselben Ablauf.
struct SeededRandom {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.upperBound - range.lowerBound + 1))
    }

    mutating func double(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + Double(next() >> 11) / Double(1 << 53) * (range.upperBound - range.lowerBound)
    }

    mutating func chance(_ p: Double) -> Bool { double(0...1) < p }

    mutating func pick<T>(_ options: [T]) -> T { options[int(0...(options.count - 1))] }
}
