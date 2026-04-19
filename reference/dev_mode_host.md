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

## Frontend — Node.js 14 + npm

Pin Node.js to **14**. On host, `nvm use 14` (install nvm via the upstream install script if missing). In the container, the same (nvm script in `~/`, `nvm install 14 && nvm use 14`) — `~/.nvm/` lives on the home filesystem so it persists.

From the lingvodoc-react repo root:

```bash
npm install
PROD=http://localhost:6543 npm start
```

Serves on `localhost:3200`. Visit there in a browser to use the app against the local backend.

## Test users — password reset

To exercise authenticated flows, reset known users to a shared test password by running this against the `lingvodoc` DB (`psql -U postgres lingvodoc`):

```sql
update passhash
set hash = '$2a$12$tNxWXqi4Puyc5RX77Vqtpu31h1riDWpTtqCjN1hZFtXalKGzPv3fa'
where user_id = 5 or user_id = 1 or user_id = 141;
```

After this, the password `G59TVXu2unvbtg` works for:

| Login | user_id | Role |
|---|---|---|
| `modis` | 1 | Administrator |
| `julianor` | 5 | Standard user |
| `test` | 141 | Standard user, **deactivated** |

(Hashing is bcrypt; see backend source for the exact verification path.)

## Container-specific notes

- The `.devcontainer/` setup brings up Postgres + Redis automatically via the init.d/recipes pattern (`10-postgres.sh`, `20-redis.sh`).
- DB seeding from `data/*.sql.xz` happens in `99-lingvodoc.sh` on first start (sentinel-gated; `rm` the sentinel inside `/var/lib/postgresql/data/.lingvodoc_seeded` and restart to re-seed).
- The venv setup, deps install, and alembic upgrade are **not yet** automated in container init — run them manually after first attach. (Future work: a `40-lingvodoc-venv.sh` recipe that idempotently provisions the venv and runs alembic.)

## Holes / open items

- No automated venv/deps init recipe yet (see above).
- Frontend Node 14 install in container — manual for now.
- This is dev-mode only; production launch path is separate.
