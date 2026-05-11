# Creating an empty (schema-only) lingvodoc template DB

Companion to [`parallel_stack_isolation.md`](parallel_stack_isolation.md)
"Postgres isolation via template DB". That doc covers the seeded
template (`lingvodoc_template` — full data from a recent dump).
This doc covers the empty template (`lingvodoc_empty_template` —
same schema, zero rows) for use cases that need a clean schema-only
DB per stack reset.

## When to use the empty template

- Investigating proxy / sync flows where one side must start with no
  user-created data (e.g. `gql_sync_xal.py` ListChanges populates the
  receiving side; needs a guaranteed-clean receiver to make the sync
  output deterministic).
- Per-iteration reset for memory / behavior baselines that mustn't be
  contaminated by the previous run's writes.
- Any test or experiment whose semantics require "fresh install with
  schema only".

If you need data in the cloned DB, use `lingvodoc_template` instead.

## One-time setup

Done by hand once; the empty template then persists like
`lingvodoc_template` and survives container restarts.

```bash
# 1. Clone the seeded template into a writable working copy:
sudo -u postgres psql -c "
  CREATE DATABASE lingvodoc_empty_template TEMPLATE lingvodoc_template;"

# 2. Capture the current alembic version (we'll restore it after the
#    truncate, since alembic_version lives in the public schema and
#    will be wiped):
ALEMBIC_VERSION=$(sudo -u postgres psql -d lingvodoc -tAc \
    "SELECT version_num FROM alembic_version;")
echo "alembic version to preserve: ${ALEMBIC_VERSION}"

# 3. Truncate every table in the public schema (preserves schema +
#    sequence definitions; resets identity sequences; cascades through
#    FKs):
sudo -u postgres psql -d lingvodoc_empty_template <<'SQL'
DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN SELECT tablename FROM pg_tables WHERE schemaname = 'public'
  LOOP
    EXECUTE format('TRUNCATE TABLE public.%I RESTART IDENTITY CASCADE',
                   r.tablename);
  END LOOP;
END $$;
SQL

# 4. Restore the alembic_version row so any future
#    "alembic upgrade head" against a clone is a no-op (rather than
#    re-applying every migration on schema that already exists):
sudo -u postgres psql -d lingvodoc_empty_template -c \
    "INSERT INTO alembic_version (version_num) VALUES ('${ALEMBIC_VERSION}');"

# 5. Mark as a Postgres template (read-only; can't be connected to
#    except as TEMPLATE source):
sudo -u postgres psql -c "
  UPDATE pg_database
     SET datistemplate=true, datallowconn=false
   WHERE datname='lingvodoc_empty_template';"
```

The `alembic_version` row is the only intentionally-preserved row.
Everything else in `public.*` is wiped, including system tables that
the application normally relies on (`language`, `locale`, `field`,
`group`, `basegroup` rows, etc.). Use cases that need any of those
must populate them themselves (e.g. the proxy-sync flow being
investigated populates them by mirroring from the centralized side).

Why TRUNCATE + clone instead of empty-DB-+-alembic-from-scratch:
preserves schema identical to the seeded template (which is at
alembic-head by construction); seconds vs minutes; no risk of
alembic-version skew between the seeded and empty templates.

## Per-stack reset from the empty template

Same shape as the existing `iterative-launch` reset workflow, just
pointing at `lingvodoc_empty_template` instead of `lingvodoc_template`:

```bash
STACK_DB="lingvodoc_<stack>"   # e.g. lingvodoc_exp

# Defensive: kick connections so DROP doesn't fail
sudo -u postgres psql -c "
  SELECT pg_terminate_backend(pid) FROM pg_stat_activity
   WHERE datname = '${STACK_DB}' AND pid <> pg_backend_pid();"

sudo -u postgres psql -c "DROP DATABASE IF EXISTS ${STACK_DB};"
sudo -u postgres psql -c "
  CREATE DATABASE ${STACK_DB} TEMPLATE lingvodoc_empty_template;"
```

Wall time ~seconds even on multi-GB clusters — Postgres uses
filesystem-level copy-on-write for `CREATE DATABASE … TEMPLATE …`.

## When to refresh the empty template itself

The empty template inherits schema from `lingvodoc_template`. If
`lingvodoc_template` is ever regenerated (i.e. the dump in `data/`
changes and the seed sentinel is re-triggered, per
`parallel_stack_isolation.md` "Postgres isolation via template DB"),
the empty template should be refreshed to pick up any schema drift:

```bash
# 1. Drop the read-only flags so we can drop the DB
sudo -u postgres psql -c "
  UPDATE pg_database
     SET datistemplate=false, datallowconn=true
   WHERE datname='lingvodoc_empty_template';"

# 2. Drop and re-run the one-time setup above
sudo -u postgres psql -c "DROP DATABASE lingvodoc_empty_template;"
# … (re-run the 3 steps from "One-time setup")
```

Refresh is one-shot and quick; not worth automating.

## Holes / open items

- Not yet wired into `bin/iterative-launch` as a stack option (the
  current iterative uses the seeded template). If a use case emerges
  for an empty-template-based iterative stack, extend the script's
  case statement with a stack name (e.g. `empty`) that templates from
  `lingvodoc_empty_template`.
- Not yet auto-created by `.devcontainer/init-lingvodoc.sh`. Created
  by hand on first need; a recipe could be added at
  `.devcontainer/99b-lingvodoc-empty-template.sh` (gated on the same
  seed sentinel) if multiple plans start needing it.
