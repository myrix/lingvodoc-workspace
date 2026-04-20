# Lingvodoc test-suite revival

**Concise, actionable plan. For tradeoffs and decision rationale, see [rationale.md](rationale.md). Verification records as chunks are exercised: [acceptance.md](acceptance.md).**

**Chunk status convention** (three states):

- `(draft)` suffix → chunk is under discussion; design may still change.
- no marker → finalized in plan, not yet executed AND verified.
- `✅` suffix → executed AND its acceptance bar exercised; verification recorded in acceptance.md.

## Context

The lingvodoc test suite (`lingvodoc-tests/`, repo added in workspace commit `8ca6f9f`) was last exercised in CI in September 2025 via Jenkins. It runs Selenium-driven browser tests (88 tests in `frontend/tests/`) plus a single backend webtest test (`backend/tests/test_curl.py`). Running it from inside the dev container, against the host-style dev backend (`pserve` + `npm start`, per [reference/dev_mode_host.md](../../reference/dev_mode_host.md)), is a feasible alternative to the Jenkins docker-compose setup — and the path we'll take.

Goal of this plan: get the suite **runnable end-to-end** in the container, with one green test as the smoke proof and a documented baseline of pass/fail/skip across all 88 tests. We're not aiming for everything green — we're aiming for an **honest snapshot** that future work (especially Keto migration shadow mode in [plans/2026_04_14_keto_permissions/plan.md](../2026_04_14_keto_permissions/plan.md) Chunk 11) can use as a relative measure.

## Scope

- **In:** Backend dev venv setup, test venv setup, browser + chromedriver install, nose1 / Python 3.10 compatibility, first-green-test smoke, baseline full-suite run, documentation of how to invoke.
- **Out:** Fixing actual test failures (separate work). Porting nose1 to nose2/pytest (separate work; only do if nose1 proves intractable). Re-creating the Jenkins docker-compose setup. Production deployment.

## Connection to the Keto migration plan

Chunk 1 (backend dev venv) is **also** a prerequisite for Keto Chunk 7's runtime acceptance bar. Lives here rather than in the Keto plan because both streams need it; whichever stream gets to Chunk 1 first unblocks the other. Once Chunk 6 here is done, the Keto plan's Chunk 11 (shadow mode) can use the baseline from this plan's `acceptance.md` as its acceptance bar ("no new failures vs. baseline").

---

## Chunk 1: Backend dev venv (init.d recipe) ✅

**File:** `.devcontainer/40-lingvodoc-venv.sh` — new init.d recipe, installed via Dockerfile `COPY` per Phase-C convention.

**Approach:** Persistent venv at `~/.local/lingvodoc-venv/` (user's home, on the existing `~/.local/` named volume so it survives container restart and is editable from in-container without the docker rebuild loop). The recipe is **idempotent** with hash-based dep-change detection:

1. Ensure Python 3.10 is installed (Dockerfile-side; deadsnakes PPA on Ubuntu 24.04).
2. If `~/.local/lingvodoc-venv/` doesn't exist → create it.
3. Hash the concatenation of `server-requirements-1.txt` + `server-requirements-final.txt` and compare against `~/.local/lingvodoc-venv/.requirements_hash`.
4. If hash differs (or first run): `pip install -r server-requirements-1.txt` then `pip install -r server-requirements-final.txt` then `python setup.py develop`. Update the hash file.
5. (Acceptance bar lives in `99-lingvodoc.sh` modification — see below — to keep this recipe focused on the venv itself.)

**Dockerfile additions:**

```dockerfile
# Python 3.10 (lingvodoc backend pin — see reference/dev_mode_host.md).
RUN add-apt-repository -y ppa:deadsnakes/ppa && apt-get update && apt-get install -y --no-install-recommends \
    python3.10 python3.10-venv python3.10-dev \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

COPY 40-lingvodoc-venv.sh /usr/local/bin/init.d/40-lingvodoc-venv.sh
RUN chmod +x /usr/local/bin/init.d/40-lingvodoc-venv.sh
```

**Modification to `init-lingvodoc.sh` (= `99-lingvodoc.sh` after image build):** after the existing seed step, add `alembic upgrade head` using the venv:

```bash
if [ -f "$SENTINEL" ] || (xzcat "$latest" | psql -U postgres lingvodoc); then
    sudo touch "$SENTINEL"
    cd /home/myrix/claude-code/lingvodoc/workspace/lingvodoc
    /home/myrix/.local/lingvodoc-venv/bin/alembic upgrade head
fi
```

(Exact shape adjusted to match existing flow — this is the schematic.)

### Acceptance

- After fresh container start: `~/.local/lingvodoc-venv/bin/python -V` reports Python 3.10.
- `~/.local/lingvodoc-venv/bin/python -c "import lingvodoc"` succeeds (setup.py develop worked).
- `~/.local/lingvodoc-venv/bin/alembic upgrade head` from `lingvodoc/` exits 0 (schema in sync).
- `cd lingvodoc && ~/.local/lingvodoc-venv/bin/pserve development.ini` brings up the backend; `curl localhost:6543` returns sane response (empty page or some default route).
- Re-running `40-lingvodoc-venv.sh` is a fast no-op when requirements are unchanged (hash match short-circuits).

---

## Chunk 2: Test venv ✅

**File:** Separate venv at `~/.local/lingvodoc-tests-venv/`.

**Why separate from backend venv:** the test suite's `requirements.txt` pins different versions (matplotlib unpinned, nose==1.3.7, opencv, PyAutoGUI, etc.) that may collide with backend pins. Cleaner to keep them distinct; trivial cost (a few hundred MB extra in the volume).

**Setup:** manual one-time, OR a sibling `41-lingvodoc-tests-venv.sh` recipe modeled after Chunk 1's recipe. Lean: **manual one-time** for now — test venv changes infrequently, and an automated recipe adds complexity (extra hash file, extra setup-step runtime). Convert to recipe if it becomes painful.

```bash
python3.10 -m venv ~/.local/lingvodoc-tests-venv
source ~/.local/lingvodoc-tests-venv/bin/activate
pip install -r ~/claude-code/lingvodoc/workspace/lingvodoc-tests/frontend/requirements.txt

# Install the nose1 / Python 3.10 compatibility shim (Chunk 4) — without
# this, `nosetests --collect-only` crashes on collections.Callable.
cp ~/claude-code/lingvodoc/workspace/.devcontainer/test-venv-compat/nose_compat{.pth,_shim.py} \
   ~/.local/lingvodoc-tests-venv/lib/python3.10/site-packages/
```

### Acceptance

- `~/.local/lingvodoc-tests-venv/bin/python -c "import selenium, nose, cv2"` succeeds.
- `~/.local/lingvodoc-tests-venv/bin/nosetests --version` reports `1.3.7`.

---

## Chunk 3: Browser + chromedriver in container ✅

**Choice:** Chrome (matches Jenkins setup; broader webdriver tooling than Firefox). Install in Dockerfile.

**Approach:**

```dockerfile
RUN curl -fsSLo /tmp/chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb \
    && apt-get update && apt-get install -y /tmp/chrome.deb \
    && rm /tmp/chrome.deb \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# Chromedriver matching Chrome's major version. Use Chrome for Testing endpoint
# which serves matched chromedriver for any installed Chrome.
RUN CHROME_VERSION=$(google-chrome --version | grep -oP '\d+\.\d+\.\d+\.\d+') \
    && curl -fsSLo /tmp/chromedriver.zip "https://storage.googleapis.com/chrome-for-testing-public/${CHROME_VERSION}/linux64/chromedriver-linux64.zip" \
    && unzip /tmp/chromedriver.zip -d /tmp/ \
    && mv /tmp/chromedriver-linux64/chromedriver /usr/local/bin/ \
    && chmod +x /usr/local/bin/chromedriver \
    && rm -rf /tmp/chromedriver.zip /tmp/chromedriver-linux64
```

**Display:** rely on existing X11 forwarding (host's `xhost +local:` + `DISPLAY` env, set up in `terminal-start.sh`) for visual debugging. Headless mode (`--headless=new`) for unattended runs / baseline. Both should work — choose per invocation via Selenium options.

### Acceptance

- `google-chrome --version` and `chromedriver --version` both report compatible versions (matching major).
- A trivial Selenium "open about:blank, get title" smoke from the test venv succeeds in headless mode.
- The same smoke succeeds with `DISPLAY` set (X11 forwarded), with a visible browser window briefly appearing on the host.

---

## Chunk 4: nose1 / Python 3.10 compatibility ✅

**Known issues** (researched; not yet hands-on with this suite):

- nose 1.3.7 is unmaintained and has known import-time crashes on Python 3.10 due to `importlib` / `imp` deprecations and `inspect.getargspec` removal in 3.11+. Python 3.10 is borderline; expected fixes are small monkey-patches in `globconf.py` or per-test imports.
- The existing suite's `globconf.py` already imports nose pieces (`from nose.tools import *`, `from nose import SkipTest`). If those import OK, most issues will be in test-discovery time, not test-execution time.

**Approach:** try to run before fixing. Fixes are ad-hoc in nature; can't enumerate them upfront.

### Acceptance

- `~/.local/lingvodoc-tests-venv/bin/nosetests --collect-only lingvodoc-tests/frontend/tests/` lists discovered tests without crashing.
- Any necessary patches are documented in this plan (or in `acceptance.md` with the exact command + diff applied).

---

## Chunk 5: First green test (draft)

**Goal:** prove the pipeline end-to-end with one named test passing against the local dev backend + frontend.

**Setup prerequisites** (one-time — captured here since the plan was vague):

1. **Node 14 via nvm.** Ubuntu 24.04 ships Node 18+; the frontend needs Node 14 (per `reference/dev_mode_host.md`). Install nvm by fetching the upstream installer from GitHub (trust: `nvm-sh/nvm` is the canonical repo):
   ```bash
   curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.2/install.sh | bash
   # new shell, or:
   export NVM_DIR="$HOME/.nvm" && . "$NVM_DIR/nvm.sh"
   nvm install 14
   nvm use 14
   ```
   nvm + Node 14 live in `~/.nvm/` which is on the `lingvodoc-home-local` named volume, so they persist across rebuilds once installed.

2. **Frontend deps**: `cd lingvodoc-react && npm install` (once).

3. **Test passwords** applied once per fresh DB seed: SQL snippet from [reference/dev_mode_host.md](../../reference/dev_mode_host.md) (matches what the suite's `frontend/config/config.py` expects).

**Runtime setup** (every test run):

- Backend: `~/.local/lingvodoc-venv/bin/pserve development.ini` (in `lingvodoc/`).
- Frontend: `nvm use 14 && PROD=http://localhost:6543 npm start` (in `lingvodoc-react/`) — serves on `:3200`.
- Test invocation (adopting Jenkins-style flags from the prior production config):
   ```bash
   cd lingvodoc-tests/frontend
   PORTAL_SERVER_URL=http://localhost:3200 SELENIUM_BROWSER=chrome \
     ~/.local/lingvodoc-tests-venv/bin/nosetests \
     --nocapture --nologcapture \
     tests/test_default_page.py
   ```

**Test choice:** `test_default_page.py` (small, sanity-checks home page loads). If that's brittle for any reason, pick another short file from the `--collect-only` output.

**On `nosetests` vs `nosetests3`:** Jenkins used `nosetests3` for explicitness when system-wide Python 2 + 3 nose installs could both be present. In our pip-venv setup there's no ambiguity — `<venv>/bin/nosetests` is the only nose, bound to the venv's Python 3.10 (shebang: `#!.../python3.10`).

### Acceptance

- One named test goes green end-to-end. Report which test and the command that ran it.
- Documented in `acceptance.md` with the exact invocation, captured nose output ending in `OK`.

---

## Chunk 6: Baseline full-suite run (draft)

**Goal:** honest pass/fail/skip snapshot of the full suite as it stands today (April 2026, 7 months stale from last Sept 2025 run). Not aiming for everything green.

**Invocation:**

```bash
cd lingvodoc-tests/frontend
PORTAL_SERVER_URL=http://localhost:3200 SELENIUM_BROWSER=chrome \
  ~/.local/lingvodoc-tests-venv/bin/nosetests \
  --with-xunit --xunit-file=results.xml tests/
```

**Capture:**

- `results.xml` — JUnit-style XML, list of tests with pass/fail/skip + per-test errors.
- Wall-clock duration (the Jenkins suite was substantial — likely 30+ min for a full headless run on a single machine).
- Summary numbers (X passed / Y failed / Z skipped) committed to `acceptance.md`.

### Acceptance

- `results.xml` produced. Numbers documented in `acceptance.md` with date of run, container state (commit hashes for backend, frontend, test repo), and brief categorization of failure kinds (test bug, dependency drift, real backend regression — best-effort, no deep dive).
- Documented invocation that reproduces the run is committed to this plan's `acceptance.md`.

---

## Files added by this plan

In the **workspace repo:**
- `.devcontainer/40-lingvodoc-venv.sh` — backend venv init.d recipe (Chunk 1)
- `plans/2026_04_20_test_suite_revival/{plan.md, rationale.md, acceptance.md}` — this plan

## Files modified by this plan

In the **workspace repo:**
- `.devcontainer/Dockerfile` — Python 3.10, Chrome, chromedriver, COPY of 40-lingvodoc-venv.sh
- `.devcontainer/init-lingvodoc.sh` — append `alembic upgrade head` after seeding (Chunk 1)

In the **lingvodoc-tests repo:**
- Possibly small per-test patches for nose1 / Python 3.10 compatibility (Chunk 4) — minimal, documented case-by-case
