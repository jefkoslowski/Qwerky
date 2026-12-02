# Launcher

Keyboard app launcher for macOS. Rust core (index, ranking, local learning) and a Swift/AppKit interface with the "Panes" (subject, action, target) layout in a dark theme.

- Build: `scripts/build.sh` (Cargo for the core, SwiftPM for the app) produces `build/Launcher.app`, ad-hoc signed.
- Test: `scripts/test.sh` (ordering and learning against the real apps installed on the Mac).
- Meter: `build/Launcher.app/Contents/MacOS/Launcher --measure`.
- Shortcut: ⌘ Space. Turn off Spotlight's own shortcut first; Launcher never changes Spotlight's settings.
- Themes: TOML files (colours, font, size, corners, opacity). Dark, Light and Retro are built in (`core/themes/`); add your own as `~/Library/Application Support/Launcher/themes/<name>.toml` (same keys as a built-in) and pick it in Settings > Theme. An invalid file falls back to Dark with a warning. Preview: `Launcher --theme <id> --snapshot <dir>`.
- Data: `~/Library/Application Support/Launcher/learned.bin`, one compact file (capped at 1,000 learned pairs, written in the background), erased by Settings > Forget. The app index is kept only in memory and rebuilt at each start. An old `learned.json` is migrated on first start; an unreadable `learned.bin` is kept as `learned.bin.bad-<time>` and the panel shows a warning. The app contains no network code.
- Plugins: sandboxed Luau (mlua), one VM per plugin, no network, files or processes, 50 ms per call and 16 MB memory. Calculator (`12*3`) and Emoji (`:heart`) are built in (`core/plugins/`). Add your own as `~/Library/Application Support/Launcher/plugins/<name>/plugin.toml` (`name`, `version`, `permissions`; the only permission is `clipboard`, needed for a result's `copy` action) and `main.luau`, which returns `{ query = function(q) return { { title = "...", subtitle = "...", action = { kind = "copy", text = "..." } } } end }` (up to 9 results). A plugin that errors, answers wrongly or runs too long is turned off for the session and a warning shows under the panes. Plugin results appear after the core results, which never wait for plugins.
