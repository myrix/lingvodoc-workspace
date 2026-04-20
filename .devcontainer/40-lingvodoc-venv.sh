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
# This recipe ALWAYS exits 0, even on install failure. init-services.sh runs
# under `set -e`, so any non-zero exit aborts the whole init chain and breaks
# container entry. Failures are logged loudly and the success-hash is NOT
# written, so the next attach retries cleanly — but the container is reachable
# in the meantime, which is essential for diagnosis.
#
# See plans/2026_04_20_test_suite_revival/plan.md (Chunk 1) for the design;
# rationale.md for why init.d recipe over Dockerfile or manual setup.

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

# Combined hash of inputs that affect the venv. Including setup.py catches
# the rare case where setup.py's install_requires changes.
NEW_HASH=$(cat "$REQ1" "$REQ2" "$SETUP" | sha256sum | awk '{print $1}')

if [ -d "$VENV" ] && [ -f "$HASH_FILE" ] && [ "$(cat "$HASH_FILE")" = "$NEW_HASH" ]; then
    # Up to date — fast no-op.
    exit 0
fi

if [ ! -d "$VENV" ]; then
    echo "40-lingvodoc-venv.sh: creating venv at $VENV..."
    python3.10 -m venv "$VENV" || {
        echo "40-lingvodoc-venv.sh: WARNING — venv creation failed; skipping deps install." >&2
        exit 0
    }
fi

echo "40-lingvodoc-venv.sh: installing / updating backend deps (this takes a while on first run)..."

# Run install in a subshell with `set -e` so any failure stops the install
# sequence cleanly. Capture exit status; don't propagate to init-services.sh.
#
# setuptools<46 is required for zope.interface==4.3.2 (uses removed `Feature`
# class; removed in setuptools 46 / Mar 2020). Matches the user's working host
# venv setuptools 45.3.0. setuptools 45.x also still supports `use_2to3`,
# which is needed by anyjson==0.3.3 (removed in setuptools 58 / Sept 2021).
# pip pinned <24 for the same era of behavior.
(
    set -e
    "$VENV/bin/pip" install --upgrade 'pip>=23,<24' wheel >/dev/null
    "$VENV/bin/pip" install 'setuptools<46' >/dev/null
    "$VENV/bin/pip" install -r "$REQ1"
    "$VENV/bin/pip" install -r "$REQ2"
    cd "$LINGVODOC_SRC" && "$VENV/bin/python" setup.py develop
)
status=$?

if [ "$status" = "0" ]; then
    echo "$NEW_HASH" > "$HASH_FILE"
    echo "40-lingvodoc-venv.sh: venv ready."
else
    echo "40-lingvodoc-venv.sh: WARNING — install failed (exit $status); venv state unchanged, no hash written. Next attach will retry. Container entry NOT blocked." >&2
fi

exit 0
