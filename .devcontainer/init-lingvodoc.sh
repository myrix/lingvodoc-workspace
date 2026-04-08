#!/bin/bash
set -o pipefail

# One-time DB seeding from the latest *.sql.xz in the data bind-mount.
# Called at the end of init-services.sh (appended during image build) so
# PostgreSQL is guaranteed to be running by the time this executes.
#
# The sentinel lives on the lingvodoc-pgdata named volume so it survives
# container restarts but disappears when the volume is wiped (fresh setup).

SENTINEL=/var/lib/postgresql/data/.lingvodoc_seeded
DATA_DIR=/home/myrix/claude-code/lingvodoc/data

[ -f "$SENTINEL" ] && exit 0

latest=$(find "$DATA_DIR" -maxdepth 1 -name '*.sql.xz' -printf '%T@ %p\n' 2>/dev/null \
         | sort -n | tail -1 | cut -d' ' -f2-)

[ -z "$latest" ] && exit 0

echo "Seeding lingvodoc from $(basename "$latest")..."
if xzcat "$latest" | psql -U postgres lingvodoc; then
    sudo touch "$SENTINEL"
    echo "Seeding complete."
else
    echo "WARNING: seeding failed; will retry on next attach." >&2
fi
