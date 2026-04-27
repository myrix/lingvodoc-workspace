# Online iterative monitoring workflow

When running a long-form selenium test-suite iterative on an aux stack and you want regressions surfaced into the active Claude Code session in real-time (4-min worst-case latency), use this 3-tool wiring: `iterative-launch` (background test pipeline) + `iterative-monitor` (background regression detector) + `/loop 4m` (in-session polling of monitor state).

The three pieces are decoupled by design: any one of them can crash without affecting the others, and the session stays fully interactive throughout. Origin: see [`plans/2026_04_27_test_suite_monitor/`](../plans/2026_04_27_test_suite_monitor/).

## Quick start

In a run directory (typically `plans/<plan>/<run-name>/`):

```bash
# Pick aux stack (NEVER use main — main stays free for investigation)
STACK=stable

# Background the test pipeline; nosetests stdout → run.log
~/claude-code/lingvodoc/workspace/bin/iterative-launch $STACK > run.log 2>&1 &

# Background the monitor; tail-follows run.log, writes structured state
~/claude-code/lingvodoc/workspace/bin/iterative-monitor \
    --baseline=<path-to-baseline-results.xml> \
    --input=run.log \
    --state-file=/tmp/iter-mon-state.json \
    --alerts-file=alerts.log \
    --stack=$STACK > monitor.log 2>&1 &
```

Then in the Claude Code session, start the polling loop:

```
/loop 4m check /tmp/iter-mon-state.json for new regressions vs my last-seen lastseen; if any, follow the regression-response state machine in workspace/bin/iterative-monitor docstring (or memory feedback_iterative_monitor_response.md); if test_suite_complete is true, call CronList → CronDelete the loop's job ID.
```

That's it. Hooks (UserPromptSubmit + PostToolUse + Stop) will *also* surface alerts whenever you're actively prompting the session — the `/loop 4m` is purely the *idle-mode* fallback.

## How signals reach the session

Two paths, complementary:

1. **Active session** — UserPromptSubmit / PostToolUse / Stop hooks read state.json on every fire, compare against per-session lastseen file, inject `<hook-output>` block with new alerts if any. Latency: zero (alerts surface on the next session event after the regression is detected). Per-session lastseen at `<workspace>/.claude/iterative-monitor-lastseen/<session_id>.json`.

2. **Idle session** — `/loop 4m` is a fixed-interval cron-backed loop (registered via `CronCreate`, visible via `CronList`, cancellable via `CronDelete`). Each fire wakes Claude with the loop prompt, which checks state.json and reports. Latency: ≤4 min worst case. The hooks ALSO fire at each loop wake, so the same delta-tracking applies.

If state.json has not been updated in 5+ minutes (and the test suite isn't marked complete), the hooks surface a "monitor stale" warning — assume the monitor crashed and check whether the iterative is still actually running.

## Investigation discipline

When regressions are surfaced, **investigation always runs on the MAIN stack** (the foreground/interactive stack), never on the aux stack the iterative is using. The aux stack must stay free to keep the iterative running so you don't lose later signals.

First isolated rerun on main: NO paired-template-reset (cheap, ~30s). If reproducible, investigate root cause. If inconclusive, then paired-reset + rerun (state-drift check, ~5min). If still inconclusive, log as flake and resume waiting.

Full state machine for regression response (idle / unrelated-work / investigating + transitions): see [`bin/iterative-monitor`](../bin/iterative-monitor) docstring §"Response state machine" or project memory `feedback_iterative_monitor_response.md`.

## Validating the wiring with a synthetic regression

Before trusting the pipeline on a full ~110 min run, validate it end-to-end in <15 min by injecting a deliberate regression into a fast-running test:

1. Pick the first PASS test in baseline order — `test_authors.test_authors_open` (~85ms) is the typical choice. Check the baseline's `results.xml` first to confirm it's still PASS.
2. Add `raise Exception("synthetic regression for monitor validation")` as the first statement of that test function (one-line diff, easily reverted).
3. Launch a *scoped* iterative — pass the test file as a positional arg so nosetests only runs those tests:
   ```bash
   ~/claude-code/lingvodoc/workspace/bin/iterative-launch exp tests/test_authors.py > run.log 2>&1 &
   ```
   Wall time: ~30–60s total (paired-reset + alembic + keto+pserve restart dominate; actual tests <30s when both fail fast). On 2026-04-27 the first smoke run was 57s end-to-end.
4. Launch the monitor against the real baseline (same as you would for a full run).
5. Invoke `/loop 4m …` as usual.
6. Verify both signal paths fire:
   - **Push (hook):** next session event after the failed test should produce a `<hook-output>` block reporting the regression.
   - **Pull (/loop):** next loop wake-up (≤4 min) should report the same.
7. Verify completion: when nosetests finishes, `state.json` flips `test_suite_complete: true` and the /loop self-cancels.
8. **Revert the injection** — `lingvodoc-tests/` is gitignored in workspace, so manually edit-back the line; `git checkout` won't help.

If any of those don't fire, the wiring is broken — fix before launching a real iterative.

### What this kind of smoke catches (empirical)

The first synthetic smoke run (2026-04-27) caught **3 distinct wiring bugs** in <15 min total — any one of which would have wasted ~110 min on a real iterative before the failure mode became obvious. See [`plans/2026_04_27_test_suite_monitor/acceptance.md`](../plans/2026_04_27_test_suite_monitor/acceptance.md) (chunk 7) for full detail. Patterns to expect from this style of smoke:

- **Regex / parser format mismatches** between the validation environment (e.g. stdin replay) and the production path (live tail).
- **Streaming-mode I/O bugs** that don't appear when reading from a complete file: partial lines, buffering races, EOF handling.
- **External-contract validation failures** that only manifest when the real consumer (Claude Code, a webhook receiver, etc.) ingests the output — schema validators, header requirements, content types.

Generalize: when a tool has both a "convenient validation path" (pipe / replay / mock) and a "real production path" (live tail / real consumer), the smoke test should exercise the *real* path. The synthetic-regression pattern is the cheapest enforcement mechanism — guaranteed failure, immediate diagnosis if any link is broken.

## Self-termination

When state.json shows `test_suite_complete: true`, the loop should self-cancel:

```
# In Claude Code session, after the COMPLETE alert lands:
CronList                          # find the loop's 8-char job ID
CronDelete(<that-id>)             # stop further wake-ups
```

The loop prompt itself can include this logic — when each fire reads state.json and sees completion, it does the CronList → CronDelete dance automatically. The loop also auto-expires after 7 days regardless.

## Multi-stack concurrent monitoring

Multiple aux-stack iteratives can run in parallel — each needs its own state.json + alerts.log paths. The hook reads from one canonical state.json (`/tmp/iter-mon-state.json` default, override via `$ITERATIVE_MONITOR_STATE_FILE` env var). For multi-stack, either:
- Run separate Claude sessions, each with its own env-var override, each watching a different state.json, OR
- (Future work, chunk 6+) Extend the hook to read a directory of state.json files.

## File layout summary

| Where | What |
|---|---|
| `workspace/bin/iterative-launch` | Test pipeline launcher — paired-reset + alembic + keto+pserve restart + nosetests `-v` |
| `workspace/bin/iterative-monitor` | Regression detector — reads test output, writes state.json + alerts.log |
| `workspace/bin/iterative-monitor-hook.sh` | Surfaces alerts to Claude via JSON envelope (`hookSpecificOutput.additionalContext`); registered in `workspace/.claude/settings.json` (project-scoped — fires only when working in lingvodoc) |
| `workspace/.claude/iterative-monitor-lastseen/<sid>.json` | Per-session "what alerts I've already seen" tracker (gitignored) |
| `/tmp/iter-mon-state.json` | Default state.json location (override via `$ITERATIVE_MONITOR_STATE_FILE`) |
| `<run-dir>/run.log` | nosetests stdout/stderr |
| `<run-dir>/alerts.log` | append-only event log: REGRESSION/RECOVERY/COMPLETE |
| `<run-dir>/results.xml` | xunit results from nosetests (for post-run baseline-update) |

## See also

- [`plans/2026_04_27_test_suite_monitor/plan.md`](../plans/2026_04_27_test_suite_monitor/plan.md) — chunk-by-chunk plan
- [`plans/2026_04_27_test_suite_monitor/rationale.md`](../plans/2026_04_27_test_suite_monitor/rationale.md) — full design narrative + alternatives weighed
- [`reference/parallel_stack_isolation.md`](parallel_stack_isolation.md) — main / stable / exp stack convention (will be extended in chunk 6 with the "main = investigation, aux = monitored" rule)
