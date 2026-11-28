# Monocle design audit (wave 4)

**What this checks:** the off-screen renders in `app/build/snapshots/`, the six themes in `app/Themes/`, and the code in `app/Sources/MonocleUI` and `app/Sources/MonocleSettingsUI` (plus the feature modules' strings and symbols). They are checked against `design/DESIGN.md` and first-party Mac conventions.

**The renders changed during the audit.** I looked at every render in the set made at about 07:38 (106 files). The other agent then regenerated the folder at 07:57: 105 files.

- **New:** `status-glyph`.
- **Gone:** `settings-commands-menu`, `settings-module-settingsui.menuswitches`.
- **Re-checked after the change:** the changed Settings renders (sidebar, Open in Terminal, Clipboard, Learning, Running Apps, System Commands, Web Searches, Index, General) and one launcher render, which was unchanged.
- **Items fixed or partly fixed in the 07:57 set are marked so.** Line numbers are as of 07:57, and `app/` is still being edited, so search by the quoted code if a line has moved.

---

## How to run the fix pass

### Priorities

- **P1:** wrong at a glance; fix this wave.
- **P2:** a clear deviation.
- **P3:** polish.

### Groups (disjoint file sets, one worker each)

| Group | Owns exactly these files | Can start |
|---|---|---|
| **T** themes | `app/Themes/*.json` | now |
| **R** rows | `MonocleUI/ThemeStyle.swift`, `ResultListView.swift`, `IconCache.swift`, `LauncherController.swift` | now |
| **P** panel | `MonocleUI/LauncherContentView.swift`, `PanelController.swift`, `Theme.swift`, `ThemeStore.swift`, `StatusMenu.swift` | now (P1 and P10 wait for H3 and H4) |
| **C** module copy and symbols | `Sources/Monocle{Apps,SystemCommands,RunningApps,Clipboard,AI,WebSearch,SettingsPanes,Emoji,Calc,Learning,Actions}/*.swift` (strings and `.symbol(...)` only) | now |
| **S** Settings structure | `MonocleSettingsUI/SettingsWindow.swift`, `Form.swift`, `CommandsPane.swift`, `SimpleListView.swift`, `SettingsUIModule.swift`, new Settings files | after H1 and H2 |
| **Q** Settings pages | `MonocleSettingsUI/GeneralPane.swift`, `IndexPane.swift`, `ModuleFields.swift`, `Applications.swift`, `HotkeyRecorder.swift`, `ThemePreview.swift` | after S (most Q items are rewritten by S) |
| **I** first run and identity | `MonocleSettingsUI/Welcome.swift`, the app icon asset | after Q; the icon needs a human |

### Human decisions (block the items named)

- **H1. Settings structure:** one sidebar window (DESIGN 6.1) versus SPEC 14's toolbar tabs; and whether SPEC 16's separate "Index & Keywords" window becomes pages in Settings. Blocks S1–S5 and Q4.
- **H2. Grouped-form route:** SwiftUI `Form.formStyle(.grouped)` hosted in AppKit, or an AppKit `GroupedSection`. Blocks S2, S6 and S7.
- **H3. Liquid Glass for the System themes** (SPEC 9 "Material — DECIDE"). Show latency with glass must be measured (SPEC 3 row 1) before it ships. Blocks P1, P2 and T15.
- **H4. Default theme "System"** instead of Claude Dark. Blocks P10.
- **H5. The recalled metrics:** width 680, a 22 pt field, 15 pt titles, 44 pt rows. Accept them, or check them against Spotlight first. T2, T3, T5 and T9 depend on this. They are safe to do now and easy to retune.

### Not reported

Fixture content is not a defect: the coloured-square app icons, the `circle` symbol in the theme-set renders, "Sample Commands", "Second", and `/var/folders/…` paths. Where fixture content shows a real behaviour (a full app path, a bundle id shown to the user), the behaviour is reported.

---

## T — Themes (`app/Themes/*.json`)

| ID | Where (current) | What is wrong | Target | P |
|---|---|---|---|---|
| T1 | all six `window.paddingH/V` = 10 (Monocle 12) | Off the 8-pt grid; Monocle differs from the rest | `8` / `8` everywhere | P2 |
| T2 | all six `window.width` = 700 | Off grid. Spotlight is about 680 (recalled). | `680` | P3 |
| T3 | `search.fontSize`: System 26, Claude Dark and Light 28, Monocle 27, Claude Code 24 | Four different sizes for the same element. All are above the 22 pt (`.title1`) that DESIGN chooses; 22 is a recalled match for Spotlight, not a system limit. | `22` everywhere | P1 |
| T4 | `claude-dark.json` `search.font` "System Light" | A light weight at 28 pt looks thin and unlike any system field (`claude-dark-1-empty`) | "System" | P2 |
| T5 | `row.height` 48 / 50 / 52 | Tall, and different per theme | `44` everywhere (re-render to check R1) | P1 |
| T6 | `row.iconSize` 36 / 38 / 40 | Different per theme; large next to the text | `32` | P1 |
| T7 | `row.iconPadding` 10 / 11 | Off grid | `8` | P2 |
| T8 | `row.paddingH` 8 / 9 (Monocle 9) | Off grid | `8` | P2 |
| T9 | `row.title.size` 16 / 17 / 18 | Large for list titles (Finder and Spotlight lists use 13–15, recalled) | `15` | P1 |
| T10 | `row.subtitle.size` 11 (Claude Code) / 12 | Inconsistent | `12` | P3 |
| T11 | `row.shortcut.size` 12 / 13 / 14 | Inconsistent; hints compete with the titles | `12` (plus R4) | P2 |
| T12 | `monocle.json` `row.title.font` "System Rounded Medium" | Every title in Medium reads as bold (`monocle-2-results`) | "System Rounded" | P2 |
| T13 | `row.shortcut.color`: Claude Dark `#D97757FF`, Claude Light `#A8502EFF`, Monocle `#D6A85AFF` | A column of nine accent-coloured hints (`claude-dark-2-results`, `monocle-2-results`, `mixed-*`). The accent should mean "selected". | Claude Dark `#FAF9F566`, Claude Light `#1414135C`, Monocle `#F1ECDF5C`, Claude Code `#E8E6DC66` | P1 |
| T14 | `system-light.json` `row.subtitle.color` and `row.shortcut.color` `#000000A8`, `search.placeholder` `#000000A3`; `system-dark.json` `search.placeholder` `#FFFFFF99`; both `row.shortcut.color` `secondaryLabelColor` | Hex values where system colours exist: they will not adapt to glass or Increase Contrast. Hints should sit one level below subtitles. | `system:secondaryLabelColor` (subtitles), `system:tertiaryLabelColor` (hints), `system:placeholderTextColor` | P2 |
| T15 | `system-*.json`: `material` "popover", `window.background` `#…33` tint, `search.background` `#0000000F` / `#FFFFFF14`, `window.borderWidth` 1 | Popover vibrancy, plus a tint, plus a field box inside the panel: a grey slab inside a grey slab (`system-light-1-empty`) | `material: "glass"`, `window.background` and `search.background` `#00000000`, `window.borderWidth` 0. Needs H3 and P1. | P1 |
| T16 | `system-*.json` radii 18 / 8 / 8 | Concentric only by accident (18 − 10 = 8); breaks once T1 sets padding to 8 | `window.cornerRadius` 20, `search.cornerRadius` 12, `row.cornerRadius` 12 | P2 |
| T17 | `claude-dark.json`, `claude-light.json` radii 16 / 8 / 8 with padding 10 | 16 − 10 = 6 ≠ 8 | Concentric once T1 sets padding to 8; no radius change | P2 (via T1) |
| T18 | `monocle.json` radii 20 / 8 / 8 with padding 12 | With padding 8 the inner radius must be 12 | `search.cornerRadius` and `row.cornerRadius` 12 | P2 |
| T19 | `claude-code.json` 8 / 4 / 4, padding 10 | 8 − 10 < 0; the minimum-4 rule applies | Keep 8 / 4 / 4 with padding 8 | P3 |
| T20 | `claude-code.json` `window.borderWidth` 2; `search.text` `#D97757FF` | A 2 pt orange frame plus orange typed text (`claude-code-2-results`) is loud; the typed text is content | `borderWidth` 1; `search.text` `#E8E6DCFF` | P3 |
| T21 | `list.indicatorColor` in the accent (Claude Code `#D97757B3`, Monocle `#D6A85A8C`) | The accent is reserved for selection | `#FFFFFF40` | P3 |
| T22 | `search.paddingH` 8 / 12 / 14, `search.paddingV` 8 / 9, `search.spacing` 6 / 8 / 10 | Off grid and different per theme | `spacing` 8 everywhere. `paddingH` and `paddingV` stop mattering after P5, P6 and P11; set them to 12 and 8 meanwhile. | P2 |

## R — Rows (`ThemeStyle.swift`, `ResultListView.swift`, `IconCache.swift`, `LauncherController.swift`)

| ID | Where | What is wrong | Target | P |
|---|---|---|---|---|
| R1 | `ThemeStyle.swift` `RowLayout.init` block centring | The mechanism is fine. After T5 and T9 the block is about 18 + 1 + 15 = 34 pt in 44. | Re-render; confirm Georgia, Menlo and SF Rounded do not clip | P2 |
| R2 | `ThemeStyle.swift:136-138` hint width from the literal "⌘8" + `4`; `x = width − paddingH − 4 − hintWidth` | Magic numbers. The right inset becomes 12 or 13 depending on the theme. Breaks for "Tab ⇥" and "↩" (SPEC 16). | Fixed 12 pt trailing inset from the row edge; width = the widest hint in the update, with "Tab ⇥" as the reference | P2 |
| R3 | `ThemeStyle.swift:142` `hint.minX − 12 − textX` | Unnamed constant | `textToHintGap = 12` | P3 |
| R4 | Hint font is the proportional system font | "⌘1" is narrower than "⌘7", so the right-aligned column wobbles (`monocle-2-results`) | `NSFont.monospacedDigitSystemFont(ofSize:weight:)` when `row.shortcut.font` is "System" | P3 |
| R5 | `IconCache.swift:240` symbols at `pointSize = px × 0.55`, fit to 0.8 of the box | About 22 pt glyphs in a 40 pt box; line glyphs outweigh app icons and vary in size (`mixed-1`: lock, log out, hand; `mixed-2`: radio waves) | `pointSize = iconSize × 0.5` (16 at 32), `.regular`, scale `.medium`, centred; drop the 0.8 fit | P1 |
| R6 | `ResultListView.swift:124` template symbols filled with `style.title.color` | Symbols at full label strength dominate the row | `style.subtitle.color` unselected; `title.selectedColor` selected | P2 |
| R7 | `ThemeStyle.swift:158` `continuousRoundedPath` = `NSBezierPath(roundedRect:)` | Circular arcs, not continuous. The effect-view mask and the render clip disagree with the `.continuous` layer corners by about 1 px at R = 20. | A true continuous mask (render a `CALayer` with `cornerCurve = .continuous` into the mask image), or let glass own the corners (P1) | P2 |
| R8 | `ThemeStyle.swift:105` placeholder: 52 px of 64 px, radius 12, `CGPath(roundedRect:)` | Full icon size, so a pending icon looks like an app (`claude-dark-6-icons-pending`) | 28 pt continuous squircle, radius 6, `quaternaryLabelColor` | P3 |
| R9 | `ResultListView.swift` has no tracking area | No hover: the pointer over the rows does nothing until a click | `NSTrackingArea` (`.mouseMoved`, `.activeAlways`, `.inVisibleRect`); a real mouse move selects the row; scroll-induced moves are ignored | P2 |
| R10 | `LauncherController.swift:338-342` "No Results" drawn as a row with a `magnifyingglass` icon | Looks like a pickable result (`mixed-19-no-results`) | Title only, 13 pt `secondaryLabel`, centred horizontally, no icon (a `RowModel` flag that `RowLayer.draw` honours) | P2 |
| R11 | `LauncherController.swift:539`: `unnamedKinds` get the bare title "Actions" (web search `mixed-28`, clipboard `mixed-32`) | Every other list says what it acts on ("Actions for Slack"). The code comment rejects "Actions for Search Wikipedia for “cats”", rightly. | Use the query or kind instead: "Actions for “cats”", "Actions for Clipboard Item" | P3 |

## P — Panel, material, motion, theme defaults

| ID | Where | What is wrong | Target | P |
|---|---|---|---|---|
| P1 | `LauncherContentView.swift:144-153` glass branch `addSubview(g, positioned: .below, relativeTo: chrome)`; `chrome.tint` painted at line 158 | `NSGlassEffectView.h` guarantees placement only for `contentView`; sibling z-order is not guaranteed. An opaque tint over the glass hides it. | `glass.contentView =` a container of chrome, field and list; `tintColor = nil`; no `chrome.tint` fill or border for `.glass`. Needs H3. | P1 |
| P2 | — | Merged into T15 + P1: `ThemeStyle` already parses "glass", so no code change is needed there | — | — |
| P3 | `chrome.searchBox` always drawn | In glass the field should be the glass itself | Hide `searchBox` when the `search.background` alpha is 0 | P2 |
| P4 | No separator between the field and the rows | With no field box (glass, Claude Code) the field and the first row run together (`claude-code-2-results`) | 1 px `separatorColor`, inset 8 at each end, centred in the 8 pt gap, only while rows show | P2 |
| P5 | No leading glyph in the field (all `*-1-empty`) | Apple search fields have one; it is also the slot for the token and the assistant icon (SPEC 15/16) | `magnifyingglass` 17 pt `secondaryLabelColor`, centred at x = 32 | P2 |
| P6 | Field text at x = `window.paddingH + search.paddingH`: 22 (System, Claude), 26 (Monocle), 18 (Claude Code). Row titles at x = `paddingH + row.paddingH + iconSize + iconPadding`: 66, 68, 68, 64. | Two left edges about 44 pt apart (`system-light-2-results`) | Both at x = 56 (needs P5 and T6–T8) | P2 |
| P7 | `PanelController.swift:56` `animationBehavior = .none`; all layer `actions` nulled; `resize(height:)` unanimated | Hide and mode changes are hard cuts | Per DESIGN 7: show instant; hide 120 ms fade with a logical "hidden" flag, so `toggle` during the fade re-shows; animate height 160 ms only for changes not caused by typing | P2 |
| P8 | `positionPanel` top at 16 % of the visible frame | Not judged; close to Spotlight (recalled) | — | — |
| P9 | `Theme.swift:84-96` `Theme.fallback` holds the old Claude Dark values (700, padding 10, "System Light" 28, row 52, icon 40, title 18, accent hints) | It supplies every missing key, so a JSON-only fix leaves stale defaults for any theme file that omits a key | Mirror the new Claude Dark JSON after T1–T13 | P2 |
| P10 | `ThemeStore.swift:102` `defaultTheme` = "Claude Dark" | Ignores system appearance and accent (SPEC 14) | "System" (`ThemeStore.automaticName`). Needs H4. | P2 |
| P11 | `LauncherContentView.swift` `searchHeight = fieldHeight + 2 × search.paddingV` | The field height varies with font and theme | Fixed 48; centre the field's text vertically in it | P2 |
| P12 | `StatusMenu.swift` order: Show Launcher, Theme ›, Settings…, File Search Settings…, Rescan Apps and Files, module commands, About Monocle, Quit Monocle | Apple's status menus put About first and Quit last, with Settings… after About. "File Search Settings…" becomes a sidebar page (needs H1). | About Monocle, separator, Show Launcher, separator, module switches, separator, Settings… (⌘,), Rescan Apps and Files, separator, Quit Monocle (⌘Q). Theme moves into Settings › Appearance; keep the submenu only if wanted. | P3 |
| P13 | `status-glyph` (07:57): a ring with a three-dot chain, 18 pt template | Reads as a magnifier with a trail. Too close to Spotlight's magnifier in the same menu bar. | The SPEC 17 identity task: a human chooses; the glyph should share the app icon's silhouette | P3 (N) |

## C — Module copy and symbols (strings and `.symbol(...)` only)

| ID | Where | What is wrong | Target | P |
|---|---|---|---|---|
| C1 | `MonocleApps/AppsProvider.swift:124-126` `makeItem` subtitle = the full app path | Every app row shows "/Applications/…/Safari.app" (all `*-2-results`, `mixed-1`, `mixed-35`). Spotlight shows no path for apps, and the path repeats the title. | Empty for `/Applications`, `/System/Applications` and `~/Applications` (and their subfolders). Otherwise the parent folder with `~`, no `.app` name. | P1 |
| C2 | `MonocleSystemCommands/SystemCommandsService.swift`: "Locks the screen; apps keep running", "Turns the displays off; the Mac stays awake", "Shows or hides hidden files; Finder relaunches" | Semicolons; the first half repeats the title. ("(asks first)" is already gone at 07:57.) | "Apps keep running", "The Mac stays awake", "Finder relaunches to apply it" | P3 |
| C3 | `MonocleRunningApps/RunningAppsActions.swift`: "Quits Slack; it can ask about unsaved changes first", "Ends Slack at once; unsaved changes are lost" (`mixed-14`) | Semicolons, long | "Slack may ask to save changes", "Unsaved changes are lost" | P3 |
| C4 | `MonocleClipboard/ClipboardActions.swift`: "Copies to the clipboard; press ⌘V to paste" (`mixed-32`) | Semicolon | "Ready to paste with ⌘V" | P3 |
| C5 | `MonocleAI/AIProvider.swift` ask subtitles: two sentences with full stops (`mixed-7-ask`, `mixed-34-question`) | The only subtitles that are full sentences; they nearly fill the row | "Opens Claude with your text filled in" / "Copies your text and opens Gemini" | P2 |
| C6 | `MonocleWebSearch` subtitles "www.google.com", "en.wikipedia.org" | Noise | Host without "www." | P3 |
| C7 | `MonocleWebSearch/WebSearchActions.swift:35` "Open in Browser" | Apple names the app | "Open in Safari" (the default browser's name) | P3 |
| C8 | Moved to R11 (the string is in `LauncherController.swift`) | — | — | — |
| C9 | "Open With…" symbol comes from ActionsKit (`mixed-25`) | Reads as Share | `app.badge.checkmark` (override in `MonocleActions/ContextualActions.swift` `symbolName(for:)`) | P3 |
| C10 | `mixed-1`: two rows titled "Lock Screen" (the command and the Settings pane) | Same title | Pane rows titled "Lock Screen Settings" (recalled: Spotlight lists panes this way) | P3 |
| C11 | Skin-tone placeholder "Skin Tone for Thumbs up" (`mixed-16`) | Mixed case | "Skin Tone for “thumbs up”" | P3 |
| C12 | Clipboard subtitle "Text · Just now · Fixture Browser" (`mixed-31`) | "Text" repeats the icon | "Just now · Safari" | P3 |
| C13 | Copy Link: `MonocleSettingsPanes/SettingsPanesProvider.swift:305` and the WebSearch Copy Link both use `doc.on.doc` (`mixed-28`); `mixed-17` showed `link` | Inconsistent; it is a link, not a document | `link` in both | P3 |
| C14 | `MonocleClipboard/ClipboardText.swift:39` `doc.on.doc.fill` for copied files | The only filled glyph in the rows | `doc` | P3 |
| C15 | `MonocleLearning/LearningSettings.swift:133` sidebar symbol `brain` | Reads as "AI"; DESIGN 6.3 maps Learning to `sparkles` | `sparkles` (applies when S5 lands) | P3 |

## S — Settings structure (needs H1 and H2)

| ID | Where | What is wrong | Target | P |
|---|---|---|---|---|
| S1 | `SettingsWindow.swift:70` `tabStyle = .toolbar` (General, Index, Features, About), with `CommandsPane.swift` nesting a 200 pt sidebar inside Features (`settings-commands`, `settings-module-*`) | Two navigation systems in one window; no first-party app does this. About 15 pages are beyond what toolbar tabs carry. | A sidebar window: `NSSplitViewController`, sidebar item, the pages in DESIGN 6.3. **Subsumes S2–S5 and Q13.** | P1 |
| S2 | `Form.swift:108` appends ":" to labels, right-aligned in a 150 pt column; controls on the right | The pre-macOS 13 Preferences layout | Grouped form (DESIGN 6.4) | P1 |
| S3 | `SettingsWindow.swift:109,266` animated window height per tab | System Settings keeps a fixed size and scrolls | 715 × 560, height resizable, minimum 480 | P2 |
| S4 | `CommandsPane.swift:79` in-page title, 15 pt bold | System Settings puts the page name in the toolbar title | Window title = page name; no in-page heading | P2 |
| S5 | `SimpleListView(isSidebar: true)`: grey outline symbols, grey selection, no sidebar material (`settings-module-actions`). In dark, Emoji renders filled (`settings-module-systemcommands-dark`, both sets). | Not a source list; mixed glyph styles | Source-list outline view; 20 pt coloured tiles with white symbols; system selection | P1 |
| S6 | Checkbox-only fields leave the 150 / 120 pt label column blank (`settings-module-systemcommands`, `-calc`) | The left half is empty; checkboxes float | Grouped rows: label left, switch right (needs S2) | P2 |
| S7 | On/off settings are checkboxes ("Show calculations in results", "Keep a history of what you copy") | System Settings uses switches for on/off settings | `NSSwitch` `.mini`, trailing (needs S2) | P2 |
| S8 | About as a tab, with the grey `magnifyingglass.circle.fill` placeholder (`CommandsPane.swift:151`, `settings-about`) | About belongs in the standard About panel | `presenter.showAbout` → `NSApp.orderFrontStandardAboutPanel(options:)` with credits = the tagline; remove the tab | P2 |

## Q — Settings pages (after S)

| ID | Where | What is wrong | Target | P |
|---|---|---|---|---|
| Q1 | `GeneralPane.swift:28,77-84`: theme pop-up plus a 300 × 100 preview (`settings-general`) | The preview text is about 6 pt; a pop-up hides the choices | Thumbnail grid on an Appearance page, with Visible rows (DESIGN 6.4) | P2 |
| Q2 | `GeneralPane.swift:40,109` "Startup:" + "Launch Monocle at login" | Apple's term is "Open at Login" | Row "Open at login" with a switch | P3 |
| Q3 | Hotkey help "Click the shortcut, then press the keys you want. Escape keeps the current one." | Long for a footnote | "Click to record a new shortcut." | P3 |
| Q4 | `IndexPane.swift` page about 620 pt with a 4-line permission paragraph in every state (`settings-index*`) | Prose instead of a form | A Folders section (table and status line), a footnote of at most two lines, a `?` help popover for the permission text, and "Open Privacy & Security…" | P2 |
| Q5 | `IndexPane.swift:114` badge "Problem" (`settings-index-problem`) | Vague; the detail already says "Folder not found" | Drop the badge; `exclamationmark.triangle.fill` in `systemYellow` before the detail | P3 |
| Q6 | `IndexPane.swift`, `Applications.swift`, `ModuleFields.swift`: `+`/`−` segmented control 16 pt below its list (`settings-index`, `settings-module-runningapps`); Web Searches uses a lone square-bezel "+" and per-row `minus.circle` (`settings-module-websearch-whole`) | Three add/remove patterns, none attached to its table | One gradient `+ −` bar attached to the bottom edge of the table | P2 |
| Q7 | `Applications.swift`: a missing app shows its bundle id ("com.fixture.gone") with a dashed placeholder (`settings-module-runningapps`). **Partly fixed at 07:57:** installed apps and the Clipboard list now show names. | Bundle ids are never shown in Apple UI | Show the saved display name; when there is none, the last path component; `tertiaryLabel` + "Not installed" (already there) | P3 |
| Q8 | Clipboard page. **Mostly fixed at 07:57:** prose cut to one footnote, the storage path gone. Remaining: a "Status:" value row and stepper footnotes. | — | Fold "Recording · 3 items" into the switch's footnote | P3 |
| Q9 | Learning page: each pick is a form row labelled "ch → Google Chrome:" with "Forget" (`settings-module-learning-with-picks`) | The label wraps; it does not scale | A table (Typed, Result, Picks, Last used) with `−`; "Forget Everything…" under it | P2 |
| Q10 | Web Searches: a grid of editable text fields with middle-truncated URLs (`settings-module-websearch*`) | SPEC 16 asks for a table (enabled, tile, name, keyword, URL) plus an Add/Edit sheet with a URL preview | `NSTableView` + sheet | P1 |
| Q11 | Web Searches "Fallback searches": a comma-separated text field | Error-prone | A pop-up for the fallback engine (default Google), or a "Fallback" checkbox column in Q10's table | P2 |
| Q12 | Open in Terminal page. **Fixed at 07:57:** the checkbox is replaced by the app icon and name, with "Choose…". | — | Optional: a pop-up of installed terminals plus "Other…" | P3 |
| Q13 | Feature pages open with typing instructions as form values ("Type : or “emoji” and a space…", `settings-module-emoji`) | Instructions shown as values | A footnote under the main switch (subsumed by S2) | P3 |
| Q14 | Menu Bar page. **Fixed at 07:57** (removed). | — | — | — |
| Q15 | `HotkeyRecorder.swift` recording error over two lines in red (`settings-general-names-only-recording`) | Long | "Add ⌘, ⌥ or ⌃ to the shortcut." | P3 |
| Q16 | `HotkeyRecorder.swift:82,90` recorder 150 × 24, centred text, no clear button | DESIGN 6.4 recorder | About 120 pt wide, trailing in its row, chord shown as "⌥ Space", an `xmark.circle.fill` clear button | P3 |

## I — First run and identity

| ID | Where | What is wrong | Target | P |
|---|---|---|---|---|
| I1 | No app icon (About falls back to `magnifyingglass.circle.fill`) | SPEC 17: an Icon Composer icon | Needs a human for design approval | P1 |
| I2 | `Welcome.swift`: two steps inside the Settings window using the Settings form; "Step 1 of 2" text (`settings-welcome-*`) | SPEC 17 asks for three steps (shortcut, folders, theme); there is no welcome header | Its own 520 pt window, icon and title header, three steps, page dots (DESIGN 6.5) | P2 |
| I3 | Welcome step 1 is the whole General page (Visible rows, Launch at login) | First run should ask only what is needed | Step 1: the shortcut only. Theme becomes step 3. | P2 |

## N — Specified, not built (no render exists)

- **N1** (SPEC 16) Engine rows and fallback rows with the "Tab ⇥" hint, and monogram tiles. Today they show a plain `magnifyingglass` (`mixed-27`, `mixed-29`). Needs R2.
- **N2** (SPEC 16) The field token, the engine-colour border and caret, the "Search eBay" placeholder, recent-search rows, and the submit row's Search with… / Copy Link. Needs P5 and P11.
- **N3** (SPEC 15) Ask mode: multi-line field, assistant icon, accent stroke, chips, hint line.
- **N4** (SPEC 16) The Keywords table with inline clash warnings (a page under H1).
- **N5** (SPEC 17) The token and ask-mode transitions (DESIGN 7). P7 covers hide and height.

## What the renders cannot show (a human must check on screen)

- **Glass and vibrancy:**
  - The renders paint the theme's nominal backdrop colour instead of the blur.
  - Contrast of the System themes over busy wallpapers.
  - Whether P1 makes glass appear at all.
- **The window shadow,** and the panel's edge on light and dark desktops.
- **The caret and the text-selection colour:** the field editor has no window off screen.
- **Real app and file icons:** the fixtures are coloured squares.
- **Hover, scrolling feel, and every animation.**
- **The Settings window frame:** title bar, toolbar, window title, and the selection colour when the window is key. Every Settings render is content only.
- **NSAlert confirmations** (Restart, Empty Trash).
- **The status menu as drawn** (P12 is from code).
- **Anything at 1×:** every render is 2×.
- **Every metric marked "recalled"** in DESIGN.md: compare it side by side with Spotlight and System Settings once (H5).
