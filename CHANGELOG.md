# Changelog

All notable changes to Qwerky are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.3.0] - 2026-12-12

### Added

- Qwerky runs on Intel Macs. The app is now universal, so one download runs natively on Apple silicon and on Intel Macs with macOS 15 or later.

### Fixed

- Finder Selection and Finder Folder work in the released app. The hardened runtime blocked the request to Finder without any message; the app is now signed with the one entitlement that allows it, so macOS asks once for permission to control Finder and then the selection arrives.
- In Emoji, ← and → move through the grid on every press, also after you type to search.

## [0.2.0] - 2026-12-08

### Added

- Qwerky switches modes as you type: a calculation such as `12*3` or `5 km to mi` opens Text, and a leading `:` or the word emoji opens Emoji. Backspacing the text away returns to Search, and ⌘1 right after a switch keeps the text in Search. Turn it off in Settings > General > Switch modes as you type.

### Changed

- The Support Qwerky window lists GitHub Sponsors, Ko-fi and, on a Mac whose region is Brazil, Pix in one grouped list. Copy Pix code reads Copied for a moment, and the Pix QR is drawn with every module the same size.

### Fixed

- Typing a folder name such as "downloads" now finds that folder: the chosen folders, Home, Desktop, Documents, Downloads, Pictures, Music, Movies, Applications and iCloud Drive, by file-system name and by the name Finder shows.

## [0.1.0] - 2026-12-08

First public version. Earlier work is not listed.

### Added

- A keyboard launcher for macOS 15 or later that searches apps, files and plugins from one panel.
- Built-in Calculator, Emoji and Units plugins.
- Automatic updates from a signed update list, with rollback if the new version does not start.
- A Support Qwerky window with links to GitHub Sponsors and Ko-fi.

### Notes

- The DMG is signed with Qwerky's own certificate and is not notarized by Apple. See the README for the first-open steps.

[Unreleased]: https://github.com/jefkoslowski/Qwerky/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/jefkoslowski/Qwerky/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/jefkoslowski/Qwerky/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/jefkoslowski/Qwerky/releases/tag/v0.1.0
