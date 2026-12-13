#!/bin/sh
# Rewrites app/Sources/Qwerky/Rates.swift, the table built into each version, from Frankfurter (api.frankfurter.dev), the same source the app
# fetches while Live exchange rates is on. Run it before a release; it asks Frankfurter twice (the currency list, then the rate table), and the build then uses the Rates.swift it wrote.
# Frankfurter's whole table also carries crypto and metals, so only the currencies its /v2/currencies list marks as "currency" are kept.
set -eu
cd "$(dirname "$0")/.."
python3 - <<'P'
import json, re, urllib.request

def get(path):
    req = urllib.request.Request("https://api.frankfurter.dev/v2/" + path, headers={"User-Agent": "Qwerky"})
    return json.load(urllib.request.urlopen(req, timeout=30))

fiat = {c["iso_code"] for c in get("currencies") if c["type"] == "currency"}
rows = sorted((r["quote"], r["rate"], r["date"]) for r in get("rates?base=EUR") if r["base"] == "EUR" and r["quote"] in fiat and r["quote"] != "EUR")
if len(rows) < 100 or "USD" not in {r[0] for r in rows}:
    raise SystemExit("unexpected answer from Frankfurter")
for _, rate, date in rows:
    if not (rate > 0) or not re.fullmatch(r"\d{4}-\d\d-\d\d", date):
        raise SystemExit("unexpected row from Frankfurter")
newest = max(r[2] for r in rows)
body = "\n".join('        "%s": .init(%s, "%s"),' % (q, repr(rate), d) for q, rate, d in rows)
open("app/Sources/Qwerky/Rates.swift", "w").write(
    '/// Euro foreign-exchange rates from Frankfurter (api.frankfurter.dev), the table built into each version of the app. Qwerky uses it until it has\n'
    '/// fetched a newer one (Settings > General > Live exchange rates), and whenever it cannot.\n'
    '/// Refresh before a release: `scripts/update-rates.sh`. Units of each currency per 1 EUR, with the day each rate is for.\n'
    'enum Rates {\n'
    '    /// The newest day in the table.\n'
    '    static let date = "%s"\n'
    '    static let table: [String: RateEntry] = [\n'
    '        "EUR": .init(1, "%s"),\n%s\n    ]\n}\n' % (newest, newest, body))
print("rates of", newest, "for", len(rows) + 1, "currencies")
P
