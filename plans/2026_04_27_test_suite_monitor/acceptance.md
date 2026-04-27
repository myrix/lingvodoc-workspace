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

## Chunk 8 — End-to-end real iterative

(pending — to be filled when executed)
