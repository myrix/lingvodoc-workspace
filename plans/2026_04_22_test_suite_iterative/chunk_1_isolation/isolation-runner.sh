#!/bin/bash
# Iterative plan Chunk 1: isolation runner.
# Reads the list of failing tests from /tmp/iter-failing-tests.json,
# runs each one ALONE on a fresh chromedriver session against the
# stable stack (:3300), records outcome.
#
# Output per test: /tmp/isolation/<classname>.<name>.xml (xunit)
#                  /tmp/isolation/<classname>.<name>.stdout
# Consolidated: /tmp/isolation/summary.tsv
#               /tmp/isolation/categorization.txt

set -u

OUT=/tmp/isolation
mkdir -p "$OUT"
: > "$OUT/summary.tsv"

cd /home/myrix/claude-code/lingvodoc/workspace/lingvodoc-tests/frontend

# Parse the JSON (jq) and iterate.
python3 -c "
import json
with open('/tmp/iter-failing-tests.json') as f:
    for t in json.load(f):
        print(t['classname'], t['name'], t['type'], sep='\t')
" > "$OUT/targets.tsv"

total=$(wc -l < "$OUT/targets.tsv")
echo "Isolation sweep: $total failing tests to run" | tee "$OUT/log.txt"
echo "START $(date -u +%FT%TZ)" >> "$OUT/log.txt"

i=0
while IFS=$'\t' read -r classname name baseline_type; do
    i=$((i+1))
    safe=$(echo "${classname}.${name}" | tr '/' '_')
    xunit="$OUT/${safe}.xml"
    stdout="$OUT/${safe}.stdout"

    START=$(date +%s)
    HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3300 SELENIUM_BROWSER=chrome \
        /home/myrix/.local/lingvodoc-tests-venv/bin/nosetests \
        --nocapture --nologcapture \
        --with-xunit --xunit-file="$xunit" \
        "tests/${classname}.py:${name}" > "$stdout" 2>&1
    EXIT=$?
    ELAPSED=$(( $(date +%s) - START ))

    # Parse xunit for outcome
    iso_outcome="?"
    iso_type=""
    if [ -s "$xunit" ]; then
        errors=$(grep -oP 'errors="\K[0-9]+' "$xunit" | head -1)
        failures=$(grep -oP 'failures="\K[0-9]+' "$xunit" | head -1)
        if [ "$errors" = "0" ] && [ "$failures" = "0" ]; then
            iso_outcome="PASS"
        elif [ "$errors" != "0" ]; then
            iso_outcome="ERROR"
            iso_type=$(grep -oP '<error type="\K[^"]+' "$xunit" | head -1)
        elif [ "$failures" != "0" ]; then
            iso_outcome="FAIL"
            iso_type=$(grep -oP '<failure type="\K[^"]+' "$xunit" | head -1)
        fi
    fi

    # Category: A = isolation-PASS, B = same error, C = different error / flaky
    category="?"
    if [ "$iso_outcome" = "PASS" ]; then
        category="A"
    elif [ "$iso_type" = "$baseline_type" ]; then
        category="B"
    else
        category="C"
    fi

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$classname" "$name" "$baseline_type" "$iso_outcome" "$iso_type" "$ELAPSED" "$category" \
        >> "$OUT/summary.tsv"

    printf '[%3d/%3d] %6ds %-8s %-1s %s.%s\n' \
        "$i" "$total" "$ELAPSED" "$iso_outcome" "$category" "$classname" "$name" \
        >> "$OUT/log.txt"
done < "$OUT/targets.tsv"

echo "END $(date -u +%FT%TZ)" >> "$OUT/log.txt"

# Summary stats
echo "=== CATEGORIZATION ===" >> "$OUT/categorization.txt"
awk -F'\t' '{cat[$7]++} END {for (c in cat) print c": "cat[c]}' "$OUT/summary.tsv" \
    >> "$OUT/categorization.txt"
cat "$OUT/categorization.txt"
