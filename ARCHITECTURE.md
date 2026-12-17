# Architecture

Qwerky is a keyboard app launcher for macOS in two halves: a Rust core that knows what exists and what matches, and a Swift/AppKit app that draws the panel and runs what the person picks. This file is the map; `docs/how-it-works.md` describes behaviour, and the comments at the top of each file say what that file is for.

```
  keys, mouse ──► Swift app (app/)                Rust core (core/)
                  AppDelegate  ───────────────►   Index: apps, files, plugins
                  PanelController ── Core.swift ─►  ranking, learning, operators
                  Settings, Updates, Hotkey       store: learned data on disk
```

## Rust core (`core/`)

A static library (`liblauncher_core.a`) with no network code. Swift links it through a C interface. The app's only network use, update checks and exchange rates, lives in the Swift layer.

| File | Role |
|---|---|
| `src/lib.rs` | App index, name folding (accents, capitals, word starts), match tiers and scoring, ranking with learned abbreviations. |
| `src/files.rs`, `src/files/snapshot.rs` | In-memory index of file and folder names under the chosen folders, and its on-disk snapshot. Names only, never contents. |
| `src/operators.rs` | Scoped file query operators (`ext:pdf kind:folder ...`) and pasted paths. |
| `src/localized.rs` | Localized app display names from `InfoPlist.loctable`. |
| `src/store.rs` | The learned-data file: header with CRC, postcard body, written off-thread by temp file, sync and rename. |
| `src/plugins.rs`, `plugins/` | Sandboxed Luau plugins (calculator, emoji, units), one VM each, with a time limit per call. |
| `src/theme.rs`, `themes/` | Theme files in TOML. |
| `src/ffi.rs` | The C interface. Every function runs inside `guard`, so a Rust panic never unwinds into Swift. |
| `src/bin/gen_bindings.rs` | Generates the C header and `Wire.swift` from the Rust source. |
| `src/bin/gen_notices.rs`, `notices/rust-std.toml` | Generates the license notices of every library built into the app: the crates the core links, read from `Cargo.lock` and each package's own license file, the Luau source compiled into it, and the Rust standard library's parts, which `rust-std.toml` lists by hand. |

`scripts/gen-bindings.sh` writes `app/Sources/CCore/include/launcher_core.h` and `app/Sources/Qwerky/Wire.swift`. `scripts/test.sh` fails when either is stale, so never edit them by hand.

`scripts/gen-notices.sh` writes `app/Resources/ThirdPartyNotices.txt`, which `scripts/build.sh` copies into the app and Settings > About > Licenses shows. After a dependency or toolchain change, run it and commit the result: `scripts/test.sh` and `scripts/release.sh` fail when the file is stale, and when the release binary holds code from a crate it leaves out. A crate whose license does not offer MIT stops the generator until someone reads what that license asks of a copy and teaches `gen_notices.rs`.

The GPL asks that every copy of Qwerky come with its text, so `scripts/build.sh` also copies the repository's `LICENSE` into the app as `LICENSE.txt`, which Settings > About > Licenses shows under Qwerky. `scripts/release.sh` fails when the app's copy is missing or differs from `LICENSE`.

## Swift app (`app/Sources/Qwerky/`)

One executable target, `Qwerky`, plus `CCore` (the generated header and a small C shim) and `QwerkyTests` (XCTest for pure logic).

### Start-up and system edges

| File | Role |
|---|---|
| `main.swift` | `AppDelegate`: builds the core, the panel, Settings, the status item, watchers and the updater, and wires them together. Also parses the command-line modes. |
| `Core.swift` | The only Swift file that calls the C interface. Decodes the JSON the core returns into `Wire` types, exposes `Core` (search, learn, files) and `Plugins` (own lock, so a slow plugin never holds up search). |
| `Hotkey.swift` | The global shortcut (Carbon). |
| `Watcher.swift` | FSEvents: refreshes the index when apps or watched folders change. |
| `Prefs.swift`, `Migration.swift` | Preferences, the data folder, and the one-time preference copy from the pre-release bundle identifier. |
| `Updates.swift` | Signed-feed update check and install. |
| `LiveRates.swift`, `Rates.swift` | Exchange rates for Text mode: the fetch from Frankfurter when a conversion is typed and the saved table is old, its validation and `rates.json`, and the table built into each version. With the update check, the only network use in the app. |
| `Log.swift`, `Metrics.swift`, `Measure.swift` | Logging and timings shown in Settings. |

### The panel

`PanelController` is the one object that owns the panel window and its state. It was one 4,000-line file; it is now split by responsibility. Swift extensions cannot hold stored properties, so all state stays in `PanelController.swift` and each extension file holds behaviour only.

| File | Responsibility |
|---|---|
| `PanelController.swift` | The class declaration: stored state, the `init`, theme application and construction of the surfaces. |
| `PanelController+Show.swift` | Toggle, show and hide, restoring the last command, theme preview, placement beside Settings. |
| `PanelController+State.swift` | `update(query:)`: results from the core and plugins (late plugin answers are dropped by generation number), icons, and `refresh`, which draws the panes, list, strip and tray from the state. |
| `PanelController+Navigation.swift` | Entering and leaving folders, moving focus between panes. |
| `PanelController+Modes.swift` | Text, Emoji, Clipboard and Leader modes that take over the same panel. |
| `PanelController+Actions.swift` | Running the chosen action. |
| `PanelController+Sheet.swift` | The ⌘ shortcut sheet. |
| `PanelController+QuickLook.swift` | Quick Look of the chosen item. |
| `PanelController+Chord.swift` | The ⌘K side panel: pin, hide, assign a shortcut. |
| `PanelController+Field.swift` | `NSTextFieldDelegate`: typing, caret keys, Return, Escape. |
| `PanelController+Pointer.swift` | Clicks, hover, scrolling, context menus and drag out. |
| `PanelController+Debug.swift` | Hooks that `--snapshot` and the proofs use to drive and capture the panel. |

Views the controller owns each have their own file: `PaneView.swift` (a tile), `RowView.swift` (a result row), `EmptyStateView.swift`, `PanelWindow.swift` (the `NSPanel`, a pass-through view and the query-generation counter).

Supporting parts the panel uses:

| File | Role |
|---|---|
| `Shell.swift`, `Theme.swift`, `Backdrop.swift` | Measures and timings, theme data, and the glass or blur material behind the panel. |
| `Actions.swift`, `Chain.swift` | The action list, confirmation strip and ⌘K views; held items, proxy objects and chained actions (no drawing). |
| `Modes.swift`, `Clipboard.swift` | Mode logic and engines (text answers, emoji catalog, leader tree) and clipboard history. |
| `Mouse.swift`, `Widgets.swift`, `Toast.swift`, `Icons.swift`, `Fallbacks.swift`, `QuickLook.swift` | Pointer roles, small views, the notice capsule and motion, icon cache, fallback searches, the Quick Look preview. |
| `Settings*.swift`, `FirstRun.swift` | The Settings window and the first-run wizard, talking to the app through `SettingsHost`. |

### Dependency direction

`AppDelegate` creates everything and passes it down. `PanelController` and `SettingsController` talk to the app through closures and the `SettingsHost` protocol, never the other way round. Only `Core.swift` touches the C interface.

## Proof lab

Files named `*Proof.swift` are compiled only when `QWERKY_PROOFS=1` (`#if PROOFS`). They drive the real panel through `PanelController+Debug.swift` and the same paths a person uses, and are started by `--…-proof` command-line modes and `scripts/*-proof.sh`. `scripts/test.sh` checks that the release binary contains no proof symbols.

## Build and test

| Command | What it does |
|---|---|
| `scripts/build.sh` | Builds the core for arm64 and x86_64 (joined with `lipo`), then the app as one universal binary, and assembles `build/Qwerky.app` (ad-hoc signed). The app version is `QWERKY_VERSION`, or the version in `core/Cargo.toml`; `release.sh` refuses a version that differs from it. Needs `rustup target add aarch64-apple-darwin x86_64-apple-darwin`. `scripts/test.sh` tests the host architecture; the `test-intel` CI job runs it on an Intel runner and launches the built app. |
| `scripts/test.sh` | Rust tests, generated-binding and license-notice checks, `swift test`, and the release binary's no-proofs and notice-coverage checks. CI runs it. |
| `scripts/dmg-layout.sh` | Packs the DMG with a drawn background (`scripts/dmg-background.swift`) and fixed icon places; Finder writes the layout through AppleScript, so it needs a desktop session. |
| `scripts/release.sh` | DMG, after the same license-notice checks and a check that the app carries `LICENSE`. No arguments is an ad-hoc dry run; `--sign` uses the own certificate and writes the update list; `--notarize` is the release: Developer ID signing, then Apple notarizes and staples the app and the DMG. |
| `scripts/check-notarized.sh` | Fails unless an app or DMG is Developer ID signed with Apple's timestamp, carries a stapled ticket that `stapler validate` accepts, and `spctl` judges it notarized Developer ID code. `release.sh --notarize` runs it on both. |
| `scripts/gen-notices.sh` | Rewrites `app/Resources/ThirdPartyNotices.txt`; `--check` fails when it is stale, `--covers <binary>` when the binary holds code from a crate it does not list. |

## Adding to the panel

- New behaviour goes in the extension file for its responsibility; new stored state goes in `PanelController.swift` next to the state it belongs with.
- Pure logic with no AppKit (matching, ranking, parsing) belongs in the Rust core, or in a plain Swift type with an XCTest, not in the controller.
- A new Rust type that Swift decodes gets a `//@wire` marker; run `scripts/gen-bindings.sh`.
