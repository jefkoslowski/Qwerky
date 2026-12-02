# Launcher

Keyboard app launcher for macOS. Rust core (index, ranking, local learning) and a Swift/AppKit interface with the "Painéis" (subject, action, target) layout in a dark theme.

- Build: `scripts/build.sh` (Cargo for the core, SwiftPM for the app) produces `build/Launcher.app`, ad-hoc signed.
- Test: `scripts/test.sh` (ordering and learning against the real apps installed on the Mac).
- Meter: `build/Launcher.app/Contents/MacOS/Launcher --measure`.
- Shortcut: ⌘ Space. Turn off Spotlight's own shortcut first; Launcher never changes Spotlight's settings.
- Data: `~/Library/Application Support/Launcher/learned.json`, erased by Settings > Forget. The app contains no network code.
