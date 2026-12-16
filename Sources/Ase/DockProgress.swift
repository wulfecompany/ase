import AppKit

/// The app icon with a progress bar along the bottom, for the Dock while scanning.
final class DockProgressView: NSView {
    var progress: Double = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let inset = bounds.width * 0.2
        let height = max(6, bounds.height * 0.085)
        let track = NSRect(x: inset, y: bounds.height * 0.17, width: bounds.width - inset * 2, height: height)
        let radius = height / 2
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track.insetBy(dx: -2, dy: -2), xRadius: radius + 2, yRadius: radius + 2).fill()
        NSColor.white.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
        var filled = track
        filled.size.width = max(height, track.width * min(1, max(0, progress)))
        NSGradient(colors: [NSColor(srgbRed: 0.40, green: 0.91, blue: 0.98, alpha: 1),
                            NSColor(srgbRed: 0.51, green: 0.55, blue: 0.97, alpha: 1)])?
            .draw(in: NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius), angle: 0)
    }
}
