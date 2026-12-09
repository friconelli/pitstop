import AppKit

let outputDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "AppIcon.iconset"

try? FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

let sizes: [(name: String, px: Int)] = [
    ("icon_16x16", 16),
    ("icon_16x16@2x", 32),
    ("icon_32x32", 32),
    ("icon_32x32@2x", 64),
    ("icon_128x128", 128),
    ("icon_128x128@2x", 256),
    ("icon_256x256", 256),
    ("icon_256x256@2x", 512),
    ("icon_512x512", 512),
    ("icon_512x512@2x", 1024),
]

/// Icona minimale: riquadro grafite sulla griglia di macOS, linea del battito bianca con un punto indaco.
func drawIcon(size: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        let inset = size * 0.1
        let body = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let shape = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowOffset = NSSize(width: 0, height: -size * 0.01)
        shadow.shadowBlurRadius = size * 0.02
        shadow.set()
        NSColor(white: 0.09, alpha: 1).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGradient(colors: [NSColor(white: 0.17, alpha: 1), NSColor(white: 0.08, alpha: 1)])?.draw(in: shape, angle: -90)
        NSColor(white: 1, alpha: 0.08).setStroke()
        shape.lineWidth = max(1, size * 0.004)
        shape.stroke()

        // Battito: una linea che pulsa una volta, con un punto indaco come stato attuale.
        let w = body.width
        let x0 = body.minX + w * 0.2, y = body.midY
        let line = NSBezierPath()
        line.move(to: NSPoint(x: x0, y: y))
        line.line(to: NSPoint(x: x0 + w * 0.17, y: y))
        line.line(to: NSPoint(x: x0 + w * 0.25, y: y + w * 0.2))
        line.line(to: NSPoint(x: x0 + w * 0.35, y: y - w * 0.2))
        line.line(to: NSPoint(x: x0 + w * 0.43, y: y + w * 0.06))
        line.line(to: NSPoint(x: x0 + w * 0.5, y: y))
        line.line(to: NSPoint(x: x0 + w * 0.56, y: y))
        line.lineWidth = w * 0.055
        line.lineCapStyle = .round
        line.lineJoinStyle = .round
        NSColor.white.setStroke()
        line.stroke()
        let r = w * 0.045
        NSColor(srgbRed: 0.47, green: 0.54, blue: 1.0, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: x0 + w * 0.6 - r, y: y - r, width: r * 2, height: r * 2)).fill()
        return true
    }
}

for entry in sizes {
    let size = CGFloat(entry.px)
    let image = drawIcon(size: size)
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        print("Failed to render \(entry.name)")
        continue
    }
    let path = "\(outputDir)/\(entry.name).png"
    try? png.write(to: URL(fileURLWithPath: path))
    print("Wrote \(path)")
}
