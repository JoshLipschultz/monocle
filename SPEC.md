# Monocle — launcher spec (draft 1)

Status: **draft for discussion; nothing is built.**
Items marked **DECIDE** are yours. Items marked **MEASURE** are unknown until a
small benchmark runs on this Mac; research could not settle them.

## 1. What it is

A keyboard launcher for one Mac where low latency is the first priority, with a
native macOS feel and a considered look. It starts as an application launcher
and a file finder over a few user-facing folders. Quick maths, web and custom
searches, clipboard history, and Claude/Gemini hand-off come after, as plug-ins
to the same pipeline. It is not meant to be an Alfred clone.

## 2. Phases

| Phase | Contents |
|---|---|
| 0 | Measurement spike (throwaway): settle language, index and rendering with numbers from this Mac |
| 1 | Hotkey + panel, app launcher, file finder, matching and ranking, icons, open / reveal |
| 2 | Quick maths (local, same frame) |
| 3 | Custom search engines; currency and weather answers |
| 4 | Claude and Gemini hand-off |
| 5 | Clipboard history |

Order of 2–5 is **DECIDE**. Phase 4 is small for Claude and could move up.

## 3. Latency targets

All numbers are proposals, measured as p50/p99 over ≥200 samples with signposts
in the app from the first build. The built-in display runs at 120 Hz, so one
frame is 8.33 ms.

| # | Interval | Target | Notes |
|---|---|---|---|
| 1 | Hotkey handler → panel visible | p50 ≤ 16 ms, p99 ≤ 33 ms | Chosen, not derived |
| 2 | Keystroke → results committed | p50 ≤ 4 ms, p99 ≤ 8 ms | At 8 ms the update usually lands one frame late |
| 2a | Engine only (match, score, top-k) | p99 ≤ 1 ms, provisional | Estimates for 1–2 letter queries run 0.8–12 ms single-threaded; **MEASURE** |
| 3 | Keystroke → pixels (camera) | No slower than the faster of LaunchBar and Alfred | Absolute floor is probably 17–25 ms regardless of the app |
| 4 | Icons | No icon loading on the keystroke path; app icons in the same frame as their row | |
| 5 | Cold start → index queryable | ≤ 300 ms | Chosen, not derived |
| 6 | Idle memory, panel hidden | ≤ 60 MB | Snapshots here: Alfred 79 MB, LaunchBar 279 MB |

The research consensus: at this corpus size the index lookup is a small part of
the frame. Window show, row updates, text layout and icons are the likelier
places to lose a frame, and all of them are unmeasured.

## 4. Phase 1 scope

- **Apps:** scan the standard application folders (about 205 apps) plus a short
  allow-list for things like Finder. Alternative: ask Spotlight for every app
  bundle (572, mostly helpers that need filtering). **DECIDE**
- **Files — DECIDED:** the crawled folders are user-editable in an index
  management window (add/remove folders, edit exclusion rules, see entry counts
  and any folder macOS has denied, force a rescan). Defaults: Desktop, Documents,
  Downloads, with Pictures and Movies (about 3,800 more entries) as one-click
  additions.
- **Exclusions:** hidden files, package contents (`.app`, `.photoslibrary`),
  and dependency/build folders such as `node_modules`. With these rules the
  corpus is about 52,800 entries (1.19 MB of names, median 16 bytes, 99.8%
  ASCII, about 25% duplicate names). Without them it is about 120,000, most of
  the difference being build folders inside Documents. **DECIDE** the rules.
- **Indexing:** own crawl, then file-level FSEvents with the last event ID saved
  so a relaunch catches up without a full rescan. A warm walk of the filtered
  tree took about 0.05 s.
- **Actions — DECIDED:** Return runs the default action (open). **Tab on a
  selected item opens a contextual action list for that kind of item**
  (LaunchBar-style object-then-action). Starting sets:
  - File or folder: Open, Show in Finder, Open With…, Quick Look, Copy Path,
    Copy, Move to Trash (asks first); folders also get Browse Into and Open in
    Terminal.
  - App: Open, Show in Finder, Quit (if running), Show Info.
  The action list is itself searchable with the same matcher, Return runs the
  action, Escape or Shift-Tab goes back to the results. Actions live in a
  registry keyed by item kind, so later providers (clipboard, Claude hand-off
  for a selected file) add their own.

## 5. Matching and ranking — decide this before the index

Every launcher studied layers three things: a string matcher, a learned
"typed this, picked that" memory, and usage weighting. The index structure
follows from the matcher, so these come first.

**Matcher — DECIDED: subsequence** (B or C below; A alone is out, D remains possible as a tiered ordering on top). **Scoring — working choice: best-alignment (C)**, the approach fzf's default algorithm takes, with launcher-specific tuning (heavier word-start and capital bonuses; `-`, `_`, `.` and digits as word breaks; separate settings for apps and files). Greedy stays as a fallback for 1–2 letter queries only if the benchmark shows best-alignment missing the engine budget.

The options considered:

| Option | "ps" finds Photoshop? | Character |
|---|---|---|
| A. Anchored (prefix, word starts, capitals) | No | Most predictable; Alfred's recommended app mode |
| B. Subsequence, greedy score | Yes | The Quicksilver / LaunchBar feel; occasional odd rankings |
| C. Subsequence, best-alignment score (fzf v2 / nucleo style) | Yes | Same matches as B, more consistent order, more work per candidate |
| D. Tiered: exact > prefix > word start > substring > subsequence | Yes, lower down | A's predictability on top, B/C's recall below; more rules |

Under subsequence matching short queries are not selective: on your corpus "e"
matches 51% of entries and "re" 26%. For one or two letters the result is
decided by ranking, not by finding matches.

**DECIDED:** learned abbreviations are in, alongside subsequence matching, so "ps" finds Photoshop and sticks once picked. How strongly a pick overrides the score is still open (below).

**Also DECIDE:**
- Same rules for apps and files, or separate? File names often lack clean word breaks.
- Match the file name only, or parent folders too (`proj/readme`)?
- Learned abbreviations: automatic from picks, assigned by hand, or both?
  Quicksilver makes a pick a hard override for that exact typed string;
  alternatives are a score bonus or a tie-breaker. A per-item "forget" is needed either way.
- Usage: may heavy use outrank a better text match? Does it fade (Alfred uses a
  4-week window) or accumulate (Quicksilver)?
- Typo tolerance: none, or one wrong/swapped letter as a last tier (roughly 3–4× cost in the one scorer with published numbers).
- Files with no history: fall back to last-opened or modified date?

## 6. Index — candidates to iterate on

Framing: at this size, *finding* candidate matches is cheap. The open cost is
scoring and ranking tens of thousands of true matches on 1–2 letter queries
(§3, row 2a), and that is what the structure has to address, along with headroom
if the corpus grows, cold-start time and energy. **MEASURE** before committing.

| Candidate | Supports | Lookup cost | Updates | Fits when |
|---|---|---|---|---|
| **A. Flat arena + bitmap prefilter + scorer.** One contiguous buffer of lowercased names; parallel arrays for metadata; a 64-bit character-presence mask per entry | All matchers | Linear in corpus; every true match is scored | Trivial (append, tombstone) | Subsequence matching at today's size |
| **B. Hot tier + cold flat arena with narrowing.** Apps, recent files and the learned table answer in the same frame; files stream in after; each keystroke rescans only the previous match set | All matchers | Hot tier: microseconds. Cold: shrinks as you type, but not on keystroke 1 | Two streams to merge without flicker | Subsequence matching with growth headroom |
| **C. Sorted word-start index** (suffix array over word boundaries, or FST segments) | Prefix and word-start only | About 17 binary-search steps, independent of corpus size | Sorted insert or segment merge | Anchored matching (option A in §5) |
| **D. Trigram inverted index** verifying against the flat arena | Substring, 3+ letters | Tiny candidate sets from 3 letters up; nothing for 1–2 letters | Posting lists to maintain | Whole-disk scale (millions) |

Not shortlisted: plain trie/DAWG, FM-index, BK-tree, succinct structures. Each
supports a narrower set of queries, is harder to update from file events, and
saves memory that is already negligible.

**Working choice, for you to push on:** B, built as A first. With subsequence
matching decided, C alone is ruled out and D only helps from three letters up. B is A plus a
hot tier, so nothing is thrown away, and it makes perceived latency independent
of corpus size. The bitmap is a weak filter (for "repo" it passes 8.2% against
1.3% true matches), so treat it as optional until measured. Scoring each
distinct name once would cut work by about a quarter.

## 7. Language — settle by benchmark

| Option | For | Against |
|---|---|---|
| All Swift, low-level style in the engine | One toolchain and debugger; Swift 6.4 here has `Span`, `InlineArray` and SIMD types | Speed needs discipline; idiomatic `String` code is roughly 10× slower |
| Swift UI + C/Objective-C core | No ARC or bounds-check overhead; SwiftPM builds C natively | No memory safety in the code parsing file names; you write every structure yourself |
| Swift/AppKit UI + Rust core over a C interface | Ready-made `nucleo` (scorer) and `fst`; safety without runtime checks | Two toolchains; FFI tooling not installed; mixed-language debugging |

The only figures found are self-reported by one library author: on an M4 Max,
Rust `nucleo` at roughly 86–97 M candidates/s against 28–66 M for a tuned Swift
library. At 53,000 entries that is about 0.6 ms versus 0.8–1.9 ms, so the Swift
figure may miss the 1 ms engine budget. The published numbers do not settle the
choice at either size; the spike does.

You named Swift, Objective-C and Rust. Whether a plain C core counts is **DECIDE**.

**Proposed spike (Phase 0, MEASURE):** the same scorer in Swift and Rust (C
optional), over your real names and a 500,000-name synthetic set, focused on
1- and 2-letter queries, with top-k inside the timed region and identical
output required. Decide on absolute per-keystroke time against §3, not on a
ratio. If everything passes, take the simplest build (all Swift).

## 8. Architecture seams Phase 1 must leave

1. **Providers:** the query pipeline takes a list of sources returning typed items. Phase 1 ships two: apps and files.
2. **Sync and async results:** a same-frame path and a streamed path, merged without reordering rows already shown. Network never sits on the keystroke path.
3. **Narrow engine interface:** build, update, query-into-buffer. Language and index can then change after measurement.
4. **Scorer behind an interface;** learned and usage data in their own small store, separate from the name index.
5. **Prefix routing hook** in the input parser for later keywords (`=` maths, `w` Wikipedia).
6. **Rows that tolerate non-file content** (an inline answer), and design tokens in one place.

## 9. Platform decisions

- **Shape:** non-sandboxed background app (no Dock icon) with a floating panel, signed with your Apple Development identity. Notarization is not needed for personal use.
- **Focus model — MEASURE:** a truly non-activating panel (previous app stays active) versus a panel that activates the app while open. Neither is proven until prototyped.
- **Hotkey — DECIDED: ⌥Space by default, configurable.** ⌥Space is untested on macOS 27.2 and is reported as Gemini's mini-chat default, so the prototype must confirm it registers. Background: ⌘Space is Alfred's and ⌃Space is Spotlight's. Claude's quick entry defaults to double-tap Option, and Gemini's mini chat is reported as ⌥Space. LaunchBar is also running and its hotkey was not read.
  - A chord with ⌘ or ⌃ (say ⌥⌘Space) needs no permission.
  - Plain ⌥Space should work (Apple restored Option-only hotkeys in macOS 15.2) but is untested on 27.2.
  - Double-tap of a modifier needs Input Monitoring or Accessibility.
  - Or take over ⌘Space or ⌃Space from its current holder.
- **Folder access:** macOS prompts once each for Desktop, Documents and Downloads; Pictures has no such prompt on this Mac. A denied folder is skipped and shown as such.
- **Look — DECIDED: switchable themes.** Ship about half a dozen pre-made themes (the three Claude themes in `~/Downloads/Themes/` are the starting point, plus a system light/dark pair) chosen from settings. Themes are data (colours, fonts, corner radii), so a user-editable theme file can come later without a theme editor in v1. No visual design has been done yet beyond this.
- **Material — DECIDE:** the newer Liquid Glass (`NSGlassEffectView`, macOS 26+) or classic vibrancy. Both are in this SDK.
- **Results list — MEASURE:** AppKit table, SwiftUI, or custom drawing for about ten rows.
- **Icons:** app icons pre-rendered and cached; file icons loaded off the main thread. **DECIDE** whether a brief placeholder on file rows is acceptable.

## 10. Later phases — what research found

**Claude and Gemini (DECIDE what "integration" means):**
- *Claude:* a documented URL opens a new chat with your typed text prefilled but not sent, so you press Return again in Claude. Files and folders from the file finder can be handed over the same way.
- *Gemini:* only open, new chat and navigation are confirmed. The app contains a prompt-route parser, but no working form was found by static inspection; a one-minute live test would settle it.
- *Answers inside the launcher:* the examined route is the vendors' APIs (Gemini has a free tier; Claude's is pay-as-you-go). Calling the installed command-line tools under your existing login is an unexamined alternative. Either way it is a slower class than local results, so it belongs behind an explicit trigger.

**"Inline Google" (open feasibility question):** Google offers no answer-box API, and scraping result pages breaks its terms. Realistic routes:
- Currency from a free daily-rates service, cached so conversion is local and instant. Daily reference rates, not live.
- Weather from Open-Meteo (free, attribution) or Apple WeatherKit (needs a paid developer membership).
- General questions either open the browser or go to an AI model with search grounding behind a trigger.

**Custom searches:** a keyword plus URL-template table (`w cats` → Wikipedia). Solid and local. eBay and AliExpress templates need entering by hand.

**Quick maths:** a small hand-written parser with units, reusing the cached currency rates. Foundation's `NSExpression` is reported to crash on malformed input, which matters when evaluating half-typed text.

**Clipboard history:** polling the pasteboard works and can skip password-manager entries. Pasting straight into the front app needs an Accessibility-class permission; the alternative is "put it on the clipboard, you press ⌘V". Whether background reads trigger a privacy alert on 27.2 is untested.

## 11. Not verified — do not treat as settled

- Every stage cost in §3 except a raw byte scan and match counts.
- The 17–25 ms keystroke-to-pixel floor: it rests on an Apple talk about iPhone and iPad, applied to the Mac by inference.
- Cross-checking: every research track was fact-checked, but the final gap-and-contradiction pass saw only four of the six (its input was cut short). The integrations and platform findings in §9–§10 were not cross-checked against the rest.
- Scoring cost for 1–2 letter queries on this chip (estimates span 0.8–12 ms).
- That a non-activating panel reliably takes keyboard input from a global hotkey.
- ⌥Space registration on macOS 27.2; pasteboard privacy alerts on 27.2.
- Gemini accepting prompt text by URL.
- Butler being the Many Tricks launcher you used (it is their only launcher).
- Anything about Spotlight's, LaunchBar's or Butler's internal ranking.
- Which SDK a real build would use: bare `xcrun` resolves to the Command Line Tools 27.2 SDK while Xcode ships 27.0.

## 12. Phase 0 engine benchmark — results (27 Nov 2026)

Definition in `bench/BENCH.md`; verifier's tables in `bench/verify/analysis.txt`.
Single-threaded, M4 Max, machine under light desktop load (about 10% noise per cell).
All 1,216 result lines matched the reference scorer.

Median per-keystroke engine time, best-alignment scoring with the bitmap prefilter:

| Corpus | 1 letter | 2 letters | 3+ letters | Worst query (median) |
|---|---|---|---|---|
| Real, 56,636 names | 0.32–0.46 ms | 0.34–0.42 ms | 0.11–0.14 ms | 0.51–0.66 ms |
| Synthetic, 500,000 names | 5.7–7.0 ms | 8.6–10.7 ms | 3.4–4.3 ms | 12–15 ms |

Ranges span the four implementations (Swift and Rust, checked and unchecked).

- **Language — no winner.** Swift and Rust land in the same ballpark; which is ahead flips by query type, and the gaps are the size of the differences between the two implementations and of the noise. Bounds-checked Swift costs roughly 5–30% over unchecked Swift; in Rust the same gap is 0–8%.
- **Scoring — best-alignment is affordable.** It costs about 1.8–2.5× greedy on 1–2 letter queries, and still fits under 1 ms at the median on the real corpus.
- **Prefilter — keep it.** 4–5× faster on 3+ letter queries on the real corpus, about 2× on 2 letters, little on 1 letter.
- **Scale — a full scan does not survive 500,000 names.** Every query is over 1 ms there in both languages, so growth needs narrowing, a hot tier or threads, not a different language.
- **Tail — thin margin at 1 ms.** On the real corpus the heaviest 2-letter query reached 1.0–1.3 ms at p99 under load in some runs. Nothing systematic exceeded 2 ms.
- **`nucleo` off the shelf** was about 1.7–4× slower than the hand-written scorer here (different scoring and settings, so a rough reference only).

**Consequences (working decisions):** all Swift; best-alignment scoring; flat arena with the bitmap prefilter; hot tier and narrowing kept in the design for tail latency and growth. Engine budget set to p99 ≤ 2 ms, with ≤ 1 ms as the median goal.

## 13. Build decisions taken on 27–28 Nov 2026

Provisional prototype findings (in-process timings, one partial run): ⌥Space registers; a pre-created panel shows in about 4–5 ms; the non-activating panel with custom-drawn rows was fastest per keystroke (about 5 ms median at typing pace, against a 4 ms goal). The engine is about 0.1 ms over the app list; the time is in the text field and drawing.

Defaults chosen for the real app (change any of them):
- **Panel:** non-activating, pre-created, custom-drawn rows.
- **More results without more height:** the window keeps a fixed number of visible rows; the engine returns up to 50 and the list scrolls as the selection moves, with a small position indicator. Like a macOS overlay scroller, the indicator shows only while the list scrolls (the wheel, or the selection carrying the window off the first page) and fades about 0.8 s after the last scroll; at rest, or with new results, there is none.
- **Learning (implicit, from picks):** if you type "ch", arrow down and pick Google Chrome, that pick is remembered for "ch". After the same pick twice running it becomes the top result for that query; before that it gets a growing boost. Weaker boosts carry to neighbouring queries ("c", "chr"). Recent and frequent use breaks ties and fades with a 30-day half-life. A "Forget" action undoes a learned pick.
- **Apps and files** share the matcher but have separate tuning; apps rank ahead of files on equal scores.
- **Files:** match on the name; modified date orders files with no history.
- **Typo tolerance:** none for now.
- **Held for your say-so:** weather (sends a location to a service), AI answers inside the launcher (API keys), auto-paste from clipboard history (Accessibility permission).

## 14. The bar: a considered piece of Mac software

Every feature is reviewed against this list before it counts as done.

- **Standard behaviours work where a Mac user expects them:** ⌘, opens Settings, ⌘Q quits, ⌘W closes windows, Escape backs out one level, standard text editing keys work in the search field (⌥←, ⌘A, ⌘Z, emoji picker, dictation, input methods).
- **A real Settings window** in the system style (toolbar tabs, native controls, changes apply immediately, no Save button), with a recorder control for the hotkey.
- **Looks native at rest and in motion:** system materials and concentric corner radii, light and dark appearance, accent colour respected, animations short and interruptible, never blocking input.
  - Showing is instant; hiding (Escape, an action that dismisses, a click elsewhere) fades the panel out over 0.12 s (audit P7). A show during the fade ends it at once, and with Reduce Motion the panel simply goes.
  - The search field's caret is the accent: the system accent colour in the System themes, a brand theme's own accent (a theme file with no caret colour takes its accent too).
- **Accessibility: out of scope** (your call, 28 Nov): no VoiceOver work. Keyboard-only operation stays, since that is the product.
- **Trustworthy:** asks for a permission only at the moment it is needed and explains why; works with a folder denied; destructive actions confirm; nothing leaves the Mac without it being obvious; clipboard history is off until enabled and skips password managers.
- **Quiet:** no Dock icon, small memory and energy footprint when idle, launches at login only if asked, never steals focus.
- **Finished details:** a proper app icon and menu-bar glyph, an About window, helpful empty and error states, first-run that sets the hotkey and folders in under a minute, sensible defaults so Settings is optional.
- **Fast as a feature:** the latency targets in §3 are checked from real key presses on every change.

## 15. Ask mode — the Claude and Gemini interface (concept, not built)

Handing a prompt to an AI app is a different act from finding a thing, so the panel changes character instead of showing one more row.

- **Entering:** ⌘Return on any typed text, or Tab on a file → "Ask Claude about this". A dedicated key (for example typing `?` first) is an option.
- **The panel morphs:** the search field becomes a multi-line prompt field that grows up to a few lines; the result rows are replaced by a compact strip. The transition is one short animation that never blocks typing.
- **Which assistant is unmistakable:** the assistant's own app icon sits at the left of the field, and the caret, selection and a thin border glow take that assistant's accent (clay orange for Claude, Gemini's blue-violet). Tab or ⌥←/→ switches assistant, and the accent cross-fades.
- **Attachments as chips:** a file or folder picked in the finder rides along as a chip under the field; more can be added by going back to search (⇧Tab) and pressing a key on another result.
- **Honest affordance:** the hint line says what Return will do — "Return opens Claude with this prompt filled in" — because Claude prefills and does not send. For Gemini, until a prompt link is confirmed: "Return opens a new Gemini chat; your prompt is on the clipboard".
- **Recent prompts** appear below the field while it is empty and are searchable.
- **Later, if wanted:** answers streamed into the panel itself (needs API keys or the command-line tools; held for your say-so).

## 16. Search engines as a mode (designed 28 Nov, to build after wave 2)

Searching a site is the one result where what you type after the name *is* the point, so it gets its own state instead of looking like one more row.

**Discovering it**
- Typing the start of an engine's name or keyword shows the engine itself as a row ("eBay", subtitle "Search eBay"), with a **Tab ⇥** hint on the right where the ⌘-number usually sits.
- The "Search Google for “…”" fallback row under every query carries the same Tab hint.

**Entering it**
- Keyword plus space (`ebay lego`, `w cats`), or Tab on an engine row or a fallback row.
- The search field gains a **token at its left edge**: the engine's tile and name ("eBay ›"). The rest of the field is the query, and the placeholder reads "Search eBay".
- A thin accent in the engine's colour on the caret and the field border makes the mode unmistakable. Tab on a fallback row carries the text already typed into the mode.

**In the mode**
- First row: "Search eBay for “lego”", with a ↩ hint.
- Below it, recent searches on that engine, stored only on this Mac and clearable.
- Live suggestions from the site are **off by default**, per engine, because turning them on sends each keystroke to that site; the setting says so.
- Tab on the submit row: Search with… (another engine, same text), Copy Link.

**Leaving it**
- Backspace in an empty query removes the token.
- Escape leaves the mode, and a second Escape hides the panel.
- Return opens the result in the default browser, records the search and dismisses.

**Tiles**
- Generated locally: a rounded tile in the engine's colour with a one- or two-letter monogram.
- No network and no logos. Fetching real site icons may come later as an opt-in.

**Default engines** (keyword in brackets)
- Google [g], Wikipedia [w], eBay [ebay], Amazon [a], AliExpress [ali]
- YouTube [yt], Google Maps [maps], Google Images [img], Google Translate [tr]
- GitHub [gh], Stack Overflow [so], DuckDuckGo [ddg], Wolfram Alpha [wa], IMDb [imdb], Reddit [r]
- Added: Hacker News [hn], MDN [mdn], Etsy [etsy], Bing [bing]

A single-letter keyword only triggers with a space and at least one more character, and an app whose name starts with the typed text still ranks first.

**Index & Keywords window (⌥⌘I, also "Manage Index…" in the menu bar)**
- **Folders:** the file index (wave 2).
- **Search Engines:** table of enabled, tile, name, keyword, URL template with `{searchTerms}`.
  - Add and Edit open a sheet that previews the URL for a sample query and validates it.
  - Restore Defaults, choice of fallback engine(s) (default Google), per-engine suggestions switch.
  - Restore Defaults never leaves a shipped engine without a keyword: it gets its own if free, else keeps the one it had if still free, else the first free variant ("w2"); engines the user added and feature keywords keep theirs. One line under the table says what happened ("“w” is used by My Wiki, so Wikipedia keeps “wiki”.").
  - Clear Search History.
- **Keywords:** every feature keyword in one table, editable: `:` emoji, `=` maths, `ask` / `claude` / `gemini`, `clip`, `running` / `quit` / `switch`, plus engine keywords. Clashes are shown inline and refused.
  - Clashes are checked against keywords as they are now: a feature renamed or switched off frees its old word, so an engine can take "quit" once Quit is "close". A shipped feature word stays held while its module is not loaded.
  - Restore Defaults on this table leaves a feature on its changed word when another now holds its default, and its row says by whom.
  - This needs one Core addition: user keyword overrides in Settings, applied when the router is rebuilt.

## 17. Roadmap to "feels like Apple made it" (28 Nov)

Each stage ends with: clean build, full tests, off-screen renders reviewed against Apple's Human Interface Guidelines, a signed copy in `dist/`, a jj change, and you using it. Your timing log and bug reports feed the next stage.

1. **Finish wave 2 (running).** File search, learning, web search, clipboard history, Unicode matching.
2. **Wave 3: input and search.**
   - Fix ⌘, and add ⌥⌘I by catching ⌘-chords as keys arrive.
   - Search-engine mode (§16) and the Index & Keywords window with editable keywords.
3. **Wave 4: design pass, one designer's eye over everything.**
   - **Audit:** every state of the panel and every Settings pane rendered off-screen and compared with system apps: spacing on an 8-pt grid, SF Pro sizes and weights, SF Symbols, concentric corner radii, system materials, light and dark, accent colour.
   - **Window and Settings:** Settings rebuilt in the macOS Settings style (sidebar or toolbar per pane count, grouped forms, standard controls, sentence-case labels).
   - **Motion:** short, interruptible animations for show and hide, the search-engine token and the result list.
   - **Identity:** app icon (Icon Composer), menu-bar glyph, About window.
   - **First run:** a three-step welcome covering shortcut, folders and theme, done in under a minute.
4. **Wave 5: ask mode (§15).** Claude and Gemini get their own panel state.
5. **Living with it.** A week of your real use; fix what you notice; tune ranking from the learning data and latency from the timing log.

Ground rules for every wave:
- No automated runs that put windows on your screen.
- Agents never execute real system actions.
- Each wave has at most about ten agents, reviewed by at least one independent reader.
- Anything only a human can check is listed when the wave hands over.

## 18. Decisions, 28 Nov (from the design audit's open questions)

- **Icon:** concept A, Chain (`design/icon/concepts/A-chain`), with the bead-chain menu-bar glyph.
- **Settings:** classic toolbar-tab Settings window, plus a separate **Index & Keywords** window on ⌥⌘I (Folders, Search Engines, Keywords). This overrides DESIGN.md 6.1's single sidebar window.
- **Material:** both. The System themes offer Liquid Glass *and* classic vibrancy as a choice in Settings > General ("Panel material"). Vibrancy is the default (owner, 29 Nov, after comparing both on screen with LaunchBar): frosted, with solid high-contrast text. Glass stays a choice.
- **Default theme:** System (follows light and dark and the accent colour).
- **Grouped forms (audit H2):** SwiftUI `Form` with `.formStyle(.grouped)` hosted in AppKit, for the most native look (my call).
- **Metrics (audit H5):** accept DESIGN.md's recalled metrics now (width 680, 22 pt field, 15 pt titles, 44 pt rows) and retune by eye after you've used it (my call).

## 19. Row style: LaunchBar, not Alfred (owner, 28 Nov)

The owner prefers LaunchBar's clean list to Alfred's two-line rows: "I do not want to see the file paths for entries like applications. It is messy." Reference: LaunchBar's panel showing "Chess" for the query "CH".

- **Single-line rows by default:** icon plus title. Apps show no subtitle and no path.
- **Secondary text only where it carries information,** dimmed and trailing or in place of a subtitle:
  - a file's parent folder name (not its path), shown only when two results share a name or when the item is a file;
  - an answer's expression;
  - an engine's "Search …".
- **A chevron (›) on rows that can be browsed into** (folders, items with sub-items), and on action rows that open a further list (Open With…, Search With…, Choose Skin Tone…), as on a menu item with a submenu.
- **Thin inset separators between rows,** a full-width rounded selection in the accent colour, and a larger icon (about 32 pt) for a calm, airy list.
- **No ⌘-digit hints drawn on every row.** ⌘1–9 still work; showing the hints becomes an option.
- **Header: LaunchBar style (owner chose it, 28 Nov).** The top of the panel shows the selected item's large icon and name, with what you typed right-aligned in small capitals ("CH").
  - Typing still goes to a real, invisible field, so editing, paste, input methods and dictation keep working.
  - Before anything is typed, or with no results, the header shows the placeholder "Monocle" or "No Results".
  - In modes that are about the text itself (search-engine scope, ask mode, maths, clipboard filter, browsing a folder) the header turns into a visible text field. The engine token sits at its left and the answer or submit row sits under it.
  - Arrowing through rows updates the header immediately; it must not add measurable keystroke cost.

This applies in wave 4's design pass. Where DESIGN.md's row anatomy conflicts, this section wins.

## 20. Instant Send: act on what's selected (owner, 28 Nov; LaunchBar's feature)

**Gesture.** In any app, select something, then **press and hold** the Monocle shortcut (about 0.3 s). A short tap still opens the launcher as usual.

**What gets picked up**, in order:
1. **Finder:** the selected file(s) and folder(s). This uses Apple Events, so macOS asks once, "Monocle wants to control Finder".
2. **Other apps, opt-in:** the selected text. This needs the Accessibility permission, so it is off until switched on in Settings, which explains why.
3. **Nothing selected:** the launcher opens normally.

**The panel in Instant Send state** (LaunchBar style, see §19):
- The header shows the picked-up item (its icon and name, or "3 items", or the first words of the text) with an accent "send" badge on the right.
- **Tab** lists the item's actions right away: Open, Open With…, Quick Look, Show in Finder, Copy Path, Move to Trash…, Send to Claude…
- **Typing** searches for where to send it, among apps, folders and actions. "pre" ↩ opens the file in Preview, and a folder moves or copies it there after a confirmation. "claude" ↩ hands it to Claude. "w" plus text-mode searches Wikipedia for selected text.
- **Ranking with text held:** for an abbreviation (up to 3 characters), the rows that take the text as their query (an enabled engine's own row, Claude) come before apps whose names merely match, so "w" offers Wikipedia before WhatsApp. A learned override wins (an app picked twice running for exactly that text, §13), and so does an inline answer; one pick alone is only a boost and does not. A send to a row this rule put first is not learned, so sending text to Wikipedia with "w" never makes a bare "w" mean Wikipedia. Longer text is ranked by its text score as usual. With files held the order is unchanged.
- **Escape** drops the item and returns to the normal launcher; Escape again hides the panel.

**Rules**
- Never read the selection without the hold gesture.
- Never keep it after the panel closes.
- Never send it anywhere without a deliberate Return.
- The hold detection adds nothing to a normal tap's show latency (§3 row 1).

**Build plan**
- A standalone `SelectionKit` now, in parallel: hold detection, frontmost-app, Finder selection through Apple Events, and Accessibility selected text, all behind protocols with fakes.
- The panel state and the "send to" target matching in the next app wave, after wave 3's interfaces settle.

## 21. Ask mode decisions (owner, 28 Nov)

The ask-mode mockups (`design/ask-mockups`) are approved, with one change: **use the installed Claude and Gemini apps' real icons** (read from their bundles at run time), not the generic C/G tiles. The rest is accepted as proposed:
- ⌥Return switches assistant.
- Escape returns to search with the text kept.
- Backspace in an empty field removes the last chip.
- The prompt text is 17 pt.
- Gemini's hint states the clipboard step honestly.
- **Correction at merge (honesty, §14):** when files are attached for Claude, no confirmed route carries both the prompt and the files. In that case Return opens Cowork with the files and puts the prompt on the clipboard, and the hint must say so: "Return opens Claude with the files · your prompt is on the clipboard". It must not say "with this filled in".

## 22. Excluded folders (owner, 28 Nov)

Besides choosing which folders are indexed, you can **exclude specific folders inside them** (for example ~/Documents/Archive or ~/Downloads/Old Installers).
- **Where:** an "Excluded folders" section in Index & Keywords > Folders, with Add… (folder picker) and Remove, listing each path with how many entries it hides.
- **Counts while the window is open:** the page redraws whenever the index reports a change. A new exclusion shows "Counting…" until its number arrives, and a removed one loses its row at once. Counting runs off the main thread once changes pause for about 250 ms, so typing in the launcher never waits on it. A count is taken from the index's list just before the folder's entries leave it. Nothing inside an excluded folder is indexed or read afterwards (its file-system events are dropped), so later changes inside it do not change its count. A folder the index did not hold when it was excluded shows no count.
- **From the launcher:** Tab on a folder result offers "Exclude from Index", which asks first. A folder's own excluded state shows in Tab as "Include in Index".
- **Effect:** excluded folders and everything under them leave the index immediately, through a reconciling rescan, and stay out across relaunches and file-system events. Excluding takes precedence over including.
- **Storage:** Settings `exclusions.excludedFolders` holds tilde-abbreviated paths; the existing name and pattern rules stay as they are.

## 23. Keyboard, LaunchBar-style (owner, 28 Nov)
- **→ on a folder row goes into it** (the row's › chevron promises this); **← goes up a level**, selecting the folder just left. Both only with the caret at the end of the text, so the arrows still edit text. Backspace over a "/" still goes up too.
- **Space is a key for the selected item, not for the text** (owner): on a file or folder it toggles Quick Look. It types a space only where one means something: after a keyword that takes one (`claude`, `ebay`, `quit`, `emoji`), in text that already has a space or starts like a calculation or an amount (`100 usd in eur`), inside a search scope, in ask mode and in the action list. Multi-word file names are found without spaces (the matcher is subsequence). ⌘Y toggles Quick Look too.
- **Tab toggles the action list** (owner): Tab on a result opens its actions; Tab in any action list, nested or not, goes straight back to the results as they were (text, selection, scroll). Shift-Tab and Escape still go back one level.
- **Quick Look keeps the launcher open** (owner): the preview floats beside it without taking the keyboard; the arrows move it to the next row (a row that is not a file closes it), Space or ⌘Y closes it, Escape closes it before hiding the launcher, and hiding the launcher closes it. The Tab list's Quick Look does the same.
- **Hiding gives the keyboard back at once:** the panel orders out when the hide starts and its content fades in a window that cannot be key, so keys typed during the 0.12 s fade reach the app behind.
- **Tab on a file: the actions, then the other apps that open it inline** ("Open with Pixelmator"), replacing the Open With… row (owner's choice). The default app is not repeated: Open is its row. Typing filters them like any action. The app lookup runs only when the list is shown, never for Return. Folders keep Open With….

## 24. Wave 6: chosen by Monocle's own product pass (29 Nov)
The owner asked for ideas without guiding each one. A research workflow surveyed LaunchBar, Alfred, Raycast, Spotlight, Quicksilver and Butler and audited Monocle's gaps (103 raw ideas → 49 merged), three judges scored them (daily value to the owner, risk in this codebase, coherence), and a product pass chose the wave. Full designs, acceptance criteria, what was deferred and what was skipped: design/WAVE6.md.
- **A. Filing:** Move to… / Copy to… / Make Alias in… on file rows, learned destinations, clash handling, Undo (⌘Z).
- **B. Held text:** Instant Calculate in the header, text transforms + Large Type, prompt templates for Claude/Gemini.
- **C. Panel state:** notices (failure with a fix row, success with Undo), helpful No Results, recent items in the empty field, the last input kept for a while, hand-assigned abbreviations, Tab-toggle completeness.
- **D. New sources:** developer projects (git repos → Claude Code / Xcode / editor), Shortcuts as items and send targets.
- **E. Infrastructure:** a stable signing identity by default (grants survive rebuilds), "a newer build is in dist/ → Relaunch to Update" (the owner runs Monocle from dist/, so nothing is copied to /Applications), What's New line, first-keystroke safety (keys that reach the panel before its field is ready are kept; Option still held from ⌥Space does not turn "s" into "ß").
- **Built: the notice seam (C, first).** An action may return `.notice(ActionNotice)`: style (success/failure), a one-sentence message, an optional symbol, fix and undo. A failure keeps the panel open on top of the list it came from, shakes the row (2 cycles, 6 pt, 0.25 s; not with Reduce Motion) and, with a fix, shows the message in red under the header's name and the fix as the one row ending in › (Return runs it; Escape goes back). `.failed(String)` is a failure without a fix: its message stays the one row, as before, and the header does not repeat it. A success records the pick, brings the results up to date and shows the message dimmed under the name; with an undo, the undo is the one row (titled by the undo action, "Undo Move", with ⌘Z drawn as its hint in every theme), and ⌘Z (routed by `PanelChord.noticeUndo` only while it is offered; otherwise ⌘Z is the field's undo) or Return runs it once within 6 s (`ActionNotice.undoWindow`, checked against the controller's clock and taken down by an injectable timer) or until the panel hides; without an undo a success may offer a fix as its one row instead ("Copy Result"). Any later action's outcome takes a stale notice down. Fixes and undos run on the original item and are never learned. The next text change ends any notice and searches the new text in the results.
- **Built: filing (A).** Tab on a file or folder lists, after Show in Finder, Move to…, Copy to… and Make Alias in… (›). Each opens a list titled as a sentence ('Move “Report.pdf” to…') of the indexed folders, the 8 most recently filed into first (learned only once a filing is done, as picks of the folder under 'monocle.dest', which also counts as use of that folder; nothing about the file), the rest by name; never the folder the item is in, nor a folder itself or anything inside it. Typing filters it; the header reads 'Report.pdf → Move to → Invoices' for the selected row; → shows a destination's subfolders, ← goes back; two destinations of the same name show their parent dimmed. Return files at once. A name already there (whatever its case on a disk that ignores case) offers Replace “…” (the old one goes to the Trash), Keep Both (Finder's 'a 2.txt', 'Foo 2.app', 'My.Project 2', 'a.txt alias 2') or Stop. Items already in the folder stay put; two items of the same name are refused. Success is a notice ('Moved to Invoices') with Undo (⌘Z, 6 s): a move goes back, a copy or alias goes to the Trash, a replaced item comes back. Failures: 'Invoices is read-only' and '“Locked” is read-only, so “a.txt” can’t be moved out of it' (Show in Finder as the fix), 'Not enough space', 'no longer there'. A copy over 50 MB or of more than 200 items, and a move to another disk, run off the main thread: the notice says 'Copying to Invoices', then 'Copying 3 of 7 · 42%' (`ActionContext.updateNotice`), then the success with its Undo or the failure; a failure that arrives after the notice went shows the next time the panel opens, a late success does not. A move updates the file index at once. Instant Send's folder rows offer Move / Copy / Make Alias (each asks first); ⌘Return moves at once, ⌥Return copies, ⌘⌥Return makes an alias (never in ask mode). Cost: the list is built when it opens, linear in the indexed folders: 0.14 s optimized for 50,000 (a few thousand: a few ms); a keystroke in it is the matcher's top-50 query, as for files. The log names no file. Not yet: ⌘/⌥Return on folder rows inside the subject's own Tab list; undoing a move to another disk runs on the main thread.
- **Built: Instant Calculate (B).** Held text that is a calculation ("1,299 * 0.8", "5 km in mi", an amount alone such as "45 usd", converted into the region's currency from cached rates only) is answered once when it is picked up: the header reads "= 1,039.2" with the held text dimmed under it, and the answer is the first, selected row ("1,299 * 0.8 · Return copies"; rates older than a day are dated). Return copies it; Tab offers Copy Result, Copy Without Formatting and Copy Expression and Result. A lone number, words, text over 200 characters, a date or phone number written with hyphens or slashes ("2026-11-29", "555-1234") and a lone percentage get no answer; nor do numbers joined by one unspaced hyphen or slash ("10/4", "100-20": in a page a date or a range), while "10 / 4" is a sum. While the field is empty the header has no Send badge (Return copies); once a destination is typed, and in the Tab list, it shows the held text again. Units keep CalcKit's formatting ("3.106855961 mi", where the design said "3.11 mi": owner to decide whether CalcKit rounds units).
- **Built: text transforms and Large Type (B, kits/TextKit).** The held text's Tab list: Copy · the answer's copies · prompt templates · Ask Claude · UPPERCASE, lowercase, Title Case, camelCase / snake_case / kebab-case (2–8 words), Trim Whitespace, Sort Lines, Remove Duplicate Lines, URL and Base64 Encode / Decode, Pretty-Print / Minify JSON, Count, SHA-256 Hash (only those that would change the text, so held "hello" has no URL Encode and already-minified JSON no Minify JSON; each row shows its result; text over 10,000 characters gets no transforms) · Large Type · Speak · Save as Text File… · the engines. Typing filters ("upper", "json", "b64"). Return copies the result and hides; ⌥Return does the same (no replace). Large Type: SF Pro Rounded Semibold sized to 80 % of the screen's width in up to four lines (or one per line break, so a short list stays large), a paragraph that needs more drawn small, cut text ending in "…", white on 70 % black; any key, a click or the launcher showing again closes it. Speak uses the system voice and stops when the launcher shows again.
- **Built: prompt templates (B).** While text or files are held, typing part of a template's name ("sum", "err", "fix") offers "Summarise with Claude" and the like, before apps for up to three characters (SPEC 20's rule) and never learned. Return hands over the filled prompt by ask mode's routes: Claude with text prefilled; Claude with files opens Cowork with the prompt on the clipboard (the row says so); Gemini puts it on the clipboard and opens a new chat. Six built-ins (Summarise, Explain, Explain This Error, Fix Grammar, Translate to {lang}, Review This Code); placeholders {text}, {app}, {lang}. Settings > Features > Assistants: a Prompts table (Name, Template with multi-line cells, Takes and Assistant as pop-up menus: Text/Files/Both, Claude/Gemini; a Gemini template takes text only), "Translate into" (empty: the Mac's language) and Restore Defaults…. ⌥Return on a template row (or its Tab-list row) sends the same prompt to the other assistant (merge, through `ActionContext.modifiers`): only when that one is installed ("Gemini is not installed" otherwise), and never files to Gemini ("Only Claude takes files"). Not yet: Tab → Edit in Ask Mode (waits on the Tab rule for subjects), group headers in the list.
- **Built: helpful No Results (C).** Text that finds nothing real (no row above the fallback searches) gets, once it has stood (the settle delay) and never per keystroke, the providers' no-match rows under the fallbacks (`Provider.noMatchRows`, `PinLevel.noMatch`): Claude's Ask row (Tab enters ask mode) and at most one honest reason, "Files aren’t searched · Turn on in Settings…" (opens Index & Keywords > Folders), "<Folder> isn’t readable · Open Privacy Settings…" (Files and Folders pane, through `host.openURL`) or "Still indexing · 12,400 files so far" (no action). Not in a scope, under an exclusive keyword, with a subject, or under text that reads as maths. With only these rows the header says No Results. Index changes and late rows keep them up to date. A hold that macOS refuses Finder's selection (-1743) presents a failure notice, "Monocle can’t read Finder’s selection", with "Allow in Privacy & Security…"; the denial is remembered in memory and `Settings.instantSend.lastFinderDenial`, so a later hold that times out says the same, and a Finder read that works clears it. `Wave6KeystrokeCostTests` types the same keys with and without 200 abbreviations, the maths gate, recents and kept input: within 2% (plus a 4 µs floor) for queries with results.
- **Built: the last input kept for a while (C).** Settings > General > Search field > Keep what you typed: Never / For 30 seconds (default) / For 2 minutes / Always (`keepInput`). Hiding from the results leaves text, scope, rows, selection and scroll in place (not from ask mode, an action list or with a subject); `PanelController.show` calls `willShow()`, which shows it all selected (typing replaces it, Return repeats the row) or, past the window, the empty field; a wall-clock timer also empties it while hidden, and changing the setting while input is kept applies at once, counted from the hide (Never ends it). ↑ in the empty field with nothing selected recalls the last text a Return or pick came from; ↑ again walks back through the last 10 (memory only), ↓ forward, ↓ on the newest returns the arrows to the list. Tab completeness: Tab again on a scope Tab entered, before anything is typed, goes back to the results as they were; Tab in nested lists, the subject's list and notice lists goes back to the results.
- **Built: recent items on the empty field (C).** Settings > General > Show recent items when nothing is typed (`showRecentItems`, on). Made at hide time from the ranker's use (`Ranker.recentItemIDs`, `Provider.recentItem`): up to 6 distinct items, newest first, dimmed (secondary title, icon at 85 %) under "Monocle" with a "Recent" line; files that no longer exist are dropped; never clipboard entries, answers, prompts or reasons; a web search shows as its engine. Nothing is selected: Return, Tab, Space and → do nothing until ↓ (or a click, the pointer, ⌘-digit) picks a row. Kept input wins; not with a subject. Made again when a provider's index changes or the learning store loads at launch, while the field is empty and no row is picked, so a file's row appears once its index has it. A pick from them counts as use only (`PickEvent.fromRecents`); Tab offers Remove from Recents, which forgets the use only (`LearningStore.forgetUsage`): what was typed to find the item still finds it. Not as designed: "Recent" is the header's line rather than a section header over the rows, and a web search's row (its engine) enters the engine's scope on Tab, so it has no Remove from Recents.
- **Built: hand-assigned abbreviations and action search words (C).** Tab > Assign Abbreviation… (textformat.abc, beside Forget; not for clipboard, answers, text, prompts, fallback searches or a held subject): the field becomes the input ("Abbreviation for Downloads", `Action.takesText`, `ActionContext.input`), Return saves it ("Typing “ff” now opens Downloads") or shows a failure notice. An existing one shows "Abbreviation: ff" with Change… (the field starts with it, selected; `Action.initialInput`) and Remove. Rules: 1–12 characters, no spaces, folded as the matcher folds; clashes with keywords (“w” is Wikipedia’s keyword), keywords that take no space, reserved prefixes, other abbreviations and text the calculator reads as a sum (“1+1” is a calculation) are refused through `KeywordCatalog`; keywords cannot be renamed onto an abbreviation, nor an engine in the engine table given one. Text that is exactly one pins its item first (`PinLevel.abbreviation`, above learned picks; the design's "below inline answers" cannot hold with learned above answers, so sums are refused instead and answers keep winning), whether or not its name matches; prefixes do not count. Stored in `<storage>/abbreviations.json` (`AbbreviationStore`, local only); Forget Everything keeps them (its text says so). Index & Keywords > Keywords has an Abbreviations section: icon, title, the abbreviation edited in place with the same check, and a minus button. Actions gain `searchWords` (Move to Trash: delete, remove, bin; Show in Finder: reveal, finder, show, locate; Copy Path: path; Get Info: info, inspector; Quick Look: preview, peek; Open in Terminal: shell; Claude Code: cc, claude): the action list matches the title or any word and draws the title.
- **Built: developer projects (D).** FileIndexKit flags a folder while listing it when it holds a `.git` folder or file (a worktree or submodule), never reading inside `.git`; the flag is a persisted column (snapshot version 2, so an old snapshot is crawled once), and a `.git` made or removed relists its folder. MonocleProjects (kind `project`, ranked just above folders) lists those folders plus the repositories in Settings > Projects > Project folders (default ~/Developer, ~/dev, ~/Projects, ~/src, ~/code, looked into two levels deep off the main thread at launch and on show, at most once a minute), so projects work with file search off; the plain folder row of a project is left out of search (not of folder listings). The branch (or a detached HEAD's short hash) is drawn dimmed and trailing, read from HEAD only for rows on screen, off the main thread (the draw answers from memory and the rows are drawn again when a branch arrives or changes), and checked once per show against HEAD's date. Two visible projects with one name show their folder before the branch ("work · main"). Return opens in "Open projects in" (Automatic, or Claude Code / Xcode / VS Code / Zed / Finder, listing only what is installed; Automatic is Claude Code when Claude is installed, else Finder; a chosen app since removed falls back to Finder); `cc` and a space enters the "Claude Code" scope, where Return always starts a session. "Claude Code" is HandoffKit's `claude://code/new?folder=` route (the Claude app's Code session), not the `claude` CLI in Terminal. Tab: Start Claude Code Session, Open in Xcode (with a workspace, project or Package.swift at the top), Open in VS Code / Zed (when installed), Open in Terminal, Show in Finder, Copy Path, Copy Branch Name, Open Remote in Browser (origin as https, hidden without one), Browse Into, then a folder's own actions (Open With, Quick Look, Get Info, Copy, Send to Claude, Ask Claude about this, Exclude from Index…, Move to Trash), each listed once; → browses the folder.
- **Built: Shortcuts (D).** MonocleShortcuts lists the library with `shortcuts list --show-identifiers` off the main thread at launch and on show (at most once a minute; no tool, no rows); rows (kind `shortcut`, just below apps, the Shortcuts app's icon) are found by name and in the `sc` scope ("Shortcuts"). Return runs `shortcuts run <uuid>` in a background process (60 s timeout) and hides the panel; a failure is a row on the next show (since the merge review, a run started from the launcher reports it as the launcher's notice instead: see Wave 6 as merged) ("“Resize Images” failed", why dimmed and trailing, e.g. "Timed out after 60 seconds"; Return opens it in Shortcuts), gone on the one after (when the panel was opened again during the run, also on that show). Tab: Run, Run and Copy Result, Run with Clipboard as Input, Edit in Shortcuts, Copy Name. A text result is offered as a row (Return copies it) only while the panel was opened again during the run; only Run and Copy Result asks for the result as plain text, other runs take it in its own type and keep it only when it is UTF-8 text. With Instant Send's files or text held, Return on a shortcut runs it with them as input (text through a 0600 file in a private 0700 folder under the temporary directory, removed when the run ends); never raised by the text rule.
- **Built: stable signing (E).** `scripts/make_app.sh` signs with, in order: the SHA-1 in `app/.signing-identity` (local, gitignored), used only if it is a whole 40-digit hash that `security find-identity -v -p codesigning` lists; `$MONOCLE_SIGN_IDENTITY`; the keychain's "Monocle Local Signing" identity, found by name; else ad hoc with the warning "Signing ad hoc: macOS will forget Monocle's permissions after this build. Run scripts/make_signing_identity.sh once." (`--print-identity` shows the choice and exits). `scripts/make_signing_identity.sh`, run once by the owner, makes that self-signed code-signing certificate with openssl (`-legacy` PKCS#12 for an OpenSSL 3), imports it into the login keychain for codesign, trusts it for code signing and writes its SHA-1 to that file; `--dry-run` prints every step and runs none. CFBundleVersion is a counter in `app/.build-number` (gitignored), one higher every build (`--next-build-number` takes one and exits). The bundle is assembled and signed under `build/.staging/` and moved into place in one rename, so a watching Monocle never sees it half written; copy it into dist/ the same way (ditto to a temporary name, then mv).
- **Built: Relaunch to Update (E).** At every show (before the first frame) and when the status menu opens, three `stat`s of the running bundle on disk (Info.plist, `_CodeSignature/CodeResources`, the executable); Info.plist is read only when it changed. A higher CFBundleVersion than the running one's is offered once the bundle is whole (signed, executable present) and its files have not changed for 2 s: the status menu has "Relaunch to Update (build N)" under About, and the idle header reads "Build N is ready. Choose Relaunch to Update in the menu bar." under "Monocle". It is a line, not a row, so Return on the empty field still does nothing. Relaunching starts /bin/sh in its own session with no open files and only PATH and HOME; it puts a waiter in the background (adopted by launchd) that waits for this process to exit (a second copy would quit at once, InstanceGuard), then `open -n` the same bundle path, and Monocle quits. If the helper cannot start, Monocle keeps running and says so in an alert. Nothing is copied: the owner runs Monocle from dist/. A Monocle started from Terminal comes back through Launch Services, so its log no longer goes to that Terminal.
- **Built: What's New (E).** `app/WHATSNEW.md` (a `## ` section per release, newest first, `- ` bullets) is copied into Resources. When the newest section differs from the one last seen (`Settings.lastSeenWhatsNew`, a fingerprint of its heading and first 6 bullets), the idle header reads "New: <first bullet>" under "Monocle" (the update line takes its place while a build waits). It counts as seen once the idle header has drawn it and the panel hides; a show that opens on other text or becomes an Instant Send hold leaves it for the next. Rebuilds that leave the file alone show nothing; a first launch, or a section with no bullet, only records it. No ⌘I window.
- **Built: first-keystroke safety (E).** From a hotkey show whose chord has Option, while Option is still physically down (read at show time, then flags changes) and for 0.4 s at most, a key-down whose modifiers besides Shift are the chord's own (or what is left of them as they come up) is typed as its `charactersIgnoringModifiers` without them ("s", not "ß"; Shift and Caps Lock applied; device-dependent Option bits dropped); a key without Option also ends it. A modifier the chord lacks passes the key untouched (with ⌥Space, ⌥⌘I and ⌘, still work; with ⌥⌘Space a held ⌥⌘ plus "i" types "i"), arrows, Tab and Delete keep Option (Return and Enter lose it like a letter, since the merge gave Option-Return a meaning of its own: copy into a held folder, a template to the other assistant), and after 0.4 s a held Option types its characters. Keys that reach the key panel before its field is first responder (rare: the panel is pre-created) are held, up to 16 for 0.2 s, and replayed in order once it is; not during an Instant Send hold. Keys typed before the panel is key go to the app in front, as they should. Done in the panel's own `sendEvent`: no event monitor, no permission. The timing log counts both (`count.firstKeyRewritten`, `count.typeAheadReplayed` in the timing summary).
- **Wave 6 as merged (29 Nov).** The five streams were merged in one change on top of the seam, keeping every stream's behaviour; where two streams added the same kind of hook they became one (`ActionContext` carries `modifiers`, `updateNotice` and `input`; `Action` carries `distinguisher`, `sentence`, `browse`, `detail`, `searchWords`, `takesText`, `initialInput`; `InstantSendEnvironment` carries `filing`, `inputTarget`, `calculate` and `templateActions`; `PanelController.show` calls the launcher's `willShow()` and then the app's). Seams the streams left for the merge: ⌥Return hands Option to the action it runs (`LauncherController.optionReturn`), so a prompt template switches assistant, while a folder or project row or an action that opens a list (a held subject's folder target) still gets a plain Return and only `sendSelection` files at once (with files held, ⌘/⌥/⌘⌥Return now file into a project row as into a folder row, a project being a folder); a project row ("projects:<path>") counts what was learned for its folder row ("files:<path>") until it has picks of its own, Forget included, and projects take neighbour boosts as folders do; the one line under the idle "Monocle" is the relaunch hint, else What's New, else "Recent" over the recent items (it showed only "Recent" before, which hid E's lines whenever recent items were on), still with nothing selected, and an announcement the idle header drew counts as seen also when the hide keeps the input. Every Tab list (a file, a folder, a project, held text, held files) shows each row once, and "cc" and "sc" cannot be abbreviations. A failure that arrives while the panel is hidden shows on the next show over recent items or kept input, and Escape returns to them. After review: a Shortcut started from the launcher reports a failure as the run's launcher notice ('“Resize Images” failed: Timed out after 60 seconds', Return opens it in Shortcuts), so it shows on the next show over the recent items or the kept input like any late failure (it used to be an empty-field row, never seen when the next show opened on kept input); text results while the panel is open stay rows on the empty field. A repository is one recent row, its project, whether it was used as the folder or the project, and Remove from Recents on it forgets both uses. A project row's Tab list has Move to…, Copy to… and Make Alias in…, and a project Monocle moves is at its new place at once. Within the first-keystroke window a Return with the hotkey's Option still down is a plain Return. The Finder denial uses `present(notice:)`, which no longer counts What's New as seen. **For the owner:** whether Shortcuts' text results should become notices too; whether a project's first own pick should take over the folder's history (now) or add to it; whether CalcKit rounds units ("3.106855961 mi"); "Recent" as a header line rather than a section header; Replace Selection (below); and the on-screen checks each stream lists (Large Type, Speak and the Save panel; the branch drawn dimmed and the chevron; the rewritten Option keys and the relaunch helper; the signing identity, made once by the owner with `scripts/make_signing_identity.sh`).
- **Waiting for the owner:** Replace Selection (writing a result back into the app in front) is the auto-paste question of §13.

## 25. After wave 6
- **Built: a Clipboard History shortcut (owner, 29 Nov: "like LaunchBar has").** A second, optional global shortcut opens the launcher in the clipboard history: the same rows as typing "clip " (pinned first, then newest first, the first row selected; with nothing pinned that is the newest copy), under a "Clipboard History" token with the field empty for filtering. A copy made just before the press is the selected row: the panel shows the stored rows first and the show's own look at the pasteboard, after the first frame, adds it at the top and selects it (nothing is captured on the press-to-frame path). Pressed again while that view is up (filtered or not) it hides the panel; pressed over any other view it switches to the history in place; ⌥Space from it does what it always does (hides). Escape there hides in one key, and hiding from it keeps nothing, so the next ⌥Space opens on the empty field. A plain press: never Instant Send's hold, which reads only the launcher's chord. Settings > Features > Clipboard History > Keyboard shortcut: the launcher's recorder with a clear button (no shortcut); `Settings.clipboardHotkey`, absent = the default, "none" = cleared. Registered only while the history is on; turning it off releases it. The two shortcuts may not share a chord: each recorder refuses the other's saved chord whether or not it is registered (history off, chord held elsewhere), and the clipboard one also the launcher's working chord after a launch-time fallback ("That shortcut opens the launcher. Choose another one."). Cleared, the line under the label says how to get ⌘\ back (record it). A chord another app holds is said in red under the label ("⌘\ is in use by another app or by macOS. …"); a failed change keeps the chord that worked and writes it back, as the launcher's does. **Default ⌘\:** as in LaunchBar (owner, 29 Nov). The first default, ⌃⌥⌘V, also pasted into the selected text box on the owner's Mac; the cause was not found (perhaps another app reacting to that chord). While LaunchBar runs with ⌘\ itself, the Clipboard History field shows the chord as in use. Not verified on screen: that the second chord is delivered, the recorder as drawn in its pane, the token's look.
