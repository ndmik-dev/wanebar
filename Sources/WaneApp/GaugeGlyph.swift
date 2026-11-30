import AppKit

/// The menu bar glyph (SPEC §6.1): three vertical bars, Claude · Codex · Gemini.
enum GaugeGlyph {
    struct Bar: Equatable {
        /// Remaining fraction of the provider's tightest window; nil = no reading.
        var level: Double?
        var stale = false
    }

    static let size = NSSize(width: 18, height: 16)
    private static let barWidth: CGFloat = 4
    private static let barXs: [CGFloat] = [1, 7, 13]
    private static let top: CGFloat = 15, bottom: CGFloat = 1
    private static let radius: CGFloat = 1.6
    private static let trackAlpha: CGFloat = 0.28

    static func image(_ bars: [Bar]) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            for (index, x) in barXs.enumerated() {
                draw(index < bars.count ? bars[index] : Bar(level: nil), x: x)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func draw(_ bar: Bar, x: CGFloat) {
        guard let level = bar.level else {
            NSColor.black.withAlphaComponent(trackAlpha).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: bottom, width: barWidth, height: 1.5),
                         xRadius: 0.75, yRadius: 0.75).fill()
            return
        }
        let full = top - bottom
        NSColor.black.withAlphaComponent(trackAlpha).setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: bottom, width: barWidth, height: full),
                     xRadius: radius, yRadius: radius).fill()
        let clamped = min(max(level, 0), 1)
        guard clamped > 0 else { return }
        let height = max(full * clamped, 1.5)
        NSColor.black.withAlphaComponent(bar.stale ? 0.5 : 1).setFill()
        let r = min(radius, height / 2)
        NSBezierPath(roundedRect: NSRect(x: x, y: bottom, width: barWidth, height: height),
                     xRadius: r, yRadius: r).fill()
    }
}
