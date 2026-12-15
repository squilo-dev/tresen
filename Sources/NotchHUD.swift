// Notch-Anzeige: Bei kleinen Systemereignissen wächst die Notch kurz nach
// links und rechts. Links steht ein Symbol, rechts ein Balken oder ein kurzer
// Text. Danach zieht sie sich wieder auf Notch-Breite zusammen.

import AppKit
import os

/// Inhalt einer Notch-Anzeige.
struct NotchContent {
    enum Trailing {
        case bar(Double, dimmed: Bool)
        case text(String)
    }

    /// Gleiche Art ersetzt sich sofort (z. B. Lautstärke beim Halten der Taste).
    var kind: String
    var symbol: String
    var tint: NSColor = .white
    var trailing: Trailing
    var trailingTint: NSColor = .white
    var duration: TimeInterval
    /// Balken: Stand vor der Änderung. Geht die Notch neu auf, gleitet der Balken von hier aus.
    var previous: Double? = nil
    var wasDimmed: Bool? = nil
    /// Symbol passend zum gerade gezeigten Balkenstand; wechselt mit der Animation.
    var symbolForLevel: ((Double) -> String)? = nil

    /// Balken-Anzeigen reagieren auf Tastendruck und verdrängen alles andere sofort.
    var isSlider: Bool {
        if case .bar = trailing { return true }
        return false
    }
}

/// Wie `asyncAfter`, läuft aber auch, solange ein Menü oder Dialog von Tresen offen ist
/// (die Hauptwarteschlange und normale Timer stehen dann still).
@discardableResult
func afterDelay(_ seconds: TimeInterval, _ block: @escaping () -> Void) -> Timer {
    let timer = Timer(timeInterval: seconds, repeats: false) { _ in block() }
    RunLoop.main.add(timer, forMode: .common)
    return timer
}

final class NotchHUD {
    private(set) var panel: NotchPanel?
    private var view: NotchHUDView?
    private(set) var current: NotchContent?
    private(set) var queue: [NotchContent] = []
    private var collapseTimer: Timer?
    private var watchdog: Timer?
    private var moved: NSObjectProtocol?
    private var screens: NSObjectProtocol?
    private static let log = Logger(subsystem: "local.tresen", category: "notch")

    func show(_ content: NotchContent) {
        let busy = current != nil || !queue.isEmpty
        if busy, current?.kind != content.kind, !content.isSlider {
            // Anderes Ereignis läuft noch oder wartet schon: hinten anstellen, gleiche Art nur einmal.
            queue.removeAll { $0.kind == content.kind }
            queue.append(content)
            if queue.count > 5 { queue.removeFirst() }
            return
        }
        display(content)
    }

    private func display(_ content: NotchContent) {
        guard let (panel, view) = ensurePanel() else {
            // Kein Bildschirm da (zugeklappt am Dock, Monitor gerade abgezogen): nichts zeigen.
            current = nil
            queue.removeAll()
            return
        }
        current = content
        view.setContent(content)
        // Haben sich seit der letzten Anzeige die Bildschirme geändert, verschiebt AppKit das Fenster
        // genau beim Einblenden (siehe keepInPlace). Deshalb unsichtbar einblenden, zurücksetzen, zeigen.
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        keepInPlace()
        panel.alphaValue = 1
        view.expand()
        collapseTimer?.invalidate()
        collapseTimer = afterDelay(content.duration) { [weak self] in self?.startCollapse() }
    }

    private func startCollapse() {
        view?.collapse()
        // Läuft die Animation nicht zu Ende (Bildschirm schläft oder ist weg), trotzdem
        // aufräumen, sonst warten alle weiteren Anzeigen für immer.
        watchdog?.invalidate()
        watchdog = afterDelay(1.5) { [weak self] in
            guard let self, self.current != nil, let view = self.view, !view.isExpanded else { return }
            view.finishCollapse()
        }
    }

    private func collapsed() {
        panel?.orderOut(nil)
        current = nil
        guard !queue.isEmpty else { return }
        afterDelay(0.12) { [weak self] in
            // Erst hier aus der Schlange nehmen: Kam inzwischen eine Taste dazwischen,
            // wartet die nächste Anzeige weiter, statt verloren zu gehen.
            guard let self, self.current == nil, !self.queue.isEmpty else { return }
            self.display(self.queue.removeFirst())
        }
    }

    /// Legt das Fenster an bzw. richtet es neu an der Notch aus.
    private func ensurePanel() -> (NotchPanel, NotchHUDView)? {
        guard let geometry = NotchGeometry.current() else { return nil }
        let frame = geometry.panelFrame
        if let panel, let view {
            keepInPlace()
            return (panel, view)
        }
        let panel = NotchPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NotchHUDView(frame: NSRect(origin: .zero, size: frame.size), geometry: geometry)
        view.autoresizingMask = [.width, .height]
        view.onCollapsed = { [weak self] in self?.collapsed() }
        panel.contentView = view
        panel.setFrame(frame, display: false)
        self.panel = panel
        self.view = view
        // Erst im nächsten Durchlauf zurücksetzen: AppKit ist beim Melden noch mitten im Verschieben.
        moved = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: nil) { [weak self] _ in
            afterDelay(0) { self?.keepInPlace() }
        }
        screens = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
        ) { [weak self] _ in
            afterDelay(0) { self?.keepInPlace() }
        }
        return (panel, view)
    }

    /// Hält das Fenster an der Notch. Kommt eine Darstellung dazu (iPad per Sidecar, Monitor, virtuelle
    /// Darstellung), verschiebt AppKit jedes Fenster, das ganz im Menüleistenstreifen liegt: ein sichtbares
    /// sofort, ein verstecktes beim nächsten Einblenden. Wohin, hängt vom Mac ab (gemessen: an den unteren
    /// Rand über dem Dock). Deshalb nie einen Versatz annehmen, sondern immer die Soll-Lage herstellen.
    /// Während eine Anzeige offen ist, bleibt deren Form; eine neue Notch gilt ab der nächsten Anzeige.
    private func keepInPlace() {
        guard let panel, let view else { return }
        if !view.isExpanded, let geometry = NotchGeometry.current(), geometry != view.geometry {
            view.geometry = geometry
        }
        let target = view.geometry.panelFrame
        guard !NotchGeometry.isPlaced(panel.frame, at: target) else { return }
        Self.log.log("Notch-Fenster zurückgesetzt: \(NSStringFromRect(panel.frame), privacy: .public) -> \(NSStringFromRect(target), privacy: .public)")
        panel.setFrame(target, display: panel.isVisible)
    }
}

/// Randloses Fenster, das macOS nicht unter die Menüleiste schieben darf.
final class NotchPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lage und Größe der Notch auf dem Bildschirm, auf dem angezeigt wird.
struct NotchGeometry: Equatable {
    static let maxWing: CGFloat = 170
    static let ear: CGFloat = 8

    var screenFrame: NSRect
    var notchMinX: CGFloat
    var notchMaxX: CGFloat
    var height: CGFloat

    var notchWidth: CGFloat { notchMaxX - notchMinX }
    var panelFrame: NSRect {
        let width = notchWidth + 2 * (Self.maxWing + Self.ear + 4)
        return NSRect(x: (notchMinX + notchMaxX) / 2 - width / 2, y: screenFrame.maxY - height,
                      width: width, height: height)
    }

    /// Liegt das Fenster dort? macOS rundet die Lage auf ganze Punkte.
    static func isPlaced(_ actual: NSRect, at target: NSRect) -> Bool {
        abs(actual.minX - target.minX) <= 1 && abs(actual.minY - target.minY) <= 1
            && abs(actual.width - target.width) <= 1 && abs(actual.height - target.height) <= 1
    }

    /// Eingebauter Bildschirm mit Notch, sonst Mitte des Hauptbildschirms; ohne Bildschirm nil.
    static func current() -> NotchGeometry? {
        if let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil && $0.safeAreaInsets.top > 0 }),
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            // Nur die Breiten nutzen: Die Flächen liegen an den Bildschirmrändern. So stimmt es
            // auch, wenn der eingebaute Bildschirm neben einem anderen nicht bei x = 0 liegt.
            return NotchGeometry(screenFrame: screen.frame, notchMinX: screen.frame.minX + left.width,
                                 notchMaxX: screen.frame.maxX - right.width, height: screen.safeAreaInsets.top)
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let bar = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
        return NotchGeometry(screenFrame: screen.frame, notchMinX: screen.frame.midX, notchMaxX: screen.frame.midX,
                             height: max(bar, 24))
    }
}

final class NotchHUDView: NSView {
    var geometry: NotchGeometry
    var onCollapsed: (() -> Void)?
    /// „Bewegung reduzieren“. Die Prüfungen schalten es ab, damit sie die Feder überall messen.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private(set) var isExpanded = false

    private var content: NotchContent?
    private var wing: CGFloat = 0
    private var velocity: CGFloat = 0
    private var target: CGFloat = 0
    private var neededWing: CGFloat = 60
    private var link: CADisplayLink?
    private var lastTime: CFTimeInterval = 0

    // Balken: gezeigter Stand gleitet per Feder zum Ziel.
    private var level: CGFloat = 0
    private var levelVelocity: CGFloat = 0
    private var levelTarget: CGFloat = 0
    private var levelHoldUntil: CFTimeInterval = 0
    private var dim: CGFloat = 0
    private var dimTarget: CGFloat = 0
    /// Am Anschlag federt der Balken ein paar Punkt über sein Ende hinaus.
    private(set) var stretch: CGFloat = 0
    private var stretchVelocity: CGFloat = 0
    private var stretchAtEnd = true

    init(frame: NSRect, geometry: NotchGeometry) {
        self.geometry = geometry
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("nicht benutzt") }

    override var isFlipped: Bool { false }

    func setContent(_ content: NotchContent) {
        let continuing = isExpanded && wing > 0.5 && self.content?.kind == content.kind
        self.content = content
        neededWing = Self.wingWidth(for: content)
        if case .bar(let value, let dimmed) = content.trailing {
            let new = CGFloat(max(0, min(1, value)))
            if !continuing {
                // Neu aufgehen: vom alten Stand aus gleiten, sobald der Inhalt sichtbar wird.
                level = CGFloat(max(0, min(1, content.previous ?? value)))
                levelVelocity = 0
                dim = (content.wasDimmed ?? dimmed) ? 1 : 0
                stretch = 0
                stretchVelocity = 0
                levelHoldUntil = wing < neededWing * 0.8 ? clock + 0.1 : 0
            }
            if let previous = content.previous, CGFloat(previous) == new, new >= 0.999 || new <= 0.001,
               content.wasDimmed == nil || content.wasDimmed == dimmed,
               abs(stretch) < 0.3, abs(stretchVelocity) < 3 {
                // Sanfter Anstoß, aber nur aus der Ruhe: Beim Halten der Taste kommt die Wiederholung
                // schneller, als die Feder ausschwingt, sonst schaukelt sie sich auf.
                stretchAtEnd = new >= 0.999
                stretchVelocity = 95
            }
            levelTarget = new
            dimTarget = dimmed ? 1 : 0
            if isExpanded { startAnimating() }
        }
        if isExpanded { target = neededWing }
        needsDisplay = true
    }

    /// Alle Federn sofort ans Ziel (für „Bewegung reduzieren“ und Standbilder).
    func settle() {
        wing = target
        velocity = 0
        level = levelTarget
        levelVelocity = 0
        dim = dimTarget
        stretch = 0
        stretchVelocity = 0
        levelHoldUntil = 0
        needsDisplay = true
    }

    func expand() {
        isExpanded = true
        target = neededWing
        startAnimating()
    }

    func collapse() {
        isExpanded = false
        target = 0
        startAnimating()
    }

    /// Zuklappen sofort abschließen, ohne Animation.
    func finishCollapse() {
        link?.invalidate()
        link = nil
        settle()
        onCollapsed?()
    }

    private func startAnimating() {
        if reduceMotion() {
            if target == 0 {
                finishCollapse()
            } else {
                link?.invalidate()
                link = nil
                settle()
            }
            return
        }
        guard link == nil else { return }
        let link = displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastTime = 0
    }

    private static func spring(_ value: inout CGFloat, _ velocity: inout CGFloat, to target: CGFloat,
                               stiffness: CGFloat, ratio: CGFloat, dt: CGFloat) {
        let accel = stiffness * (target - value) - 2 * sqrt(stiffness) * ratio * velocity
        velocity += accel * dt
        value += velocity * dt
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastTime == 0 ? 1.0 / 120 : min(now - lastTime, 1.0 / 30)
        lastTime = now
        if advance(by: dt) {
            link.invalidate()
            self.link = nil
            if target == 0 { onCollapsed?() }
        }
    }

    /// Eigene Uhr der Animation, damit sich Bildfolgen auch offscreen rechnen lassen.
    private var clock: CFTimeInterval = 0

    /// Flügel: schnell auf, leicht überschwingend, dann ruhig. Balken: weich hinterher.
    /// Gibt `true` zurück, sobald alles zur Ruhe gekommen ist.
    @discardableResult
    func advance(by dt: CGFloat) -> Bool {
        clock += dt
        Self.spring(&wing, &velocity, to: target, stiffness: target == 0 ? 520 : 380,
                    ratio: target == 0 ? 1.0 : 0.72, dt: dt)
        wing = max(0, wing)
        if clock >= levelHoldUntil {
            Self.spring(&level, &levelVelocity, to: levelTarget, stiffness: 520, ratio: 0.82, dt: dt)
            // Weiche, langsame Feder: ca. 4 pt hinaus, in einer halben Sekunde ruhig zurück.
            Self.spring(&stretch, &stretchVelocity, to: 0, stiffness: 110, ratio: 0.8, dt: dt)
            dim += (dimTarget - dim) * min(1, dt * 14)
        }
        needsDisplay = true
        let wingDone = abs(target - wing) < 0.3 && abs(velocity) < 4
        let barDone = abs(levelTarget - level) < 0.002 && abs(levelVelocity) < 0.02
            && abs(stretch) < 0.1 && abs(stretchVelocity) < 2 && abs(dimTarget - dim) < 0.01
        guard wingDone && (target == 0 || barDone) else { return false }
        settle()
        return true
    }

    // MARK: Zeichnen

    private static let iconSide: CGFloat = 18
    private static let barWidth: CGFloat = 56
    private static let pad: CGFloat = 14

    private static var textFont: NSFont {
        let base = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        let descriptor = base.fontDescriptor.addingAttributes([
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]
        ])
        return NSFont(descriptor: descriptor, size: 12.5) ?? base
    }

    private static func wingWidth(for content: NotchContent) -> CGFloat {
        let names = [content.symbol] + [0, 0.5, 1].compactMap { content.symbolForLevel?($0) }
        let iconWidth = names.compactMap { symbolImage($0, tint: content.tint)?.size.width }.max() ?? iconSide
        let left = pad + iconWidth + 10
        let right: CGFloat = switch content.trailing {
        case .bar: pad + barWidth + 10
        case .text(let text): pad + (text as NSString).size(withAttributes: [.font: textFont]).width + 10
        }
        return min(NotchGeometry.maxWing, ceil(max(left, right)))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        guard wing > 0.5 else { return }

        let h = geometry.height
        let top = bounds.maxY
        let bottom = top - h
        let cx = bounds.midX
        let minX = cx - geometry.notchWidth / 2 - wing
        let maxX = cx + geometry.notchWidth / 2 + wing
        // Runde Ecken auch bei fast geschlossenen Flügeln: Sonst steht beim Zu- und Aufklappen
        // kurz ein eckiges Rechteck über die runde echte Notch hinaus.
        // Ohne Notch (Breite 0) dürfen die Ecken nicht größer sein als die halbe Form, sonst
        // überkreuzt sich der Pfad in den ersten Bildern.
        let radius = min(10, h / 2, (maxX - minX) / 2)
        let ear = min(NotchGeometry.ear, wing / 2)

        // Schwarze Fläche mit runden unteren Ecken und weichem Übergang zur Bildschirmkante.
        let path = NSBezierPath()
        path.move(to: NSPoint(x: minX - ear, y: top))
        path.curve(to: NSPoint(x: minX, y: top - ear), controlPoint1: NSPoint(x: minX - ear * 0.45, y: top),
                   controlPoint2: NSPoint(x: minX, y: top - ear * 0.45))
        path.line(to: NSPoint(x: minX, y: bottom + radius))
        path.appendArc(withCenter: NSPoint(x: minX + radius, y: bottom + radius), radius: radius,
                       startAngle: 180, endAngle: 270)
        path.line(to: NSPoint(x: maxX - radius, y: bottom))
        path.appendArc(withCenter: NSPoint(x: maxX - radius, y: bottom + radius), radius: radius,
                       startAngle: 270, endAngle: 360)
        path.line(to: NSPoint(x: maxX, y: top - ear))
        path.curve(to: NSPoint(x: maxX + ear, y: top), controlPoint1: NSPoint(x: maxX, y: top - ear * 0.45),
                   controlPoint2: NSPoint(x: maxX + ear * 0.45, y: top))
        path.close()
        // Die letzten Punkte vor der Notch-Kante weich ausblenden.
        NSColor.black.withAlphaComponent(min(1, wing / 6)).setFill()
        path.fill()

        guard let content else { return }
        // Inhalt erst einblenden, wenn die Flügel fast offen sind.
        let alpha = max(0, min(1, (wing - neededWing * 0.55) / (neededWing * 0.4)))
        guard alpha > 0.01 else { return }
        let midY = bottom + h / 2

        // Symbole in natürlicher Größe, linksbündig: Der Lautsprecher bleibt gleich groß
        // und an derselben Stelle, nur die Wellen kommen dazu.
        let symbol = content.symbolForLevel?(Double(level)) ?? content.symbol
        if let image = Self.symbolImage(symbol, tint: content.tint) {
            let align = image.alignmentRect
            let rect = NSRect(x: minX + Self.pad - align.minX, y: (midY - align.midY).rounded(),
                              width: image.size.width, height: image.size.height)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
        }

        switch content.trailing {
        case .bar:
            var track = NSRect(x: maxX - Self.pad - Self.barWidth, y: midY - 3, width: Self.barWidth, height: 6)
            let pull = max(0, stretch)
            if pull > 0 {
                track.size.width += pull
                if !stretchAtEnd { track.origin.x -= pull }
                track = track.insetBy(dx: 0, dy: min(1, pull * 0.15))
            }
            let r = track.height / 2
            NSColor.white.withAlphaComponent(0.22 * alpha).setFill()
            NSBezierPath(roundedRect: track, xRadius: r, yRadius: r).fill()
            let fill = NSRect(x: track.minX, y: track.minY, width: max(0, min(1, level)) * track.width,
                              height: track.height)
            if fill.width > 0.5 {
                content.trailingTint.withAlphaComponent((1 - 0.6 * dim) * alpha).setFill()
                NSBezierPath(roundedRect: fill, xRadius: min(r, fill.width / 2), yRadius: r).fill()
            }
        case .text(let text):
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Self.textFont, .foregroundColor: content.trailingTint.withAlphaComponent(alpha),
            ]
            let size = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: NSPoint(x: maxX - Self.pad - size.width, y: midY - size.height / 2),
                                    withAttributes: attrs)
        }
    }

    private static var imageCache: [String: NSImage] = [:]

    private static func symbolImage(_ name: String, tint: NSColor) -> NSImage? {
        let key = "\(name)|\(tint)"
        if let cached = imageCache[key] { return cached }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        imageCache[key] = image
        return image
    }
}
