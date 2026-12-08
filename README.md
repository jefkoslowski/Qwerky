<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo-dark.svg">
  <img src="docs/brand/logo-light.svg" alt="Qwerky" width="360">
</picture>

### Never leave the keyboard.

A launcher with a little personality for macOS.

[Download](https://github.com/jefkoslowski/Qwerky/releases) · [Shortcuts](#shortcuts) · [Build from source](#install)

<img src="docs/brand/demo.gif" alt="Qwerky opening with Shift-Command-Space, finding Safari from three letters, opening a report in Preview, picking an emoji and closing with Esc" width="800">

</div>

## What it does

Qwerky is a keyboard launcher in the spirit of Quicksilver. Press a shortcut, type a few letters, press Return.

- **Subject, action, target.** The panel is three tiles: what you picked, what to do with it, and what to do it to. Open a file with another app, copy a path or reveal it in Finder without reaching for the mouse.
- **Finds things by what you type.** Apps, files and folders match by name, by initials (`q3` finds the Q3 report) and in other languages, ignoring accents. It learns which result you choose for each query, on your Mac only.
- **More than search.** Text, Leader, Clipboard and Emoji modes sit one shortcut away. Type `12*3` for a calculator or `:heart` for an emoji.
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

Qwerky needs macOS 15 or later. It is free, open source and distributed as a signed DMG, never through the App Store.

1. Download the DMG from [Releases](https://github.com/jefkoslowski/Qwerky/releases) and drag Qwerky to Applications.
2. Open it and follow the short first-run setup.

To build it yourself you need Xcode 26 or later (the app icon is compiled with `actool`) and a Rust toolchain:

```sh
scripts/build.sh      # produces build/Qwerky.app
scripts/test.sh       # Rust tests, Swift tests and release checks
```

## Privacy

Everything stays on your Mac. Qwerky indexes file names, never contents. What it learns from your choices lives in one local file you can erase in Settings › Privacy. Clipboard history is off until you turn it on. Plugins run in a sandbox with no network, files or processes. A build only checks for updates when it was built with an update address.

## Themes and plugins

Themes are small TOML files: Liquid is the default, with Daylight, Quicksilver Classic, Retro Phosphor and the optional Qwerky theme built in. Plugins are sandboxed Luau scripts; Calculator and Emoji are plugins too. Drop your own into `~/Library/Application Support/Qwerky/`.

## Learn more

- [How Qwerky works](docs/how-it-works.md): every behaviour in detail
- [Architecture](ARCHITECTURE.md): how the Rust core and the Swift app fit together
- [Brand guide](docs/brand/README.md): logo files, colours and type

## Contributing

Issues and pull requests are welcome. Run `scripts/test.sh` before you send a change. The interface follows Apple's Human Interface Guidelines, so new screens should look native.

## Sponsorship

Qwerky is free, open source and independent. If it saves you time every day, [consider sponsoring](https://github.com/sponsors/jefkoslowski) its development.

## License

Copyright © 2026 Jeferson Koslowski.

Qwerky is free software under the [GNU General Public License](LICENSE), version 3 or any later version. You may use, share and change it; if you distribute a changed version, you must share its source under the same license. It comes with no warranty. Every copy of the app carries the license's full text and shows it in Settings > About > Licenses.

The open source libraries built into Qwerky keep their own licenses. The same sheet shows their notices under Libraries, and [ThirdPartyNotices.txt](app/Resources/ThirdPartyNotices.txt) holds the same text.

## Credits

Space Grotesk (SIL Open Font License) is used as outlines in the logo. The idea owes a lot to [Quicksilver](https://qsapp.com/). Built with [mlua](https://github.com/mlua-rs/mlua) and Luau.
