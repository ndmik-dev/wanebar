import AppKit
import SwiftUI
import WaneCore

/// `WANE_SAMPLE=1 WANE_RENDER=<dir>`: writes the popover for every sample scene, light and dark,
/// as PNGs, then exits. For comparing with the mockup without screen capture.
@MainActor
enum RenderSamples {
    static func runIfAsked(_ model: AppModel) {
        guard model.sample, let dir = ProcessInfo.processInfo.environment["WANE_RENDER"] else { return }
        // Only into a temporary folder (SPEC §1.4).
        let folder = URL(fileURLWithPath: dir).standardizedFileURL.resolvingSymlinksInPath()
        let allowed = ["/tmp/", "/private/tmp/", URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/"]
        guard allowed.contains(where: { (folder.path + "/").hasPrefix($0) }) else {
            FileHandle.standardError.write(Data("WANE_RENDER must be under /tmp or $TMPDIR\n".utf8))
            exit(2)
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for scene in SampleData.Scene.allCases {
            SampleData.apply(scene, to: model.store)
            writeGlyph(model.menuBar.bars, to: folder.appendingPathComponent("\(scene)-glyph.png"))
            for scheme in [ColorScheme.dark, .light] {
                let view = PopoverView(model: model)
                    .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.965))
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let name = "\(scene)-\(scheme == .dark ? "dark" : "light").png"
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: folder.appendingPathComponent(name))
                }
            }
        }
        exit(0)
    }

    /// The template glyph drawn black on clear at 8x, as the menu bar would tint it.
    private static func writeGlyph(_ bars: [GaugeBar], to url: URL) {
        let glyph = GaugeGlyph.image(bars)
        let scale: CGFloat = 8
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(glyph.size.width * scale),
                                         pixelsHigh: Int(glyph.size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        glyph.draw(in: NSRect(x: 0, y: 0, width: glyph.size.width * scale, height: glyph.size.height * scale))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
