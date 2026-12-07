#!/bin/sh
# Regenerates app/Sources/CCore/include/launcher_core.h and app/Sources/Qwerky/Wire.swift from the Rust core.
# `scripts/gen-bindings.sh --check` changes nothing and fails when either file is out of date (scripts/test.sh runs it).
set -eu
cd "$(dirname "$0")/../core"
exec cargo run --quiet --release --bin gen_bindings -- "$@"
