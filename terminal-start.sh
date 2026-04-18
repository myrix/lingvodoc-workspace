#!/bin/bash
# Launch Claude Code (default) or a shell (--shell) in this project's dev container.
# Works from host (brings container up + exec's in) OR inside the container
# (dispatches directly). Alias in your host ~/.bashrc can simply point here:
#   alias claude-<project>='/path/to/workspace/terminal-start.sh'
#
# Host-vs-container detection uses the DEVCONTAINER env var — the base image's
# Dockerfile sets `ENV DEVCONTAINER=true`. If that ENV is ever dropped, this
# script would re-enter `docker compose up` even while already inside the
# container; keep the ENV intact.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PROJECT_DIR=$(basename "$(dirname "$SCRIPT_DIR")")   # workspace's parent = project name

if [ -z "${DEVCONTAINER:-}" ]; then
    # Host side — bring up the container, re-exec self inside.
    cd "$SCRIPT_DIR/.devcontainer"
    # Permit container X clients to reach the host X server. Silent if DISPLAY
    # unset or xhost not installed; safe to run repeatedly (idempotent).
    if [ -n "${DISPLAY:-}" ]; then
        xhost +local: >/dev/null 2>&1 || true
    fi
    HOST_UID=$(id -u) HOST_GID=$(id -g) docker compose up -d
    exec docker compose exec \
        --workdir "/home/myrix/claude-code/$PROJECT_DIR/workspace" \
        claude "/home/myrix/claude-code/$PROJECT_DIR/workspace/terminal-start.sh" "$@"
fi

# Container side. Run init-services.sh before launching the shell/claude.
# Plain `docker compose up -d` + `docker compose exec` does NOT trigger
# anything that starts the container's services — that's a VS Code
# devcontainer feature (postStartCommand). Without this explicit call,
# projects with services (postgres/redis via init.d recipes) come up as
# dead in terminal-launched containers. init-services.sh is idempotent
# (marker on /run tmpfs gates re-entry within a container lifetime), so
# repeat invocations on an already-initialized container are cheap no-ops.
/usr/local/bin/init-services.sh

if [ "${1:-}" = "--shell" ]; then
    shift
    exec zsh "$@"
else
    exec claude --dangerously-skip-permissions "$@"
fi
