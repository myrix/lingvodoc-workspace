# Online test-suite monitor with regression hair-trigger + interactive session preservation

**Concise, actionable plan. For decision rationale, alternatives, and the regression-response state machine, see [rationale.md](rationale.md). Verification records as chunks land: `acceptance.md` (to be added when first new chunk lands).**

**Chunk status convention:**
- `(draft)` → under discussion, design may still change
- no marker → finalized in plan, not yet executed AND verified
- `✅` → executed AND its acceptance bar exercised; verification recorded in acceptance.md

## Origin

Direct origin: Keto Chunk 12 final iterative v1 wasted ~110 min of wall time before its 199/397 PASS regression was discovered post-completion (3 missed `dbBaseGroup` body-references in query.py resolvers cascaded into 178 errors). See [`../2026_04_14_keto_permissions/outcome.md`](../2026_04_14_keto_permissions/outcome.md) §3 ("Things that surprised us"). The pyflakes-on-every-edit memory captures the *prevention* side — this plan captures the *detection* side: catch regressions in real-time during the iterative, not after.

Adjacent plan: [`../2026_04_22_test_suite_iterative/`](../2026_04_22_test_suite_iterative/) is the consumer — it runs iteratives that this monitor will observe. That plan is about *fixing* failing tests; this plan is *meta-tooling* for observing iteratives.

## Goal

Provide a hair-trigger regression-detection layer over background test-suite iteratives, integrated with the Claude Code session via hooks (active-mode push) and `/loop 4m` (idle-mode polling), preserving full session interactivity throughout. When a regression is detected, the session is informed; the response (immediate investigation vs deferred vs ignore) is decided in-session per the state-machine rules in rationale.md.

## Scope

- **In:** monitor reads test output → writes `state.json` + `alerts.log`; UserPromptSubmit/PostToolUse/Stop hooks inject system-reminders for new alerts; documented `/loop 4m` recipe for idle polling; state-machine rules captured as memory + tool docstring; main-stack-as-investigation-stack convention; multi-aux-stack support in `iterative-launch`.
- **Out:** Channels MCP plugin (push-injection — deferred until 4m latency proves insufficient); Routines (cloud-routed, 1h minimum); cross-project generalization beyond lingvodoc (the principles travel via memory; the concrete tools stay in this repo for now); auto-launching investigation reruns (the monitor only signals; the session decides).

## Chunk 1 ✅ — Basic monitor (streaming + baseline diff)

**Status:** committed `61ee72f` (2026-04-27, before this plan was written).

`workspace/bin/iterative-monitor` reads nosetests `-v` output from stdin or tail-followed file, parses per-test result lines, diffs against a baseline `results.xml`, alerts on regressions to stderr, supports `--abort-threshold`. `iterative-launch` updated to pass `-v` to nosetests so streaming consumers see per-test result lines.

Verified: empty input → 0 regressions; replay-baseline → 0 regressions; flipped-statuses → correct detection; abort-threshold → exit 1; tail-mode → live append + SIGINT summary.

## Chunk 2 — Structured output: state.json + alerts.log

**Goal:** monitor writes machine-readable state suitable for hook injection.

`state.json` (overwritten atomically every event):
```json
{
  "monitor_pid": 12345,
  "stack": "stable",
  "started_at": 1714248000,
  "last_update": 1714248123,
  "completed": 142,
  "total": 388,
  "ok": 95,
  "fail": 7,
  "error": 39,
  "skip": 1,
  "regressions": [
    {"test": "test_authors.test_authors_open", "current": "FAIL", "at": 1714248050},
    ...
  ],
  "recoveries": [...],
  "test_suite_complete": false
}
```

`alerts.log` (append-only, one event per line):
```
2026-04-27T18:42:30Z REGRESSION test_authors.test_authors_open baseline=ok current=FAIL
2026-04-27T18:43:01Z RECOVERY   test_cognate.test_x baseline=ERROR current=ok
2026-04-27T19:55:18Z COMPLETE   274 ok / 19 fail / 90 error / 4 skip — 0 NEW regressions, 0 NEW recoveries
```

Add CLI flags: `--state-file=<path>` `--alerts-file=<path>`. Default both to a sibling location of `--input` if given, else CWD.

**Acceptance bar:** run monitor against a synthetic input that produces 3 regressions + 2 recoveries; verify state.json + alerts.log contain the right structured records; verify state.json updates atomically (no partial-read race observable from a tight read loop).

## Chunk 3 — Hook integration (active-session push)

**Goal:** UserPromptSubmit + PostToolUse + Stop hooks inject `<system-reminder>` content into Claude's context if `state.json` shows new alerts since the last-seen.

Per-session last-seen tracking: a side file `<workspace>/.claude/iterative-monitor-lastseen/<session_id>.json` recording `{regressions_seen: N, recoveries_seen: M, last_complete: bool, updated_at: epoch}`. Hook compares current state to last-seen, emits a reminder only on change, then updates last-seen.

Hook script: `workspace/bin/iterative-monitor-hook.sh` (project-scoped — registered in `workspace/.claude/settings.json` so it only fires when working in lingvodoc, not as a global Claude Code hook). Locates state.json via `$ITERATIVE_MONITOR_STATE_FILE` env var or default `/tmp/iter-mon-state.json`.

**Acceptance bar:** start a synthetic monitor (writes 3 regressions to state.json over 30 sec); start a Claude session with the hook configured; verify reminder appears on the next UserPromptSubmit / Stop / PostToolUse fire; verify second prompt with no new alerts produces no reminder.

## Chunk 4 — Idle-polling recipe: `/loop 4m`

**Goal:** documented one-liner the user invokes when starting a monitored iterative.

Template:
```
/loop 4m check ~/path/to/state.json for new regressions vs the last-seen baseline; if any, follow the regression-response state machine in workspace/bin/iterative-monitor docstring; if test_suite_complete is true, cancel this loop.
```

Document in: monitor docstring + `reference/online_iterative_workflow.md` (new) + the lingvodoc CLAUDE.md.

**Acceptance bar:** invoke the loop; verify it fires every 4m (or close); verify it cancels itself when state.json shows `test_suite_complete: true`; verify cache stays warm (240s sleep, well under the 300s TTL).

## Chunk 5 — State-machine rules: regression-response decision tree

**Goal:** capture the rules-for-Claude that govern what to do when a regression signal arrives, in a form that travels across sessions.

Two artifacts:
1. **Project memory** at `~/.claude/projects/-home-myrix-claude-code-lingvodoc-workspace/memory/feedback_iterative_monitor_response.md` — rule with **Why** + **How to apply** lines.
2. **`bin/iterative-monitor` header docstring** — a "Response state machine" section that describes the states (`idle` / `unrelated-work` / `investigating`), transitions on monitor signals, and the decision tree (when to investigate, when to defer, when to restart suite vs wait, isolated-rerun discipline: no-reset first, paired-reset on inconclusive).

Full state machine spec lives in [rationale.md §4](rationale.md). Memory + docstring are condensed action-oriented summaries.

**Acceptance bar:** memory written, docstring updated, both link to rationale.md; spot-check by simulating one of each state-transition scenario verbally and confirming rules give a clear answer.

## Chunk 6 — Multi-aux-stack support

**Goal:** extend `iterative-launch` to handle stacks beyond `exp` (currently the only one supported), so monitored iteratives can run on `stable`, `exp`, or future aux stacks while the *main* stack stays free for interactive investigation.

Add `stable` to `iterative-launch`'s case statement (worktree `/tmp/lingvodoc-stable`, venv `~/.local/lingvodoc-stable-venv`, DB `lingvodoc_stable`, etc. — values already exist per `reference/parallel_stack_isolation.md`).

Add a one-paragraph "main = investigation, aux = monitored" convention to `reference/parallel_stack_isolation.md`.

**Acceptance bar:** `iterative-launch stable tests/test_smoke.py` runs end-to-end clean (paired-reset + alembic + keto+pserve restart + smoke test passes) without disturbing main stack.

## Chunk 7 — End-to-end integration test

**Goal:** run a real monitored iterative on an aux stack with the full hook + /loop pipeline live; verify the entire workflow behaves correctly.

Steps:
1. Launch monitored iterative on `stable` (or `exp`) in background.
2. Start session with hooks configured.
3. Invoke `/loop 4m` per chunk-4 recipe.
4. While iterative runs, do unrelated session work; verify hooks surface regressions naturally as they arrive.
5. When a regression arrives, follow state-machine rules: do isolated rerun on main stack.
6. When iterative completes (`test_suite_complete: true`), verify loop cancels.

**Acceptance bar:** full cycle exercised; any rough edges discovered fed back as plan amendments (analogous to Keto Chunk 11.7 amendment loop).

## Sequencing

Chunks 2–6 can be done in roughly any order, though chunks 2 (state.json) and 3 (hooks) form a clear pair (3 depends on 2). Chunk 7 (integration) is last by definition. Chunks 4 (loop recipe), 5 (state machine), 6 (aux stacks) are independent of each other and of 2–3.

Suggested order: 2 → 5 (rules first, before the runtime that surfaces them) → 3 → 4 → 6 → 7.

## Plan status

**Currently unblocked for:** chunks 2, 5, 6 (independent). Chunk 3 unblocked once 2 lands. Chunk 4 can be drafted alongside 3.
