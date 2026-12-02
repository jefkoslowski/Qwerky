#!/bin/sh
# Automatic tests (ordering and learning with real app names) and the Swift build.
set -eu
cd "$(dirname "$0")/.."
(cd core && RUSTFLAGS="-D warnings" cargo test --release)
