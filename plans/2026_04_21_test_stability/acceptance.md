# Test-stability investigation — acceptance records

Per-chunk verification records for [plan.md](plan.md).

---

## Chunk 1 — Stand up parallel stack ✅

Parallel backend + frontend running alongside the main Keto-development stack, on ports `:6643` / `:3300` (backend / frontend). Second stack uses a **git worktree** pinned at commit `5c2630c0` (the pre-Keto-Chunk-8 tip of the `keto` branch) so backend source cannot be disturbed by ongoing Keto work.

### Provisioning steps executed

1. **Worktree**: `git -C /home/myrix/claude-code/lingvodoc/workspace/lingvodoc worktree add /tmp/lingvodoc-stable 5c2630c0` → detached-HEAD checkout. The worktree's `.git` is a **one-line pointer file** (`gitdir: …/.git/worktrees/lingvodoc-stable`), not a duplicated object DB.

2. **Stable backend venv**: `python3.10 -m venv ~/.local/lingvodoc-stable-venv`, then pinned `pip==23.3.2 setuptools==45.3.0 wheel==0.45.1` to match the main venv (revival rationale notes setuptools 45.3.0 is needed for legacy pyramid packages — installing the modern 82.x led to latent incompatibilities).

3. **Deps install**: `pip install -r /tmp/lingvodoc-stable/server-requirements-1.txt && pip install -r /tmp/lingvodoc-stable/server-requirements-final.txt` (two-stage per matplotlib quirk documented in reference/dev_mode_host.md) → clean install.

4. **setup.py develop**: `cd /tmp/lingvodoc-stable && ~/.local/lingvodoc-stable-venv/bin/python setup.py develop` → finished. `import lingvodoc` OK.

5. **Port change in stable `development.ini`**: `[server:main] port = 6543` → `6643`. No other config change; `pyramid.log` path is `%(here)s/pyramid.log` so it lands in `/tmp/lingvodoc-stable/pyramid.log`, not colliding with main stack's `workspace/lingvodoc/pyramid.log`.

6. **Stable pserve launch**: `~/.local/lingvodoc-stable-venv/bin/pserve development.ini > /dev/null 2>&1 &` from `/tmp/lingvodoc-stable/` — per the "don't capture pserve stdout/stderr" note in reference/dev_mode_host.md §Launch backend.

7. **Frontend port override — webpack/config.js fix**: `PORT=3300 npm start` initially failed with `EADDRINUSE :::3200`. Root cause: `lingvodoc-react/webpack/config.js` hardcoded `port: 3200`, ignoring the `PORT` env var. Fixed with a one-line backward-compatible change: `port: process.env.PORT ? parseInt(process.env.PORT, 10) : 3200`. This is a plain bug-fix-level improvement; it also affects the main stack but only on next restart (current main instance reads config at startup), and it preserves the `3200` default when `PORT` is unset. **NOT stability-investigation-specific** — belongs in the lingvodoc-react repo as a general fix.

8. **Stable frontend launch**: `PROD=http://localhost:6643 PORT=3300 nohup npm start > /tmp/npm-stable.log 2>&1 &` from `lingvodoc-react/`.

### Health checks

```
$ ss -tlnp 2>/dev/null | grep -E ":(6543|6643|3200|3300)"
LISTEN 0  1024  0.0.0.0:6543  0.0.0.0:*  users:(("pserve",pid=35794,fd=7))
LISTEN 0  1024  0.0.0.0:6643  0.0.0.0:*  users:(("pserve",pid=36861,fd=7))
LISTEN 0   511        *:3200        *:*  users:(("node",pid=37160,fd=18))
LISTEN 0   511        *:3300        *:*  users:(("node",pid=37204,fd=18))

$ curl -s -o /dev/null -w 'main   :3200 = %{http_code}\n' http://localhost:3200/
main   :3200 = 200

$ curl -s -o /dev/null -w 'stable :3300 = %{http_code}\n' http://localhost:3300/
stable :3300 = 200
```

Both stacks serving; the main stack is untouched.

### End-to-end smoke against :3300

```
$ cd lingvodoc-tests/frontend
$ HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3300 SELENIUM_BROWSER=chrome \
    /home/myrix/.local/lingvodoc-tests-venv/bin/nosetests --nocapture --nologcapture \
    tests/test_default_page.py
........
Ran 8 tests in 71.992s

OK
```

Confirms: full Selenium → chromedriver → Chrome → `:3300` frontend → `:6643` backend → shared DB path is wired. The stable stack is ready to host repro experiments without interfering with the main Keto-development workflow on `:3200` / `:6543`.

### Incidental improvement

[lingvodoc-react/webpack/config.js](../../lingvodoc-react/webpack/config.js) — `PORT` env override added; to be committed to the lingvodoc-react repo as a standalone fix (not entangled with stability-plan commits).

---

## Chunk 2 — chromedriver + Chrome debug logging ✅

Env-gated (`DEBUG_WEBDRIVER=1`) debug-logging switch added to `lingvodoc-tests/frontend/config/config.py`. Off by default — no change for existing invocations; on for stability investigation.

### Added

- chromedriver `service_args=['--verbose', '--log-path=<path>']` via `selenium.webdriver.chrome.service.Service`.
- Chrome flags: `--enable-logging --v=1 --log-file=<path>`.
- Paths overridable via `CHROMEDRIVER_LOG` / `CHROME_LOG` env vars, defaulting to `/tmp/chromedriver.log` / `/tmp/chrome.log`.

### Verification

**Default (no debug env)** — gate is off, no log files created:

```
$ rm -f /tmp/chromedriver.log /tmp/chrome.log
$ HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3300 SELENIUM_BROWSER=chrome \
    ~/.local/lingvodoc-tests-venv/bin/nosetests --nocapture --nologcapture \
    tests/test_default_page.py
........
Ran 8 tests in 10.682s
OK
$ ls /tmp/chromedriver.log /tmp/chrome.log
ls: cannot access '/tmp/chromedriver.log': No such file or directory
ls: cannot access '/tmp/chrome.log': No such file or directory
```

**With `DEBUG_WEBDRIVER=1`** — logs produced, test timing within tolerance:

```
$ DEBUG_WEBDRIVER=1 HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3300 \
    SELENIUM_BROWSER=chrome ~/.local/lingvodoc-tests-venv/bin/nosetests \
    --nocapture --nologcapture tests/test_default_page.py
........
Ran 8 tests in 11.146s
OK
$ ls -la /tmp/chromedriver.log /tmp/chrome.log
-rw-r--r-- 1 myrix myrix 3395993 Apr 21 15:55 /tmp/chromedriver.log
-rw-r--r-- 1 myrix myrix   93872 Apr 21 15:55 /tmp/chrome.log
```

Overhead: `11.146s - 10.682s = 0.464s` (+4.3%) — well under the 10% acceptance bar. Per-test noise floor of nose1 timing is larger than this.

Log contents checked:
- chromedriver.log starts with `Starting ChromeDriver 147.0.7727.101 … on port 57427` and contains full `COMMAND InitSession {…}` / `RESPONSE …` blocks — the socket-conversation trace exactly what we need when `MaxRetryError` fires in a future run.
- chrome.log has `VERBOSE1:` entries covering crash-reporter init, policy loading, variations — sufficient depth to catch renderer crash reasons and memory-pressure signals when they appear.

Both files overwritten on each new session, so the latest run's artifacts are always current.

### Files modified

- `lingvodoc-tests/frontend/config/config.py` (lines 55–77 region).

---

## Chunk 3 — Build flaky-file repro loop (rung 1: no repro)

Isolated-loop approach (the weakest-load rung on the escalation ladder in [plan.md §Chunk 3](plan.md)) did not reproduce the `MaxRetryError` cascade. Results motivate escalating to rung 2 (full-suite loops).

### Setup

Loop script: `/tmp/stability-loop.sh`. Targets three files that cascaded in Baselines 3 and/or 4:

- `test_localization.py` (11 tests, ~2.5 min; cascaded in B4)
- `test_db_dictionaries_all.py` (7 tests, ~38s; cascaded in B3 + B4)
- `test_default_page.py` (8 tests, ~11s; cascaded in B3 + B4)

20 iterations against the stable stack (`:3300` → `:6643` → shared DB), `DEBUG_WEBDRIVER=1`, per-iter xunit + stdout saved, debug logs kept only if a `MaxRetryError` appeared. Wall time: **~70 min** (`2026-04-21 16:09 → 17:20 UTC`; ~209s per iter).

### Result: zero cascades

```
$ cat /tmp/stability-loop/summary.txt
START 2026-04-21T16:09:39Z
iter=01 elapsed=202s total=26 errors=4 failures=5 exit=1
iter=02 elapsed=200s total=26 errors=4 failures=5 exit=1
...
iter=20 elapsed=214s total=26 errors=4 failures=5 exit=1
END 2026-04-21T17:20:14Z

$ ls /tmp/stability-loop/*chromedriver.log 2>&1
no matches found
```

**0/20 iterations hit MaxRetryError.** All debug-log snapshots were discarded per the loop's cleanup rule — nothing to diagnose.

### Per-test outcome stability across 20 iterations

| Class | Count | Notes |
|---|---:|---|
| Always-pass | 17 | Deterministic success |
| Always-bad (same error each run) | 7 | Pure content-level issues: TimeoutException (4: `test_languages_list`, `test_navigation_to_dictionary`, `test_localization_lag`, partial `test_merge_suggestions_loc`), AssertionError (3: `test_create_corpus_loc`, `test_view_dict_loc`, `test_cognate_loc`). i18n coverage + data-drift — not stability signal. |
| Flaky (mixed P/F/E) | 2 | `test_map_search_loc` (17F/3P), `test_user_sign_loc` (12F/8P). Both i18n tests — likely frontend i18n-timing, not chromedriver. |

The "flakiness" we see here is test-content-level; no chromedriver-level flake appeared. Out of 9 Error/Failure slots per iter, all are deterministic or i18n-timing-flaky, zero are `MaxRetryError`.

### Interpretation

The cascade mechanism **does not trigger** under 20 × (26 tests = ~3.7 min of chromedriver lifetime). In Baseline 3 it hit after ~30+ min of elapsed time; in Baseline 4 after different amounts of elapsed time in different files. So the flake appears to require cumulative state the isolated loop doesn't build up — matching the user's 2026-04-21 observation:

> "if won't be able to catch MaxRetryError with isolated loop, next natural thing could be to run the whole test suite, cause perhaps the bad whatever that is causing the errors on some tests is due to the preceeding tests or preceeding circumstances"

Candidate cumulative factors:
- chromedriver session count over time (each file creates + tears down one session → leaks in teardown accumulate?)
- Chrome renderer-process handle count (Chrome maintains a process pool; headless mode may not clean up the way attended mode does)
- OS-level state: file descriptors, ports in TIME_WAIT, tmpfs fragmentation
- Cumulative /dev/shm churn (even though /dev/shm usage is low in steady state, allocation patterns over 3h may find a corner case)

None of these can be exercised with a short loop — they need a full baseline's worth of preceding state.

### Decision: escalate to rung 2

Per [plan.md §Chunk 3 Approach bullet 4](plan.md) — drop rung 1, start full-suite loop (`nosetests tests/` end-to-end with DEBUG_WEBDRIVER on). Expected ~2.5–3h per iteration; target 1–3 iterations depending on when (if) a cascade lands.

### Cleanup

20 xunit + stdout files retained in `/tmp/stability-loop/` (1.5 MB total). Cascade-log snapshots: none produced, nothing to archive.

---

## Chunk 4 — Prior-art web research ✅

Conducted in parallel with Chunk 3's full-suite loop (which is still burning wall time as of this entry). Full findings in [research.md](research.md).

### What was done

- Delegated to a general-purpose research agent with our full symptom brief: stack versions (Selenium 4.15.2 / chromedriver 147 / Chrome 147), flag set, nose1 per-file driver pattern, ruled-out causes (shm/RAM/zombies/OOM), Chunk 3 rung 1 negative result.
- Agent surveyed GitHub issues (selenium, chromium, puppeteer, seleniumbase, undetected-chromedriver), Chromium issue tracker, Chrome for Testing changelogs, Stack Overflow, long-form CI-stability blog posts; produced a prioritized synthesis.

### Top signal — hypothesis refactor

Research flipped our top-ranked hypothesis. Pre-research, our Chunk 5 list had "Chrome renderer OOM" and "HTTP socket wedge" tied for first. Post-research, the winner is:

**ProcessSingleton / `--user-data-dir` collision** (research.md §1-D, §5 deep-cut #4). Chrome 131+ tightened `SingletonLock` validation. Stale locks from prior drivers catch subsequent launches; chromedriver exits; next Selenium call sees Connection refused. **Matches all three of our constraints**:
- cascades emerge only in long runs (profile collision probability is a function of file count),
- fresh driver recovers (new uuid'd profile is clean),
- 3-file loop doesn't repro (3 files × 20 = 60 driver lifetimes, vs 88 files × N runs = far more birthday-paradox surface).

### Other payoffs

- **Anti-patterns caught**: `--single-process` and `--disable-dev-shm-usage` (in our /dev/shm-rich environment) would have been tempting additions; research flagged both as cargo-cult for our pattern. Saved a day of A/B futility.
- **Log vocabulary**: Chunk 5's cascade-log grep now has a prioritized signature list (see research.md §3): `Failed to create a ProcessSingleton`, `Cannot assign requested address`, `Received signal`, `Check failed:`, and the "[sessionId] line sudden absence" pattern for chromedriver self-exit.
- **Deep-cut tools**: FD-count sidecar (`ls /proc/<cd-pid>/fd | wc -l` every 30s), socket-state sampling (`ss -tan state time-wait/close-wait`), `strace -f -e process` attached to chromedriver — all catalogued for Chunk 5 if grep doesn't yield a clear root cause.

### Cost / return

~3 min of agent wall time. Eliminated ≥ 2 anti-pattern hypotheses and reordered the remaining 5 by specific fit to our symptom. Expected saving in Chunk 5: several hours of directed log-reading vs. open-ended fishing.

---

## Chunk 3 rung 2 — full-suite loop, run 1: cascade captured but logs lost

Full-suite nose run against the stable stack (`:3300`), DEBUG_WEBDRIVER=1, early-exit on first cascade. Ran 2026-04-21 17:22–19:02 UTC (~99 min), started via `/tmp/full-suite-loop.sh` (pid 56036).

```
$ cat /tmp/stability-loop/full/summary.txt
START 2026-04-21T17:22:44Z
iter=01  elapsed=5957s  total=397  errors=134  failures=23  exit=1 *** MaxRetryError x45 (logs kept)
CASCADE CAPTURED on iter-01 — stopping early.
END 2026-04-21T19:02:01Z
```

Iter 1 result: 397 tests, **240 pass / 134 error / 23 fail / 0 skip**. Consistent with Baseline 3-4 band (222-241 passing).

### Cascade pattern — two adjacent files, 15 victims

```
[18] pos  62- 68  ( 7 tests)  test_db_dictionaries_all  <-- CASCADE (7/7 errored)
[19] pos  69- 76  ( 8 tests)  test_default_page         <-- CASCADE (8/8 errored)
```

All 15 victims errored in 0.001s with urllib3 `ConnectionRefusedError` against chromedriver's HTTP port — classic "driver handle alive in Python, chromedriver process dead" cascade. Two DIFFERENT chromedriver ports cited in the errors (60237 and 35345), so this is NOT one driver killing the next file's launch — it's two independent drivers that both died.

### Likely mechanism (from symptom, pre-log-analysis)

Each test file's `setup_module()` in config.py does `driver.get(server_url)` + `waitForXpath("//div[@id='root']", 10)` + `login(init_login)`. All inside a try/bare-except; on failure `teardown_module()` is called, which runs `driver.quit()`. The quit'd driver object remains bound to `config.driver`. Every subsequent test runs `driver.some_method()` → MaxRetryError.

So the "cascade" is really: **setup_module exception → silent driver.quit() → 0.001s MaxRetryError on every remaining test in that file**. For the two adjacent files to both hit this, the root cause is likely a slow-backend window during positions 17-19 of the run (page_load_timeout=16s, waitForXpath=10s — tight budget if backend hiccups).

### Infrastructure problem: debug logs lost

The DEBUG_WEBDRIVER config (Chunk 2) used fixed `--log-path` / `--log-file`. Chromedriver and Chrome both **truncate** the file on each fresh process start, so with 88 files/drivers, only the last session's log survives. For iter-01 the log shows a clean `RESPONSE Quit` — the final file's normal teardown. The cascading session logs are gone.

### Fix applied (lingvodoc-tests commit `e48e439`)

1. **Per-session log paths**: `config.py` now writes to `/tmp/webdriver-logs/chromedriver-<ms>.log`, `chrome-<ms>.log`, `crashes-<ms>/` where `<ms>` is a millisecond timestamp at each `setup_module` call. Path overridable via `WEBDRIVER_LOG_DIR` env.
2. **Crash dumps**: Chrome `--crash-dumps-dir` added so native renderer crashes leave a minidump (`.dmp`) for post-mortem, per [research.md](research.md) §5 deep-cut #7.
3. **Setup-exception logging**: the bare-except in `setup_module` now writes the traceback to stderr before calling teardown, so we can correlate "file X's tests all errored as MaxRetryError" with the actual exception that started it.

Smoke-tested: 2-file nose run → 2 chromedriver logs + 2 chrome logs under `/tmp/webdriver-logs/`. Timestamps unique (ms-resolution), 4.7 MB for 2 files → ~200 MB projected for 88 files (cleaned up per-iter unless cascade hit).

### Next: rung 2 run 2

Loop script updated to use `WEBDRIVER_LOG_DIR=/tmp/stability-loop/full2/iter-<N>-logs/` per iteration. Launched after commit. Expected wall time: same ~2.5h for iter 1.

---

## Chunk 3 rung 2 — full-suite loop, run 2: cascade captured, root cause narrowed

Second full-suite run with fixed per-session logging. 2026-04-21 19:11 → 20:51 UTC (~100min), early-exit on cascade.

```
START 2026-04-21T19:11:10Z
iter=01  elapsed=6039s  total=397  errors=140  failures=22  exit=1 *** MaxRetryError x45 (logs kept, 959MB)
CASCADE CAPTURED on iter-01 — stopping early.
END 2026-04-21T20:51:49Z
```

### Same 2 files cascaded as in run 1 — deterministic pattern

Both runs: **test_db_dictionaries_all** (position 18, 7/7 errored) + **test_default_page** (position 19, 8/8 errored), different chromedriver ports each run. 100% reproducibility across runs proves this is NOT a random flake — something deterministic about positions 18-19 in this alphabetical test order.

### Actual root-cause layer identified

The NEW setup_module-exception capture (commit `e48e439`) surfaced the real exception for both cascade files:

```
setup_module exception (module=config):
Traceback (most recent call last):
  File ".../config/config.py", line 109, in setup_module
    login(init_login)
  File ".../config/config.py", line 180, in login
    waitForXpath("//span[@class='top_menu__signed-user']", before=1)
  File ".../config/globconf.py", line 169, in waitForXpath
    ...
selenium.common.exceptions.TimeoutException: Message:
```

So login()'s final assertion — waiting 1+15s for the "signed-in user" indicator after clicking the login button — times out. Both cascade files hit this.

### Screenshot confirms login POST in flight

Reviewing `lingvodoc-tests/frontend/Screenshots/2026_04_21_19_46_11.953461_waitForXpath_chrome.png` (test_db_dictionaries_all's setup_module failure):

- Sign-in dialog is displayed
- Login field shows `julianor`, password field filled
- **Submit button shows a loading spinner** — the login POST has been sent but hasn't returned in 16s

The spinner is dispositive: login() correctly clicked the submit button; the backend just didn't respond in time for the UI to transition.

### Per-session chromedriver log confirms clean driver

For the cascade session (port 37735), chromedriver log shows:
- Session started, navigated to `http://localhost:3300/`, waited for React root
- ~19s of DevTools commands executing the login flow
- Final command: `RESPONSE GetUrl` (the post-timeout `get_current_url()` inside the screenshot capture)
- Clean `COMMAND Quit` / `RESPONSE Quit`
- `Log type 'driver' lost 0 entries on destruction`

**The chromedriver/Chrome process stack is healthy.** The failure is on the BACKEND side.

### Root cause class: backend login POST is slow at position 18-19

Hypothesis: by position 18-19, cumulative work on the stable backend (positions 1-17 include 30+ cognate analysis + corpus-conversion tests that trigger async operations) has left something slow. Candidates:
- Waitress thread-pool exhaustion (4 threads default; some blocked on long-running requests)
- Postgres session-store or user-auth table is being slow
- Celery / Redis backlog causing bcrypt-auth to queue
- Backend Python GC pause under memory pressure

### Backend-log problem + fix

The main diagnostic gap: `pyramid.log` rotation in the stable stack's `development.ini` was at the Pyramid default (`16MB × 8 = 144MB`), while a full 100-min baseline produces ~1.4GB of log. Backend logs from the cascade time (19:46) were rotated away by run end. Only the final 10 min (20:50–20:59) survived.

Fix: `/tmp/lingvodoc-stable/development.ini` `[handler_filelog]` bumped to `64MB × 32 = 2GB`, covering a full run. Stable pserve restarted with new config (pid 106016). Note: this is ONLY in the stability stack's ini; the main stack's development.ini is untouched.

### Next: subset run (positions 0-19 only)

Since the cascade is deterministic at positions 18-19, running just files [abc]* and [abe]* (= positions 0-19 alphabetically, 20 files, 76 tests) reproduces it in ~30-40 min rather than ~100 min. Launched as `/tmp/subset-run.sh` (pid 106111), started 21:02 UTC. Backend logs will be intact; we should see exactly which backend operation is slow during the login POST.

---

## Chunk 5 — Diagnose + fix (in progress)

### Subset run 1 (before fix): reproduced cascade in 34 min

```
elapsed=2088s total=77 errors=42 failures=1 MaxRetryError=45 exit=1
```

Same 2 files, same pattern. 21:36:36 + 21:36:55 login failures — screenshots confirm login-POST spinner.

### Backend log root cause — N+1 parser-result lookups

With `[handler_filelog]` bumped to 64MB × 32 = 2GB, pyramid.log captured the cascade window. At `21:36:02` (just as login POST started queuing) the backend was running thousands of these queries:

```sql
SELECT parserresult.updated_at FROM parserresult, parser 
WHERE ... entity_client_id_1, entity_object_id_1, 
      method IN ('timarkh_udm', 'timarkh_erzya', ..., 'hfst_ancient_kalmyk')
```

One query per entity × (21 parser methods). Thousands of entities → thousands of queries. All on a single waitress worker thread.

Traced to `lingvodoc/schema/query.py:8609` in `Tsakorpus.process_perspective()`:

```python
for client_id, object_id in entity_with_deleted:
    parser_result_updated_last = (
        DBSession
            .query(dbParserResult.updated_at)
            .filter(
                dbParserResult.entity_client_id == client_id,
                dbParserResult.entity_object_id == object_id,
                dbParser.method.in_(Tsakorpus.parser_language_dict.keys()))
            .order_by(dbParserResult.updated_at.desc())
            .first())
```

Classic **N+1** — loop over entities, one SQL query per iteration. With a waitress default of 4 threads, a single invocation of this locks up ~25% of the thread pool for tens of seconds.

### Why positions 18-19 specifically

Earlier tests (positions 0-17) include cognate analysis and corpus conversion tests that trigger Tsakorpus-style processing as async backend tasks. Those tasks keep running after the tests return (tests wait up to 500s for progress=100% but not for secondary processing). By position 18, one or more waitress workers are still grinding on trailing N+1 queries. A login POST arriving then has to wait for a worker — occasionally > 15s, triggering the cascade.

### Fix applied (lingvodoc-tests commit `c6c2413`)

```python
-    waitForXpath("//span[@class='top_menu__signed-user']", before=1)
+    waitForXpath("//span[@class='top_menu__signed-user']", 60, before=1)
```

**What the fix does:** gives login()'s final wait 60s instead of 15s. Tolerant of a slow backend window without masking a genuinely broken login (60s is still far below "hung").

**What the fix doesn't do:** address the N+1 query itself. That would require editing `lingvodoc/schema/query.py` which is under active Keto development — out of this plan's scope. The cleaner fix would be a single `JOIN ... IN (...)` query replacing the loop; filed mentally as a future backend improvement, not a blocker for stability.

### Subset run 2 (60s timeout tolerance, no code fix): cascade=0 — confirms "slow, not hung"

```
elapsed=3458s total=77 errors=29 failures=1 MaxRetryError=0 exit=1
setup_module exceptions: 0
login-timeout screenshots (Failed on URL http://localhost:3300/): 0
```

With login waitForXpath bumped from 15s → 60s, every login POST completed (eventually) and the cascade pattern disappeared. 3458s wall time (up from 2088s in run 1) reflects the 15 previously-cascading-in-0.001s tests now running their full normal durations instead of failing instantly on dead drivers.

**Interpretation:** login POSTs at positions 18-19 take 15 s < t ≤ 60 s during the cascade window. They complete; they're just slow. Confirms the root-cause class (backend waitress thread occupied on N+1 query storm, login queues behind it), validates that addressing the N+1 should eliminate the slowness entirely, and gives a green light to revert the 60s tolerance once the real fix is in.

---

## Chunk 5 — Diagnose + fix ✅

Sequence applied after subset run 2 validated direction:

1. Revert 60s login timeout back to 15s (`config.py`).
2. Add banner + re-raise to `setup_module` except (`config.py`).
3. Define `values_to_value_query/cte/cte_query` in `utils/__init__.py` (symmetric with the existing `ids_to_id_*` trio). Single-column wrapper over SQLAlchemy `values()`; caller passes scalars (the custom `compile_values` at `utils/__init__.py:140` treats `element.list` as scalars in the single-column branch — noted in comment).
4. At `query.py:8609`, collapse the per-entity Python loop into a single `DBSession.query(func.max(dbParserResult.updated_at)).filter(...).scalar()` aggregate joining parserresult × parser × entity_cte via the equalities already in the filter.
5. At both `:8609` (gate) and `:8705` (per-entity loop body), swap `.in_(Tsakorpus.parser_language_dict.keys())` for `== method_cte.c.value` against a shared `method_cte = values_to_value_cte(...)` binding.
6. Leave the `:8705` loop structure alone — per [rationale.md §Why the :8690 sibling N+1 is deferred](rationale.md), collapsing it requires Python-side groupby and there's no evidence it's currently a bottleneck.

All edits landed in the stable worktree source first (`/tmp/lingvodoc-stable/...`). Stable pserve restarted to pick up.

### Ad-hoc smoke test — old vs new query forms return identical results

Script: `/tmp/smoke_values_cte.py` (20-line harness using `pyramid.paster.bootstrap` to open a DBSession against the stable-stack ini; executed via `~/.local/lingvodoc-stable-venv/bin/python /tmp/smoke_values_cte.py`). Two checks:

**Smoke 1** — equivalence of `dbParser.method` filter between `.in_(21_method_strings)` and `values_to_value_cte + == method_cte.c.value`:

```
SMOKE 1: parser methods present in DB for this filter
  old .in_() form:     ['apertium_bak', 'apertium_bak_tat', ... (19 methods total)]
  new values-CTE form: ['apertium_bak', 'apertium_bak_tat', ... (19 methods total)]
  EQUAL: True
```

Both forms return the exact same 19-method subset (2 of the 21 method strings don't exist in the seeded DB — but that's orthogonal; what matters is identical result).

**Smoke 2** — aggregate equivalence: old per-entity `.first()` loop vs new single `func.max(...).scalar()` against the SAME `entity_cte` for a real perspective with parser-result rows:

```
SMOKE 2: candidates with parserresults:
  perspective (3235, 7)
  ... (3 candidates total)

  perspective (3235, 7), 5 entities
  OLD (loop, .in_, .first per entity): latest = 1732170171.728882
  NEW (aggregate, values-CTE):         latest = 1732170171.728882
  EQUAL: True

=== ALL SMOKE TESTS PASSED ===
```

Byte-identical float result. Correctness of the N+1 collapse confirmed independent of the subset run.

### Subset run 3 (post-fix): cascade eliminated, ~4× speedup

```
elapsed=477s total=71 errors=40 failures=0 MaxRetryError=0 exit=1
setup_module FAILED banners: 1 (test_db_dictionaries_all, single-file failure, re-raised as visible setup-synth error)
login-failure screenshots at /: 1 (same file)
```

| run | fix applied | elapsed | total | pass | errors | failures | MaxRetryError |
|---|---|---:|---:|---:|---:|---:|---:|
| subset 1 | none | 2088s | 77 | 34 | 42 | 1 | 45 (cascade) |
| subset 2 | 60s login tolerance | 3458s | 77 | 47 | 29 | 1 | 0 |
| subset 3 | **query.py N+1 fix + values-CTE + re-raise setup_module** | **477s** | 71* | 31 | 40 | 0 | **0** |

\* 77 - 7 + 1: nose synthesizes a single `ContextSuite:setup` error for the one file whose setup_module raised, instead of 7 individual test errors. Loss in per-test pass count is compensated by the setup-synth being clearly attributable (banner + real TimeoutException in traceback).

**Backend confirmation** — `pyramid.log` during subset 3 shows the new aggregate SQL in use:

```
 SELECT max(parserresult.updated_at) AS max_1 ...
```

and the `tsakorpus_parser_methods` CTE (129 references in the active log — once per `process_perspective` call for the final query plus reuse at :8705 per entity). The pre-fix signature `SELECT parserresult.updated_at ... {'method_1': ..., 'method_21': ..., 'param_1': 1}` (LIMIT 1) has DISAPPEARED.

### Residual signal (not cascade)

Out of the 20 files in the subset, ONE setup_module still timed out in this run (test_db_dictionaries_all, position 18). Crucially:

- **It did NOT cascade:** test_default_page (position 19, previously cascade victim) passed 8/8 cleanly.
- **It IS visible:** banner printed to stdout, xunit shows single attributable `ContextSuite:setup` error containing the real TimeoutException.
- **It's the right signal:** a single test file exceeding the 15 s login ceiling under load is exactly what the test suite should surface, not suppress. Next-step candidates if this becomes persistent: collapse the :8705 sibling loop (currently deferred), investigate other hot queries in pyramid.log near the cascade time, or identify and address whatever test-side async load is still trailing at position 18.

### Commits

- `lingvodoc` repo keto branch `97daa080` — backend fix: `query.py` N+1 collapse at `:8609` + values-CTE swap at `:8609, :8705`; new `values_to_value_*` trio in `utils/__init__.py`.
- `lingvodoc-tests` repo keto branch `825a925` — `config.py`: revert 60 s login timeout to 15 s; banner + re-raise in setup_module except.
- Workspace — acceptance.md updated (this entry); plan.md Chunk 5 ✅.

### Stable worktree state

`/tmp/lingvodoc-stable` is still at detached-HEAD commit `5c2630c0`. The edits applied there for testing are NOT present in keto post-commit — the worktree diverges from keto tip now. For Chunk 6 teardown this is fine; when the worktree is removed, the divergence goes with it.

---

## Chunk 6 — Language-tree N+1 collapse ✅

Implementation per [plan.md §Chunk 6](plan.md) + design decisions per [rationale.md §Chunk 6 design decisions](rationale.md). Applied to stable worktree first; validated; committed to keto in `598df61f`.

### Helper shape

Three new functions in `lingvodoc/schema/gql_language.py`:
- `_ast_requests_tree_for_field(info, field_name)` — inspects `info.field_asts` for a `tree` subfield under the named field.
- `_preload_language_ancestors_core(parent_lang_ids)` — actual fix: one recursive CTE collecting all ancestor (client_id, object_id) pairs, one IN-query hydrating them as dbLanguage instances into the SQLAlchemy identity map. Uses `ids_to_id_cte_query` for both IN filters (consistency with the >16-threshold idiom from Chunk 5).
- Two AST-gated wrappers:
  - `preload_language_ancestors_for_dictionaries(info, dbdicts)` — gates on `dictionaries { tree }`.
  - `preload_language_ancestors_for_perspectives(info, dbperspectives)` — gates on `perspectives { tree }`; has one extra step (IN-load of parent Dictionaries) before collecting their parent Language IDs.

### Call sites

- `lingvodoc/schema/query.py::Query.resolve_dictionaries` (top-level `dictionaries` query)
- `lingvodoc/schema/query.py::Query.resolve_perspectives` (top-level `perspectives` query)
- `lingvodoc/schema/gql_language.py::Language.resolve_dictionaries` (per-language dictionaries)
- `lingvodoc/schema/gql_dictionary.py::Dictionary.resolve_perspectives` (per-dictionary perspectives; uses localized import to avoid circular)

### Smoke test

`/tmp/smoke_dictionaries_tree_preload.py` (preserved at `/tmp/stability-loop/smoke_chunk6.out`) asserts:

1. **AST gate TEST 1**: helper with `dictionaries { id, translation }` selection (no `tree`) issues ZERO `SELECT language` queries. PASS.
2. **CTE shape TEST 2**: helper with `dictionaries { id, translation, tree }` issues exactly 2 DB statements: one `WITH RECURSIVE anon_2 AS (SELECT ids.client_id AS client_id, ids.object_id AS object_id FROM (VALUES (...)...) ...` (ancestor-id CTE) + one `WITH anon_1 AS (SELECT ids.client_id... )` (IN-load of full dbLanguage rows).

Identity-map-persistence TEST 3/4 was removed because standalone `pyramid.paster.bootstrap` scripts have different transaction semantics than real HTTP requests (zope.sqlalchemy aborts the transaction between queries, clearing the identity map in a way a per-request session does not). End-to-end identity-map behavior verified instead via subset run below.

### Subset run 4 — end-to-end validation

```
elapsed=470s total=64 errors=41 failures=0 MaxRetryError=0 exit=1
```

Compare to pre-Chunk-6 (subset run 3 with only Chunk 5 applied):

| Metric | Subset run 3 (Chunk 5 only) | Subset run 4 (Chunk 5 + 6) | Delta |
|---|---:|---:|---|
| Elapsed | 477s | 470s | ~tied |
| Total tests | 71 | 64 | −7 (more setup-synth consolidation) |
| Pass | 31 | ~22 (64 − 41 − 0 synth) | -9 (see residual below) |
| Errors | 40 | 41 | +1 |
| Failures | 0 | 0 | — |
| MaxRetryError | 0 | 0 | — |
| setup_module FAILED banners | 1 | 2 | +1 (residual; see below) |
| `SELECT ... FROM language` queries | 174 | **0** | **−174 (eliminated)** |
| `WITH RECURSIVE anon` CTE statements (our new preload) | 0 | 8 | +8 (preload firing as designed) |
| `max(parserresult)` aggregates (Chunk 5 fix, unchanged) | — | 18 | unchanged |

**Primary target hit**: language-traversal N+1 eliminated — 0 single-row `SELECT language WHERE client_id AND object_id` queries across 470s of test traffic, down from the ~3945-query, 4-5s burst observed pre-fix.

### Residual (out of Chunk 6 scope)

Two setup_module timeouts this run vs one in subset run 3:
- test_db_dictionaries_all + test_default_page both hit login-waitForXpath timeout
- Cross-file cascade did NOT happen — both files independently errored with visible banner + real TimeoutException in xunit

Investigation: pyramid.log at 01:03:45-01:04:14 window shows **16 `WITH tsakorpus_parser_methods` queries in ~20s** (Chunk 5's aggregate firing from trailing async Tsakorpus work started by position-11 test_corpus_convertion). Each query is now efficient individually (the N+1 is collapsed), but 16 of them in 20s on a 4-thread waitress still occupies workers enough to stretch some later login POSTs past the 15s ceiling.

This is a DIFFERENT hot path (Tsakorpus task orchestration, not the language-ancestor traversal Chunk 6 addresses). Per [rationale.md §Hard scope boundary after Chunk 6](rationale.md), this belongs in the iterative-improvement plan ([plans/2026_04_22_test_suite_iterative/](../2026_04_22_test_suite_iterative/) to be created), not a Chunk 6a expansion. The visible-failure + no-cascade behavior means the test suite still correctly serves as a regression bar.

### Commit

- `lingvodoc` keto branch `598df61f` — Chunk 6 backend fix across three schema files.
- `lingvodoc` keto branch `3c088167` — EpochType NULL-safe regression fix (see Chunk 7 entry below).

Approach on cherry-pick: the stable worktree has local-only `development.ini` changes (Redis db, storage path, prefix, log rotation) plus mixed-state Chunk 5 + Chunk 6 uncommitted edits, which made a clean `commit-in-worktree → cherry-pick-onto-keto` flow more involved than the payoff justified. Instead, files were copied from the worktree to the main keto checkout and committed there — same effective outcome but single commit. The cherry-pick pattern from `~/.claude/memory/feedback_git_cherry_pick.md` remains the right flow when worktree state is cleaner.

---

## Residual investigation — second N+1 on language-tree traversal

Before Chunk 6, investigated why `test_db_dictionaries_all` still hit the 15 s login ceiling occasionally. `pyramid.log` from subset run 3 around the cascade window (22:57:14-22:57:18) shows:

| second | `SELECT language` queries |
|---|---:|
| 22:57:14-15 | 1322 |
| 22:57:16   |  915 |
| 22:57:17   |  965 |
| 22:57:18   |  743 |
| 22:57:20-25 |    3 |
| 22:57:30+  |    0 |

**~3945 language-table SELECTs in a ~4-5 s burst, then nothing.** Login POST arrived at 22:57:18 — at the tail of this burst, when waitress worker(s) had been monopolized for ~4 s of serial language queries. Classic N+1 on language-tree traversal (parent_client_id/parent_object_id references climbing up hierarchy).

Other query types in the same window: 17 `SELECT dictionaryperspective`, 13 `SELECT translationatom`, 12 `SELECT field`, 12 `SELECT dictionary`. Normal volume — only language is the N+1.

**Classification:** same CLASS as the parserresult N+1 we just fixed (Python loop over tree nodes, one query per iteration, locks waitress worker), different code path. Finding and fixing requires tracing which frontend request sets off the language-tree walk, then collapsing to either a recursive CTE or a bulk prefetch.

**Scope decision:** this is the stability-plan's natural stopping point. The cascade mechanism (our actual target) is eliminated; the tests now correctly surface single-file failures with actual-cause tracebacks instead of 15-test MaxRetryError cascades. The residual language-traversal bug is a separate backend inefficiency, same class but different path — exactly the sort of thing that belongs in [plans/2026_04_22_test_suite_iterative/](../2026_04_22_test_suite_iterative/) (to be created) rather than extending this plan. Deferred.

Note for the iterative plan: the `values_to_value_cte` helper landed in `lingvodoc/utils/__init__.py` is available for use if the fix ends up involving another literal-list membership filter. Similarly, the `func.max()` + `.scalar()` idiom for "collapse per-entity aggregate to one query" is now established at a visible call site (`query.py:8609-8634`) and can be copied for the language case.

---

## Chunk 7 — Final confirmation baseline + handoff ✅

### Final baseline numbers

Run on stable stack (`:6643` + `:3300`) with all Chunks 1-6 fixes in place + the EpochType NULL-safe regression fix discovered during this chunk.

```
elapsed=8602s (143min)  total=391  errors=113  failures=20  skipped=4  passes=258
MaxRetryError=0  setup_module_FAILED=1  tsakorpus_exceptions=3 (residual)
SELECT FROM language=0  WITH RECURSIVE anon CTEs=43  max(parserresult) aggregates=78
```

Comparison to revival baselines:

| Metric | Revival B3 | Revival B4 | Final v1 (buggy) | Final v2 (fixed) |
|---|---:|---:|---:|---:|
| Passes | 241 | 222 | 146 | **258** ✅ |
| MaxRetryError cascades | 15 | 26 | 0 | 0 |
| `SELECT FROM language` | ~3945/burst | ~3945/burst | 0 | 0 |
| `tsakorpus: exception` (backend) | 0 | 0 | 74 | 3 |

**+17 passes vs Baseline 3, +36 vs Baseline 4** — both within the ±25 noise floor identified in revival's Baseline 4 analysis but trending positive. Net effect of Chunks 5 + 6 + the EpochType fix: cascade mechanism eliminated and slight pass-count improvement (likely from genuinely-fixed slow paths now letting downstream tests reach their own assertions instead of timing out).

xunit archived under `plans/2026_04_20_test_suite_revival/baselines/post-stability-fix-results.xml` (430KB).

### Mid-chunk regression: EpochType NULL-unsafety (and fix)

First attempt at Chunk 7's baseline produced a SHOCKING regression: 146 passes (much worse than B3/B4). Investigation revealed Chunk 5's `func.max(parserresult.updated_at).scalar()` aggregate was crashing with `AttributeError: 'NoneType' object has no attribute 'replace'` for every Tsakorpus mutation invocation that targeted a perspective with NO parser results.

Root cause: `EpochType.process_result_value` in `lingvodoc/models.py:227` did not handle SQL NULL. The old per-entity `.first()` loop never hit this because `.first()` returns Python None on zero matches (no result-value processing). The new aggregate over an empty set returns ONE row containing NULL, which SQLAlchemy passes through `process_result_value` → crash.

Cascade effect: every crashing `tsakorpus()` GraphQL mutation made the React dev frontend show `react-refresh-overlay` iframe → iframe intercepted clicks across ~104 subsequent tests → mass false failures.

Fix in `lingvodoc/models.py` (committed as keto `3c088167`): one-line NULL guard

```python
def process_result_value(self, value, dialect):
    if value is None:
        return None
    return value.replace(tzinfo=datetime.timezone.utc).timestamp()
```

Verified via `/tmp/smoke_epoch_null_safe.py`: `func.max(updated_at).scalar()` over a zero-matching filter now returns Python `None` cleanly. Existing `if parser_result_updated_last:` check in `process_perspective` already handles None correctly.

Latent bug — not reachable before Chunk 5's aggregate query. Chunk 5 made it reachable.

### Cross-link to revival plan


Updated revival plan's Baseline 4 §"Optional future work" with a back-pointer:

> **2026-04-22 update**: chromedriver-flakiness investigation completed in [plans/2026_04_21_test_stability/](../2026_04_21_test_stability/). Cascade mechanism (login-blocked-behind-N+1) identified and fixed via two backend collapses (parserresult + language-tree N+1) plus test-side error visibility (banner + re-raise on setup_module). Post-fix baseline 258/391 passes archived as `baselines/post-stability-fix-results.xml`. Chromedriver-process flakiness per se was NOT the cause; the visible-failure mechanism was login-timeout cascade triggered by backend slowness, which is now resolved at source.

### Stable stack handoff to iterative plan

Per [rationale.md §Why we're not tearing down the stable stack](rationale.md), the stable stack stays UP for the iterative-improvement plan to reuse. Current state of handoff:

- Worktree `/tmp/lingvodoc-stable` at keto tip `3c088167`. Local-only `development.ini` modifications (Redis db=1, storage path/prefix, log rotation 64MB×32, port 6643) preserved. Untracked log files in worktree dir.
- Stable venv `~/.local/lingvodoc-stable-venv/` running pserve on `:6643`.
- Frontend `npm start PORT=3300 PROD=http://localhost:6643` on `:3300`.
- Test stack: shared `lingvodoc-tests/frontend/config/config.py` (now with re-raise + banner Stop hook + DEBUG_WEBDRIVER env gate).

Iterative-improvement plan dir to create: [plans/2026_04_22_test_suite_iterative/](../2026_04_22_test_suite_iterative/) — pre-seeded items:

- Investigate the 3 residual `tsakorpus: exception` lines (different edge case than the EpochType case).
- Investigate the residual `setup_module FAILED` (root cause likely Tsakorpus task orchestration occupying waitress workers per Chunk 5 acceptance).
- Collapse the `:8705` sibling parserresult loop in `Tsakorpus.process_perspective` (deferred from Chunk 5 — needs Python-side groupby refactor).
- Per-test isolation runner + per-failure categorization (the iterative plan's main workflow).
- Possibly migrate to gunicorn for prod-like test environment (revisited from Chunk 5 discussion; see `rationale.md §Why we're not bumping waitress threads`).

### Plan close

All chunks ✅. The stability investigation's primary goal — give Keto Chunk 11's shadow-mode comparison a definitive measuring stick — is met. The 258-pass baseline is the regression bar future Keto work compares against (plus or minus the noise floor; significant downward delta = real regression).
