import AppKit
import SwiftUI
import WaneCore

/// `WANE_SAMPLE=1 WANE_RENDER=<dir>`: writes the popover for every sample scene, light and dark,
/// normal and compact, as PNGs, then exits. For comparing with the mockup without screen capture.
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
            for compact in [false, true] {
                model.compact = compact
                for scheme in [ColorScheme.dark, .light] {
                    let view = PopoverView(model: model)
                        .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.965))
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    let name = "\(scene)-\(compact ? "compact" : "full")-\(scheme == .dark ? "dark" : "light").png"
                    if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: folder.appendingPathComponent(name))
                    }
                }
            }
        }
        model.compact = false
        exit(0)
    }
}
