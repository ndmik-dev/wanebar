import Testing
@testable import WaneCore

@Test func versionIsSet() {
    #expect(!Wane.version.isEmpty)
}
