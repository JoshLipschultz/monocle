# Monocle

A fast, keyboard-first launcher for macOS, written entirely in Swift. Monocle follows LaunchBar's way of working: abbreviations it learns from you, Tab for actions on the selected item, and holding the hotkey to act on whatever is selected in the app you're in.

It's a personal project built to one bar: it should feel like well-considered native Mac software, with latency first.

<p align="center">
  <img src="docs/screenshots/files-light.png" width="600" alt="Searching for files named report in the light theme">
</p>
<p align="center">
  <img src="docs/screenshots/actions-dark.png" width="600" alt="The Tab action list for a file in the dark theme">
</p>
<p align="center">
  <img src="docs/screenshots/calculator-light.png" width="600" alt="An inline calculation">
</p>

<sub>Rendered by the test suite from sample data, so the icons are placeholders.</sub>

## What it does

- **Apps, files and folders:** a file index of your chosen folders, with exclusions, live updates and arrow-key browsing into folders.
- **Learning:** picks are remembered by what you typed, so a couple of letters find what you use. You can also assign abbreviations yourself.
- **Actions (Tab):** Open With, Quick Look (Space), Move to… / Copy to… / Make Alias in… with Undo, Show in Finder and more.
- **Instant Send (hold ⌥Space):** act on the selected text or files in the app you're in: calculate, transform text, Large Type, or send it to Claude or Gemini with prompt templates.
- **Answers inline:** a calculator, unit and currency conversion, and emoji.
- **Clipboard history:** pinned items and images, with its own shortcut (⌃⌥⌘V by default) that opens straight into it.
- **More sources:** running apps, system commands, System Settings panes, web search, git repositories as projects, and Shortcuts.
- **Themes:** System Light and System Dark (with Vibrancy or Liquid Glass), plus Claude Light and Claude Dark.

## Requirements

- macOS 26 (Tahoe) or later, on an Apple silicon Mac.
- To build it: Xcode with Swift 6.

## Install the release

Download `Monocle.app.zip` from [Releases](../../releases) and unzip it. The release is ad-hoc signed and not notarized, so the first time you open it, macOS will refuse. To allow it, remove the quarantine flag in Terminal:

```bash
xattr -dr com.apple.quarantine /path/to/Monocle.app
```

Or right-click the app, choose Open, then confirm.

## Build from source

```bash
cd app
scripts/make_app.sh
```

The signed app is written to `app/build/Monocle.app`. To sign with your own certificate, put its SHA-1 hash in `app/.signing-identity` (ignored by git), or set `MONOCLE_SIGN_IDENTITY`. The script `app/scripts/make_signing_identity.sh` can create a local identity. Without either, the script signs ad hoc.

Run the tests with:

```bash
cd app
swift test
```

## Layout

- **`app/`:** the app, as a Swift package (`Sources/`, `Tests/`, `Themes/`, `scripts/`).
- **`kits/`:** standalone libraries: the file index, matching, learning, text, actions and hand-off to AI apps.
- **`SPEC.md`:** what Monocle does and why, decision by decision.
- **`design/`:** mockups and design notes.
- **`bench/`:** the matcher benchmarks that chose the search engine.

## Privacy

Monocle keeps everything on your Mac: the file index, what it learns and clipboard history. Nothing is sent anywhere unless you ask for it, for example a web search, a currency rate refresh, or a hand-off to Claude or Gemini.

## License

MIT. See [LICENSE](LICENSE).
