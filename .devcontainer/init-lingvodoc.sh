#!/bin/bash
# Lingvodoc DB seed (one-time) + extension prep + alembic upgrade (every start).
# Called at the end of init-services.sh (appended during image build) so
# PostgreSQL is guaranteed to be running by the time this executes.
#
# This recipe ALWAYS exits 0, even on failure. init-services.sh runs under
# `set -e`, so any non-zero exit aborts the whole init chain and breaks
# container entry. Failures are logged loudly; sentinels are only touched
# on actual success, so the next attach retries cleanly.
#
# Seed:
#   - Sentinel-gated, runs once per pgdata volume lifetime.
#   - psql invoked with ON_ERROR_STOP=1 so import failures actually abort
#     the seed (default psql behavior is log-and-continue, exit 0 — which
#     used to leave the sentinel touched on a partial/empty DB).
#
# pg_trgm extension:
#   - Required by alembic migration d15043d2cbd9_diacritic_agnostic_search.py
#     (gin_trgm_ops). The dump usually CREATE EXTENSION's it itself, but if
#     the dump didn't restore cleanly or the DB was created from scratch,
#     this CREATE EXTENSION IF NOT EXISTS makes alembic still work.
#
# Alembic:
#   - Runs every start (idempotent — no-op if at head).
#   - Skipped silently if venv isn't built yet (40-lingvodoc-venv.sh failed
#     or hasn't run for the first time yet).

SENTINEL=/var/lib/postgresql/data/.lingvodoc_seeded
DATA_DIR=/home/myrix/claude-code/lingvodoc/data
LINGVODOC_SRC=/home/myrix/claude-code/lingvodoc/workspace/lingvodoc
VENV=/home/myrix/.local/lingvodoc-venv

# --- Seed step (one-time) ---
if [ ! -f "$SENTINEL" ]; then
    latest=$(find "$DATA_DIR" -maxdepth 1 -name '*.sql.xz' -printf '%T@ %p\n' 2>/dev/null \
             | sort -n | tail -1 | cut -d' ' -f2-)

    if [ -n "$latest" ]; then
        echo "Seeding lingvodoc from $(basename "$latest")..."
        # `set -o pipefail` in this subshell makes the pipeline exit non-zero
        # if EITHER xzcat OR psql fails. ON_ERROR_STOP=1 makes psql exit
        # non-zero on the first SQL error (default behavior is log + continue,
        # which previously masked seed failures).
        if ( set -o pipefail; xzcat "$latest" | psql -U postgres -v ON_ERROR_STOP=1 lingvodoc ); then
            sudo touch "$SENTINEL"
            echo "Seeding complete."
        else
            echo "WARNING: seeding failed (sentinel NOT touched, will retry next attach)." >&2
        fi
    fi
fi

# --- Ensure pg_trgm extension exists (idempotent) ---
sudo -u postgres psql -d lingvodoc -c "CREATE EXTENSION IF NOT EXISTS pg_trgm" >/dev/null 2>&1 || \
    echo "WARNING: failed to ensure pg_trgm extension on lingvodoc DB" >&2

# --- Alembic upgrade (every start, idempotent) ---
# Skip silently if venv hasn't been built yet (40-lingvodoc-venv.sh may have
# bailed because Python 3.10 wasn't installed, or because the lingvodoc/ source
# tree wasn't bind-mounted yet). Don't gate on $SENTINEL — alembic should run
# even on an empty DB (creates schema from scratch).
if [ -x "$VENV/bin/alembic" ] && [ -d "$LINGVODOC_SRC" ]; then
    echo "Running alembic upgrade head..."
    if ! ( cd "$LINGVODOC_SRC" && "$VENV/bin/alembic" upgrade head ); then
        echo "WARNING: alembic upgrade failed; container entry NOT blocked. Investigate from inside." >&2
    fi
fi

exit 0
