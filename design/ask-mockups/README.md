# Ask mode mockups (SPEC 15, in the SPEC 19 style)

These are off-screen mockups of Monocle's ask mode, drawn at 2x into bitmaps with AppKit. No window or `NSApplication` is used. The renderer is a copy of `../launchbar-mockups` (its helpers, themes and item-mode panel), with ask mode added. The original was not edited.

## Rebuild

```
swift build -c release --package-path . --scratch-path <tmp>
<tmp>/release/AskMockups out
```

The run prints each ask state's line count and heights. The long prompt measures 4 lines, using `NSLayoutManager` wrapping at 604 pt.

## Output (`out/`)

- **Contact sheets, one per theme:**
  - `sheet-system-light.png`
  - `sheet-system-dark.png`
  - `sheet-claude-dark.png`
- **One PNG per theme and state:** `<theme>-<n>-<state>.png`. The states are:
  1. `entering`: "why is the sky blue?" typed, with the "Ask Claude" row selected.
  2. `ask-claude`: ask mode for Claude, with a 4-line prompt.
  3. `ask-gemini`: the same prompt for Gemini, with a text selection.
  4. `attachment`: a "Report.pdf" chip.
  5. `recent`: an empty prompt with recent prompts as rows.
  6. `switch`: the Claude and Gemini end states side by side.

The renders have these mockup-only stand-ins. The real panel uses the system version of the first three, and none of them should be copied:

- the wallpaper;
- the glass;
- the drop shadow;
- **the assistant marks.** Each is a generic monogram squircle ("C" in clay, "G" in blue-violet), built like the engine tiles. It is not either company's logo: there is no starburst, no sparkle, and no installed app icon. The real panel shows the assistant app's own icon (SPEC 15).

## Interaction notes

- **Entering:**
  - Typed text that is not a strong item match gets "Ask Claude" and "Ask Gemini" rows.
  - Both rows carry the browse chevron, because Tab on either one enters ask mode for that assistant.
  - ⌘Return from anywhere enters ask mode with the default assistant, so that row shows "⌘↩" as its trailing text.
  - The header stays in item style ("Ask Claude", with the typed text in small caps) until ask mode starts.
- **Morph:** the header turns into a multi-line field, and the rows give way to a compact strip holding the chips and the hint. DESIGN 7 sets this at 250 ms ease-out, and typing never waits for it. The typed text carries over.
- **Growth:** the field grows 22 pt per line up to 4 lines, then scrolls inside the field. The panel snaps while typing (DESIGN 7: the keystroke path never animates).
- **Which assistant:**
  - The mark sits at the left of the first line.
  - The caret, the text selection, the 1.5 pt border and the outer glow all take the assistant's accent.
- **Return is honest:**
  - Claude: "Return opens Claude with this filled in". Claude prefills and does not send.
  - Gemini: "Return opens a new Gemini chat with this on the clipboard". SPEC 15 says to keep this wording until a prompt link for Gemini is confirmed.
  - The same line also names the switch key.
- **Switching:**
  - ⌥Return swaps the assistant without leaving the field. The accent cross-fades over 200 ms (DESIGN 7).
  - The prompt, the chips and the caret position are kept.
- **Attachments:**
  - A file comes in as a chip under the field, either from Tab on a file ("Ask Claude about this") or by going back with ⇧Tab and picking another result.
  - × or Backspace at the start of an empty field removes the last chip.
- **Recent prompts:**
  - While the field is empty, recent prompts appear as ordinary rows (`clock.arrow.circlepath`).
  - ↑↓ selects a row, and Return or Tab puts it in the field to edit.
  - Typing filters the recent prompts.
- **Leaving:** Escape returns to search with the text still in the field. A second Escape hides the panel.

## Metrics (points, 1x)

"DESIGN" means the value is taken from DESIGN.md 5 or 7, "SPEC 19 set" means it is inherited from the launchbar set, and "New" means this set decides it.

| Thing | Value | Source |
|---|---|---|
| Panel width, radius, inset, border | 680, R = 20 (System) or 16 (Claude), inset 8, border 0.5 | SPEC 19 set |
| Field box, one line | x 8 to W − 8, 56 tall (the same as the header band, so entering does not move the top). Radius R − 8. | SPEC 19 set |
| Field growth | + 22 per extra line, up to 4 lines: 56 / 78 / 100 / 122 | DESIGN (line height 22) + New (one-line base 56) |
| Prompt text | 17 pt Regular, `labelColor`, x = 56, wraps at 604 (right padding 12). The first line's cap height is centred 28 below the box top, and each further line is 22 lower. | DESIGN |
| Placeholder | "Ask Claude" / "Ask Gemini", 17 pt, `placeholderTextColor` | New |
| Mark | 24 × 24, continuous squircle (0.2245 × size), centred on x = 32 and **on the first line**, not on the grown box | DESIGN (size) + New (pinning) |
| Caret | 2 × 20, accent | New (sized for 17 pt) |
| Text selection | Accent at 28 % (light) or 45 % (dark), 22 tall per line | New |
| Border | 1.5 pt inside stroke, accent at 75 % (light) or 85 % (dark) | DESIGN |
| Glow | Accent at 55 % (light) or 60 % (dark), blur 8, no offset, clipped to outside the field box | New |
| Field fill | The theme's field fill, unchanged (no accent tint, which went muddy on light glass) | SPEC 19 set |
| Chip row | 8 below the field. Chips start at x = 56, the text edge. | New (DESIGN put the hint first) |
| Chip | Capsule 24 tall, `quaternaryLabelColor` (System) or `#FAF9F51A` (Claude Dark). 6 pad, 16 icon slot, 5, name 12 pt `labelColor`, 8, `xmark` 8 pt Bold `secondaryLabelColor`, 8 pad. 6 between chips. | DESIGN (24, 12 pt, 6 gap) + New (padding) |
| Chip icon | `doc.text.fill` 12 pt in the type colour (PDF `#E5483B`). The generated page icon was mush at 16 pt. | New |
| Hint band | 4 below the field or chips, 24 tall. The text is 12 pt `secondaryLabelColor` at x = 56. It is always directly under the field and chips, so it does not jump between states. | DESIGN (12 pt, x = 56) + New (band) |
| Hint to rows | 8 gap with a 0.5 hairline centred in it, then 44 pt rows as in SPEC 19 | SPEC 19 set |
| Panel height | 8 + field + (8 + 24 if chips) + 4 + 24 + (8 + n × 44 if rows) + 8. One line with no chips is **100**; four lines is 166; one line with a chip is 132. | New |
| Row selection in ask mode | The theme's own selection: blue in System, clay in Claude Dark. It is not the assistant accent. | New (see conflicts) |
| Accents | Claude `#D97757`. Gemini `#6F6AF8`, a placeholder until it is checked against Gemini's own colour. | DESIGN |
| Mark gradients | Claude `#E58E70` → `#C9603F`, Gemini `#8A86FF` → `#5650E6`, white SF Rounded Semibold monogram at 0.5 × size | New |

## Conflicts and choices to settle

1. **Switch key.**
   - SPEC 15 says "Tab or ⌥←/→ switches assistant". This brief's hint string says ⌥Return.
   - The mockups use ⌥Return everywhere: in the hints, the state 6 label and the captions.
   - Tab is still needed to enter ask mode from a row and to add files, so ⌥Return avoids overloading it.
   - ⌥←/→ could stay as a second binding.
2. **Gemini hint.** The brief said "same for Gemini", but SPEC 15's honest-affordance rule gives Gemini a different Return clause (the prompt goes on the clipboard). These mockups follow SPEC 15. If a Gemini prompt URL is confirmed, the hint becomes "Return opens Gemini with this filled in · ⌥Return switches to Claude".
3. **Order of hint and chips.** DESIGN 5 puts the hint first and the chips below it. Here the chips come first, because they belong to the prompt, and the hint is the last line of the strip.
4. **Row selection colour in ask mode.**
   - Rows keep the theme's selection, as the approved eBay-scope render does.
   - White 15 pt text on `#D97757` is about 3.1 : 1, under DESIGN's 4.5 : 1 floor, so a clay selection in System themes would fail.
   - Claude Dark's clay selection uses `#141413` text and passes.
5. **Glass themes.** DESIGN 4 and 5 say the accent stroke goes on the panel edge in glass themes, because the field box there is the glass itself. These mockups follow the launchbar set, which keeps a visible field box in glass and puts the stroke and glow on it.
6. **Field text size.** The ask field uses 17 pt (DESIGN 5), while the search and maths field uses 22 pt. Entering ask mode visibly steps the text down, which helps it read as "a different act".
