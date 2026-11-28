import Foundation
import Testing
@testable import SystemCommandsKit

@Suite struct SettingsTests {
    @Test func defaultsEnableEverything() {
        let settings = SystemCommandSettings()
        for command in SystemCommandCatalogue.standard.commands {
            #expect(settings.isEnabled(command.id))
        }
    }

    @Test func setEnabledIsIdempotent() {
        var settings = SystemCommandSettings()
        settings.setEnabled(false, for: .restart)
        settings.setEnabled(false, for: .restart)
        #expect(settings.disabledIDs == [.restart])
        settings.setEnabled(true, for: .restart)
        settings.setEnabled(true, for: .restart)
        #expect(settings == SystemCommandSettings())
    }

    @Test func missingFileIsDefaultsWithoutIssue() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        let loaded = store.load()
        #expect(loaded.settings == SystemCommandSettings())
        #expect(loaded.issue == nil)
        // Loading must not create anything.
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path).isEmpty)
    }

    @Test func roundTripCreatesMissingDirectories() throws {
        let temp = try TempDirectory()
        let nested = temp.url.appendingPathComponent("a/b/c", isDirectory: true)
        let store = SystemCommandSettingsStore(directory: nested)
        var settings = SystemCommandSettings()
        settings.setEnabled(false, for: .restartDock)
        settings.setEnabled(false, for: .emptyTrash)
        settings.setEnabled(false, for: "plugin.future-command")  // unknown ids survive

        try store.save(settings)
        let loaded = store.load()

        #expect(loaded.issue == nil)
        #expect(loaded.settings == settings)
        #expect(store.fileURL.lastPathComponent == "system-commands.json")
        #expect(try FileManager.default.contentsOfDirectory(atPath: nested.path) == ["system-commands.json"])
    }

    @Test func outputIsDeterministicAndReadable() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try store.save(SystemCommandSettings(disabledIDs: [.unmute, .lock, .ejectAll]))
        let first = try Data(contentsOf: store.fileURL)
        try store.save(SystemCommandSettings(disabledIDs: [.ejectAll, .unmute, .lock]))
        #expect(try Data(contentsOf: store.fileURL) == first)

        let object = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect(object["disabled"] as? [String] == ["system.eject-all", "system.lock", "system.unmute"])
        #expect(first.last == 0x0A)
    }

    @Test func savingOverwritesAndCanReEnable() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try store.save(SystemCommandSettings(disabledIDs: [.lock]))
        try store.save(SystemCommandSettings())
        #expect(store.load().settings.disabledIDs.isEmpty)
    }

    @Test(arguments: [
        "", "   ", "{", "not json", "null", "[]", "\"text\"", "42", "{}",
        "{\"disabled\":[\"system.lock\"]}",                       // no version
        "{\"version\":\"1\",\"disabled\":[]}",                    // version of the wrong type
        "{\"version\":1,\"disabled\":\"system.lock\"}",           // disabled of the wrong type
        "{\"version\":1,\"disabled\":{\"system.lock\":true}}",
        "{\"version\":0,\"disabled\":[\"system.lock\"]}",
        "{\"version\":-5}",
        "{\"version\":1.5}",
        "{\"version\":1,\"disabled\":[\"system.lock\"]",          // truncated
        "\u{FEFF}\u{0000}\u{0001}garbage",
    ])
    func malformedFileFallsBackToDefaults(contents: String) throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try Data(contents.utf8).write(to: store.fileURL)

        let loaded = store.load()

        #expect(loaded.settings == SystemCommandSettings())
        guard case .malformed = loaded.issue else {
            Issue.record("expected .malformed, got \(String(describing: loaded.issue))")
            return
        }
        // A damaged file can be repaired by saving.
        try store.save(SystemCommandSettings(disabledIDs: [.sleep]))
        #expect(store.load().settings.disabledIDs == [.sleep])
        #expect(store.load().issue == nil)
    }

    /// Was part of the malformed list above ("[1,2,3]" and "[\"a\",null]" gave defaults).
    /// Changed on review: dropping the whole list because of one bad element switched
    /// every disabled command back on. Valid ids now survive and the damage is reported.
    @Test func nonStringElementsAreDroppedButValidIdsSurvive() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)

        try Data("{\"version\":1,\"disabled\":[\"system.shut-down\",7,null,{\"a\":1},[\"system.lock\"],true]}".utf8)
            .write(to: store.fileURL)
        var loaded = store.load()
        #expect(loaded.settings.disabledIDs == [.shutDown])
        #expect(loaded.issue == .ignoredEntries(count: 5))

        try Data("{\"version\":1,\"disabled\":[1,2,3]}".utf8).write(to: store.fileURL)
        loaded = store.load()
        #expect(loaded.settings == SystemCommandSettings())
        #expect(loaded.issue == .ignoredEntries(count: 3))

        // Saving what was loaded clears the issue.
        try Data("{\"version\":1,\"disabled\":[\"a\",null]}".utf8).write(to: store.fileURL)
        try store.save(store.load().settings)
        #expect(store.load().issue == nil)
        #expect(store.load().settings.disabledIDs == ["a"])
    }

    @Test func missingDirectoryIsAFirstRunWithNoIssue() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(
            directory: temp.url.appendingPathComponent("not/yet/here", isDirectory: true))
        #expect(store.load().issue == nil)
        #expect(store.load().settings == SystemCommandSettings())
    }

    @Test func unreadableFileIsReported() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try store.save(SystemCommandSettings(disabledIDs: [.lock]))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.fileURL.path)
        guard case .unreadable = store.load().issue else {
            Issue.record("expected .unreadable, got \(String(describing: store.load().issue))")
            return
        }
    }

    @Test func parentPathComponentThatIsAFileIsUnreadableNotFirstRun() throws {
        let temp = try TempDirectory()
        let blocker = temp.url.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        guard case .unreadable = SystemCommandSettingsStore(directory: blocker).load().issue else {
            Issue.record("expected .unreadable")
            return
        }
    }

    @Test func fifoAtTheSettingsPathDoesNotHangAndIsUnreadable() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        #expect(mkfifo(store.fileURL.path, 0o600) == 0)
        guard case .unreadable = store.load().issue else {
            Issue.record("expected .unreadable")
            return
        }
    }

    @Test func symlinkedSettingsFileRoundTripsThroughARelativeLink() throws {
        let temp = try TempDirectory()
        let dotfiles = temp.url.appendingPathComponent("dotfiles", isDirectory: true)
        let config = temp.url.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let store = SystemCommandSettingsStore(directory: config)
        // Two hops: config/system-commands.json -> config/hop -> ../dotfiles/real.json
        try FileManager.default.createSymbolicLink(
            atPath: config.appendingPathComponent("hop").path, withDestinationPath: "../dotfiles/real.json")
        try FileManager.default.createSymbolicLink(atPath: store.fileURL.path, withDestinationPath: "hop")

        // Dangling for now: a first run, and saving creates the target, keeping both links.
        #expect(store.load().issue == nil)
        try store.save(SystemCommandSettings(disabledIDs: [.mute]))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: store.fileURL.path) == "hop")
        let real = dotfiles.appendingPathComponent("real.json")
        #expect(String(decoding: try Data(contentsOf: real), as: UTF8.self).contains("system.mute"))
        #expect(store.load().settings.disabledIDs == [.mute])
        #expect(store.load().issue == nil)
    }

    @Test func danglingLinkIntoAMissingFolderIsReplacedByARegularFile() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try FileManager.default.createSymbolicLink(
            atPath: store.fileURL.path, withDestinationPath: "no-such-folder/real.json")
        #expect(store.load().issue == nil)
        try store.save(SystemCommandSettings(disabledIDs: [.sleep]))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: store.fileURL.path)) == nil)
        #expect(store.load().settings.disabledIDs == [.sleep])
        #expect(!FileManager.default.fileExists(atPath: temp.url.appendingPathComponent("no-such-folder").path))
    }

    @Test func symlinkLoopIsUnreadableAndSavingRepairsIt() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        let other = temp.url.appendingPathComponent("other.json")
        try FileManager.default.createSymbolicLink(atPath: store.fileURL.path, withDestinationPath: "other.json")
        try FileManager.default.createSymbolicLink(atPath: other.path, withDestinationPath: store.fileURL.lastPathComponent)
        guard case .unreadable = store.load().issue else {
            Issue.record("expected .unreadable, got \(String(describing: store.load().issue))")
            return
        }
        try store.save(SystemCommandSettings(disabledIDs: [.lock]))
        #expect(store.load().settings.disabledIDs == [.lock])
        #expect(store.load().issue == nil)
    }

    @Test func versionIsCheckedBeforeTheBody() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        // Current version with a wrong body shape is still malformed, not "newer".
        try Data("{\"version\":1,\"disabled\":{\"system.lock\":true}}".utf8).write(to: store.fileURL)
        guard case .malformed = store.load().issue else {
            Issue.record("expected .malformed")
            return
        }
        try Data("{\"version\":9007199254740993,\"disabled\":17}".utf8).write(to: store.fileURL)
        #expect(store.load().issue == .unsupportedVersion(9_007_199_254_740_993))
        #expect(store.load().settings == SystemCommandSettings())
    }

    @Test func invalidUTF8IsMalformed() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try Data([0xFF, 0xFE, 0x80, 0x00, 0xC3]).write(to: store.fileURL)
        guard case .malformed = store.load().issue else {
            Issue.record("expected .malformed")
            return
        }
    }

    @Test func tolerantOfMissingDisabledUnknownKeysAndDuplicates() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)

        try Data("{\"version\":1}".utf8).write(to: store.fileURL)
        #expect(store.load().settings == SystemCommandSettings())
        #expect(store.load().issue == nil)

        try Data("{\"version\":1,\"disabled\":[\"system.lock\",\"system.lock\",\"\"],\"extra\":{\"x\":[1]}}".utf8)
            .write(to: store.fileURL)
        let loaded = store.load()
        #expect(loaded.issue == nil)
        #expect(loaded.settings.disabledIDs == ["system.lock", ""])
        #expect(loaded.settings.isEnabled(.sleep))
        #expect(!loaded.settings.isEnabled(.lock))
    }

    @Test func newerVersionIsReportedAndNotTrusted() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try Data("{\"version\":2,\"disabled\":[\"system.lock\"]}".utf8).write(to: store.fileURL)
        let loaded = store.load()
        #expect(loaded.issue == .unsupportedVersion(2))
        #expect(loaded.settings == SystemCommandSettings())
    }

    @Test func oversizedFileIsNotParsed() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        let size = SystemCommandSettingsStore.maximumFileSize + 1
        try Data(repeating: 0x20, count: size).write(to: store.fileURL)
        #expect(store.load().issue == .tooLarge(bytes: size))
        #expect(store.load().settings == SystemCommandSettings())
    }

    @Test func settingsPathThatIsADirectoryIsUnreadable() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
        guard case .unreadable = store.load().issue else {
            Issue.record("expected .unreadable")
            return
        }
        #expect(store.load().settings == SystemCommandSettings())
    }

    @Test func saveThrowsWhenTheDirectoryIsActuallyAFile() throws {
        let temp = try TempDirectory()
        let blocker = temp.url.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        let store = SystemCommandSettingsStore(directory: blocker)
        #expect(throws: (any Error).self) {
            try store.save(SystemCommandSettings(disabledIDs: [.lock]))
        }
        #expect(try Data(contentsOf: blocker) == Data("x".utf8))
        #expect(store.load().settings == SystemCommandSettings())
    }

    @Test func customFileNameAndIsolationBetweenDirectories() throws {
        let first = try TempDirectory()
        let second = try TempDirectory()
        let a = SystemCommandSettingsStore(directory: first.url, fileName: "custom.json")
        let b = SystemCommandSettingsStore(directory: second.url, fileName: "custom.json")
        try a.save(SystemCommandSettings(disabledIDs: [.mute]))
        #expect(a.load().settings.disabledIDs == [.mute])
        #expect(b.load().settings.disabledIDs.isEmpty)
        #expect(FileManager.default.fileExists(atPath: first.url.appendingPathComponent("custom.json").path))
    }

    @Test func persistedSettingsDriveTheRunner() async throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try store.save(SystemCommandSettings(disabledIDs: [.sleep]))

        let control = FakeSystemControl()
        let runner = SystemCommandRunner(control: control, confirmer: FakeConfirmer(answer: true))
        let catalogue = SystemCommandCatalogue.standard
        let settings = store.load().settings
        #expect(try await runner.run(try #require(catalogue.command(id: .sleep)), settings: settings) == .disabled)
        #expect(try await runner.run(try #require(catalogue.command(id: .lock)), settings: settings) == .executed)
        #expect(await control.calls == [.lockScreen])
    }
}
