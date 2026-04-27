# Design rationale — online test-suite monitor

Companion to [plan.md](plan.md). This file captures the design narrative: goal, alternatives weighed, why specific decisions were made, and the regression-response state machine. Updated as design choices evolve; supersedes any prior commit-message rationale.

## 1. Goal recap

A test-suite iterative on lingvodoc's selenium suite takes ~110 min wall time. During the Keto migration's Chunk 12 final iterative v1 (2026-04-26), 3 missed `dbBaseGroup` body-references in query.py resolvers cascaded into 178 errors — discovered only at minute 110, after the entire run completed. That wasted iterative motivated this monitor.

**The monitor's job:** detect regressions in real-time as test results stream in, surface them into the Claude Code session as early as possible, while keeping the session fully interactive throughout (so the user can prompt at any time, the test pipeline is never coupled to the session, and the response to a regression is decided in-session per the state-machine rules in §4).

**What the monitor does NOT do:**
- Auto-launch isolated reruns. The decision to investigate is in-session — there might be no need to investigate now (e.g. another regression already under investigation; main stack busy with other work; the regression is the Nth duplicate of one already known).
- Halt the test suite on first regression. The full run continues — partial signal is still signal.
- Block the session in any way.

## 2. Origin context

The Keto Chunk 12 wasted iterative wasn't unique — the lingvodoc test suite has been a repeated pain point across the [test-suite revival plan](../2026_04_20_test_suite_revival/), [test-suite stability plan](../2026_04_21_test_stability/), and [test-suite iterative plan](../2026_04_22_test_suite_iterative/). What's new in this plan is the *online* aspect: don't wait for the iterative to finish to learn it failed.

This was triggered by the user's observation, post-Chunk-12 close-out, that "we should still do the maximal variant (when have nothing else to do, dynamic hair trigger tracking of the regressions relative to the baseline with immediate isolated testing in a separate stack) of the test suite execution tracker."

## 3. Design decisions

### 3.1 Push vs pull (and why hooks + `/loop` over Channels)

**Question:** how does the monitor get a regression signal *into* the session?

**Mechanisms surveyed** (research delegated to claude-code-guide agent, two rounds):

| Mechanism | External-process push? | Latency | Setup cost | Status |
|---|---|---|---|---|
| **Channels** (research preview) | Yes (true push via custom MCP plugin) | Sub-second | Medium-high (Bun + plugin scaffolding; session must launch with `--channels plugin:name`) | Preview API may change |
| **Routines** (cloud-routed) | Yes (HTTP POST to /fire endpoint) | Seconds-minutes | High (claude.ai-routed, bearer token, pre-cloned repo) | 1-hour minimum schedule (too coarse) |
| **CronCreate / CronList / CronDelete** | NO — session-side scheduler only | N/A | Low | Not external-accessible; in-session prompt scheduling only |
| **RemoteTrigger** | NO — session-side; tied to Routines | N/A | Low | Calls Routine API endpoints, not external→session |
| **PushNotification** | NO — notifies *user* (desktop/mobile), not Claude | N/A | Low | Wrong direction |
| **Hooks (UserPromptSubmit / PostToolUse / Stop)** | NO — session-side, fire on session events | Session-event-dependent | Very low | Active session only — no idle wake |
| **`/loop` fixed-interval** | NO — pull-only, runtime-managed cadence | Up to interval (1m min) | Very low (one slash command) | Polls regardless of activity |
| **`/loop` dynamic + ScheduleWakeup** | NO — pull-only, Claude self-paces (calls ScheduleWakeup at end of each turn) | Up to chosen delay (60s–3600s clamp) | Slightly higher (Claude must remember to call ScheduleWakeup or loop dies) | Equivalent to fixed `/loop` for our case |

**Decision: hooks + `/loop 4m`.** Reasoning:
- Channels gives sub-second latency, but for this use case the marginal value of going from 4m → 1s doesn't justify writing a custom MCP plugin against a research-preview API.
- Hooks are project-scoped — registered in `workspace/.claude/settings.json`, script at `workspace/bin/iterative-monitor-hook.sh`. They fire only when working in this project, so no noise bleeds into other projects' sessions.
- `/loop 4m` is one slash command; the user invokes it when starting a monitored iterative.
- Both modes coexist: hooks handle "user is prompting actively" (zero latency, free); `/loop 4m` handles "everyone's idle waiting for the iterative" (4-min worst case).
- The state.json contract stays the same; if Channels-grade latency is ever needed, layer it on without disturbing anything else.

### 3.2 Loop interval: why 4m

The Anthropic prompt cache has a 5-min TTL. Anything over 300s pays a cache-miss cost on each wake. Picking exactly 300s (`/loop 5m`) is the worst-of-both: pay the miss without amortizing it.

| Interval | Cache-warm? | Wakeups per 110-min iterative | Latency | Verdict |
|---|---|---|---|---|
| `/loop 1m` | Yes (60s) | ~110 | 1m worst | Excessive churn |
| `/loop 4m` (240s) | Yes | ~28 | 4m worst | **Selected** |
| `/loop 5m` (300s) | NO (boundary) | ~22 | 5m worst | Worst-of-both — avoid |
| `/loop 10m` (600s) | No (amortized) | ~11 | 10m worst | Reasonable alternative |
| `/loop 20m` (1200s) | No (well-amortized) | ~5 | 20m worst | The "default idle tick" — too slow for hair-trigger |

**Decision: `/loop 4m`.** Stays cache-warm; ~28 wakeups per iterative is acceptable churn; latency well within hair-trigger feel.

### 3.3 Fixed `/loop 4m` vs dynamic `/loop` mode

The `/loop` slash command has two distinct modes:

- **Fixed-interval** — user invokes `/loop 4m <prompt>`; the `/loop` skill parses the interval, converts it to a cron expression (`*/4 * * * *`), and calls `CronCreate`. Runtime fires the prompt every 4 min until the entry is deleted or auto-expires (7 days).
- **Dynamic** — user invokes `/loop <prompt>` (no interval); the `/loop` skill runs the prompt now, then instructs Claude to self-pace by calling `ScheduleWakeup(delaySeconds=N, prompt=<original /loop input verbatim>)` at the end of each turn. The Monitor tool can also be armed to wake the loop on events (file changes, log lines, etc.); ScheduleWakeup acts as a fallback heartbeat in that case. Termination = stop calling ScheduleWakeup (and TaskStop any Monitor).

**Verified properties** (research delegated to claude-code-guide agent + experiment, both 2026-04-27):

- Fixed `/loop 4m` is literally syntactic sugar over `CronCreate(cron="*/4 * * * *", recurring=True)`. The returned job ID is visible via `CronList` and cancellable via `CronDelete(id)` from inside the session — **confirmed by experiment**: created `/loop 4m echo iterative-monitor experiment heartbeat`, got job ID `9ebf51af`, `CronList` showed the entry, `CronDelete('9ebf51af')` removed it cleanly.
- Dynamic `/loop` uses `ScheduleWakeup` (and optionally `Monitor` for event-driven wake-up). It is a *different scheduler entirely* — entries do not appear in `CronList`. Termination is fully under Claude's control by simply omitting the next `ScheduleWakeup` call.

**Comparison:**

| | Fixed `/loop 4m` (selected) | Dynamic `/loop` |
|---|---|---|
| Cadence enforcement | Runtime cron — guaranteed | Claude calls ScheduleWakeup each turn |
| Self-termination | `CronDelete(job_id)` from in-session | Omit `ScheduleWakeup` call |
| Risk of accidentally dropping the loop | None (runtime keeps firing) | Real (Claude could forget the call mid-turn) |
| Adaptive interval | No (fixed 4m) | Yes (Claude picks per turn, 60s–3600s clamp) |
| Event-driven wake (vs polling) | No | Yes — via Monitor tool |
| Visibility from inside the session | `CronList` | Not visible in CronList |
| Recovery if Claude crashes mid-turn | Cron keeps firing; Claude resumes on next fire | Loop dies; user must re-invoke `/loop` |
| 7-day auto-expiry | Yes (with one final fire then deletion) | N/A — Claude's responsibility |
| Setup complexity for user | One slash command | One slash command |

**Decision: fixed `/loop 4m`.** Two reasons:
1. Runtime-enforced cadence eliminates the "Claude forgets ScheduleWakeup" failure mode entirely. For a 110-min iterative we want zero-drop reliability — a silently-dropped loop means missed regressions.
2. Self-cancellation is fully Claude-controllable via `CronDelete(job_id)` — the auto-termination win we'd otherwise have only had in dynamic mode.

The dynamic-mode advantages (adaptive interval, event-driven wake via Monitor) don't help here. The regression signal is time-uncorrelated — every check is roughly equally likely to find something; no adaptive heuristic improves over fixed cadence. And event-driven wake via Monitor would require the Monitor to watch for state.json changes — but that's exactly the problem we're trying to solve, just shifted; a Monitor on state.json is morally identical to a 4m polling loop, with comparable latency at smaller-than-1s polling intervals (it's still polling under the hood, just framed as "events"). For state-machine clarity we keep the polling explicit.

**Implementation note for the loop prompt:** the prompt the user passes to `/loop 4m` doesn't have access to its own job ID at invocation time (the ID is returned by `CronCreate` *after* the prompt is registered). The clean pattern is for the loop prompt to call `CronList` on each fire to retrieve its own job ID (matched by prompt text or interval), then `CronDelete(id)` it when termination conditions are met. This keeps the prompt self-contained — no need to thread the job ID through external state.

### 3.4 State.json + alerts.log split (vs single artifact)

Two artifacts, not one:
- `state.json` is the *current* aggregate snapshot. Cheap to read, deterministic, atomic-write friendly. Hooks check this on every fire.
- `alerts.log` is append-only history. Useful for retrospective (when did we regress? what was the order?), grep-friendly, doesn't need atomic-write semantics.

A single artifact would couple "current state" with "event history" — every aggregate update would have to rewrite the whole history. Splitting them makes each fit its access pattern.

### 3.5 Staleness detection threshold (two-tier, after chunk-8 amendment)

If the monitor process crashes, the session would silently miss regressions for hours. Defense: state.json carries `last_update` epoch + `monitor_pid`; hooks check both.

**Original (pre-chunk-8):** single threshold of 5 min — `now - last_update > 300s` → warn. Rationale: Selenium tests can run several minutes individually; 2 min would false-positive on legitimate slow tests; 5 min was a "comfortable margin without being so slow that crashes go unnoticed for hours".

**Chunk 8 empirical falsification:** the lingvodoc-tests baseline contains tests in the 10–20 min range (longest: `test_cognate_analysis.test_elements_overlapping_2` at ~1205s = ~20 min). With a 5-min threshold, the hook fired "monitor crashed" warnings repeatedly while a 20-min cognate test was running normally — pure noise, no actionable signal.

**Two-tier replacement (committed as part of chunk-8 amendments):**
1. **Monitor process DEAD AND state >5min stale** → warn loudly: "monitor crashed, check launch + relaunch monitor". High confidence, original intent preserved.
2. **Monitor process ALIVE AND state >25min stale** → warn softly: "no progress for N min, possibly long test or hung pipeline; check latest test in run.log + pgrep iterative-launch". Lower confidence — the most likely cause is just a slow test; threshold of 1500s (25 min) gives ~5 min margin over the longest known baseline test.

The process-alive check is the key change — `kill -0 $monitor_pid` is sub-millisecond; using it eliminates the false-positive entirely without losing the "monitor crashed" signal. The 25-min soft threshold is the secondary belt for catching writer-side hangs (pserve / chromedriver / nosetests) that the monitor wouldn't notice on its own.

Future tightening (out of scope for now): per-test heartbeat tracking using nosetests `-v` "test starts" lines (emitted before completion), or publishing iterative-launch's PID into state.json so the hook can also kill-0-check the writer.

### 3.6 Hook architecture

Three hook types, one shared script:
- **UserPromptSubmit** — fires before Claude responds to a user message. Catches the "user just prompted, surface any pending alerts" case.
- **PostToolUse** — fires after each tool call. Catches the "Claude is mid-turn, doing work" case — surfaces alerts at the next tool boundary so they can be acted on within the current turn if appropriate.
- **Stop** — fires at end of turn. Catches the "Claude finished a turn" case for last-chance surfacing.

**Per-session last-seen tracking** — each session needs to know what alerts it has *already* seen so the hook doesn't re-inject the same regression every fire. Side file `<workspace>/.claude/iterative-monitor-lastseen/<session_id>.json`:
```json
{"regressions_seen": 3, "recoveries_seen": 1, "alerts_log_offset": 4287}
```

Hook compares current state.json counts to last-seen, emits a `<system-reminder>` containing only the *new* events (parsed from alerts.log starting at the recorded offset), then updates last-seen.

**Why session-keyed:** parallel sessions shouldn't clobber each other's notion of "what I've seen." Same pattern as `last-stop-write.sh`'s session-id-keyed files.

### 3.7 Trial stack = main stack (a simplification)

**Original phase-2 plan (rejected):** build a fresh "trial" stack — new DBs, new keto config, new venv, new ports — dedicated to isolated reruns of regressed tests, parallel to existing `main`/`stable`/`exp` stacks.

**Realized during design discussion (2026-04-27):** investigation is inherently *synchronous foreground work* — the user is actively driving Claude through the diagnosis. The session's foreground stack is already `main`. Therefore: investigation runs on `main`. The "trial" stack is the main stack.

Implications:
- Phase 2 collapses to "add `stable` to iterative-launch's case statement" — minutes, not hours of infra.
- The convention becomes: **monitored iteratives run on aux stacks (`stable`, `exp`, future); investigation runs on `main`.** Multiple aux stacks can be monitored simultaneously, each with its own state.json.

### 3.8 First isolated rerun: no reset, then paired-reset on inconclusive

When investigating a regression, two competing concerns:
- **Speed** — paired-template-reset takes ~5 min wall + clobbers any in-progress `main` state.
- **Clean signal** — without reset, residual state from prior runs could mask or fake the regression.

**Decision:**
- **First isolated rerun** — no reset, run against whatever state `main` is in. Cheap (~30 sec for one selenium test), confirms reproducibility quickly.
- **Second rerun, on inconclusive first** — paired-template-reset, then rerun. Cost paid only when first rerun didn't give a clean answer (state-drift suspicion).

Calibratable rule, not absolute. If the first rerun gives a clear signal, no need for the second.

### 3.9 Empirical validation: synthetic-first paid for itself on first run

Chunk 7's synthetic regression smoke (added late, after the original chunk-7 was a single ~110 min real iterative — see plan.md history) caught **3 real wiring bugs** in <15 min of total wall time, any one of which would have wasted a full real iterative (~110 min) before becoming obvious. Documented in [`acceptance.md`](acceptance.md) chunk-7 entry.

The bugs:
1. `iterative-monitor`: `TEST_LINE_RE` only matched class-method format `test_method (test.module.TestClass) ... STATUS`, not module-level `module.test_name ... STATUS`. lingvodoc-tests are predominantly module-level. Result: `regressions: []` despite 2/2 tests erroring.
2. `iterative-monitor`: `line_iter_from_file_tail` used `f.readline()` directly — on regular files, when the writer hasn't yet flushed a `\n`, `readline()` returns the partial bytes and the next call returns only the *remainder*. Both halves fail the per-test regex; result silently dropped. The bug only manifests in tail-mode against a live writer; stdin-replay (`cat run.log | monitor`) works because Python's pipe stdin is line-buffered.
3. `iterative-monitor-hook.sh`: emitted JSON without `hookSpecificOutput.hookEventName`. The Claude Code hook schema requires it; rejection surfaced in the user's session terminal as "Hook JSON output validation failed". The hook *would* have surfaced alerts via stdout, but the validator dropped them.

The cross-cutting lesson: **the validation path used during development can hide bugs that only appear in the production path**. Chunks 1–2 validated `iterative-monitor` exclusively in stdin-replay mode (cleaner for development); the partial-line bug only appears in tail-mode. Chunk 3 validated the hook script's *output content* manually but not via Claude Code's actual ingestion. Each bug had a "looks fine on the bench" signature.

This generalizes beyond this project: any time a tool has both a "convenient validation path" (pipe, replay, mock) and a "real production path" (live tail, real consumer), validation should include the real path before declaring acceptance. The synthetic chunk is the cheapest way to enforce that — guaranteed regression, immediate failure mode if any link in the chain is broken.

Recommendation: keep the synthetic-first split as a default pattern for monitoring/observability tooling specifically. Skip it only when the tool's validation path IS its production path (e.g., a CLI that's always invoked by humans, never by streaming consumers).

## 4. Regression-response state machine

When a regression signal arrives, the response depends on the session's *current state*. Three states:

### State A: idle (waiting for the iterative to finish)

**Transition rule:** investigate immediately. The monitor's job was to give us this signal as early as possible — idle is exactly the case where that early signal is most actionable.

**Action sequence:**
1. Read state.json fully; surface what regressed.
2. First isolated rerun of the regressed test on `main` (no reset).
3. If reproducible: investigate root cause.
4. If not reproducible: paired-template-reset + rerun (state-drift check).
5. If still not reproducible: log as "non-reproducible flake" in state.json's regression entry; continue idle waiting.

### State B: doing unrelated work (active session work in progress when the signal arrives)

**Transition rule:** continue current work to a *natural stopping point*, then check accumulated signals. "Natural stopping point" examples:
- Current logical task complete (e.g. file edit + verification done; not mid-sentence in a draft commit).
- Before a destructive operation (e.g. don't drop a database first then check regressions; flip the order).
- At a planned pause (e.g. waiting on user input anyway).

While continuing the unrelated work, *more* regressions may accumulate. When returning to check, consult **all accumulated signals**, not just the one that initially fired.

**Decision after natural stopping point:**
- One regression accumulated: investigate per State A rules.
- Multiple regressions accumulated, related (same module / cascade pattern): investigate the *first* (smallest reproducer); the cascade is the same root cause.
- Multiple regressions accumulated, unrelated: investigate the first; document the others as queue.

### State C: investigating an earlier regression

**Transition rule:** finish current investigation fully before responding to new signals. Mid-investigation context-switch destroys the diagnosis.

**Action when current investigation completes:**
1. Check accumulated signals.
2. Apply standard decision-after-investigation logic:
   - Are there more regressions to investigate? Apply State A or B rules to the queue.
   - Is the fix from this investigation widespread (will impact many tests)?
     - **Yes**, AND many tests + much time remain in the iterative → restart the iterative (the rest of the run is now invalidated by the fix; better to start fresh).
     - **No**, OR the iterative is mostly done → let it finish, capture the regression set as a known-issues list.

### Decision-tree summary (for the docstring)

```
On regression signal arrival:
  state == idle?              → investigate immediately
  state == unrelated-work?    → finish to natural stopping point, then investigate accumulated
  state == investigating?     → finish current investigation, then check accumulated

After investigation completes:
  more regressions queued?    → apply state-A/B rules to queue
  fix is widespread + much iterative remaining? → consider restart
  else                        → let iterative complete; capture queue as known-issues
```

## 5. Open questions / future work

- **Channels integration** — if 4m latency proves insufficient (e.g. for a 30-min iterative where 4m is 13% of total), reconsider Channels. State.json contract is the same; only the wake mechanism changes.
- **Heartbeat tracking** — partial-line nosetests output (test starts before it completes) could tighten staleness detection from 5min → 30s. Defer until staleness false-positives or false-negatives become noticeable.
- **Cross-project tooling generalization** — `iterative-monitor` works on any nosetests `-v` + xunit baseline; `iterative-launch` is lingvodoc-specific. If a second project adopts this pattern, generalize the launch wrapper. Memory + state-machine rules are already general.
- **Full Channels-grade push if it ever matters** — would need: custom MCP plugin (Bun + Channels protocol), session must launch with `--channels` flag, monitor sends events via plugin API. Substantial setup; defer until concrete need.

## 6. References

- [Keto plan outcome.md §3 ("Things that surprised us")](../2026_04_14_keto_permissions/outcome.md) — the wasted-iterative event that motivated this work.
- [Test-suite iterative plan](../2026_04_22_test_suite_iterative/plan.md) — the consumer of this monitor (iteratives this monitor will observe).
- [Parallel stack isolation reference](../../reference/parallel_stack_isolation.md) — `main` / `stable` / `exp` stack conventions; will be extended in Chunk 6.
- `~/.claude/memory/feedback_dynamic_lang_static_analysis.md` — the *prevention* side of the same Chunk-12 lesson (pyflakes-on-every-edit); this plan is the *detection* side.
- Claude Code docs on [Channels](https://code.claude.com/docs/en/channels.md) (preview push), [Scheduled tasks / `/loop`](https://code.claude.com/docs/en/scheduled-tasks.md), [Routines](https://code.claude.com/docs/en/routines.md), [Remote control](https://code.claude.com/docs/en/remote-control.md) — surveyed in §3.1.
