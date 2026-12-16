// Draws the Ase app icon ("Lens": a glowing ring and core on an indigo tile) and writes Resources/AppIcon.icns.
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
    let tile = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    color(0x111827).setFill()
    tile.fill()
    ctx.restoreGState()
    NSGradient(colors: [color(0x111827), color(0x312E81), color(0x4C1D95)])!.draw(in: tile, angle: 115)

    ctx.saveGState()
    tile.addClip()
    // Soft sheen across the top half.
    NSGradient(starting: NSColor.white.withAlphaComponent(0), ending: NSColor.white.withAlphaComponent(0.16))!
        .draw(in: CGRect(x: 100, y: 520, width: 824, height: 404), angle: 90)

    // The lens: a glowing gradient ring around a bright core.
    let ring = NSBezierPath(ovalIn: CGRect(x: 262, y: 262, width: 500, height: 500))
    ring.appendOval(in: CGRect(x: 352, y: 352, width: 320, height: 320))
    ring.windingRule = .evenOdd
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 70, color: color(0x22D3EE, 0.55).cgColor)
    color(0x22D3EE).setFill()
    ring.fill()
    ctx.restoreGState()
    NSGradient(colors: [color(0x67E8F9), color(0x818CF8), color(0xE879F9)])!.draw(in: ring, angle: 135)
    color(0xFFFFFF).setFill()
    NSBezierPath(ovalIn: CGRect(x: 452, y: 452, width: 120, height: 120)).fill()
    ctx.restoreGState()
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
