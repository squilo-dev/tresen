// Zeigen und Verstecken als eine einzige Entscheidung: Ereignis + was die Leiste gerade zeigt →
// neuer Zustand + Aufträge. Hier wird nichts direkt verändert und nichts verzögert ausgeführt.
// Timer und Benachrichtigungen lösen nur eine neue Entscheidung aus; was dann gilt, ergibt sich
// allein aus dem aktuellen Zustand. So lässt sich der ganze Ablauf in tests/ gegen ein
// nachgebautes macOS prüfen (tests/Sim.swift), auch in zufälligen Reihenfolgen.

import CoreGraphics
import Foundation

/// macOS' «-Knopf, über die Bedienungshilfen gelesen.
enum Indicator: Equatable {
    case closed
    /// Reihe links der Notch offen (nach einem Klick auf «).
    case open
    /// Die Leiste ließ sich lesen, aber « fehlt.
    case missing
    /// Ohne Bedienungshilfen nicht lesbar.
    case unknown

    var row: Rules.RowState? {
        switch self {
        case .open: .open
        case .closed: .closed
        case .missing, .unknown: nil
        }
    }
}

/// Bildschirm des Strichs. `notchLeft` und `notchRight` sind die Breiten der Flächen links und
/// rechts der Notch (auxiliaryTopLeftArea/-RightArea), nil ohne Notch.
struct BarScreen: Equatable {
    var frame: CGRect
    var notchLeft: CGFloat?
    var notchRight: CGFloat?

    var hasNotch: Bool { notchRight != nil }

    /// Rechter Rand der Notch. Über die Breite gerechnet (die Flächen liegen an den
    /// Bildschirmrändern), damit es auch neben einem zweiten Bildschirm stimmt.
    var notchRightEdge: CGFloat { notchRight.map { frame.maxX - $0 } ?? frame.midX }

    /// Liegt das Rechteck in macOS' aufgeklappter Reihe links der Notch?
    func isInRow(_ rect: CGRect) -> Bool {
        if let left = notchLeft { return rect.maxX <= frame.minX + left + 1 }
        return rect.maxX < frame.midX
    }

    /// Wo der Strich steht, so wie AppKit es meldet.
    func place(_ divider: (frame: CGRect, visible: Bool)) -> Place {
        guard divider.visible else { return .hidden }
        if isInRow(divider.frame) { return .row }
        if hasNotch, divider.frame.minX < notchRightEdge - 1 { return .underNotch }
        return .right
    }
}

enum Place: Equatable {
    /// Nicht zu sehen, also hinter «.
    case hidden
    /// In macOS' Reihe links der Notch.
    case row
    /// Unter der Notch. Dort parkt macOS, was hinter « liegt; AppKit meldet Lage und Sichtbarkeit
    /// getrennt, und kurz kann der Strich dort noch als sichtbar gelten (docs/macos-menu-bar.md, Punkt 4).
    case underNotch
    /// Rechts der Notch zu sehen.
    case right
}

/// Was Tresen über die Leiste weiß. Live: AppKit, Fensterliste und Bedienungshilfen
/// (LiveBar.swift); in den Prüfungen das nachgebaute macOS.
protocol BarSensors {
    /// Sekunden seit dem Systemstart.
    var now: TimeInterval { get }
    /// Fenster des Strichs (AppKit-Koordinaten) und ob es zu sehen ist.
    var divider: (frame: CGRect, visible: Bool)? { get }
    /// Letzte Änderung an Lage, Größe oder Sichtbarkeit des Strichs.
    var dividerChanged: TimeInterval { get }
    var screen: BarScreen? { get }
    var indicator: Indicator { get }
    var mouseInMenuBar: Bool { get }
    var menuOpen: Bool { get }
    /// Wo der Name der aktiven App in der Menüleiste endet (x ab dem linken Bildschirmrand).
    var appNameEnd: CGFloat? { get }
    /// Maus in einem Popover oder Panel eines Menüleisten-Icons.
    var mouseInPanel: Bool { get }
    /// Irgendwo steht ein solches Popover oder Panel offen.
    var panelOpen: Bool { get }
    var autoHideSeconds: Double { get }
    var overflowMargin: Double { get }
}

struct Hider {
    enum Event: Equatable {
        case launch(firstRun: Bool)
        /// Sekundentakt; nur er zählt die Zeit ohne Benutzung.
        case second
        /// Der Strich hat sich bewegt, oder eine geplante Nachprüfung (nextWake) ist fällig.
        case recheck
        case screenChanged
        case systemWake
        case appActivated
        case hideRequested(fromMenu: Bool)
        case showRequested
        case toggle
        case autoHideChanged
    }

    enum Effect: Equatable {
        /// Strich mit Bild und variabler Länge: alle Icons sichtbar.
        case show
        /// Ohne Bild und so breit, dass er und alles links davon hinter « rutscht.
        case hide(length: CGFloat)
        /// macOS' Reihe links der Notch schließen (über die Bedienungshilfen, nur wenn offen).
        case closeRow
        /// „Icons jetzt verstecken“ ging nicht.
        case cannotHide(noNotch: Bool)
        /// Fürs Protokoll.
        case note(String)
        /// Etwas lief nicht wie erwartet und wurde abgefangen.
        case problem(String)

        /// Ändert die Leiste; danach erst neu entscheiden, wenn macOS das umgesetzt hat.
        var changesBar: Bool {
            switch self {
            case .show, .hide, .closeRow: true
            case .cannotHide, .note, .problem: false
            }
        }
    }

    enum Phase: Equatable {
        case shown
        /// Länge gesetzt, aber macOS hat den Strich noch nicht hinter « gelegt.
        case hiding
        /// Der Strich liegt hinter «.
        case hidden(since: TimeInterval)
    }

    /// So lange muss der Strich ruhig stehen, bevor Tresen von sich aus neu misst.
    static let settle: TimeInterval = 0.3
    /// Spätestens dann muss der Strich nach dem Verstecken hinter « liegen.
    static let hideTimeout: TimeInterval = 3
    /// So lange muss « bei jeder Abfrage fehlen, bevor Tresen alles zeigt.
    static let missingConfirm: TimeInterval = 1.5
    /// Versteckt « so oft lesen, wenn sich nichts geändert hat.
    static let indicatorInterval: TimeInterval = 10

    private(set) var phase: Phase = .shown
    /// Länge des versteckten Strichs; nil, solange er gezeigt wird.
    private(set) var length: CGFloat?
    /// Zusatzbreite, falls der Strich trotz Messung noch rechts hineinpasst.
    private(set) var extra: CGFloat = 0
    /// Vergebliche Versuche seit dem letzten Verstecken, das hielt; jede Pause wird doppelt so lang.
    private(set) var failures = 0
    /// Nach dem Aufgeben erst später wieder von selbst verstecken (oder nach Bildschirmwechsel/Aufwachen).
    private(set) var pausedUntil: TimeInterval?
    private(set) var pauseReason: String?
    /// Beim ersten Start offen bleiben, bis der Nutzer selbst versteckt.
    private(set) var holdOpen = false
    /// Verstecken, sobald der Strich ruhig steht und weder Maus noch Menü in der Leiste sind (nach
    /// dem Start, einem Bildschirmwechsel oder „passt noch rein“), auch ohne automatisches Verstecken.
    private(set) var rehide = false
    /// Mit der aktiven App vorne ist zu wenig Platz für macOS' Reihe: zeigen bis zum nächsten App-Wechsel.
    private(set) var blockedByApp = false
    /// macOS' Reihe stand offen, und Tresen konnte sie nicht schließen: zeigen, bis sie wohl zu ist.
    private(set) var waitingForRow = false
    /// Wann spätestens neu entschieden werden muss, auch wenn sonst nichts passiert.
    private(set) var nextWake: TimeInterval?

    private var idleSeconds = 0.0
    private var capped = false
    private var cappedByApp = false
    private var hideStart = -TimeInterval.infinity
    private var hideFrame = CGRect.null
    private var hideFree: CGFloat = 0
    private var hideNameEnd: CGFloat?
    /// Mit diesem Platz rechts und diesem App-Namen ging Verstecken schon einmal nicht.
    private var futile: (free: CGFloat, nameEnd: CGFloat?)?
    private var rowWaits = 0
    /// « bis dahin bei jeder Entscheidung lesen (kurz nach dem Verstecken oder einem App-Wechsel), sonst selten.
    private var watchIndicatorUntil = -TimeInterval.infinity
    private var nextIndicatorRead = -TimeInterval.infinity
    private var showStart = -TimeInterval.infinity
    private var showFrame = CGRect.null
    /// Lage des Strichs zu Beginn dieser Entscheidung (vor den Aufträgen).
    private var lastFrame = CGRect.null
    private var rowFollow = Rules.RowFollow()
    private var rowClosed = false
    private var missingSince: TimeInterval?
    private var lastRowClose = -TimeInterval.infinity
    private var effects: [Effect] = []
    private var now: TimeInterval = 0

    func isPaused(at time: TimeInterval) -> Bool { pausedUntil.map { time < $0 } ?? false }

    var summary: String {
        var text: String
        switch phase {
        case .shown: text = "shown"
        case .hiding: text = "hiding"
        case .hidden: text = "hidden"
        }
        text += " length=\(length.map { String(Int($0)) } ?? "-") extra=\(Int(extra)) failures=\(failures)"
        if let pausedUntil { text += " paused=\(Int(max(0, pausedUntil - now)))s" }
        if rehide { text += " rehide" }
        if holdOpen { text += " holdOpen" }
        if blockedByApp { text += " blockedByApp" }
        if waitingForRow { text += " waitingForRow" }
        return text
    }

    mutating func step<S: BarSensors>(_ event: Event, _ s: S) -> [Effect] {
        effects = []
        // Geplante Nachprüfungen bleiben, bis sie fällig waren, auch wenn dazwischen andere Ereignisse
        // kommen. Eine überholte Nachprüfung schadet nicht, eine verlorene schon.
        if let wake = nextWake, wake <= s.now { nextWake = nil }
        now = s.now
        lastFrame = s.divider?.frame ?? .null
        switch event {
        case .launch(let firstRun):
            holdOpen = firstRun
            show("start")
            rehide = !firstRun
        case .screenChanged:
            pausedUntil = nil
            waitingForRow = false
            blockedByApp = false
            if phase != .shown {
                rehide = true
                show("Bildschirm gewechselt")
            }
        case .systemWake:
            pausedUntil = nil
            waitingForRow = false
        case .appActivated:
            // Mit dem Namen der aktiven App ändert sich, wie breit der versteckte Strich sein darf: Ist
            // er jetzt zu breit, blendet macOS « aus. Dann gleich neu messen, mit der neuen Grenze.
            if blockedByApp {
                blockedByApp = false
                rehide = true
            }
            // Ein App-Wechsel schließt macOS' Reihe.
            if waitingForRow { endRowWait("App gewechselt") }
            if phase != .shown, let length, let limit = hideLimit(s), length > limit {
                rehide = true
                show("Name der App zu lang")
            } else if phase != .shown {
                watchIndicatorUntil = now + 3
                wake(now + 1)
            }
        case .hideRequested(let fromMenu):
            blockedByApp = false
            if fromMenu { extra = 0 }
            if !hide(s), fromMenu {
                effects.append(.cannotHide(noNotch: s.screen.map { !$0.hasNotch } ?? false))
            }
        case .showRequested:
            show("show")
        case .toggle:
            if phase == .shown { hide(s) } else { show("show") }
        case .autoHideChanged:
            idleSeconds = 0
            pausedUntil = nil
            waitingForRow = false
        case .second, .recheck:
            break
        }
        // Nach einem Auftrag erst neu entscheiden, wenn macOS ihn umgesetzt hat: Die Leiste zeigt
        // sonst noch den alten Stand.
        if !effects.contains(where: \.changesBar) { evaluate(event, s) }
        return effects
    }

    private mutating func evaluate<S: BarSensors>(_ event: Event, _ s: S) {
        guard let screen = s.screen, let divider = s.divider else { return }
        if phase == .shown {
            checkShown(event, divider, screen, s)
        } else {
            checkHidden(divider, screen, s)
        }
    }

    private mutating func checkHidden<S: BarSensors>(_ divider: (frame: CGRect, visible: Bool), _ screen: BarScreen, _ s: S) {
        let place = screen.place(divider)
        // Steht der Strich jetzt auf einem Bildschirm ohne Notch (etwa weil die aktive Menüleiste auf
        // einen Monitor gewechselt ist): alles zeigen, bis er wieder neben der Notch steht.
        if place != .hidden, !screen.hasNotch {
            extra = 0
            rehide = true
            show("ohne Notch")
            return
        }
        switch place {
        case .hidden, .underNotch:
            if phase == .hiding {
                phase = .hidden(since: now)
                note("versteckt")
            }
            checkIndicator(s)
            return
        case .row:
            if case .hidden(let since) = phase {
                // Der Nutzer hat « geklickt. Direkt nach dem Verstecken kann macOS seine Reihe noch
                // offen haben, deshalb erst nach einer Weile.
                if now - since > 0.6 {
                    extra = 0
                    show("reveal erkannt")
                } else {
                    wake(since + 0.65)
                }
                return
            }
            // Seit dem Verstecken nie hinter «, sondern gleich in macOS' offener Reihe gelandet.
            if s.indicator == .open { closeRow() }
            guard now - hideStart >= Self.hideTimeout else {
                wake(hideStart + Self.hideTimeout)
                return
            }
            waitForRow(readable: s.indicator != .unknown)
            return
        case .right:
            break
        }
        // Rechts der Notch zu sehen.
        if phase == .hiding, Self.isStuck(divider.frame, since: hideFrame) {
            // macOS hat die neue Breite schon angebracht, den Strich aber noch nicht neu angeordnet: Er
            // steht mit der alten linken Kante da und ragt nach rechts. Eine Messung jetzt ergäbe fast
            // den ganzen Platz rechts der Notch. (Ist rechts ein Icon verschwunden, rückt der Strich
            // dagegen ganz nach rechts; dann gilt „passt noch rein“.)
            watchHiding("macOS ordnet nicht neu an")
            return
        }
        guard now - hideStart >= 0.5, now - s.dividerChanged >= Self.settle else {
            wake(max(hideStart + 0.5, s.dividerChanged + Self.settle))
            return
        }
        guard extra < 400, !capped else {
            if cappedByApp {
                // Nur mit dieser App vorne zu wenig Platz: zeigen bis zum nächsten App-Wechsel, und mit
                // diesem Platz und diesem Namen nicht noch einmal versuchen.
                futile = (hideFree, hideNameEnd)
                blockedByApp = true
                show("Name der App zu lang")
                return
            }
            // Hilft alles nicht: sichtbar lassen und später mit derselben Breite neu versuchen (nach
            // 5 Minuten, dann immer seltener, oder nach Bildschirmwechsel und Aufwachen), statt jedes
            // Mal wieder bei 0 anzufangen und zu flackern.
            giveUp("passt nie")
            return
        }
        // Passt trotz Messung rechts hinein (etwa weil ein sichtbares Icon verschwunden ist): zeigen,
        // neu messen, etwas breiter verstecken.
        extra = min(extra + 20, 400)
        show("passt noch rein")
        rehide = true
    }

    /// Spätestens nach hideTimeout muss der Strich hinter « liegen. Sonst alles zeigen und später
    /// neu versuchen, statt ihn irgendwo stehen zu lassen.
    private mutating func watchHiding(_ what: String) {
        guard now - hideStart >= Self.hideTimeout else {
            wake(hideStart + Self.hideTimeout)
            return
        }
        problem(what)
        giveUp(what)
    }

    /// Ohne « wären die versteckten Icons und der Strich nicht erreichbar, etwa wenn vorne eine App
    /// mit sehr langem Namen steht. Fehlt er anderthalb Sekunden lang bei jeder Abfrage, alles zeigen;
    /// kürzer kann MenuBarAgent auch nur gerade beschäftigt sein.
    private mutating func checkIndicator<S: BarSensors>(_ s: S) {
        guard case .hidden(let since) = phase else { return }
        guard now - hideStart >= 1 else {
            wake(hideStart + 1)
            return
        }
        // Jede Abfrage kostet MenuBarAgent Arbeit: nur kurz nach dem Verstecken oder einem App-Wechsel
        // und beim Bestätigen bei jeder Entscheidung, sonst alle zehn Sekunden.
        guard now < watchIndicatorUntil || missingSince != nil || now >= nextIndicatorRead else { return }
        nextIndicatorRead = now + Self.indicatorInterval
        guard s.indicator == .missing else {
            missingSince = nil
            // Drei Sekunden ohne Störung: Das Verstecken hält.
            if now - since >= 3 {
                failures = 0
                rowWaits = 0
            }
            return
        }
        guard let first = missingSince else {
            missingSince = now
            wake(now + 0.5)
            return
        }
        guard now - first >= Self.missingConfirm else {
            wake(min(now + 0.5, first + Self.missingConfirm))
            return
        }
        problem("« fehlt")
        giveUp("« fehlt")
    }

    /// macOS' Reihe steht offen, und Tresen kann sie nicht schließen (ohne Bedienungshilfen, oder
    /// macOS überhört den Druck). Statt einer Lücke in der Reihe alles zeigen und wieder verstecken,
    /// sobald die Reihe wohl zu ist: nach einem Menü oder App-Wechsel, wenn « als zu gelesen wird,
    /// sonst nach einer kurzen Pause.
    private mutating func waitForRow(readable: Bool) {
        rowWaits += 1
        // Mit Bedienungshilfen hätte das Schließen klappen müssen.
        if readable { problem("Strich bleibt in macOS' Reihe") }
        show("macOS' Reihe bleibt offen")
        rehide = false
        waitingForRow = true
        pausedUntil = now + Rules.rowRetryPause(waits: rowWaits)
        pauseReason = "Reihe offen"
    }

    private mutating func endRowWait(_ why: String) {
        waitingForRow = false
        pausedUntil = nil
        pauseReason = nil
        note(why + ", macOS' Reihe zu")
    }

    private mutating func checkShown<S: BarSensors>(_ event: Event, _ divider: (frame: CGRect, visible: Bool), _ screen: BarScreen, _ s: S) {
        // Ohne Notch kann nicht versteckt werden: dann auch die Fensterliste nicht abfragen.
        guard screen.hasNotch else { return }
        if rehide {
            // Nur messen, wenn der Strich ruhig rechts der Notch steht; Maus und Menüs zuletzt
            // fragen, die kosten eine Abfrage der Fensterliste.
            guard screen.place(divider) == .right else { return }
            guard now - s.dividerChanged >= Self.settle else {
                wake(s.dividerChanged + Self.settle)
                return
            }
            if !s.mouseInMenuBar, !s.menuOpen, !s.mouseInPanel { hide(s) }
            return
        }
        // Ein Menü schließt macOS' Reihe; zu ist sie auch, wenn « als zu gelesen wird oder fehlt.
        if waitingForRow, event == .second, s.menuOpen || s.indicator == .closed || s.indicator == .missing {
            endRowWait("Menü offen oder « zu")
        }
        guard event == .second, !holdOpen, !blockedByApp, s.autoHideSeconds > 0, !isPaused(at: now) else { return }
        // Hat macOS seine Reihe links der Notch selbst geschlossen (etwa weil ein Menü aufging), auch
        // die rechte Seite verstecken, sobald nichts mehr benutzt wird, statt erst nach der ganzen
        // Wartezeit.
        if rowFollow.closedByMacOS(s.indicator.row) {
            rowClosed = true
            note("Reihe von macOS geschlossen")
        }
        // Nicht verstecken, solange die Maus in der Menüleiste oder im Popover eines Icons ist oder ein
        // Menü offen steht: Sonst rückt das Icon weg, an dem das Popover hängt.
        if s.mouseInMenuBar || s.menuOpen || s.mouseInPanel {
            idleSeconds = 0
            return
        }
        idleSeconds += 1
        // Vorzeitig nur, wenn auch kein Popover eines Icons mehr offen ist, selbst ohne Maus darin.
        let followRow = rowClosed && !s.panelOpen
        // Geht es gerade nicht (etwa weil der Strich hinter « steht), erst nach der nächsten Wartezeit
        // wieder versuchen statt jede Sekunde.
        if idleSeconds >= s.autoHideSeconds || followRow, !hide(s) {
            idleSeconds = 0
            rowClosed = false
        }
    }

    /// Gibt false zurück, wenn gerade nicht gemessen werden kann.
    @discardableResult
    private mutating func hide<S: BarSensors>(_ s: S) -> Bool {
        holdOpen = false
        // Schon versteckt: nicht neu messen. Direkt nach dem Verstecken steht der Strich noch kurz am
        // alten Platz, aber schon in voller Breite; eine Messung dann ergäbe fast den ganzen Platz
        // rechts der Notch, und bei so viel Breite blendet macOS « aus.
        guard phase == .shown else { return true }
        // Messen geht nur auf einem Bildschirm mit Notch und solange der Strich rechts davon steht.
        guard let screen = s.screen, screen.hasNotch, let divider = s.divider,
              screen.place(divider) == .right else { return false }
        // Gerade erst gezeigt, und macOS hat den Strich noch nicht neu angeordnet: Er hat schon die
        // schmale Breite, steht aber noch mit der alten linken Kante da. Gemessen ergäbe das eine
        // falsche Breite. Gleich nachholen, sobald macOS fertig ist.
        if Self.isStuck(divider.frame, since: showFrame), now - showStart < Self.hideTimeout {
            rehide = true
            wake(showStart + Self.hideTimeout)
            return true
        }
        let right = screen.frame.maxX - screen.notchRightEdge
        guard let limit = hideLimit(s) else { return false }
        let free = divider.frame.maxX - screen.notchRightEdge
        let margin = s.overflowMargin
        let newLength = Rules.hiddenLength(free: free, margin: margin, extra: extra, limit: limit)
        let isCapped = Rules.isCapped(free: free, margin: margin, extra: extra, limit: limit)
        // Nur die App schuld, wenn es mit einem kurzen Namen (wie „Mail“, endet bei etwa 90 pt) reichen würde.
        let byApp = isCapped && free + margin <= Rules.maxHiddenLength(right: right, left: screen.notchLeft ?? right, appNameEnd: 90)
        // Reicht die erlaubte Breite mit dieser App vorne sicher nicht, um den Strich aus der Leiste zu
        // drängen, oder ging es so schon einmal nicht: gar nicht erst versuchen. Sonst stünde jedes Mal
        // kurz eine breite Lücke rechts der Notch.
        if byApp, Rules.staysRightOfNotch(length: newLength, free: free)
            || futile.map({ abs($0.free - free) < 1 && (s.appNameEnd ?? 200) >= ($0.nameEnd ?? 200) - 0.5 }) == true {
            blockedByApp = true
            rehide = false
            note("Name der App zu lang")
            return true
        }
        phase = .hiding
        hideStart = now
        hideFrame = divider.frame
        hideFree = free
        hideNameEnd = s.appNameEnd
        rehide = false
        pausedUntil = nil
        pauseReason = nil
        waitingForRow = false
        watchIndicatorUntil = now + 4
        rowFollow = Rules.RowFollow()
        rowClosed = false
        missingSince = nil
        // Steht macOS' Reihe noch offen (nach einem Klick auf «), zuerst schließen. Sonst landen der
        // Strich und die Icons darin links der Notch statt hinter «.
        if s.indicator == .open { closeRow() }
        length = newLength
        capped = isCapped
        cappedByApp = byApp
        effects.append(.hide(length: newLength))
        note("hide")
        wake(now + 0.5)
        return true
    }

    /// Größte Breite des versteckten Strichs auf diesem Bildschirm mit dieser App vorne.
    private func hideLimit<S: BarSensors>(_ s: S) -> CGFloat? {
        guard let screen = s.screen, screen.hasNotch else { return nil }
        let right = screen.frame.maxX - screen.notchRightEdge
        return Rules.maxHiddenLength(right: right, left: screen.notchLeft ?? right, appNameEnd: s.appNameEnd)
    }

    /// Neue Breite, aber noch dieselbe linke Kante: macOS hat nach einer Längenänderung noch nicht neu
    /// angeordnet (docs/macos-menu-bar.md, Punkt 3).
    private static func isStuck(_ frame: CGRect, since before: CGRect) -> Bool {
        !before.isNull && abs(frame.minX - before.minX) < 1 && abs(frame.width - before.width) > 1
    }

    private mutating func show(_ reason: String) {
        showStart = now
        showFrame = lastFrame
        phase = .shown
        length = nil
        idleSeconds = 0
        rowFollow = Rules.RowFollow()
        rowClosed = false
        missingSince = nil
        effects.append(.show)
        note(reason)
        wake(now + Self.settle + 0.05)
    }

    private mutating func giveUp(_ reason: String) {
        failures += 1
        show(reason)
        rehide = false
        pausedUntil = now + Rules.retryPause(failures: failures)
        pauseReason = reason
    }

    private mutating func closeRow() {
        // Höchstens einmal pro Sekunde: Ein zweiter Druck, bevor macOS die Reihe zu hat, öffnete sie wieder.
        guard now - lastRowClose >= 1 else {
            wake(lastRowClose + 1)
            return
        }
        lastRowClose = now
        effects.append(.closeRow)
        note("Reihe schließen")
    }

    /// Etwas nach der Grenze nachprüfen: Genau auf der Grenze gälte sie durch Rundung noch als nicht
    /// erreicht, und die Nachprüfung ginge verloren.
    private mutating func wake(_ time: TimeInterval) {
        let time = time + 0.005
        guard time > now else { return }
        nextWake = min(nextWake ?? time, time)
    }

    private mutating func note(_ text: String) { effects.append(.note(text)) }
    private mutating func problem(_ text: String) { effects.append(.problem(text)) }
}
