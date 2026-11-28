import Foundation
@testable import SettingsPanesKit

/// In-memory `SettingsFileReading`: no real file is touched.
struct FakeReader: SettingsFileReading {
    struct Unlistable: Error {}
    var directories: [String: [String]] = [:]
    var files: [String: Data] = [:]

    func entryNames(inDirectory path: String) throws -> [String] {
        guard let names = directories[path] else { throw Unlistable() }
        return names
    }

    func data(atPath path: String) -> Data? { files[path] }

    static func plist(_ value: Any) -> Data {
        try! PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    /// Adds a settings extension bundle under `directory`.
    mutating func addExtension(
        directory: String = "/ext", name: String, identifier: String?,
        point: String = SettingsExtensionScanner.settingsExtensionPoint,
        attributes: [String: Any] = ["allowsXAppleSystemPreferencesURLScheme": true],
        info extra: [String: Any] = [:], loctableName: String? = nil,
        searchTerms: (file: String, content: Any)? = nil
    ) {
        directories[directory, default: []].append(name)
        var info: [String: Any] = [
            "EXAppExtensionAttributes": [
                "EXExtensionPointIdentifier": point,
                "SettingsExtensionAttributes": attributes,
            ] as [String: Any]
        ]
        if let identifier { info["CFBundleIdentifier"] = identifier }
        info.merge(extra) { _, new in new }
        let base = directory.hasSuffix("/") ? String(directory.dropLast()) : directory
        let contents = "\(base)/\(name)/Contents"
        files["\(contents)/Info.plist"] = Self.plist(info)
        if let loctableName {
            files["\(contents)/Resources/InfoPlist.loctable"] = Self.plist(
                ["en": ["CFBundleDisplayName": loctableName], "fr": ["CFBundleDisplayName": "Nom"]])
        }
        if let searchTerms {
            files["\(contents)/Resources/en.lproj/\(searchTerms.file).searchTerms"] = Self.plist(searchTerms.content)
        }
    }
}

func titles(_ matches: [SettingsMatch]) -> [String] { matches.map(\.destination.title) }
