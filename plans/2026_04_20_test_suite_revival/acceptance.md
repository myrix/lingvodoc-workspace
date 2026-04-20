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
