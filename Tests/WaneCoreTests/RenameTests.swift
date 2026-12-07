import Foundation
import Testing
@testable import WaneCore

/// The app was called Wane; its state folder follows the new name without losing the cache,
/// the pauses or the notification ledger.
@Suite struct SupportFolderRenameTests {
    private func home() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func stateLivesUnderTheNewName() throws {
        let paths = Paths(home: try home(), binaryDirectories: [])
        #expect(paths.stateFile.path.hasSuffix("Library/Application Support/WaneBar/state.json"))
        #expect(paths.lockDirectory.path.hasSuffix("Library/Application Support/WaneBar/locks"))
    }

    @Test func oldFolderMovesOver() throws {
        let paths = Paths(home: try home(), binaryDirectories: [])
        let old = paths.home.appendingPathComponent("Library/Application Support/Wane")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: old.appendingPathComponent("state.json"))
        paths.adoptOldSupportFolder()
        #expect(FileManager.default.fileExists(atPath: paths.stateFile.path))
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }

    @Test func existingNewFolderIsLeftAlone() throws {
        let paths = Paths(home: try home(), binaryDirectories: [])
        let old = paths.home.appendingPathComponent("Library/Application Support/Wane")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: old.appendingPathComponent("state.json"))
        try FileManager.default.createDirectory(at: paths.stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: paths.stateFile)
        paths.adoptOldSupportFolder()
        #expect(try Data(contentsOf: paths.stateFile) == Data("new".utf8))
        #expect(FileManager.default.fileExists(atPath: old.path))
    }

    @Test func nothingToMoveIsFine() throws {
        let paths = Paths(home: try home(), binaryDirectories: [])
        paths.adoptOldSupportFolder()
        #expect(!FileManager.default.fileExists(atPath: paths.stateFile.path))
    }
}
