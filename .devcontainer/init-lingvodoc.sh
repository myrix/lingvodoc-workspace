#!/bin/bash
# Lingvodoc DB seed (one-time) + lingvodoc_template snapshot (one-time,
# pre-alembic) + alembic upgrade (every start, post-seed).
# Called at the end of init-services.sh (appended during image build) so
# PostgreSQL is guaranteed to be running by the time this executes.
#
# This recipe ALWAYS exits 0, even on failure. init-services.sh runs under
# `set -e`, so any non-zero exit aborts the whole init chain and breaks
# container entry. Failures are logged loudly; sentinels are only touched
# on actual success, so the next attach retries cleanly. Container stays
# reachable for diagnosis even with broken DB state.
#
# Seed:
#   - Sentinel-gated, runs once per pgdata volume lifetime.
#   - psql invoked with ON_ERROR_STOP=1 + pipefail so import failures
#     actually abort the seed (default psql behavior is log-and-continue,
#     exit 0 — which used to leave the sentinel touched on a partial/empty
#     DB).
#
# Template snapshot (lingvodoc_template):
#   - Created once, immediately after a successful seed, before alembic.
#   - Deliberately captures PRE-alembic dump state. Per-stack reset then
#     uses `CREATE DATABASE lingvodoc_<stack> TEMPLATE lingvodoc_template`
#     followed by that stack's own `alembic upgrade head` — so each stack
#     lands at the alembic head matching its own backend source tip.
#   - Frozen at dump state; refreshed only when the dump is updated (via
#     sentinel re-trigger). Deliberate choice over every-start regeneration.
#
# Alembic:
#   - Runs every start, BUT only if the seed sentinel exists. Hard
#     requirement: a valid DB state must come from the dump. Running
#     alembic on an empty DB creates the schema from scratch, producing
#     a "looks-OK" empty DB that masks the real problem (missing dump,
#     broken import, etc.). Refusing to run forces explicit diagnosis.
#   - Idempotent — no-op if at head.
#   - Skipped silently if venv isn't built yet (40-lingvodoc-venv.sh
#     failed or hasn't run yet).

# Sentinel at the volume root, NOT inside /16/main. Two reasons:
#   - /var/lib/postgresql/16/main is mode 700 (postgres-only); the recipe
#     runs as myrix, which can't even stat files under that path. A sentinel
#     there would always appear missing → seed re-runs every attach.
#   - PG version-agnostic: survives a future 16→17 cluster move without
#     orphaning the sentinel inside an old version subdir.
# Trade-off: if someone wipes /16/main without wiping the volume, the
# sentinel persists and seed won't re-run. Niche manual-recovery case.
SENTINEL=/var/lib/postgresql/.lingvodoc_seeded
DATA_DIR=/home/myrix/claude-code/lingvodoc/data
LINGVODOC_SRC=/home/myrix/claude-code/lingvodoc/workspace/lingvodoc
VENV=/home/myrix/.local/lingvodoc-venv

# --- Seed step (one-time) ---
if [ ! -f "$SENTINEL" ]; then
    latest=$(find "$DATA_DIR" -maxdepth 1 -name '*.sql.xz' -printf '%T@ %p\n' 2>/dev/null \
             | sort -n | tail -1 | cut -d' ' -f2-)

    if [ -n "$latest" ]; then
        echo "Seeding lingvodoc from $(basename "$latest")..."
        # `set -o pipefail` makes the pipeline exit non-zero if EITHER xzcat
        # OR psql fails. ON_ERROR_STOP=1 makes psql exit non-zero on the first
        # SQL error (default is log + continue, which previously masked seed
        # failures and left the sentinel falsely touched).
        if ( set -o pipefail; xzcat "$latest" | psql -U postgres -v ON_ERROR_STOP=1 lingvodoc ); then
            sudo touch "$SENTINEL"
            echo "Seeding complete."

            # --- Test-password reset (dev convenience, baked into template) ---
            # Reset bcrypt hashes for the canonical test users (admin "modis"
            # uid=1, standard "julianor" uid=5, deactivated "test" uid=141)
            # to the shared dev password documented in
            # reference/dev_mode_host.md. Lets every per-stack clone of
            # lingvodoc_template come up immediately ready for authenticated
            # tests + manual smokes without per-clone manual reset. Production
            # deploys never use this template (they restore from the raw dump
            # directly), so dev-only convention is safe to bake in.
            echo "Resetting test passwords for users 1, 5, 141..."
            sudo -u postgres psql -c "UPDATE passhash SET hash = '\$2a\$12\$tNxWXqi4Puyc5RX77Vqtpu31h1riDWpTtqCjN1hZFtXalKGzPv3fa' WHERE user_id IN (1, 5, 141);" lingvodoc

            # --- Template snapshot (one-time, pre-alembic) ---
            # Clone the fresh-seeded lingvodoc into lingvodoc_template before
            # alembic runs on lingvodoc itself. Template captures dump state
            # so each stack's own alembic run (against its own cloned copy)
            # lands at the alembic head of that stack's backend tip.
            # If template already exists (shouldn't on first seed, but defensive),
            # drop and recreate so template matches this fresh seed.
            if sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='lingvodoc_template'" | grep -q 1; then
                echo "lingvodoc_template already exists; recreating to match fresh seed..."
                sudo -u postgres psql -c "UPDATE pg_database SET datistemplate=false, datallowconn=true WHERE datname='lingvodoc_template';"
                sudo -u postgres psql -c "DROP DATABASE lingvodoc_template;"
            fi
            echo "Creating lingvodoc_template from fresh-seeded lingvodoc..."
            # CREATE DATABASE TEMPLATE requires no other connections to source.
            # Defensively terminate any stragglers (from the seed pipeline,
            # autovacuum, etc.). At fresh container start, there shouldn't be
            # any user connections — pserve hasn't started yet.
            sudo -u postgres psql -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='lingvodoc' AND pid <> pg_backend_pid();" >/dev/null
            if sudo -u postgres psql -c "CREATE DATABASE lingvodoc_template TEMPLATE lingvodoc;"; then
                sudo -u postgres psql -c "UPDATE pg_database SET datistemplate=true, datallowconn=false WHERE datname='lingvodoc_template';"
                echo "lingvodoc_template created."
            else
                echo "WARNING: lingvodoc_template creation failed; stack isolation won't work until fixed." >&2
            fi
        else
            echo "WARNING: seeding failed (sentinel NOT touched, will retry next attach)." >&2
        fi
    else
        echo "WARNING: no *.sql.xz dump found in $DATA_DIR; skipping seed." >&2
    fi
fi

# --- Alembic upgrade (every start; gated on a successful seed) ---
if [ ! -f "$SENTINEL" ]; then
    echo "Skipping alembic upgrade: DB not seeded (no sentinel). Fix seed first." >&2
elif [ ! -x "$VENV/bin/alembic" ] || [ ! -d "$LINGVODOC_SRC" ]; then
    : # Silent skip — venv not built yet (40-lingvodoc-venv.sh hasn't run).
else
    echo "Running alembic upgrade head..."
    if ! ( cd "$LINGVODOC_SRC" && "$VENV/bin/alembic" upgrade head ); then
        echo "WARNING: alembic upgrade failed; container entry NOT blocked. Investigate from inside." >&2
    fi
fi

exit 0
