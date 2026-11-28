import Foundation
import EmojiTableBuilder

// Rebuilds the bundled emoji table.
//
//   swift run emojikit-generate --output Sources/EmojiKit/Generated/BundledEmojiTable.swift
//
// Reads (read-only) the CoreEmoji resources shipped with macOS, or the
// directory given with --resources, and writes exactly one file: --output.

var output: String? = nil
var resources: String? = nil
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--output" where !arguments.isEmpty: output = arguments.removeFirst()
    case "--resources" where !arguments.isEmpty: resources = arguments.removeFirst()
    default:
        FileHandle.standardError.write(Data("usage: emojikit-generate --output <file.swift> [--resources <directory>]\n".utf8))
        exit(2)
    }
}
guard let output else {
    FileHandle.standardError.write(Data("usage: emojikit-generate --output <file.swift> [--resources <directory>]\n".utf8))
    exit(2)
}

let source: any EmojiSourceReading = resources.map { DirectoryEmojiSource(root: URL(fileURLWithPath: $0, isDirectory: true)) }
    ?? DirectoryEmojiSource.system
let result = EmojiTableBuilder.build(source: source, osDescription: EmojiTableBuilder.currentOSDescription)
do {
    try Data(EmojiTableBuilder.swiftSource(tableText: result.tableText).utf8)
        .write(to: URL(fileURLWithPath: output), options: .atomic)
} catch {
    FileHandle.standardError.write(Data("could not write \(output): \(error.localizedDescription)\n".utf8))
    exit(1)
}
print(result.report.summary)
print("wrote \(output) (\(result.tableText.utf8.count) bytes of table)")
