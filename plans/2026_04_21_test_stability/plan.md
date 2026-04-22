# Lingvodoc test-suite stability investigation

**Concise, actionable plan. For tradeoffs and decision rationale, see [rationale.md](rationale.md). Verification records as chunks are exercised: `acceptance.md` (to be added when first chunk lands).**

**Chunk status convention** (three states):

- `(draft)` suffix → chunk is under discussion; design may still change.
- no marker → finalized in plan, not yet executed AND verified.
- `✅` suffix → executed AND its acceptance bar exercised; verification recorded in acceptance.md.

## Context

The test-suite revival effort ([plans/2026_04_20_test_suite_revival/](../2026_04_20_test_suite_revival/)) landed a usable regression bar for Keto Chunk 11's shadow-mode comparison, but surfaced a residual chromedriver flakiness problem that the revival plan explicitly punted on:

- **Baseline 3 → Baseline 4** (no meaningful code change): pass count dropped 241 → 222.
- `MaxRetryError` cascades: 15 tests in B3 (2 files hit), 26 tests in B4 (3 different files hit) — i.e., chromedriver dies mid-run, different files affected each run, ~±20 run-to-run variance.
- `init: true` (tini as PID 1, workspace `e684fda`) **fixed zombie accumulation** (2200+ → 5 post-run) but was **necessary-not-sufficient** — Chrome itself still crashes sporadically during multi-hour runs.

See [../2026_04_20_test_suite_revival/acceptance.md §Baseline 4](../2026_04_20_test_suite_revival/acceptance.md) for the full observed pattern. The revival plan closed this out as "Optional future work (NOT blocking Keto)" because the noise floor (±25 tests) is documented and the Keto signal threshold (40+ tests) sits outside it.

This plan picks that thread up as a **separate, parallel workstream**. It is explicitly NOT on the Keto critical path.

## Goal

Reduce chromedriver flakiness to a small single-digit noise floor so future regression work (Keto Chunk 11 and beyond) doesn't spend cycles distinguishing real regressions from Chrome/chromedriver hiccups. Concretely:

- Characterise the failure mode — is it Chrome renderer OOM, chromedriver socket timeout, /dev/shm exhaustion under an unmeasured corner case, host X11 server hiccup, something else?
- Apply a targeted fix or mitigations (per-test driver, resource tuning, config flag).
- Re-baseline and show the `MaxRetryError` cluster reduced (target: < 5 per full run).

## Scope

- **In:** Diagnostic instrumentation (chromedriver + Chrome debug logs); isolated parallel backend/frontend to avoid blocking the main Keto workstream; targeted repro loop on a single flaky file; fix candidate A/B testing; updated config.py (Selenium service_args, Chrome flags) once a fix is validated.
- **Out:** Port to pytest. Test-content fixes (those were the revival plan's scope). Running multi-hour baselines just to confirm noise variance — that's already documented. Changes to the shared DB, seed dump, or Pyramid backend code (see "Isolation strategy" below).

## Connection to the Keto migration and revival plans

- The **revival plan** ([plans/2026_04_20_test_suite_revival/](../2026_04_20_test_suite_revival/)) is complete (all 8 chunks ✅). This plan picks up its deferred "Optional future work" section from Baseline 3 §Regressions and Baseline 4 §Optional future work. Do not duplicate the fixes it already landed (shm_size 4GB, init: true, nose1 shim, setup.py develop, etc.) — those remain in place. Reference, don't re-plan.
- The **Keto plan** ([plans/2026_04_14_keto_permissions/plan.md](../2026_04_14_keto_permissions/plan.md)) owns Chunks 8+. This stability work MUST NOT touch the backend source tree that Keto Chunk 8 edits, because `python setup.py develop` makes any backend edit visible to the running pserve mid-run. That's the entire reason for the isolation strategy below.

## Isolation strategy

Run a **second, parallel backend + frontend stack** dedicated to chromedriver investigation, alongside the main (Keto-development-hosting) stack. The second stack is what exercises the flakiness; the main stack keeps serving Keto Chunk 8 work unchanged.

### Backend — separate source tree via git worktree

- `git worktree add /tmp/lingvodoc-stable <pre-keto-ref>` from the lingvodoc repo.
- Fresh venv at `~/.local/lingvodoc-stable-venv/` (independent from the main `~/.local/lingvodoc-venv/`).
- `cd /tmp/lingvodoc-stable && ~/.local/lingvodoc-stable-venv/bin/python setup.py develop`.
- Modify `development.ini` in that tree to listen on `:6643` (not `:6543`).
- Launch: `~/.local/lingvodoc-stable-venv/bin/pserve development.ini > /dev/null 2>&1 &` (per the stdout/stderr discipline in [reference/dev_mode_host.md](../../reference/dev_mode_host.md) §Launch backend).

**DB is shared** with the main stack — `lingvodoc` database in the single Postgres instance. The test suite's operations are read-mostly on seeded data; the small subset that writes (task creation, dictionary creation) is safe to interleave across two backends since each row gets an independent ID. If contention shows up, fall back to a second DB (`lingvodoc_stable`) seeded from the same dump — more work, deferred until needed.

### Frontend — second instance on same source

- `cd lingvodoc-react && PROD=http://localhost:6643 PORT=3300 npm start` — second Node dev server on `:3300` pointing at the second backend.
- No separate clone of `lingvodoc-react` needed: Keto work doesn't touch the frontend source, so both stacks can share one working tree.
- **Why 3300 (not 3201):** `lingvodoc-react/webpack/server.js` listens on `port+1` when `HTTPS_CRT` is set (HTTPS twin of the HTTP port). With the main stack on `PORT=3200`, port 3201 is the reserved HTTPS slot. We don't activate HTTPS in dev mode, so 3201 would work today, but using 3300 dodges the latent conflict and mirrors the backend's `6543 → 6643` (+100) convention.

### Test invocation targeted at the stability stack

```bash
cd lingvodoc-tests/frontend
HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3300 SELENIUM_BROWSER=chrome \
  /home/myrix/.local/lingvodoc-tests-venv/bin/nosetests \
  --nocapture --nologcapture tests/<target>.py
```

(Test venv is unchanged — shared with the main stack. Only backend + frontend are duplicated.)

---

## Chunk 1: Stand up the parallel stack ✅

**Goal:** working second backend on `:6643` + second frontend on `:3201`, both serving requests against the shared DB. No test-related work yet — pure provisioning.

### Steps

1. Create worktree: `git -C /home/myrix/claude-code/lingvodoc/workspace/lingvodoc worktree add /tmp/lingvodoc-stable <pre-keto-ref>`. Pre-Keto ref is the lingvodoc commit that was Baseline 3's state (`288d838f` per revival acceptance.md §Baseline 1+2+3) — picks up no Keto-branch changes.
2. Fresh venv: `python3.10 -m venv ~/.local/lingvodoc-stable-venv`.
3. Install deps + develop into it: `pip install -r /tmp/lingvodoc-stable/server-requirements-1.txt && pip install -r /tmp/lingvodoc-stable/server-requirements-final.txt && cd /tmp/lingvodoc-stable && ~/.local/lingvodoc-stable-venv/bin/python setup.py develop`.
4. Copy `/tmp/lingvodoc-stable/development.ini`'s `[server:main]` port 6543 → 6643. Leave everything else (DB URL, Redis, logging paths) identical — the logs will mix with the main stack's `pyramid.log`, which is fine for this purpose (not investigating backend-side state).
5. Launch: `cd /tmp/lingvodoc-stable && ~/.local/lingvodoc-stable-venv/bin/pserve development.ini > /dev/null 2>&1 &`.
6. Frontend: `cd lingvodoc-react && PROD=http://localhost:6643 PORT=3300 npm start > /dev/null 2>&1 &`.

### Acceptance

- `curl -s -o /dev/null -w '%{http_code}\n' http://localhost:6643/` → 200.
- `curl -s -o /dev/null -w '%{http_code}\n' http://localhost:3300/` → 200.
- Main stack (`:6543` + `:3200`) continues to respond (not inadvertently broken).
- Test invocation against `:3300` runs `test_default_page.py` through to `OK` — proves the end-to-end path is wired.

---

## Chunk 2: Enable chromedriver + Chrome debug logging ✅

**Goal:** add diagnostic instrumentation to `lingvodoc-tests/frontend/config/config.py` so the next flake run leaves actionable artifacts behind. Keep the logging OFF by default (noisy + slow); gate on an env var so developers can `DEBUG_WEBDRIVER=1 nosetests …`.

### Approach

In `config.py`'s webdriver instantiation:

- **chromedriver service args**: `--log-path=/tmp/chromedriver.log --log-level=DEBUG --verbose`. Captures chromedriver's side of the socket conversation with Chrome — invaluable when a session dies with `MaxRetryError`.
- **Chrome flags**: `--enable-logging --v=1 --log-file=/tmp/chrome.log`. Captures Chrome's internal process logs (renderer crash details, OOM notifications, /dev/shm saturation).
- **Post-test dump**: on test failure, copy both log tails (last 500 lines) into the xunit report's stderr stream so acceptance.md entries can reference the crash context directly.

### Acceptance

- A deliberate crash repro (e.g., kill Chrome mid-test via `pkill chrome`) produces useful entries in both log files.
- Full-suite run with `DEBUG_WEBDRIVER=1` completes without meaningful slowdown (< 10% overhead).
- Config change is env-gated — non-debug runs behave exactly as before.

---

## Chunk 3: Build a repro loop on a known-flaky file ✅

**Goal:** get a reasonably fast, reasonably reliable reproduction of the `MaxRetryError` cluster. Without a repro, the fix is a dart throw.

### Approach

- Pick a file that cascaded in Baseline 4 but not Baseline 3: `test_localization.py` is a candidate (it cascaded in B4, didn't in B3; large surface, long running time per test).
- Loop: `for i in $(seq 1 20); do nosetests tests/test_localization.py --xunit-file=/tmp/loop-$i.xml; done`. Wall time ~40-80 min.
- Categorise each run: (a) clean pass, (b) one-off assertion failures (content), (c) `MaxRetryError` cascade. The cascade rate IS the stability signal.
- If the cascade rate on a single file is too low to repro in < 20 runs, escalate cumulative load:
  1. **Small-cluster loop**: alternate 2-3 files back-to-back; loop that pairing.
  2. **Full-suite loops**: `nosetests tests/` end-to-end, ~2–3h per run. Goes on the premise that the flake mechanism may require whatever cumulative state (chromedriver session history, Chrome renderer handle count, /dev/shm churn, OS-level resource state) the full preceding load produces — i.e., it's triggered BY the long tail, not by any one file on its own. In that case the only reliable repro is a real baseline.
  3. **Adversarial load**: reduced `shm_size` (temporarily) to force the corner case, or manually spam heavy cognate / phonology tests back-to-back.
- Stop at whichever escalation rung produces a usable repro.

### Acceptance

- A command or short script that produces a `MaxRetryError` cascade with ≥ 30% reliability in ≤ 20 minutes wall time, OR a documented reproducer at a higher load tier (e.g. "1 of every N full-suite runs").
- Diagnostic logs (Chunk 2) captured around at least 3 independent cascades for pattern matching.
- If no repro found at any rung: document the search in acceptance.md, pivot to observational-only approach (Chunk 5 runs against the raw flake rate of full baselines; smaller sample size, longer feedback loop, still actionable).

---

## Chunk 4: Prior-art web research ✅

**Goal:** broad, thorough web research pass on chromedriver flakiness in long Selenium runs, done IN PARALLEL with Chunk 3's long-running repro loops. Objective: narrow Chunk 5's hypothesis space before sinking hours into log-reading.

**Why this earns its own chunk:** chromedriver + Chrome flakiness in multi-hour CI suites is one of the most well-trodden paths in Selenium operations, and GitHub issues / Chromium bug tracker / Chrome for Testing changelogs / long-form blog posts from teams with the same problem are mature prior art. An hour of focused research can eliminate whole hypothesis branches that would otherwise consume a day of empirical log-reading. The cost is low (one agent pass); the expected return is disproportionately high. Done as a parallel chunk, not a sequential one — it runs while Chunk 3's full-suite loop burns wall time.

### Approach

Delegated to a general-purpose research agent with the full symptom brief (stack versions, flag set, ruled-out causes, reproduction attempts so far, asked questions). The agent browses GitHub issues (selenium, chromium, puppeteer, seleniumbase), Chromium bug tracker, Chrome for Testing release notes, chromedriver changelogs, Stack Overflow, and long-form blog posts. Output structured as: known-issue matches ranked by fit, fixes-that-worked with applicability, log signatures to grep for, anti-patterns to avoid, deep-cut ideas.

### Acceptance

- Findings written up in [research.md](research.md) (separate file — dense synthesis, point-in-time snapshot; kept distinct from plan/rationale which evolve with the work).
- [rationale.md §Why prior-art research before diagnosis](rationale.md) explains the expected-return argument.
- Chunk 5's hypothesis ordering is informed by the research's ranked log signatures.

---

## Chunk 5: Diagnose + fix ✅

**Goal:** identify the dominant cause and apply a fix.

Chunks 2 + 3 combined with the backend pyramid.log dive gave us the definitive answer. The pre-research hypothesis list from [research.md](research.md) is preserved for provenance, but does NOT describe our actual problem — our cascade is a **purely backend-side** slowdown in login POST, visible to the outside world as a Selenium wait timeout. See [rationale.md §Why the research's top hypotheses don't fit our cascade](rationale.md) for why the ProcessSingleton / FD-leak / native-crash / urllib3 hypotheses were all eliminated by evidence.

### What we actually found

At the cascade timestamp, backend pyramid.log shows a query storm inside `lingvodoc/schema/query.py:8609` (`Tsakorpus.process_perspective`): a Python loop iterating entities × running a SELECT parser_result.updated_at per-entity with `method.in_(21_parser_names)` — classic N+1. On a waitress-default 4-thread-pool this locks up a worker for tens of seconds, and the login POST arriving from Selenium queues behind it until `waitForXpath("//span[@class='top_menu__signed-user']")` hits its 15 s ceiling. setup_module's bare-except catches the TimeoutException, calls teardown_module → driver is dead, every subsequent test in the file fails in 0.001 s with MaxRetryError.

Full diagnosis walk-through: [acceptance.md §Chunk 3 rung 2 run 2 + §Chunk 5](acceptance.md).

### Fix components (applied together; all validated in one subset re-run)

1. **Revert the 60 s login wait** in `lingvodoc-tests/frontend/config/config.py::login()` back to the default 15 s. The 60 s was temporarily applied to confirm "slow, not hung"; validated (subset run 2: cascade=0 at 60 s). Keeping it long-term would mask future backend inefficiencies; the 15 s limit is the right sanity floor — see [rationale.md §Why not keep the 60s timeout](rationale.md).
2. **Re-raise + banner in `setup_module` except** so setup failures propagate as first-class errors (nose marks each test with the real TimeoutException), rather than silent-dead-driver + MaxRetryError cascade downstream. Banner makes the failure scream in stdout instead of being a one-line traceback inside the test dot grid.
3. **Collapse the N+1 at `query.py:8609`** — replace the per-entity loop with a single `func.max(dbParserResult.updated_at) … .scalar()` that joins parserresult × parser × entity_cte with the equalities already in the filter. Thousands of queries → one. Uses the established `func.max()` + `.scalar()` idiom (6+ call sites across the codebase, e.g. `scripts/migrate/__init__.py:783`).
4. **Values-CTE for the 21-method list** at both `query.py:8609` and `:8705` (opportunistic, since we're in the same function). Define a new `values_to_value_query / _cte / _cte_query` trio in `lingvodoc/utils/__init__.py` symmetric with the existing `ids_to_id_*`. Replace `dbParser.method.in_(Tsakorpus.parser_language_dict.keys())` with `dbParser.method == method_cte.c.value` after a `method_cte = values_to_value_cte(...)` binding. Marginal gain per-query but future-proofs the method list and keeps the call site self-documenting. Call sites touched in the same commit to avoid re-touching later. The sibling N+1 at `:8690` is STRUCTURALLY different (fetches full parser_result rows per entity for downstream processing) and is left alone — see [rationale.md §Why the :8690 sibling N+1 is deferred](rationale.md).
5. **No waitress thread bump, no switch to gunicorn.** A single-client test suite that overwhelms 4 threads is the exact signal we want; masking it would defeat the measuring-stick purpose. See [rationale.md §Why we're not bumping waitress threads](rationale.md).

### Validation procedure

All edits land in the stable worktree source first (`/tmp/lingvodoc-stable/...`), NOT committed until verified. `setup.py develop` means stable pserve picks up the edits on restart.

1. **Ad-hoc smoke test** of the values-CTE substitution on a known perspective. In-process (via pserve's pshell or equivalent): run the old `.in_()` form and the new `values_to_value_cte` form against the same entity set; assert row-set equality. Recorded in acceptance.md with exact commands + input + observed vs expected output.
2. **Subset re-run** (positions 0-19 only, ~35 min) with DEBUG_WEBDRIVER=1. Target: cascade count = 0, setup_module exception count = 0, login latency < 1 s at positions 18-19 (verified via chromedriver per-session logs), pass count at or above pre-fix subset baseline.
3. **If clean:** commit the query.py fix + utils/__init__.py helpers to `keto` on the main lingvodoc repo (not the worktree); commit the config.py changes to `keto` on lingvodoc-tests. Stable worktree then advanced to new keto tip so tests run against the committed code.

### Acceptance

- Subset re-run: `MaxRetryError` count = 0, `setup_module exception` count = 0.
- Smoke test documented in acceptance.md with row-set equality proof.
- Cascade pattern at positions 18-19 doesn't reproduce.
- Committed fix references this plan + the observed pyramid.log evidence.

---

## Chunk 6: Language-tree N+1 collapse (draft)

**Goal:** eliminate the ~4000-query language-traversal burst identified in Chunk 5's residual investigation — the second of two cascade-class N+1 bugs surfaced by the stability work. See [acceptance.md §Residual investigation](acceptance.md) for the pyramid.log evidence and [rationale.md §Hard scope boundary after Chunk 6](rationale.md) for why this is the last in-scope fix and what we're NOT doing.

**Root cause** (recap, full detail in the investigation notes):

`Language.resolve_tree()` at `gql_language.py:411-420` walks up the parent chain with `iteritem.parent` attribute-access in a Python loop — each access is a SQLAlchemy lazy-load SELECT. For many languages resolved in one GraphQL request with a cold identity-map cache, this becomes M × avg_depth queries (observed: ~4000 in a 4-5s burst). A disabled CTE path above (`if False:`, lines 325-404) was rejected as slower for many-language queries due to the same cache argument; the correct fix is neither path in isolation but **upfront batch preload at the point where many dictionaries are returned**.

### Approach

Preload all ancestor languages in one recursive CTE, in `Query.resolve_dictionaries` (`query.py:2145`) and `Language.resolve_dictionaries` (`gql_language.py:147`), AFTER the dbdicts list is gathered but BEFORE return. Populate SQLAlchemy's identity map via `DBSession.query(dbLanguage).from_statement(cte.select()).all()`. Downstream `Language.resolve_tree` `.parent` walks then hit the identity map with no SQL.

**Gated by GraphQL AST inspection.** Follow the pattern used by `Language_Resolver` (`gql_language.py:1474`) — walk `info.field_asts`, inspect the requested subfields of each returned Dictionary, and trigger preload only if the query asks for `language { tree }` or `language { parent }` (anything that forces ancestor resolution). Other queries pay zero overhead. The codebase already has this idiom, and this makes the fix self-limiting — no cost when tree/parent isn't requested.

### Distinct-ancestor-set CTE shape

```python
parent_ids = {(d.parent_client_id, d.parent_object_id)
              for d in dbdicts if d.parent_client_id is not None}
if not parent_ids:
    return dictionaries_list

ancestor_cte = (
    DBSession
        .query(dbLanguage)
        .filter(tuple_(dbLanguage.client_id, dbLanguage.object_id)
                .in_(list(parent_ids)))
        .cte(recursive=True))
ancestor_cte = ancestor_cte.union(
    DBSession
        .query(dbLanguage)
        .filter(
            dbLanguage.client_id == ancestor_cte.c.parent_client_id,
            dbLanguage.object_id == ancestor_cte.c.parent_object_id))
# Materializing populates identity map; return value discarded.
DBSession.query(dbLanguage).from_statement(ancestor_cte.select()).all()
```

(Exact SQLAlchemy syntax verified against the shape at `gql_language.py:351` which already does this; may need small adjustments.)

### Smoke test

Mirrors Chunk 5's smoke-test discipline. Before/after comparison on a known perspective/language-set, asserting:
1. Tree-resolution returns the same Language ancestors for each test language, in the same order.
2. Backend pyramid.log shows "~1 recursive CTE query, zero single-row `SELECT language WHERE object_id AND client_id` lookups" replacing the prior ~4000-query burst.

Results recorded in acceptance.md; script committed alongside if clean.

### Out of scope for Chunk 6 — see [rationale.md §Hard scope boundary](rationale.md)

- `Dictionary_Resolver` class refactor (symmetric with Language_Resolver). Future work.
- Full DataLoader infrastructure. Future work.
- `Language.resolve_dictionaries` (`gql_language.py:268`) nested language-tree patterns inside resolve_language_tree. If the same preload applies cleanly, touch it; otherwise note + defer.
- Anything else surfaced during implementation. **HARD STOP. See scope-boundary section of rationale.md.**

### Acceptance

- After subset run (same glob as Chunk 5's validation, positions 0-19): `SELECT language` query count in pyramid.log during cascade-window test drops from ~4000 to <100.
- No `setup_module FAILED` banner in stdout for positions 18-19 under the 15s login timeout.
- Smoke test equivalence-before-after recorded in acceptance.md.
- Commits: one in `lingvodoc` keto (the preload + AST inspection), referenced back here.

---

## Chunk 7: Final confirmation baseline + handoff to iterative plan (draft)

**Goal:** record the post-fix confirmation baseline and hand the stable stack off to the iterative-improvement plan. **No teardown** — the stable stack (worktree + stable-venv + pserve :6643 + npm :3300) stays up as the testing harness for [plans/2026_04_22_test_suite_iterative/](../2026_04_22_test_suite_iterative/) where it'll be the isolated playground for the categorize-fix loop. See [rationale.md §Why we're not tearing down the stable stack](rationale.md).

### Steps

1. Run ONE full baseline against the **stable stack** (`:6643` + `:3300`, with Chunk 5 + 6 fixes) for confirmation: expect 220-245+ passes, `MaxRetryError` count 0, setup_module-timeout count 0.
2. Archive the confirmation xunit under `plans/2026_04_20_test_suite_revival/baselines/post-stability-fix-results.xml` (baselines all live in one place for cross-comparability).
3. Cross-reference the result from [../2026_04_20_test_suite_revival/acceptance.md](../2026_04_20_test_suite_revival/acceptance.md) §Baseline 4 §Optional future work: "resolved; see plans/2026_04_21_test_stability/".
4. Record post-baseline state + handoff note in this plan's acceptance.md.
5. Mark plan ✅; create [plans/2026_04_22_test_suite_iterative/](../2026_04_22_test_suite_iterative/) directory with its own plan + rationale stubs for the next workstream to build on.

Explicitly NOT doing:
- `git worktree remove /tmp/lingvodoc-stable` — worktree stays for iterative plan.
- Killing `~/.local/lingvodoc-stable-venv/` pserve on :6643 — stays up.
- Killing frontend on :3300 — stays up.
- Any merging between keto-branch committed fixes and stable worktree (stable worktree stays at `5c2630c0` with edits replicated from what's now committed to keto; for iterative plan it may be advanced to latest keto tip so the worktree's pserve serves committed code).

### Acceptance

- Confirmation baseline xunit archived; numbers + delta vs revival Baseline 3/4 documented in this plan's acceptance.md.
- Revival plan's Baseline 4 entry cross-references this plan's resolution.
- Iterative-improvement plan dir created with plan.md/rationale.md stubs; handoff points explicitly named (stable stack at :6643/:3300, reproducer is full-suite loop on stable stack, baseline-for-comparison is `post-stability-fix-results.xml`).

---

## Files added by this plan

- `plans/2026_04_21_test_stability/{plan.md, rationale.md, acceptance.md, research.md}` — this plan.

## Files modified by this plan

In **lingvodoc-tests** repo:
- `frontend/config/config.py` — env-gated debug logging (Chunk 2), validated flake fix (Chunk 4).

In the **workspace** repo (possibly):
- `.devcontainer/docker-compose.yml` or a new init.d recipe — IF Chunk 4 lands a container-level fix (e.g., cgroup memory cap, additional tmpfs). Not guaranteed.

In the **revival plan**:
- `plans/2026_04_20_test_suite_revival/acceptance.md` §Baseline 4 — cross-reference note on resolution.
- `plans/2026_04_20_test_suite_revival/baselines/post-stability-fix-results.xml` — confirmation baseline.
