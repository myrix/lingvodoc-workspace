#!/bin/bash
# Install Ory Keto config + start the service. Depends on 10-postgres.sh having
# brought Postgres up first (it runs earlier in /usr/local/bin/init.d/).
#
# Idempotent: re-installs config every start so edits to lingvodoc/keto/ or
# .devcontainer/keto.init.d propagate after a container restart; createdb +
# `keto migrate up` are both no-ops if already applied.
#
# See plans/2026_04_14_keto_permissions/plan.md (Chunk 2) for the design.

set -o pipefail

KETO_SRC=/home/myrix/claude-code/lingvodoc/workspace/lingvodoc/keto
INIT_SCRIPT=/home/myrix/claude-code/lingvodoc/workspace/.devcontainer/keto.init.d

command -v keto >/dev/null || exit 0
[ -d "$KETO_SRC" ] || exit 0
[ -f "$INIT_SCRIPT" ] || exit 0

# Install SysV init script + Keto config from bind-mounted repo into FHS paths.
sudo install -m 755 "$INIT_SCRIPT"             /etc/init.d/keto
sudo mkdir -p /etc/keto
sudo install -m 644 "$KETO_SRC/keto.yml"       /etc/keto/keto.yml
sudo install -m 644 "$KETO_SRC/namespaces.ts"  /etc/keto/namespaces.ts

# Create keto database if it doesn't exist (idempotent).
sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='keto'" | grep -q 1 \
  || sudo -u postgres createdb keto

# Apply missing Keto migrations — safe to run every start.
sudo /usr/local/bin/keto migrate up -c /etc/keto/keto.yml --yes

# Start the service (no-op if already running).
sudo service keto start
