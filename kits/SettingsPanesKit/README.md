# SettingsPanesKit

Jump straight to a System Settings pane by typing its name. A pure-logic Swift
package for Monocle: it holds a catalogue of macOS 27 settings panes and
well-known sub-pages, matches typed text against it, and returns **values**
(title, subtitle, icon hint, URL). It never opens a URL, launches System
Settings, or touches anything outside the files a scanner is told to read.

- Swift 6 language mode, Foundation only, no dependencies.
- `SettingsPaneCatalog.bundled`: a static table (51 panes, 94 sections), usable
  with no scanning at launch.
- `SettingsExtensionScanner`: a read-only scanner behind `SettingsPaneScanning`
  that reads the settings extensions installed on the Mac, and
  `catalog.refreshed(with:)` to reconcile the table with it.

## API

```swift
import SettingsPanesKit

let catalog = SettingsPaneCatalog.bundled            // no file access

// Per keystroke (about 10 µs in a release build):
let matches = catalog.search("full disk", limit: 8)  // [SettingsMatch], best first
if let hit = matches.first?.destination {
    hit.title        // "Full Disk Access"
    hit.subtitle     // "System Settings › Privacy & Security"
    hit.symbolName   // "internaldrive"   (SF Symbol hint)
    hit.url          // x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles
    hit.legacyURL    // x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles
    // The app's own URL opener does the opening. This kit does not.
}

// Off the main thread, once after launch (about 25 ms):
let scan = SettingsExtensionScanner().scan()         // read-only
let refresh = catalog.refreshed(with: scan)
refresh.catalog      // the reconciled catalogue: swap it in
refresh.removed      // ids dropped on positive evidence
refresh.added        // ids added
refresh.unconfirmed  // ids kept although not found (scan incomplete or too thin)
refresh.unnamed      // scanned panes not added: no usable English name
scan.isComplete      // false if any folder, Info.plist or extension list was unreadable
```

| Type | Role |
|---|---|
| `SettingsDestination` | One pane or section: `id`, `paneIdentifier`, `anchor`, `kind`, `title`, `subtitle`, `keywords`, `symbolName`, `graphicIconType`, `url`, `legacyURL`, `provenance`, `availabilityNote`. |
| `SettingsPaneCatalog` | Immutable, `Sendable`. `bundled`, `init(destinations:)`, `destinations`, `panes`, `destination(id:)`, `search(_:limit:)`, `refreshed(with:)`, `hiddenPaneIdentifiers`. |
| `SettingsMatch` | A destination plus its score. |
| `SettingsPaneScanning` | Protocol: `scan() -> SettingsScanResult`. |
| `SettingsExtensionScanner` | The real scanner. Takes a `SettingsFileReading`, the directories to scan and the prefixes an `.appexlist` may point to. |
| `SettingsFileReading` / `LocalSettingsFileReader` | The only side-effect seam: list a directory, read a file. |
| `ScannedSettingsExtension`, `SettingsScanResult` (`extensions`, `issues`, `isComplete`), `SettingsScanIssue`, `SettingsCatalogRefresh` (`catalog`, `removed`, `added`, `unconfirmed`, `unnamed`) | Plain result values. `urlAliases` and `legacyPrefPaneNames` are read and exposed for the app; the kit itself does not use them. |

### Matching

`search` folds case, punctuation, hyphens (including the U+2011 in "Wi‑Fi"),
no-break spaces, diacritics and full-width forms. "&" and the word "and" are
both dropped, on both sides, so "privacy and security", "privacy & security"
and "privacy security" are the same query. Each title and keyword is then
scored, and a destination takes its best score:

| Score | Match |
|---|---|
| 2000 | Pane title, exact |
| 1830–1900 | Pane title starts with the query (shorter title first) |
| 1700 | Pane keyword, exact ("audio" → Sound, "energy saver" → Battery) |
| 1600 | Section title, exact |
| 1430–1500 | Section title starts with the query |
| 1300 | Section keyword, exact ("ssh" → Remote Login) |
| 1180–1250 | Any keyword starts with the query |
| 1000 | Word prefixes in order ("priv sec", "privacy camera") |
| about 900 | A later word ("disk access") |
| 800 | Word initials, two letters or more ("fda") |
| 600 | Substring, three letters or more |
| 300–400 | Subsequence, three letters or more, starting at a word start and not spread over more than about twice its length ("bltth", "kybrd") |

Below 1100 a keyword loses 60 and a pane title gains 80. Ties go to catalogue
order (sidebar order, a pane before its sections).

What the order buys:

- **The top row holds still while a pane name is typed.** Once a pane's title
  prefix wins, no other pane's keyword and no section can pass it. Tested as
  a sweep over every prefix of every pane title. The price: "time" is Time
  Machine first and Date & Time (keyword "Time") second, "screen" is Screen
  Time before Displays, "internet" is Internet Accounts before Network.
- **A half-typed section name is not outranked by another pane's keyword.**
  "autom" is Privacy › Automation, not Users & Groups ("Automatic Login").
  Tested as a sweep over every prefix of every title: the top row's title
  starts with the query, or it is a pane with a keyword that is exactly the
  query (the "display" → Displays, "security" → Privacy & Security case).
- **"files" is Files and Folders, not File Sharing.** A query that matches only
  with a space of the name removed loses 30 within its band.

A last query word that is "settings", "preferences", "prefs" or "pane" is
optional: "bluetooth settings" and "displays settings" give the pane. While
that word is half typed ("bluetooth s") the pane stays in the list but below
anything that matches every typed letter (Bluetooth Sharing). The same goes
for "a" and "an" on the way to "and": "users a" keeps Users & Groups on top.
One consequence: "privacy a" and "privacy an" show the pane first and
Privacy › Accessibility / Analytics below it until the third letter.

Old names are keywords: "System Preferences", "Security & Privacy", "Energy
Saver", "Universal Access", "Dock", "Desktop & Screen Saver", "Profiles",
"Print & Fax", "Apple ID".

**Not matched:** words in a different order ("tooth blue", "accounts
internet", "full disk privacy") unless a keyword covers it; a leading verb
("open bluetooth": strip verbs in the app); typos.

**Relation to the app's matcher (SPEC section 5).** The spec decided on
subsequence matching with a best-alignment score for apps and files, and
leaves a tiered order on top as possible (option D). This kit is that tiered
shape for a small curated table: anchored tiers first, subsequence as the
last tier. It is not the app's scorer, and its scores are not comparable with
the app's. Two ways to wire it, the adapter's choice:

1. Use `search` as shipped and map its bands onto the app's score range
   (recommended: keywords, the "and" rule and the optional last word only
   exist here).
2. Feed `destinations` (title plus keywords) to the app's own scorer. Rows
   then rank exactly like apps and files, and everything in the table above
   is lost.

**Cost.** One linear pass over about 590 short keys held in one byte arena;
stack buffers for the folded query and the per-destination best score; the
only heap allocation is the returned array (plus one bounded copy for Unicode
folding when the query is not ASCII). Only the first 512 bytes of the query
are read (512 Unicode scalars if it is not ASCII) and the first 96 folded
bytes are matched; anything after that is ignored, so a pasted megabyte costs
no more than a word. A query ending in an optional word scores every key
twice. Measured on this Mac (M4 Max):

| | Release | Debug |
|---|---|---|
| `search`, 18 sample queries | 7–12 µs (mean 10.6) | about 1.1 ms mean, 2 ms worst |
| `search("bluetooth settings")` (optional last word) | 19 µs | |
| `search` of 1 MB of text / of punctuation | 8 µs / 1 µs | 0.17 ms / 0.02 ms |
| Building the index for the bundled table | 0.2 ms | 2.7 ms |
| Constructing the bundled table | 0.22 ms | 0.35 ms |
| `SettingsExtensionScanner().scan()` (289 bundles, 53 panes) | 20 ms | 22 ms |

The debug figure is unoptimised pointer loops; the app should measure in
release.

### Refresh policy

`refreshed(with:)` removes only on positive evidence:

- The scan read the pane and it no longer allows the URL scheme, its search
  terms were read and lack the anchor, or its scenes lack the scene: removed.
- The pane is absent from the scan: removed only if `scan.isComplete` and the
  scan found at least half of the panes the catalogue lists. An unreadable
  folder, a truncated Info.plist (the scanner cannot tell whose it was), a
  bad `.appexlist` or a target it was not allowed to follow all make the scan
  incomplete; the rows stay and are listed in `unconfirmed`.
- A scanned pane with no pane row is added: the curated bundled row when the
  bundled table has one, otherwise a row titled with the pane's `alt_name`,
  sidebar name or localised display name. A pane whose only name is the raw
  Info.plist one ("PowerPreferences") is not added and is listed in `unnamed`.

## Where the table comes from

All by read-only inspection of this Mac (macOS 27.2.1); nothing was launched
or opened.

- **Pane identifiers**: the `CFBundleIdentifier` of every bundle under
  `/System/Library/ExtensionKit/Extensions/` whose Info.plist declares the
  extension point `com.apple.Settings.extension.ui` and
  `allowsXAppleSystemPreferencesURLScheme = true`. The Passwords pane is not
  in that folder: `PasswordsSettingsExtension.appexlist` points to a bundle
  under `/System/Cryptexes/App/…`, which the scanner follows.
- **Anchors**: keys of each pane's `en.lproj/<name>.searchTerms` file
  (`Privacy_AllFiles`, `Privacy_ListenEvent`, `Services_RemoteLogin`,
  `path=downtime`, …).
- **iCloud**: `com.apple.systempreferences.AppleIDSettings:icloud`, the form
  System Settings' own `Sidebar124.plist` uses, with `icloud` declared in the
  pane's `scenes`.
- **Legacy URLs**: `legacyBundleIdentifier` from the same Info.plists.
- **"System Settings › General"**: General's `hosted_bundles` list.
- **`graphicIconType`**: `CFBundleIcons › ISGraphicIconConfiguration ›
  ISTypeIdentifier` where the extension has one. Battery has none there: its
  `representations` list two `sidebar-iconUTTypeIdentifier` values chosen by
  a power-source predicate (`…energy` without a battery, `…battery` with
  one). The scanner reports both in `sidebarIconTypes` and does not choose;
  the bundled row says `…battery`.
- **Pane titles**: the English `CFBundleDisplayName` from `InfoPlist.loctable`,
  or the Info.plist where there is no table, with two exceptions.
  **Battery**: the Info.plist name is the internal "PowerPreferences"; the
  title is the `sidebar-name` key `BATTERY_PREF_TITLE` resolved through the
  bundle's `Localizable.loctable` (the other representation,
  `ENERGY_SAVER_PREF_TITLE`, resolves to "Energy"). **Headphones**
  (`com.apple.HeadphoneSettings`, listed in `Sidebar124.plist`): the bundle
  has no English name anywhere (no `en` table in either loctable, Info.plist
  name "HeadphoneSettingsExtension"); the sidebar presumably shows the
  connected device's name. The title "Headphones" is curated from the
  bundle's search-terms file name, `Headphones.searchTerms`.
- **Curated by hand** (not read from the system): section titles, keywords,
  SF Symbol names, and the `availabilityNote` wording (the conditions
  themselves come from the `representations` predicates in the Info.plists).

`/System/Library/PreferencePanes/` on this Mac holds mostly empty stubs (only
six still have an Info.plist), so it is not used as a source.

Two settings extensions are left out on purpose
(`SettingsPaneCatalog.hiddenPaneIdentifiers`): FollowUps and the Home privacy
helper (does not allow the URL scheme).

## Verified by tests

`swift test`: 72 tests in 15 suites, all passing on this Mac in debug and in
release (`swift test -c release -Xswiftc -enable-testing`).

- Table integrity: unique ids, every URL uses the scheme and carries the pane
  identifier, every section has its pane, expected URLs for the well-known
  deep links, hidden panes absent.
- Matching: every example in the brief (bluetooth, displays, wifi, keyboard,
  privacy, login items, software update), old names, sub-pages (Full Disk
  Access, Input Monitoring, Automation, Files and Folders, Accessibility),
  pane-before-section ranking, partial typing, ordering and limits, empty /
  punctuation-only / emoji / NUL / 5,000-character / non-Latin queries.
- Ranking rules as sweeps over the whole table: typing any pane title never
  loses the top row once won; for every prefix of every title the top row is
  a title starting with it or a pane named exactly that; every "X & Y" pane
  title typed with "and" keeps the pane on top from the "a" onward; a
  trailing "settings" / "preferences" / "prefs" / "pane" keeps the pane
  listed at every keystroke and on top when complete; score bands; the
  subsequence tier; only the start of a huge query is read, and a 1 MB query
  costs under ten times a four-letter one.
- Scanner with an in-memory fake: every field, string-or-array fields, name
  fall-backs, non-settings extensions, missing / empty / garbage / wrong-shape
  Info.plists, wrong-typed attributes, a path-traversal search-terms name,
  duplicate identifiers, `.appexlist` files that are malformed, point nowhere
  or point outside the allowed prefixes, empty and unreadable directories.
- The real `LocalSettingsFileReader`, on a temporary directory only.
- Scanner, sidebar representations: icon types collected, name keys resolved
  through `Localizable.loctable` or `en.lproj/Localizable.strings`,
  unresolved keys and garbage tables left out.
- Refresh: empty scan is a no-op, missing panes / anchors / scenes dropped by
  a complete scan, nothing dropped for absence when the scan has an
  unreadable folder / Info.plist / extension list or found under half the
  panes, positive evidence still applied in an incomplete scan, new panes
  added once with scanned names, unlocalised names never used as titles,
  a missing curated pane row restored, hidden ones not added, idempotent.
- **On this Mac** (suite skipped unless the OS is macOS 27 and the extension
  folder exists): every bundled pane identifier is installed and allows the
  URL scheme; every bundled anchor is a key in that pane's search terms; the
  iCloud scene is declared; legacy identifiers, icon types and the General
  list match the Info.plists (asserted, not skipped when absent); every pane
  title except Headphones is a name the scanner finds; the scan is complete;
  a refresh removes nothing, leaves nothing unconfirmed and finds no pane the
  table lacks; every `symbolName` is in the system's public SF Symbols list
  (`CoreGlyphs.bundle/…/name_availability.plist`).
- Micro-benchmarks print the figures above; they assert only loose bounds.

## NOT verified

Nothing was opened, so **every deep link is derived from inspection and
unverified in use**. `provenance` on each destination says how strong the
evidence is:

| `provenance` | Evidence | What is unverified |
|---|---|---|
| `.extensionIdentifier` (51 panes) | Identifier is an installed settings extension that declares it allows the URL scheme | That `x-apple.systempreferences:<id>` lands on the pane on 27.2. Most likely correct. Panes with an `availabilityNote` (Headphones, Mouse, Trackpad, CDs & DVDs, Game Controllers, Class Progress, Touch ID) may be hidden on this hardware. **Headphones is the least certain row in the table**: the pane only appears while AirPods or Beats are connected, and what the URL does with none connected is unknown. |
| `.searchTermsAnchor` (93 sections) | Anchor is a real search-terms key of that pane | That System Settings accepts the key as `?anchor` and scrolls or navigates to it. This is an inference from how System Settings search is indexed. The `Privacy_*` anchors follow the long-documented pattern and are the likeliest to work; Accessibility (`AX_…`), Sharing (`Services_…`), Displays, Sound, Network, Keyboard, Battery, Login Items, Date & Time and AirDrop anchors are less certain. Screen Time keys are literally `path=…`, emitted as `?path=downtime`. If an anchor is not honoured the link should still open the parent pane. |
| `.sidebarScene` (iCloud) | Scene declared in the Info.plist and used in the sidebar index | That the `pane:scene` form works as a URL. |
| `.scannedExtension` | Added by a refresh | Same as a pane; title is the bundle's `alt_name`, sidebar name or localised display name, never the raw Info.plist name. |

Also unverified:

- `legacyURL` (old `com.apple.preference.*` identifiers): present as an
  alternate for a human to try; whether macOS 27 still redirects them is
  unknown. For Wi-Fi the legacy identifier is the old Network pane.
- Section titles and the titles "Login Items & Extensions" and "AutoFill &
  Passwords" (taken from each extension's `alt_name`) may differ from the
  wording System Settings shows.
- `symbolName` values exist as SF Symbols but are my choice of glyph, not
  Apple's icon for the pane. `graphicIconType` is copied from the Info.plists;
  whether the app can render it (IconServices) was not tried.
- Whether a pane is actually visible for this user and hardware.
- Localisation: titles and keywords are English only.
- The scanner was run for real only against `/System` (read-only) and
  temporary directories. Behaviour on other macOS versions is untested; the
  on-Mac suite skips itself there.
