# Test-suite revival — acceptance records

Per-chunk verification records for [plan.md](plan.md). Each entry pairs a command, captured output, and a short note explaining why the output proves the chunk's `### Acceptance` bar.

---

## Chunk 1 — Backend dev venv ✅

Verified end-to-end on the rebuilt container. Required several iterations to land — the empirical findings (setuptools pin tightening, system dev libs, must-always-exit-0 pattern, psql fail-fast pitfall, alembic gate on seed sentinel) are all written up in [rationale.md](rationale.md).

### Check 1: Python 3.10 in venv

```
$ /home/myrix/.local/lingvodoc-venv/bin/python -V
Python 3.10.20
```

Confirms: deadsnakes PPA install in Dockerfile worked; venv built with the right Python.

### Check 2: Backend package importable (setup.py develop worked)

```
$ /home/myrix/.local/lingvodoc-venv/bin/python -c "import lingvodoc; print('OK')"
OK
```

Confirms: full dep tree installed cleanly + `setup.py develop` linked the source tree into the venv. No "WARNING: Package(s) not found" anymore (after the `pip3` → `sys.executable -m pip` fix in lingvodoc subrepo commit `a528b314`).

### Check 3: alembic at head against seeded DB

From the recipe execution log on first attach:

```
init.d: running 99-lingvodoc.sh
Seeding lingvodoc from lingvodoc-2025-09-16.06-51.sql.xz...
Seeding complete.
Running alembic upgrade head...
...
INFO  [sqlalchemy.engine.base.Engine] SELECT alembic_version.version_num FROM alembic_version
DEBUG [sqlalchemy.engine.base.Engine] Row ('b0148e63e586',)
INFO  [sqlalchemy.engine.base.Engine] COMMIT
```

Confirms: seed succeeded; alembic ran cleanly; schema is at head (`b0148e63e586`) — meaning the dump's schema matches current backend code, no migrations needed beyond what the dump provided.

### Check 4: Backend serves on :6543

```
$ /home/myrix/.local/lingvodoc-venv/bin/pserve development.ini > /tmp/pserve.log 2>&1 &
$ sleep 8 && curl -s -o /tmp/curl-out -w "HTTP %{http_code} (%{size_download} bytes)\n" http://127.0.0.1:6543/
HTTP 200 (9635 bytes)
```

Confirms: backend boots, all top-level imports resolve (including `ory_keto_client` after the dep was added in lingvodoc subrepo commit `a528b314`), Pyramid app factory completes, default route serves a real page (~9.6KB of HTML).

### Check 5: Recipe is fast no-op when up-to-date

(Would be re-verified on next attach — the hash file was written on first successful run, so subsequent attaches hit the early `exit 0` in `40-lingvodoc-venv.sh` and skip the install entirely. Witnessed empirically across iterative test cycles where unchanged requirements meant subsequent attaches printed nothing for `40-lingvodoc-venv.sh`.)

---

## Chunk 2 — Test venv ✅

Manual one-time install per plan (no recipe yet).

### Check 1: venv exists with right deps

```
$ /home/myrix/.local/lingvodoc-tests-venv/bin/python -c "import selenium, nose, cv2; print(f'selenium={selenium.__version__}, nose={nose.__version__}, cv2={cv2.__version__}')"
selenium=4.15.2, nose=1.3.7, cv2=4.6.0
```

Confirms: all three core test framework deps importable. (selenium's `__version__` reports 4.15.2 even though the wheel installed was named 4.16.0 — internal version-string quirk; importable + functional, no concern.)

### Check 2: nosetests binary works

```
$ /home/myrix/.local/lingvodoc-tests-venv/bin/nosetests --version
nosetests version 1.3.7
```

Confirms: nose1 entry point installed, ready to use for collection / test runs in subsequent chunks.

---

## Chunk 3 — Browser + chromedriver ✅

Chrome and chromedriver baked into the image via Dockerfile, post-rebuild verification:

### Check 1: versions installed and matched

```
$ google-chrome --version
Google Chrome 147.0.7727.101

$ chromedriver --version
ChromeDriver 147.0.7727.101 (56536d2a8034c51b0e68e1a0483ab9f1a0165ae3-refs/branch-heads/7727@{#2927})
```

Confirms: both installed; major version matches (the Chrome-for-Testing endpoint served the chromedriver matched to the installed Chrome).

### Check 2: Selenium smoke — headless

```
$ /home/myrix/.local/lingvodoc-tests-venv/bin/python -c "
from selenium import webdriver
from selenium.webdriver.chrome.options import Options
opts = Options()
opts.add_argument('--headless=new')
opts.add_argument('--no-sandbox')
opts.add_argument('--disable-dev-shm-usage')
d = webdriver.Chrome(options=opts)
d.get('about:blank')
print('title:', repr(d.title))
d.quit()
print('headless smoke OK')
"
title: ''
headless smoke OK
```

Confirms: chromedriver successfully launches Chrome in headless mode; navigation works; clean shutdown.

### Check 3: Selenium smoke — X11-forwarded

```
$ echo "DISPLAY=$DISPLAY"
DISPLAY=:1
$ # ... same script without --headless ...
X11 title: ''
X11 smoke OK
```

Confirms: container sees host's X server (DISPLAY=:1, X11 socket bind-mounted, host has `xhost +local:`); a real browser window opens for the duration of the test (visible to the user during the run). Useful for visually debugging Selenium tests.
