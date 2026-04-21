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
