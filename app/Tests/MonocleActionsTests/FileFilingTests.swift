import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleActions

/// Move to…, Copy to… and Make Alias in… (SPEC 24) on real files in a fresh temporary folder,
/// through `TempDirActionHost`: its Trash is a folder of its own, so nothing reaches the user's
/// files or Trash.
@MainActor
final class FileFilingTests: XCTestCase {
    private var root: URL!
    private var host: TempDirActionHost!
    private var index: FakeFolderIndex!
    private var ranker: DestinationRanker!
    private var filing: FileFiling!

    override func setUp() async throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("monocle-filing-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        root = made.resolvingSymlinksInPath()
        host = TempDirActionHost(trashFolder: root.appendingPathComponent(".Trash-test", isDirectory: true))
        ranker = DestinationRanker()
        host.ranker = ranker
        index = FakeFolderIndex()
        filing = FileFiling(index: { [unowned self] in self.index }, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    override func tearDown() async throws {
        for locked in ["Locked", "Desk/secret.txt"] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(locked).path)
        }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Fixtures

    @discardableResult
    private func file(_ relative: String, _ text: String = "x") throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    @discardableResult
    private func folder(_ relative: String, indexed: Bool = true) throws -> URL {
        let url = root.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if indexed { index.folders.append(url) }
        return url
    }

    private func item(_ url: URL, kind: ItemKind = .file) -> Item {
        Item(id: ItemID(provider: "files", key: url.path), kind: kind, title: url.lastPathComponent, payload: .file(url))
    }

    private func context(_ item: Item, modifiers: ActionModifiers = []) -> ActionContext {
        ActionContext(item: item, query: "", host: host, modifiers: modifiers)
    }

    /// The destination list for `operation` on `item`, as the row shows it.
    private func destinations(_ item: Item, _ operation: FilingOperation) throws -> (title: String, rows: [Action]) {
        let row = try XCTUnwrap(filing.rowActions(for: item).first { $0.title.hasPrefix(Self.titles[operation]!) })
        guard case .showActions(let title, let rows) = row.perform(context(item)) else {
            XCTFail("the destination list")
            return ("", [])
        }
        return (title, rows)
    }
    private static let titles: [FilingOperation: String] = [.move: "Move to", .copy: "Copy to", .alias: "Make Alias in"]

    private func choose(_ name: String, in rows: [Action], for item: Item) throws -> ActionOutcome {
        try XCTUnwrap(rows.first { $0.title == name }, "no row \(name)").perform(context(item))
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func text(_ url: URL) -> String? { (try? Data(contentsOf: url)).flatMap { String(data: $0, encoding: .utf8) } }

    // MARK: The rows

    func testFilesAndFoldersGetTheThreeRowsAfterShowInFinder() throws {
        let a = try file("Desk/a.txt")
        let provider = ContextualActions(home: root.path, filing: filing)
        let titles = provider.actions(for: context(item(a))).map(\.title)
        let reveal = try XCTUnwrap(titles.firstIndex(of: "Show in Finder"))
        XCTAssertEqual(Array(titles[(reveal + 1)...(reveal + 3)]), ["Move to\u{2026}", "Copy to\u{2026}", "Make Alias in\u{2026}"])
        let plans = try folder("Plans", indexed: false)
        XCTAssertTrue(provider.actions(for: context(item(plans, kind: .folder))).map(\.title).contains("Move to\u{2026}"))
        XCTAssertTrue(filing.rowActions(for: item(a)).allSatisfy(\.opensList))
        XCTAssertTrue(filing.rowActions(for: Item(id: ItemID(provider: "apps", key: "x"), kind: .app, title: "x")).isEmpty)
    }

    func testWithoutTheIndexTheRowSaysWhyNoListShows() throws {
        let a = try file("Desk/a.txt")
        filing = FileFiling(index: { nil })
        let outcome = filing.rowActions(for: item(a))[0].perform(context(item(a)))
        guard case .failed = outcome else { return XCTFail("a failure, not an empty list") }
    }

    // MARK: The destination list

    func testTheListIsTitledAsASentenceAndLeavesOutTheParent() throws {
        let a = try file("Desk/a.txt")
        try folder("Desk")
        try folder("B")
        try folder("Archive")
        let list = try destinations(item(a), .move)
        XCTAssertEqual(list.title, "Move \u{201C}a.txt\u{201D} to\u{2026}")
        XCTAssertEqual(list.rows.map(\.title), ["Archive", "B"], "the folder it is in is not offered; the rest by name")
        XCTAssertTrue(list.rows.allSatisfy { !$0.countsAsPick }, "filing is not a pick of the file")
        XCTAssertEqual(try destinations(item(a), .alias).title, "Make Alias of \u{201C}a.txt\u{201D} in\u{2026}")
    }

    func testAFolderIsNotOfferedItselfNorAnythingInside() throws {
        let plans = try folder("Work/Plans")
        try folder("Work/Plans/Drafts")
        try folder("Work/Plans/Drafts/Old")
        try folder("Work/Plansville")
        try folder("Work")
        try folder("Elsewhere")
        let rows = try destinations(item(plans, kind: .folder), .move).rows
        XCTAssertEqual(rows.map(\.title), ["Elsewhere", "Plansville"])
    }

    func testTheRestAreInFindersOrder() throws {
        let a = try file("Desk/a.txt")
        for name in ["Invoices 10", "Invoices 2", "\u{C9}t\u{E9}", "zeta", "Alpha"] { try folder(name) }
        XCTAssertEqual(try destinations(item(a), .move).rows.map(\.title), ["Alpha", "\u{C9}t\u{E9}", "Invoices 2", "Invoices 10", "zeta"])
    }

    func testAFolderListedTwiceIsNoTrouble() throws {
        let a = try file("Desk/a.txt")
        let b = try folder("B")
        index.folders.append(b)  // the index may hold a path twice while its events are on their way
        XCTAssertEqual(try destinations(item(a), .move).rows.map(\.title), ["B", "B"])
    }

    func testRecentDestinationsComeFirstMostRecentFirst() throws {
        let a = try file("Desk/a.txt")
        let x = try folder("X"), y = try folder("Y")
        try folder("Alpha")
        ranker.recent = [item(y, kind: .folder).id, item(x, kind: .folder).id]
        XCTAssertEqual(try destinations(item(a), .move).rows.map(\.title), ["Y", "X", "Alpha"])
        XCTAssertEqual(ranker.asked, [FileFiling.destinationQuery])
    }

    func testChoosingADestinationRecordsTheFolderNotTheFile() throws {
        let a = try file("Desk/a.txt")
        let b = try folder("B")
        _ = try choose("B", in: destinations(item(a), .copy).rows, for: item(a))
        XCTAssertEqual(ranker.picks.map(\.query), [FileFiling.destinationQuery])
        XCTAssertEqual(ranker.picks.map(\.item.id), [item(b, kind: .folder).id])
    }

    func testNothingIsLearnedWhenTheFilingFailsOrStops() throws {
        let a = try file("Desk/a.txt")
        let locked = try folder("Locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        _ = try choose("Locked", in: destinations(item(a), .move).rows, for: item(a))
        try folder("B")
        try file("B/a.txt")
        guard case .showActions(_, let clash) = try choose("B", in: destinations(item(a), .move).rows, for: item(a)) else {
            return XCTFail("the clash list")
        }
        _ = clash[2].perform(context(item(a)))
        XCTAssertTrue(ranker.picks.isEmpty, "only a folder something went to is a recent destination")
    }

    func testInstantSendsDestinationsAreLearnedToo() throws {
        let a = try file("Desk/a.txt")
        let b = try folder("B")
        // ⌘Return on a folder row performs at once; the confirmed list rows perform the same way.
        _ = filing.perform(.move, [a], into: b, host: host)
        let c = try folder("C")
        let copy = filing.actions(files: [b.appendingPathComponent("a.txt")], into: c, name: "\u{201C}a.txt\u{201D}")[1]
        _ = copy.perform(context(item(a)))
        XCTAssertEqual(ranker.picks.map(\.item.id), [item(b, kind: .folder).id, item(c, kind: .folder).id])
    }

    func testEachDestinationSaysTheWholeSentenceAndBrowsesIntoItsSubfolders() throws {
        let a = try file("Desk/a.txt")
        let invoices = try folder("Invoices")
        try folder("Invoices/2025")
        try folder("Invoices/2026")
        try folder("Invoices/2026/Q1")
        try folder("Other")
        let rows = try destinations(item(a), .move).rows
        let row = try XCTUnwrap(rows.first { $0.title == "Invoices" })
        XCTAssertEqual(row.sentence, "a.txt \u{2192} Move to \u{2192} Invoices")
        XCTAssertEqual(row.distinguisher, root.lastPathComponent, "the parent, drawn only when two titles are the same")
        guard case .showActions(let title, let inside)? = row.browse?(context(item(a))) else { return XCTFail("its subfolders") }
        XCTAssertEqual(title, "Folders in \u{201C}Invoices\u{201D}")
        XCTAssertEqual(inside.map(\.title), ["2025", "2026"], "its own subfolders only, by name")
        guard case .notice(let notice) = inside[1].perform(context(item(a))) else { return XCTFail() }
        XCTAssertEqual(notice.message, "Moved to 2026")
        XCTAssertTrue(exists(invoices.appendingPathComponent("2026/a.txt")))
    }

    func testTheParentIsLeftOutWhenTheItemIsReachedThroughALink() throws {
        let desk = try folder("Desk")
        try file("Desk/a.txt")
        try folder("B")
        let link = root.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: desk)
        let viaLink = link.appendingPathComponent("a.txt")
        XCTAssertEqual(try destinations(item(viaLink), .move).rows.map(\.title), ["B"])
    }

    func testWithTheIndexOnButNoOtherFolderTheRowSaysSo() throws {
        let a = try file("Desk/a.txt")
        try folder("Desk")
        guard case .failed(let message) = filing.rowActions(for: item(a))[0].perform(context(item(a))) else { return XCTFail() }
        XCTAssertEqual(message, "No other folders are indexed")
        filing = FileFiling(index: { nil })
        guard case .failed(let off) = filing.rowActions(for: item(a))[0].perform(context(item(a))) else { return XCTFail() }
        XCTAssertEqual(off, "Turn on file search to choose a folder")
    }

    // MARK: Moving, copying, aliases, undo

    func testMoveToAFolderMovesItAndUndoPutsItBack() throws {
        let a = try file("Desk/a.txt", "hello")
        let b = try folder("B")
        let outcome = try choose("B", in: destinations(item(a), .move).rows, for: item(a))
        guard case .notice(let notice) = outcome else { return XCTFail("a notice") }
        XCTAssertEqual(notice.style, .success)
        XCTAssertEqual(notice.message, "Moved to B")
        let moved = b.appendingPathComponent("a.txt")
        XCTAssertFalse(exists(a))
        XCTAssertEqual(text(moved), "hello")
        XCTAssertEqual(index.moves.map(\.to.path), [moved.path], "the index follows at once")

        let undo = try XCTUnwrap(notice.undo)
        XCTAssertEqual(undo.title, "Undo Move")
        XCTAssertEqual(undo.perform(context(item(a))), .keepOpen)
        XCTAssertEqual(text(a), "hello")
        XCTAssertFalse(exists(moved))
        XCTAssertEqual(index.moves.last?.to.path, a.path)
        XCTAssertTrue(host.trashed.isEmpty)
    }

    func testCopyLeavesTheOriginalAndUndoRemovesOnlyTheCopy() throws {
        let a = try file("Desk/a.txt", "hello")
        let b = try folder("B")
        guard case .notice(let notice) = try choose("B", in: destinations(item(a), .copy).rows, for: item(a)) else { return XCTFail() }
        XCTAssertEqual(notice.message, "Copied to B")
        let copy = b.appendingPathComponent("a.txt")
        XCTAssertEqual(text(a), "hello")
        XCTAssertEqual(text(copy), "hello")
        XCTAssertTrue(index.moves.isEmpty, "a copy moves nothing in the index")
        _ = notice.undo?.perform(context(item(a)))
        XCTAssertFalse(exists(copy))
        XCTAssertEqual(text(a), "hello")
        XCTAssertEqual(host.trashed.map(\.path), [copy.path], "the copy goes to the Trash, never deleted outright")
    }

    func testMakeAliasCreatesAFinderAliasThatResolvesToTheSource() throws {
        let a = try file("Desk/a.txt")
        let b = try folder("B")
        guard case .notice(let notice) = try choose("B", in: destinations(item(a), .alias).rows, for: item(a)) else { return XCTFail() }
        XCTAssertEqual(notice.message, "Made an alias in B")
        let alias = b.appendingPathComponent("a.txt alias")
        let values = try alias.resourceValues(forKeys: [.isAliasFileKey])
        XCTAssertEqual(values.isAliasFile, true)
        XCTAssertEqual(try URL(resolvingAliasFileAt: alias).resolvingSymlinksInPath().path, a.path)
        _ = notice.undo?.perform(context(item(a)))
        XCTAssertFalse(exists(alias))
        XCTAssertTrue(exists(a))
    }

    // MARK: Name clashes

    func testAClashOffersReplaceKeepBothAndStop() throws {
        let a = try file("Desk/a.txt", "new")
        try folder("B")
        try file("B/a.txt", "old")
        let outcome = try choose("B", in: destinations(item(a), .move).rows, for: item(a))
        guard case .showActions(let title, let choices) = outcome else { return XCTFail("the clash list") }
        XCTAssertEqual(title, "\u{201C}a.txt\u{201D} is already in \u{201C}B\u{201D}")
        XCTAssertEqual(choices.map(\.title), ["Replace \u{201C}a.txt\u{201D}", "Keep Both", "Stop"])
        XCTAssertEqual(choices[2].perform(context(item(a))), .keepOpen)
        XCTAssertTrue(exists(a), "Stop moves nothing")
    }

    func testKeepBothUsesFindersNumbering() throws {
        let a = try file("Desk/a.txt", "new")
        let b = try folder("B")
        try file("B/a.txt", "old")
        guard case .showActions(_, let choices) = try choose("B", in: destinations(item(a), .move).rows, for: item(a)) else { return XCTFail() }
        guard case .notice(let notice) = choices[1].perform(context(item(a))) else { return XCTFail() }
        XCTAssertEqual(text(b.appendingPathComponent("a 2.txt")), "new")
        XCTAssertEqual(text(b.appendingPathComponent("a.txt")), "old")
        _ = notice.undo?.perform(context(item(a)))
        XCTAssertEqual(text(a), "new")
        XCTAssertFalse(exists(b.appendingPathComponent("a 2.txt")))
    }

    func testReplaceTrashesTheOldOneAndUndoRestoresBoth() throws {
        let a = try file("Desk/a.txt", "new")
        let b = try folder("B")
        let old = try file("B/a.txt", "old")
        guard case .showActions(_, let choices) = try choose("B", in: destinations(item(a), .move).rows, for: item(a)) else { return XCTFail() }
        guard case .notice(let notice) = choices[0].perform(context(item(a))) else { return XCTFail() }
        XCTAssertEqual(text(b.appendingPathComponent("a.txt")), "new")
        XCTAssertEqual(host.trashed.map(\.path), [old.path], "the old one is in the Trash, recoverable")
        _ = notice.undo?.perform(context(item(a)))
        XCTAssertEqual(text(a), "new", "the moved one is back")
        XCTAssertEqual(text(old), "old", "and the replaced one is back in its place")
    }

    func testKeepBothNamesAPackageAsAFileAndADottedFolderAsAFolder() throws {
        let b = try folder("B")
        let app = try folder("Desk/Foo.app", indexed: false)
        try folder("B/Foo.app", indexed: false)
        let project = try folder("Desk/My.Project", indexed: false)
        try folder("B/My.Project", indexed: false)
        _ = filing.perform(.move, [app, project], into: b, host: host, clash: .keepBoth)
        XCTAssertTrue(exists(b.appendingPathComponent("Foo 2.app")), "a package is named as Finder names a file")
        XCTAssertTrue(exists(b.appendingPathComponent("My.Project 2")), "a folder keeps its dot")
    }

    func testKeepBothOfAnAliasNumbersAfterTheWholeName() throws {
        let a = try file("Desk/a.txt")
        let b = try folder("B")
        try file("B/a.txt alias")
        guard case .showActions = filing.perform(.alias, [a], into: b, host: host) else { return XCTFail("the clash list") }
        _ = filing.perform(.alias, [a], into: b, host: host, clash: .keepBoth)
        XCTAssertTrue(exists(b.appendingPathComponent("a.txt alias 2")))
    }

    func testNamesClashWhateverTheirCaseOnADiskThatIgnoresCase() throws {
        let recording = RecordingActionHost()
        let a = root.appendingPathComponent("Desk/a.txt"), b = root.appendingPathComponent("B")
        recording.filingStateAnswer = FilingState(namesInFolder: ["A.txt"], caseSensitive: false)
        guard case .showActions(let title, _) = filing.perform(.move, [a], into: b, host: recording) else {
            return XCTFail("the clash list")
        }
        XCTAssertEqual(title, "\u{201C}a.txt\u{201D} is already in \u{201C}B\u{201D}")
        _ = filing.perform(.move, [a], into: b, host: recording, clash: .keepBoth)
        guard case .file(_, let items, _)? = recording.effects.last else { return XCTFail() }
        XCTAssertEqual(items.map(\.name), ["a 2.txt"])
        recording.filingStateAnswer = FilingState(namesInFolder: ["A.txt"], caseSensitive: true)
        guard case .notice = filing.perform(.move, [a], into: b, host: recording) else { return XCTFail("no clash") }
    }

    func testANameThatTurnsUpAfterTheCheckStillOffersTheChoice() throws {
        let recording = RecordingActionHost()
        recording.filingFailure = .nameTaken("a.txt")
        let a = root.appendingPathComponent("Desk/a.txt"), b = root.appendingPathComponent("B")
        guard case .showActions(_, let choices) = filing.perform(.move, [a], into: b, host: recording) else {
            return XCTFail("the clash list, not a failure that offers nothing")
        }
        XCTAssertEqual(choices.map(\.title), ["Replace \u{201C}a.txt\u{201D}", "Keep Both", "Stop"])
    }

    // MARK: Several items

    func testItemsAlreadyInTheFolderStayWhereTheyAre() throws {
        let b = try folder("B")
        let there = try file("B/x.txt", "there")
        let a = try file("Desk/a.txt")
        guard case .notice(let notice) = filing.perform(.move, [there, a], into: b, host: host) else { return XCTFail() }
        XCTAssertEqual(notice.style, .success)
        XCTAssertEqual(text(there), "there", "not clashed with itself, not renamed, not trashed")
        XCTAssertTrue(exists(b.appendingPathComponent("a.txt")))
        XCTAssertTrue(host.trashed.isEmpty)
        XCTAssertEqual(filing.perform(.copy, [there], into: b, host: host), .failed("Already in B"))
    }

    func testTwoItemsOfTheSameNameAreRefused() throws {
        let one = try file("Desk/a.txt"), two = try file("Other/A.txt")
        let b = try folder("B")
        XCTAssertEqual(filing.perform(.move, [one, two], into: b, host: host), .failed("Two items are named \u{201C}A.txt\u{201D}"))
        XCTAssertTrue(exists(one) && exists(two), "neither is filed: one would land on the other")
    }

    func testAMoveOutOfAReadOnlyFolderNamesThatFolder() throws {
        let locked = try folder("Locked", indexed: false)
        let a = try file("Locked/a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let b = try folder("B")
        guard case .notice(let notice) = filing.perform(.move, [a], into: b, host: host) else { return XCTFail("a failure notice") }
        XCTAssertEqual(notice.message, "\u{201C}Locked\u{201D} is read-only, so \u{201C}a.txt\u{201D} can\u{2019}t be moved out of it")
        _ = notice.fix?.perform(context(item(a)))
        XCTAssertEqual(host.recording.effects, [.reveal(locked)], "the fix shows the folder it is in, not the destination")
        guard case .notice(let copied) = filing.perform(.copy, [a], into: b, host: host) else { return XCTFail() }
        XCTAssertEqual(copied.style, .success, "a copy takes nothing out")
    }

    func testLogLabelsNameNoItem() {
        let url = URL(fileURLWithPath: "/Users/someone/Secret Plans/a.txt")
        for failure in [FilingFailure.sourceMissing(url), .unmovable(url), .nameTaken("Secret Plans"), .sameName("Secret Plans"),
                        .other("Secret Plans couldn’t be copied")] {
            XCTAssertFalse(failure.logLabel.contains("Secret"), failure.logLabel)
        }
    }

    func testAnUndoThatFindsTheNameTakenSaysWhichAndWhere() throws {
        let a = try file("Desk/a.txt")
        let b = try folder("B")
        guard case .notice(let notice) = filing.perform(.move, [a], into: b, host: host) else { return XCTFail() }
        try file("Desk/a.txt", "a new one")
        XCTAssertEqual(notice.undo?.perform(context(item(a))),
                       .failed("Couldn\u{2019}t undo: \u{201C}a.txt\u{201D} is already in Desk"))
    }

    func testKeepBothNames() {
        XCTAssertEqual(FileFiling.keepBothName("a.txt", isDirectory: false) { ["a.txt"].contains($0) }, "a 2.txt")
        XCTAssertEqual(FileFiling.keepBothName("a.txt", isDirectory: false) { ["a.txt", "a 2.txt"].contains($0) }, "a 3.txt")
        XCTAssertEqual(FileFiling.keepBothName("Report 2.pdf", isDirectory: false) { ["Report 2.pdf"].contains($0) }, "Report 3.pdf")
        XCTAssertEqual(FileFiling.keepBothName("Photos", isDirectory: true) { ["Photos"].contains($0) }, "Photos 2")
        XCTAssertEqual(FileFiling.keepBothName("My.Project", isDirectory: true) { ["My.Project"].contains($0) }, "My.Project 2")
        XCTAssertEqual(FileFiling.keepBothName("a.txt alias", isDirectory: true) { ["a.txt alias"].contains($0) }, "a.txt alias 2")
    }

    // MARK: Failures

    func testAReadOnlyFolderFailsWithShowInFinderAsTheFix() throws {
        let a = try file("Desk/a.txt")
        let locked = try folder("Locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        guard case .notice(let notice) = try choose("Locked", in: destinations(item(a), .move).rows, for: item(a)) else {
            return XCTFail("a failure notice")
        }
        XCTAssertEqual(notice.style, .failure)
        XCTAssertEqual(notice.message, "Locked is read-only")
        XCTAssertTrue(exists(a))
        let fix = try XCTUnwrap(notice.fix)
        XCTAssertEqual(fix.title, "Show in Finder")
        _ = fix.perform(context(item(a)))
        XCTAssertEqual(host.recording.effects, [.reveal(locked)])
    }

    func testAnItemThatWentAwaySaysSo() throws {
        let a = try file("Desk/a.txt")
        let b = try folder("B")
        try FileManager.default.removeItem(at: a)
        XCTAssertEqual(filing.perform(.move, [a], into: b, host: host), .failed("\u{201C}a.txt\u{201D} is no longer there"))
    }

    func testAHostWithoutFilingFailsRatherThanDismissing() throws {
        let a = try file("Desk/a.txt")
        let b = try folder("B")
        let bare = BareHost()
        XCTAssertEqual(filing.perform(.copy, [a], into: b, host: bare), .failed("Filing isn\u{2019}t available here"))
    }

    // MARK: Large copies

    func testALargeCopyRunsInTheBackgroundAndReportsItsEnd() async throws {
        let a = try file("Desk/a.txt", "hello")
        let b = try folder("B")
        host = TempDirActionHost(trashFolder: root.appendingPathComponent(".Trash-test"), backgroundCopyBytes: 0)
        let finished = expectation(description: "the copy ends")
        var reports: [FilingProgress] = []
        let result = host.copyItems([FilingItem(source: a, name: "a.txt")], to: b) { progress in
            reports.append(progress)
            if case .finished = progress { finished.fulfill() }
        }
        XCTAssertEqual(result, .started)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(reports.first, .filing(item: 1, total: 1, fraction: 0))
        guard case .finished(.done(let record))? = reports.last else { return XCTFail() }
        XCTAssertEqual(record.items.map(\.result.lastPathComponent), ["a.txt"])
        XCTAssertEqual(text(b.appendingPathComponent("a.txt")), "hello")
        // The panel learns it started; the notice has no undo while the copy is on its way.
        host = TempDirActionHost(trashFolder: root.appendingPathComponent(".Trash-test"), backgroundCopyBytes: 0)
        guard case .notice(let notice) = filing.perform(.copy, [a], into: try folder("C"), host: host) else { return XCTFail() }
        XCTAssertEqual(notice.message, "Copying to C")
        XCTAssertNil(notice.undo)
    }

    func testProgressLine() {
        XCTAssertEqual(FileFiling.progressMessage(item: 3, total: 7, fraction: 0.42), "Copying 3 of 7 \u{00B7} 42%")
        XCTAssertEqual(FileFiling.progressMessage(item: 1, total: 1, fraction: 1.5), "Copying \u{00B7} 100%")
        XCTAssertEqual(FileFiling.progressMessage(.move, item: 2, total: 3, fraction: 0.5), "Moving 2 of 3 \u{00B7} 50%")
    }

    /// Runs `perform` and waits for its background work's last report through `updates`.
    private func performInBackground(_ operation: FilingOperation, _ sources: [URL], into folder: URL)
        async throws -> (first: ActionOutcome, reports: [ActionNotice]) {
        var reports: [ActionNotice] = []
        let ended = expectation(description: "the work ends")
        let first = filing.perform(operation, sources, into: folder, host: host) { notice in
            reports.append(notice)
            if notice.undo != nil || notice.style == .failure { ended.fulfill() }
        }
        await fulfillment(of: [ended], timeout: 5)
        return (first, reports)
    }

    func testABackgroundCopyEndsWithItsUndoThroughTheNotice() async throws {
        let a = try file("Desk/a.txt", "hello")
        let b = try folder("B")
        host = TempDirActionHost(trashFolder: root.appendingPathComponent(".Trash-test"), backgroundCopyBytes: 0)
        host.ranker = ranker
        let (first, reports) = try await performInBackground(.copy, [a], into: b)
        XCTAssertEqual(first.notice?.message, "Copying to B")
        XCTAssertEqual(reports.first?.message, "Copying \u{00B7} 0%", "the progress line")
        let end = try XCTUnwrap(reports.last)
        XCTAssertEqual(end.message, "Copied to B")
        XCTAssertEqual(ranker.picks.map(\.item.id), [item(b, kind: .folder).id], "learned once it is done")
        _ = end.undo?.perform(context(item(a)))
        XCTAssertFalse(exists(b.appendingPathComponent("a.txt")))
    }

    func testAFailedBackgroundCopyEndsInAFailureNotice() async throws {
        let secret = try file("Desk/secret.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret.path)
        let b = try folder("B")
        host = TempDirActionHost(trashFolder: root.appendingPathComponent(".Trash-test"), backgroundCopyBytes: 0)
        let (_, reports) = try await performInBackground(.copy, [secret], into: b)
        XCTAssertEqual(reports.last?.style, .failure)
        XCTAssertEqual(reports.last?.message, "Couldn\u{2019}t copy to B")
        XCTAssertTrue(ranker.picks.isEmpty)
    }

    func testManySmallFilesCopyInTheBackground() throws {
        for n in 0..<10 { try file("Desk/Many/\(n).txt") }
        let b = try folder("B")
        host = TempDirActionHost(trashFolder: root.appendingPathComponent(".Trash-test"), backgroundCopyEntries: 5)
        let result = host.copyItems([FilingItem(source: root.appendingPathComponent("Desk/Many"), name: "Many")], to: b) { _ in }
        XCTAssertEqual(result, .started, "a few bytes in many files is still slow to copy")
    }

    func testAMoveToAnotherDiskRunsOffTheMainThreadAndTheIndexFollowsAtTheEnd() async throws {
        let a = try file("Desk/a.txt", "hello")
        let b = try folder("B")
        host = TempDirActionHost(trashFolder: root.appendingPathComponent(".Trash-test"), sameVolume: { _, _ in false })
        host.ranker = ranker
        let (first, reports) = try await performInBackground(.move, [a], into: b)
        XCTAssertEqual(first.notice?.message, "Moving to B")
        XCTAssertEqual(reports.last?.message, "Moved to B")
        XCTAssertEqual(text(b.appendingPathComponent("a.txt")), "hello")
        XCTAssertEqual(index.moves.map(\.to.path), [b.appendingPathComponent("a.txt").path], "the index follows once it is done")
        _ = reports.last?.undo?.perform(context(item(a)))
        XCTAssertEqual(text(a), "hello")
    }

    func testADestinationListOfFiftyThousandFoldersOpensWithinBudget() throws {
        let a = root.appendingPathComponent("Desk/a.txt")
        index.folders = (0..<50_000).map { root.appendingPathComponent("F\($0 % 997)/Folder \($0)", isDirectory: true) }
        let start = Date()
        let rows = filing.destinations(for: a, isFolder: false, operation: .move, ranker: ranker)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(rows.count, 50_000)
        // Built once when the list opens, never per keystroke: measured 0.14 s optimized
        // (`swift test -c release -Xswiftc -enable-testing`) and 0.2 s in a debug build, with this
        // test index's own row building. Generous here, so only a regression fails.
        XCTAssertLessThan(elapsed, 1.0, "\(elapsed)")
        // A keystroke in the list runs the launcher's matcher, which keeps the best 50 hits
        // whatever the list's length: it costs what a file search does.
        var engine = MatchEngine(config: .apps)
        engine.build(names: rows.map(\.title))
        var hits: [Hit] = []
        let typed = Date()
        _ = engine.query("fol 123", into: &hits)
        XCTAssertLessThan(Date().timeIntervalSince(typed), 0.05)
        XCTAssertLessThanOrEqual(hits.count, 50)
    }

    func testModifierKeysChooseTheOperation() {
        XCTAssertEqual(FileFiling.operation(for: .command), .move)
        XCTAssertEqual(FileFiling.operation(for: .option), .copy)
        XCTAssertEqual(FileFiling.operation(for: [.command, .option]), .alias)
        XCTAssertNil(FileFiling.operation(for: []))
        XCTAssertNil(FileFiling.operation(for: [.command, .shift]))
    }
}

/// The index as `FileFiling` sees it: a list of folders and a record of moves.
@MainActor
final class FakeFolderIndex: FolderIndex {
    var folders: [URL] = []
    private(set) var moves: [(from: URL, to: URL)] = []
    func folderItems() -> [IndexedFolder] {
        folders.map {
            IndexedFolder(item: Item(id: ItemID(provider: "files", key: $0.path), kind: .folder, title: $0.lastPathComponent,
                                     payload: .file($0)), path: $0.path)
        }
    }
    func folderItem(at url: URL) -> Item? {
        folderItems().first { $0.path == url.standardizedFileURL.path }?.item
    }
    func applyMove(from source: URL, to destination: URL) { moves.append((source, destination)) }
}

/// Answers `recentPicks` with `recent` and writes down the picks it is told of.
@MainActor
final class DestinationRanker: Ranker {
    var recent: [ItemID] = []
    private(set) var asked: [String] = []
    private(set) var picks: [PickEvent] = []
    func learnedItemIDs(for query: Query) -> [ItemID] { [] }
    func rerank(query: Query, candidates: inout [Candidate]) {}
    func recordPick(_ event: PickEvent) { picks.append(event) }
    func forget(itemID: ItemID, query: String?) {}
    func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
    func recentPicks(forQuery query: String, limit: Int) -> [ItemID] {
        asked.append(query)
        return Array(recent.prefix(limit))
    }
}

/// A host that predates filing: only the required methods, so the filing defaults answer.
@MainActor
final class BareHost: ActionHost {
    var ranker: any Ranker = PassthroughRanker()
    func open(_ url: URL) {}
    func open(_ url: URL, withApplicationAt appURL: URL) {}
    func openURL(_ url: URL) {}
    func reveal(_ url: URL) {}
    func copyToPasteboard(_ string: String) {}
    func copyFile(_ url: URL) {}
    func quickLook(_ url: URL) {}
    func moveToTrash(_ url: URL) -> Bool { false }
    func isApplicationRunning(at url: URL) -> Bool { false }
    func applications(toOpen url: URL) -> [URL] { [] }
    func quitApplication(at url: URL) {}
    func hideApplication(at url: URL) {}
    func forceQuitApplication(at url: URL) {}
    func showInfo(_ url: URL) {}
}
