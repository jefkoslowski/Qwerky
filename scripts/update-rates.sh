#!/bin/sh
# Rewrites app/Sources/Launcher/Rates.swift from the European Central Bank's daily reference rates. Run it before a release; the app itself never goes online.
set -eu
cd "$(dirname "$0")/.."
python3 - <<'P'
import re, urllib.request
x = urllib.request.urlopen("https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml", timeout=30).read().decode()
date = re.search(r"time='([\d-]+)'", x).group(1)
rows = re.findall(r"currency='(\w+)' rate='([\d.]+)'", x)
if len(rows) < 20:
    raise SystemExit("unexpected answer from the ECB")
body = "\n".join('        "%s": %s,' % r for r in rows)
open("app/Sources/Launcher/Rates.swift", "w").write(
    '/// Euro foreign-exchange reference rates published by the European Central Bank, shipped with each version of the app (the app never goes online).\n'
    '/// Refresh before a release: `scripts/update-rates.sh`. Units of each currency per 1 EUR.\n'
    'enum Rates {\n    static let date = "%s"\n    static let perEuro: [String: Double] = [\n        "EUR": 1,\n%s\n    ]\n}\n' % (date, body))
print("rates of", date)
P
