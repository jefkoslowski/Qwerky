#!/bin/sh
# Fails unless the signed code at $1 holds exactly one entitlement, com.apple.security.automation.apple-events = true.
# The hardened runtime blocks Apple Events without it, so Finder Selection and Finder Folder would silently find nothing;
# any other entitlement (JIT, unsigned memory, library exceptions) would loosen the hardened runtime and must not ship.
set -eu
[ $# -eq 1 ] || { echo "usage: scripts/check-entitlements.sh <signed code>" >&2; exit 2; }
EXPECTED='{"com.apple.security.automation.apple-events":true}'
# plutil prints keys in a fixed order and no spaces, so one entitlement compares as a plain string.
FOUND=$(codesign -d --entitlements - --xml "$1" 2>/dev/null | plutil -convert json -o - - 2>/dev/null) || FOUND="none"
[ "$FOUND" = "$EXPECTED" ] || { echo "unexpected entitlements in $1: $FOUND (expected only $EXPECTED)" >&2; exit 1; }
