import Darwin
import Foundation

/// Where the tests put their temporary files; the whole folder goes when the test process exits.
let testFolder: URL = {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("wane-tests-\(getpid())", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: testFolder) }
    return url
}()
