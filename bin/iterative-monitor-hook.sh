#!/bin/bash
# iterative-monitor-hook.sh — surface iterative-monitor regression/recovery
# alerts into Claude's context. Registered on UserPromptSubmit, PostToolUse,
# and Stop hooks via this project's .claude/settings.json (project-scoped —
# fires only when working in lingvodoc).
#
# Behavior: read iterative-monitor's state.json; compare current state to a
# per-session "last seen" record; if anything new (regressions, recoveries,
# test_suite_complete transition, OR staleness >5min), emit a JSON envelope
# with additionalContext that surfaces as a <hook-output> block. If nothing
# new, exit silently (no noise on every hook fire).
#
# State.json location convention:
#   $ITERATIVE_MONITOR_STATE_FILE env var, OR
#   /tmp/iter-mon-state.json (default)
#
# Per-session lastseen file:
#   <workspace>/.claude/iterative-monitor-lastseen/<session_id>.json
#   { regressions_seen, recoveries_seen, last_complete, updated_at }
#   (Workspace path is computed relative to this script: ../.claude/...)
#
# Staleness threshold: 5 min — if state.json hasn't been updated in that long,
# assume the monitor process crashed and surface a warning (selenium tests can
# run several minutes individually, hence 5min not 2min).
#
# Design: see plans/2026_04_27_test_suite_monitor/rationale.md §3.6 (hook
# architecture) and §3.5 (staleness threshold). State machine for what to do
# WITH the surfaced alert at project memory feedback_iterative_monitor_response.md.

set -e

# Resolve workspace dir relative to this script (workspace/bin/script → workspace/)
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workspace_dir="$(dirname "$script_dir")"

# Read Claude Code event JSON from stdin
json=$(cat)
session_id=$(printf '%s' "$json" | jq -r '.session_id // empty' 2>/dev/null)
event_name=$(printf '%s' "$json" | jq -r '.hook_event_name // empty' 2>/dev/null)
[ -z "$session_id" ] && exit 0

state_file="${ITERATIVE_MONITOR_STATE_FILE:-/tmp/iter-mon-state.json}"
[ -f "$state_file" ] || exit 0

# Pull current snapshot (silent on jq failure → treat as no monitor running)
current_regressions=$(jq -r '.regressions | length' "$state_file" 2>/dev/null) || exit 0
current_recoveries=$(jq -r '.recoveries | length' "$state_file" 2>/dev/null) || exit 0
current_complete=$(jq -r '.test_suite_complete' "$state_file" 2>/dev/null) || exit 0
last_update=$(jq -r '.last_update // 0' "$state_file" 2>/dev/null) || exit 0
completed=$(jq -r '.completed // 0' "$state_file" 2>/dev/null)
total=$(jq -r '.total // 0' "$state_file" 2>/dev/null)
stack=$(jq -r '.stack // ""' "$state_file" 2>/dev/null)
monitor_pid=$(jq -r '.monitor_pid // 0' "$state_file" 2>/dev/null)

# Staleness check — two-tier:
#   1. Monitor process DEAD + state >5min stale → "monitor crashed" (high confidence,
#      something is genuinely wrong; matches the original 5-min threshold).
#   2. Monitor process ALIVE + state >25min stale → "no test progress for N min"
#      (lower confidence — could be a legitimately slow test). Threshold of 1500s (25 min)
#      gives margin over the longest known baseline test in lingvodoc-tests
#      (test_cognate_analysis.test_elements_overlapping_2 at ~20 min). False positives
#      under the original 5-min threshold were noisy during chunk 8 (caught: hook fired
#      "monitor crashed" repeatedly while a 20-min cognate test was running normally).
now=$(date +%s)
age=$(( now - last_update ))
monitor_alive=false
if [ "$monitor_pid" -gt 0 ] && kill -0 "$monitor_pid" 2>/dev/null; then
    monitor_alive=true
fi
stale_warning=""
if [ "$current_complete" = "false" ]; then
    if [ "$monitor_alive" = "false" ] && [ "$age" -gt 300 ]; then
        stale_warning="⚠ monitor process (pid=$monitor_pid) is NOT alive AND state.json hasn't updated in ${age}s — monitor crashed. Check whether iterative-launch is still running and consider relaunching the monitor."
    elif [ "$monitor_alive" = "true" ] && [ "$age" -gt 1500 ]; then
        stale_warning="⚠ no test progress for ${age}s (>25min); monitor (pid=$monitor_pid) is still alive. Either a very long test, or the test runner (pserve / nosetests / chromedriver) hung. Check the latest test name in run.log + pgrep iterative-launch."
    fi
fi

# Per-session lastseen, project-scoped
lastseen_dir="$workspace_dir/.claude/iterative-monitor-lastseen"
mkdir -p "$lastseen_dir"
lastseen_file="$lastseen_dir/$session_id.json"
if [ -f "$lastseen_file" ]; then
    last_regressions=$(jq -r '.regressions_seen // 0' "$lastseen_file" 2>/dev/null || echo 0)
    last_recoveries=$(jq -r '.recoveries_seen // 0' "$lastseen_file" 2>/dev/null || echo 0)
    last_complete=$(jq -r '.last_complete // false' "$lastseen_file" 2>/dev/null || echo false)
else
    last_regressions=0
    last_recoveries=0
    last_complete=false
fi

new_regressions=$(( current_regressions - last_regressions ))
new_recoveries=$(( current_recoveries - last_recoveries ))
complete_transition=""
if [ "$current_complete" = "true" ] && [ "$last_complete" != "true" ]; then
    complete_transition="yes"
fi

# Nothing new + no staleness → silent exit (no noise on every hook fire)
if [ "$new_regressions" -le 0 ] && [ "$new_recoveries" -le 0 ] && \
   [ -z "$complete_transition" ] && [ -z "$stale_warning" ]; then
    exit 0
fi

# Build the additionalContext body
ctx=""
ctx+="iterative-monitor signal (event=$event_name, state=$state_file"
if [ -n "$stack" ]; then ctx+=", stack=$stack"; fi
ctx+=")"$'\n'
ctx+="  Progress: ${completed}/${total} completed; current totals: ${current_regressions} regression(s), ${current_recoveries} recovery(s), test_suite_complete=${current_complete}"$'\n'

if [ -n "$stale_warning" ]; then
    ctx+=$'\n'"  $stale_warning"$'\n'
fi

if [ "$new_regressions" -gt 0 ]; then
    ctx+=$'\n'"  NEW regressions since last hook fire ($new_regressions):"$'\n'
    while IFS= read -r line; do ctx+="    $line"$'\n'; done < <(
        jq -r --argjson skip "$last_regressions" \
           '.regressions[$skip:] | .[] | "REGRESS  \(.test)  (baseline=\(.baseline) → current=\(.current))"' \
           "$state_file"
    )
fi

if [ "$new_recoveries" -gt 0 ]; then
    ctx+=$'\n'"  NEW recoveries since last hook fire ($new_recoveries):"$'\n'
    while IFS= read -r line; do ctx+="    $line"$'\n'; done < <(
        jq -r --argjson skip "$last_recoveries" \
           '.recoveries[$skip:] | .[] | "RECOVER  \(.test)  (baseline=\(.baseline) → current=ok)"' \
           "$state_file"
    )
fi

if [ -n "$complete_transition" ]; then
    ctx+=$'\n'"  Test suite COMPLETE. If a /loop is polling for this monitor, call CronList → CronDelete(job_id) to stop it."$'\n'
fi

ctx+=$'\n'"  Apply the regression-response state machine — see iterative-monitor docstring or memory feedback_iterative_monitor_response.md."

# Update lastseen BEFORE emitting (so even if Claude doesn't act on the
# surfaced alert this turn, we don't re-emit it next fire — the alert is
# considered "delivered" once it appears in context once)
cat > "$lastseen_file.tmp" << EOF
{
  "regressions_seen": $current_regressions,
  "recoveries_seen": $current_recoveries,
  "last_complete": $current_complete,
  "updated_at": $now
}
EOF
mv -f "$lastseen_file.tmp" "$lastseen_file"

# Emit JSON envelope (per Claude Code hook output contract).
# `hookEventName` inside `hookSpecificOutput` is REQUIRED by the schema —
# omitting it causes "Hook JSON output validation failed" errors.
jq -n --arg ctx "$ctx" --arg event "$event_name" '{
    continue: true,
    hookSpecificOutput: {
        hookEventName: $event,
        additionalContext: $ctx
    }
}'
