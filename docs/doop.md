# Doop prototype

Doop (https://doop.design/c/q0gHAILYF0/proto) is the launcher's tool for prototyping screens and navigation.

## Rule

- Doop always reflects the screens as the app is built on `main`. It is pixel perfect and shows the app's complete layout, so it is the reference for what exists.
- New features are prototyped in Doop first. That prototype is the reference for the implementation.
- What Doop cannot reproduce is recorded in this file (see below), not left implicit.
- When a screen changes in the app, the Doop prototype changes in the same piece of work.

## How the reference is captured

Doop is built from real captures of the built app, not from memory of it. Build with `scripts/build.sh`, then capture with the proofs, which use scratch data folders:

- Theme screens: `build/Launcher.app/Contents/MacOS/Launcher --theme <id> --snapshot <dir>` (ids: `liquid-dark`, `daylight`, `quicksilver-classic`, `retro-phosphor`).
- Settings, all nine tabs and their alerts: `LAUNCHER_DATA_DIR`, `LAUNCHER_INDEX_DIRS` and `LAUNCHER_LOG_DIR` set to scratch folders, then `--settings-tabs-proof <dir>`.
- Modes (Search, Text, Leader, Emoji): `LAUNCHER_DATA_DIR` set to a scratch folder, then `--modes-proof <dir>`.
- Actions and the ⌘K menu: `--actions-proof <dir>` (it refuses to run while TextEdit is open).
- First run (five steps, dark and light) and the menu-bar menu's titles, shortcuts and Pause behaviour: `LAUNCHER_DATA_DIR` and `LAUNCHER_INDEX_DIRS` set to scratch folders, then `--first-run-proof <dir>`. The menu itself is not captured as a picture; the proof prints its items.
- The panel on screen over a dark and a white window, every mode, glass included, and the notice after Enter over the same windows: `LAUNCHER_DATA_DIR` set to a scratch folder, then `--contrast-proof <dir>` (Liquid Dark and Daylight; `--themes <id>` picks others).

Each proof writes PNG captures next to its log. The captures are the Before and After pictures for Doop, matched by window size, theme and state.

## What Doop cannot reproduce

These are known limits. Each is listed so a designer does not read a Doop mock-up as the app's real behaviour.

| Area | What the app does | Why Doop cannot reproduce it |
| --- | --- | --- |
| Fonts | The default theme uses the system font (`font_family = "system"`, SF Pro on macOS). The Quicksilver Classic theme uses Helvetica Neue, and the Retro Phosphor theme uses Menlo. The app also draws emoji with Apple Color Emoji. | Doop has no access to the macOS system font or to Apple Color Emoji. Mock-ups ask for the system font first (`-apple-system`), which only Safari draws; Chrome and Doop's own screenshots use the Inter web font, so glyph shapes, widths and line heights can differ. Text in Doop is checked by position, size and weight, not by glyph. Doop uses the app's weights by name (regular as 400, medium as 500, semibold as 600). Inter is a little wider and draws up to about 15% more ink than the system font at the same size and weight, so Doop's text can look slightly heavier than the app's. |
| Liquid Glass | On macOS 26 the glass themes draw each pane and result list as a Liquid Glass shape over a clear panel. On macOS 15 they use a plain system blur (`NSVisualEffectView`). | Doop cannot render the real Liquid Glass material or its refraction. Doop approximates each glass shape with a translucent fill tinted like the app's, lit top and bottom edges, dark side edges, a faint inner glow, the shape's own shadow and a CSS backdrop blur, fitted to the `--contrast-proof` captures over a dark and a white window. The glass also changes the colours drawn on it, so Doop's launcher tokens hold the colours as they show on screen, not the theme file's values: Liquid Dark's grey `#AEAEB6` shows as `#A5A4AD`, and its accent `#0A84FF` shows as `#4072FB` on a focused pane's edge and `#3C68FB` as the text caret. Glass screens are checked against the captures. |
| Window and desktop | The panel floats over the real desktop and other apps, and follows the system appearance. | Doop shows a fixed canvas, not a live desktop, window server or the system's appearance changes. |
| Motion | The panel fades and scales in, panes slide in, and Reduce Motion leaves only fades. | Timing and easing in Doop are approximations. Reduce Motion cannot be switched on from Doop. |
| Live data | The app index comes from the real Applications, Desktop, Documents, Downloads and Pictures folders. Running apps and their window counts are read from the system. | Doop uses sample data. Real counts, icons and file names are not reproduced. |
| Currency and time zones | Currency uses the European Central Bank's reference rates bundled with each version (`Rates.swift`), dated. Time zones come from the system. | Doop cannot run the app's calculation or clock. It shows sample values only. |
| Updates | Launcher asks a website for a signed list of versions, downloads the DMG, checks it and swaps itself in. | Doop cannot reach a server or replace an app. The About controls and the update dialog are static samples. |
| Plugins | Plugins run in a sandboxed Luau VM, with a 50 ms limit per call. | Doop cannot run plugin code. Plugin result rows are shown as static samples. |
| Clipboard, Paste and Accessibility | Copy writes the clipboard. Paste sends ⌘V to the app in front and asks for the Accessibility permission. | Doop cannot touch the clipboard or send keystrokes to other apps. Paste and permission prompts are shown as static screens. |
| Global shortcuts | ⌘ Space opens the panel. Global shortcuts for items are registered with the system. | Doop cannot register system-wide shortcuts. Key presses are shown as static keys or clickable prototypes. |
| Permissions prompts | macOS asks for Files & Folders and Accessibility access, and those prompts belong to the system. | Doop cannot show the system's own permission sheets. They are drawn as approximations. |

## Keeping this file true

When a limit changes, update the row here in the same change. If a new screen needs something not in the table, add a row before it is prototyped.

## Left out of Doop on purpose

- **Frames for not-yet-built features** are kept out of the launcher flow until they are built or merged.
- **Clipboard history waiting and blocked states.** The Clipboard access row and the ⌘4 notices are drawn for Off (history off) only. The Waiting for you and Blocked captures are not in Doop yet; see the round 3 gaps.

## Planned gaps in the Doop update

These are gaps in the current Doop prototype that are not closed yet:

- **Fonts.** The app uses the system font for the default theme; Doop uses a web substitute, so glyph widths and line heights can differ from the captures.
- **Liquid Glass and the desktop backdrop.** Doop frames use a sample desktop and tinted translucent fills with a blur, not real glass.
- **Real query text.** The captures use "saf"; some frames use "sfi" to match the existing flow. Do not treat those words as the app's fixed behaviour.
- **Footer hints.** Some captures do not show the bottom hint bar, so the Doop footer is an approximation until a capture shows it.
- **Shared components.** The launcher panel and the Settings window frame are being built once as Doop shared components; frames that use them are checked against the captures, but not every frame has been checked yet.

## Current gaps in the Doop frames (round 3)

Each item is a gap the frames do not close yet. Each is checked against a capture where one exists.

- **Scale.** Shared components are drawn at the captures' small size and scaled to fit the Doop desktop frames (about 0.7× to 1.5×), so text and borders are not pixel-identical to the captures.
- **Fonts.** Doop uses a web substitute for the system font, so glyph widths can differ from the captures.
- **Launcher text sizes and list insets.** At the captures' size, the shared launcher components draw smaller text than the app: a row title is 11px where the app draws 13pt, and a list heading such as “Nothing found for …” is 9px where the app draws 10pt. The list puts its first row 8px inside its edge (26px under a heading) where the app uses 6px (21px), and a row is 27px tall where the app's is 28px. Measured on L8 against the `--contrast-proof` search-nothing capture.
- **Footer hint bar.** The built app's results panel has no footer hint bar (only the “Create alias” row in the empty state). The earlier Doop footer hints are removed from the search frames for that reason.
- **Frames with no capture.** L6, L6b and L11 (folder browsing and file search) show guessed content: a sample folder path, a sample query and sample app icons. They need real captures before they can count as reference. Also without captures: L12b (after a confirmed quit), and M5 and M6 (plugin results). L12 (after Enter) has `--contrast-proof` captures of its notice (`<theme>-<window>-toast.png`), but its frame is not yet redrawn from them. The “Dialog · Update available” sheet is built and `--update-proof` captures it; its Doop frame is redrawn from those captures in a separate task. M5 and M6 draw their panel by hand in an earlier layout (larger panes with an empty Target pane, a labelled results list); their panes use the same tinted glass and grey as the shared components.
- **First run.** The five Doop frames (Welcome, Two permissions, Pick your hotkey, What should it find?, You’re all set) show the app's dark captures from `--first-run-proof` at 1:1 in the window. Their text is the app's own pixels, not live Doop text. The sample desktop behind the window is sample content. The light captures are not in Doop. The folders step uses `/Applications` as its one folder, so no scratch path shows. The Planned label is removed.
- **Menu-bar menu.** The menu is not captured as a picture, so the Doop frame is drawn from the items the proof prints: Open Launcher ⌘Space, Clipboard History ⇧⌘V, Pause Launcher, Settings… ⌘,, Check for Updates…, Quit Launcher ⌘Q. Check for Updates… appears only in builds with an update address. No build has one yet (the captain has not decided the website), so the Doop frame captions it “Only in builds with an update address”, and the proof build's printed list omits it.
- **Clipboard (⌘4).** M3 is in the main flow with M1, M2 and M4. Its mode strip uses the same tab positions as the other frames, and its ⌘4 hotspot leads to M3. Gaps:
  - The preview pane and the copy icon are drawn by hand from the app's strings. The `--contrast-proof` clipboard capture shows the pane, and the frame's text weights match it.
  - Only the populated list and the empty state were captured. Clipboard access Waiting for you and Blocked have no capture yet, so those notices are not drawn.
  - The Settings › Privacy frame shows the history on or off with access Off. Its Permissions and Your data rows sit below the visible window height, as they do in the app until the window is scrolled.
  - No daylight-theme capture of the clipboard screens exists; the Doop frames use the liquid-dark theme.
  - The old M3 mock-up (EvTMD4h-lu) remains on the canvas page “App captures (to delete)” until that page is deleted.
- **Scratch paths.** Captures taken from the scratch test folders show a path under the captain's home or a test folder. The First run frames avoid this by using `/Applications` as the one folder in the folders step. The original capture uploads are on the canvas page “App captures (to delete)”, which the captain should delete.
- **Open at login.** The Settings · General frame is reported as matching the capture; a visual check of the switch state is still open.
- **Themes other than Liquid Dark.** The launcher frames draw the panel in Liquid Dark only, the macOS dark appearance the canvas's prototype map names. Daylight, Quicksilver Classic and Retro Phosphor appear only as their cards in Settings · Themes; Daylight's card uses Daylight's grey (`#5E5E63`), accent (`#0071E3`) and pane strip as the app draws them. No frame shows Daylight's panel, so its light glass fill, which keeps the panes light over dark windows, is not drawn in Doop.
- **Liquid Dark's darker glass.** The app now also fills Liquid Dark's glass shapes with the theme background at 0.25, because macOS draws the glass lighter in some window sizes (Search with two results over a white window read `#45464A`). Over a white window its panes now read `#323236` instead of `#38383D` (`#3C3D41` with two results), and over a dark window `#242429` instead of `#27272B`. The Doop frames, their glass fill and the on-screen label tokens are still fitted to the earlier captures; they need redrawing from new `--contrast-proof` captures (`liquid-dark-light-search-2-rows.png` and the other `search-<n>-row(s)` captures included).
