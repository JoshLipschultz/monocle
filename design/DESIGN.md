# Monocle design language (wave 4)

The visual rules Monocle follows so it reads as software Apple could have shipped on macOS 27. Every number here is either:

- **measured**: read from this SDK on this Mac (Xcode 27.1 SDK, macOS 27.2.1), by a windowless script; or
- **recalled**: Spotlight, System Settings and other first-party metrics from memory. These were not measured; check them against the real apps (SPEC 17 says a human does that check).

Where a value is a **theme token** (a key in `app/Themes/*.json`), the key path is given. Anything not marked as a token is **fixed**: every theme uses it, and themes may not override it.

Anything marked **not built** describes a state SPEC 15, 16 or 17 asks for that no render shows yet.

---

## 0. Reference measurements (this SDK)

| Thing | Value |
|---|---|
| `NSFont.TextStyle.largeTitle` | 26 pt Regular |
| `.title1` | 22 pt Regular |
| `.title2` | 17 pt Regular |
| `.title3` | 15 pt Regular |
| `.headline` | 13 pt Bold |
| `.body` | 13 pt Regular |
| `.callout` | 12 pt Regular |
| `.subheadline` | 11 pt Regular |
| `.footnote`, `.caption1` | 10 pt Regular |
| `.caption2` | 10 pt Medium |
| `NSFont.systemFontSize` / `smallSystemFontSize` | 13 / 11 |
| Push button height by `controlSize` | mini 16, small 20, regular 24, large 28, extraLarge 36 |
| Pop-up button height | same as push buttons |
| Concentric corners API | `NSView.cornerConfiguration`, `NSViewCornerRadius.containerConcentric` (macOS **27** only; the package targets macOS 26, so it needs `if #available(macOS 27, *)`) |
| Glass | `NSGlassEffectView` (26+): `contentView`, `cornerRadius`, `tintColor`, `style` (.regular/.clear), `effectIsInteractive` (27). The header says only `contentView` is guaranteed to sit inside the glass. |
| SF Symbols | Every symbol named in this document exists in this SDK except `tab.forward`. |

---

## 1. Spacing grid

- **Base unit 4 pt; every layout value is a multiple of 8 where possible, and of 4 otherwise.** No 9, 10, 11 or 14 pt paddings.
- One **inset** drives the panel: `I = 8 pt`, the gap from the panel edge to anything inside it (field box, row selection).
- Text never sits closer than 12 pt to the edge of a filled shape. That covers the field, the row selection and the token.

---

## 2. The launcher panel

### 2.1 Geometry (fixed unless marked as a token)

| Element | Value | Notes |
|---|---|---|
| Panel width | **680 pt** (token `window.width`, every shipped theme uses 680) | Recalled: Spotlight on 26/27 is about this width. 700 is not wrong; 680 keeps the 8-grid. |
| Panel outer radius `R` | token `window.cornerRadius`; System themes **20**, Claude Dark/Light **16**, Monocle **20**, Claude Code **8** | Continuous corners everywhere (`cornerCurve = .continuous`). |
| Panel padding | **8** on all four sides (`window.paddingH = window.paddingV = 8` in every theme) | |
| Field box | Inset 8 from the panel's top, left and right. Height **48**, fixed. | The text is centred vertically in it. Today the height is derived from the font's line height + 2 × `search.paddingV`, so it varies by theme. `search.paddingH`, `paddingV` and `spacing` stop being tokens. |
| Field box radius | **`R − 8`, never below 4** (System 12, Claude 8, Monocle 12, Claude Code 4) | This is the concentric rule. |
| Field leading glyph | `magnifyingglass`, 17 pt Regular, `secondaryLabelColor`, centred on x = 32 (the row-icon centre line) | The engine token and the assistant icon take this slot later. |
| Field text | Starts at **x = 56** from the panel's left edge, the same leading edge as the row titles (2.3). | One shared edge for the field text and the row titles is what makes the panel look aligned. |
| Field → list gap | **8**. In glass themes, a 1 px `separatorColor` hairline runs inset 8 at each end, centred in that gap. | Only shown while there are rows. |
| Rows | Inset 8 from the panel's left and right edges. The last row ends 8 above the panel's bottom edge. | |
| Visible rows | Settings value (default 9). Panel height = 8 + 48 + 8 + n·44 + 8. | |
| Scroll indicator | 3 pt wide, capsule, `tertiaryLabelColor`, centred in the right-hand 8 pt gutter, outside the selection fill | Already correct in behaviour. |

### 2.2 Type scale (launcher)

All weights are SF Pro (the system font) unless a theme sets its brand face. Tracking is the system default: **never set a kern value**, because SF applies optical tracking per size on its own.

| Element | Font | Size | Weight | Colour (System themes) |
|---|---|---|---|---|
| Field text | System | **22** (`.title1`) | Regular | `labelColor` |
| Field placeholder | same as field | 22 | Regular | `placeholderTextColor` |
| Row title | System | **15** (`.title3`) | Regular | `labelColor` |
| Row title, selected | System | 15 | Regular (no weight change on selection) | `alternateSelectedControlTextColor` |
| Row subtitle | System | **12** (`.callout`) | Regular | `secondaryLabelColor` |
| Row hint (⌘1…⌘9, Tab, ↩) | `monospacedDigitSystemFont` | **12** | Regular | `tertiaryLabelColor`; selected row: `alternateSelectedControlTextColor` at 75 % |
| Empty or error line ("No Results") | System | 13 | Regular | `secondaryLabelColor`, centred in a 44 pt row, no icon |
| Token label | System | 13 | Medium | `labelColor` |

Brand themes may swap the **face** (Claude Light's Georgia in the field, Claude Code's Menlo, Monocle's SF Rounded). They keep the **sizes** above, and they keep the row title at Regular weight, not Medium. Light and dark appearances use identical sizes and weights; only the colours change.

### 2.3 Row anatomy (one row, 44 pt tall)

```
|8|  [icon 32]  |8|  Title 15 ……………………………………  |12| ⌘1 |12|
     x=16..48        x=56                               hint right edge = row width − 12
                     Subtitle 12 (middle-truncated)
```

- **Height 44.** The title is 15 pt (about 18 pt line) and the subtitle 12 pt (about 15 pt line), with 1 pt between them. The 34 pt block is centred, leaving about 5 pt above and below.
- **Icon:** 32 × 32 at x = 8 inside the row (16 from the panel edge), centred vertically.
  - App and file icons draw at 32 pt from the 64 px representation.
  - **SF Symbols** are drawn at point size **16** (half the icon box), weight Regular, scale Medium, centred in the box.
    - Colour: `secondaryLabelColor` unselected, `alternateSelectedControlTextColor` selected.
    - Symbols are never tinted with the title colour: at title strength a line glyph outweighs a 32 pt app icon.
  - **Emoji and characters** are drawn at 26 pt, centred.
  - **Placeholder** (icon not yet loaded) is a 28 pt continuous squircle in `quaternaryLabelColor` (radius 6, about 0.225 × size).
- **Title** starts at x = 48 + 8 = 56 (row-local 48). It ends 12 before the hint column and truncates at the end.
- **Subtitle** sits under the title and truncates in the middle (paths keep both ends).
  - A row with no subtitle centres its title. That is already built and correct.
- **Hint column:** right edge 12 pt inside the row. Its width is measured from the widest hint actually shown ("⌘9", "Tab ⇥"), not a fixed "⌘8".
- **What goes in the subtitle:**
  - **Apps** in `/Applications`, `/System/Applications` or `~/Applications`: nothing (single-line row, as in Spotlight). An app elsewhere shows its parent folder.
  - **Files:** the parent folder with `~` for home (`~/Projects/Garden Shed`), never the file's own name again.
  - **Settings panes:** `System Settings › Section` (the U+203A chevron, which the renders already use).
  - **Commands:** one short clause saying what happens, sentence case, no full stop, no semicolon (section 9).
  - **Web searches:** the bare host (`google.com`, not `www.google.com`).

### 2.4 Selection and hover

- **Selection fill:** the row's own layer background, radius **`R − 8`** (the same as the field box), continuous corners, full row width inside the 8 pt panel inset.
  - System themes: `selectedContentBackgroundColor`, which follows the user's accent colour.
  - Brand themes: their brand colour at 100 %.
- Text and symbols on the fill switch to `alternateSelectedControlTextColor` (System) or the theme's `selectedColor`.
- **The selection moves instantly.** No slide or fade (Apple lists never animate it).
- **Hover:** moving the pointer over a row **moves the selection to it**, as Spotlight does (recalled). There is no separate hover tint.
  - A scroll or a keyboard move does not count as hover: only a real `mouseMoved` does.
  - A click acts on mouse-up over the same row (already built).
- **The accent is used for exactly four things:** the selection fill, the caret, the text-selection highlight, and the token or ask-mode border. It is **not** used for hint text, subtitles or the scroll indicator.

### 2.5 Corner radii (concentric rules)

| Shape | Radius |
|---|---|
| Panel | `R` (theme token; 20 for System, which is recalled as close to the macOS 26/27 Spotlight bar) |
| Field box, row selection | `R − 8` (min 4) |
| Token capsule (in field) | height / 2 (capsule, 14 for a 28 pt token) |
| Engine tile in the token | 5 (20 pt tile) |
| Engine tile in a row | 7 (32 pt tile, about 0.225 × size, which is the app-icon squircle ratio) |
| Icon placeholder | 6 (28 pt) |
| Attachment chip (ask mode) | capsule |
| Settings grouped section | 10 (recalled, System Settings) |
| Theme thumbnail in Settings | 8 |

- Implement with `cornerCurve = .continuous` on layers.
- Where a path is needed (masks, the off-screen render clip), the path must be continuous too. `NSBezierPath(roundedRect:)` is circular-arc, so its edge disagrees with the layer's by up to a pixel at R = 20.
- On macOS 27 the Settings window may use `cornerConfiguration` with `.containerConcentric` for nested boxes. The launcher keeps explicit numbers, because it lays out its own layers.

### 2.6 Materials: glass versus solid

**This is a recommendation, not a decision.** SPEC 9 marks the material "DECIDE", so it is the human's call (H3 in AUDIT). Before glass ships, the show latency under glass must be measured against SPEC 3 row 1.

- **Recommended: System Light, System Dark and the automatic "System" theme use Liquid Glass.**
  - Build: `NSGlassEffectView`, `style = .regular`, `tintColor = nil`, `cornerRadius = R`.
  - **The panel's content view is set as the glass view's `contentView`**, not added as a sibling: the header only guarantees placement for `contentView`.
  - No opaque tint layer over the glass, and no field-box fill: the field area is the glass itself.
  - Text uses the system label colours, which adapt to the glass.
  - Spotlight on 26/27 is glass (recalled).
- **Default theme (recommendation, human decision H4):** "System", the automatic theme. It follows the system appearance and the accent colour (SPEC 14). Today's default is Claude Dark (`ThemeStore.swift:102`, `Theme.swift` `fallback`), which does neither.
- **Brand themes (Claude Dark, Claude Light, Claude Code, Monocle) stay solid.**
  - Opaque window background from the theme, 1 px border (`window.borderWidth = 1`) in the theme's border colour.
  - Their character is their palette, and glass would wash it out.
- **Never use** `.popover`, `.menu` or `.hudWindow` vibrancy for the panel any more. The popover material plus a 20 % tint (the current System themes) reads as a 2015 HUD.
- **The shadow is the system window shadow.** Never draw one.

### 2.7 Colour tokens per theme

Token names are the JSON keys. "→" marks a change from the current file. Keys that are not listed stay as they are.

**System Light / System Dark** (`material: "glass"`):

| Key | Value |
|---|---|
| `window.background` | `#00000000` (→ from `#F6F6F633` / `#1C1C1E33`) |
| `window.borderColor` | `system:separatorColor` (glass draws its own edge; keep width 0 → from 1) |
| `search.background` | `#00000000` (→ from `#0000000F` / `#FFFFFF14`) |
| `search.text` | `system:labelColor` |
| `search.placeholder` | `system:placeholderTextColor` (→ from hex) |
| `search.caret` | `system:controlAccentColor` |
| `row.selectedBackground` | `system:selectedContentBackgroundColor` |
| `row.title.color` | `system:labelColor` |
| `row.subtitle.color` | `system:secondaryLabelColor` (→ System Light from `#000000A8`) |
| `row.shortcut.color` | `system:tertiaryLabelColor` (→ from `secondaryLabelColor` / `#000000A8`) |
| `row.*.selectedColor` | `system:alternateSelectedControlTextColor` |
| `list.indicatorColor` | `system:tertiaryLabelColor` |

**Claude Dark:** background `#262624`, border `#FAF9F514`, field `#30302E`, text `#FAF9F5`, subtitle `#B0AEA5`, selection `#D97757` with `#141413` text, caret `#D97757`. Changes:

- `row.shortcut.color` `#D97757FF` → `#FAF9F566`.
- `search.font` "System Light" → "System".

**Claude Light:** background `#FAF9F5`, field `#F0EEE6`, selection `#D97757` with `#141413` text, caret `#A8502E`. Changes:

- `row.shortcut.color` `#A8502EFF` → `#1414135C`.
- Georgia in the field is allowed as brand character, at 22 pt.

**Claude Code:** keep its terminal character (Menlo, `#141413`, orange). Changes:

- `window.borderWidth` 2 → 1.
- `search.text` `#D97757` → `#E8E6DC`. The typed text is content; orange stays for the caret and selection.
- `row.shortcut.color` → `#E8E6DC66`.

**Monocle:** background `#12151A`, field `#1B2028`, selection `#D6A85A` with `#12151A` text. Changes:

- `row.title.font` "System Rounded Medium" → "System Rounded".
- `row.shortcut.color` `#D6A85A` → `#F1ECDF5C`.

**Contrast floor:** body text 4.5 : 1 and hints 3 : 1 against the resolved background. The theme loader already computes this, so keep that check.

---

## 3. SF Symbol rules

- **One rendering mode:** monochrome, Regular weight, Medium scale, at 16 pt in a 32 pt box (launcher rows), 13 pt in toolbars and forms, 17 pt for the field glyph. Never Bold, never filled, except where the filled form *is* the meaning (`pin.fill` for "pinned").
- **Outline by default.** A sidebar or list must not mix outline and filled glyphs.
- **Symbol per meaning, one meaning per symbol.** Settled mapping (every name verified to exist in this SDK):

| Meaning | Symbol |
|---|---|
| Open (app, file, pane) | `arrow.up.forward.app` |
| Show in Finder | `folder` |
| Copy, Copy Path, Copy Text, Copy Emoji | `doc.on.doc` |
| Copy Link | `link` |
| Copied file (clipboard row) | `doc` (not `doc.on.doc.fill`) |
| Insert result into the field | `text.cursor` |
| Copy number | `number` |
| Skin tone | `hand.raised` |
| Search With… | `text.magnifyingglass` |
| Copy Name | `textformat` |
| Quick Look | `eye` |
| Hide / Hide Others | `eye.slash` |
| Quit | `xmark.circle` |
| Force Quit | `xmark.octagon` |
| Switch To | `macwindow.on.rectangle` |
| Browse Into | `arrow.right.circle` |
| Open With… | `app.badge.checkmark` (not `square.and.arrow.up`, which means Share) |
| Open in Terminal | `terminal` |
| Delete / Clear / Empty Trash | `trash` |
| Pin | `pin` |
| Forget Learned Pick | `arrow.uturn.backward` |
| Restart | `restart` |
| Sleep | `moon` |
| Lock Screen | `lock` |
| Mute / Unmute | `speaker.slash` / `speaker.wave.2` |
| Dark Mode | `circle.lefthalf.filled` |
| Eject | `eject` |
| Calculator result | `equal.square` |
| Currency result | `dollarsign.circle` |
| Web search (until tiles exist) | `magnifyingglass` |
| Web address | `globe` |
| Clipboard text | `doc.plaintext` |
| No Results | none (text only, section 2.2) |

- **Settings sidebar icons** follow System Settings: a white symbol on a **20 pt continuous rounded-square tile** (radius 5) in a system colour (colours listed in section 6.3). They are not grey outline symbols.

---

## 4. Search-engine mode (SPEC 16) — not built

**Engine row** (the engine itself as a result):

- Tile 32 pt.
- Title "eBay", subtitle "Search eBay".
- Hint "Tab ⇥" in the hint column, replacing ⌘n on that row.

**Fallback row:** "Search Google for “…”", with the same Tab hint.

**Tile:**

- A continuous squircle (radius 7 at 32 pt, 5 at 20 pt) filled with the engine's colour.
- A one- or two-letter monogram in white, SF Pro Rounded Semibold, at 0.45 × the tile size.
- Generated locally and cached by engine id.

**Token in the field** (after keyword + space, or Tab):

- **Position:** replaces the magnifying-glass glyph. Starts at x = 16 from the panel edge, vertically centred in the 48 pt field.
- **Anatomy:** a capsule 28 pt tall, made of:
  - 4 pt left padding;
  - a 20 pt tile;
  - 6 pt gap;
  - the name in 13 pt Medium;
  - a 4 pt gap and "›" in `secondaryLabelColor`;
  - 10 pt right padding.
- **Fill:** the engine colour at 16 % (light appearance) or 28 % (dark). No border on the capsule itself.
- The query text starts 8 pt after the token. The placeholder becomes "Search eBay".
- **Field border:** 1.5 pt inside stroke on the field box in the engine colour at 60 %. Caret in the engine colour. In glass themes the stroke goes on the panel edge instead, because there is no field box.

**Rows in the mode:**

- First row "Search eBay for “lego”" with hint "↩".
- Then recent searches: `clock.arrow.circlepath`, title = the query, subtitle "Recent search".

**Leaving:** Backspace in an empty query removes the token (180 ms, section 7).

---

## 5. Ask mode (SPEC 15) — not built

**Field:**

- Multi-line, 17 pt (`.title2`), grows from 1 to 4 lines (line height 22). The panel grows with it.
- The assistant's own app icon, 24 pt, takes the leading glyph slot.

**Accent:**

- Claude `#D97757`.
- Gemini: blue-violet `#6F6AF8`. That value is a placeholder until it is checked against Gemini's own colour.
- Applied as a 1.5 pt field or panel stroke, caret and selection.
- Switching assistant cross-fades the accent over 200 ms.

**Below the field:**

- **Hint line:** 12 pt, `secondaryLabelColor`, x = 56. It says what Return does: "Return opens Claude with this prompt filled in".
- **Attachment chips** below that:
  - capsule 24 pt, `quaternaryLabelColor` fill;
  - 16 pt file icon, 12 pt name;
  - 6 pt between chips.
- **Recent prompts** while the field is empty: ordinary rows with `clock.arrow.circlepath`.

---

## 6. Settings window

### 6.1 Structure: decision

- **One Settings window in the System Settings style:** a **sidebar** on the left and a **grouped form** on the right.
- This replaces the current four toolbar tabs, one of which nests its own sidebar.
- **Reason:** Monocle has about 15 pages (General, Appearance, the index, web searches, keywords, and about ten features). HIG keeps toolbar tabs for a handful of panes. A sidebar inside one toolbar tab is a pattern no first-party app uses.
- **Conflicts for the human to settle:**
  - SPEC 14 says "toolbar tabs"; SPEC 17 says "sidebar or toolbar per pane count". This chooses the sidebar.
  - SPEC 16 asks for a separate "Index & Keywords" window (⌥⌘I). This folds it into Settings as three sidebar pages (Files & Folders, Web Searches, Keywords). ⌥⌘I and "Manage Index…" open Settings at Files & Folders.

### 6.2 Window

- **Style:** titled, closable, miniaturizable; `fullSizeContentView`; transparent title bar.
- **Layout:** `NSSplitViewController`:
  - a sidebar item (`NSSplitViewItem(sidebarWithViewController:)`, which gives the sidebar material for free);
  - a content item.
- **Size:** 715 × 560 pt (recalled: System Settings' width). Fixed width; the height can be resized by the user, with a minimum of 480. **The window does not resize per page**: the page scrolls.
- **Title:** the toolbar title shows the selected page's name ("Clipboard History"), as System Settings does. There is no bold 15 pt heading inside the page.
- **About** is not a page. "About Monocle" in the status menu opens the standard About panel (`orderFrontStandardAboutPanel`) with the app icon, version and the one-line tagline as credits.

### 6.3 Sidebar

- **Control:** source-list `NSOutlineView` (or `NSTableView` with `.sourceList` style).
- **Rows:** 28 pt (recalled); 20 pt icon tile, 6 pt gap, 13 pt Regular label.
- **Selection:** system source-list selection (accent-tinted when the window is key).
- **Sections and tile colours:**
  - *(no header)* General `gearshape` (gray), Appearance `paintbrush` (blue).
  - **Search:** Files & Folders `folder` (blue), Web Searches `magnifyingglass` (indigo), Keywords `textformat` (gray), Learning `sparkles` (purple).
  - **Features:** Calculator `equal.square` (orange), Currency `dollarsign.circle` (green), Emoji `face.smiling` (yellow), Clipboard History `list.clipboard` (teal), Running Apps `square.stack.3d.up` (blue), System Commands `power` (red), System Settings Panes `gearshape` (gray), Assistants `bubble.left.and.text.bubble.right` (orange), Open in Terminal `terminal` (gray).
- The current "Menu Bar" page goes away: each switch lives on its own feature's page, and the status menu mirrors it.

### 6.4 Grouped form

- **Route (decide):** host each page as SwiftUI `Form { Section { … } }.formStyle(.grouped)` in an `NSHostingController`. That is the only route that is exactly System Settings, and Settings is off the latency path.
  - If SwiftUI is ruled out, build an AppKit `GroupedSection` view to the numbers below.
- **Section box:**
  - radius 10, fill `NSColor.quaternarySystemFill` (light) or the equivalent dark;
  - 1 px `separatorColor` between rows, inset 10 on the leading edge;
  - 20 pt between sections;
  - page margin 20 (recalled).
- **Row:**
  - min height 36;
  - padding 10 vertical, 10 horizontal;
  - **label on the left** (13 pt Regular, `labelColor`, sentence case, **no colon**);
  - **control on the right**, trailing-aligned;
  - optional second line under the label (11 pt, `secondaryLabelColor`).
- **Section header:** 13 pt Bold (`.headline`), outside the box, 6 pt above it.
- **Section footer (footnote):** 11 pt (`smallSystemFontSize`), `secondaryLabelColor`, under the box, at most two lines, a full sentence with a full stop.
  - Longer explanations go behind a help button (`?`, bezel `.helpButton`) at the end of the section or row, opening a popover.
- **Controls:**
  - **On/off setting:** `NSSwitch` with `controlSize = .mini` (recalled from System Settings) at the row's trailing edge.
  - **Shortcut recorder:**
    - a regular-height (24 pt) rounded field about 120 pt wide, trailing in the "Shortcut" row;
    - shows the chord as glyphs with thin spaces ("⌥ Space");
    - while recording: an accent focus ring and the placeholder "Type Shortcut";
    - an `xmark.circle.fill` clear button inside the trailing edge restores the default;
    - Escape cancels.
    - This follows Keyboard › Keyboard Shortcuts in System Settings (recalled). Checkboxes only for picking several items from a list (the welcome folder ticks, "Exclude" options).
  - **One of a few (≤ 7):** pop-up button, regular size.
  - **Number:** text field 56 pt wide plus a stepper, trailing.
  - **Lists** (folders, apps, engines, learned picks, keywords): an `NSTableView` inside the section, with a bottom bar of `+` / `−` gradient buttons attached to the table's lower edge (no gap). A row shows the app or folder icon (16 pt) and its display name, never a bundle id.
  - **Actions** (Rescan Now, Clear Recently Used Emoji…, Restore Defaults): regular push buttons at the trailing edge of their own row, or right-aligned under the section. Destructive ones end with "…" and confirm in a sheet.
  - **Read-only values** (rates date, item counts, status): plain `secondaryLabelColor` text on the right of the row.
  - **The theme** is a grid of thumbnails (120 × 76, radius 8, a 3 pt accent ring when selected, name 11 pt below), as in Appearance in System Settings. Not a pop-up with a 300 × 100 preview.
- **Changes apply at once.** No Save button (SPEC 14). Already true.

### 6.5 Welcome (first run, SPEC 17) — three steps

- **A window of its own,** 520 pt wide, not the Settings chrome.
- **Header:**
  - the app icon, 64 pt, centred, 32 pt from the top;
  - title 22 pt Bold ("Welcome to Monocle"), then a 13 pt secondary line;
  - 24 pt to the content.
- **Steps:** 1 Shortcut (recorder plus one line), 2 Folders (checkbox list plus the permission line), 3 Theme (thumbnail grid).
- **Footer:**
  - a "1 of 3" page indicator (dots, not "Step 1 of 3" text) on the left;
  - "Back" and "Continue"/"Done" on the right (Done is the default button);
  - 20 pt margins.

---

## 7. Motion

All of it is Core Animation or `NSAnimationContext`, **interruptible**: a new state starts from the presentation value. **Nothing waits for an animation to finish before taking input.** The keystroke path (SPEC 3, row 2) never starts an animation. Reduce Motion is out of scope.

| What | Duration | Curve | Notes |
|---|---|---|---|
| Panel show | **0** (instant) | — | SPEC 3 row 1: visible within a frame. A fade would spend the budget. |
| Panel hide | 120 ms | ease-in `(0.4, 0, 1, 1)` | Alpha 1 → 0, then `orderOut`. The panel resigns key at the start, so the previous app has the keyboard at once. The panel counts as hidden from the first frame of the fade (a flag, not `panel.isVisible`). **A hotkey press during the fade** cancels it, sets alpha 1 at once and shows the panel again as a fresh show. |
| Panel height change caused by **typing** | **0** (snap) | — | SPEC 3 row 2: the keystroke path never starts an animation. |
| Panel height change **not** caused by typing (Tab into actions, Escape back, token in or out, ask mode) | 160 ms | ease-out `(0.2, 0, 0, 1)` | Animate the frame only; rows draw at once. A new target restarts from the current presentation height. |
| Selection move | 0 | — | |
| Token in / out | 180 ms | ease-out / ease-in | The typed keyword cross-fades into the capsule, and the query text slides by the token width. |
| Field border accent (token, ask mode) | 200 ms | ease-in-out | Opacity 0 → 1, or a colour cross-fade between assistants. |
| Ask-mode morph | 250 ms | ease-out | Field height and list-to-strip swap. Typing continues during it. |
| Settings page change | 0 | — | Content swap; the window does not resize. |

---

## 8. Light and dark

- System themes follow the system appearance. Brand themes have a fixed appearance (SPEC 9).
- Every render is reviewed in both appearances where a theme supports both. The Settings window always follows the system.

---

## 9. Copy style

- **Capitalisation, Apple style:**
  - **Title case:** window titles, sidebar items, buttons, menu items, **action row titles** (these are menu commands: "Show in Finder", "Copy Path", "Quit All Other Apps…"), command row titles ("Lock Screen") and column headers.
  - **Sentence case:** form row labels ("Visible rows"), switch and checkbox labels ("Show running apps and their commands"), subtitles, footnotes, placeholders ("Search eBay"), help text and emoji names ("thumbs up", as in the Character Viewer).
- **An ellipsis (…, U+2026, never "...")** goes on a command that asks something more before it acts (a confirmation, a chooser): "Restart…", "Open With…", "Clear Clipboard History…". Already right in code.
- **Buttons are verbs:** "Rescan Now", "Add Folder…", "Restore Defaults", "Forget". Never "OK" when a verb fits.
- **Apple terms:** System Settings (not Preferences), Login Items (not "startup"), "Open at Login", Trash, Finder, clipboard, Dock, menu bar, "Full Disk Access", "Files and Folders".
- **Subtitles** are one clause, with no full stop and no semicolon: "Apps keep running", "Ends Slack without saving".
- **Footnotes** are full sentences with a full stop, at most two lines. Say what happens, not how it is implemented ("about twice a second" is implementation).
- **Quotes** are curly “…” around typed text; the code already does this.
- **Paths:**
  - `~` for home.
  - ` › ` between levels in launcher subtitles.
  - Settings prose uses Apple's in-product form "System Settings > Privacy & Security > Files & Folders", but prefer a button that opens the page over spelling the path out.
  - Never show a temporary or container path to the user.
- **Numbers:** locale-formatted, and "1 app" / "2 apps" agree in number.
