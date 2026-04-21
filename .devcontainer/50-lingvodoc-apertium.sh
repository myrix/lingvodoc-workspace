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

RECIPE_VERSION=3  # bumped when patch set / recipe flow changes (see apply_local_patches)
APERTIUM_DIR=/opt/apertium
INSTALL_SCRIPT=/home/myrix/claude-code/lingvodoc/workspace/lingvodoc/aux_scripts/apertium_install.sh
HASH_FILE="$APERTIUM_DIR/.install_hash"

# -----------------------------------------------------------------------------
# Local patches to upstream parsers
# -----------------------------------------------------------------------------
#
# Rationale for putting patches HERE (this recipe) rather than in the generic
# apertium_install.sh: apertium_install.sh's conceptual role is "clone +
# configure + build + install parsers from upstream, unchanged." Project-
# specific workarounds for buggy upstream commits belong in the lingvodoc-
# level wrapper, which is this recipe. See
# plans/2026_04_20_apertium_install/rationale.md §Local patches for the full
# framing.
#
# Each patch is idempotent (skip if already applied) and re-runs the parser's
# make+make install after patching. The install script's prior pass will have
# partially built the parser (up to the failing step); the patch-and-rebuild
# just completes it.
#
# Every patch entry here is CONCEPTUALLY TEMPORARY but may LINGER INDEFINITELY.
# Future maintainers deciding whether to remove a patch need to know:
#   (a) what it does
#   (b) why it exists (the upstream bug)
#   (c) paths forward (upstream PR, fork, accept-as-permanent)
#   (d) enough detail that the decision can be made without rediscovering the
#       context from scratch.
# The comment block above each patch function MUST carry all of that. Keep it.

apply_kaz_rus_patch() {
    # -------------------------------------------------------------------------
    # apertium-kaz-rus: missing <def-attr n="a_kaz_verb"> in kaz-rus.t1x
    # -------------------------------------------------------------------------
    #
    # WHAT: insert a <def-attr n="a_kaz_verb"> declaration into
    # apertium-kaz-rus.kaz-rus.t1x (the kaz→rus transfer rules). The attribute
    # is REFERENCED at line 2733 of that file (via <clip part="a_kaz_verb"/>)
    # but never DEFINED there. Upstream's apertium-preprocess-transfer refuses
    # to compile the file, breaking the entire kaz-rus parser build chain:
    #
    #   Error at line 2749, column 1: Undefined attr-item a_kaz_verb.
    #   make: *** [Makefile:850: kaz-rus.t1x.bin] Error 1
    #
    # WHY IT EXISTS (upstream context, 2026-04):
    # Commit apertium/apertium-kaz-rus@5c15160 ("Aliya rule change and add")
    # added the reference to a_kaz_verb in kaz-rus.t1x without adding the
    # matching <def-attr>. The same attribute IS correctly defined in the
    # sister file apertium-kaz-rus.rus-kaz.t1x (line 668). The fix here mirrors
    # that sister-file definition verbatim.
    #
    #   <def-attr n="a_kaz_verb">
    #     <attr-item tags="v.tv"/>
    #     <attr-item tags="v.iv"/>
    #   </def-attr>
    #
    # Insertion point: inside <section-def-attrs>, after the a_kaz_perspron
    # block (to mirror rus-kaz.t1x's section ordering).
    #
    # Upstream repo: https://github.com/apertium/apertium-kaz-rus
    # Current HEAD as of 2026-04-20: 36ce921 "Aliya add words and rules 1710"
    # (the breaking commit 5c15160 is older but not reverted).
    #
    # PATHS FORWARD (decision deferred — see plans/2026_04_20_apertium_install/
    # rationale.md §Local patches for the full discussion):
    #
    # 1. Submit upstream PR at apertium/apertium-kaz-rus. Right thing long-
    #    term, but we currently lack the parser-development context to
    #    authoritatively greenlight the fix. The code change IS trivial and
    #    matches the sister file, but we'd be guessing about semantic
    #    correctness (v.tv + v.iv may or may not be the complete set for this
    #    attribute's role in the kaz→rus transfer rules).
    #
    # 2. Fork apertium-kaz-rus, carry the fix on a lingvodoc branch, point
    #    apertium_install.sh's clone URL at the fork. Lowest-complexity "we
    #    don't lose the fix" option, but introduces a fork to maintain.
    #
    # 3. Local patch in this recipe (current choice). Zero fork overhead.
    #    Cost: every time apertium_install.sh's default parser list adds a
    #    new parser, or kaz-rus gets a new upstream fix, we manually verify
    #    this patch still applies cleanly.
    #
    # 4. Accept indefinitely. Treat this function as permanent project state.
    #    If upstream eventually fixes it, the idempotent check (look for
    #    the def-attr already present) silently no-ops and we can GC the
    #    function at our leisure.
    #
    # WHEN TO REVISIT:
    # - Anyone on the project gains apertium parser-development experience
    #   and wants to own the upstream PR → go with (1).
    # - The patch fails to apply cleanly on a fresh clone (upstream moved
    #   the insertion anchor) → forced decision point.
    # - Discovery that our fix is semantically wrong (translations misbehave
    #   in a way traceable back to this attr's definition) → revisit the
    #   tags="v.tv" / tags="v.iv" choice.
    # - /opt/apertium/apertium-kaz-rus git log shows upstream added matching
    #   def-attr or reverted the breaking commit → patch becomes a no-op via
    #   idempotent check; safe to remove at any time after that.
    # -------------------------------------------------------------------------
    local t1x="$APERTIUM_DIR/apertium-kaz-rus/apertium-kaz-rus.kaz-rus.t1x"
    [ -f "$t1x" ] || return 0

    # Idempotent: skip if patch already applied (either by our prior run or
    # by upstream fixing the bug and our `git pull` picking up the fix).
    if sudo grep -q '<def-attr n="a_kaz_verb"' "$t1x"; then
        return 0
    fi

    echo "50-lingvodoc-apertium.sh: patching apertium-kaz-rus.kaz-rus.t1x (missing a_kaz_verb def)..."
    sudo python3 <<'PYEOF'
import re, sys
path = "/opt/apertium/apertium-kaz-rus/apertium-kaz-rus.kaz-rus.t1x"
new_def = (
    '    <def-attr n="a_kaz_verb">\n'
    '      <attr-item tags="v.tv"/>\n'
    '      <attr-item tags="v.iv"/>\n'
    '    </def-attr>\n'
)
with open(path) as f:
    lines = f.readlines()
# Anchor: insert after the </def-attr> that closes a_kaz_perspron.
for i, line in enumerate(lines):
    if 'a_kaz_perspron' in line:
        for j in range(i, min(i + 15, len(lines))):
            if '</def-attr>' in lines[j]:
                lines.insert(j + 1, new_def)
                with open(path, 'w') as f:
                    f.writelines(lines)
                sys.exit(0)
sys.exit("anchor 'a_kaz_perspron' not found — upstream moved; patch needs update")
PYEOF

    # Re-invoke apertium_install.sh for just this parser to redo the full
    # canonical sequence (git pull → autogen → configure → make → make install)
    # against the patched source. Single source of truth — no inline
    # duplication of the per-parser build flow.
    #
    # Single-parser invocation makes the exit code meaningful: the script's
    # for-loop iterates once, and bash's script exit = last-executed command
    # exit. On success, popd runs last (exit 0). On failure, the && chain
    # breaks at the failing step and propagates that step's non-zero exit.
    # Multi-parser invocation has the opposite property (per-parser failures
    # are silently swallowed when the LAST parser succeeds), which is exactly
    # why we don't trust the outer install run's status to know per-parser
    # state. Single-parser is reliable.
    #
    # Return-code check is therefore meaningful here. Surface failures loudly.
    echo "50-lingvodoc-apertium.sh: rebuilding apertium-kaz-rus post-patch via install script..."
    sudo env HOME="$HOME" \
        "$INSTALL_SCRIPT" --prefix="$HOME/.local" "$APERTIUM_DIR" apertium-kaz-rus \
        2>&1 | tail -5
    local rebuild_status=${PIPESTATUS[0]}
    if [ "$rebuild_status" != "0" ]; then
        echo "50-lingvodoc-apertium.sh: WARNING — apertium-kaz-rus rebuild after patch failed (exit $rebuild_status). Common causes: (a) upstream churned the .t1x file and git-pull hit a merge conflict against the local patch — investigate; the bug may have been fixed upstream (re-evaluate this patch fn) or the file may have been refactored (patch fn anchor needs update). (b) New deps emerged that the install script's apt list doesn't cover. Inspect the run log." >&2
    fi
}

apply_local_patches() {
    # Central dispatch point for per-parser patches. Kept as a loop so adding
    # a new patch is a matter of appending a `apply_XYZ_patch` call below +
    # writing the function above with the required context block.
    apply_kaz_rus_patch
}
# -----------------------------------------------------------------------------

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

# Ensure /opt/apertium exists (root-owned, conventional for /opt).
# The named volume is created empty with root ownership on first attach;
# mkdir below is a no-op if the dir already exists.
if [ ! -d "$APERTIUM_DIR" ]; then
    sudo mkdir -p "$APERTIUM_DIR" || { echo "50-lingvodoc-apertium.sh: mkdir $APERTIUM_DIR failed" >&2; exit 0; }
fi

echo "50-lingvodoc-apertium.sh: installing / updating Apertium parsers at $APERTIUM_DIR (this takes a while on first run)..."

# Run install under sudo with HOME explicitly preserved so the --prefix
# still points at the invoking user's ~/.local (not /root/.local). Without
# sudo, git clone / build into the root-owned /opt/apertium would fail;
# with plain sudo, HOME silently flips to /root and the prefix lands in the
# wrong place. `sudo env HOME=...` is the narrow fix. Subshell + set -e
# so failure short-circuits; exit status captured, not propagated.
(
    set -e
    sudo env HOME="$HOME" "$INSTALL_SCRIPT" --prefix="$HOME/.local" "$APERTIUM_DIR"
)
status=$?

if [ "$status" = "0" ]; then
    # Apply project-specific patches to upstream parser sources (only after a
    # clean install-script pass; if install itself failed, don't compound
    # errors). Each patch fn is idempotent and rebuilds its parser.
    apply_local_patches
    echo "$NEW_HASH" > "$HASH_FILE"
    echo "50-lingvodoc-apertium.sh: parsers ready."
else
    echo "50-lingvodoc-apertium.sh: WARNING — install failed (exit $status); state unchanged, no hash written. Next attach will retry. Container entry NOT blocked." >&2
fi

exit 0
