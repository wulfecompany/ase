// Draws the Ase app icon (an all-seeing eye on a drive-dark tile) and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift              (from the repo root)
//   swift scripts/make-icon.swift preview.png  (just the 1024px PNG)
import AppKit

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let image = NSImage(size: NSSize(width: canvas, height: canvas), flipped: false) { _ in
    let ctx = NSGraphicsContext.current!.cgContext

    // Tile on Apple's macOS icon grid: 824pt square, ~185pt corners, soft shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    color(0x101826).setFill()
    bodyPath.fill()
    ctx.restoreGState()
    NSGradient(starting: color(0x0B1220), ending: color(0x1E2B45))!.draw(in: bodyPath, angle: 90)

    // Faint concentric "scan" rings behind the eye.
    ctx.saveGState()
    bodyPath.addClip()
    for (i, r) in [430.0, 350.0, 270.0].enumerated() {
        let ring = NSBezierPath(ovalIn: CGRect(x: 512 - r, y: 512 - r, width: r * 2, height: r * 2))
        ring.lineWidth = 6
        color(0x5EEAD4, 0.06 + Double(i) * 0.03).setStroke()
        ring.stroke()
    }
    ctx.restoreGState()

    // The eye: an almond made of two arcs.
    let eye = NSBezierPath()
    eye.move(to: NSPoint(x: 196, y: 512))
    eye.curve(to: NSPoint(x: 828, y: 512), controlPoint1: NSPoint(x: 360, y: 760), controlPoint2: NSPoint(x: 664, y: 760))
    eye.curve(to: NSPoint(x: 196, y: 512), controlPoint1: NSPoint(x: 664, y: 264), controlPoint2: NSPoint(x: 360, y: 264))
    eye.close()
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 60, color: color(0x5EEAD4, 0.45).cgColor)
    color(0xF8FAFC).setFill()
    eye.fill()
    ctx.restoreGState()
    NSGradient(starting: color(0xFFFFFF), ending: color(0xD9E2EC))!.draw(in: eye, angle: -90)

    // Iris, pupil and highlight, clipped to the eye.
    ctx.saveGState()
    eye.addClip()
    let iris = NSBezierPath(ovalIn: CGRect(x: 512 - 150, y: 512 - 150, width: 300, height: 300))
    NSGradient(colors: [color(0x5EEAD4), color(0x0EA5E9), color(0x1D4ED8)])!.draw(in: iris, relativeCenterPosition: NSPoint(x: 0, y: 0))
    let irisRing = NSBezierPath(ovalIn: CGRect(x: 512 - 150, y: 512 - 150, width: 300, height: 300))
    irisRing.lineWidth = 14
    color(0x0B1220, 0.55).setStroke()
    irisRing.stroke()
    color(0x0B1220).setFill()
    NSBezierPath(ovalIn: CGRect(x: 512 - 68, y: 512 - 68, width: 136, height: 136)).fill()
    color(0xFFFFFF, 0.92).setFill()
    NSBezierPath(ovalIn: CGRect(x: 548, y: 560, width: 56, height: 56)).fill()
    ctx.restoreGState()

    // Eye outline.
    eye.lineWidth = 10
    color(0x0B1220, 0.35).setStroke()
    eye.stroke()
    return true
}
func png(_ image: NSImage, size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
if args.count > 1 {
    try png(image, size: 1024).write(to: URL(fileURLWithPath: args[1]))
    print("Wrote \(args[1])")
    exit(0)
}

let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try png(image, size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(image, size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
