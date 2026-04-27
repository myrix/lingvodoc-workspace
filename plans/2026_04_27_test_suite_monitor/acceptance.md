# Acceptance — 2026_04_27_test_suite_monitor

Per-chunk acceptance verification. Each entry: what was tested, what passed, what surprised.

## Chunk 7 — Synthetic regression smoke ✅

**Date executed:** 2026-04-27 (~11:25–11:37 local)

**Approach:** injected `raise Exception("synthetic regression for monitor validation")` as the first statement of `test_authors_open()` (first PASS test in baseline order); ran scoped iterative on `exp` via `iterative-launch exp tests/test_authors.py` + `iterative-monitor` in tail-mode against the chunk_12 baseline; invoked `/loop 4m` for the idle-polling path; observed both push (hook) and pull (/loop) signal paths.

**Three real bugs caught — exactly the value the synthetic chunk was designed to deliver:**

### Bug 1: TEST_LINE_RE only matched class-method format
`iterative-monitor` parsed `test_method (test.module.TestClass) ... STATUS` (parens form) but not `module.test_name ... STATUS` (dotted form). lingvodoc-tests are predominantly module-level functions, so first run reported `regressions: []` despite both tests erroring. Fix: added second regex `TEST_LINE_RE_DOTTED` requiring at least one dot in the full name (anchored to avoid matching log lines like `Cleaning ... ok`); main loop tries parens first, falls back to dotted.

### Bug 2: tail-mode dropped partial lines
`line_iter_from_file_tail` used `f.readline()` directly. On regular files, when the writer hasn't yet flushed a newline, `readline()` returns the partial bytes WITHOUT `\n`, then on the next call returns only the *remainder* of the line — both halves fail the per-test regex and the test result is silently dropped. Symptom: post-fix-1, monitor saw 1/2 regressions in tail-mode but 2/2 in stdin replay. Fix: read all available bytes into a buffer, only yield once `\n` is seen. Replay-from-stdin worked all along because pipe stdin is line-buffered by Python.

### Bug 3: hook output missing `hookEventName`
`iterative-monitor-hook.sh` emitted `{continue, hookSpecificOutput: {additionalContext}}` — Claude Code rejected with `Hook JSON output validation failed — hookSpecificOutput is missing required field "hookEventName"`. Visible in the user's session terminal during the smoke. Fix: include `hookEventName: $event_name` (already captured from input JSON) inside `hookSpecificOutput`.

### Final smoke run (after all 3 fixes)

Pipeline: ~57s wall time (paired-reset + alembic + keto+pserve restart + nosetests on test_authors.py).

```
=== alerts.log ===
2026-04-27T11:36:38Z REGRESSION test_authors.test_authors_open baseline=ok current=ERROR
2026-04-27T11:36:54Z REGRESSION test_authors.test_authors_participant_01 baseline=ok current=ERROR
2026-04-27T11:36:54Z COMPLETE   Ran 2 tests in 19.737s
```

state.json: `completed: 2, error: 2, regressions: [test_authors_open, test_authors_participant_01], test_suite_complete: true`.

### Acceptance bar — pass/fail

| Criterion | Result |
|---|---|
| Synthetic regression detected within seconds of test failure | ✅ both regressions in state.json + alerts.log within ~16s of nosetests start |
| Hook surfaces alert on next session event with valid schema | ✅ post-fix-3, `<hook-output>` block injected on UserPromptSubmit + PostToolUse, no validation error |
| `/loop 4m` surfaces alert on next fire (≤4min worst case) | ✅ loop fire #1 (mid-iterative) showed completed=1 + 1 regression; fire #2 (after completion) didn't fire (intervening user prompt + completion already surfaced via hook) |
| `test_authors_participant_01` not a spurious regression | ⚠ N/A — both tests errored (test 1 from synthetic raise; test 2 from cascading selenium timeout because test 1 didn't navigate). Both correctly flagged as regressions vs baseline (both PASS in baseline). |
| Suite completion correctly marked; /loop self-cancels | ✅ test_suite_complete=true on COMPLETE event; CronList → CronDelete(8d46f4a5) cancelled the loop in-session per the directive |
| Revert clean | ✅ `lingvodoc-tests/frontend/tests/test_authors.py` restored manually (gitignored, no `git checkout` available); CHUNK-7-SYNTHETIC marker scrubbed |

### Surprises / lessons

1. **The synthetic caught 3 wiring bugs that would have wasted 3+ hours each on real iteratives** (~110 min lost per faulty run before the failure became obvious). Strongly validates the chunk-7 split.
2. **Replay-from-stdin and tail-from-file behave differently** in subtle ways — I had been validating monitor changes in stdin mode all through chunks 1–2, missing the partial-line bug entirely. Lesson: validation must include the actual production code path (tail mode), not just the convenient one (stdin replay).
3. **Pre-existing `iterative-launch` oddity**: bash script's `exec nosetests` line apparently doesn't replace the bash process — bash stays alive after nosetests exits, in `do_wait` state. Doesn't affect output (run.log gets all nosetests output correctly), but leaves a zombie bash + child pserve. Workaround: `kill -9` the bash post-run. Out-of-scope for this plan; should be a separate investigation if it becomes load-bearing.
4. **/loop 4m fired mid-iterative** (4 min after CronCreate) and correctly reported partial state (completed=1, regressions=1) — the hair-trigger detection works even before completion.

## Chunk 8 ✅ — End-to-end real iterative

**Date executed:** 2026-04-27 (~21:20–23:11 local — ~110 min real time)

**Approach:** unscoped `iterative-launch exp` (full `tests/`) on the exp aux stack with `iterative-monitor` tail-following + `/loop 4m` polling + project-scoped hooks armed + a background Monitor task tailing alerts.log for completion. Compared against the chunk_12 baseline (`final_iterative_v2/results.xml`, 388 tests / 274 ok).

### Final result

```
Ran 397 tests in 6595.472s         (~109.9 min)
ok=280  fail=18  error=95  skip=4
regressions=0  recoveries=0
```

The +9 tests vs baseline (388 → 397) are new tests added to lingvodoc-tests since the baseline was captured 2026-04-26. **Zero regressions** — the post-Keto-cutover state is fully clean against this baseline.

### Acceptance bar — pass/fail

| Criterion | Result |
|---|---|
| Hooks surface regressions naturally as they arrive | N/A — no regressions occurred. Hooks DID surface staleness (see rough-edge below) and the COMPLETE event correctly. |
| `/loop 4m` polls regularly and reports state | ✅ ~27 fires over ~110 min, each producing a clean state snapshot showing `completed=N, regressions=0`. |
| Investigate any actual regressions on MAIN stack | N/A — no regressions to investigate. State machine's "investigate" branch was not exercised. |
| `/loop` self-cancels on `test_suite_complete` | ✅ on COMPLETE event, manually called CronList → CronDelete(59215c08) per the loop directive. (The loop prompt asks Claude to call CronDelete, not the loop itself — this is by design, since cancellation is a Claude-side action.) |
| Capture rough edges as plan amendments | ✅ — see "Rough edges" below. One was fixed in this chunk (staleness threshold); two are noted for follow-up. |

### Rough edges discovered (and what was done about them)

1. **5-min staleness threshold was too tight (FIXED in this chunk, commit `f07c718`).** First 20-min cognate test (`test_cognate_analysis.test_elements_overlapping_2`, baseline ~1205s) caused repeated false-positive "monitor crashed" hook output. Fixed via two-tier replacement: process-alive check (`kill -0 monitor_pid`) for high-confidence "monitor dead" warnings + 25-min soft threshold for low-confidence "long test or hung pipeline" warnings. Verified silent under live load post-fix. Documented in rationale.md §3.5.

2. **Monitor + launch processes don't auto-exit on COMPLETE (NOTED, not fixed).** After nosetests exits, the monitor continues tail-following the (now static) run.log indefinitely; the launch bash stays in `do_wait` (the same hung-bash mystery from chunk 7). Both must be `kill`ed manually post-run. Not load-bearing for monitor correctness, but workflow-papercut. Possible fix later: monitor exits cleanly on COMPLETE event after a grace period; launch script's `exec nosetests` issue investigated separately.

3. **state.json `total: 388` doesn't match actual run size `completed: 397`** (NOTED). The `total` field is initialized from baseline test-count and never updated. Cosmetic — all metrics reference baseline correctly — but progress percentage shown to humans (`completed/total`) becomes >100% near the end of a run with new tests. Possible fix: rename `total` → `baseline_total` to make the semantic explicit (we already have `baseline_total` separately, so just drop `total`).

4. **The `/loop 4m` directive doesn't auto-self-cancel — Claude has to.** Per the loop prompt structure, the cron job fires every 4 minutes regardless; cancellation requires Claude to call CronDelete. This works (and was exercised cleanly), but means the loop will keep firing if the session loses focus or Claude becomes unable to call CronDelete. Acceptable for current usage; could be tightened by having the loop prompt say "if test_suite_complete, exit silently" so the session at least doesn't get spammed even if cancellation slips.

### Surprises / lessons

1. **The pessimistic 110-min estimate was almost exactly right** (109.9 min observed). Stable enough that future planning can use it as the baseline figure.
2. **No regressions** despite ~376 commits since the chunk_12 baseline — the monitoring infrastructure validates the post-Keto-cutover state is healthy. The whole chunk_8 acceptance bar reduced to "no incidents to investigate", which is the best possible outcome for an end-to-end test.
3. **The two-tier staleness fix was a real value-add**, not just chunk-7-style "find the bug before it bites". A 110-min real iterative would have been *unusable* with the original 5-min threshold — the false-positive noise would have buried any real signal. Chunk 8 was the only context where this bug could surface (chunk 7's tests run too fast).
4. **Hook output volume during a 110-min run was tolerable.** ~27 /loop fires + maybe 10-15 hook fires from session prompts = ~40 alert-injections total, each <1KB. No context bloat, no readability issue. Original concern about hook-noise was unfounded for this cadence; would need re-evaluation for a much longer iterative or a hook firing on every line.
