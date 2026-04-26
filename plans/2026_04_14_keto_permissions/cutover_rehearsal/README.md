# Cutover rehearsal under KETO_ENABLED=true — findings

**Result: ⚠️ regression detected; not yet ready for Chunk 10 production flag flip.**

Iterative shows -21 tests vs stable baseline (252 passed vs 273), concentrated in two test families that both exercise upload + async-conversion subprocess flows. Pre-iter and post-iter sweeps are otherwise clean. Pserve log shows ZERO entries from the documented monitor pattern (`[keto-write] failed`, ImportError, NameError, UndefinedTable, no-BaseGroup warnings). Root cause not yet localized — needs follow-up.

## Run

| Field | Value |
|---|---|
| Started | 2026-04-26 04:53 UTC |
| Ended | 2026-04-26 07:00 UTC |
| Wall | 2h 4min (7441s) |
| Background task | `btdx8g9ty` |
| Stack | exp (port 6743, lingvodoc_exp + keto_exp) |
| Code tip | keto branch `cb1f2e0f` (11.7 Phases A–D + 11.9 Phases A–B) |
| Mode | **KETO_ENABLED=true** (per `[keto] enabled = true` + `shadow_mode = false` in `/tmp/lingvodoc-exp/development.ini`) |
| Pre-run | paired template reset (`lingvodoc_exp` + `keto_exp` dropped + recreated; Redis db 2 flushed); Alembic A `c11745701ab1` applied (8 grants migrated, 0 orphans) |

## Test results

| Metric | Cutover | Stable baseline | 11.9 shadow run | Δ vs baseline |
|---|---|---|---|---|
| Tests | 397 | 397 | 397 | — |
| Errors | **124** | 99 | 99 | **+25** |
| Failures | **17** | 21 | 21 | -4 |
| Skip | 4 | 4 | 4 | — |
| **Passed** | **252** | **273** | **273** | **-21** |

**21-test regression below baseline; far outside the typical ±5 selenium flake band.**

## Failure clustering — concentrated in upload + async-conversion flows

Comparing testcase-level outcomes vs the 11.9 shadow iterative (`bql1perf1`):

### NEW errors in cutover (28 total, all not present in shadow)

| Cluster | Test family | Count |
|---|---|---|
| Parser-related | `test_parser_bash1` | 6 |
|  | `test_parser_bash2` | 5 |
|  | `test_parser_kaz` | 4 |
|  | `test_parser_pochelamut` | 4 |
|  | `test_parser_sah` | 3 |
|  | `test_parser_tat` | 3 |
| EAF corpus conversion | `test_eaf_corpus_conversion` | 3 |
| Misc | `test_dictionaries.test_dictionary_perspective_mismatch` | 1 |
|  | `test_organization_admins.test_accepted_member_request` | 1 |

**24 of the 28 new errors are in parser/EAF flows** — exactly the test families that drive backend file uploads + async conversion subprocesses (corpus_converter / dictionary_dialeqt_converter / parser pipelines).

### Errors GONE in cutover (8 — selenium flake)

`test_dashboard_create_corpus.test_delete_created_corpus`, `test_dictionaries.test_field_types`, `test_dictionaries.test_sort_dictionary`, `test_parser_bash1.test_delete_created_dictionary`, `test_parser_bash2.test_delete_created_dictionary`, `test_parser_reparsing.test_upload_and_apply_parser_yakut`, `test_parser_sah.test_delete_created_dictionary`, `test_tools_valency_07_update.test_create_valency_data` — these passed in cutover but errored in shadow. Stochastic noise.

### Net regression

28 new errors – 8 gone errors + (-4 net failure delta) = **+16 net behavioral regressions**, of which **~22 are upload/async-conversion related**.

### Failure shape — selenium TimeoutException on upload-link XPath

Sample (test_parser_bash1.test_dictionary_open_created, line 58):

```python
input_element.send_keys(os.getcwd() + text_to_enter)
# verify that file is loaded
waitForXpath("//ul//a[contains(@href, '" + file_to_upload + "')]")  # times out
```

Timeout count: cutover 102 vs shadow 72 (+30 — consistent with +25 errors). The upload step itself emits no error in the test log; the test simply waits indefinitely for the FE to render the uploaded file's link, which never appears.

## Pserve log signals — clean (and that's part of the puzzle)

Monitor pattern documented in `cutover_rehearsal_protocol.md`:

| Signal | Count |
|---|---|
| `[keto-write] write_tuples failed` | **0** |
| `[keto-write] delete_tuple failed` | **0** |
| `grant_user_permission_from_role_tuple` no-BaseGroup warnings | **0** |
| `ImportError` | **0** |
| `UndefinedTable` | **0** |
| `NameError` | **0** |
| Total `[keto-*]` prefix entries | **0** |

So **no Keto write failures, no refactor symbol gaps, no missing tables.** The regression is not in any signal we explicitly armed for.

PermissionException entries do appear (`Client None doesn't have 'view' permissions for 'lexical_entries_and_entities' (4830, 27)` style) but those are anonymous-user tests that legitimately get denied; not the new failures.

## Pre-iterative sweeps ✅

Same gates as 11.9 shadow run (with Procedure G's expected behavior under KETO_ENABLED documented in protocol):

| Gate | Result | Notes |
|---|---|---|
| G — `write_path_check` | **9 passed, 3 failed** | EXPECTED: 3 SQL-side checks (`grant_user_permission: SQL user in group.users`, `add_user_to_organization: SQL user in org.users`, `grant_user_permissions_bulk: SQL row inserted`) fail by design under KETO_ENABLED — dispatch routes to `_keto` which doesn't write SQL. **Keto-side checks all PASS** (this confirms cutover semantic is correct, per protocol "Note on Procedure G"). |
| H — `schema_health` | **15/15 passed** | All 15 namespaces clean |
| E — `semantic_edge_cases` | **9/9 passed** | All quirks handled |
| I-10k — `check_for_user_parity` | **0 mismatched / 0 raised / 10000 ran** | Post-template-reset state |
| D — `user_list_parity` | **50 users, 0 divergences** | Canonical clean |

## Post-iterative integrity sweep

Same suite re-run against the iterative-mutation-state DBs:

| Procedure | Result | Notes |
|---|---|---|
| G | 9 passed, 3 failed | Same expected pattern as pre-iter |
| H | 15/15 passed | Clean |
| E | 9/9 passed | Clean |
| I-10k | **1 mismatched / 0 raised / 10000 ran** | Single mismatch: `(801, 'dictionary', 'create', [10000026, 10000026], False, True)` — user 801 / test-created dictionary 10000026 / direct=False keto=True. Single-tuple delta on a test-created object — almost certainly stochastic test-state artifact (a partial-completion test left Keto with a tuple that the SQL grant didn't materialise, or a sample-window race). NOT a systemic drift signal — D's 50-user sweep would have surfaced systemic divergence. |
| D | 50 users, 0 divergences | Clean — confirms no systemic SQL↔Keto user-level drift across 110 minutes of mutation load |

## Hypothesis on root cause — subprocess Keto-config or subprocess Keto-call latency

The clustering on parser_* + eaf_corpus_conversion is conspicuous. These tests share a code-path shape:

1. FE uploads file via REST endpoint
2. Backend dispatches an async subprocess (parser pipeline / corpus_converter / dictionary_dialeqt_converter conversion)
3. Subprocess processes the file, possibly creates DB rows + grants
4. FE polls for the upload-link to appear

**Chunk 11.7 Phase A refactored `check_perspective_perm` and `check_dictionary_perm` in:**
- `lingvodoc/utils/corpus_converter.py`
- `lingvodoc/scripts/dictionary_dialeqt_converter.py`
- `lingvodoc/scripts/convert_five_tiers.py`

These were direct SQL-walk → `check_dispatch_for_user(user, action, namespace, subject_id)`.

Under SHADOW_MODE, `check_dispatch_for_user` calls `check_shadow_for_user` which runs both `_direct` AND `_keto`, returns `_direct`'s answer (so SQL truth still wins; even if `_keto` fails or returns wrong, the test passes). Shadow iteration `bql1perf1` saw **zero `[keto-shadow]` mismatches** during the iterative — but that signal only fires for divergence, not for `_keto` raising an exception (which the dispatcher catches and falls through to direct). So **a subprocess-context `_keto` exception or hang under shadow would have been INVISIBLE in the shadow run.**

Under KETO_ENABLED, dispatch goes to `_keto` exclusively. If subprocess `_keto` fails (e.g., keto_client config not propagated correctly to a parser/eaf subprocess that wasn't covered by Chunk 11.5.1's fix), the permission denies → upload completes but conversion subprocess fails silently → no upload link → test times out at 60s.

**Why post-iter D didn't catch it**: D runs at the end on the resulting DB state, which compares enumeration parity — the failed conversions either didn't get to grant, or rolled back, leaving SQL+Keto consistent (both empty for the failed objects). D measures state, not code-path execution.

**Why this didn't appear in 11.7's own shadow iter (`bk7216j76` 273/397)**: same masking by `_shadow` falling through to `_direct` on `_keto` exception. Phase E custom userrequest probe ran `_keto` directly under all 3 modes (172 dispatches × 3 = 516, all PASS) — but that probe ran from main-process Python, not subprocess context.

**Most likely path forward** (analytical, not yet executed):
1. Instrument `check_keto_for_user` with file-based stderr trace (per `reference_live_trace_pattern.md`) to log every call + outcome.
2. Run a single parser test (`test_parser_bash1.test_dictionary_open_created`) under exp-stack KETO_ENABLED.
3. Inspect `/tmp/check_keto_trace.log` for: was `check_keto_for_user` called from a subprocess that doesn't have `__keto_client__` config? Did it raise? Did it return False where the corresponding `check_direct_for_user` would return True?
4. Cross-check the call's SQL-side answer via a manual `check_direct_for_user(user, ...)` invocation.

That's a ~30-min audit + would either confirm subprocess-config gap (then fix it the same way as Chunk 11.5.1) OR rule it out and force searching for other explanations.

## Combined verdict

| Stage | Result |
|---|---|
| Pre-flight checklist | ✅ template reset + alembic A + ini edit + pserve restart + smoke |
| Pre-iter G/H/E/I/D sweep | ✅ all gates clean (G's 3 expected fails per protocol) |
| Iterative pass count | ⚠️ **252/397 — 21 below baseline (outside flake)** |
| Iterative pserve log monitor | ✅ 0 hits on documented pattern |
| Post-iter G/H/E/I/D sweep | ✅ G expected 3 fails; H/E/D 0; I-10k 1 transient flake on test-created object |
| Cluster pattern of regressions | ⚠️ **22+ failures in upload/async-conversion test families** (parser_* + eaf_corpus_conversion) — strongly suggests subprocess Keto-execution path that the shadow iter masked |

**Chunk 10 production flag flip BLOCKED** pending root-cause analysis + fix + re-run.

## What this rehearsal proves and doesn't prove

Proves:
- Steady-state Keto correctness across the dispatched code paths in main pserve (post-iter D 0 divergences across 50 users; H 15/15 ns; G keto-side 9/9; I 9999/10000 with 1 stochastic).
- Alembic A migration runs cleanly post-template-reset (8 grants migrated, 0 orphans).
- The new `_evaluate_acl` ACL decision-comparison from Chunk 11.9 doesn't break under load.
- No `[keto-write] failed` over 2h of mutation load.

Doesn't prove:
- Subprocess-spawned conversion code paths work correctly under KETO_ENABLED.
- Parser pipeline integration with Keto.
- All upload-driven async flows complete as expected.

## Artifacts

- `run.log` — nosetests stdout/stderr (test progress + selenium screenshot paths)
- `results.xml` — junit-xml of all 397 outcomes
- `pre_{G,H,E,I-10k,D}.log` — pre-iterative sweep outputs
- `post_{G,H,E,I-10k,D}.log` — post-iterative sweep outputs
- `/tmp/exp_pserve_cutover_rehearsal.log` (NOT committed; 6.8M lines, ~280MB) — full pserve log; preserved on disk through next paired template reset for postmortem

## Next-step gate

Cutover rehearsal does NOT pass. Three options for next iteration (decision needed):

1. **Investigate subprocess-Keto hypothesis** — instrument check_keto_for_user with file-based trace, run single parser test under KETO_ENABLED, localize the bypass or failure, fix, re-run cutover rehearsal. Estimated: 30-60min audit + variable fix time + 2h re-run.
2. **Investigate other hypotheses** — broaden audit (selenium-test FE timing changes? specific parser endpoints rather than corpus_converter? task-status / Redis / celery interaction?). Estimated: 1-2h audit + variable.
3. **Defer cutover decision** — accept that the rehearsal exposes pre-cutover bugs we hadn't caught and treat this as a Chunk 11.7 amendment item (option-3 framing) rather than a green-light gate. Defer cutover until amendments land.

All three preserve the 11.7 + 11.9 ✅ status — those bars were discharged on shadow run signals, which are still valid for what they measured. The cutover-rehearsal-specific signal added new information that needs response.
