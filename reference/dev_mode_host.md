# Lingvodoc — dev-mode launch reference

How to bring up Lingvodoc in development mode (the way it's run locally on the host, and the way it should be run inside this dev container). Production uses a different config and Docker variants exist; both are out of scope here.

This is the supported and tested launch path. Other paths may work but aren't documented here.

## Hard prerequisites

- A `lingvodoc` PostgreSQL database **restored from a `data/*.sql.xz` dump**. The system does not function without a populated DB — schema-only or empty DB is not a useful state. In the container, this is handled automatically by `.devcontainer/init-lingvodoc.sh` (seeds from the latest `data/*.sql.xz` on first start).
- PostgreSQL and Redis reachable per the connection settings in `lingvodoc/development.ini` (Postgres on local Unix socket as user `postgres`; Redis at `localhost:6379`).

## Backend — Python 3.10 + Pyramid

Python version: **3.10** required. 3.11 status uncertain; 3.12 will not work. Install Python 3.10 in any standard way (Ubuntu 24.04: deadsnakes PPA or pyenv).

### Venv

Create a venv with Python 3.10 and use it for everything below.

- **Host:** any location convenient for you.
- **Container:** `~/.local/lingvodoc-venv/` — `~/.local/` is one of the persistent named volumes (alongside `~/.cache/`), and a venv is installed software (semantically `~/.local/`, not `~/.cache/` which is for derivable/disposable data).

```bash
python3.10 -m venv ~/.local/lingvodoc-venv
source ~/.local/lingvodoc-venv/bin/activate
```

### Install backend deps

From the lingvodoc backend dir (`lingvodoc/lingvodoc/` repo root, i.e. where `setup.py` lives — in this workspace: `lingvodoc/`):

```bash
pip install -r server-requirements-1.txt
pip install -r server-requirements-final.txt
python setup.py develop
```

The split into two requirements files is due to matplotlib install quirks; install order matters.

### Alembic — bring schema to current

After the DB is restored from the dump, the dump may lag behind backend code. Always run:

```bash
alembic upgrade head
```

from the backend dir before launching, so the schema matches what the code expects.

### Launch backend

```bash
pserve development.ini
```

Serves on `localhost:6543`.

**Don't capture pserve stdout/stderr to a file.** For interactive use let it go to the terminal; for background/daemon use redirect to `/dev/null`:

```bash
pserve development.ini > /dev/null 2>&1 &
```

Backend log output is already captured by Pyramid's `[handler_filelog]` in `development.ini` — a `RotatingFileHandler` writing `pyramid.log` (`.1`, `.2`, …) capped at 16 MB × 8 = ~144 MB. That's the authoritative source for backend logs. Capturing pserve's stdout/stderr to a file additionally just accumulates a duplicate stream without rotation, which grows to multi-GB in long-running sessions (hit empirically: 4.1 GB during one Selenium baseline — see [plans/2026_04_20_test_suite_revival/acceptance.md §Baseline 4](../plans/2026_04_20_test_suite_revival/acceptance.md)). Stdout/stderr are for terminals, not persistent storage.

## Frontend — Node.js 14 + npm

Pin Node.js to **14**. On host, `nvm use 14` (install nvm via the upstream install script if missing). In the container, the same (nvm script in `~/`, `nvm install 14 && nvm use 14`) — `~/.nvm/` lives on the home filesystem so it persists.

From the lingvodoc-react repo root:

```bash
npm install
PROD=http://localhost:6543 npm start
```

Serves on `localhost:3200`. Visit there in a browser to use the app against the local backend.

## Apertium parsers

Backend parser-related functionality calls the Apertium morphological-analysis toolchain via `os.system('apertium -d /opt/apertium/apertium-<lang> ...')`. The `-d` flag points at per-parser data trees; the `apertium_path` setting in `lingvodoc/development.ini` defaults to `/opt/apertium`.

Install via the helper script in the backend repo:

```bash
sudo /home/.../lingvodoc/aux_scripts/apertium_install.sh /opt/apertium
```

What it does:
- `apt install` apertium toolchain base packages (lttoolbox, apertium-all-dev, hfst, cg3, etc.) if `apertium` isn't already on PATH; idempotently skips otherwise.
- Clone (or `git pull`) all 16 default parser repos under `/opt/apertium/apertium-<lang>/`.
- Build (`./autogen.sh && ./configure && make && make install`) each one.

Timing: **30–60 min on first install** (mostly compile time per parser). Subsequent runs are fast no-ops on already-built parsers.

Optional `--prefix <dir>` flag (must come before the install dir if used) controls where `make install` deposits its driver stubs and `.pc` files. Default `/usr/local`. Useful when you don't want to clutter system dirs:

```bash
./apertium_install.sh --prefix=$HOME/.local /opt/apertium
```

The container does this automatically via `--prefix=$HOME/.local` to keep `/usr/local/bin` clean. Note: the `--prefix` choice does NOT affect backend functionality — backend reads parser data directly from `/opt/apertium/apertium-<lang>/` build trees regardless of where `make install` deposited its vestigial driver stubs.

Optional trailing positional args specify a parser name list to install only a subset (e.g., `apertium-kaz apertium-rus`). With no trailing args the script installs the full default 16-parser list (see the script source for the list).

### Container side

Auto-installed on first attach by `.devcontainer/50-lingvodoc-apertium.sh` (hash-gated; sub-second no-op on subsequent attaches). The recipe also applies a local patch to `apertium-kaz-rus` to work around an upstream bug; see [plans/2026_04_20_apertium_install/](../plans/2026_04_20_apertium_install/) for the full design + rationale.

## Test users — password reset

To exercise authenticated flows, reset known users to a shared test
password that YOU generate per dev environment. The password and its
bcrypt hash are local to your container — **do not commit either**.

### Generate a per-deployment password + hash

From the backend venv (needs `passlib`, already a backend dep):

```python
import secrets
from passlib.hash import bcrypt

password = secrets.token_urlsafe(16)      # 22-char URL-safe random, ~128 bits of entropy
print('password:', password)
print('hash:    ', bcrypt.encrypt(password))
```

Expected output shape:
- `password`: a 22-character URL-safe base64 string (letters/digits + `-`/`_`).
- `hash`: starts with `$2a$12$` and is ~60 characters total.

Note: `bcrypt.encrypt()` is marked deprecated in current passlib (the
canonical API is `bcrypt.hash()`), but **we intentionally use `encrypt()`
here to match the exact call the backend makes for password hashing** —
keeps the verification path symmetric and avoids any compatibility
surprise if the two call sites ever diverge in future passlib versions.
Both produce `$2a$12$…` hashes that the backend accepts.

### Apply the hash to the test users

Copy the generated `hash` output into this SQL, then run against the
`lingvodoc` DB (`psql -U postgres lingvodoc`):

```sql
UPDATE passhash
  SET hash = '<paste-bcrypt-hash-here>'
  WHERE user_id IN (1, 5, 141);
```

After this, the password you generated works for:

| Login | user_id | Role |
|---|---|---|
| `modis` | 1 | Administrator |
| `julianor` | 5 | Standard user |
| `test` | 141 | Standard user, **deactivated** |

### Retention

Keep the generated password somewhere local and uncommitted — a
password manager entry, or a note at `~/dev-notes.txt` (outside any
repo). **Never** in a file under a git working tree, even gitignored
— accidental `git add -A` can stage it.

### Historical note

Prior versions of this doc shipped a hard-coded shared dev password +
hash. It was removed after a 2026-04-23 security audit (the old
value is still in git history — the fix-at-HEAD approach was chosen
over a history rewrite because the repo was never publicly pushed
with the value AND rotation makes the historical value stale for
any new dev environment set up from the updated docs). Keep to the
per-deployment pattern above going forward; see
`~/.claude/memory/feedback_commit_hygiene.md` for the general rule.

## Container-specific notes

- The `.devcontainer/` setup brings up Postgres + Redis automatically via the init.d/recipes pattern (`10-postgres.sh`, `20-redis.sh`).
- DB seeding from `data/*.sql.xz` happens in `99-lingvodoc.sh` on first start (sentinel-gated; `rm` the sentinel inside `/var/lib/postgresql/data/.lingvodoc_seeded` and restart to re-seed).
- The venv setup, deps install, and alembic upgrade are **not yet** automated in container init — run them manually after first attach. (Future work: a `40-lingvodoc-venv.sh` recipe that idempotently provisions the venv and runs alembic.)

## Running a second isolated stack

For parallel development, perf experiments, or long test investigations alongside the main stack, see [reference/parallel_stack_isolation.md](parallel_stack_isolation.md). It covers what to isolate (Redis db, `/tmp/` storage path, storage prefix port, optionally separate worktrees for source) and what's safe to share (Postgres, Keto, Apertium, dedoc, MinIO temp).

## Holes / open items

- No automated venv/deps init recipe yet (see above).
- Frontend Node 14 install in container — manual for now.
- This is dev-mode only; production launch path is separate.
