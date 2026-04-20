#!/bin/bash
set -o pipefail

# Lingvodoc DB seed (one-time) + alembic upgrade (every start).
# Called at the end of init-services.sh (appended during image build) so
# PostgreSQL is guaranteed to be running by the time this executes.
#
# The seed sentinel lives on the lingvodoc-pgdata named volume so it survives
# container restarts but disappears when the volume is wiped (fresh setup).
#
# Alembic upgrade runs every start so backend code edits that introduce new
# migrations get applied without needing to wipe the DB. No-op when schema
# already matches head.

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
        if xzcat "$latest" | psql -U postgres lingvodoc; then
            sudo touch "$SENTINEL"
            echo "Seeding complete."
        else
            echo "WARNING: seeding failed; will retry on next attach." >&2
        fi
    fi
fi

# --- Alembic upgrade (every start, idempotent) ---
# Skip silently if venv hasn't been built yet (40-lingvodoc-venv.sh may have
# bailed because Python 3.10 wasn't installed, or because the lingvodoc/ source
# tree wasn't bind-mounted yet).
if [ -x "$VENV/bin/alembic" ] && [ -d "$LINGVODOC_SRC" ] && [ -f "$SENTINEL" ]; then
    echo "Running alembic upgrade head..."
    ( cd "$LINGVODOC_SRC" && "$VENV/bin/alembic" upgrade head )
fi
