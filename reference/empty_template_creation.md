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

## Automatic creation (default)

`lingvodoc_empty_template` is created automatically by
`.devcontainer/init-lingvodoc.sh` immediately after `lingvodoc_template`,
on the same one-shot seed-sentinel trigger. The two templates are
always paired and consistent (identical schema state, same
`alembic_version` row). No manual setup needed in fresh containers.

If both templates need to be regenerated (dump file in `data/` was
updated, or schema drift suspected): drop the seed sentinel and re-run
the init recipe — both templates are re-created together.

## Manual setup (recovery / non-container environments)

For environments without the init recipe, or for recovering an
empty-template-only loss without re-seeding the whole stack, run
the steps below by hand. They mirror what the init recipe does.

```bash
# 1. Clone the seeded template into a writable working copy:
sudo -u postgres psql -c "
  CREATE DATABASE lingvodoc_empty_template TEMPLATE lingvodoc_template;"

# 2. Capture the alembic version from the working copy (the same row
#    that's about to be truncated — capture BEFORE the truncate so we
#    know what schema state we're preserving). This is the source
#    template's schema-version, not necessarily the live lingvodoc's:
ALEMBIC_VERSION=$(sudo -u postgres psql -d lingvodoc_empty_template -tAc \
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

# 4. Restore the alembic_version row, claiming the same schema state
#    the source template was at. This makes future per-clone
#    "alembic upgrade head" correctly apply only the migrations that
#    have happened since the template was seeded — not skip them
#    (which would happen if we falsely claimed schema-at-head) and
#    not re-apply all migrations (which would happen if alembic_version
#    were empty):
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

Note on the alembic_version subtlety: `lingvodoc_template` and live
`lingvodoc` may not share the same alembic-version. The seeded template
is at whatever version the dump captured (typically older — the dump
file lives in `data/` and gets refreshed only occasionally); the live
DB is at whatever the most recently-deployed branch's head is. Capture
the version from the **template's schema state** (i.e., the freshly-
cloned working copy from step 1), NOT from the live `lingvodoc` —
otherwise you'll claim a schema state the empty template doesn't
actually have.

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
