#!/bin/bash
# Idempotent Apertium parser install for lingvodoc.
#
# Clones + builds the per-language Apertium parser trees under
# /opt/apertium/ (lingvodoc-apertium named volume). The backend reads
# parser data directly via `apertium -d /opt/apertium/apertium-<lang>`,
# so what matters here is the built data files in each parser subtree —
# `make install` artifacts are vestigial and go to $HOME/.local via
# apertium_install.sh's --prefix flag.
#
# Hash-gated: hash inputs = apertium_install.sh contents (catches parser-
# list / flow changes) + a RECIPE_VERSION constant (bump to force reinstall
# without touching the script). Sentinel at /opt/apertium/.install_hash.
# When the hash matches, this recipe is a sub-second no-op.
#
# First run clones + builds 16 parsers → 30–60 min wall. Always exits 0
# so a failed install doesn't block container entry (re-tries on next
# attach).
#
# See plans/2026_04_20_apertium_install/plan.md (Chunk 3) for the design;
# rationale.md for the data-path / prefix / volume reasoning.

RECIPE_VERSION=1
APERTIUM_DIR=/opt/apertium
INSTALL_SCRIPT=/home/myrix/claude-code/lingvodoc/workspace/lingvodoc/aux_scripts/apertium_install.sh
HASH_FILE="$APERTIUM_DIR/.install_hash"

[ -f "$INSTALL_SCRIPT" ] || {
    echo "50-lingvodoc-apertium.sh: install script not found at $INSTALL_SCRIPT, skipping" >&2
    exit 0
}
command -v apertium >/dev/null 2>&1 || {
    echo "50-lingvodoc-apertium.sh: apertium binary missing (Dockerfile apt-install didn't run?), skipping" >&2
    exit 0
}

NEW_HASH=$(
    { echo "recipe_version=$RECIPE_VERSION"; cat "$INSTALL_SCRIPT"; } | sha256sum | awk '{print $1}'
)

if [ -d "$APERTIUM_DIR" ] && [ -f "$HASH_FILE" ] && [ "$(cat "$HASH_FILE")" = "$NEW_HASH" ]; then
    # Up to date — fast no-op.
    exit 0
fi

# Ensure /opt/apertium exists and is writable by the current user.
# The named volume is created empty with root ownership on first attach;
# take ownership so the install script can clone into it.
if [ ! -d "$APERTIUM_DIR" ]; then
    sudo mkdir -p "$APERTIUM_DIR" || { echo "50-lingvodoc-apertium.sh: mkdir $APERTIUM_DIR failed" >&2; exit 0; }
fi
if [ ! -w "$APERTIUM_DIR" ]; then
    sudo chown "$(id -u):$(id -g)" "$APERTIUM_DIR" || {
        echo "50-lingvodoc-apertium.sh: chown $APERTIUM_DIR failed" >&2; exit 0
    }
fi

echo "50-lingvodoc-apertium.sh: installing / updating Apertium parsers at $APERTIUM_DIR (this takes a while on first run)..."

# Run install in a subshell with `set -e` so any failure stops the install
# sequence cleanly. Capture exit status; don't propagate to init-services.sh.
# --prefix=$HOME/.local routes per-parser driver stubs to user-writable
# space so we don't need root for `make install`.
(
    set -e
    "$INSTALL_SCRIPT" --prefix="$HOME/.local" "$APERTIUM_DIR"
)
status=$?

if [ "$status" = "0" ]; then
    echo "$NEW_HASH" > "$HASH_FILE"
    echo "50-lingvodoc-apertium.sh: parsers ready."
else
    echo "50-lingvodoc-apertium.sh: WARNING — install failed (exit $status); state unchanged, no hash written. Next attach will retry. Container entry NOT blocked." >&2
fi

exit 0
