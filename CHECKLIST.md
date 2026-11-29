# Monocle: hands-on checklist

About 15 minutes. Items are in the safest order: harmless first, then the ones that change
state, and the ones that log you out or restart last. Tick what works; for anything that
doesn't, a screenshot or a line is enough. The Terminal log shows what Monocle did.

Restart Monocle first so you are on the latest build (ask box fix, Space/⌘Y Quick Look):
Ctrl-C in the terminal, then run `~/dev/monocle/dist/Monocle.app/Contents/MacOS/Monocle` again.

Already confirmed: ⌥Space, ⌘, Settings, emoji, currency (`100 usd in eur`), Mute, Quick Look from Tab, glass speed.

## 1. New in this build
- [ ] `claude why is the sky blue`: the accent box sits around the prompt, with the hint line below it (it used to overlap).
- [ ] Same with `gemini hello`, in a light and a dark theme.
- [ ] Type part of a file name, press ↓ to a file, press **Space**: Quick Look opens. Space again (or Escape) closes it.
- [ ] Type `annual report` (with a space): the space is typed, no preview.
- [ ] Select a file row and press **⌘Y**: Quick Look opens without arrowing first.

## 2. Look and feel (harmless)
- [ ] Settings → General: switch Glass ↔ Vibrancy, and try each theme. Does anything look wrong or slow to appear?
- [ ] Scroll a long list (type `s`): rows scroll inside the fixed height.
- [ ] Tab on an app row: the action list shows; Escape returns to the same results.

## 3. Running apps (pick an app with nothing unsaved, e.g. Calculator or Chess)
- [ ] `running`: lists open apps.
- [ ] `switch calc` + Return: brings it forward.
- [ ] Tab on it → **Hide**: it hides.
- [ ] `quit calc` + Return: it quits. (Known: this quits without asking. Should it ask?)
- [ ] Reopen it, then Tab → **Force Quit**: you are asked first, then it quits.

## 4. Clipboard history
- [ ] Settings → Clipboard History: turn history on. Note any macOS privacy prompt (what it said).
- [ ] Copy two or three things, then type `clip`: they are listed, newest first; Return pastes or copies.
- [ ] Turn it off again if you don't want it kept.

## 5. Ask Gemini
- [ ] `gemini what's a good pasta recipe` + Return: Gemini opens a new chat and the prompt is on the clipboard (⌘V to paste). Is that acceptable, or too clunky?
- [ ] With a file selected in Finder, hold ⌥Space, Tab → Ask Claude about this: Claude opens with the file attached; the prompt is on the clipboard.

## 6. System commands (least to most disruptive)
- [ ] `dark mode` (Turn Dark Mode On or Off): toggles; run it again to restore.
- [ ] `screen saver`: starts; move the mouse to stop.
- [ ] `lock`: Lock Screen. Log back in.
- [ ] `sleep`: asks first? Then sleeps.
- [ ] Leave Restart, Shut Down, Log Out and Empty Trash for last, or skip them: only check that each **asks before doing anything** and that Cancel cancels.

## 7. Welcome window (fresh start)
Quit Monocle, then move the settings aside so it starts as if new:

```bash
mv ~/Library/Application\ Support/Monocle/settings.json ~/Library/Application\ Support/Monocle/settings.json.bak
```

- [ ] Start Monocle: the welcome window shows the shortcut, the theme, then file search and its folders.
- [ ] Nothing asks for permission before you click Done.

Then quit and put your settings back:

```bash
mv ~/Library/Application\ Support/Monocle/settings.json.bak ~/Library/Application\ Support/Monocle/settings.json
```
