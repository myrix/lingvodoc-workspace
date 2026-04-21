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

## Why the research's top hypotheses don't fit our cascade

Chunk 4's prior-art research ranked `ProcessSingleton / user-data-dir` collision first, with FD leak / TIME_WAIT / urllib3 pool poison / `--headless=new` as runners-up. Evidence ruled all of them out:

- **ProcessSingleton:** chromedriver per-session logs show clean session starts for every file, no `Failed to create a ProcessSingleton` or `profile appears to be in use` lines. The two cascade sessions used different randomly-assigned ports AND each got its own `/tmp/org.chromium.Chromium.scoped_dir.*` — no overlap.
- **FD leak / TIME_WAIT:** env snapshots before/after the run show `chrome_procs` going 10 → 11 (barely moved), /dev/shm 22M → 25M, memory +8 GB over 35 min. No socket or FD pressure consistent with the cascade.
- **urllib3 2.x pool poison:** we're on urllib3 2.6.3. But the cascade tests get a fresh webdriver session + fresh urllib3 pool per-file via `Service()` in setup_module. A pool-poisoning bug from a prior file's driver lifetime can't reach the next file's brand-new pool.
- **Chrome native crash:** `--crash-dumps-dir` captured zero minidumps across both runs. Chrome is healthy — the chromedriver log tails show clean `COMMAND Quit / RESPONSE Quit` transitions.
- **Legacy `--headless`:** switching to `--headless=new` would address different bugs. We verified Chrome 147 treats bare `--headless` as `=new` anyway.

The actual cause is simpler and specifically backend-side: waitress thread pool exhaustion during heavy SQL (N+1 in `Tsakorpus.process_perspective`). No chromedriver/Chrome path is at fault. This is a good outcome — research gave us a solid exclusion list, which let us stop chasing dead ends and follow the pyramid.log trail instead.

## Why not keep the 60s timeout

The 60 s login wait was temporarily applied to confirm "login POST is slow, not hung" (subset run 2, cascade=0). That answer is now in hand; the temporary tolerance has served its purpose and should come out.

Keeping 60 s long-term would be a failure mode in disguise:

- **It masks the exact regression it's supposed to catch.** A login taking >15 s is a real problem under our single-client test-suite workload. 60 s tolerance hides future backend inefficiencies (e.g., if someone adds another N+1 elsewhere in the auth path) that our tests would otherwise surface as TimeoutException.
- **The user's observation:** "generally, the login should never have to wait more than several seconds, and tests should catch that too." A stability investigation that ends with "we turned up the timeout" has effectively ratcheted down the sensitivity of the regression bar, which is the opposite of the plan's goal.
- **15 s is still generous.** A login POST should be sub-second even on a loaded backend; the 15 s ceiling catches genuine pathology without being trigger-happy.

## Why not bump waitress threads

Tempting — 4 threads → 16 threads would eliminate the cascade even without fixing the N+1, because the login POST would always find a free worker. Rejected on the same principle as above: our test workload is single-client and serial. If 4 threads can't cope with what one client emits, that's a clear signal of inefficiency we WANT the tests to surface.

Bumping threads would let the N+1 keep churning invisibly — it'd take a user-visible production slowdown to flush out. The stability investigation's value is that the test suite under a minimal thread pool acts as a detector. Increasing capacity would detune that.

Same argument against migrating to a multi-process gunicorn setup for the stability stack: even though it's more prod-like (and user flagged it as an option), the CURRENT bottleneck is fixable at its source. Prod-like is a separate goal; if we want it later, it lives in its own plan.

## Why the :8690 sibling N+1 is deferred

`query.py:8690-8712` has the same loop-over-entities shape but fetches FULL parser_result rows (via `.all()`, ORDER BY created_at + client_id + object_id) for downstream processing in the same mutation. Unlike :8609, which is a "should we even proceed?" boolean gate collapsible to a single aggregate, this query's per-entity row lists are iterated and processed further — the collapse to a single join is possible but requires moving the "group by entity" step to Python.

We don't have evidence that :8690 shows up as a bottleneck: Chunk 3's cascade traces pointed specifically at :8609 (the gate query runs FIRST and can short-circuit out if timestamps match — meaning :8690 may not even run for most invocations). User reviewed and concurred: "there's a possibility of optimization here, but not enough incentive to go for it unless we'll have clear signal that it stands out."

Recorded as future work. If a profiling pass ever surfaces :8690 as a hot spot, the optimization approach is known (single JOIN → Python groupby), and the values-CTE substitution we're adding now will already be available from `utils/__init__.py`.

## Why re-raise from setup_module's except

The existing `except: teardown_module()` shape catches any exception, quits the driver, and silently returns — leaving `config.driver` bound to a dead handle. Every subsequent test in the file then fails instantaneously with `urllib3.MaxRetryError` against the dead chromedriver port. The cascade's true cause (setup_module TimeoutException) is hidden behind a downstream symptom, which is what forced us into a multi-hour forensic chase in this investigation.

Fix: propagate the exception after teardown. Nose's native semantics on setup_module exception are exactly what we want — each test in the file is marked errored with the setup exception, full traceback intact. Adding a prominent banner (== separators + `setup_module FAILED (module=X)` line) means even a skim of stdout dot-grids surfaces the failure.

One concern addressed: `teardown_module` must still run before the raise so the chromedriver is released — otherwise the chromedriver process leaks and the next file's setup may hit port collisions. Our except block calls teardown_module explicitly before raising; this gives nose the "setup failed" signal AND keeps the driver lifecycle clean.

## Why define values_to_value_cte in utils, not inline

User-requested symmetric pattern with `ids_to_id_cte`. Reasons the trio is worth the addition to utils rather than an inline `values_query(...).cte()` at the call site:

- **Readability.** `method_cte = values_to_value_cte(keys, String)` is self-documenting — a reader sees "these 21 method names as a values CTE" at a glance. Inline `values_query([(m,) for m in keys], ('method', String), 'values').cte()` hides the intent in plumbing.
- **Consistency.** The `ids_to_id_cte` function exists precisely because the same VALUES-wrap pattern was being written inline in too many places. `values_to_value_cte` is the single-column equivalent; same motivation.
- **Future call sites.** The pattern applies any time a literal list of 16+ values feeds a `.in_()` — not just parser methods. Future use cases are cheaper if the helper is in hand.

Trade-off: one new helper (three short functions) in `utils/__init__.py`. Low cost; self-contained.

## Why no backend unit tests for the query fix

The N+1 fix's correctness proof is the ad-hoc smoke test documented in acceptance.md (old .in_() form vs new values-CTE form, row-set equality on a known perspective). Writing it as a proper unit test in `lingvodoc/tests/` was considered and rejected: that test directory appears abandoned, and reviving it responsibly means its own plan dir (framework choice, fixture setup, integration with CI, separation from lingvodoc-tests, etc.) — out of scope here.

For the current fix, the inline smoke test is enough to prove correctness; the subset re-run proves it holds end-to-end. If someone later decides to rebuild backend unit tests, the smoke snippet in acceptance.md is a reasonable seed for a regression test.

## Stop criterion

Pursue this plan to Chunk 4's acceptance bar (cascade rate ≤ 10% of Chunk 3 baseline, full-suite `MaxRetryError` < 5). If after landing a plausible fix the cascade rate is only marginally reduced (e.g., 50% → 40%) and no further hypothesis is well-supported by the Chunk 2 logs, **stop and document the residual as "best-effort; noise floor is what it is"**. The revival plan's ±25 tolerance on Keto Chunk 11 already handles that case; we don't need chromedriver perfection, just a demonstrable improvement.

Absolute time cap: **~1-2 full days of active work** across all chunks. If Chunk 3 can't produce a repro in a reasonable time, pivot to observational-only (fewer, larger runs; still useful for confirming a fix helps) rather than open-ended debugging.
