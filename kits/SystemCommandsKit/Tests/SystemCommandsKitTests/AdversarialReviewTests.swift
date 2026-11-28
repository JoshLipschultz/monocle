import Foundation
import Testing
@testable import SystemCommandsKit

/// Written by the adversarial reviewer. Every test in this file FAILED against the kit as
/// reviewed and passes now that the kit is fixed; they stay as regression tests. The
/// assertions are unchanged. The only edit is `settings: .allEnabled` on the two
/// `runner.run` calls, needed because the same review made that parameter required.
/// Fakes and temporary directories only; nothing real is executed.
@Suite struct AdversarialReviewTests {
    let catalogue = SystemCommandCatalogue.standard

    // MARK: 1. Settings: a newer file whose shape changed is misreported as damaged

    /// `load()` decodes the whole v1 shape before it looks at `version`, so a file written
    /// by a newer kit is only recognised as newer if it still happens to decode as v1. A
    /// version bump is exactly when the shape of `disabled` changes; such a file comes
    /// back as `.malformed`, which tells the app "corrupt, safe to repair by overwriting"
    /// instead of "written by a newer version".
    @Test(arguments: [
        "{\"version\":2,\"disabled\":{\"system.lock\":true}}",
        "{\"version\":2,\"disabled\":[{\"id\":\"system.lock\",\"until\":\"2027-01-01\"}]}",
        "{\"version\":3,\"disabled\":\"none\"}",
    ])
    func newerVersionWithAChangedShapeIsReportedAsNewerNotMalformed(contents: String) throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        try Data(contents.utf8).write(to: store.fileURL)

        let issue = store.load().issue

        guard case .unsupportedVersion(let version) = issue else {
            Issue.record("expected .unsupportedVersion, got \(String(describing: issue).prefix(90))")
            return
        }
        #expect(version >= 2)
    }

    // MARK: 2. Runner: a task that is already cancelled still puts up the confirmation

    /// The only cancellation check sits after the confirmer. A run whose task was cancelled
    /// before it started (panel dismissed, Escape) still asks "Restart this Mac?", and then
    /// throws the user's yes away. It also still runs the possibly slow state query.
    @Test func alreadyCancelledTaskDoesNotAskForConfirmation() async throws {
        let control = FakeSystemControl()
        let confirmer = FakeConfirmer(answer: true)
        let query = FakeStateQuery(satisfied: [.ejectableVolumeMounted])
        let restart = try #require(catalogue.command(id: .restart))
        let eject = try #require(catalogue.command(id: .ejectAll))

        let task = Task { () -> [SystemCommandOutcome] in
            withUnsafeCurrentTask { $0?.cancel() }
            let runner = SystemCommandRunner(control: control, confirmer: confirmer, stateQuery: query)
            return [try await runner.run(restart, settings: .allEnabled), try await runner.run(eject, settings: .allEnabled)]
        }

        #expect(try await task.value == [.cancelled, .cancelled])
        #expect(await control.calls.isEmpty)
        #expect(await confirmer.requests.isEmpty, "a cancelled run must not show a confirmation")
        #expect(await query.asked.isEmpty, "a cancelled run must not query volumes")
    }

    // MARK: 3. Search: a title does not outrank another command's alias in the same tier

    /// Within a tier the order is catalogue order, whichever phrase matched. So a command
    /// whose *alias* starts with the query beats a later command whose *title* starts with
    /// it. "screen" puts Sleep Displays (alias "screen off") above Screen Saver, and every
    /// prefix of "unmute" up to "unm" puts Eject All Disks (alias "unmount all disks",
    /// which is not in the brief) above Unmute.
    @Test func titlePrefixOutranksAnotherCommandsAliasPrefix() {
        for query in ["sc", "scr", "screen"] {
            #expect(catalogue.search(query).first?.command.id == .screenSaver, "query \(query)")
        }
        for query in ["u", "un", "unm"] {
            #expect(catalogue.search(query).first?.command.id == .unmute, "query \(query)")
        }
    }

    // MARK: 4. Settings: an unreachable settings directory looks like a first run

    /// `load()` treats "fileExists is false" as "no file yet". `fileExists` is also false
    /// when the directory cannot be traversed, so a permissions problem is reported as a
    /// clean first run: no issue, and every command the user had switched off is back on.
    @Test func settingsDirectoryThatCannotBeReadIsReportedNotTreatedAsFirstRun() throws {
        let temp = try TempDirectory()
        let locked = temp.url.appendingPathComponent("locked", isDirectory: true)
        let store = SystemCommandSettingsStore(directory: locked)
        try store.save(SystemCommandSettings(disabledIDs: [.shutDown]))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }

        let loaded = store.load()

        guard case .unreadable = loaded.issue else {
            Issue.record("expected .unreadable, got \(String(describing: loaded.issue)); settings \(loaded.settings)")
            return
        }
    }

    // MARK: 5. Settings: a symlinked settings file

    /// The size guard reads the attributes of the link itself, not of its target, so the
    /// "not parsed above 1 MB" promise does not hold for a symlinked settings file.
    @Test func sizeGuardAppliesToTheTargetOfASymlink() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        let big = temp.url.appendingPathComponent("big.json")
        let size = SystemCommandSettingsStore.maximumFileSize + 1
        try Data(repeating: 0x20, count: size).write(to: big)
        try FileManager.default.createSymbolicLink(at: store.fileURL, withDestinationURL: big)

        let issue = store.load().issue

        #expect(issue == .tooLarge(bytes: size), "got \(String(describing: issue).prefix(90))")
    }

    /// `load()` follows a symlink but `save()` replaces it with a regular file, so a
    /// settings file kept in a dotfiles folder and linked into place silently stops being
    /// the file the launcher writes.
    @Test func savingThroughASymlinkWritesTheLinkedFile() throws {
        let temp = try TempDirectory()
        let store = SystemCommandSettingsStore(directory: temp.url)
        let real = temp.url.appendingPathComponent("dotfiles-system-commands.json")
        try Data("{\"version\":1,\"disabled\":[\"system.lock\"]}".utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: store.fileURL, withDestinationURL: real)
        #expect(store.load().settings.disabledIDs == [.lock])

        try store.save(SystemCommandSettings(disabledIDs: [.sleep]))

        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: store.fileURL.path)) != nil,
                "the symlink was replaced by a regular file")
        #expect(String(decoding: try Data(contentsOf: real), as: UTF8.self).contains("system.sleep"),
                "the linked file still holds the old settings")
    }
}
