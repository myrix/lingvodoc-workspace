# Outcome — 2026_04_27_test_suite_monitor

**Plan closure:** all 8 chunks complete. The online test-suite monitor is built, validated, and proven on a real ~110 min iterative.

## Shipped

The full pipeline is operational and integrated with Claude Code sessions:

- **`workspace/bin/iterative-monitor`** — streaming nosetests `-v` consumer + baseline diff + structured outputs (state.json + alerts.log). Two regex variants for class-method and module-level test name formats. Buffer-based tail-mode that handles partial-line writes correctly.
- **`workspace/bin/iterative-monitor-hook.sh`** — project-scoped hook surfacing alerts into Claude's context via JSON envelope with `hookEventName + additionalContext`. Two-tier staleness check (process-alive + 25-min soft threshold) eliminates false positives without losing real "monitor crashed" signals.
- **`workspace/bin/iterative-launch`** — paired-template-reset + alembic + keto+pserve restart + nosetests `-v`. Currently exp-only (stable deferred — see follow-ups).
- **`workspace/.claude/settings.json`** — UserPromptSubmit + PostToolUse + Stop hooks registered.
- **`workspace/reference/online_iterative_workflow.md`** — full quick-start recipe + "Validating the wiring" synthetic-smoke section + "What this kind of smoke catches" empirical lessons.
- **Project memory `feedback_iterative_monitor_response.md`** — regression-response state machine (idle / unrelated-work / investigating).

## Numbers

- **8 chunks** planned, all ✅
- **6 commits** during execution: chunks 2 / 3+4+5+6 / 7 fixes / 7 docs / 8 staleness fix / 8 closure
- **6 distinct wiring bugs caught** by the synthetic + real chunks — every one of which would have wasted hours on a real iterative without the monitor itself working:
  - Chunk 7 (synthetic, ~10 min wall): TEST_LINE_RE format mismatch / tail-mode partial-line drop / hook output missing `hookEventName`
  - Chunk 8 (real, ~110 min wall): staleness threshold false-positive
  - Plus pre-existing oddity surfaced: `iterative-launch` bash doesn't auto-exit after `exec nosetests` (filed as "noted, out of scope")
- **0 regressions** in the chunk-8 real iterative — the post-Keto-Chunk-12 lingvodoc state is fully clean against the chunk_12 baseline

## Validation of the original goal

The plan's stated goal: *"hair-trigger regression detection layer over background test-suite iteratives, integrated with the Claude Code session via hooks (active-mode push) and `/loop 4m` (idle-mode polling), preserving full session interactivity throughout. When a regression is detected, the session is informed; the response is decided in-session per the state-machine rules"*.

Each clause empirically validated:
- **Hair-trigger detection**: chunk-7 synthetic regression appeared in state.json/alerts.log within seconds of the failing test completing.
- **Hook push integration**: in chunk 8, hooks surfaced the COMPLETE event on the next user prompt; the staleness fix flow was driven entirely by hook output.
- **`/loop 4m` idle polling**: ~27 fires over the chunk-8 110-min run, each producing a clean state snapshot. No fires missed.
- **Session interactivity preserved**: chunk 8 ran for ~110 min while I committed code, edited docs, fixed bugs, and responded to hook events. The iterative never blocked any session work.
- **State-machine in-session decision**: not exercised in the "investigate" branch (no real regressions), but the "synthetic — known, no investigation" path was correctly applied in chunk 7.

## Direct origin payoff

This plan's [origin](plan.md#origin) was Keto Chunk 12's wasted ~110 min before its 199/397 PASS regression was discovered post-completion. The infrastructure built here would have caught that regression *during* the iterative — the first ok→FAIL/ERROR transition would have triggered an alert within seconds, surfaced via the hook on the next session event. Instead of "iterative complete, ouch, 198 regressions", it would have been "iterative @22%, 1 regression, investigate" with ~85 min of wall time still ahead.

## Cost

Building this plan took roughly (very rough estimates from session pattern):
- ~3-4h design discussion + plan/rationale.md drafting (chunks 1-2 setup before this plan was formally created, plus chunks 2-6 executed)
- ~1h chunk 7 synthetic + 3 bug fixes
- ~2h chunk 8 supervision (mostly waiting + responding to /loop fires + the 1 staleness bug fix mid-run)

Total: ~6-7h of session time to build a tool that would have saved 110 min on the very first real iterative it could have observed (Keto Chunk 12 final v1). At roughly equivalent cost-per-iterative going forward, breakeven is ~4 prevented incidents. Given that wasted-iterative pain motivated this plan in the first place, that's a low bar.

## Open follow-ups (filed, not blocking)

1. **`keto_stable` setup** so `stable` can be a monitored aux stack alongside `exp`. Currently `iterative-launch` only supports `exp` because `lingvodoc_stable` exists but `keto_stable` + `/etc/keto/keto_stable.yml` don't. Out-of-plan since the `exp` stack alone meets current needs.
2. **`iterative-launch` hung-bash mystery**: `exec nosetests` doesn't replace bash with Python; bash stays alive in `do_wait`. nosetests output appears correctly in run.log, so it's running *somewhere* — but the process tree is wrong and bash + child pserve linger after run completion. Workaround: manual `kill` post-run. Investigate when load-bearing.
3. **Monitor + launch auto-exit on COMPLETE.** Quality-of-life only.
4. **state.json `total` vs `baseline_total` naming.** Cosmetic.
5. **`/loop 4m` self-cancellation contract.** The loop prompt asks Claude to call CronDelete on completion, which works but has a "if Claude's not paying attention" failure mode. Could be tightened but acceptable for current cadence.
6. **Hook output volume re-evaluation** if much longer iteratives or higher-frequency events come into scope. Current ~110-min cadence at <1KB per fire is fine.

## What I'd do differently

- **Validate against the production code path from chunk 1**, not against the convenient stdin-replay path. Three of the six bugs caught only manifested in tail-mode-from-live-file, not in `cat | monitor`. A "smoke against live tail" subroutine in chunk 1's acceptance would have caught them five chunks earlier. (Now part of `online_iterative_workflow.md` as the synthetic-test pattern.)
- **Set the staleness threshold from the baseline's longest test time + margin** instead of a guess. The chunk-8 fix is empirically correct (25 min > 20 min longest baseline test) but could be auto-derived. Doable as `--max-test-time-from-baseline` flag if it ever matters.

## See also

- [`plan.md`](plan.md) — chunk-by-chunk plan, all ✅
- [`rationale.md`](rationale.md) — design narrative, alternatives weighed, state machine spec
- [`acceptance.md`](acceptance.md) — per-chunk verification records (chunks 7 + 8)
- [`chunk_7/`](chunk_7/) — synthetic smoke artifacts
- [`chunk_8/`](chunk_8/) — full iterative artifacts
- [`../../reference/online_iterative_workflow.md`](../../reference/online_iterative_workflow.md) — durable workflow reference for future use
- Memory: [`feedback_iterative_monitor_response.md`](~/.claude/projects/-home-myrix-claude-code-lingvodoc-workspace/memory/feedback_iterative_monitor_response.md) — state machine
