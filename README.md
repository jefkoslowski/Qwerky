<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo-dark.svg">
  <img src="docs/brand/logo-light.svg" alt="Qwerky" width="360">
</picture>

### Never leave the keyboard.

A launcher with a little personality for macOS.

[![Latest release](https://img.shields.io/github/v/release/jefkoslowski/Qwerky)](https://github.com/jefkoslowski/Qwerky/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/jefkoslowski/Qwerky/total)](https://github.com/jefkoslowski/Qwerky/releases)
[![License: GPL-3.0](https://img.shields.io/github/license/jefkoslowski/Qwerky)](LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black)](#install)

Compared with Spotlight, Raycast and Alfred: free, no account, no telemetry, sandboxed plugins.

[Website](https://jefkoslowski.github.io/Qwerky/) · [Download](https://github.com/jefkoslowski/Qwerky/releases/latest) · [Shortcuts](#shortcuts) · [Build from source](#build-from-source)

<img src="docs/brand/demo.gif" alt="Qwerky opening with Shift-Command-Space, finding Safari from three letters, opening a report in Preview, picking an emoji and closing with Esc" width="800">

</div>

## What it does

Qwerky is a keyboard launcher in the spirit of Quicksilver. Press a shortcut, type a few letters, press Return.

- **Subject, action, target.** The panel is three tiles: what you picked, what to do with it, and what to do it to. Open a file with another app, copy a path or reveal it in Finder without reaching for the mouse.
- **Finds things by what you type.** Apps, files and folders match by name, by initials (`q3` finds the Q3 report) and in other languages, ignoring accents. It learns which result you choose for each query, on your Mac only.
- **More than search.** Text, Leader, Clipboard and Emoji modes sit one shortcut away. Type `12*3` for a calculator, `5 km to mi` for a unit conversion or `:heart` for an emoji, and Qwerky switches to the right mode as you type.
- **Fast and light.** A Rust core keeps the index in memory; a native Swift interface draws the glass panel.

## Shortcuts

| Keys | What happens |
| --- | --- |
| <kbd>⇧</kbd><kbd>⌘</kbd><kbd>Space</kbd> | Open or close the panel (change it in Settings › Keyboard) |
| <kbd>⇥</kbd> | Move to the next tile |
| <kbd>↵</kbd> | Run |
| <kbd>⌘</kbd><kbd>K</kbd> | Show every action for the item |
| <kbd>⌘</kbd><kbd>1</kbd> … <kbd>5</kbd> | Search, Text, Leader, Clipboard, Emoji |
| <kbd>⌘</kbd><kbd>L</kbd> | Give the item an alias |
| <kbd>⌘</kbd><kbd>,</kbd> | Settings |
| <kbd>Esc</kbd> | Close |

## Install

Qwerky needs macOS 15 or later on an Apple silicon or Intel Mac. It is free and open source. The download is one universal DMG, signed by the developer and not notarized by Apple. It is never distributed through the App Store.

1. Download the DMG from the [latest release](https://github.com/jefkoslowski/Qwerky/releases/latest) and drag Qwerky to Applications.
2. Open Qwerky. macOS says it could not verify the app. Click Done.
3. Open System Settings > Privacy & Security and click Open Anyway. Enter your Mac password if macOS asks.
4. On the next warning, click Open Anyway again, then follow the short first-run setup.

On macOS 15 and later, Control-click > Open does not bypass this check.

If you use Homebrew, install from the tap and follow the first-open steps it prints:

```sh
brew install --cask jefkoslowski/tap/qwerky
```

If you prefer the Terminal, clear the download flag and then open Qwerky from Applications:

```sh
xattr -dr com.apple.quarantine /Applications/Qwerky.app
```

### Build from source

To build it yourself you need Xcode 26 or later (the app icon is compiled with `actool`) and a Rust toolchain from [rustup](https://rustup.rs) with both macOS targets, which the build joins into one binary:

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
scripts/build.sh      # produces build/Qwerky.app
scripts/test.sh       # Rust tests, Swift tests and release checks
```

## Privacy

Everything stays on your Mac. Qwerky indexes file names, never contents. What it learns from your choices lives in one local file you can erase in Settings › Privacy. Clipboard history is off until you turn it on. Plugins run in a sandbox with no network, files or processes. Qwerky goes online for two things only. A build checks for updates when it was built with an update address. Text mode looks up exchange rates from [Frankfurter](https://frankfurter.dev) when you convert a currency and its saved table is over 6 hours old: one request for the whole table, sent with nothing you type, never at launch or on a timer. Turn it off in Settings › General › Currency and Text uses the last saved table or the one built into your version.

## Themes and plugins

Themes are small TOML files: Liquid is the default, with Daylight, Quicksilver Classic, Retro Phosphor and the optional Qwerky theme built in. Plugins are sandboxed Luau scripts; Calculator, Emoji and Units are built in. Drop your own into `~/Library/Application Support/Qwerky/`.

## Learn more

- [How Qwerky works](docs/how-it-works.md): every behaviour in detail
- [Architecture](ARCHITECTURE.md): how the Rust core and the Swift app fit together
- [Changelog](CHANGELOG.md): changes from the first public version, 0.1.0
- [Brand guide](docs/brand/README.md): logo files, colours and type

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first and follow the [Code of Conduct](CODE_OF_CONDUCT.md). Use the bug and feature forms. Questions go to Discussions, not to issues. Report a vulnerability through the process in [SECURITY.md](SECURITY.md). Run `scripts/test.sh` before you send a change. The interface follows Apple's Human Interface Guidelines, so new screens should look native.

## Sponsorship

Qwerky is free, open source and independent. If it saves you time every day, [consider sponsoring](https://github.com/sponsors/jefkoslowski) its development, or give once on [Ko-fi](https://ko-fi.com/jefkoslowski).

## License

Copyright © 2026 Jeferson Koslowski.

Qwerky is free software under the [GNU General Public License](LICENSE), version 3 or any later version. You may use, share and change it; if you distribute a changed version, you must share its source under the same license. It comes with no warranty. Every copy of the app carries the license's full text and shows it in Settings > About > Licenses.

The open source libraries built into Qwerky keep their own licenses. The same sheet shows their notices under Libraries, and [ThirdPartyNotices.txt](app/Resources/ThirdPartyNotices.txt) holds the same text.

## Credits

Space Grotesk (SIL Open Font License) is used as outlines in the logo. The idea owes a lot to [Quicksilver](https://qsapp.com/). Built with [mlua](https://github.com/mlua-rs/mlua) and Luau.
