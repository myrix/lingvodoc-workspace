# Ory Keto Integration — Lingvodoc

**Concise, actionable plan. For tradeoffs, DB stats, and why-decisions, see [rationale.md](rationale.md).**

## Context

Migrating from a custom ReBAC-like permission system (BaseGroup/Group/user_to_group_association tables) to Ory Keto. The current `check_direct()` in [lingvodoc/lingvodoc/acl.py](../../lingvodoc/lingvodoc/acl.py) is replaced by a new `check_keto()`. `check()`/`groupfinder()` are legacy and out of scope.

## Scope

- **Replace:** `check_direct()` → `check_keto()` at 3 direct call sites:
  - [query.py:9369](../../lingvodoc/lingvodoc/schema/query.py#L9369) (inside `Context.acl_check_if()` cache wrapper — covers all 46 indirect GraphQL callers)
  - [merge.py:499](../../lingvodoc/lingvodoc/views/v2/merge.py#L499) (`create` on `lexical_entries_and_entities`)
  - [merge.py:502](../../lingvodoc/lingvodoc/views/v2/merge.py#L502) (`delete` on `lexical_entries_and_entities`)
- **Migrate:** all basegroup permission data — 33 basegroup rows, ~197k group rows, ~440k user_to_group_association rows.
- **Not touched:** `check()`, `groupfinder()`, anything outside `check_direct` call sites.

---

## Chunk 1: Wildcards — BatchCheck + `__all__` sentinel ✅

**Decision:** `Group.subject_override=true` wildcards map to Keto tuples with a sentinel object string `__all__`. `check_keto()` resolves "specific OR wildcard" via a single `BatchCheck` RPC containing both entries.

**Object-id encoding:**

| Shape | Example | Keto object |
|---|---|---|
| Compound `(client_id, object_id)` | `('dictionary', 'edit', (393, 4))` | `"393/4"` |
| Single int | `('organization', 'edit', 1)` | `"1"` |
| Wildcard (`subject_override=true`) | `('dictionary', 'create', all)` | `"__all__"` |

Delimiter `/` for compound IDs (Keto treats object names as opaque; `/` is safe; `:` is reserved for subject-set notation).

**Keto tuples:**
```
dictionary:393/4#edit@User:5
organization:1#edit@User:1
dictionary:__all__#create@User:7
```

**`check_keto()` behavior:**
- `subject_id = None` → single `Check`: `{namespace}:__all__#{action}@User:X`
- Otherwise → `BatchCheck` with two entries: specific object + `__all__`. Allowed if either returns true.

**OPL config:** minimal — namespace declarations only, no `permits` blocks.

---

## Chunk 2: Deployment & Installation ✅

**Keto version:** v26.2.0 (latest stable, CalVer, March 2026).

**Deployment model:** Keto runs as a **native binary inside the same container** as the app. Communicates with the app over localhost (gRPC on 4466 read / 4467 write). No new docker-compose service, no cross-container network.

**Database:** Keto gets its **own database** (`keto`) on the **shared PostgreSQL server** already running in the container. No separate PG instance, no new volume — the `keto` database lives alongside `lingvodoc` inside the existing `lingvodoc-pgdata` volume.

### Container install (Dockerfile changes)

Add to [.devcontainer/Dockerfile](../../.devcontainer/Dockerfile):

1. Download and install Keto binary:
   ```dockerfile
   RUN KETO_VERSION=v26.2.0 && \
       curl -fsSL "https://github.com/ory/keto/releases/download/${KETO_VERSION}/keto_26.2.0-linux_64bit.tar.gz" \
         | tar xz -C /usr/local/bin/ keto && \
       chmod +x /usr/local/bin/keto
   ```

2. Copy `keto.yml` config and namespace declarations:
   ```dockerfile
   COPY keto.yml /etc/keto/keto.yml
   COPY keto-namespaces.ts /etc/keto/namespaces.ts
   ```
   (Content of `keto.yml` and namespace file — planned in subsequent chunks.)

3. Copy SysV init script (for container):
   ```dockerfile
   COPY keto.init.d /etc/init.d/keto
   RUN chmod +x /etc/init.d/keto
   ```

4. Create Keto database and run migrations in the same build step where `lingvodoc` database is created (currently [Dockerfile:14-16](../../.devcontainer/Dockerfile#L14-L16)):
   ```dockerfile
   RUN service postgresql start && \
       until pg_isready -U postgres; do sleep 1; done && \
       createdb -U postgres lingvodoc && \
       createdb -U postgres keto && \
       DSN="postgres://postgres@/keto?host=/var/run/postgresql" \
         /usr/local/bin/keto migrate up -c /etc/keto/keto.yml --yes
   ```

### Runtime service start

Add to [.devcontainer/init-lingvodoc.sh](../../.devcontainer/init-lingvodoc.sh), before the sentinel check (so it runs on every container start):

```bash
command -v keto &>/dev/null && sudo service keto start || true
```

### SysV init script (`/etc/init.d/keto`)

A standard LSB init script. Starts `/usr/local/bin/keto serve -c /etc/keto/keto.yml` as a daemon; writes PID to `/var/run/keto.pid`; supports start/stop/restart/status. Matches the style of the existing `/etc/init.d/postgresql` and `/etc/init.d/redis-server` that already ship in the base image.

### Host install (outside container, real Ubuntu 24.04)

For production deployment on an actual Ubuntu host, the steps are the same except:
1. Service management via **systemd** unit at `/etc/systemd/system/keto.service` (not SysV)
2. Enabled via `systemctl enable --now keto`
3. Unit has `After=postgresql.service` and `Restart=on-failure`

The init script and systemd unit file templates will be authored in the source repo and referenced from both the Dockerfile (for the SysV version) and host deployment docs (for the systemd version).

### Files added by this chunk

- `.devcontainer/keto.yml` — Keto configuration (contents planned in Chunk 4)
- `.devcontainer/keto-namespaces.ts` — OPL namespace declarations (contents planned in Chunk 3)
- `.devcontainer/keto.init.d` — SysV init script
- `docs/deployment/keto.service` — systemd unit template for host deployment

### Files modified by this chunk

- `.devcontainer/Dockerfile` — download binary, copy config, create DB, run migrations
- `.devcontainer/init-lingvodoc.sh` — start Keto service at container startup

### No changes to `.devcontainer/docker-compose.yml`

Keto runs inside the existing `claude` service container, uses localhost networking, and uses the existing `lingvodoc-pgdata` volume indirectly (Keto's tables live in a separate database on the same PG server). No new service, no new volume, no new port publishing.

---

## Locked-in decisions for remaining chunks

These are agreed but not yet expanded into their own chunks:

- **Special cases in Python wrapper:** anonymous view of Published/Limited-access perspectives, `approve_entities` perspective-state bypass, and deactivated-user deny gate all live as pre-checks in `check_keto()` body. No syncing runtime state to Keto.

---

## Remaining chunks to plan

3. **Namespace design** — contents of `keto-namespaces.ts` (OPL file) — the 15 subjects and their relations
4. **Keto configuration** — contents of `keto.yml` (DSN, ports, namespace file path, log config)
5. **Python gRPC client** — stub generation vs library, channel singleton, `check_keto()` implementation signature
6. **Data migration script** — standalone Python script that reads Group/user_to_group_association/organization_to_group_association and emits Keto tuples via WriteService
7. **`check_keto()` function body** — full implementation including the three special cases
8. **Call-site switchover** — the actual edits to query.py and merge.py
9. **Shadow mode / verification** — optional dual-run comparing old vs new results before cutover
