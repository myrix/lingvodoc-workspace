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
| Compound `(client_id, object_id)` | `('dictionary', 'edit', (393, 4))` | `"393_4"` |
| Single int | `('organization', 'edit', 1)` | `"1"` |
| Wildcard (`subject_override=true`) | `('dictionary', 'create', all)` | `"__all__"` |

Delimiter `_` for compound IDs. Keto treats object names as opaque strings; `_` is a pure identifier character with no reserved meaning in URLs, regex, filesystems, or shell — safer than `/` for log-parsing and tooling interop. Real object_ids are bigints (digits only), so `_` can't collide with any digit pattern.

**Keto tuples:**
```
dictionary:393_4#edit@User:5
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

### File placement

All Keto configuration lives in the backend repo under `lingvodoc/keto/` — Keto's schema is tightly coupled to backend data models, so the backend repo is the natural home. The files are **installed** to standard FHS paths (`/etc/keto/`, `/etc/init.d/`) at runtime by `init-lingvodoc.sh`, not baked into the image.

```
lingvodoc/keto/
├── namespaces.ts              # OPL schema — Chunk 3
├── keto.yml                   # Keto daemon config — Chunk 4
├── keto.init.d                # SysV init script (container)
└── keto.service               # systemd unit template (host deployment)
```

### Container install (Dockerfile changes)

Add to [.devcontainer/Dockerfile](../../.devcontainer/Dockerfile) only what can't live in the backend repo or is needed before the bind mounts are available:

1. Download and install Keto binary:
   ```dockerfile
   RUN KETO_VERSION=v26.2.0 && \
       curl -fsSL "https://github.com/ory/keto/releases/download/${KETO_VERSION}/keto_26.2.0-linux_64bit.tar.gz" \
         | tar xz -C /usr/local/bin/ keto && \
       chmod +x /usr/local/bin/keto
   ```

2. Create the `/etc/keto/` mount point (so `init-lingvodoc.sh` can install into it):
   ```dockerfile
   RUN mkdir -p /etc/keto
   ```

**No build-time DB creation or migration** — moved to runtime because Keto config files live in the bind-mounted backend repo and aren't available during image build.

### Runtime install + start (init-lingvodoc.sh changes)

Add to [.devcontainer/init-lingvodoc.sh](../../.devcontainer/init-lingvodoc.sh), at the top so it runs on every container start (before the one-time DB-seed sentinel check):

```bash
KETO_SRC=/home/myrix/claude-code/lingvodoc/workspace/lingvodoc/keto
if [ -d "$KETO_SRC" ] && command -v keto &>/dev/null; then
    # Install Keto config files from backend repo into FHS paths.
    # Runs every start so edits to lingvodoc/keto/ propagate after container restart.
    sudo install -m 755 "$KETO_SRC/keto.init.d" /etc/init.d/keto
    sudo mkdir -p /etc/keto
    sudo install -m 644 "$KETO_SRC/keto.yml"       /etc/keto/keto.yml
    sudo install -m 644 "$KETO_SRC/namespaces.ts"  /etc/keto/namespaces.ts

    # Create keto database if it doesn't exist (idempotent)
    sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='keto'" | grep -q 1 \
      || sudo -u postgres createdb keto

    # Run migrations — Keto applies only missing migrations, safe every start
    sudo /usr/local/bin/keto migrate up -c /etc/keto/keto.yml --yes

    # Start the service (no-op if already running)
    sudo service keto start
fi
```

### SysV init script (`lingvodoc/keto/keto.init.d` → `/etc/init.d/keto`)

A standard LSB init script. Starts `/usr/local/bin/keto serve -c /etc/keto/keto.yml` as a daemon; writes PID to `/var/run/keto.pid`; supports start/stop/restart/status. Matches the style of the existing `/etc/init.d/postgresql` and `/etc/init.d/redis-server` that ship in the base image.

### Host install (outside container, real Ubuntu 24.04)

For production deployment on an actual Ubuntu host, the deployment script (out of scope for this chunk — future) does essentially what `init-lingvodoc.sh` does, but uses systemd instead:

1. Install Keto binary to `/usr/local/bin/keto`
2. `cp lingvodoc/keto/keto.yml /etc/keto/keto.yml`
3. `cp lingvodoc/keto/namespaces.ts /etc/keto/namespaces.ts`
4. `cp lingvodoc/keto/keto.service /etc/systemd/system/keto.service` (has `After=postgresql.service` and `Restart=on-failure`)
5. `createdb keto` (once)
6. `keto migrate up -c /etc/keto/keto.yml --yes`
7. `systemctl enable --now keto`

### Files added by this chunk

In the **lingvodoc backend repo**:
- `lingvodoc/keto/namespaces.ts` — OPL schema (Chunk 3)
- `lingvodoc/keto/keto.yml` — Keto daemon config (Chunk 4)
- `lingvodoc/keto/keto.init.d` — SysV init script
- `lingvodoc/keto/keto.service` — systemd unit template

### Files modified by this chunk

In the **workspace repo**:
- `.devcontainer/Dockerfile` — download Keto binary, create `/etc/keto/` mount point
- `.devcontainer/init-lingvodoc.sh` — install Keto config files, create DB, run migrations, start service

### No changes to `.devcontainer/docker-compose.yml`

Keto runs inside the existing `claude` service container, uses localhost networking, and uses the existing `lingvodoc-pgdata` volume indirectly (Keto's tables live in a separate database on the same PG server). No new service, no new volume, no new port publishing.

---

## Chunk 3: Namespace Design (OPL file) ✅

**File:** `lingvodoc/keto/namespaces.ts` (in backend repo; installed to `/etc/keto/namespaces.ts` at runtime by `init-lingvodoc.sh` — see Chunk 2).

**Approach:** Minimal OPL — namespace + relation declarations only, no `permits` blocks. 17 classes total: `User` + `organization` + 15 resource namespaces (one per `BaseGroup.subject` value). Relation names exactly match `BaseGroup.action` values. Namespace names exactly match `BaseGroup.subject` values in snake_case for 1:1 mapping with existing DB data — no transformation logic needed in the migration script.

**File contents** (see [lingvodoc/keto/namespaces.ts](../../lingvodoc/keto/namespaces.ts)):

```typescript
import { Namespace } from "@ory/permission-namespace-types"

class User implements Namespace {}

class organization implements Namespace {
  related: {
    approve: User[]
    create: User[]
    edit: User[]
    members: User[]     // subject-set source for user→org membership
  }
}

class dictionary implements Namespace {
  related: { create: User[]; delete: User[]; edit: User[] }
}
class perspective implements Namespace {
  related: { create: User[]; delete: User[]; edit: User[] }
}
class dictionary_role implements Namespace {
  related: { create: User[]; delete: User[]; view: User[] }
}
class perspective_role implements Namespace {
  related: { create: User[]; delete: User[]; view: User[] }
}
class dictionary_status implements Namespace { related: { edit: User[] } }
class perspective_status implements Namespace { related: { edit: User[] } }
class approve_entities implements Namespace {
  related: { create: User[]; delete: User[]; view: User[] }
}
class lexical_entries_and_entities implements Namespace {
  related: { create: User[]; delete: User[]; view: User[] }
}
class language implements Namespace {
  related: { create: User[]; delete: User[]; edit: User[] }
}
class translations implements Namespace { related: { delete: User[]; edit: User[] } }
class translation_string implements Namespace { related: { create: User[] } }
class edit_user implements Namespace { related: { edit: User[] } }
class grant implements Namespace { related: { approve: User[]; create: User[] } }
class merge implements Namespace { related: { create: User[] } }
```

**Future-use note embedded as a comment in the file:** if organization-mediated grants are re-enabled, update each resource namespace's relation types from `User[]` to `(User | SubjectSet<organization, "members">)[]` to allow subject-set tuples like `dictionary:393_4#edit@organization:7#members`. Currently omitted since `organization_to_group_association` has 0 rows.

**Tuple examples this schema accepts:**
```
dictionary:393_4#edit@User:5
dictionary:__all__#create@User:7
organization:1#edit@User:1
organization:7#members@User:5          # future use
```

---

## Chunk 4: Keto Configuration (keto.yml) ✅

**File:** `lingvodoc/keto/keto.yml` (in backend repo; installed to `/etc/keto/keto.yml` at runtime by `init-lingvodoc.sh` — see Chunk 2).

**Role:** Development-tuned Keto daemon config. Inline comments document which values production typically overrides; production deployers customize the file on their servers rather than maintaining a parallel `keto-production.yml` in the repo.

**Key settings:**

| Setting | Value | Notes |
|---|---|---|
| `dsn` | `postgres://postgres@/keto?host=/var/run/postgresql&sslmode=disable` | Unix socket + trust auth (matches `development.ini` DB pattern) |
| `namespaces.location` | `file:///etc/keto/namespaces.ts` | Absolute path; same value on host deployments |
| `serve.read.host/port` | `127.0.0.1 / 4466` | Localhost-only; no external access |
| `serve.write.host/port` | `127.0.0.1 / 4467` | Same rationale |
| `log.level` | `debug` | Matches `development.ini` `level = DEBUG` for main logger |
| `log.format` | `text` | Human-readable for dev; flip to `json` for production |
| `log.leak_sensitive_values` | `false` | Never enable — dev or prod |
| `tracing.provider` | `""` | No distributed tracing; add OTel here if introduced later |

**No `version` key:** Optional in v26.2.0's config schema. Ory's own example configs still use `v0.6.0-alpha.1` from years ago, making the field effectively legacy. Omitted for cleanliness.

**REST API also exposed:** Keto's gRPC ports serve both gRPC and REST on the same bind address. No config flag needed. Useful for ad-hoc `curl localhost:4466/relation-tuples?...` debugging.

**File contents:** see [lingvodoc/keto/keto.yml](../../lingvodoc/keto/keto.yml).

---

## Locked-in decisions for remaining chunks

These are agreed but not yet expanded into their own chunks:

- **Special cases in Python wrapper:** anonymous view of Published/Limited-access perspectives, `approve_entities` perspective-state bypass, and deactivated-user deny gate all live as pre-checks in `check_keto()` body. No syncing runtime state to Keto.

---

## Remaining chunks to plan

5. **Python gRPC client** — stub generation vs library, channel singleton, `check_keto()` implementation signature
6. **Data migration script** — standalone Python script that reads Group/user_to_group_association/organization_to_group_association and emits Keto tuples via WriteService
7. **`check_keto()` function body** — full implementation including the three special cases
8. **Call-site switchover** — the actual edits to query.py and merge.py
9. **Shadow mode / verification** — optional dual-run comparing old vs new results before cutover
