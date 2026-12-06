// Zeichnet das Tresen-App-Icon und legt ein .iconset an.
// Aufruf: swift icon/make_icon.swift <Zielordner.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tresen.iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

/// Zeichnet auf einer 1024er-Fläche (Ursprung unten links).
func drawIcon() {
    // macOS-Icon-Raster: 824 × 824 Fläche, Radius ~185, mittig
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

    // Schatten
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    color(0x5A3A22).setFill()
    squircle.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Holz: warmer Verlauf
    NSGraphicsContext.saveGraphicsState()
    squircle.addClip()
    NSGradient(colors: [color(0xB27A47), color(0x8A5630), color(0x5E3920)],
               atLocations: [0, 0.55, 1], colorSpace: .sRGB)!.draw(in: body, angle: -90)

    // feine Maserung
    for i in 0..<9 {
        let y = body.minY + 70 + CGFloat(i) * 62
        let grain = NSBezierPath()
        grain.move(to: NSPoint(x: body.minX - 20, y: y))
        grain.curve(to: NSPoint(x: body.maxX + 20, y: y + CGFloat((i % 3) - 1) * 14),
                    controlPoint1: NSPoint(x: body.minX + 260, y: y + 22),
                    controlPoint2: NSPoint(x: body.minX + 560, y: y - 22))
        grain.lineWidth = 3
        color(0x3E2414, 0.16).setStroke()
        grain.stroke()
    }

    // Tresenkante: heller Streifen mit Lichtkante
    let counter = NSRect(x: body.minX, y: body.minY + 300, width: body.width, height: 70)
    NSGradient(colors: [color(0xD9A46C), color(0xA86E3E)], atLocations: [0, 1], colorSpace: .sRGB)!
        .draw(in: counter, angle: -90)
    color(0xF2CFA0, 0.8).setFill()
    NSRect(x: counter.minX, y: counter.maxY - 6, width: counter.width, height: 6).fill()
    color(0x3E2414, 0.35).setFill()
    NSRect(x: counter.minX, y: counter.minY - 10, width: counter.width, height: 10).fill()
    NSGraphicsContext.restoreGraphicsState()

    // Menüleiste oben
    let bar = NSRect(x: 168, y: 690, width: 688, height: 130)
    let barPath = NSBezierPath(roundedRect: bar, xRadius: 40, yRadius: 40)
    NSGraphicsContext.saveGraphicsState()
    let barShadow = NSShadow()
    barShadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    barShadow.shadowBlurRadius = 16
    barShadow.shadowOffset = NSSize(width: 0, height: -6)
    barShadow.set()
    color(0xFBF6EF).setFill()
    barPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Notch
    let notch = NSBezierPath(roundedRect: NSRect(x: bar.midX - 92, y: bar.maxY - 58, width: 184, height: 70),
                             xRadius: 26, yRadius: 26)
    NSGraphicsContext.saveGraphicsState()
    barPath.addClip()
    color(0x1B1B1D).setFill()
    notch.fill()
    NSGraphicsContext.restoreGraphicsState()

    // « rechts der Notch
    let ink = color(0x2B2B2E)
    ink.setStroke()
    let cy = bar.midY - 6
    for dx: CGFloat in [0, 30] {
        let chevron = NSBezierPath()
        let x = bar.midX + 105 + dx
        chevron.move(to: NSPoint(x: x + 18, y: cy + 22))
        chevron.line(to: NSPoint(x: x, y: cy))
        chevron.line(to: NSPoint(x: x + 18, y: cy - 22))
        chevron.lineWidth = 9
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        chevron.stroke()
    }

    // eng gesetzte Icons rechts daneben
    ink.setFill()
    for i in 0..<3 {
        let r = NSRect(x: bar.midX + 186 + CGFloat(i) * 42, y: cy - 16, width: 32, height: 32)
        NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
    }
}

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    ctx.imageInterpolation = .high
    let scale = CGFloat(pixels) / 1024
    ctx.cgContext.scaleBy(x: scale, y: scale)
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for s in scales {
        let name = s == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try! render(points * s).write(to: out.appendingPathComponent(name))
    }
}
print("iconset: \(out.path)")
