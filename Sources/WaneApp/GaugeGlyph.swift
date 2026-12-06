import AppKit
import WaneCore

/// The menu bar glyph (SPEC §6.1): four vertical bars, Claude · Codex · Gemini · OpenCode, as a template image.
enum GaugeGlyph {
    static let size = NSSize(width: 18, height: 16)
    private static let barWidth: CGFloat = 3
    private static let barXs: [CGFloat] = [0, 5, 10, 15]
    private static let top: CGFloat = 15, bottom: CGFloat = 1
    private static let radius: CGFloat = 1.25
    private static let trackAlpha: CGFloat = 0.24

    static func image(_ bars: [GaugeBar]) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            for (index, x) in barXs.enumerated() {
                draw(index < bars.count ? bars[index] : GaugeBar(level: nil), x: x)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func draw(_ bar: GaugeBar, x: CGFloat) {
        guard let level = bar.level else {
            // Unknown: a stub, so it never looks like an empty (0%) track.
            NSColor.black.withAlphaComponent(trackAlpha).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: bottom, width: barWidth, height: 1.5),
                         xRadius: 0.75, yRadius: 0.75).fill()
            return
        }
        let full = top - bottom
        let track = NSBezierPath(roundedRect: NSRect(x: x, y: bottom, width: barWidth, height: full),
                                 xRadius: radius, yRadius: radius)
        NSColor.black.withAlphaComponent(trackAlpha).setFill()
        track.fill()
        let clamped = min(max(level, 0), 1)
        guard clamped > 0 else { return }
        // The fill is clipped to the track, so its top corners never leave a grey crescent.
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        NSColor.black.withAlphaComponent(bar.stale ? 0.5 : 1).setFill()
        NSRect(x: x, y: bottom, width: barWidth, height: max(full * clamped, 1.5)).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}
