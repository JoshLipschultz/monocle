# TextKit

Transforms for text held by Monocle's Instant Send (SPEC 20, design/WAVE6.md "text-actions"):
the rows of the held-text Tab list that copy a cleaned-up version of the selection.

Pure logic: Foundation and CryptoKit, no AppKit, no pasteboard, nothing stored or sent.

- `TextTransform`: UPPERCASE, lowercase, Title Case (locale-aware), camelCase / snake_case /
  kebab-case (2–8 words on one line), Trim Whitespace, Sort Lines (Finder order, stable),
  Remove Duplicate Lines, URL Encode / Decode, Base64 Encode / Decode (decode only to UTF-8
  text), Pretty-Print / Minify JSON (key order and number spelling kept), Count, SHA-256 Hash.
  `apply(to:locale:)` returns nil when the transform does not apply or would change nothing,
  so the list hides the row. `mayApply(to:locale:)` is the cheap pre-check, exact for every
  transform that is not `needsResultToDecide` (Sort Lines checks the lines are in order rather
  than sorting); `needsResultToDecide` names the transforms whose result must be worked out
  before the row can be shown.
- `TextSnippets`: one-line previews for a row, and the Save panel's suggested file name.

`swift test` in this folder runs the fixtures (Turkish dotted I, emoji, combining marks).
