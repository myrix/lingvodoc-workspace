#!/bin/bash
# Pushes all working copies under workspace/ to their bare exchange repos.
# Called from the in-container Stop hook (via project-local settings).
set -e
PROJECT="${PROJECT:?PROJECT env var required}"
WORKSPACE="$HOME/claude-code/$PROJECT/workspace"
EXCHANGE="$HOME/claude-code/$PROJECT/exchange"

for repo_dir in "$WORKSPACE"/*/; do
    repo=$(basename "$repo_dir")
    [ -d "$repo_dir/.git" ] || continue
    [ -d "$EXCHANGE/$repo.git" ] || continue
    (cd "$repo_dir" && git push exchange --all 2>&1 | sed "s|^|[$repo] |") || true
done

# Workspace meta-repo
if [ -d "$WORKSPACE/.git" ] && [ -d "$EXCHANGE/_workspace_.git" ]; then
    (cd "$WORKSPACE" && git push exchange --all 2>&1 | sed "s|^|[workspace] |") || true
fi
