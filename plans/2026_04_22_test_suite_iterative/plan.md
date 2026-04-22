# Lingvodoc test-suite iterative improvement

**Concise, actionable plan. For tradeoffs and decision rationale, see [rationale.md](rationale.md). Verification records as chunks are exercised: `acceptance.md` (to be added when first chunk lands).**

**Chunk status convention** (three states):

- `(draft)` suffix → chunk is under discussion; design may still change.
- no marker → finalized in plan, not yet executed AND verified.
- `✅` suffix → executed AND its acceptance bar exercised; verification recorded in acceptance.md.

## Context

Continuation of work begun by [plans/2026_04_20_test_suite_revival/](../2026_04_20_test_suite_revival/) and [plans/2026_04_21_test_stability/](../2026_04_21_test_stability/). Both prior plans built up a working test suite with a clean regression bar (258/391 passes baseline). This plan picks up the long-tail follow-on work: per-test isolation runner, per-failure categorization, and iterative fix attempts where confidently possible. Distinct from the stability plan (which had a defined endpoint at "cascade mechanism eliminated") — iterative improvement is open-ended, gated by user check-ins.

## Goal

Improve the regression bar by raising the pass count or sharpening the diagnosis quality of remaining failures. Specifically:

1. Categorize each failing test by isolation behavior (passes-isolated vs fails-isolated) — the categorization itself is valuable signal.
2. For categorized tests, attempt fixes when high-confidence; document cause-only when uncertain.
3. Continue until marginal yield drops or user pauses the workstream.

## Scope

- **In:** isolation runner; categorization; fixes for tests, frontend (UI drift, count-bumps), and BACKEND (further N+1s and similar) when confidence is high; documentation of every cause-or-fix per test.
- **Out:** porting to pytest; refactoring test framework; production deployment; resurrecting `lingvodoc/tests/` (separate plan if ever wanted).

## Handoff state from stability plan

- Stable backend stack at `/tmp/lingvodoc-stable` worktree, pserve on `:6643`, isolated Redis db=1 + storage path. See [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md).
- Stable frontend on `:3300` against `:6643` backend.
- Test config: `lingvodoc-tests/frontend/config/config.py` has DEBUG_WEBDRIVER env gate, banner + re-raise on setup_module exception (2026-04-21 commits).
- Backend keto branch tip `3c088167` (parserresult N+1 collapse + language-tree N+1 collapse + EpochType NULL-safe).
- Baseline for comparison: `plans/2026_04_20_test_suite_revival/baselines/post-stability-fix-results.xml` (258 passes, 113 errors, 20 failures, 4 skipped, 391 total).

---

## Chunk 1: Isolation runner + categorization ✅

**Goal:** for each failing test in the post-stability baseline, run it ALONE on a fresh chromedriver session against the stable stack. Record outcome.

### Categorization

After isolation runs, each failing-in-baseline test is one of:

- **A. Passes in isolation** — content / framework OK, but cascade-victim or state-dependent. Suggests test-ordering or shared-state issue. Fix harder; may indicate a real backend bug exposed only under load.
- **B. Fails in isolation, with the SAME error** — content-level: real bug (UI drift, seed-data drift, broken test). Fix usually targeted.
- **C. Fails in isolation with DIFFERENT error** — flaky; record both signatures; usually low-priority.

### Method

```bash
# For each failing test:
nosetests --xunit-file=/tmp/iso/<test>.xml tests/test_X.py:Class.test_method
# Categorize by xunit + diff vs baseline
```

Wall-time estimate: O(failing_tests × ~30s) = 113 errors × ~30s = ~1h for the error set; sample if a full pass is too costly.

### Acceptance

- Per-test categorization recorded in `acceptance.md` and/or `findings.md`. Counts per category. Per-A test: noted as "isolation-pass; suspect ordering."
- Methodology reproducible (script committed if it grows beyond a one-liner).

### Result

Ran 2026-04-22 05:17–07:40 UTC (2h23m). 133 failing tests sequenced one-at-a-time against stable stack (`:3300`/`:6643`), fresh chromedriver each.

- **A** (passes-isolated, cascade-victim): **8**
- **B** (fails-isolated, same error): **104**
- **C** (fails-isolated, different error / flaky): **21**

Artifacts archived under `chunk_1_isolation/`:
- `summary.tsv` — per-test baseline_type / iso_outcome / iso_type / elapsed / category
- `categorization.txt` — category counts
- `log.txt` — sequential progress log
- `targets.tsv` — input test list
- `isolation-runner.sh` — the runner script (snapshot)
- `per_test/*.xml` + `per_test/*.stdout` — per-test xunit + captured output (reference for Chunk 2 diagnosis)

---

## Chunk 2: Per-category fix attempts (draft)

**Goal:** for each category, apply the appropriate fix workflow.

### Per-A (passes-isolated): order/state dependency

- Investigate: what test ran before? what state did it leave?
- Mitigation: fix the polluting test (cleanup), or change ordering, or skip pollution-sensitive checks.
- Mark with confidence: A-confirmed (repro by re-running the order), A-suspected (couldn't repro but pattern matches).

### Per-B (fails-isolated, same error)

- Read traceback + screenshot.
- Diagnose: UI drift (text/xpath changed), seed-data drift (count assertion), genuine bug.
- Fix narrowly when obvious; defer when not.
- Mark with confidence: B1 (xpath/text bump verified), B2 (count change, semantic-equivalent), B3 (deeper bug, fix attempted with caveat).

### Per-C (flaky)

- Lower priority. Note the alternate signatures.
- Defer fix attempts unless trivially obvious.

### Confidence tags

Every fix landed gets one of:

- **A: confirmed** — verified by repro (test was failing, now passing; root cause understood and explained in commit).
- **B: plausible** — fix improved pass rate, mechanism plausible but not bisected.
- **C: speculative** — change made, may or may not address; left as a seed for later inspection.

### Acceptance

- Each fix landing has a tag.
- Aggregate metrics: tests fixed by category × confidence; remaining failures categorized.

---

## Chunk 3: Re-baseline, measure delta (draft)

**Goal:** after a batch of fixes, re-run the full baseline against the stable stack. Diff per-test pass/fail map vs `post-stability-fix-results.xml`.

### Acceptance

- New xunit archived in `plans/2026_04_20_test_suite_revival/baselines/iter-<N>-results.xml`.
- Diff summary in `acceptance.md`: tests recovered, regressions, residual failure count.

---

## Chunk 4: Pre-seeded backlog (drafts)

Items already identified during the stability plan, pre-categorized for early attention:

### Backend hot paths (all in `lingvodoc/schema/query.py::Tsakorpus.process_perspective`)

- **`:8705` sibling parserresult loop**: collapse to single JOIN with Python-side groupby. Same fix shape as Chunk 5's `:8609` collapse but more invasive (downstream code consumes per-entity grouped results). Yields better Tsakorpus mutation perf, may eliminate the residual setup_module timeouts seen in stability plan's subset runs.
- **3 residual `tsakorpus: exception`** in final baseline: different edge case than the EpochType NULL-safety. Investigate via pyramid.log around the 3 failure timestamps.

### Test infrastructure

- **Per-test driver isolation** as opt-in mitigation for Per-A category tests. Adds ~5-10 min wall time per baseline; selectively apply to known-cascade-prone files.
- **Cleanup hooks for shared state**: tests that create dictionaries / perspectives should delete them in teardown. Currently many leak.

### Discussion-deferred

- **Migration to gunicorn** for prod-fidelity: revisited from stability plan §"Why not bumping waitress threads". Decision: stay with waitress UNLESS the iterative fixes don't close the residual gap, then reconsider.

## Files added by this plan

- `plans/2026_04_22_test_suite_iterative/{plan.md, rationale.md, acceptance.md, findings.md}` — this plan.

## Files modified by this plan

- `lingvodoc-tests/frontend/tests/*.py` — per-test fixes per category.
- `lingvodoc/lingvodoc/schema/*.py` — backend N+1 collapses if/when surfaced as bottlenecks.
- `plans/2026_04_20_test_suite_revival/baselines/iter-<N>-results.xml` — successive baseline archives.
