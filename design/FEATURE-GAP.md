# Monocle vs LaunchBar 6.24 and Alfred 6: feature gap and ranking (2026-11-29)

**Versions.** LaunchBar's current release is 6.24 (27 Apr 2026). Alfred is now **6.0.3**, not 5. Alfred 6 adds the Alfred UI Toolkit, persistent query history, a Text Transformer workflow and an optional AI workflow that needs your own API key.

**PP column.** "PP" means a feature needs Alfred's Powerpack. "PP?" means it couldn't be confirmed: Alfred's homepage puts one "requires Powerpack" note under its whole feature grid rather than marking individual features.

**Monocle status** comes from SPEC §13–§24, WAVE6.md and the module list.

## Inventory

| Feature | LaunchBar | Alfred (+PP) | Monocle |
|---|---|---|---|
| Apps and files, adaptive abbreviations | Yes | Yes (free) | **Has** (learned plus hand-assigned) |
| Object→action (Tab), contextual actions | Yes | Universal Actions (PP?) | **Has** |
| Instant Send (hold hotkey) | Yes | Selection hotkey (PP?) | **Has** |
| Folder browsing, sub-search | Yes, with sort orders | File Navigation (PP) | **Partial**: →/← browsing, no sub-search inside a category |
| Move/Copy/Alias with modifier keys | Yes | Yes (PP) | **Has**, with undo |
| Rename, New Folder, Duplicate, Compress, Tags, Symlink | Yes | Partial (PP) | **Missing** |
| Multi-select: Staging (LB) / File Buffer (Alfred) | Yes | Yes (PP?) | **Missing** (WAVE6 Later) |
| ⌘G pull in Finder selection inside the panel | Yes | No | **Partial** (hold gesture only) |
| Recent documents per app | Yes | Yes (PP?) | **Missing** (WAVE6 Later) |
| File content search | ⌘F / ⌥Space | Yes (`in`) | **Missing** |
| Clipboard history | Yes, with LIFO paste stack | Yes (PP) | **Has** (pins, images; copy, then you paste) |
| ClipMerge (⌘C twice) | Yes | No | **Missing** |
| Paste into the front app / plain-text paste | Yes | Yes (PP) | **Missing** (held by §13) |
| Snippets with placeholders | Yes | Yes (PP) | **Missing** (WAVE6 Later) |
| Text transforms, Large Type | Yes | Yes; Text Transformer is 6-only | **Has** |
| Calculator, units, currency | Yes | Yes | **Has** |
| Dates, time zones in the calculator | Partial | Partial | **Missing** (WAVE6 Later) |
| Web search templates, live suggestions | Yes | Yes | **Has** |
| Browser bookmarks and history | Yes | Bookmarks (PP?) | **Missing** (WAVE6 Skipped) |
| Dictionary, spelling | Via actions | Yes | **Missing** |
| Contacts, email | Yes | Yes (PP) | **Missing** (WAVE6 Skipped) |
| Calendar events and reminders by text | Yes (`@`, `>` syntax) | Workflows only | **Missing** (WAVE6 Skipped) |
| Music browsing and control | Yes | Mini player (PP) | **Missing** (WAVE6 Skipped) |
| System commands, running apps | Yes | Yes | **Has** |
| macOS Services menu | Yes | No | **Missing** |
| Shell commands (`>`) | Yes | Yes (PP) | **Missing** |
| Scripted extensions | JS/AS/Py/Ruby/Swift actions | Workflows, UI Toolkit | **Partial**: Shortcuts rows only |
| Instant Open (repeat the last abbreviation key) | Yes | No | **Missing** |
| Modifier-tap hotkeys, extra hotkeys | Yes | Yes (PP) | **Partial** (one hotkey) |
| Query history | Recent inputs | Persistent in 6 | **Partial** (↑ recall, memory only) |
| Themes | Yes | Yes | **Has** |
| Settings sync | No | Yes (PP) | **Missing** |
| Drag and drop to and from the panel | Yes | Yes | **Missing** |
| AI | No | Optional workflow (6) | **Has** |

## Ranked: what to add

1. **Auto-paste decision (§13), S once decided.** It unblocks items 2, 6 and 7, and Replace Selection. It needs one Accessibility grant, explained at first use.
2. **Paste from history + "paste as plain text" (⌥Return), S.** The daily payoff of the clipboard history Monocle already has. Depends on item 1.
3. **Staging / collect-and-act, L.** LaunchBar's way to work on many items: stage several, review them, then Tab acts on all of them. It reuses filing, notices and ask-mode chips. Should lead the next wave.
4. **Rename / New Folder / Duplicate / Compress, M.** Natural partners to Move to…. Rename needs an editable header.
5. **Kind and date filters, and folder-qualified queries (`mon/spec`), M.** These make short queries more selective, which also helps latency.
6. **Snippets, M.** Plain-text files with `{date}`, `{clipboard}` and `{cursor}` placeholders: pick one, then paste. No system-wide expansion. Depends on item 1.
7. **Paste stack and ClipMerge, S.** Small once paste exists.
8. **Recent documents per app (→ on an app), M.** Needs a one-day spike first on how to read each app's recent documents.
9. **⌘G "get Finder selection" inside the open panel, S.** No new permission needed.
10. **Date and time-zone answers in the calculator, S–M.** For example "3pm PT in Berlin", "today + 45d", "days until 24 Dec".
11. **Calendar events and reminders by text, M.** LaunchBar's syntax, through EventKit. Worth revisiting, because the date parser is shared with item 10.
12. **Instant Open, S.** Repeating the last abbreviation key opens the selection.
13. **Proxy items, M:** "Current Web Page" and the front Finder folder, as rows to act on.
14. **Dictionary / Define, S.** Uses the Mac's built-in dictionaries, with an answer in the panel.
15. **File content search (`in …`), M.** Behind an explicit keyword and streamed, never on the keystroke path.
16. **Drag and drop out of the panel, S–M.**
17. **Browser bookmarks, M.** Chrome, Arc and Firefox first; Safari would need Full Disk Access, so leave it opt-in. Never history.
18. **Services menu items as actions on held text and files, M.** The list of services needs curating.
19. **Extra hotkeys, S:** for clipboard, snippets and ask mode. A modifier double-tap would need Input Monitoring, so opt-in only.
20. **Shell command row (`>` runs in Terminal), S.** Hands the command to Terminal and never runs it silently.
21. **Persistent, clearable query history, S.** Local only, off by default.

## Not worth it

- **Script actions, Alfred-style workflows, a UI toolkit:** a big security and maintenance surface; Shortcuts rows cover most of it.
- **Music control, timers, colour values, window layouts, menu-bar command search:** off the core, or done better by macOS.
- **Contacts browsing and email-composition actions:** rare from a launcher.
- **Settings sync, Alfred Remote, 1Password integration:** this is a single-Mac personal build, and credentials stay out of Monocle.
- **A typo-tolerance tier, VoiceOver work:** excluded by §13 and §14.
- **Streamed cloud answers inside the panel:** breaks the hand-off and privacy model.
- **System-wide snippet auto-expansion:** needs a global key monitor watching every keystroke.

## Sources

- **LaunchBar:**
  - [features](https://www.obdev.at/products/launchbar/features.html)
  - [release notes](https://obdev.at/launchbar/releasenotes.html)
  - [Working with Files](https://help.obdev.at/resources/launchbar/help/WorkingWithFiles.html)
  - [Clipboard History](https://www.obdev.at/resources/launchbar/help/ClipboardHistory.html)
  - [Calendars](https://help.obdev.at/resources/launchbar/help/WorkingWithCalendars.html)
  - [Actions](https://help.obdev.at/resources/launchbar/help/ActionConcepts.html)
  - [staging (2014, check the keys against 6.24)](https://mjtsai.com/blog/2014/09/02/launchbars-new-staging-area/)
- **Alfred:**
  - [home](https://www.alfredapp.com/)
  - [Powerpack](https://www.alfredapp.com/powerpack/)
  - [features help](https://www.alfredapp.com/help/features/)
  - [Snippets](https://www.alfredapp.com/help/features/snippets/)
  - [Universal Actions](https://www.alfredapp.com/universal-actions/)
  - [What's New (Alfred 6)](https://www.alfredapp.com/whats-new/)
