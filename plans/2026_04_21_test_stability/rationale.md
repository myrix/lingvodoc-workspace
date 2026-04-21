# Test-stability investigation — rationale

Extended reasoning + tradeoff records for [plan.md](plan.md). Kept separate to keep plan.md skimmable.

## Why this is a separate plan from test-suite revival

The revival plan explicitly closed out with the stability problem deferred (see [../2026_04_20_test_suite_revival/acceptance.md](../2026_04_20_test_suite_revival/acceptance.md) §Baseline 3 §"Optional future work" and §Baseline 4 §"Optional future work"). Rolling stability work into the revival plan retroactively would muddle what that plan actually accomplished — the revival's goal ("get to a usable regression bar") was met; its last chunk is ✅. This is a follow-on, with different goals and a different success criterion ("cascade rate under 10% on repro loop"), so it deserves its own plan dir.

There's also a concrete reason to keep them separate: the revival plan lives on the Keto critical path (Keto Chunk 11 depends on a revival baseline). Stability work is NOT on that critical path. Interleaving them would create false blocking relationships.

## Why a parallel stack, not just running tests on the main stack

Two reasons:

1. **Non-interference with Keto Chunk 8+.** The Keto work is actively editing the lingvodoc backend source tree, and `python setup.py develop` means every edit is reflected in the running pserve on next import. Running stability test loops against that backend would either (a) contaminate tests with half-applied refactors or (b) force the stability work to block Keto progress. Parallel stacks let both proceed.
2. **Known-good backend state.** The stability investigation wants to rule out "backend behaviour changed" as a variable. Running the worktree at a pre-Keto ref freezes the backend so any observed flake is definitively chromedriver/Chrome-side, not a mid-refactor backend hiccup.

## Why git worktree, not a second clone or a dev container

- **Second clone** (`git clone`) duplicates the object database (hundreds of MB → GBs for active repos) and creates a diverged remote-tracking config to manage. Worktree shares the ODB via the one-line pointer file (`gitdir: …`) and is part of the same repo, so refs stay consistent.
- **Second dev container** was considered (full isolation), rejected as overkill: the stability question is specifically about chromedriver + Chrome within THIS container's environment — reproducing it in a different container would answer a different question.
- **Worktree tradeoff accepted:** can't have the same branch checked out in both (solved by picking a different ref for `/tmp/lingvodoc-stable`).

## Why shared DB, not a second database

The test suite is read-mostly on seeded data. The small write surface (task creation, dictionary creation) uses server-side-assigned IDs; two parallel backends won't collide. If contention shows up empirically — e.g., the stability stack and a Keto test from the main stack hit the same row concurrently — fall back to `createdb lingvodoc_stable && xzcat data/<latest>.sql.xz | psql lingvodoc_stable` and point the stability backend at it. That's ~2 GB disk + 15 min one-time work; defer until needed.

## Why frontend can be shared

Keto development doesn't touch the `lingvodoc-react/` tree at all (all three finalised Keto chunks 1-10 are backend-only + Ory Keto service-side). So running `PROD=http://localhost:6643 PORT=3201 npm start` off the same source tree as the main stack's `PROD=http://localhost:6543 PORT=3200 npm start` is safe. Each Node dev server watches for changes and rebuilds; both point at one `src/` — but that `src/` isn't changing mid-investigation. If frontend work restarts during this investigation, revisit.

## Why port 6643 / 3300

- **6643**: near 6543 (mnemonic, +100), not a well-known port, not used elsewhere in the stack.
- **3300**: +100 from 3200, matching the backend convention. Initially drafted as 3201 (contiguous), but `lingvodoc-react/webpack/server.js` uses `port+1` as the HTTPS twin when `HTTPS_CRT` is set — so 3201 is the reserved HTTPS slot of the main frontend. We don't enable HTTPS in dev mode today, so 3201 would work in practice, but 3300 sidesteps the latent conflict without cost.

Ports are hard-coded in the respective configs; no port-conflict-detection logic added — if something else is on 6643/3300 the user will see the bind failure immediately on pserve/npm launch.

## Why debug logging is env-gated, not always-on

Chromedriver's `--log-level=DEBUG --verbose` produces ~10× the log volume of default; Chrome's `--enable-logging --v=1` adds renderer-process chatter for every DOM event. Both are invaluable for diagnosing a flake, but significant overhead for every developer who's just running a test locally. Env gate (`DEBUG_WEBDRIVER=1`) keeps the default case unchanged.

## Alternate approach considered + rejected: just use `--processes=1`

The revival plan's Baseline 3 §"Optional future work" mentioned `--processes=1` for serialised tests. But the suite is already serial by default (no `--processes` flag, so multiprocess nose1 plugin is inactive). The flakiness is in a serial execution context; that option doesn't help. Noted here to preempt the same suggestion later.

## Alternate approach considered: per-test driver from the start

Moving from per-file driver to per-test driver (`setup`/`teardown` instead of `setup_module`/`teardown_module`) would reduce cascade radius from "all remaining tests in file" to "one test". It's likely part of the eventual fix. Not applied proactively because:

1. It's a ~5-10 minute cost per baseline (driver init is slow).
2. It masks the underlying cause instead of fixing it.
3. If the root cause is memory pressure per long-running browser session, per-test isolation DOES fix it; if the root cause is a DB/backend race, per-test isolation doesn't. We want to know which before committing to the cost.

Chunk 4 considers it as a candidate mitigation alongside narrower fixes.

## Why reference prior revival findings, not restate them

Revival's Baselines 1-4 accumulated significant institutional knowledge (shm_size 4GB fix, init: true fix, nose1 shim, setup.py develop gotcha, ±20 variance observation). Restating it here would duplicate and risk drifting out of sync. Readers of this plan should read the revival acceptance.md first to understand what's already been tried.

## Why prior-art research before diagnosis (Chunk 4)

Chromedriver flakiness in multi-hour CI suites is a category that many teams have hit, debugged, and written up publicly. Before sinking hours into log-reading from our own experiments (Chunks 3+5), it's worth an hour of focused research to benefit from that prior art.

Concretely, the payoffs we expected (and got):

1. **Hypothesis pruning.** Our original Chunk 5 list had five roughly-equal candidates. The research collapsed the hypothesis space: `ProcessSingleton` / user-data-dir collision moved to the front because it specifically matches "cascades emerge only in long runs, fresh driver recovers, short loop doesn't repro" (birthday-paradox surface over 88 files ≫ 3 files × 20). X11 race dropped to near-zero applicability under `HEADLESS=1`. `--single-process` moved to an explicit anti-pattern list.
2. **Log-signature vocabulary.** Chunk 2 captures verbose chromedriver + Chrome logs, but without knowing what strings diagnose what, grep is a fishing expedition. The research delivered a prioritised signature list (`Failed to create a ProcessSingleton`, `Cannot assign requested address`, `Received signal`, `Check failed:`, `[sessionId]` line absence patterns) that turns Chunk 5's log-dive from open-ended to targeted.
3. **Anti-pattern awareness.** We came in planning to consider `--disable-dev-shm-usage` and `--single-process`. Research flagged both as cargo-cult/anti-pattern for our specific pattern. Without this pass we might have spent a day A/B-testing either and reached "no improvement, maybe slightly worse."

Cost of the research: one research-agent pass (~3 minutes of wall time, no interactive involvement) while Chunk 3's full-suite loop was burning its own ~2.5h per iteration. Essentially free. Expected value of eliminating even one wrong-direction hypothesis is several hours saved in Chunk 5. Ratio-of-return is excessive enough that this should arguably be default practice for ambiguous systems-debugging plans, not a novel move.

**Kept separate from rationale because findings age differently.** research.md is a 2026-04-21 snapshot of the external knowledge state; plan.md and rationale.md evolve with the work and reflect decisions we actually make. Mixing them would entangle things that should age independently — and a future re-read of the plan shouldn't have to wade through 2000 words of external-world context to follow our decisions.

## Stop criterion

Pursue this plan to Chunk 4's acceptance bar (cascade rate ≤ 10% of Chunk 3 baseline, full-suite `MaxRetryError` < 5). If after landing a plausible fix the cascade rate is only marginally reduced (e.g., 50% → 40%) and no further hypothesis is well-supported by the Chunk 2 logs, **stop and document the residual as "best-effort; noise floor is what it is"**. The revival plan's ±25 tolerance on Keto Chunk 11 already handles that case; we don't need chromedriver perfection, just a demonstrable improvement.

Absolute time cap: **~1-2 full days of active work** across all chunks. If Chunk 3 can't produce a repro in a reasonable time, pivot to observational-only (fewer, larger runs; still useful for confirming a fix helps) rather than open-ended debugging.
