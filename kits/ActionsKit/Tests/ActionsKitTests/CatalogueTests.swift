import XCTest
@testable import ActionsKit

final class AvailabilityTests: XCTestCase {
    let registry = ActionRegistry.standard()

    // MARK: File

    func testFileExistingWritable() {
        XCTAssertEqual(ids(registry.actions(for: fileContext())),
                       ["open", "reveal", "openWith", "quickLook", "copyPath", "copyFile", "copyName", "getInfo", "trash"])
    }

    func testFileReadOnlyHasNoTrash() {
        XCTAssertEqual(ids(registry.actions(for: fileContext(writable: false))),
                       ["open", "reveal", "openWith", "quickLook", "copyPath", "copyFile", "copyName", "getInfo"])
    }

    func testFileMissingKeepsOnlyStringCopies() {
        // Writable is ignored when the item is gone.
        for writable in [true, false] {
            let context = fileContext(exists: false, writable: writable)
            XCTAssertEqual(ids(registry.actions(for: context)), ["copyPath", "copyName"])
            XCTAssertNil(registry.defaultAction(for: context))
        }
    }

    func testFileNeverGetsFolderOrAppActions() {
        let all = Set(ids(registry.allActions(for: .file)))
        for id in ["browseInto", "openInTerminal", "claudeCodeSession", "quit", "forceQuit", "hide", "copyBundleIdentifier"] {
            XCTAssertFalse(all.contains(id), id)
        }
        // isRunning on a file changes nothing.
        var context = fileContext()
        context.isRunning = true
        XCTAssertEqual(ids(registry.actions(for: context)), ids(registry.actions(for: fileContext())))
    }

    // MARK: Folder

    func testFolderExistingWritable() {
        XCTAssertEqual(ids(registry.actions(for: folderContext())),
                       ["open", "browseInto", "reveal", "openWith", "quickLook", "openInTerminal", "claudeCodeSession",
                        "copyPath", "copyFile", "copyName", "getInfo", "trash"])
    }

    func testFolderPackageIsNotBrowsed() {
        XCTAssertEqual(ids(registry.actions(for: folderContext(package: true))),
                       ["open", "reveal", "openWith", "quickLook", "openInTerminal", "claudeCodeSession",
                        "copyPath", "copyFile", "copyName", "getInfo", "trash"])
    }

    func testFolderReadOnlyAndMissing() {
        XCTAssertFalse(ids(registry.actions(for: folderContext(writable: false))).contains("trash"))
        XCTAssertEqual(ids(registry.actions(for: folderContext(exists: false))), ["copyPath", "copyName"])
    }

    // MARK: App

    func testAppNotRunning() {
        XCTAssertEqual(ids(registry.actions(for: appContext(running: false))),
                       ["open", "reveal", "getInfo", "copyBundleIdentifier", "copyPath"])
    }

    func testAppRunning() {
        XCTAssertEqual(ids(registry.actions(for: appContext(running: true))),
                       ["open", "reveal", "hide", "getInfo", "copyBundleIdentifier", "copyPath", "quit", "forceQuit"])
    }

    func testAppWithoutBundleIdentifier() {
        XCTAssertEqual(ids(registry.actions(for: appContext(running: false, bundleID: nil))),
                       ["open", "reveal", "getInfo", "copyPath"])
        XCTAssertFalse(ids(registry.actions(for: appContext(bundleID: ""))).contains("copyBundleIdentifier"))
    }

    func testAppRunningButBundleDeleted() {
        // Still quittable; cannot be opened or revealed.
        XCTAssertEqual(ids(registry.actions(for: appContext(running: true, exists: false))),
                       ["hide", "copyBundleIdentifier", "copyPath", "quit", "forceQuit"])
    }

    func testAppNeverGetsTrash() {
        XCTAssertNil(registry.action("trash", for: .app))
        XCTAssertEqual(registry.action("getInfo", for: .app)?.title, "Show Info")
        XCTAssertEqual(registry.action("getInfo", for: .file)?.title, "Get Info")
    }

    // MARK: Full matrix

    /// Every combination of the context booleans for every kind, checked
    /// against the rule each action documents.
    func testFullMatrixAgainstRules() {
        let bools = [false, true]
        for kind in [ItemKind.file, .folder, .app] {
            for running in bools { for package in bools { for exists in bools { for writable in bools { for hasID in bools {
                let context = ItemContext(kind: kind, url: fileURL, isRunning: running, isPackage: package,
                                          exists: exists, isWritable: writable,
                                          bundleIdentifier: hasID ? "com.example" : nil)
                let listed = Set(ids(registry.actions(for: context)))
                for action in registry.allActions(for: kind) {
                    let expected: Bool
                    switch action.id.rawValue {
                    case "open", "reveal", "openWith", "quickLook", "copyFile", "getInfo", "openInTerminal", "claudeCodeSession":
                        expected = exists
                    case "copyPath", "copyName": expected = true
                    case "trash": expected = exists && writable
                    case "browseInto": expected = exists && !package
                    case "quit", "forceQuit", "hide": expected = running
                    case "copyBundleIdentifier": expected = hasID
                    default: XCTFail("unexpected action \(action.id)"); continue
                    }
                    XCTAssertEqual(listed.contains(action.id.rawValue), expected, "\(kind) \(action.id) \(context)")
                    XCTAssertEqual(action.isAvailable(for: context), expected)
                }
            }}}}}
        }
    }

    // MARK: Capabilities

    func testMissingOptionalServicesHideTheirActions() {
        let none = ids(registry.actions(for: folderContext(), capabilities: []))
        XCTAssertEqual(none, ["open", "browseInto", "reveal", "copyPath", "copyFile", "copyName", "getInfo", "trash"])
        let onlyTerminal = ids(registry.actions(for: folderContext(), capabilities: [.terminal]))
        XCTAssertTrue(onlyTerminal.contains("openInTerminal"))
        XCTAssertFalse(onlyTerminal.contains("claudeCodeSession"))
        XCTAssertFalse(onlyTerminal.contains("quickLook"))
    }

    func testEnvironmentReportsItsCapabilities() {
        let r = Recorder()
        XCTAssertEqual(makeEnvironment(r, optional: []).capabilities, [])
        XCTAssertEqual(makeEnvironment(r, optional: [.claudeCode, .openWith]).capabilities, [.claudeCode, .openWith])
        XCTAssertEqual(makeEnvironment(r).capabilities, .all)
    }

    func testUnknownKindHasNoActions() {
        let context = ItemContext(kind: "clipboard", url: fileURL)
        XCTAssertTrue(registry.actions(for: context).isEmpty)
        XCTAssertNil(registry.defaultAction(for: context))
        XCTAssertTrue(registry.allActions(for: "clipboard").isEmpty)
        XCTAssertTrue(registry.defaultRule(for: "clipboard").isEmpty)
    }
}

final class CatalogueMetadataTests: XCTestCase {
    let registry = ActionRegistry.standard()

    func testSearchTermsFromTheBrief() {
        for kind in [ItemKind.file, .folder, .app] {
            let reveal = registry.action("reveal", for: kind)!
            XCTAssertEqual(reveal.title, "Show in Finder")
            for word in ["reveal", "show", "finder"] { XCTAssertTrue(reveal.keywords.contains(word), word) }
        }
        for kind in [ItemKind.file, .folder] {
            let trash = registry.action("trash", for: kind)!
            for word in ["trash", "delete", "remove"] { XCTAssertTrue(trash.keywords.contains(word), word) }
        }
    }

    func testSearchStringsAreTitleThenKeywords() {
        for kind in registry.kinds {
            for action in registry.allActions(for: kind) {
                XCTAssertEqual(action.searchStrings, [action.title] + action.keywords)
            }
        }
    }

    func testEveryActionIsWellFormed() {
        XCTAssertEqual(registry.kinds, [.app, .file, .folder])
        for kind in registry.kinds {
            let actions = registry.allActions(for: kind)
            XCTAssertEqual(Set(actions.map(\.id)).count, actions.count, "duplicate id in \(kind)")
            XCTAssertEqual(Set(actions.map(\.title)).count, actions.count, "duplicate title in \(kind)")
            let hints = actions.compactMap(\.keyHint)
            XCTAssertEqual(Set(hints).count, hints.count, "duplicate key hint in \(kind)")
            for action in actions {
                XCTAssertFalse(action.id.rawValue.isEmpty)
                XCTAssertFalse(action.title.isEmpty)
                XCTAssertFalse(action.symbolName.isEmpty)
                XCTAssertFalse(action.symbolName.contains(" "))
                XCTAssertNotNil(action.keyHint, "\(action.id)")
                XCTAssertFalse(action.keywords.isEmpty, "\(action.id)")
                for word in action.keywords {
                    XCTAssertEqual(word, word.lowercased())
                    XCTAssertFalse(word.isEmpty)
                }
                // Anything that asks first is destructive, in the built-in set.
                if action.needsConfirmation { XCTAssertTrue(action.isDestructive, "\(action.id)") }
            }
        }
    }

    func testKeyHintsAvoidLauncherAndTextEditingKeys() {
        var reserved: Set<KeyHint> = [
            KeyHint("q", .command), KeyHint("w", .command), KeyHint(",", .command),
            KeyHint("a", .command), KeyHint("c", .command), KeyHint("v", .command),
            KeyHint("x", .command), KeyHint("z", .command),
            KeyHint(KeyHint.deleteKey, .command), KeyHint(KeyHint.escapeKey), KeyHint(KeyHint.tabKey),
            KeyHint(KeyHint.tabKey, .shift), KeyHint(KeyHint.downKey), KeyHint(KeyHint.upKey),
            KeyHint(KeyHint.spaceKey, .option),
            KeyHint(KeyHint.leftKey), KeyHint(KeyHint.rightKey),
        ]
        // Arrows with ⌘, ⌥ and ⇧ move or extend the caret in the search field.
        for key in [KeyHint.upKey, KeyHint.downKey, KeyHint.leftKey, KeyHint.rightKey] {
            for m: KeyHint.Modifiers in [.command, .option, .shift, [.shift, .command], [.shift, .option]] {
                reserved.insert(KeyHint(key, m))
            }
        }
        for kind in registry.kinds {
            for action in registry.allActions(for: kind) {
                if let hint = action.keyHint { XCTAssertFalse(reserved.contains(hint), "\(action.id) \(hint.display)") }
            }
        }
    }

    func testFlags() {
        func flags(_ id: ActionID, _ kind: ItemKind) -> ActionFlags { registry.action(id, for: kind)!.flags }
        XCTAssertEqual(flags("trash", .file), [.destructive, .needsConfirmation, .changesSelection])
        XCTAssertEqual(flags("trash", .folder), [.destructive, .needsConfirmation, .changesSelection])
        XCTAssertEqual(flags("forceQuit", .app), [.destructive, .needsConfirmation])
        XCTAssertEqual(flags("quit", .app), [.destructive])   // destructive-lite: tail of the list, no prompt
        XCTAssertEqual(flags("browseInto", .folder), [.changesSelection, .keepsPanelOpen])
        XCTAssertEqual(flags("quickLook", .file), [.keepsPanelOpen])
        XCTAssertEqual(flags("openWith", .file), [.keepsPanelOpen])
        XCTAssertEqual(flags("open", .app), [])
        XCTAssertEqual(flags("copyPath", .file), [])
    }

    func testKeyHintDisplay() {
        XCTAssertEqual(KeyHint(KeyHint.returnKey).display, "↩")
        XCTAssertEqual(KeyHint(KeyHint.returnKey, .command).display, "⌘↩")
        XCTAssertEqual(KeyHint("c", [.option, .command]).display, "⌥⌘C")
        XCTAssertEqual(KeyHint("q", [.command, .shift, .option, .control]).display, "⌃⌥⇧⌘Q")
        XCTAssertEqual(KeyHint(KeyHint.deleteKey, [.control, .command]).display, "⌃⌘⌫")
        XCTAssertEqual(KeyHint(KeyHint.downKey, .command).display, "⌘↓")
        XCTAssertEqual(KeyHint(KeyHint.spaceKey).display, "Space")
        XCTAssertEqual(KeyHint(KeyHint.upKey).display + KeyHint(KeyHint.leftKey).display
                       + KeyHint(KeyHint.rightKey).display + KeyHint(KeyHint.escapeKey).display
                       + KeyHint(KeyHint.tabKey).display, "↑←→⎋⇥")
    }

    func testDisplayName() {
        XCTAssertEqual(appContext().displayName, "Example App")
        XCTAssertEqual(fileContext().displayName, "Report Q3.pdf")
        XCTAssertEqual(folderContext().displayName, "monocle")
        // Only app kinds lose the extension.
        XCTAssertEqual(ItemContext(kind: .file, url: appURL).displayName, "Example App.app")
        XCTAssertEqual(ItemContext(kind: .app, url: URL(fileURLWithPath: "/x/Upper.APP")).displayName, "Upper")
    }
}
