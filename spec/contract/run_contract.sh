#!/usr/bin/env bash
# Live Notion contract test (Layer 2).
#
# POSTs the exact payload journal_core.buildPayload produces to /v1/pages and
# asserts HTTP 200, proving the real wire contract independent of the KOReader
# UI. Creds are read from config.lua; the token is never printed.
#
#   JOURNAL_CONFIG=/path/to/config.lua spec/contract/run_contract.sh
#
# Requires: lua5.4, dkjson (luarocks install --local dkjson), curl, python3.
set -euo pipefail
cd "$(dirname "$0")/../.."
eval "$(luarocks path 2>/dev/null)" || true
export JOURNAL_CONFIG="${JOURNAL_CONFIG:-simplejournal.koplugin/config.lua}"

lua5.4 spec/contract/gen_payload.lua
TOKEN="$(lua5.4 -e "io.write(assert(loadfile(os.getenv('JOURNAL_CONFIG')))().token)")"

pass=0; fail=0
for f in payload_simple payload_long; do
    code=$(curl -sS -o /tmp/resp.json -w "%{http_code}" -X POST https://api.notion.com/v1/pages \
        -H "Authorization: Bearer $TOKEN" \
        -H "Notion-Version: 2022-06-28" \
        -H "Content-Type: application/json" \
        --data @"spec/contract/$f.json")
    if [ "$code" = "200" ]; then
        pid=$(python3 -c "import json;print(json.load(open('/tmp/resp.json'))['id'])")
        echo "PASS $f -> HTTP 200, page $pid"
        pass=$((pass + 1))
    else
        echo "FAIL $f -> HTTP $code"
        cat /tmp/resp.json; echo
        fail=$((fail + 1))
    fi
done
echo "contract: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
