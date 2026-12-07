#!/bin/sh
# Rust tests (ordering and learning with real app names), then the Swift XCTest target. CI runs this script.
set -eu
cd "$(dirname "$0")/.."
(cd core && RUSTFLAGS="-D warnings" cargo test --release)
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
