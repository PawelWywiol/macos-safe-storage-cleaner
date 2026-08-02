#!/bin/bash
# Checks that every source URL in rules.json and sweeps.json actually resolves.
#
# This exists because a fabricated citation is invisible to the unit tests: they can assert
# that a rule *has* an https source, not that the page is real. One shipped rule cited a URL
# that had never existed. Run this in CI and before touching the catalog.
#
# It verifies reachability, not that the page supports the claim — that part is still a
# human job, and the reason a rule may only be marked "safe" after someone has read the source.
set -uo pipefail

cd "$(dirname "$0")/.."

RULES="Sources/SafeStorageCore/Resources/rules.json"
SWEEPS="Sources/SafeStorageCore/Resources/sweeps.json"
USER_AGENT="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"
failures=0
checked=0

# Hosts that answer 403 to any non-browser client. Reachability cannot be established, so a
# rule citing one of these must not be in the "safe" tier.
ALLOW_403="autodesk.com"

while IFS=$'\t' read -r id tier url; do
    checked=$((checked + 1))
    read -r code final < <(
        curl -s -o /dev/null -w "%{http_code} %{url_effective}" -L --max-time 25 -A "$USER_AGENT" "$url"
    )

    if [ "$code" = "200" ]; then
        # A permanent redirect still answers 200 after -L, so a stale citation looks healthy.
        # bun.com/docs/install/cache passed this script for weeks while 308-ing elsewhere.
        if [ "${final%/}" != "${url%/}" ]; then
            echo "warn  $id  cited URL redirects to $final — update the citation"
        fi
        continue
    fi

    if [ "$code" = "403" ] && echo "$url" | grep -q "$ALLOW_403"; then
        if [ "$tier" = "safe" ] || [ "$tier" = "caveat" ]; then
            echo "FAIL  $id  cites a bot-blocked host but is tier '$tier' — must be report-only"
            failures=$((failures + 1))
        else
            echo "warn  $id  $code (host blocks bots; rule is report-only, accepted)"
        fi
        continue
    fi

    echo "FAIL  $id  HTTP $code  $url"
    failures=$((failures + 1))
done < <(python3 -c "
import json
for r in json.load(open('$RULES'))['rules']:
    print(r['id'], r['tier'], r['source'], sep='\t')
for s in json.load(open('$SWEEPS'))['sweeps']:
    print('sweep:' + s['id'], s['tier'], s['source'], sep='\t')
")

echo "---"
echo "checked $checked sources, failures: $failures"
exit $((failures > 0))
