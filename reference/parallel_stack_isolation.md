# Lingvodoc — running an isolated parallel stack

How to run a second, fully-isolated lingvodoc stack alongside the main one for parallel development or test investigations, without cross-contamination.

This page is the reference for the setup that supports [plans/2026_04_21_test_stability/](../plans/2026_04_21_test_stability/) but is written generically — anyone needing a second stack (e.g. for backend perf experiments, comparing two branches under load, or running a long-running test sweep without occupying the main pserve) can follow these notes.

## What "shared" means here

By default, two lingvodoc backends run on the same host will silently share several pieces of state — some of which is fine to share, some of which leads to invisible cross-stack effects. This doc lists what to isolate and what's safe to share.

## Quick rule of thumb

| Resource | Default | Safe to share? | Action |
|---|---|---|---|
| **PostgreSQL database** (`lingvodoc`) | shared | Sometimes — read-mostly tests + server-assigned IDs make sharing usually safe, but any write-heavy stack (test runs creating dictionaries, role mutations) contaminates other stacks' state | Default: leave shared. For full isolation: clone `lingvodoc_template` into per-stack `lingvodoc_<stack>` (see "Postgres isolation via template DB" below) |
| **Redis** (`localhost:6379`) | shared `db=0` | NO — translation cache, task status, auto-entity counters, current_tasks lists all cross-conflict | Use separate Redis logical DB (`db=1`, `2`, ...) per stack |
| **Local file storage** (`/tmp/`) | shared | NO — uploaded blobs collide on filenames, no per-stack namespace | Separate path per stack (`/tmp/lingvodoc-stable-storage/` etc.) |
| **Storage URL prefix** (`prefix = http://localhost:6543/`) | hard-coded | NO — points at MAIN stack's port; stable stack would serve uploaded files via the wrong port | Change to the stack's own port |
| **MinIO temp bucket** (`lingvodoc-temp-files`, prefix `dev/`) | shared | Yes — temporary scratch, time-bounded keys, overwrite-safe | Optional: change prefix to `dev-stable/` for extra safety |
| **dedoc / external converters** (`dedoc-demo.at.ispras.ru`) | shared | Yes — stateless external service | Leave shared |
| **Apertium parser data** (`/opt/apertium/`) | shared | Yes — read-only static data | Leave shared |
| **Keto** (`127.0.0.1:4466/4467`) | shared | Yes — permission service is correctly global per the project model | Leave shared |
| **SMTP** (`mail.ispras.ru`) | shared | Yes — `signup.approve = False` suppresses real emails in normal flow | Leave shared |
| **Pyramid `secret` cookie key** | shared | Mostly yes — auth cookies issued by main stack would also auth on stable, but tests log in fresh per session | Optional: different value per stack if you want full session isolation |

## Backend setup (Pyramid + waitress)

### 1. Source tree — git worktree (preferred) or fresh clone

```bash
# Worktree at any ref (detached HEAD or branch — your choice)
git -C ~/claude-code/lingvodoc/workspace/lingvodoc worktree add /tmp/lingvodoc-stable <ref>
```

Worktree shares the `.git` object DB with the main checkout, so it costs only the size of the working files (a few hundred MB), not a full repo clone. Edits and commits in the worktree are visible from the main checkout — useful for prototyping fixes that you'll later cherry-pick onto the active branch (see `feedback_git_cherry_pick` memory).

If the parallel stack should track a different ref than main (e.g. main is on a feature branch but you want stable to stay at last released ref), the worktree's detached HEAD lets you do that without disturbing main.

### 2. Separate Python venv

```bash
python3.10 -m venv ~/.local/lingvodoc-stable-venv
~/.local/lingvodoc-stable-venv/bin/pip install \
    'setuptools==45.3.0' 'pip==23.3.2' 'wheel==0.45.1'   # match main venv pin
~/.local/lingvodoc-stable-venv/bin/pip install \
    -r /tmp/lingvodoc-stable/server-requirements-1.txt \
    -r /tmp/lingvodoc-stable/server-requirements-final.txt
cd /tmp/lingvodoc-stable && \
    ~/.local/lingvodoc-stable-venv/bin/python setup.py develop
```

Separate venv guarantees that `setup.py develop` links the worktree's source (not the main checkout's), so the stable stack always serves whatever the worktree has on disk. Editing in the worktree → restart stable pserve → your edits are live.

### 3. Adjusted `development.ini`

Copy the default `development.ini` from the worktree, then change:

```ini
[server:main]
port = 6643                                     # was 6543

[backend:storage]
path = /tmp/lingvodoc-stable-storage/           # was /tmp/
prefix = http://localhost:6643/                 # was http://localhost:6543/

[cache:redis:args]
db = 1                                          # was 0

# Optional but recommended for log capacity during long runs (default
# 16MB×8=144MB rotates too aggressively in 2-3h test runs):
[handler_filelog]
args = ('%(here)s/pyramid.log', 'a', 67108864, 32)   # 64MB × 32 = 2GB
```

Then `mkdir -p /tmp/lingvodoc-stable-storage` so the storage dir exists before pserve writes.

### 4. Launch

```bash
cd /tmp/lingvodoc-stable && \
    ~/.local/lingvodoc-stable-venv/bin/pserve development.ini > /dev/null 2>&1 &
```

(Redirect to /dev/null per the rule in [dev_mode_host.md §Launch backend](dev_mode_host.md) — pyramid.log captures everything via the rotating file handler.)

Verify: `curl -s -o /dev/null -w '%{http_code}\n' http://localhost:6643/` returns `200`.

## Frontend setup (Node + webpack-dev-server)

> **Pitfall observed 2026-04-24**: a long session that combined in-progress frontend edits (Chunk 9.3 RolesModal refactor) + an ongoing stable-stack test baseline broke tests visibly. Root cause: only ONE `npm start` was running, from the shared `workspace/lingvodoc-react` tree — so frontend file changes hot-reloaded into the build the iterative tests were hitting. Webpack's HMR is silent about this; the tests just start failing in confusing ways. Mitigation for future work: if you're editing frontend AND have a long test run going, follow the "Separate frontend tree" section below FIRST, before making frontend edits. Treat shared frontend dev server + active frontend edits as a write-write conflict that'll only surface via confusing test failures.

### Two stable-stack frontends from one source tree (when frontend isn't being modified)

If the frontend code is **not under active development** during your parallel-stack work, you can run a second `npm start` from the same `lingvodoc-react/` checkout against your stable backend:

```bash
cd lingvodoc-react && \
    PROD=http://localhost:6643 PORT=3300 npm start > /dev/null 2>&1 &
```

This works because `webpack/config.js` reads `process.env.PORT` (defaulting to 3200) — see commit `968c50a1` on lingvodoc-react/keto branch. Two `npm start` instances against the same source are fine: webpack-dev-server reads the source on startup; both serve from the same in-memory bundle without conflict.

### Separate frontend tree (when frontend IS being modified)

If you're actively editing the React code, **don't share the source tree** — your edits would affect both running instances. Use a worktree like the backend:

```bash
git -C ~/claude-code/lingvodoc/workspace/lingvodoc-react worktree add --detach /tmp/lingvodoc-react-stable <ref>
cd /tmp/lingvodoc-react-stable && npm install && \
    PROD=http://localhost:6643 PORT=3300 npm start > /dev/null 2>&1 &
```

#### Picking `<ref>`

The right ref is **the frontend commit that was in effect when the stable backend was last modified** — NOT the current frontend tip. Reasoning:

- The stable stack's purpose is to replicate a known-good baseline (usually the test-suite regression bar). That baseline was produced against a specific FE+BE pair.
- The frontend tip may have moved on since (often with coordinated FE+BE changes that the stable backend doesn't have). Running current FE against the old stable BE may "probably work" via fallback paths but isn't the baseline-replicating choice.
- The stable backend worktree itself is on an older commit — inspect it (`git -C /tmp/lingvodoc-stable log -1`) and note the timestamp. Then `git log --format='%H %ai %s' keto` in lingvodoc-react and pick the commit whose timestamp is the latest one ≤ the stable backend's commit date.

Worked example (2026-04-24): stable BE at `598df61f` (2026-04-22 01:08 UTC). Frontend commits around that time were `968c50a1` (2026-04-21 15:53 UTC, "webpack/config.js: honor PORT env var") and the next `10ddfe9a` (2026-04-22 19:35 UTC, Chunk 9.3 FE). Chose `968c50a1` — the last FE commit made before the stable BE commit date.

## Test repo setup (lingvodoc-tests)

### Shared (when tests aren't being modified)

If your stability/perf work uses the existing test suite as-is, point its env vars at the stable stack:

```bash
cd ~/claude-code/lingvodoc/workspace/lingvodoc-tests/frontend && \
    HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3300 SELENIUM_BROWSER=chrome \
    ~/.local/lingvodoc-tests-venv/bin/nosetests \
    --nocapture --nologcapture tests/<target>.py
```

Same `lingvodoc-tests` checkout used by both stacks — only environment variables select target. Test venv (`~/.local/lingvodoc-tests-venv/`) is unaffected.

### Separate test tree (when test code IS being modified)

If you're actively editing test scripts (e.g. fixing tests during a triage sweep), you'll likely want separate checkouts so iteration on one doesn't change behavior of in-flight runs against the other:

```bash
git -C ~/claude-code/lingvodoc/workspace/lingvodoc-tests worktree add /tmp/lingvodoc-tests-stable <ref>
```

Run tests from the worktree dir; the test venv is OK to share.

## Postgres isolation via template DB

When write contention or test-induced state pollution makes shared `lingvodoc` impractical (e.g. a parallel stack runs a multi-hour test sweep that creates dictionaries / writes role grants that other stacks shouldn't see), clone an isolated DB per stack from a template. This is the Postgres-native equivalent of the Jenkins `postgres:ready` baked-image pattern (see [reference/jenkins_scripts/](jenkins_scripts/) — that pipeline commits a docker image after first DB import; we do the same thing with a template database). Setup is amortized to the init recipe, per-stack reset is seconds.

### How it works

`.devcontainer/init-lingvodoc.sh` (= `99-lingvodoc.sh` after image build) creates `lingvodoc_template` immediately after the one-time seed, before the first alembic upgrade. Template captures pre-alembic dump state and is marked `datistemplate=true, datallowconn=false` so it's read-only and can't accumulate drift.

Each isolated stack:

1. Clones the template into its own DB: `CREATE DATABASE lingvodoc_<stack> TEMPLATE lingvodoc_template`
2. Runs its own `alembic upgrade head` — using its own backend tip (worktree-specific). Different stacks may be on different backend commits → they land at different alembic heads, all consistent with their own source.
3. Points its `development.ini` `sqlalchemy.url` at `lingvodoc_<stack>`.
4. Runs pserve as normal. Writes go to `lingvodoc_<stack>`, never to shared `lingvodoc`.

### Per-stack reset workflow

```bash
# Stop the stack's pserve
kill $(pgrep -f "lingvodoc-<stack>-venv/bin/pserve")

# Drop + recreate the stack's DB from template
sudo -u postgres psql -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='lingvodoc_<stack>' AND pid <> pg_backend_pid();"
sudo -u postgres psql -c "DROP DATABASE IF EXISTS lingvodoc_<stack>;"
sudo -u postgres psql -c "CREATE DATABASE lingvodoc_<stack> TEMPLATE lingvodoc_template;"

# Run alembic with the stack's backend
cd /tmp/lingvodoc-<stack> && ~/.local/lingvodoc-<stack>-venv/bin/alembic upgrade head

# Flush the stack's Redis db (per-stack logical-db number from the table above)
redis-cli -n <N> FLUSHDB

# Restart the stack's pserve
cd /tmp/lingvodoc-<stack> && ~/.local/lingvodoc-<stack>-venv/bin/pserve development.ini > /dev/null 2>&1 &
```

Total wall time: ~15-30 seconds. Drop+create-from-template is filesystem-level copy-on-write inside Postgres — seconds even for multi-GB DBs.

### Worked example: `lingvodoc_stable` for the test stable stack

Set up 2026-04-25 to support [plans/2026_04_22_test_suite_iterative/](../plans/2026_04_22_test_suite_iterative/) without contaminating concurrent Keto verification work on main:

| | Setting |
|---|---|
| Stack name | `stable` |
| Backend worktree | `/tmp/lingvodoc-stable` @ `598df61f` (pre-Keto) |
| Frontend worktree | `/tmp/lingvodoc-react-stable` @ `968c50a1` |
| Backend port | 6643 |
| Frontend port | 3300 |
| DB | `lingvodoc_stable` (cloned from `lingvodoc_template`) |
| Redis db | 1 |
| Storage path | `/tmp/lingvodoc-stable-storage/` |

Resulting isolation: stable's iterative test runs created ~50-100 SQL grants per session in `lingvodoc_stable`, never touching shared `lingvodoc`. Main's Keto verification procedures (which sample `lingvodoc`) showed 0 divergences instead of the prior ~5 divergences they showed during pre-isolation mixed-stack runs.

### When to share vs isolate

- **Share** (default): read-mostly work, pure code experiments not exercising write paths, anything that won't notice 0.01-1% divergence. Cheaper — no setup, no reset cycle.
- **Isolate** (template-DB clone): write-heavy work, anything that needs reproducible runs (test suites, perf baselines), verification work that compares one stack's writes to another stack's reads.

### Refresh cadence

The template is regenerated only when the seed sentinel re-triggers (i.e., when the dump file in `data/` changes and someone deletes `/var/lib/postgresql/.lingvodoc_seeded` to force re-seed). Not regenerated on alembic-migration drift — alembic runs against each stack's own DB after clone, picking up whatever migrations match that stack's backend tip. So the template stays at dump-head; per-stack DBs land at backend-head.

If you ever need to manually refresh the template (e.g. after editing the seed dump in place rather than swapping in a new file): drop the `datistemplate=true, datallowconn=false` flags, drop the template DB, drop the sentinel, re-attach the container (or re-run `99-lingvodoc.sh`).

## Cleanup

When done with the parallel stack:

```bash
# Stop processes
kill $(pgrep -f "lingvodoc-stable-venv/bin/pserve")
kill $(pgrep -f "PORT=3300.*npm")

# Clear isolated state
rm -rf /tmp/lingvodoc-stable-storage/
redis-cli -n 1 FLUSHDB              # clear stable's Redis db only

# Drop the stack's isolated DB (if template-DB isolation was used)
sudo -u postgres psql -c "DROP DATABASE IF EXISTS lingvodoc_stable;"

# Tear down worktrees (also clears stable git worktree state)
git -C ~/claude-code/lingvodoc/workspace/lingvodoc worktree remove /tmp/lingvodoc-stable
git -C ~/claude-code/lingvodoc/workspace/lingvodoc-react worktree remove /tmp/lingvodoc-react-stable    # if used
git -C ~/claude-code/lingvodoc/workspace/lingvodoc-tests worktree remove /tmp/lingvodoc-tests-stable    # if used
```

The stable venv (`~/.local/lingvodoc-stable-venv`) can stay for next time — it survives container restarts via the `~/.local/` named volume. The `lingvodoc_template` DB also stays — it's shared infrastructure (re-creating it is cheap if needed; reusing it costs nothing).

## Why these specific isolations matter

Surfaced during [plans/2026_04_21_test_stability/](../plans/2026_04_21_test_stability/) Chunk 5/6:

- **Redis db=0 sharing**: 17K+ keys (translations, task status, auto-entity counters) populated by main backend would be visible to stable backend's queries. Stale cache reads after a backend code change → invisible bugs.
- **`/tmp/` storage sharing**: a test on main creating a dictionary file lands at `/tmp/<filename>` — stable's tests would see the same file when listing /tmp/, can mistakenly serve it, or collide on a duplicate filename.
- **Storage prefix port mismatch**: default ini's `prefix = http://localhost:6543/` is the MAIN backend's port. If stable serves a page that links to an uploaded file, the link points at MAIN — confusing during debugging and wrong if main isn't running.

Other resources (Postgres data, Keto, dedoc, Apertium) are intentionally shared because they're either (a) read-mostly with server-assigned IDs that don't collide, (b) external services with their own concurrency model, or (c) read-only static data.

## See also

- [reference/dev_mode_host.md](dev_mode_host.md) — the canonical dev-mode launch reference for a single stack.
- [plans/2026_04_21_test_stability/plan.md](../plans/2026_04_21_test_stability/plan.md) — concrete worked example of standing up a stable stack for a test investigation, with all the isolation calls + decisions.
- [feedback_git_cherry_pick](~/.claude/memory/feedback_git_cherry_pick.md) — workflow note on commit + cherry-pick across worktrees.
