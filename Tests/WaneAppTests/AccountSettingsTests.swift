import Foundation
import Testing
import WaneCore
@testable import WaneApp

@MainActor
struct AccountSettingsTests {
    @Test func kreaRenewalIsOptionalAndIndependentOfCredit() {
        let model = AppModel(sample: true)
        let credit = model.credit
        model.setEnabled(.krea, false)
        model.setKreaRenewal(MonthlyRenewal(day: 31))
        #expect(model.kreaRenewal?.day == 31)
        model.setKreaRenewal(nil)
        #expect(model.kreaRenewal == nil)
        #expect(model.credit == credit)
        #expect(!model.store.enabled.contains(.krea))
    }

    @Test func addingAnAccountDoesNotResumeAPausedProvider() throws {
        let model = AppModel(sample: true)
        model.store.loadSample([:], paused: [.claude])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(model.addAccount(.claude, folder: folder, label: "Work") == nil)
        let account = try #require(model.accounts.extra.first)
        #expect(model.accounts.name(account.source) == "Claude Work")
        #expect(model.store.enabled.contains(account.source))
        #expect(model.store.paused.contains(.claude))
        model.removeAccount(account.source)
        #expect(model.store.paused.contains(.claude))
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func invalidLabelDoesNotPartiallyAddAnAccount() {
        let model = AppModel(sample: true)
        let folder = FileManager.default.temporaryDirectory
        let enabled = model.store.enabled
        #expect(model.addAccount(.codex, folder: folder, label: "a@b") != nil)
        #expect(model.accounts.extra.isEmpty)
        #expect(model.store.enabled == enabled)
    }
}
