# Changelog

All notable changes to Qwerky are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.6.0] - 2026-12-16

### Changed

- The download is signed with an Apple Developer ID certificate and notarized by Apple, and both the app and the DMG carry the stapled ticket. macOS opens Qwerky after the usual question, with no Open Anyway step in System Settings, and the download window no longer mentions an extra step. Settings > About reads Signed with an Apple Developer ID certificate.
- Updating from 0.5.0 or earlier moves Qwerky to that new certificate, so macOS asks again for Accessibility and Full Disk Access. If Qwerky shows a permission as off while System Settings shows it on, remove Qwerky from that list and allow it again.

## [0.5.0] - 2026-12-15

### Added

- Settings > Keyboard has a Give back to Spotlight button while Spotlight's ⌘ Space shortcut is off, for anyone who chose Replace Spotlight. Qwerky moves to Shift-Command-Space if it held ⌘ Space, then turns Spotlight's shortcut back on. The row is gone once Spotlight has it again.

### Changed

- VoiceOver now names what is chosen. Each result row is read as one line (its name, kind and, for an action, whether it cannot be undone) and is marked selected when it is the chosen one. Each tile is read whole, such as “Text, 19*2, 38”, and the Emoji tile and grid read the emoji's name instead of its picture.
- The download window shows a background with an arrow from Qwerky to Applications, and the two icons sit in fixed places.

### Fixed

- A plugin is no longer turned off because the whole system stalled during one call (sleep, heavy load). The 50 ms limit now counts the CPU time the plugin used, not the clock, so a runaway plugin is still stopped.
- A plugin that loops is charged only for its own work against the 50 ms limit. The limit read the CPU clock at every loop iteration, which cost a simple loop about 30 times its own CPU time and could turn a plugin off on a slower or busy Mac.
- A build from source reports its real version in Settings > About instead of 0.1.0.
- In Emoji mode, Frequently used lists only frequently used emoji. After the 16 defaults and the ones you copied, it also showed the start of the whole catalog (‼, ⁉, ™, ℹ…). Typing a name still searches every emoji.
- In Emoji mode on a dark theme, symbols drawn in dark ink, such as ™, sit on a light chip. They were almost invisible.
- In Text mode, the In words row under Also understood says the number the answer shows. Answers from about 36 quadrillion up, such as `2^55` or a large currency conversion, were spelled as 18,014,398,509,481,984, and Return copied those words. Answers of a quintillion or more now have no In words row.
- In Text mode, the In hex and Rounded rows under Also understood name the number the answer shows. A currency conversion from about 18 quadrillion up showed a nearby number instead, such as Rounded 924043614858621312 for 924,043,614,858,621,300.00 EUR, and Return copied it. A text answer written in hex, such as `0X1A` from `upper 0x1a`, no longer gets these rows.

## [0.4.0] - 2026-12-12

### Added

- Text mode converts currency with live exchange rates. When you convert a currency and the saved rates are over 6 hours old, Qwerky fetches one table of 161 currencies from Frankfurter (api.frankfurter.dev), sending nothing you type. The answer appears at once from the saved or built-in rates and updates in place. It never fetches at launch or on a timer, and waits 15 minutes after a failure.
- The currency answer says how old its rate is: today's rate, yesterday's rate, rate of Dec 11, offline, or built-in rate. A long amount is dropped from that line before the age is.
- Settings > General > Currency has a Live exchange rates switch, on by default. Off, Qwerky uses the last saved rates or the ones built into the version. Delete all data erases the saved rates.

### Changed

- Qwerky now goes online for exchange rates as well as update checks. The Privacy note, General and the documentation say so.
- The built-in rates come from Frankfurter instead of the European Central Bank, so they cover 161 currencies instead of 30.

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

[Unreleased]: https://github.com/jefkoslowski/Qwerky/compare/v0.6.0...HEAD
[0.6.0]: https://github.com/jefkoslowski/Qwerky/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/jefkoslowski/Qwerky/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/jefkoslowski/Qwerky/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/jefkoslowski/Qwerky/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/jefkoslowski/Qwerky/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/jefkoslowski/Qwerky/releases/tag/v0.1.0
