import Foundation
import Testing
@testable import WaneCore

@Test func firstLaunchUsesOnlyInstalledTools() throws {
    let home = try FakeHome()
    defer { try? FileManager.default.removeItem(at: home.root) }
    #expect(home.paths.availableProviders.isEmpty)
    let codex = try home.install("codex", script: "exit 1")
    try home.install("agy", script: "exit 1")
    try home.install("venice", script: "exit 1")
    #expect(home.paths.availableProviders == [.codex, .gemini])
    #expect(!FileManager.default.fileExists(atPath: codex.path + ".args"))
}
