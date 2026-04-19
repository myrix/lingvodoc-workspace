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

    # --- Host-IDE bridge setup ---
    # Resolve the project's Docker-bridge gateway IP (host's IP on our
    # compose network). We use it for two things:
    #   1. CLAUDE_CODE_IDE_HOST_OVERRIDE passed into the container via `exec
    #      -e` so container-side Claude connects to host-side IDE plugins via
    #      this IP instead of the default 127.0.0.1 from the lockfile.
    #   2. bind= address for per-port socat forwarders that relay host's
    #      127.0.0.1:<port> services onto the bridge interface — needed for
    #      IDE plugins that bind 127.0.0.1 specifically. Plugins that bind
    #      0.0.0.0 (e.g., JetBrains PyCharm) are already reachable on the
    #      bridge gateway directly; socat's bind fails "address already in
    #      use" but that's harmless (port is already accessible).
    # Convention: IDE(s) must be launched on host BEFORE this script.
    # IDE restart during a session requires re-running this script.
    # See plans/2026_04_19_ide_bypass/ for the full design.
    NETWORK_NAME="claude-${PROJECT_DIR}_default"
    GW_IP=$(docker network inspect "$NETWORK_NAME" -f '{{(index .IPAM.Config 0).Gateway}}' 2>/dev/null || true)

    if [ -n "$GW_IP" ] && command -v socat >/dev/null 2>&1 && command -v systemd-run >/dev/null 2>&1; then
        # Stop prior bypass socats (each invocation flushes old state).
        systemctl --user stop 'claude-ide-bypass-*.service' 2>/dev/null || true
        # Start one forwarder per active lockfile. Filename encodes the port.
        for lockfile in "$HOME"/.claude/ide/*.lock; do
            [ -f "$lockfile" ] || continue
            port=$(basename "$lockfile" .lock)
            [[ "$port" =~ ^[0-9]+$ ]] || continue
            systemd-run --user --unit="claude-ide-bypass-${port}" --collect \
                socat "TCP-LISTEN:${port},bind=${GW_IP},reuseaddr,fork" "TCP:127.0.0.1:${port}" \
                >/dev/null 2>&1 || true
        done
    fi
    # --- end host-IDE bridge ---

    # Pass GW_IP into the container session as the IDE host override
    # (only if we resolved it; otherwise exec without the env).
    if [ -n "$GW_IP" ]; then
        exec docker compose exec -e "CLAUDE_CODE_IDE_HOST_OVERRIDE=$GW_IP" \
            --workdir "/home/myrix/claude-code/$PROJECT_DIR/workspace" \
            claude "/home/myrix/claude-code/$PROJECT_DIR/workspace/terminal-start.sh" "$@"
    else
        exec docker compose exec \
            --workdir "/home/myrix/claude-code/$PROJECT_DIR/workspace" \
            claude "/home/myrix/claude-code/$PROJECT_DIR/workspace/terminal-start.sh" "$@"
    fi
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

# --- Host-IDE lockfile PID substitution ---
# Claude CLI deletes lockfiles whose "pid" field isn't alive in the current
# PID namespace. Host-side IDE plugins (PyCharm, IDEA, WebStorm) write
# lockfiles with *host* PIDs, invisible to the container's isolated PID
# namespace — Claude treats them as stale and removes them at startup. To
# preserve them, spawn throwaway "sleep infinity" processes here and
# rewrite each stale lockfile's "pid" field to point at a container-alive
# dummy. Connection data (port, authToken, transport) stays unchanged, so
# Claude still reaches the real plugin via the bridge-gateway override.
# Preferred over `pid: host` (which would expose env vars of host processes
# to in-container code). See plans/2026_04_19_ide_bypass/ for full design.
DUMMY_PIDS=()
cleanup_dummies() {
    for p in "${DUMMY_PIDS[@]}"; do
        kill "$p" 2>/dev/null || true
    done
}
trap cleanup_dummies EXIT

if command -v jq >/dev/null 2>&1; then
    for lockfile in "$HOME"/.claude/ide/*.lock; do
        [ -f "$lockfile" ] || continue
        original_pid=$(jq -r '.pid // empty' "$lockfile" 2>/dev/null) || continue
        [[ "$original_pid" =~ ^[0-9]+$ ]] || continue
        # Already alive in container's namespace (e.g., in-container VS Code
        # extension) — leave untouched.
        kill -0 "$original_pid" 2>/dev/null && continue

        sleep infinity &
        dummy_pid=$!
        DUMMY_PIDS+=("$dummy_pid")

        tmp=$(mktemp)
        if jq --argjson p "$dummy_pid" '.pid = $p' "$lockfile" > "$tmp" 2>/dev/null; then
            mv "$tmp" "$lockfile"
        else
            rm -f "$tmp"
        fi
    done
fi
# --- end PID substitution ---

# Note: can't use `exec` here because the EXIT trap must fire after claude
# (or the shell) exits to clean up the dummy processes.
#
# `--ide` auto-connects on startup to an IDE lockfile whose workspaceFolders
# matches the current cwd. Unrelated lockfiles (other projects open elsewhere
# on host) are filtered out by Claude automatically. Verified empirically
# 2026-04-19 with a synthetic non-matching lockfile: auto-connected to the
# matching one and reported the other as "workspace does not match cwd".
# If this filtering ever changes upstream, we'd revisit — see
# plans/2026_04_19_ide_bypass/rationale.md "Stability risks" section.
if [ "${1:-}" = "--shell" ]; then
    shift
    zsh "$@"
else
    claude --ide --dangerously-skip-permissions "$@"
fi
