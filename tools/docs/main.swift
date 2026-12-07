import AppKit
import ImageIO
import UniformTypeIdentifiers
// Rechnet die Bilder fürs README offscreen aus NotchHUDView, auf einer nachgezeichneten Menüleiste.
//
//   swiftc -O Sources/NotchHUD.swift Sources/SystemEvents.swift Sources/Rules.swift Sources/Text.swift tools/docs/main.swift -o build/docs
//   build/docs overview docs/notch-displays.png -AppleLanguages "(en)"
//   build/docs overview docs/notch-displays.de.png -AppleLanguages "(de)"
//   build/docs gif docs/notch.gif -AppleLanguages "(en)"
let args = CommandLine.arguments
let geo = NotchGeometry.current()!
let panel = geo.panelFrame
let scale: CGFloat = 2

/// PNG ohne eXIf-Block: AppKit und ImageIO schreiben dort die Auflösung hinein, das Bild braucht ihn nicht.
func withoutExif(_ png: Data) -> Data {
    var out = Data(png.prefix(8)), i = 8
    while i + 12 <= png.count {
        let length = png[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
        if png[i + 4..<i + 8] != Data("eXIf".utf8) { out += png[i..<i + 12 + length] }
        i += 12 + length
    }
    return out
}

/// Nachgezeichnete Menüleiste: Verlauf wie ein Hintergrundbild, ohne Menütitel (die aufgeklappte
/// Anzeige würde sie mitten im Wort abschneiden), in der Mitte die Kamera-Notch. Die ist auf dem echten Bildschirm immer da; die Anzeige wächst nur seitlich aus ihr heraus.
func drawBar(_ size: NSSize) {
    NSGradient(colors: [NSColor(srgbRed: 0.09, green: 0.10, blue: 0.42, alpha: 1),
                        NSColor(srgbRed: 0.22, green: 0.11, blue: 0.47, alpha: 1)])!
        .draw(in: NSRect(origin: .zero, size: size), angle: 0)
    // Gleiche Form wie die zugeklappte Anzeige: unten runde Ecken (10 pt), oben bündig mit der Bildschirmkante.
    let notch = NSRect(x: (size.width - geo.notchWidth) / 2, y: 0, width: geo.notchWidth, height: size.height)
    let r = min(10, size.height / 2)
    let path = NSBezierPath()
    path.move(to: NSPoint(x: notch.minX, y: notch.maxY))
    path.line(to: NSPoint(x: notch.minX, y: notch.minY + r))
    path.appendArc(withCenter: NSPoint(x: notch.minX + r, y: notch.minY + r), radius: r, startAngle: 180, endAngle: 270)
    path.line(to: NSPoint(x: notch.maxX - r, y: notch.minY))
    path.appendArc(withCenter: NSPoint(x: notch.maxX - r, y: notch.minY + r), radius: r, startAngle: 270, endAngle: 360)
    path.line(to: NSPoint(x: notch.maxX, y: notch.maxY))
    path.close()
    NSColor.black.setFill()
    path.fill()
}

func snapshot(_ view: NotchHUDView) -> CGImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(panel.width * scale), pixelsHigh: Int(panel.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = panel.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    drawBar(panel.size)
    view.draw(view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage!
}

func makeView() -> NotchHUDView { NotchHUDView(frame: NSRect(origin: .zero, size: panel.size), geometry: geo) }

let ac = PowerState(onAC: true, percent: 64, charged: false)
let battery = PowerState(onAC: false, percent: 64, charged: false)

if args[1] == "gif" {
    let view = makeView()
    func show(_ c: NotchContent) { view.setContent(c); if !view.isExpanded { view.expand() } }
    var events: [(CGFloat, () -> Void)] = [
        (0.3, { show(SystemEvents.volumeContent(0.375, muted: false, previous: 0.3125, wasMuted: false)) }),
        (0.5, { show(SystemEvents.volumeContent(0.4375, muted: false, previous: 0.375, wasMuted: false)) }),
        (0.62, { show(SystemEvents.volumeContent(0.5, muted: false, previous: 0.4375, wasMuted: false)) }),
        (0.74, { show(SystemEvents.volumeContent(0.5625, muted: false, previous: 0.5, wasMuted: false)) }),
        (0.86, { show(SystemEvents.volumeContent(0.625, muted: false, previous: 0.5625, wasMuted: false)) }),
        (1.5, { show(SystemEvents.volumeContent(0.625, muted: true, previous: 0.625, wasMuted: false)) }),
        (2.1, { show(SystemEvents.volumeContent(0.625, muted: false, previous: 0.625, wasMuted: true)) }),
        (3.2, { view.collapse() }),
        (3.8, { show(SystemEvents.brightnessContent(0.875, previous: 0.8125)) }),
        (4.0, { show(SystemEvents.brightnessContent(0.9375, previous: 0.875)) }),
        (4.15, { show(SystemEvents.brightnessContent(1, previous: 0.9375)) }),
        (4.6, { show(SystemEvents.brightnessContent(1, previous: 1)) }),
        (5.8, { view.collapse() }),
        (6.4, { show(SystemEvents.powerContent(ac)) }),
        (8.0, { view.collapse() }),
    ]
    let fps: CGFloat = 60, end: CGFloat = 8.7
    var frames: [CGImage] = []
    var t: CGFloat = 0, i = 0
    while t < end {
        while let first = events.first, first.0 <= t { first.1(); events.removeFirst() }
        view.advance(by: 1 / fps)
        if i % 2 == 0 { frames.append(snapshot(view)) }
        t += 1 / fps; i += 1
    }
    let url = URL(fileURLWithPath: args[2]) as CFURL
    let dest = CGImageDestinationCreateWithURL(url, UTType.gif.identifier as CFString, frames.count, nil)!
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / 30, kCGImagePropertyGIFUnclampedDelayTime: 1.0 / 30]] as CFDictionary
    for f in frames { CGImageDestinationAddImage(dest, f, props) }
    print("gif", frames.count, CGImageDestinationFinalize(dest))
    exit(0)
}

// Übersicht
let groups: [(String, [(String, NotchContent)])] = [
    (tr("Lautstärke", "Volume"), [
        (Text.percent(0), SystemEvents.volumeContent(0, muted: false)),
        (Text.percent(25), SystemEvents.volumeContent(0.25, muted: false)),
        (Text.percent(50), SystemEvents.volumeContent(0.5, muted: false)),
        (Text.percent(100), SystemEvents.volumeContent(1, muted: false)),
        (tr("Stumm", "Muted"), SystemEvents.volumeContent(0.5, muted: true)),
    ]),
    (tr("Helligkeit", "Brightness"), [
        (Text.percent(25), SystemEvents.brightnessContent(0.25)),
        (Text.percent(75), SystemEvents.brightnessContent(0.75)),
    ]),
    (tr("Strom und Akku", "Power and battery"), [
        (tr("Netzteil angeschlossen", "Power connected"), SystemEvents.powerContent(ac)),
        (tr("Netzteil getrennt", "Power disconnected"), SystemEvents.powerContent(battery)),
        (tr("Akku voll", "Battery full"), SystemEvents.chargedContent()),
        (tr("Akku bei 20 %", "Battery at 20%"), SystemEvents.lowBatteryContent(20)),
        (tr("Akku bei 10 %", "Battery at 10%"), SystemEvents.lowBatteryContent(10)),
    ]),
    (tr("Stromsparmodus", "Low Power Mode"), [
        (tr("an", "on"), SystemEvents.lowPowerContent(true)),
        (tr("aus", "off"), SystemEvents.lowPowerContent(false)),
    ]),
]
let margin: CGFloat = 40, labelW: CGFloat = 200, rowGap: CGFloat = 14, groupGap: CGFloat = 26, headerH: CGFloat = 22
let rows = groups.reduce(0) { $0 + $1.1.count }
let width = margin * 2 + labelW + panel.width
let height = margin * 2 + CGFloat(groups.count) * (headerH + groupGap) + CGFloat(rows) * (panel.height + rowGap) - rowGap
let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
out.size = NSSize(width: width, height: height)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
NSColor(white: 0.11, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()
func text(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, x: CGFloat, top: CGFloat, height h: CGFloat) {
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
    let sz = (s as NSString).size(withAttributes: attrs)
    (s as NSString).draw(at: NSPoint(x: x, y: top - h / 2 - sz.height / 2), withAttributes: attrs)
}
var y = height - margin + groupGap * 0.5
for (title, items) in groups {
    y -= groupGap * 0.5
    text(title, size: 15, weight: .semibold, color: .white, x: margin, top: y, height: headerH)
    y -= headerH + groupGap * 0.5
    for (label, content) in items {
        text(label, size: 13, weight: .regular, color: NSColor(white: 0.8, alpha: 1), x: margin + 12, top: y, height: panel.height)
        let view = makeView()
        view.setContent(content); view.expand(); view.settle()
        let rect = NSRect(x: margin + labelW, y: y - panel.height, width: panel.width, height: panel.height)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        NSGraphicsContext.current!.cgContext.draw(snapshot(view), in: rect)
        NSGraphicsContext.restoreGraphicsState()
        y -= panel.height + rowGap
    }
}
NSGraphicsContext.restoreGraphicsState()
try! withoutExif(out.representation(using: .png, properties: [:])!).write(to: URL(fileURLWithPath: args[2]))
print("ok", Int(width * scale), Int(height * scale))
