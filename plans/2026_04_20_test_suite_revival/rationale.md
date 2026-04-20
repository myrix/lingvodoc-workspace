# Test-suite revival — rationale

Decision narratives that didn't fit in [plan.md](plan.md). Plan.md is the execution reference; this is the "why" reference.

## Why revive (path 1) instead of defer (path 2)

When the test suite was added (`8ca6f9f`), there were two paths:

1. **Revive now:** invest in getting the suite runnable, baseline its current pass/fail picture, use it as the acceptance bar for later Keto chunks (especially Chunk 11 shadow mode).
2. **Defer:** log the suite's existence, leave it dormant until needed.

Path 1 chosen because:

- The suite is a **real asset**, not just legacy noise. 88 Selenium tests covering login, dashboards, dictionary/perspective/cognate flows. Even if half don't pass today, the relative measure ("don't add new failures") is far stronger than ad-hoc shell-snippet smoke checks for catching behavioral drift in the Keto migration's grant-write refactor (Chunk 8) and shadow mode (Chunk 11).
- The investment **pays off broadly**, not just for Keto. Anyone touching this codebase later benefits from a working test suite.
- The setup naturally exercises the **dev backend venv** that Keto Chunk 7 needs anyway. Most of the work is shared.
- Deferral has compounding cost: every month the suite stays dormant, more drift accumulates (deps go stale, backend changes break implicit test assumptions).

Path 1 is more upfront work but lower total cost.

## Why backend venv chunk lives here, not in the Keto plan

Both streams need a working backend dev venv:

- Keto Chunk 7's runtime acceptance can't be exercised without `~/.local/lingvodoc-venv/bin/python -c "import keto_client; ..."`.
- Test suite needs the backend running as the system-under-test.

Either plan could "own" the venv chunk. Chose this plan because:

- Setting it up is closer in spirit to "infra revival" than to "permission system migration."
- This plan starts fresh; adding a chunk to the existing Keto plan would clutter a near-finalized doc.
- Cross-referencing back is cheap: Keto plan's Chunk 7 acceptance can name "see plans/2026_04_20_test_suite_revival/ Chunk 1."

## Why init.d recipe (vs Dockerfile vs manual)

Three options were on the table for backend venv setup:

| Option | Pros | Cons |
|---|---|---|
| **Manual one-time** | Fastest first setup; no recipe complexity | Doesn't survive container rebuild; new contributors need to know the steps |
| **Dockerfile layer** | Fully baked; no per-attach time | Every requirements.txt change forces image rebuild; venv lives in image rather than on the volume (lost on rebuild anyway) |
| **init.d recipe** | Persistent on `~/.local/` volume; survives rebuild; auto-handles dep changes via hash check | Adds 5–10 min to first attach (one-time penalty); recipe complexity |

Picked **init.d recipe** because:

- The `~/.local/` named volume already exists; using it for the venv is natural.
- Hash-based skip-if-unchanged means subsequent attaches are no-op fast.
- Requirements.txt edits don't force image rebuild — saves a lot of dev time over the long haul.
- Consistent with how Keto and other services are set up in the existing recipe pattern.
- The "5–10 min first-attach penalty" is one-time per volume, not per session.

## Why separate test venv

Test suite's `requirements.txt` pins:

- `nose==1.3.7` (specific old version; backend doesn't depend on nose)
- `selenium==4.16.0` (specific version; not in backend deps)
- `opencv_python==4.6.0.66`, `Pillow==9.2.0`, `numpy==1.23.2` (test-side overrides; backend may pin different versions)
- `PyAutoGUI==0.9.53`, `python-xlib==0.33` (screen recorder — not relevant to backend at all)

Combining into one venv risks hard-to-debug version collisions: `pip install` would resolve to a single version per package, masking which side actually depends on what.

Cost of separate venvs: extra ~300–500 MB on the `~/.local/` volume. Worth it for the isolation.

## Why test venv is manual (no recipe), at least for now

The test venv changes infrequently — its requirements.txt is small and stable (per the test repo's git log, deps were last touched in the 2024 timeframe). The complexity-to-value ratio for an automated recipe doesn't pay off yet:

- Need a separate hash file
- Need separate "is this venv current" check
- Need to handle the "test repo not present" case gracefully (someone might use the container without lingvodoc-tests/)

If repeated manual setup proves painful, easy to convert to a `41-lingvodoc-tests-venv.sh` recipe later. Worth deferring until that pain manifests.

## Why Chrome (not Firefox)

- Jenkins setup used Chrome (`results_chrome.xml`, `pkill chromedriver` in prebuild). Following the existing convention reduces the chance of test bugs that depend on browser quirks.
- Chrome for Testing endpoint serves matched chromedriver for any installed Chrome version — simplifies the install + version-matching logic.
- Selenium's Chrome support is at least as mature as Firefox.
- Headless mode (`--headless=new`) works well; X11 forwarding for visual debugging works too.

## Why nose1 (not port to pytest)

Considered: bulk-port the suite from nose1 to pytest. Rejected for now because:

- **Scope creep.** Goal of this plan is "get it runnable" — porting test framework is a separate, larger effort.
- **Test code unchanged.** The tests use `from nose.tools import *` (which gives `assert_equal`, `assert_in`, etc.) — porting requires touching every test.
- **Reversibility.** If nose1 turns out to be intractable on Python 3.10, then port. But try the cheap path first.
- **Compatibility risk.** The screen recorder, custom helpers in `globconf.py`, and possibly per-test setUp/tearDown hooks may have nose-specific assumptions.

If nose1 quirks become a recurring time sink, port to nose2 (drop-in compatible for most things) before pytest.

## Version pins and system deps for the backend venv

Discovered empirically while making `40-lingvodoc-venv.sh` work on a fresh Python 3.10 venv. The lingvodoc backend's pinned dependencies are mostly from the 2018–2020 era and have hard incompatibilities with modern setuptools / Python — but install cleanly under the right setuptools era + a specific set of system dev libs.

Reference point: the user's working host venv has `pip 23.0.1` + `setuptools 45.3.0` and a complete install of all backend deps. We're matching that.

### Pin: `setuptools<46`

Two old packages depend on setuptools features that were removed in well-known cleanup releases:

| Package | Failure on modern setuptools | Required setuptools |
|---|---|---|
| `zope.interface==4.3.2` | `ImportError: cannot import name 'Feature' from 'setuptools'` — `Feature` was removed in setuptools 46 (March 2020) | `<46` |
| `anyjson==0.3.3` | `error in anyjson setup command: use_2to3 is invalid.` — `use_2to3` was removed in setuptools 58 (September 2021) | `<58` |

The intersection is `<46`. Pinning at that bound resolves to setuptools 45.x (matches host venv 45.3.0). Both packages then install cleanly.

Note on `anyjson`: it's not actually imported anywhere in the backend code (transitive dep only — pulled in by old amqp/kombu/celery versions). Could be removed from `server-requirements-1.txt` as a separate cleanup, but doing so risks subtle resolution differences. Leaving it in and supporting it via the setuptools pin is lower risk for a revival pass.

### Pin: `pip>=23,<24`

User's working venv runs `pip 23.0.1`. We pin a range rather than the exact patch because behavior across pip 23.x is consistent for our purposes; locking to a single patch is brittle without value. Avoiding pip 24+ keeps the same build-isolation behavior. Could be revisited if newer pip becomes the only available option.

### System dev libraries (Dockerfile)

These get apt-installed in the image so source builds for old packages succeed:

| Package | Why it's needed |
|---|---|
| `build-essential` | gcc / g++ / make for any C extension build |
| `pkg-config` | matplotlib (and others) detect system libs via pkg-config; without it, matplotlib's setup.py reaches an obsolete `platform.linux_distribution()` call and crashes |
| `libfreetype-dev`, `libpng-dev` | matplotlib 2.2.5 build deps |
| `libxml2-dev`, `libxslt1-dev` | lxml build deps |
| `libffi-dev`, `libssl-dev` | cryptography / cffi build deps |
| `libpq-dev` | psycopg2 build deps (in case wheel isn't available) |

The matplotlib failure is the loudest warning sign that one of these is missing — it manifests as a Python AttributeError, but the root cause is missing `libpng-dev` / `libfreetype-dev` causing matplotlib's setup.py to enter its missing-deps help-message path, which then crashes on the obsolete `platform.linux_distribution()` call.

### Recipe must always exit 0

`init-services.sh` (in the base image) runs all `init.d/*.sh` scripts under `set -e`. Any non-zero exit aborts the whole init chain, which then propagates through `terminal-start.sh`'s `set -euo pipefail` and **prevents container entry entirely**. That breaks the dev workflow badly: a failing dep install means you can't even attach to the container to debug it.

So `40-lingvodoc-venv.sh` runs the install in a subshell with its own `set -e` (so the install sequence stops cleanly on the first failed command), captures the subshell's exit status, logs success-or-failure, and ALWAYS `exit 0`. The hash file (`$VENV/.requirements_hash`) is the source-of-truth for "completed successfully" — only written on success, so the next attach retries cleanly.

`99-lingvodoc.sh` (init-lingvodoc.sh) follows the same pattern. The first version of it just ran `alembic upgrade head` directly; on alembic failure, the script's exit code became alembic's exit code (non-zero), which bricked container entry. Now alembic runs in a subshell guarded with `if ! ( ... ); then echo WARNING; fi` and the script ends with explicit `exit 0`.

This pattern must be applied to any `init.d/*.sh` recipe that does substantial work and could plausibly fail. Aborting init-services.sh from a leaf recipe is a footgun. Hit twice in two different recipes during this chunk's execution; codifying it.

### Seed-script pitfall: `psql` doesn't fail-fast by default

`xzcat dump.sql.xz | psql -U postgres lingvodoc` looks like it should fail loudly on import errors. It doesn't. Default psql behavior is **log error and continue**; the process exits 0 even after dozens of failures. Combined with the seed script touching the sentinel based on the pipeline's exit status, this produced a misleading "seeded" state where the DB was actually empty.

Two fixes in `99-lingvodoc.sh`:

- `set -o pipefail` in the seed subshell so the pipeline's exit status reflects failure of either `xzcat` or `psql`.
- `psql -v ON_ERROR_STOP=1` so psql aborts on the first SQL error.

Now a partial-load scenario fails noisily, the sentinel doesn't get touched, and the next attach retries.

### Mount service-root dirs, not convention `/data` subpaths

Ubuntu's `postgresql-16` package configures `data_directory = /var/lib/postgresql/16/main`; Ubuntu's `redis-server` package configures `dir /var/lib/redis` (so `dump.rdb` ends up at `/var/lib/redis/dump.rdb`). Neither matches the convention `/var/lib/<svc>/data` subpaths the original docker-compose mounted. Both volumes were ignored entirely; cluster data lived in the container's writable layer and got wiped on every rebuild.

The seed sentinel landed on the (volumed) `/var/lib/postgresql/data` directory and survived rebuilds, but the DB it vouched for didn't — which produced the "sentinel says seeded but DB is empty" failure mode the seed-script's fail-fast machinery exists for.

Diagnostic: inside the container, `psql -tAc "SHOW data_directory"` returns the path Postgres actually uses; `cat /etc/redis/redis.conf | grep '^dir'` for Redis; `mount | grep <svc>` shows what's volumed. Mismatch → silent data loss across rebuilds.

Fix: mount the **service-root** dirs (`/var/lib/postgresql`, `/var/lib/redis`) rather than version- or convention-specific subpaths. This:
- Captures the real data paths regardless of version subdirs (`16/main` becomes `17/main` when PG is upgraded — the parent mount keeps working without remount).
- Captures auxiliary files (dump.rdb, AOF, .bash_history, multi-cluster setups) without enumerating them.
- Removes the need to know each service's idiosyncratic data-path convention.

First mount copies the image's initialized cluster into the empty volume; subsequent mounts use the volume's content.

**Sentinel placement**: `/var/lib/postgresql/.lingvodoc_seeded` (volume root), not inside `/16/main/`. The cluster data dir is mode 700 (postgres-only); the recipe runs as `myrix` which can't even stat files under that path — a sentinel there would always appear missing and seed would re-run every attach. The volume root is mode 755 (traversable). Bonus: version-agnostic across PG major upgrades. Trade-off: if someone wipes `/16/main` without wiping the whole volume, the sentinel persists and seed won't re-run — niche manual-recovery case, accepted.

General lesson: when volumeing a service's state, prefer mounting the service's package-owned root directory (`/var/lib/postgresql`, `/var/lib/redis`, etc.) rather than guessing a `/data` subpath that may or may not match how the OS package is configured. Easier to verify and survives version changes.

### Alembic only runs after a successful seed (no schema-from-scratch)

Hard requirement of the project: a valid lingvodoc DB state must come from the dump. The committed schema is rich (extensions like `pg_trgm`, materialized views, custom plpgsql functions) and the data is what makes the system functional — running alembic from-scratch on an empty DB just creates the schema-only skeleton and pretends to be a working lingvodoc, which masks the real problem (missing dump, broken import, wrong volume, etc.).

Same family of bug as the silent-psql-error issue above: a "looks-OK" empty state that hides the failure. We refuse to take that path. Alembic is gated on the seed sentinel; if the sentinel doesn't exist, alembic prints a clear "DB not seeded; fix seed first" message and exits silently. Forcing explicit diagnosis is the right behavior.

Side benefit: `pg_trgm` and any other extensions the dump enables are guaranteed present whenever alembic runs (since alembic only runs post-seed, and the seed restored the dump's extensions). No need for explicit `CREATE EXTENSION` insurance steps in this script.

Note on the related "container must stay reachable" rule: even when alembic refuses to run, the recipe still exits 0 so container entry isn't blocked. The two rules compose cleanly — fail loudly at the right scope, but don't escalate the failure to the broader system.

## Why include alembic upgrade in the seed step

The committed SQL dump may lag behind backend code. After restoring from `data/*.sql.xz`, the schema may need migration to match the current `alembic/versions/` head. Without `alembic upgrade head`, code that expects the current schema crashes.

Alternative: separate `95-lingvodoc-alembic.sh` recipe that runs after seeding. Picked the in-`99-lingvodoc.sh` approach because:

- The two operations are tightly coupled: alembic upgrade is meaningful only if the DB is seeded. Splitting makes the dependency implicit.
- It's a one-line addition.
- Keeps init.d directory shorter.

## Setup against host (Jenkins-style) considered and rejected

Jenkins ran the full stack via docker-compose — postgres, redis, nginx, backend (gunicorn), frontend (built tarball). We're not replicating that because:

- Our dev container already has postgres + redis + Keto running natively — no need for separate compose.
- We're using `pserve` (waitress, single-thread) for backend, sufficient for testing — Jenkins used gunicorn for production fidelity, but tests don't need worker concurrency.
- Frontend served via `npm start` (webpack dev server on :3200) instead of pre-built tarball + nginx. Slower startup, lower production fidelity, but immediate code-edit feedback. Acceptable for revival; could swap to tarball mode later if needed.
- No nginx in front. Tests point at backend (`:6543`) and frontend (`:3200`) directly via `PORTAL_SERVER_URL`. Simpler.

The host-style setup the user remembered (pserve + npm start + suite pointing at localhost:3200) is what we're targeting.

## What we're NOT doing (and why)

- **Fixing actual test failures.** Different work, lower priority. The baseline run (Chunk 6) tells us what's broken; deciding what to fix is its own conversation.
- **Re-creating Jenkins.** Complete CI integration would require re-establishing the docker-compose stack, the Jenkins job, the credentials. Out of scope for revival.
- **Production-fidelity backend (gunicorn).** Single-thread pserve is fine for tests that don't exercise worker-level concurrency. If a test fails specifically because of worker-count assumptions, we'd revisit.
- **Pre-built frontend bundle.** `npm start` (webpack dev server) is slower-startup than a static tarball serve, but the code-edit feedback loop is more useful for an ongoing dev environment. Could swap if startup time becomes a frustration.
