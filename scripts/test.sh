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
# The release entitlement check must accept the shipped entitlements file alone, and refuse none or an extra one.
# Any signed Mach-O serves, so a copy of /usr/bin/true stands in for the app.
ENT_DIR=$(mktemp -d)
trap 'rm -rf "$ENT_DIR"' EXIT
cat > "$ENT_DIR/extra.entitlements" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.automation.apple-events</key><true/>
<key>com.apple.security.cs.allow-jit</key><true/>
</dict></plist>
P
cp /usr/bin/true "$ENT_DIR/code"
codesign --force --options runtime --entitlements scripts/Qwerky.entitlements --sign - "$ENT_DIR/code"
scripts/check-entitlements.sh "$ENT_DIR/code"
codesign --force --options runtime --entitlements "$ENT_DIR/extra.entitlements" --sign - "$ENT_DIR/code"
if scripts/check-entitlements.sh "$ENT_DIR/code" 2>/dev/null; then echo "check-entitlements.sh accepted an extra entitlement" >&2; exit 1; fi
codesign --force --options runtime --sign - "$ENT_DIR/code"
if scripts/check-entitlements.sh "$ENT_DIR/code" 2>/dev/null; then echo "check-entitlements.sh accepted code with no entitlements" >&2; exit 1; fi
# A release must open without Gatekeeper's warning, so the notarization check must refuse code that is not Developer ID
# signed, notarized and stapled, as a source build's ad-hoc signature is not.
if scripts/check-notarized.sh "$ENT_DIR/code" 2>/dev/null; then echo "check-notarized.sh accepted ad-hoc signed code" >&2; exit 1; fi
