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

## Why we're not tearing down the stable stack

Original plan.md Chunk 6 (now Chunk 7) said "teardown the parallel stack" as the final step. User note 2026-04-22 course-corrected: the stable stack is valuable as the isolated testing harness for the planned iterative-improvement plan. Tearing it down at Chunk 7's end would just mean re-standing-it-up for the iterative plan's Chunk 1, wasting time + venv-rebuild churn.

So Chunk 7 is explicitly NOT teardown. It's: final baseline + cross-reference + handoff. The stable stack (worktree at `/tmp/lingvodoc-stable` detached at `5c2630c0`, stable venv, pserve on :6643, second npm dev server on :3300) stays running. The iterative plan picks it up as-is.

Two small caveats for the handoff:
- The stable worktree diverges from keto tip after Chunks 5 + 6 land their commits on keto — the edits were applied in the worktree for isolated testing. Simpler: advance the worktree to new keto tip via `git -C /tmp/lingvodoc-stable fetch && git checkout <new-keto-tip>`, then restart the stable pserve so setup.py develop serves committed code. Done in the handoff step.
- Long-running stable pserve accumulates pyramid.log rotation (2GB cap per our Chunk 5 adjustment). If the iterative plan needs a FRESH log for an investigation, rotate via kill-and-restart; otherwise the existing rolling log covers it.

## Chunk 6 design decisions (recorded 2026-04-22)

### Decision: NO threshold on dictionary count for the preload fire condition

**Background.** The `preload_language_ancestors_for_dictionaries(info, dbdicts)` helper has TWO possible activation gates:

1. **AST gate** — only fire if the GraphQL query asks for `dictionaries { tree }`. Mandatory; without it we'd pay the preload cost for queries that never need ancestor data.
2. **Count threshold** (proposed by user 2026-04-22) — additionally fire only if `len(dbdicts) ≥ N` for some threshold N (heuristic from earlier values-CTE discussion suggested N=16). Below the threshold, fall back to naive lazy-load.

The user explicitly asked for thorough examination of whether to add a count threshold on top of the AST gate. Recording the full analysis here so the decision is self-justifying for future readers.

**Cost model.** Let:
- D = number of dictionaries returned
- A = average ancestor chain length per dictionary's parent Language
- M = distinct parent Languages across the dictionaries (M ≤ D)

| Path | Conditions | Naive cost (no preload) | Preload cost (always-fire) | Preload cost (threshold ≥ 16) |
|---|---|---|---|---|
| AST gate skipped | tree NOT requested | 0 (no walk) | 0 (gated out) | 0 (gated out) |
| D = 0 | filter returned no dicts | 0 | 0 (early return) | 0 (early return) |
| Tree requested, D=1, A=1 | one dict, parent is root | 1 query | 2 queries | 1 query (below threshold) |
| Tree requested, D=1, A=2 | one dict, 2-deep chain | 2 queries | 2 queries (tie) | 2 queries (tie) |
| Tree requested, D=1, A=5 | one dict, 5-deep chain | 5 queries | 2 queries | 5 queries — **misses win** |
| Tree requested, D=10, A=3, shared root | minor case | ~3 queries | 2 queries | ~3 queries |
| Tree requested, D=10, A=3, disjoint | normal medium load | up to 30 queries | 2 queries | 30 queries — **misses big win** |
| Tree requested, D=100, A=4 | the cascade case | 200-400 queries | 2 queries | 200-400 queries — **misses huge win** |

**Pros of always-fire (AST gate only, no count threshold):**

- Simpler code: one conditional, easy to reason about, easy to maintain.
- Consistently fast for non-trivial cases (≥3 ancestors anywhere): always 2 queries, regardless of D.
- Predictable performance: the same query shape, the same cost, every time the gate fires.
- No tuning knob to misconfigure.
- Future-proofs against changing data shapes (adding new languages, deeper trees, more ancestors).

**Cons of always-fire:**

- Loses by exactly **1 query (~5 ms)** in one narrow edge case: D=1, A=1 (one dictionary, language parent is the root). This is the only path where always-fire pays more than naive.

**Pros of count threshold (≥16):**

- Saves the 1-query overhead in the D=1, A=1 case — but ALSO saves 1-2 queries in any small-D case. Total saving across realistic small-D requests: bounded by the threshold value × ~5 ms = ~80 ms in the absolute-worst case where every request is D=1.

**Cons of count threshold:**

- **Misses important wins.** D=5 with A=10 (deep tree, few dicts) costs 50 queries naively but threshold skips preload — exactly the wrong outcome. Threshold can't see depth, only count.
- **Conceptually wrong granularity.** The right question is "is the preload cheaper than the alternative?" The answer depends on M and A, not D. Thresholding on D is a proxy that occasionally gets the wrong answer.
- **Tuning knob to justify.** Why 16 and not 8 or 32? The values-CTE rule of thumb is for large IN-list rendering, a fundamentally different concern from "is preloading worth it?" Borrowing the threshold without adapting it is cargo-culting.
- **Code complexity.** One more parameter, one more conditional, one more thing for future readers to wonder about.
- **Inconsistent perf surface.** Users observe "fast for big lists, slow for small lists with deep trees" — hard to reason about, easy to confuse.

**Edge-case repercussions of choosing always-fire:**

- D=0: helper returns early after the parent_ids set is empty. Zero queries. Same as threshold case.
- D=1, A=1, tree requested: ~5 ms wasted vs. naive. Bounded; well below variance noise.
- D=1, A=high: preload wins. Threshold loses.
- D=100, A=any: preload wins big. Threshold (if ≥16) also wins, but identical outcome.
- D=15, A=any (just-below-threshold case): preload wins; threshold misses.

**Edge-case repercussions of choosing threshold≥16:**

- All large-D cases: identical to always-fire (preload runs).
- Medium-D, deep-tree cases (e.g. D=5, A=10): preload misses; naive cost 50 queries.
- Small-D, shallow-tree cases (e.g. D=1, A=1): saves 1 query.
- Small-D, deep-tree cases: misses.

**Alternative: threshold on parent_ids set size, not D.** If we genuinely wanted a guard against degenerate cases where preload loses, the right metric is "distinct parent Languages" (parent_ids set size after dedup). Rule: fire preload only if `len(parent_ids) ≥ 2`. Rationale — if all dictionaries share one parent Language, naive walks load that language once + cache hits afterwards = ~1 query; preload pays 2 queries and loses by 1.

But even this is noise-floor optimization: when `len(parent_ids) == 1` AND tree requested, we save 1 query for the very narrow case AT the cost of one more conditional. Not worth it.

**Decision: always-fire after AST gate.** No count threshold, no parent_ids size threshold. The gate condition is "is the data the client asked for going to require ancestor walking? If yes, preload — once, predictably." The cost of being wrong (1 extra query, ~5 ms) is bounded and tiny; the cost of being right (avoiding 100s of queries) is unbounded and large.

**User confirmation 2026-04-22:** "good reasoning on no threshold for preload, let's go with it and with all planned changes". Recorded.

### Decision: scope override — extend Chunk 6 to cover DictionaryPerspective.tree

**Background.** Surfaced during Chunk 6 implementation: `DictionaryPerspective` also has a `tree` GraphQL field at `gql_dictionaryperspective.py:857`, with a `resolve_tree` at line 1040 that delegates to `Dictionary.resolve_tree` → `Language.resolve_tree`. So `perspectives { tree }` queries hit the same N+1 cascade through a one-extra-resolver-layer indirection.

Original Chunk 6 scope was strictly the dictionaries-resolver preload. Adding the perspectives preload is an expansion.

**Hard scope boundary section (above) self-citation triggered.** I cited the boundary, quoted the rationale, and asked for explicit user override.

**User override 2026-04-22:** "on #2, I override; note this explicitly in the docs, rationale is that this is completely similar case, mostly the same mechanism, and that perspective's tree thing actually calls dictionary.resolve_tree(), it is close enough inside the scope of the dictionary tree fix that I consider it not a scope expansion we hard committed against".

**Accepted reasoning:** because `Perspective.resolve_tree` literally calls `Dictionary.resolve_tree`, the underlying mechanism is the same — language-ancestor walking. The perspective preload wraps the same `_preload_language_ancestors_core` (which is the actual fix); the wrapper just walks one extra step (Perspective → parent Dictionary) before hitting that core. Treating perspective preload as inside-scope rather than as a Chunk-6a expansion is consistent with the boundary's reason 1 ("conceptual closure of the cascade-class fix"), not in violation of it.

Implementation:
- `_preload_language_ancestors_core(parent_lang_ids)` — internal core, both wrappers call it.
- `preload_language_ancestors_for_dictionaries(info, dbdicts)` — extracts parent Lang IDs from dicts, gates on `dictionaries { tree }` AST.
- `preload_language_ancestors_for_perspectives(info, dbperspectives)` — does ONE extra IN-load of parent Dictionaries, extracts THEIR parent Lang IDs, calls core. Gates on `perspectives { tree }` AST.

Call sites added: `Query.resolve_dictionaries`, `Query.resolve_perspectives`, `Language.resolve_dictionaries`, `Dictionary.resolve_perspectives`. Last one uses a localized `from .gql_language import …` to avoid circular-import setup at module load time (Dictionary references Language but Language references back via dictionaries-resolver).

### Decision: Redis db=1 isolation for stable stack

**Background.** User flagged 2026-04-22: stable backend was sharing Redis with main backend (both at `localhost:6379, db=0`). Translations cache (17K+ keys), task status, current_tasks lists, auto-entity counters all populated by either backend visible to the other. If we're modifying backend code in the stable stack (Chunks 5, 6), cached data could become stale relative to the new code; conversely main backend updates could pollute stable's cache.

**Decision:** stable stack uses `db = 1` in `[cache:redis:args]`. One-line change in stable's `development.ini`. Redis has 16 logical DBs by default; isolation is keyspace-level, no separate Redis instance needed.

**Repercussions:** stable's cache starts cold (1 IN, growing as it populates). First few requests slightly slower. Acceptable.

**Also flagged in same survey:**
- `[backend:storage] path = /tmp/` was shared → changed to `/tmp/lingvodoc-stable-storage/` per stack to avoid file collisions.
- `[backend:storage] prefix = http://localhost:6543/` pointed at MAIN backend's port (this is the "6453 / 6643" the user spotted) → changed to `http://localhost:6643/` so stable serves its own uploaded files.
- Other resources (PostgreSQL data, Keto, dedoc, MinIO temp, SMTP) accepted as shared per the analysis in [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md).

Generic version of the parallel-stack isolation guidance lives in [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md) so it's discoverable for future parallel-stack work outside of stability investigations.

## Hard scope boundary after Chunk 6

**Commitment recorded 2026-04-22.** The language-tree N+1 fix (Chunk 6) is the LAST in-scope backend optimization in this stability plan. After it, Chunk 7 is strictly teardown + confirmation baseline. No more "while we're here" additions.

### Why this boundary

1. **Conceptual closure.** The stability investigation surfaced two concrete N+1 bugs of the same class (parserresult, then language-tree). Landing both is a clean narrative: "the cascade mechanism was driven by backend queries queuing behind per-row loops; both instances found in this investigation are fixed." A third or fourth would shift the plan from "fix the cascade" to "optimize the backend," which is a different program with different discipline.
2. **Diminishing reliability of repro.** Chunk 3's deterministic reproducer (subset positions 0-19) was tuned specifically to force the original cascade. After the language-tree fix, we'll be past the original cascade's symptoms — any further "opportunistic" optimizations would rely on secondary pyramid.log evidence from increasingly synthetic workloads. That's a slippery slope toward chasing noise.
3. **Plan velocity debt.** Chunk 5 landed in hours. Chunk 6 is similarly scoped. If we allow Chunk 6 to expand into Chunk 6a, 6b, 6c, the plan's closure time blows out, the stable worktree occupies disk + resources longer, the parallel Keto work stream's "no backend source edits during investigation" gate extends unnecessarily.
4. **Iterative-improvement plan exists for exactly this.** [plans/2026_04_22_test_suite_iterative/](../2026_04_22_test_suite_iterative/) (to be created after this plan's Chunk 7) is the designated home for further backend fixes, isolation-runner categorization, UI-drift repairs, and anything else that improves the measuring stick. Dumping extra work into this plan instead of the iterative plan would retroactively blur both plans' goals.

### What "out of scope" means concretely

**Not touching in Chunk 6** (even if it would be convenient while we're in the same file):

- The `Dictionary_Resolver` class refactor (symmetric with `Language_Resolver`). The current fix uses manual AST inspection at two call sites — slightly more verbose than having a Dictionary_Resolver would be, but isolates the change and preserves the existing resolver shape. Full refactor lands in the iterative plan if it pays off.
- Full DataLoader infrastructure. Would give generic batching for all similar N+1s but is significant new architecture; iterative plan.
- Other N+1s that may surface in pyramid.log during Chunk 6 smoke testing. If we notice them, they go in the iterative plan's backlog, not this plan.
- Any optimization of `Language.resolve_tree` or the `if False:` CTE path — the preload at `resolve_dictionaries` level makes the existing iteration efficient (cache hits), so the downstream code stays untouched.
- Enabling the sibling N+1 collapse at `query.py:8705` (already noted as deferred in Chunk 5 rationale).

### Self-citation instructions if scope drifts

If this scope boundary gets challenged in future turns ("while we're here, could we also fix Y?"), I should:

1. Cite this section explicitly by link and quote the relevant rationale point.
2. Note the iterative-improvement plan as the proper home for Y.
3. Ask the user to confirm an explicit scope-change decision before acting — this boundary isn't user-overridable by ambient pressure, only by an explicit "yes, expand the scope" that we then re-justify.

User 2026-04-22 quote for grounding: *"let's hard commit to this specific fix being the last in the plan, and if I would waver in this later, please remind me why we hard committed, with all the reasoning, need to contain the scope."*

## Stop criterion

Pursue this plan to Chunk 4's acceptance bar (cascade rate ≤ 10% of Chunk 3 baseline, full-suite `MaxRetryError` < 5). If after landing a plausible fix the cascade rate is only marginally reduced (e.g., 50% → 40%) and no further hypothesis is well-supported by the Chunk 2 logs, **stop and document the residual as "best-effort; noise floor is what it is"**. The revival plan's ±25 tolerance on Keto Chunk 11 already handles that case; we don't need chromedriver perfection, just a demonstrable improvement.

Absolute time cap: **~1-2 full days of active work** across all chunks. If Chunk 3 can't produce a repro in a reasonable time, pivot to observational-only (fewer, larger runs; still useful for confirming a fix helps) rather than open-ended debugging.
