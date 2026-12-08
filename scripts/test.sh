#!/bin/sh
# Rust tests (ordering and learning with real app names), then the Swift XCTest target. CI runs this script.
set -eu
cd "$(dirname "$0")/.."
(cd core && RUSTFLAGS="-D warnings" cargo test --release)
# The C header and Swift wire types are generated from the Rust source; fail when they are stale.
scripts/gen-bindings.sh --check
# The license notices that ship in the app are generated from Cargo.lock; fail when they are stale.
scripts/gen-notices.sh --check
# The app links the core's static library from core/target/release, so build it before `swift test`.
(cd core && MACOSX_DEPLOYMENT_TARGET=15.0 RUSTFLAGS="-D warnings" cargo build --release)
(cd app && swift test)
# A normal build must not carry the proof lab code: a flag the proofs answer to would be dead weight in what ships.
(cd app && swift build -c release >/dev/null)
# Short Swift string literals are stored inline, so a text search of the binary would miss them; the proof functions are symbols.
if nm "$(cd app && swift build -c release --show-bin-path)/Qwerky" | grep -q "Proof"; then
  echo "the release binary contains proof modes; *Proof.swift must stay behind #if PROOFS" >&2
  exit 1
fi
# The notices must cover every crate whose code the release binary holds, the Rust standard library's included.
scripts/gen-notices.sh --covers "$(cd app && swift build -c release --show-bin-path)/Qwerky"
