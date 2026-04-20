#!/bin/bash
# Idempotent backend dev venv setup for lingvodoc.
#
# Creates / refreshes ~/.local/lingvodoc-venv (Python 3.10) with the backend's
# pip requirements installed, plus the lingvodoc package in develop mode.
#
# Hash-gated: if neither requirements file has changed since the last successful
# install, this is a fast no-op (skip pip entirely). First run on a fresh volume
# takes 5–10 min (matplotlib / numpy compile time dominates).
#
# See plans/2026_04_20_test_suite_revival/plan.md (Chunk 1) for the design;
# rationale.md for why init.d recipe over Dockerfile or manual setup.

set -o pipefail

LINGVODOC_SRC=/home/myrix/claude-code/lingvodoc/workspace/lingvodoc
VENV=/home/myrix/.local/lingvodoc-venv
HASH_FILE="$VENV/.requirements_hash"

[ -d "$LINGVODOC_SRC" ] || exit 0
command -v python3.10 >/dev/null || { echo "40-lingvodoc-venv.sh: python3.10 missing, skipping" >&2; exit 0; }

REQ1="$LINGVODOC_SRC/server-requirements-1.txt"
REQ2="$LINGVODOC_SRC/server-requirements-final.txt"
SETUP="$LINGVODOC_SRC/setup.py"

[ -f "$REQ1" ] && [ -f "$REQ2" ] && [ -f "$SETUP" ] || {
    echo "40-lingvodoc-venv.sh: requirements / setup.py missing, skipping" >&2
    exit 0
}

# Compute combined hash of inputs that affect the venv. Including setup.py
# catches the rare case where setup.py's install_requires changes.
NEW_HASH=$(cat "$REQ1" "$REQ2" "$SETUP" | sha256sum | awk '{print $1}')

if [ -d "$VENV" ] && [ -f "$HASH_FILE" ] && [ "$(cat "$HASH_FILE")" = "$NEW_HASH" ]; then
    # Up to date — nothing to do.
    exit 0
fi

if [ ! -d "$VENV" ]; then
    echo "40-lingvodoc-venv.sh: creating venv at $VENV..."
    python3.10 -m venv "$VENV"
fi

echo "40-lingvodoc-venv.sh: installing / updating backend deps (this takes a while on first run)..."

# Bail and DO NOT touch the hash file if anything below fails — that way the
# next attach retries cleanly instead of pretending everything's fine.
# (The pre-Sept-2021 setuptools pin lets old packages like anyjson, which use
#  the dropped `use_2to3`, install successfully; matches the user's working
#  host venv: pip 23.x + setuptools 45.x.)
set -e
"$VENV/bin/pip" install --upgrade 'pip>=23,<24' wheel >/dev/null
"$VENV/bin/pip" install 'setuptools<58' >/dev/null
"$VENV/bin/pip" install -r "$REQ1"
"$VENV/bin/pip" install -r "$REQ2"
( cd "$LINGVODOC_SRC" && "$VENV/bin/python" setup.py develop )
set +e

echo "$NEW_HASH" > "$HASH_FILE"
echo "40-lingvodoc-venv.sh: venv ready."
