# Contributing to Qwerky

Thank you for helping make Qwerky better. Qwerky is a keyboard launcher for macOS, free and open source under the [GNU General Public License](LICENSE), version 3 or later. Everyone taking part in the project follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## Where to start

- **Found a bug?** Open an issue with the bug form. Give the Qwerky version (Settings > About), your macOS version and the steps that show the problem.
- **Have an idea?** Open an issue with the feature form and describe the job you are trying to do.
- **Have a question?** Ask in [Discussions](https://github.com/jefkoslowski/Qwerky/discussions), not in issues.
- **Found a security problem?** Do not open a public issue, discussion or pull request. Report it through the process in [SECURITY.md](SECURITY.md).

Before you start a large change, open an issue or a discussion first, so the work is not wasted if it does not fit the project's direction.

## Build and test

Qwerky needs macOS 15 or later. Building it needs Xcode 26 or later and a Rust toolchain from [rustup](https://rustup.rs) with both macOS targets:

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
scripts/build.sh      # produces build/Qwerky.app
scripts/test.sh       # Rust tests, Swift tests and release checks
```

Run `scripts/test.sh` before you send a change. CI runs the same script.

## Generated files

Some files are generated from source. Do not edit them by hand:

- `app/Sources/CCore/include/launcher_core.h` and `app/Sources/Qwerky/Wire.swift` come from `scripts/gen-bindings.sh`.
- `app/Resources/ThirdPartyNotices.txt` comes from `scripts/gen-notices.sh`.

After you change the Rust source or a dependency, run the matching script and commit its output. `scripts/test.sh` fails when a generated file is stale.

## Design

The interface follows Apple's Human Interface Guidelines, so new screens should look and behave like native macOS. [ARCHITECTURE.md](ARCHITECTURE.md) explains how the Rust core and the Swift app fit together, and [docs/how-it-works.md](docs/how-it-works.md) describes each behaviour.

## Pull requests

- Keep a pull request to one change. Describe what it does for people using Qwerky and how you checked it.
- Update the documentation and the [CHANGELOG](CHANGELOG.md) when your change alters behaviour a user can see.
- Write commit messages and pull request titles as `type(scope): summary`, using `feat`, `fix`, `docs`, `test`, `chore`, `refactor` or `perf`. For example: `fix(search): find folders by name`.
- Add or update tests for the behaviour you change.

## Licensing of contributions

Qwerky is licensed under the GNU General Public License, version 3 or later. By submitting a change, you agree to license your contribution under the same license. Keep third-party code out of a change unless its license allows it, and say where it came from.
