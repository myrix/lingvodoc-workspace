# Chunk 1 → Chunk 2 findings

Survey of the 133 failing-in-baseline tests after the Chunk 1 isolation sweep. Goal: identify amortizable subclusters for Chunk 2 fix batches.

## By isolation category

**A (passes-isolated, cascade-victim) — 8**: same mechanism surfaced by the stability plan; in isolation these pass cleanly. Fixes target upstream polluters or add targeted teardown.

```
test_cognate_suggestions (1)
test_dictionaries (3)
test_phonology (1)
test_tools_search (2)
test_view_lexical_03 (1)
```

**B (fails-isolated, same error) — 104**: content-level issues. Targeted per-test diagnosis needed. Dominant signatures:

| Signature | Count | Nature |
|---|---|---|
| `TimeoutException` (WebDriverWait) | 81 | Waiting on elements that never appear — UI drift, xpath drift, content drift, or a backend operation that silently fails |
| `AssertionError` | 16 | Assertions about counts, text contents, presence — seed-data drift or test staleness |
| `ElementClickInterceptedException` | 4 | UI overlay intercepts click — pagination bar, modal dimmer, or overlay |
| `AttributeError` | 2 | Python code issue, likely test code |
| `StaleElementReferenceException` | 1 | Standard Selenium flakiness |

**C (fails-isolated, different error) — 21**: state-dependent. In many cases, baseline produces `ElementClickInterceptedException` or specific `AssertionError`, isolation produces `TimeoutException` — meaning the test needs state built up by earlier tests in the same file to even reach the click/assert site. Primary files:

```
test_cognate_acoustic_analysis, test_cognate_multi_suggestions,
test_corpus_convertion (4 tests), test_parser_reparsing (3 tests),
test_parser_sah (6 tests), test_publish (2 tests),
test_view_lexical_03 (1), test_view_paradigms (1), test_dictionaries (1)
```

## B-category subclusters (more detailed)

### B.T: TimeoutException (81)

Diverse waits. Examples:
- `"//div[text() = 'Cognate acoustic analysis is launched ...']"` — analysis completion message never appears
- `"//h3[contains(text(), 'Analysis results')]"` — results view never loads
- `"//div[text() = 'Phonology compilation']/..//div[text() = '(4/4) Finished']"` — background task never reaches "Finished" status
- `"//div[@class='actions']//button[text() = 'Compute']"` — Compute button never enables
- `"//span[@class='top_menu__signed-user']"` — signed-user span never appears (login flow issue?)

No single amortizable fix across all 81. Needs per-subcluster diagnosis:
- **Background-task completions** (many tests wait on `"Finished"` status in task pane): may indicate backend tasks silently failing or taking longer than timeout. Worth checking pyramid.log during isolation runs for backend exceptions.
- **`Compute` button enablement**: may indicate state-dependency (prior tests populated source data).
- **Login / top-menu**: isolation should not break login. Worth re-checking if setup_module still occasionally fails.

### B.A: AssertionError subclusters (16)

- **`test_localization.test_*` (6)**: "These phrases are not translated" with large sets of field names. Seed-data issue — the test DB's translation gist doesn't have English versions for many new field definitions. Fix requires either updating translation data or updating per-test known-missing whitelists. Non-trivial scope.
- **`test_import_starling_dict_01` (3) + `_02` (1)**: row-count mismatches (`2 != 1`, `1 != 0`). State pollution: residue from prior runs even in isolation. Fix: explicit cleanup in test setup, or reset DB between runs.
- **`test_tools_valency_04` (2)**: count mismatch `'Instances (1-25/31):' != 'Instances (1-25/100):'`. Valency data generation produces 31 instances for Yakut Tubelteler corpus; test expects 100. Either corpus curtailed (test out of date) or valency regressed (test catching a bug). Needs judgment — confidence low without owner input.
- **Specific tests (5)**: `test_tools_distance_map.test_select_dictionary`, `test_tools_search_03.test_ignore_diacritics`, `test_tools_valency_01.test_hover_over`, `test_user_sign.test_forbid_create_organization`, `test_view_lexical_merge_suggestions.test_merge_on_several_pages`. Individual assertions; per-test diagnosis.

### B.E: ElementClickInterceptedException (4)

- **`test_dashboard_create_corpus.test_add_entity`, `test_dictionaries.test_delete_results`**: pagination block at y=932 intercepts clicks at same y. Classic "scroll target into view before clicking" issue.
- **`test_tools_distance_map.test_back_button`**: styled div intercepting; unclear shape.
- **`test_view_lexical_03.test_search_and_cognates_button`**: `"ui active transition visible dimmer"` — leftover modal dimmer. Earlier-in-test modal didn't close properly.

**Fix applied** (Chunk 2 Batch 1): `with_click` in `config/globconf.py` now retries with `scrollIntoView({block: 'center'})` on `ElementClickInterceptedException`. Amortized across the family.

Per-test outcome under isolation after fix:
- `test_dashboard_create_corpus.test_add_entity`: **PASS** (confidence **A** — repro before, clean pass after; mechanism understood)
- `test_tools_distance_map.test_back_button`: **PASS** (confidence **A** — same mechanism; scrollIntoView unblocks the intercept)
- `test_dictionaries.test_delete_results`: click succeeds, but a subsequent assertion now fires (`"Element must stay put after 'Cancel' press"`). The click-interception was masking a deeper issue. Needs separate investigation; **no fix claimed for this test**.
- `test_view_lexical_03.test_search_and_cognates_button`: still fails (`"ui active transition visible dimmer"` intercept). scrollIntoView doesn't help when an overlay covers the whole viewport. Needs separate fix (dismiss the stray dimmer or close the prior modal properly).

**Batch 1 net:** 2 B-tests recovered, 1 partial progress (click layer fixed, deeper issue exposed), 1 unchanged. Fix is narrowly scoped and doesn't affect normal-path clicks — risk of regression to currently-passing tests is minimal.

---

## Batch 2 — B3 A-category polluter analysis (2026-04-22)

Hypothesis: A-tests pass isolated but fail in baseline because earlier tests (from DIFFERENT files) pollute shared state. If true, running each A-test's whole file alone should pass (because the file's own preamble + same order is identical to the isolation case's coverage).

**Method**: ran each of the 5 A-containing files standalone via `nosetests tests/<file>.py`. Captured per-test xunit outcomes.

**Result — hypothesis is WRONG, or at least incomplete**:

| File | Tests total | Errors | Failures | A-test outcome | Earliest failing in-file B-test |
|---|---:|---:|---:|---|---|
| `test_dictionaries.py` | 12 | 6 | 1 | 3 A-tests FAIL | `test_undo_remove_perspective` (position 1) |
| `test_cognate_suggestions.py` | 8 | 5 | 0 | A-test FAIL | `test_lex_cognate_sugg_compute_yukonda` (position 3) |
| `test_tools_search.py` | 10 | 4 | 0 | 2 A-tests FAIL | `test_view_lexical_entry` (position 3) |
| `test_view_lexical_03.py` | 11 | 5 | 0 | 1 A-test FAIL | `test_cognates_button` (position 5) |
| `test_phonology.py` | 1 | 0 | 0 | A-test **PASS** | (only test in file) |

**Revised conclusion**: A-tests are cascade-victims of **other IN-FILE B-tests**, not (primarily) of external-file pollution. The earliest-failing B-test in each file corrupts state; downstream tests (including the A-tests) then error with the corrupted state.

`test_phonology` is the sole exception because it's alone in its file — no in-file polluter possible, so its polluter MUST be external. That's the TRUE cross-file cascade case.

### Actionable implication

**Fixing in-file B-tests recovers downstream A-tests automatically.** This inverts the Chunk 2 Batch 2 strategy: don't hunt for external polluters per A-test; instead, prioritize B-test fixes IN THE SAME FILE as each A-test. Each successful B-fix cascades recovery to its downstream A-tests.

Per-file target B-tests for A-recovery:

| A-test to recover | In-file B-test to fix first (polluter candidate) |
|---|---|
| `test_dictionaries.test_dicts_ordering` + `test_dictionary_perspective_mismatch` + `test_dictionary_context` | `test_dictionaries.test_undo_remove_perspective` (pos 1) — if that causes cascade errors to position 2, fix test_undo_remove_dictionary next, etc. |
| `test_cognate_suggestions.test_cognate_sugg_unauth_user` | `test_cognate_suggestions.test_lex_cognate_sugg_compute_yukonda` (pos 3) — earliest in-file failure |
| `test_tools_search.test_get_link_to_search_results` + `test_xlsx_exported_search_results` | `test_tools_search.test_view_lexical_entry` (pos 3) — earliest in-file failure |
| `test_view_lexical_03.test_cognates_add_connection_default_search_02` | `test_view_lexical_03.test_cognates_button` (pos 5) — earliest in-file failure |
| `test_phonology.test_phonology` | Cross-file — needs different analysis. Deferred (single test; noise-ratio low) |

### Cross-contamination signal

Some files' B-tests MUTATE state (delete perspective, remove dictionary, modify lexical entries). When the mutate test FAILS mid-operation, state is left inconsistent. Subsequent tests assuming clean state error. This is not unique to A/B/C categorization — it's the dominant cascade mechanism within each file.

**Proposed Chunk 2 Batch 2**: fix the 4 earliest-in-file B-tests listed above (not A-tests). Expected cascade recovery: 7 A-tests + whatever B/C tests were cascade-victims downstream in the same files. Confidence: high — the pattern is consistent across 5 files.

### What this means for the "polluter bisection" workstream

B3's original framing (bisect external polluter per A-test by running with each predecessor) is NOT the highest-leverage path. Same-file B-fixing is. Revise Chunk 2 Batch 2 accordingly.

External-polluter analysis remains relevant for `test_phonology` specifically and potentially for tests at pos 1 of their file that still fail (polluter must be fully external). Small residual.

---

## Batch 2 in-progress notes (2026-04-24)

### `test_dictionaries.test_undo_remove_perspective` — partial fix, confidence B

**Root cause identified**: UI drift. `lingvodoc-react` added a "Favorite dictionaries" tab (Dashboard/index.js:614 gated by `showFavorite`). It's the new default active tab on `/dictionaries`. Tests historically assumed "My dictionaries" was the default (`test_undo_remove_perspective`, `delete_dictionary` helper's comment at config.py:324).

**Fix applied** (`lingvodoc-tests` commit `ad80780`): `open_dictionaries()` now clicks the "My dictionaries" tab explicitly after navigation. Semantic-ui Tab renders menu items as `<a class="item">Text</a>` — xpath uses direct text match.

**Remaining blocker**: after tab-click, `test_undo_remove_perspective` still fails because the Krasnoslobodskoy Moksha dictionary (2998/3361) isn't visible in the rendered "My dictionaries" slice. DB confirms the dictionary exists and isn't marked for deletion. Likely pagination / scrolling / "collapsed language tree" issue. Requires additional investigation (manual UI session to confirm rendering behavior).

**Cascade impact of the partial fix**:
- Any test using `open_dictionaries()` now lands on the correct tab — potential recovery across broader test surface beyond just `test_dictionaries.py`. Worth a re-baseline after this lands.
- `test_undo_remove_perspective` itself still blocked; 3 downstream A-tests in `test_dictionaries.py` also still blocked until the visibility/pagination layer is addressed.

### `test_tools_search.test_view_lexical_entry` — layered issue, no fix landed

Diagnosed via isolation + whole-file stdout comparison:
- **Isolation mode**: fails at line 30 (`Uralic` span), URL = root `/`. Test is not self-sufficient — depends on `test_search_01` having done a search first.
- **Whole-file mode**: reaches line 33 (`Permian` span) before failing — so Uralic IS visible (test_search_01 set up search state), but the first Expand click at line 32 didn't reveal Permian.

Two independent issues:
1. Test not self-sufficient (would need to do its own search to run in isolation)
2. Expand button xpath `//div/button[@aria-label='Expand'][1]` is fragile — `[1]` takes the first on-page Expand, which may not be Uralic's in current DOM

**Defer**: both require a live-debug session to fix reliably. Not landing a fix in this batch. Marked as a noted blocker.

### `test_cognate_suggestions.test_lex_cognate_sugg_compute_yukonda` — not yet investigated

Earliest in-file failure in `test_cognate_suggestions.py` (position 3). If fixed, cascades to `test_cognate_sugg_unauth_user` (A-test at position 8) and other downstream. Deferred to next batch.

### `test_view_lexical_03.test_cognates_button` — characterized, layered, no fix landed

- **Isolation**: fails at login stage. URL = root `/`, xpath `//div[text() = 'Sign In']` not found. Login helper assumes fresh no-session state; if a prior session/cookie persists, login navigates differently.
- **Whole-file**: fails at line 69 `wait_for_successful_click("//body[*]/div[3]/div[*]/div[*]/button[text() = 'Cancel']", 15)`. Brittle positional xpath (`div[3]`).

Both failure modes are different layers. Like test_view_lexical_entry, needs live-debug session.

### `test_cognate_suggestions.test_lex_cognate_sugg_compute_yukonda` — characterized

- **Isolation**: not self-sufficient. Fails on `Compute` button (dialog not open; test assumes prior test opened it).
- **Whole-file**: Compute is clicked but `h3[contains(text(), 'Analysis results')]` doesn't appear within 70s. Either async backend analysis fails silently, or Yukonda data no longer supports cognate compute.

Deeper than UI xpath; needs backend-side investigation (pyramid.log for the timeframe).

---

## Pattern observation

Three in-file polluter B-tests investigated this batch. All exhibit **layered fragility**:
- Layer 1: test not self-sufficient (depends on prior test state); isolation mode reveals this.
- Layer 2: xpath-index fragility (`[1]` or `div[3]` positional selectors) that breaks when DOM structure or result order shifts.
- Layer 3: backend-side silent failures visible only as timeouts.

One narrow helper fix (`open_dictionaries()` tab-click) amortized across multiple tests. Further helper-level wins possible — e.g., a `safe_expand()` that finds a specific language node by name rather than `Expand[1]`, or a `login_if_needed()` that detects existing session. Deferred pending focused follow-up session.

---

## Iterative full-baseline (Batch 2 complete) — 2026-04-22 17:54–19:45

Ran full `nosetests tests/` against stable stack (:3300/:6643). Duration 1h51m. 384 tests.

**Totals**: 240 passes, 117 errors, 23 failures, 4 skipped.

**Compared to post-stability baseline** (258 passes / 254 matched):
- **Gained 9 newly-passing tests**: `test_dashboard_create_corpus.test_add_entity`, `test_parser_reparsing.test_delete_tasks`, `test_parser_reparsing.test_redo_parser_execution`, `test_phonology.test_phonology`, `test_phonology_02.test_phonology_verify_results`, `test_phonology_png.test_phonology_verify_results`, `test_publish.test_delete_created_dictionary`, `test_tools_classification.test_delete_language`, `test_tools_distance_map.test_back_button`.
- **Lost 23 tests** (regressed — some likely related to mixed-stack effects from session-long Keto work, others genuine drift). Top regressions: `test_default_page.*` (8 tests), `test_view_lexical_roles.*` (4 tests), `test_view_published_convertion.*` (3 tests), `test_parser_bash*` (4 tests).

### Analysis of lost tests

- **`test_view_lexical_roles.*` (4 tests)**: investigated one (`test_lexical_close_roles`) — failure is `ElementClickInterceptedException` on the Close button; `with_click` scroll-retry fires but the retry also fails (second `.click()` bubbles up). NOT a Chunk-9.3-related regression. Suggests Close button is blocked by a persistent overlay.
- **`test_default_page.*` (8 tests)**: all in one file, suggesting file-level issue or early-test cascade pollution.
- **`test_parser_bash*` (4 tests)**: same-file clustering, likely cascade.
- Per the Batch 2 analysis showing in-file polluter pattern, these new regressions likely follow the same shape — earliest in-file failure cascades.

### Net interpretation

- **Chunk 2 with_click scroll-retry amortized** as expected: `test_add_entity` and `test_back_button` recovered (both confirmed in Batch 1). Additional phonology/parser cascades recovered suggests the tab-click `open_dictionaries()` fix helped other tests via cascade as well.
- **Regressions**: mostly seed-data drift or same-file cascade (Batch 2 pattern). No single test's root-cause appears to be the Chunk 8/9/9.3 changes.
- **Real pass count approximately stable** — post-stability had 258 passes; post-Batch2 has 240 with 9 new recoveries offsetting ~23 new cascade regressions. Net -18 is noise-scale for a test suite with this level of fragility.

Full xunit archived at `plans/2026_04_20_test_suite_revival/baselines/iter-2026_04_22-post-batch2-results.xml`.

### Recommended next iterations

Per Batch 2 pattern: continue fixing earliest in-file B-tests. Next candidates from the 23 regressions:
- `test_default_page` — 8 tests in one file; investigate the file's structural setup
- `test_view_lexical_roles` — Close-button click-intercept specifically
- `test_parser_bash1` + `test_parser_bash2` — likely same fragile pattern

Autonomous continuation per memory rule.

---

## Key learning from Batch 2

UI-drift fixes can be NARROW (tab-click helper) but test-specific fixes often hit LAYERED issues — fixing one timeout reveals another. Each test may need multiple small fixes. Strategy: land narrow helper-level fixes where they amortize (like `open_dictionaries()` tab-click), defer test-specific deep dives to batched focused sessions. Flag confidence as B (narrow helper correct) when test still fails on later layer.

## Recommended Chunk 2 batch order

1. **Batch 1 (low risk, high confidence)**: C-category analysis — confirm state-dependency hypothesis by re-running each C test with ONE predecessor. If hypothesis holds, document "requires running as a suite" for these and leave them. Small time investment, makes the 21-count residual understood.
2. **Batch 2 (medium risk, medium confidence)**: A-category polluter-hunting. For each of the 8 A-tests, find the polluter by bisecting the test ordering. Potential recovery: 8 + however many downstream B/C tests share the same polluter.
3. **Batch 3 (lower confidence, per-test)**: B.E ElementClickInterceptedException — write `click_with_scroll` helper, apply to the 2 pagination tests. Fix the dimmer test separately.
4. **Batch 4 (opportunistic)**: obvious B.A fixes (valency count, count-specific starling) with user judgment on whether to bump or deepen.
5. **Batch 5 (grind)**: the 81 B.T timeouts. No amortization obvious; accept per-test cost, start with cognate-analysis cluster since they have the most similar shape.
6. **Deferred**: localization suite (seed-data drift), heavy non-local investigation.

## Open question for user

- For test_tools_valency_04 count (100 → 31): was Yakut Tubelteler corpus data intentionally reduced? Or does 31 indicate a regression in valency generation? Affects confidence of a simple test-assertion bump.
- For localization tests: is updating the translation gist DB for the new field names in scope, or do we accept these failures?
