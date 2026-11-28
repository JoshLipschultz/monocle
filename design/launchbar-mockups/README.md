# LaunchBar-style panel mockups (SPEC 19)

These are off-screen, pixel-accurate mockups of Monocle's panel with the SPEC 19 header and rows. They are drawn at 2x into bitmaps with AppKit. No window or `NSApplication` is used.

## Rebuild

```
swift build -c release --scratch-path <tmp>
<tmp>/release/LaunchBarMockups out ../icon/dist/Monocle.iconset/icon_128x128.png
```

## Output (`out/`)

- **Contact sheets, one per theme:**
  - `sheet-system-light.png`
  - `sheet-system-dark.png`
  - `sheet-claude-dark.png`
  - `sheet-claude-light.png`
- **One PNG per theme and state:** `<theme>-<n>-<state>.png`. The states are:
  1. idle
  2. apps ("ch", with Chess selected)
  3. files
  4. maths
  5. engine (eBay scope)
  6. no results
  7. actions (the Tab list)

The renders have three mockup-only stand-ins. The real panel uses the system version of each, so do not copy them:

- the wallpaper gradient;
- the glass, faked as a translucent fill with a light rim;
- the drop shadow.

All app names and icons are made up. Each icon is a gradient squircle with an SF Symbol on it.

- Document icons are generated (a page with its extension). The system document icons follow whichever app owns the file type, and one of them came out with a third-party logo.
- The folder icon is the system folder icon.
- The eBay tile is a monogram in a generic teal (`#14A38B`), not the brand.

## Metrics (points, 1x)

"New" means this file sets the value for SPEC 19. "DESIGN" means the value is taken from DESIGN.md unchanged.

### Panel

| Thing | Value | Source |
|---|---|---|
| Width | 680 | DESIGN |
| Corner radius R (continuous) | System 20, Claude 16 | DESIGN |
| Inset from the panel edge to the header, field box and selection | 8 | DESIGN |
| Inner radius (field box, selection) | R − 8, so 12 for System and 8 for Claude | DESIGN |
| Border | 0.5 pt. System: black 12 % (light) or white 14 % (dark). Claude: the theme border colour. | New |
| Height with no rows | 8 + 56 + 8 = **72** | New |
| Height with n rows | 8 + 56 + 8 + n × 44 + 8 | New |

### Header, item mode (LaunchBar style)

| Thing | Value | Source |
|---|---|---|
| Header band | 56 tall, starting 8 from the top | New |
| Icon | 40 × 40, centred on x = 32 (the same centre line as the row icons and the field glyph), centred vertically | New |
| Name | x = 60 (icon edge + 8). 22 pt **Semibold**, `labelColor`, tail-truncated. | New |
| Placeholder name ("Monocle", "No Results") | 22 pt Regular, `placeholderTextColor` | New |
| No Results icon | `magnifyingglass` at 22 pt, `secondaryLabelColor` | New |
| Typed text | 15 pt Medium, small capitals for both cases (`kLowerCaseSmallCapsSelector` and `kUpperCaseSmallCapsSelector` via `.featureSettings`). `secondaryLabelColor`. Right edge at panel width − 20. | New |
| Gap between name and typed text | at least 16 | New |
| Text centring | Cap height centred on the band's mid-line. The baseline is rounded. | New |
| Claude Light | The name is in Georgia Regular. Georgia Bold reads as a book title. | New |

### Header, field mode (maths, engine scope, ask, clipboard filter, folder browse)

| Thing | Value | Source |
|---|---|---|
| Field box | Fills the 56 pt header band: x 8 to W − 8, y 8 to 64. Radius R − 8. Same height as item mode, so switching modes does not move the list. | New (DESIGN said 48) |
| Field fill | System light black 4 %, System dark white 7 %, Claude `#30302E` and `#F0EEE6` | New (System) / DESIGN (Claude) |
| Leading glyph | `magnifyingglass` 17 pt, `secondaryLabelColor`, centred on x = 32 | DESIGN |
| Text | x = 56, 22 pt Regular (Georgia in Claude Light) | DESIGN |
| Caret | 2 × 26, accent (or engine colour while scoped) | New |
| Token | Capsule 28 tall at x = 16, built from: 4 pad, 20 tile (radius 5), 6, name 13 pt Medium, 4, "›" in `secondaryLabelColor`, 10 pad | DESIGN 4 |
| Token fill | Engine colour at 16 % (light) or 28 % (dark) | DESIGN 4 |
| Field box when scoped | 1.5 pt inside stroke in the engine colour at 60 %. Glass themes keep the field box here, because the field must be visible. | DESIGN 4 (adapted) |
| Query text | Starts at the token's right edge + 8 | DESIGN 4 |

### Header to list

| Thing | Value | Source |
|---|---|---|
| Gap | 8 | DESIGN |
| Hairline | 0.5 pt (1 px), `separatorColor`, from x = 8 to W − 8, centred in the gap. Only shown while there are rows. | DESIGN |

### Rows (SPEC 19)

| Thing | Value | Source |
|---|---|---|
| Height | **44**, single line. 40 felt cramped with 32 pt icons, and 44 reads as calm. | DESIGN (height) |
| Icon | 32 × 32 at x = 16, centred vertically. App art is 80.5 % of the box (the 824/1024 grid). | DESIGN |
| Symbols in rows | 16 pt Regular, medium scale, `secondaryLabelColor`. On the selection: `alternateSelectedControlTextColor` (Claude: `#141413`). | DESIGN |
| Engine tile in a row | 28 pt squircle in the 32 box, radius 7, white SF Rounded Semibold monogram at 0.45 × size | DESIGN 4 (adapted) |
| Title | x = 56, 15 pt Regular, `labelColor`, tail-truncated. Cap height centred. | DESIGN |
| Secondary text | **Trailing and right-aligned**, 13 pt Regular, `secondaryLabelColor`. Selected: white at 75 % (Claude: `#141413` at 70 %). Truncated in the middle. It is used for a file's parent folder name, an answer's expression and an engine's "Search …". | New |
| Title to secondary gap | at least 24 | New |
| Chevron | `chevron.right`, 12 pt Semibold, `secondaryLabelColor`. On the selection it is white. Right edge 12 inside the row. The secondary text sits 8 before it. | New |
| Trailing inset | 12 from the row's right edge | DESIGN |
| Separators | 0.5 pt `separatorColor` from x = 56 to W − 20. Drawn between rows, but not on either side of the selected row and not after the last row. | New |
| Selection | Full row width (x 8 to W − 8), radius R − 8, continuous. System: `#0064E1` (light) or `#0059D1` (dark), which is `selectedContentBackgroundColor` with the Blue accent, pinned so the renders do not depend on this Mac. Claude: `#D97757` with `#141413` text. | DESIGN |
| ⌘-digit hints | none (SPEC 19) | New |
| No Results | Shown in the header, with no rows. It is not a centred row. | New (overrides DESIGN 2.2) |

### Colours used

**System Light and System Dark** take the system colours resolved under Aqua or Dark Aqua:

- `labelColor`
- `secondaryLabelColor`
- `tertiaryLabelColor`
- `placeholderTextColor`
- `separatorColor`

The caret is `#007AFF` (light) or `#0A84FF` (dark).

**Claude Dark and Claude Light** take their colours from `app/Themes/claude-*.json`, with the changes in DESIGN 2.7:

| Theme | Background | Field | Text | Title | Secondary | Separator | Caret |
|---|---|---|---|---|---|---|---|
| Claude Dark | `#262624` | `#30302E` | `#FAF9F5` | `#F0EEE6` | `#B0AEA5` | `#FAF9F514` | `#D97757` |
| Claude Light | `#FAF9F5` | `#F0EEE6` | `#141413` | `#141413` | `#6B6A64` | `#14141314` | `#A8502E` |

### Shapes

- **Continuous corners:** each corner is drawn as a superellipse quadrant (n = 4.6) that reaches 1.528 × r along each edge, which approximates `cornerCurve = .continuous`.
- **Capsules:** circular ends, as DESIGN specifies.
