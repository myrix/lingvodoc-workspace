#!/bin/bash
cd /home/myrix/claude-code/lingvodoc/workspace/lingvodoc-tests/frontend
OUT=/tmp/iter-b3
: > "$OUT/summary.tsv"
echo "START $(date -u +%FT%TZ)" > "$OUT/log.txt"

# File → list of (A-test name) within that file
declare -A A_TESTS
A_TESTS["test_cognate_suggestions"]="test_cognate_sugg_unauth_user"
A_TESTS["test_dictionaries"]="test_dicts_ordering test_dictionary_perspective_mismatch test_dictionary_context"
A_TESTS["test_phonology"]="test_phonology"
A_TESTS["test_tools_search"]="test_get_link_to_search_results test_xlsx_exported_search_results"
A_TESTS["test_view_lexical_03"]="test_cognates_add_connection_default_search_02"

for file in test_cognate_suggestions test_dictionaries test_phonology test_tools_search test_view_lexical_03; do
  safe=$file
  xunit="$OUT/${safe}_whole_file.xml"
  stdout="$OUT/${safe}_whole_file.stdout"
  
  START=$(date +%s)
  HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3300 SELENIUM_BROWSER=chrome \
    /home/myrix/.local/lingvodoc-tests-venv/bin/nosetests \
    --nocapture --nologcapture \
    --with-xunit --xunit-file="$xunit" \
    "tests/${file}.py" > "$stdout" 2>&1
  EXIT=$?
  ELAPSED=$(( $(date +%s) - START ))
  
  # For each A-test in this file, extract its outcome from the xunit
  for target in ${A_TESTS[$file]}; do
    # Parse xunit
    outcome="?"
    if [ -s "$xunit" ]; then
      # Look for <testcase name="test_X"> followed by </testcase> (pass) or containing <failure> or <error>
      if grep -q "<testcase classname=\"${file}\" name=\"${target}\"" "$xunit"; then
        if grep -A1 "<testcase classname=\"${file}\" name=\"${target}\"" "$xunit" | grep -q "<failure\|<error"; then
          outcome="FAIL"
        else
          outcome="PASS"
        fi
      fi
    fi
    printf '%s\t%s\t%s\t%ds\n' "$file" "$target" "$outcome" "$ELAPSED" >> "$OUT/summary.tsv"
    echo "[whole-file $file] target=$target outcome=$outcome elapsed=${ELAPSED}s" >> "$OUT/log.txt"
  done
done

echo "END $(date -u +%FT%TZ)" >> "$OUT/log.txt"
echo "SUMMARY:" >> "$OUT/log.txt"
cat "$OUT/summary.tsv" >> "$OUT/log.txt"
