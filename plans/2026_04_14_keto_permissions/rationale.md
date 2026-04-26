# Keto Integration — Rationale

**Extended reasoning, alternatives considered, DB stats, tradeoff analysis. The execution-focused summary is in [plan.md](plan.md).**

---

## Why migrate to Keto at all

The current permission system in [acl.py](../../lingvodoc/lingvodoc/acl.py) uses three PostgreSQL tables — BaseGroup, Group, and user_to_group_association — to store permission tuples. It works, but it's bespoke. Keto (Ory's open-source Zanzibar implementation) offers a standardized ReBAC data model, a dedicated service with gRPC API, and a foundation for future permission complexity (hierarchical rules, delegation, namespaces) without continuing to grow the custom implementation.

The migration preserves the existing mental model: subjects × actions × objects × principals. No re-modeling of permissions, no semantic changes. Just swapping the backing store and check engine.

## DB statistics that shaped decisions

From production Lingvodoc DB at time of planning (April 2026):

| Metric | Value |
|---|---|
| basegroup rows (distinct subject/action pairs) | 33 |
| group rows (basegroup × specific resource) | 197,840 |
| user_to_group_association rows | 440,390 |
| organization_to_group_association rows | **0** |
| user_to_organization_association rows | **1** |
| `subject_override=true` groups (wildcards) | 33 (exactly one per basegroup) |
| `subject_client_id IS NULL AND subject_object_id NOT NULL` (single-int shape) | 6 (all `organization`) |

**Key insights:**
- Wildcards are a fixed small set (33 — the system-created per-basegroup "admin for X" groups). No user-created wildcards exist.
- Organizations are effectively dead data. No grants flow through orgs in production.
- The single-int subject_id shape is niche (6 groups, all for `organization` subject).
- Migration scale is ~440k Keto tuples for user grants — manageable in a single-pass script.

**Distinct subjects in basegroup:** `approve_entities`, `dictionary`, `dictionary_role`, `dictionary_status`, `edit_user`, `grant`, `language`, `lexical_entries_and_entities`, `merge`, `organization`, `perspective`, `perspective_role`, `perspective_status`, `translations`, `translation_string` (15 total).

**Distinct actions:** `view`, `create`, `edit`, `delete`, `approve` (5 total; each subject uses 1–3 of these).

## Chunk 1 rationale: Wildcards — BatchCheck vs OPL rewrites

### The problem

`check_direct()` uses `OR(Group.subject_override, Group.subject_id == subject_id)` — "permission granted if specific-object tuple exists OR a wildcard-for-this-subject-type tuple exists." Keto's raw tuple model doesn't do this OR natively: checking `dictionary:393_4#edit@User:7` returns false even if `dictionary:__all__#edit@User:7` exists, because Keto has no built-in rewrite saying "__all__ means every object."

### Delimiter choice for compound IDs: `_` vs `/`

Compound IDs encode `(client_id, object_id)` pairs. Candidates were `/` (path-like, visually distinct) and `_` (inert identifier character). Chose `_` because:

- `_` has no reserved meaning in URLs, regex, filesystems, shell globbing, or JSON paths. `/` has meaning in all of these.
- Keto's tuple delimiters are `:`, `#`, `@` — neither `/` nor `_` collides with Keto syntax, so both work equally well inside Keto itself. The difference shows up in *surrounding* tooling (grep, logs, path-based indexers).
- Readability cost of `393_4` vs `393/4` is trivial.
- Object_ids are bigints (digit-only), so `_` can never collide with any legitimate object_id pattern.

If future tuples ever need to be embedded in URL paths, query parameters, or shell-path contexts, `_` avoids escaping entirely.

### Three ways to bridge

1. **BatchCheck with a sentinel object** — emit wildcard grants as `{ns}:__all__#{rel}@User:X`. `check_keto()` issues BatchCheck with both the specific and the `__all__` lookup; allowed if either returns true.
2. **OPL namespace rewrite** — declare in Keto's OPL config that `edit` permission on Dictionary = direct edit relation OR admin-of-all relation on a GlobalPermissions singleton. One check per call; Keto evaluates the rewrite server-side.
3. **Denormalize on write** — when a wildcard grant is created, emit a specific tuple for every existing object. Avoid; write amplification is brutal and new objects break until backfilled.

### Comparison

|  | BatchCheck + `__all__` | OPL rewrite |
|---|---|---|
| Namespace config | Minimal OPL (15 empty classes) | Richer OPL (classes + `permits` + GlobalPermissions ns) |
| Wildcard tuple shape | `dictionary:__all__#edit@User:7` | `GlobalPermissions:root#dictionary_editor@User:7` |
| Wildcard tuple count | ~hundreds total | ~hundreds total (same scale) |
| Checks per query | 2 (batched into 1 RPC) | 1 |
| Wire cost per query | Marginally higher | Marginally lower |
| Server-side work per query | Two independent tuple lookups | Recursive rewrite eval + two lookups |
| Config complexity | Low — add/remove namespace = add/remove class | Medium — every new action needs matching permit entry |
| Debuggability | High — raw tuples fully describe state | Medium — state = tuples + OPL logic |
| Schema drift risk | Low | Medium — basegroup additions need matching permit updates |
| Works without OPL `permits` | ✅ | ❌ |

### Why BatchCheck wins for our case

Performance is a wash — both resolve in the same order of magnitude server-side, and one RPC vs two-RPCs-in-one-RPC is a few dozen bytes on the wire. The real advantage is **observability and schema drift**: raw tuples in the DB are a complete, readable description of who can do what. OPL adds a layer where permission state is "tuples + config rules" — debuggability suffers. When a new basegroup row appears, BatchCheck just works (no config change); OPL requires a matching `permits` entry.

OPL's real power is hierarchical inheritance (e.g., "dictionary editors auto-get perspective view"). Lingvodoc's model is flat — no hierarchical rules today — so OPL's power is unused. If hierarchical rules appear later, we can adopt OPL incrementally.

### Why not denormalization

Write amplification: a wildcard admin grant would spawn ~197k tuples (one per existing object of that type). Worse: new objects created after the grant have no tuple and require a backfill on every object creation. It's the wrong shape of problem.

## Chunk 2 rationale: Deployment & Installation

### Native binary inside the container, not a separate compose service

User preference for maximum efficiency — no Docker network stack between the app and Keto, purely localhost gRPC. Adding Keto as a separate `keto` service in docker-compose.yml would require cross-container networking (TCP via the docker bridge), adding microseconds per call and operational complexity (two containers to manage, networks to configure). The native binary inside the same container is operationally identical to how PostgreSQL and Redis are already running — one container, several services, all on localhost.

Note: production (Jenkins) runs everything via docker-compose with separate containers for postgres, redis, nginx, backend, frontend — see [`reference/jenkins_scripts/`](../../reference/jenkins_scripts/) for the pipeline (postgres is baked as `postgres:ready` image for fast cold-start, which is the Docker equivalent of the Postgres template-DB pattern relevant to our stable-stack isolation discussion for Chunk 7.5 verification).

### Shared PostgreSQL, not a separate instance

Ory Keto's DSN takes any PostgreSQL database. It doesn't require its own server, just its own database (schema). Running a second PG instance would double the memory footprint and operational surface area for no benefit. The `keto` database and `lingvodoc` database coexist in the same PG server, in the same `lingvodoc-pgdata` volume — just two separate schemas.

### `keto_template` — development-only scaffold

During Keto plan development we maintain a `keto_template` Postgres database alongside `keto`, populated by `migrate_to_keto --reset` against a known-clean `lingvodoc` (the post-template-clone, post-alembic-upgrade dev state). It exists for one purpose: fast restore of post-migrate Keto state when development work mutates Keto in ways we want to undo (Chunk 9.5 runtime-poisoning experiments, accidentally creating drift, etc.).

Restore = stop Keto daemon → `DROP DATABASE keto; CREATE DATABASE keto TEMPLATE keto_template;` → restart Keto daemon. ~5 seconds of downtime.

Unlike `lingvodoc_template` (which is a permanent piece of cross-plan infrastructure documented in [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md)), `keto_template` is **scoped to this plan**:

- Stable test stack uses `check_direct` (pure SQL), never touches Keto → no need for `keto_stable` parallel to `lingvodoc_stable`.
- After Chunk 12 cutover + plan completion, the template's reason-to-exist is gone (no more Keto-state experimentation; production deploys re-migrate from canonical SQL state).
- Keep it through plan completion; drop it as part of plan close-out (`outcome.md` cleanup step).

Pairing constraint: `keto_template` is only valid against the `lingvodoc_template` it was generated from (Keto tuples encode lingvodoc object IDs). If `lingvodoc_template` ever gets refreshed (dump update), regenerate `keto_template` against the new lingvodoc state in the same step.

**Parity accounting** (how to verify `keto_template` is in sync with
`lingvodoc_template`): see
[reference/keto_sql_count_parity.md](../../reference/keto_sql_count_parity.md).
The total Keto tuple count must equal `user_to_group_association` +
`user_to_organization_association` — both sources are migrated, but in
different shapes, and omitting the org-membership row in the
comparison produces a spurious off-by-one. Current template state
(2026-04-23): 440,390 + 1 = 440,391 tuples, verified in place.

### SysV init in container, systemd on host

- **Container:** PID 1 is `sleep infinity`; systemd is not installed. Service management goes through Debian's SysV compat layer (`/etc/init.d/<name>`, invoked via `service <name> start`). This is how postgres and redis are already started — consistency is the right choice.
- **Host (real Ubuntu 24.04):** systemd is PID 1 and standard. Native systemd units are the right choice. A `keto.service` file in `/etc/systemd/system/` with `After=postgresql.service` is boilerplate.

Same binary, same config, same DB — just different service management wrappers for the two environments.

### Install via tarball from GitHub releases

Ory does not ship `.deb`/`.rpm` packages or APT repositories for Keto. GitHub releases contain platform-specific tarballs with just the binary. This is the standard Go single-binary distribution pattern (same as Prometheus, Consul, Vault, etc.) — download tarball, extract binary to `/usr/local/bin/`, write your own service script. Ory does provide a shell install script (`bash <(curl ory/meta/master/install.sh)`) but it's just a thin wrapper around the GitHub releases; using the tarball directly in the Dockerfile is more explicit and version-pinnable.

### Why `init-lingvodoc.sh` and not `init-services.sh` for the service start

`/usr/local/bin/init-services.sh` (inside the container, shipped by the base image) is the shared init script (one-time setup marker pattern, postgres/redis starts). It's not part of this project's repo — it comes from the `claude-sandbox-base` image. Modifying it would require rebuilding the base image, which is out of scope.

[init-lingvodoc.sh](../../.devcontainer/init-lingvodoc.sh) is this project's own init script, appended to init-services.sh via [Dockerfile:20](../../.devcontainer/Dockerfile#L20). It's where project-specific initialization belongs. Adding the Keto install/start logic here keeps the base image untouched.

Note: with `/run` now mounted as tmpfs (committed separately), the marker pattern works correctly — services are started on every container restart, not just first-ever creation.

### Why all keto files in `lingvodoc/keto/`, installed at runtime

**Placement:** Keto's schema (namespaces.ts) is tightly coupled to backend data models — when a BaseGroup row is added or renamed, namespaces.ts must track. The backend repo is the natural home. Keeping keto.yml, the init script, and the systemd unit in the same directory gives a single source of truth for everything keto-related.

**Install-at-runtime (not build-time COPY):** Two rejected alternatives:
1. **Change Docker build context to workspace root** — allows `COPY lingvodoc/keto/...` at build time. Cost: bloated build context (`lingvodoc/` and `lingvodoc-react/` included), Docker cache thrashes on any backend change, requires a `.dockerignore`. Not worth it.
2. **Symlink `/etc/keto` to the bind-mounted backend path in the Dockerfile** — `RUN ln -s /home/myrix/.../lingvodoc/keto /etc/keto`. Elegant and gives live-edit workflow but `/etc/keto` as a symlink is unusual for ops and tooling; confusing when debugging.

Installing (copying) from `lingvodoc/keto/` to `/etc/keto/` in `init-lingvodoc.sh` runs every container start:
- `/etc/keto/` is a real directory — standard FHS, no surprises for anyone shelling into the container
- Edits to `lingvodoc/keto/*` on the host are picked up on next container restart (not fully live, but close enough for a service config workflow where you'd restart keto after config changes anyway)
- Install is idempotent — `install -m 644 src dst` just copies/overwrites
- Same pattern works for host deployment: a deployment script does the same copies + `systemctl enable --now keto`

**DB creation and migration moved from build time to runtime:** `keto migrate up` needs `/etc/keto/keto.yml`. If keto.yml lives in `lingvodoc/keto/` (bind-mounted at runtime, not available at build), migrate has to run at runtime. This is actually cleaner — migrations should run at startup, not bake stale schema state into images. Keto's `migrate up` is idempotent: applied migrations are skipped, so running on every container start costs ~milliseconds when up to date.

### SysV init script in `lingvodoc/keto/`, not `.devcontainer/`

At first glance, the SysV init script feels "container-specific" and like it should live in `.devcontainer/`. But:
- It's installed from the backend repo on every start anyway (runtime copy), so "container-specific-ness" doesn't actually matter for its location
- Same file could be used on a non-systemd host (rare but possible) without duplication
- Keeps everything keto-related in one directory — the whole `lingvodoc/keto/` is the deployment bundle

The systemd unit (`keto.service`) similarly lives in `lingvodoc/keto/` for host deployment.

### v26.2.0 version choice

Latest stable Keto, March 2026. CalVer (Ory switched from SemVer to calendar versioning late 2024). `BatchCheck` RPC was introduced in v0.14.0 and is present in v26.2.0. Security-updated vs the previous v25.4.0. No specific reason to pin to an older version.

## Chunk 3 rationale: Namespace design

### Why minimal OPL (no `permits` blocks)

Keto requires namespaces to be declared before tuples can be written to them. OPL is the canonical declaration format in v26.2.0; legacy YAML namespaces are still supported but less future-proof. Writing an OPL file with only class declarations (no `permits`) gives us structural declaration without introducing rewrite logic — raw tuple lookups handle everything, which is what BatchCheck expects.

### Why snake_case namespace names

OPL syntax is TypeScript-like (classes), and TS convention is PascalCase. But OPL files aren't actual TypeScript — they're parsed config. Keto preserves class names verbatim as namespace strings.

Choosing snake_case to match `BaseGroup.subject` values gives 1:1 mapping between the DB and Keto. The migration script can `SELECT subject FROM basegroup` and use it directly as the Keto namespace without any transformation table. Debugging is easier too — a Keto tuple `dictionary_role:123_4#view@User:5` reads identically to the old `(dictionary_role, view, (123,4), 5)` mental model.

Cost: slight visual awkwardness in the OPL file (`class dictionary_role` looks odd to a TypeScript eye). Benefit: zero casing-translation surprises across 15 namespaces and a large migration.

### Why SubjectSet omitted from resource namespace relation types

In OPL, relation types declare what kinds of subjects can appear in tuples. `User[]` means "only User objects (or opaque string subjects) can have this relation." `(User | SubjectSet<organization, "members">)[]` means "User OR a subject-set referencing an organization's members."

The latter is needed if we want to write tuples like `dictionary:393_4#edit@organization:7#members`. Currently, `organization_to_group_association` has 0 rows — no such tuples exist in the DB. Adding SubjectSet to every resource namespace pollutes the OPL with noise for a feature we don't use.

Tradeoff: if orgs are re-enabled later, OPL needs a one-line change per resource namespace. Acceptable — easier to add when needed than to carry the noise now. A comment in the OPL file documents this explicitly.

### Why User has no relations

Users are referenced as subjects in tuples (`User:5`) but never as permission targets. No one holds a relation on a user (like `User:5#member@User:3`). So `class User implements Namespace {}` — empty body, pure identifier namespace. Declaring User is still necessary because `User[]` in other namespaces' relation types references it.

Alternative: use opaque subject_id strings ("User:5" as a literal string, no User class in OPL). Keto accepts this — subject_id is an opaque string by protocol. But declaring User gives us type-checking of subject types at OPL parse time and keeps all subject references uniform (always SubjectReference with namespace=User, object=id, not a mix of set-form and id-form).

### Why organization has a dual role

`organization` appears in two semantic positions in the current model:
1. **As a permission target**: `BaseGroup.subject = 'organization'` with actions `approve/create/edit` — permissions ON organizations (who can edit org 1, who can create orgs).
2. **As a principal container**: users join organizations via `user_to_organization_association`, and org membership can imply permissions — this is the subject-set use case.

In OPL these compose cleanly in a single class: `organization` has relations `approve/create/edit` (target role) and `members` (principal role). Different relation names serve different purposes. No need to split into two namespaces.

> **Amendment 2026-04-26 — `organization#members` reverted to SQL-only.** See "Org-membership: revert to SQL — discussion 2026-04-26" later in this file. Net effect: relation #2 above no longer holds; `user_to_organization_association` is treated as a SQL-resident "is member of" flag (parallel to `grant.additional_metadata['owners']`), not a Keto-side principal container. `organization` namespace in the OPL retains only the target-role relations (`approve/create/edit`); `members` removed. Section preserved here for the original-design context that informed the migration script and the initial OPL shape.

### Single-int object IDs need no special namespace declaration

`organization` objects use bare int IDs (`organization:1`). `dictionary` objects use compound IDs (`dictionary:393_4`). But OPL doesn't constrain the shape of object IDs — they're arbitrary strings per Keto's design. The same `class dictionary` declaration accepts `dictionary:anything` as a valid object name. No split-by-id-shape needed.

---

## Chunk 4 rationale: Keto configuration (keto.yml)

### Single `keto.yml` vs paired dev/prod config files

Lingvodoc's main config (`development.ini` + `production.ini`) and docker configs (`docker_dev.ini` + `docker.ini`) nominally follow a paired-files pattern with both environments committed. In practice the committed `production.ini` has not been updated since its initial commit — real production runs on a custom config file maintained server-side. I considered mirroring the paired structure for Keto (`keto-development.yml` + `keto-production.yml`) but went with a single `keto.yml` for these reasons:

1. **Keto's config surface is ~40 lines.** Lingvodoc's pyramid config is much richer (loggers, debug toolbars, WSGI, SQL verbosity, debug flags) — enough to warrant distinct files. Keto has ~4 lines that differ between dev and prod (DSN, log level, log format, maybe bind address).
2. **Production DSN contains secrets** — real DB credentials, possibly TLS cert paths. These don't belong in a git repo. Lingvodoc's `production.ini` sidesteps this by deferring to environment-specific mechanisms; for Keto the cleanest path is to have production deployers maintain their own keto.yml server-side.
3. **Dev is the primary audience** for repo-committed config. Production deployers know to customize; they don't need a full template.
4. **Splitting later is easier than merging later.** We can add `keto-production.yml` if production maintainers ever want a committed template. Starting unified keeps the config landscape simple.

Trade-off: the dev config and prod config are visually similar but subtly different, and production mistakes (e.g., leaving `leak_sensitive_values: true` by accident) are a risk. Mitigated by the inline header comment listing exactly which values production must change.

### DSN matches development.ini's pattern

Lingvodoc's `development.ini`: `sqlalchemy.url = postgresql+psycopg2://postgres@/lingvodoc`
Keto's `dsn`: `postgres://postgres@/keto?host=/var/run/postgresql&sslmode=disable`

Both connect as the `postgres` user via the Unix socket (`host=/var/run/postgresql`). Both rely on `pg_hba.conf` trust auth (configured in `.devcontainer/Dockerfile` lines 8-9). Unix socket + trust is the dev convention; consistent with how the main app connects.

Difference in syntax: Keto uses a generic `postgres://` scheme (Go driver), lingvodoc uses `postgresql+psycopg2://` (SQLAlchemy-specific).

### Log level `debug` + format `text`

`development.ini` sets `level = DEBUG` for both `logger_root` and `logger_lingvodoc`. Making Keto's default `debug` matches — verbose logs for dev, noisy but useful during migration and debugging.

`format: text` is human-readable; matches the console-style output of the main app in dev.

Production would flip these: `info` or `warn` level to reduce noise, `json` format for log aggregators (Loki, Elasticsearch, Cloudwatch).

### Bind to 127.0.0.1, not 0.0.0.0

The main lingvodoc app binds to `0.0.0.0:6543` because it serves external clients. Keto is the opposite: it's an internal service called only by the app running in the same container (or, in production, by the app on the same host). Binding to `127.0.0.1` enforces this at the OS level — even if port forwarding is misconfigured or docker-compose port mappings are added by mistake, external clients can't reach Keto.

Port publishing in docker-compose.yml already blocks external access (no `ports:` entry for Keto), but bind address is defense-in-depth.

### Namespace config as `file://` URL

Keto supports loading the OPL file via:
- `file:///absolute/path` — filesystem
- `http(s)://...` — remote fetch
- `inline://...` — embedded in keto.yml

`file:///etc/keto/namespaces.ts` is standard — installed-at-runtime by `init-lingvodoc.sh` (container) or by the deployment script (host). Same absolute path in both environments. Bare path (`/etc/keto/namespaces.ts` without `file://`) also works but `file://` is more explicit and unambiguous.

### REST API: primary transport for the app, plus ad-hoc debugging

Keto serves both gRPC and REST on the same bind address and ports. Chunk 5 chose REST (via `ory-keto-client`) as the app's transport — see that chunk's rationale. The same REST endpoints double as ad-hoc debug access: `curl 'http://127.0.0.1:4466/relation-tuples?namespace=dictionary&object=393_4'` is a much faster way to inspect tuple state than writing a Python harness, and requires no extra config.

Since Keto is bound to 127.0.0.1, external REST access isn't possible; this is safe.

### No `version` field

In older Keto versions, `keto.yml` had a `version` key indicating config schema version (e.g., `v0.6.0-alpha.1`). In v26.2.0 the field is marked optional in the config schema, has no default, and Ory's own example configs still carry the ancient `v0.6.0-alpha.1` value — evidence that nobody updates it and it's effectively vestigial. Omitting it is cleaner and won't trigger parse errors.

---

## Chunk (locked but not written): Special cases in Python wrapper

Three runtime-state special cases in `check_direct()` stay in Python, not synced to Keto:

1. **Anonymous view of Published/Limited-access perspectives** — for `subject_id = (cli, obj)`, unauthenticated users can view/preview if the perspective's `state` is `Published` or `Limited access`. This depends on mutable perspective state.
2. **`approve_entities` perspective-state bypass** — same perspective-state condition, for the specific subject `approve_entities`.
3. **Deactivated user** — `not user.is_active and action != 'view'` returns False regardless of grants.

Why Python, not Keto sync:
- Perspective state can change (Published ↔ Unpublished) via admin UI. Syncing to Keto would require SQLAlchemy event listeners and dual-write consistency handling.
- User `is_active` toggles similarly.
- Sync failures would create inconsistency where the DB says "Published" but Keto says otherwise, and permission checks would be wrong.
- Python pre-checks have the authoritative SQL data in hand (the wrapper already has DB access). A per-request cache amortizes the cost.
- Semantically identical to today's behavior, zero migration surprises.

## Chunk 5 rationale: Python Keto client (REST vs gRPC)

### The choice

Two viable ways to call Keto from a Python backend:

- **Approach A — gRPC via generated stubs.** Vendor Keto's `.proto` files from `github.com/ory/keto`, run `python -m grpc_tools.protoc` to generate `*_pb2.py` / `*_pb2_grpc.py`, commit the generated tree. Wrap the stubs in a thin client module with a module-level `grpc.Channel` singleton.
- **Approach B — REST via `ory-keto-client`.** `pip install ory-keto-client` (official auto-generated client, maintained by Ory from Keto's OpenAPI spec). Wrap its `PermissionApi` / `RelationshipApi` in a thin client module with module-level `ApiClient` singletons.

Chose Approach B.

### Research facts (April 2026)

- `ory-client` (unqualified) is **not** the correct package. It targets Ory Network (SaaS) — classes are `IdentityApi`, `OAuth2Api`, `FrontendApi`, etc. No Keto / relation-tuple / permission-check classes. The correct package for self-hosted Keto is **`ory-keto-client`** (PyPI, latest 25.4.0, published 2025-11-09).
- Ory does **not** publish official Python gRPC stubs. Stubs exist for Go / JS / Java / C# / PHP. Python users generate from `.proto` files themselves. No credible third-party wrapper exists on PyPI.
- Keto v26.2.0 REST **does** support `POST /relation-tuples/batch/check` (generated method: `PermissionApi.batch_check_permission`). So BatchCheck — the wildcard OR pattern's core dependency from Chunk 1 — is available in both transports; older Keto versions where batch-check was gRPC-only no longer apply.
- Lingvodoc backend uses `requests` / `urllib` across 24 files. No `grpcio` today.

### Performance comparison (localhost, small payloads)

|  | gRPC stubs | ory-keto-client REST |
|---|---|---|
| Per-call wire latency | ~0.3–0.8 ms | ~0.8–2 ms |
| Encode/decode CPU | Lower (protobuf) | Higher (JSON + pydantic v2 validation) |
| Connection pooling | HTTP/2 channel, stream multiplexing | urllib3 `PoolManager`, HTTP/1.1 keep-alive |
| Batched roundtrips per request (with BatchCheck) | 1 | 1 |
| Per-request overhead delta vs the other | baseline | **+0.5–1 ms wall + some CPU** |

With `Context.acl_check_if()` caching in front of `check_keto()` plus BatchCheck batching the wildcard OR pattern, a typical request makes one RPC either way. The per-request delta is real but small.

### Maintenance cost comparison

|  | gRPC stubs | ory-keto-client REST |
|---|---|---|
| Dependencies added | `grpcio`, `protobuf` (runtime); `grpcio-tools` (dev/build) | `ory-keto-client` (pulls `urllib3`, `pydantic` — already in tree) |
| First-time setup | Vendor `.proto` files, write generation script, fix protoc's relative-import quirks, commit generated tree | `pip install` |
| Committed artifacts | ~10 generated `.py` files (~200 KB) + vendored `.proto` | None |
| Keto version bump cost | Re-vendor protos, regenerate, check for breaking proto changes | `pip install -U` |
| Consistency with existing backend transport shape | New (no gRPC used today) | Exact fit (all out-of-process calls use HTTP clients already) |

### Why REST won

1. **BatchCheck parity removes gRPC's unique win.** The one historically-solid reason to pick gRPC over REST for Keto was gRPC-only batch operations. Gone as of recent Keto versions — both transports give the wildcard OR pattern in a single roundtrip.
2. **Official auto-maintained client.** `ory-keto-client` is regenerated from Keto's OpenAPI spec on each Keto release. A Keto bump becomes `pip install -U`. Generated gRPC stubs are our ongoing maintenance: regenerate, diff for breaking changes, commit, rinse, repeat — forever.
3. **Fits the backend's existing transport posture.** Zero new transport to learn, debug, or operationally support. Team mental model for "how does this service call another service" stays unchanged.
4. **Performance delta is real but small.** ~0.5–1 ms wall per request on localhost. We have no concrete load numbers for lingvodoc (peak req/s, p95 latency budget, CPU headroom), so "will this matter?" cannot be answered quantitatively here. Qualitatively, for linguistics-research workloads (human-facing, not high-throughput transactional) with BatchCheck + caching in front, it is very unlikely to register.

### When to revisit — gRPC as the explicit escape hatch

Flip the decision if any of these become true:

- Concrete measurement shows Keto calls visible in p95 request latency or in CPU profiles. (Speculation doesn't count — wait for data.)
- Keto moves off-box onto a separate server or container with a bridged network — HTTP/2 multiplexing starts paying off once calls traverse a real network stack.
- `ExpandTree` (subtree traversal) becomes needed — streaming RPCs play nicer in gRPC than in REST pagination.
- Ory drops the REST API in a future major version. Unlikely — it's part of the public OpenAPI contract — but not impossible.

Migration path if gRPC is needed later: proto files live at `proto/ory/keto/relation_tuples/v1alpha2/` in `github.com/ory/keto` (v26.2.0 at time of writing). Services: `CheckService` (`Check`, `BatchCheck`) and `WriteService` (`TransactRelationTuples`, `DeleteRelationTuples`). The public API of `keto_client.py` (`check`, `batch_check`, `write_tuples`, `delete_tuple`) is designed to be transport-agnostic; only internals change. No caller of the wrapper needs to be touched.

### Making the decision legible in code

The top-of-file docstring in `lingvodoc/lingvodoc/keto_client.py` carries the decision and the escape-hatch pointer explicitly. Future maintainers don't need to dig into rationale.md to understand why the file is shaped the way it is — the module itself says so. The comment is mandatory, not optional.

### Endpoint URLs in `.ini` config, not hardcoded

Keto's `read_url` and `write_url` live in a `[keto]` section of `development.ini`, not as module constants. Rationale:

- **Matches existing convention.** The backend already externalizes per-environment service endpoints — `[cache:redis:args]` for Redis, `sqlalchemy.url` in `[app:main]` for Postgres. Keto endpoints follow the same shape.
- **Production deployment flexibility.** Production may put Keto on a different host (e.g. a sidecar, a shared internal endpoint, a TLS-fronted URL). Hardcoding localhost would force a code change per deployment topology.
- **Test isolation.** Tests can point at a throwaway Keto instance (or stub) via a test-specific `.ini`.

The `keto_client.configure()` signature is minimal (`read_url`, `write_url`) because those are the only two per-environment knobs. If production ever needs TLS, client certs, or timeouts, those become additional kwargs — same pattern.

Defaults stay baked into the module constants so code paths that bypass the Pyramid app factory (unit tests, the Chunk 6 migration script, ad-hoc scripts) don't require explicit configuration. The defaults point at localhost, matching the dev-container deployment.

Committed `production.ini` does not get a `[keto]` section. This isn't because we're leaving room for deployers to extend a template. The committed `production.ini` has not been updated since its initial commit, and real production runs on a custom config file maintained server-side — so touching the committed version would not reach any actual production environment. The production `[keto]` section goes into the server-side custom config, same place the real DB DSN, SMTP credentials, and cache settings live. Consistent with Chunk 4's keto.yml decision: prod config is owned server-side.

---

## Chunk 6 rationale: Data migration script

### Why paster.bootstrap + lingvodoc/scripts/

Existing lingvodoc scripts in `lingvodoc/scripts/` (approve.py, deleted_at_fix.py, initializedb.py) all follow the same shape: `python -m lingvodoc.scripts.<name> <config_file>`, with `pyramid.paster.bootstrap(config_path)` for SQLAlchemy and `lingvodoc.models.DBSession` for ORM access. Reusing this shape means:

- Zero deviation from established patterns — future maintainers recognize it instantly.
- `paster.bootstrap()` runs the full app factory, which reads `.ini` and calls `keto_client.configure()` (Chunk 5). The migration script gets properly-configured Keto endpoints for free — no duplicated config-reading logic.
- Same `.ini` the app uses → same Keto instance. No migration-specific config file.

Alternatives considered:
- **Alembic migration** — wrong tool. This migrates runtime permission *data* (user-to-group rows), not schema. Alembic also makes it awkward to call out to Keto from inside a SQL migration.
- **Standalone script with its own argparse + DB setup** — more boilerplate, no benefit over reusing `paster.bootstrap`.

### Keto's non-idempotent insert — verified, not assumed

The initial Chunk 6 sketch assumed that Keto's patch-insert would be idempotent on duplicate tuples (no-op on match), which would let the migration script re-run safely without extra guards.

**Verified against Keto source at `internal/persistence/sql/relationtuples.go:InsertRelationTuple`:**

- Every insert generates a fresh `shard_id = uuid.Must(uuid.NewV4())`.
- Primary key is `(shard_id, nid)` — unique on the randomly-generated UUID, not on tuple content.
- No unique constraint on `(namespace_id, object, relation, subject_*)`.
- The only `ON CONFLICT DO NOTHING` in the codebase is on `uuid_mapping` (string→UUID table), not on relation tuples.

Consequence: `PATCH /admin/relation-tuples` with an insert on an already-existing tuple returns 204 No Content and silently creates a duplicate row. Re-running the migration naively multiplies all tuples.

There is no `if_not_exists` flag, no upsert mode, no documented idempotent-insert pattern. This is a Keto design choice (tuples are identified by shard_id, not content) and won't change in v26.x.

Implication: the migration script must explicitly guard against re-runs.

### Safety-first reset strategy (default abort, explicit `--reset`)

Given non-idempotent inserts, three design options considered:

1. **Always delete-then-insert (no flag).** Clean semantics but dangerous — an operator running "just to verify" would silently wipe state.
2. **Default abort if non-empty; `--reset` for explicit clean-slate.** Safe by default, opt-in for destruction.
3. **Skip-if-exists dedupe.** Pre-query every tuple, skip those that exist. For 440k tuples → 440k extra reads. Prohibitively slow.

Chose (2). Operator semantics:
- First run on empty Keto: just works.
- Re-run: aborts with a message pointing at `--reset`.
- `--reset`: explicit permission to wipe target namespaces first.

Dev iteration: `--reset` liberally. Prod: run once on empty Keto; future accidental invocations fail safely.

### Batch size = 1000 default

Math for 440k tuples at localhost latency (~5-10 ms/request):

| Batch | Requests | Estimated wall-clock |
|---|---|---|
| 500 | 880 | ~4.4-8.8 s |
| 1000 | 440 | ~2.6-5.3 s |
| 2000 | 220 | ~1.8-3.5 s |
| 5000 | 88 | ~1.1-2.2 s |

Diminishing returns set in around 1000-2000 as TCP/HTTP overhead becomes small relative to JSON encoding. At 5000, payload size (~1 MB) stops helping.

Chose **1000** — inside the sweet spot, ~3 s total for prod data, failure blast radius is one batch. `--batch-size` flag lets operators tune if they hit a specific bottleneck.

### Time-based progress, not batch-based

User preference: "not more than several times per second." Time-based reporting is rate-agnostic — whether the script takes 3 s or 30 s, cadence is bounded. Batch-based reporting would flood the log if Keto is fast or go silent for long stretches if Keto is slow.

Chose 0.5 s threshold → ≤ 2 lines/sec, comfortably inside "several per second." Each line shows total tuples migrated and elapsed time.

### Retry transient, abort data errors

**Retry transients** (connection refused, timeout, 5xx): migration is a multi-second process against a local service; brief glitches happen (restart, blip). 3× exponential backoff (1s, 2s, 4s) = max 7 s delay per batch. If all retries fail, real problem — abort, operator investigates.

**Abort on data errors** (malformed group row, e.g. cid=NULL + oid=NULL + override=false): silently skipping would leave permissions un-migrated and users confused why they can't edit things. User prefers loud abort: debug on dev, pull fresh prod snapshot to dev, iterate until all group rows are well-formed, then run on prod with `--reset`.

### In-script verification, not deferred to Chunk 11

Chunk 11 is about *shadow mode*: dual-running `check_direct()` and `check_keto()` to compare per-request results on live traffic. Different purpose.

After-migration verification is simpler: for each target namespace, count SQL rows that would produce tuples there vs actual Keto tuple count. Mismatch → log details, non-zero exit.

Keeping this inside the migration script matches operator expectations — the person running the migration wants immediate "did it work?" feedback. Deferring to a separate shadow-mode phase adds friction. Shadow mode in Chunk 11 remains orthogonally useful (it verifies check *semantics*, not just tuple counts — they can disagree if namespace encoding is buggy).

### What Chunk 11 looks like in our dev-only environment

We don't have production traffic to shadow against. So for the duration of Keto plan work, Chunk 11 shadow mode = **one full test-suite run against a Keto-aware backend with `shadow_mode = true` enabled**. That single run produces both signals at once:

- **Per-call semantic signal**: `[keto-shadow] mismatch: ...` log entries. Zero entries across the full suite = `check_keto` and `check_direct` agreed on every exercised path.
- **Aggregate behavioral signal**: test pass/fail counts vs the pre-Keto baseline (iterative plan's `baselines/`). During the shadow window `check_shadow` returns `check_direct`'s answer, so pass-count deltas are attributable to code churn elsewhere; but a regression correlated with a shadow mismatch log entry points at a real `check_keto` bug.

Implication: we do NOT need a separate "post-Keto test-pass baseline" produced elsewhere. The Chunk 11 run **is** that baseline. Same run, both signals. See plan.md Chunk 11 section for the operational placement (main dev stack with template-DB-isolated stable for non-interfering concurrent work).

---

## Runtime grant-write inventory (for Chunk 8 refactor)

Investigation during Chunk 6 planning surfaced the full set of runtime permission-grant sites. Originally Chunk 8 was expected to be a small patch (flip 3 `check_direct()` callers). The write side turned out to be wider than the read side: old grant writes are scattered across ~44 sites in 12+ files. This section captures the inventory so it doesn't need to be re-discovered when Chunk 8 executes.

### Findings

**Central helper: [utils/creation.py:74 `add_user_to_group()`](../../lingvodoc/lingvodoc/utils/creation.py#L74)** — 23 call sites across 15 files. A single change to this function covers the majority of grant flows. Trivially simple:

```python
def add_user_to_group(user, group):
    if user not in group.users:
        group.users.append(user)
```

**Bypasses the helper — direct `.users.append(user)` / `.groups.append(group)`:**

| File | Line(s) | Shape |
|---|---|---|
| `utils/creation.py` | 936 | `group.users.append(user)` (same module that defines the helper) |
| `views/v2/dictionary.py` | 897 | `group.users.append(user)` |
| `views/v2/views.py` | 226, 244, 261, 1039 | `winner.users.append(user)` / `group.users.append` |
| `views/v2/userrequests.py` | 153, 227, 233, 413, 419 | Mix of `.users.append(user)` and `admin.groups.append(group)` (bidirectional relationship, same effect) |
| `views/v2/merge.py` | 178, 191, 341, 354 | `existing.users.append(user)` / `new_group.users.append(user)` |
| `schema/gql_userrequest.py` | 181, 248 | `group.users.append(user)` / `admin.groups.append(group)` |

**Raw SQL insert (bulk):**
- `views/v2/sync.py:276` — `user_to_group_association.insert().values(user_id=..., group_id=...)`. Bulk insert used during sync; bypasses ORM entirely.

**Organization membership (different table, `user_to_organization_association` → `organization:X#members@User:Y` tuples):**
- `views/v2/organization.py:87, 160`
- `schema/gql_organization.py:234`
- `schema/gql_userrequest.py:260`

**Revocation sites — `.users.remove()` / `.groups.remove()`** (inventoried 2026-04-21 during Chunk 8 prep, while pre-Keto baseline ran in background):

| File | Line(s) | Shape |
|---|---|---|
| `utils/creation.py` | 933 | `group.users.remove(user)` |
| `views/v2/dictionary.py` | 1008 | `group.users.remove(user)` |
| `views/v2/merge.py` | 176, 189, 339, 352 | `group.users.remove(user)` (paired with the `.users.append` sites at 178, 191, 341, 354 — atomic move-user pattern) |
| `views/v2/organization.py` | 172 | `organization.users.remove(user)` (org membership revoke) |
| `views/v2/organization.py` | 177 | `group.users.remove(user)` |
| `schema/gql_organization.py` | 247 | `dborganization.users.remove(user)` (org membership revoke) |
| `schema/gql_organization.py` | 252 | `group.users.remove(user)` |

Total: 10 sites across 4 files (creation, dictionary, merge, organization). Of these:
- 2 are organization-membership revocations (need `remove_user_from_organization`)
- 8 are group-permission revocations (need `revoke_user_permission`)

**Group-deletion sites** (`DBSession.delete(group)`) — 3 sites in `views/v2/views.py` (lines 228, 246, 263). These are part of a Group-deduplication flow that consolidates duplicate Groups for the same `(basegroup, subject)` pair into a "winner" Group. Users migrate from deleted to winner via `.users.append` (already inventoried). **Net Keto effect: nil** — the same `(basegroup, subject_id, user)` triple still exists, just under a different Group.id (which Keto doesn't track). These sites do NOT need helper coverage.

**Refreshed grant-site count (2026-04-21):**

| Pattern | Production sites | Notes |
|---|---:|---|
| `add_user_to_group(user, group)` callers | 18 (across 13 files) | Single-helper change covers majority. Original rationale said 23/15; refreshed grep shows 18/13 (some files lost callers since rationale was authored). |
| Direct `.users.append(user)` / `.groups.append(group)` | 17 | Plus 3 `winner.users.append` in `views.py` group-merge flow. |
| Raw SQL bulk insert | 1 (`sync.py:276`) | Bulk path. |
| Org membership append | 4 | Different table (org_user_association). |
| **Grant total** | **~40** | |
| `.users.remove(user)` / `.groups.remove(group)` | 10 | Inventoried this session. |

**Net inventory:** ~50 sites total (40 grants + 10 revocations) across the same set of files.

**Dead code to delete** (admin-only mutations / helpers with zero callers, and no Keto analog):
- `schema/gql_basegroup.py:80 CreateBasegroup` — admin-only GraphQL mutation. Introduced in commit `b61e2cf6` together with `AddUserToBasegroup`; no substantive changes since. **No Keto analog** — basegroups are defined statically in `namespaces.ts` and loaded at Keto daemon startup. There's no runtime path to create a basegroup in the Keto model.
- `views/v2/views.py:280 add_role()` — helper that creates BaseGroup + Group + user_to_group_association. Defined but never called anywhere in the codebase. Same "no Keto analog" issue as `CreateBasegroup`.

Not relying on test absence as a strong signal here: `lingvodoc/tests` is largely non-maintained overall (confirmed with project lead), so "no tests" applies to much of the codebase — the stronger evidence is zero non-test, non-dead callers.

#### Reconsidered 2026-04-20: AddUserToBasegroup kept as thin wrapper

**Original stance** (earlier in this session): remove `AddUserToBasegroup` alongside `CreateBasegroup` and `add_role` — same provenance (commit `b61e2cf6`), same "zero frontend callers" property, admin use via Keto API/CLI directly.

**Flip** (after revisiting): keep `AddUserToBasegroup` as a thin wrapper that calls `grant_user_permission_wildcard(user_id, bg.subject, bg.action)`, dropping the now-redundant Group lookup/create (Keto has no Group object). Body shrinks to ~5 meaningful lines: auth check, basegroup lookup by name, single helper call.

Key asymmetry distinguishing it from `CreateBasegroup` and `add_role()`:

- `CreateBasegroup` + `add_role()` **create new basegroups at runtime** — structurally incompatible with Keto's static `namespaces.ts` model. No wrapper is possible; removal is the only option.
- `AddUserToBasegroup` **operates on an existing (namespace-defined) basegroup** — maps cleanly to a single Keto tuple write. Wrapper is both possible and ~trivially small.

Why flip the removal decision:

- **Asymmetric future-proofing.** Maintenance cost for a wrapper calling one stable primitive is essentially zero — it only breaks if `grant_user_permission_wildcard`'s signature changes, which we control. Rebuild cost if an external admin caller surfaces later (99% confident none exist, but not 100%): design + implement + review + deploy, possibly under time pressure.
- **External-caller confidence.** Project lead estimates 99% that no external scripts / ops tooling call `AddUserToBasegroup` today. The 1% residual covers the speculative-external-scripts case that a pure grep can't rule out.
- **GraphQL API stability.** If an external caller does exist, removing the mutation is a breaking change they'd have to discover via a failure; preserving it as a wrapper is invisible to them.

`CreateBasegroup` and `add_role()` removal stays — the structural-incompatibility argument for them is not affected by this reconsideration.

### Approach: consolidate into a small family of helpers

Instead of instrumenting each of the ~44 sites with a Keto dual-write, refactor them into a small family of designated grant/revocation helpers. Each helper writes SQL and mirrors to Keto atomically (within the same logical operation). Tentative surface:

| Helper | Use | Replaces |
|---|---|---|
| `grant_user_permission(user, basegroup, object_ref)` | Single grant | `add_user_to_group` calls + ~17 direct `.users.append` sites |
| `grant_user_permissions_bulk(entries)` | Bulk | `sync.py` raw SQL insert |
| `revoke_user_permission(user, basegroup, object_ref)` | Ungrant | Any `.users.remove()` / DELETE on `user_to_group_association` sites (inventory at execution time) |
| `add_user_to_organization(user, org)` | Org membership | `organization.users.append` sites |
| `remove_user_from_organization(user, org)` | Unmember | Any inverse (inventory at execution time) |

### Why this is better than mirror-in-place

- **Single source of truth** for permission-state mutations. Future maintainers know exactly where grants happen.
- **Bulk ops get a first-class signature.** `sync.py`'s raw SQL becomes a proper helper call; bulk efficiency is preserved via a bulk Keto write underneath.
- **Smaller audit surface.** Verifying Keto parity means reading ~5 functions, not 44 sites.
- **Easier to add invariants later** (dedup, rate-limiting, audit logging) — change the helper, not every caller.

### Negatives and mitigations

1. **Refactor blast radius.** ~12 files changed in the Chunk 8 PR. Mitigation: the Chunk 8 refactor is SQL-only (no Keto involvement yet), preserving exact existing behavior — Chunk 9 adds Keto mirroring on top as a separate, reviewable change. Separates "am I still doing the right thing" from "am I now also doing the new thing."
2. **Semantic drift risk.** Some sites may have subtle differences (dedup checks, flush/commit boundaries). Mitigation: per-site review as part of Chunk 8; document any exception inline.
3. **Dual-write atomicity.** If SQL succeeds but Keto fails, stores diverge. Mitigation during cutover: SQL remains authoritative, Keto failures log a warning; shadow mode (Chunk 11) surfaces drift. Post-cutover would want stricter cross-store coupling — out of current scope.
4. **No test safety net.** `lingvodoc/tests` is largely non-maintained. Mitigation: manual spot-checks at per-site review; shadow mode as indirect verification (any refactor bug would produce check-result mismatches between `check_direct` and `check_keto`).
5. **Revocations not yet inventoried.** The ~44-site inventory above is grants only. Removal sites (`.users.remove()`, DELETE on `user_to_group_association`) exist and need to be covered by the helper family. Inventory as first step of Chunk 8 execution.

### Why this lives in Chunk 8+, not Chunk 6

Chunk 6 (migration script) is a snapshot operation — reads current SQL state, populates Keto once. Runtime grant-writes happen after migration but before or during cutover; they're a separate concern with a separate solution. The migration is correct as designed.

---

## Dual-write strategy (Chunk 9)

### The problem

Permission grants must agree between SQL (legacy `user_to_group_association`, written for backwards compat with `check()` / `groupfinder()`) and Keto (new authoritative store post-cutover). The two are separate stores with separate transaction scopes. There is no built-in distributed-transaction mechanism for our setup: Keto doesn't support XA, and Keto is accessed via REST/gRPC rather than direct SQL even though its data lives on the same Postgres server.

This is the classic dual-write problem; standard patterns each trade off different properties.

> **Scope clarification** (added 2026-04-23 during Chunk 11.5 discussion):
> "Eager synchronous" (chosen row in the table below) is a property of the
> **Keto write step** — when does the Keto RPC happen relative to the
> enclosing SQL transaction. It is orthogonal to the **SQL-mirror
> duality** (whether there's a legacy SQL write AT ALL), which is
> explicitly transitional: Chunk 12 drops the legacy tables, at which
> point there's no SQL mirror to do, and the eager-synchronous property
> continues to apply to the Keto write alone. The PG-sequence
> monotonicity + reconcile-cleanup argument for orphan safety survives
> the SQL-drop unchanged: the enclosing SQL transaction still exists
> (for the object creation itself), the Keto write still happens
> eagerly inside it, and a rolled-back transaction still retires its
> consumed sequence IDs permanently → orphan Keto tuples still reference
> IDs no future legitimate object will receive.

### Alternatives considered

| Approach | Mechanism | Pros | Cons | Verdict |
|---|---|---|---|---|
| Best-effort after commit | SQL commits, then Keto write attempted; failures logged, resolved later | Simple; tolerates Keto outages | Temporary inconsistency between commit and Keto write. Useful for long pre-cutover dual-write periods, which a maintenance-window cutover doesn't have. | Rejected (no use case) |
| Queued before-commit hook | Helpers queue Keto writes on the active transaction; transaction hook drains queue just before commit; failure aborts transaction | Fewer orphans (writes only happen at commit time) | **Intra-request grant-then-check returns false negative** in batched GraphQL: query 1 grants → queue; query 2 in the same request checks → Keto doesn't have the tuple yet → false negative. Verified via [views.py:1167](../../lingvodoc/lingvodoc/views/v2/views.py#L1167) (single savepoint wraps entire GQL execution; batched queries share one transaction) and [query.py:9316](../../lingvodoc/lingvodoc/schema/query.py#L9316) (one Context per HTTP request, shared by all queries in batch). | **Rejected (correctness bug)** |
| Queued + Context.acl_cache update for visibility | Queue Keto writes for hook AND update the Context's per-request `acl_cache` so intra-request checks see pending grants | Fewer orphans + intra-request consistency | Significant plumbing through Context; grant helpers need access to the GraphQL Context; doesn't generalize to non-GraphQL callers (scripts, maintenance tasks) | Rejected (complexity not justified) |
| **Eager synchronous write** | Helper does SQL flush, then immediately calls `keto_client.write_tuples()` before returning. Keto state is current before any subsequent code runs. | Simplest; intra-request checks naturally consistent (Keto already has the tuple); no retry-duplicate problem (lingvodoc's `pyramid_tm` runs with default `attempts = 1` — no automatic transaction retry); localhost Keto write is ~1–2 ms, negligible | Orphans on rollback (harmless given PG sequence non-rewind + reconciliation cleanup) | **Chosen** |
| Compensating delete after SQL commit | SQL commits, Keto write attempted; on Keto failure, delete the just-created SQL state | Atomic from user's POV in success cases | UX wrinkle ("created then disappeared" if user got a 200 response before compensation); per-object-type compensation logic; compensation can also fail; race conditions during the inconsistency window | Rejected |
| Transactional outbox | SQL transaction writes domain change AND outbox row atomically; async worker drains outbox to Keto with retries | Strongest guarantees under arbitrary failures | Overkill for localhost Keto + small scale: new table, async worker, monitoring, poison-message handling | Reserved for future |

### Why eager synchronous wins for lingvodoc specifically

1. **Intra-request consistency comes for free.** Code reading confirmed batched GraphQL requests share one Context, one transaction, and one savepoint ([views.py:1167](../../lingvodoc/lingvodoc/views/v2/views.py#L1167)). Today's `check_direct()` works intra-transaction because of SQL autoflush + MVCC; eager Keto writes preserve the same guarantee for `check_keto()`.
2. **No retry-duplicate problem.** Lingvodoc uses `pyramid_tm` but with default config (no `tm.attempts` setting → 1 attempt, no automatic retry). Grant helpers don't run twice per request; eager writes don't duplicate Keto tuples. Confirmed by grep: no `tm.attempts` set in any `.ini` file.
3. **Localhost Keto.** Synchronous write to Keto is ~1–2 ms. Negligible latency hit on the grant path.
4. **Sequences don't rewind.** PG documents `nextval()` as explicitly non-transactional: "once a value has been fetched it is considered used and will not be returned again." (PG docs §9.17 "Sequence Manipulation Functions".) An ID consumed by a rolled-back transaction is permanently retired. Orphan Keto tuples reference IDs that no future legitimate object will receive.
5. **Reconciliation handles accumulated orphans.** Chunk 11's reconciliation script periodically drops Keto tuples whose objects/subjects don't exist in main DB. Same tool used at backup-restore time (Chunk 12).

### The "why safe under rollback" reasoning (record this in source comments)

> Eager Keto writes during a transaction are safe under SQL rollback because PostgreSQL sequences are non-transactional — `nextval()` is never rolled back, so once an ID is consumed it is permanently retired. A Keto tuple written eagerly inside a transaction that later rolls back becomes an orphan referencing an ID that no future legitimate object will ever receive. Orphans are semantically inert (no `check_keto()` call against the orphan can occur because the underlying object doesn't exist), and accumulated orphans are cleaned up by reconciliation (Chunk 11 / Chunk 12 restore step).

### Edge cases for sequence-ID safety (not blockers)

These scenarios could in principle cause sequence-consumed IDs to be reused, defeating the orphan-safety argument:

1. **Manual `ALTER SEQUENCE foo RESTART WITH N`** — DBA action. Don't do that. If you must, also reset Keto.
2. **Restoring SQL from a backup that predates rollbacks** — covered by backup strategy (Chunk 12) which restores Keto separately and reconciles.
3. **Manual `INSERT ... VALUES (explicit_id, ...)` bypassing the sequence** — code review + don't-do-that guidance. Rare in this codebase.
4. **Sequence wraparound at 2^63** — millennia away at any plausible rate. Ignorable.

### Future-revisit triggers

Reconsider eager synchronous writes if any of these become true:
- `pyramid_tm` retries enabled (`tm.attempts > 1` in config) — eager would duplicate Keto tuples on retry; switch to queued + Context cache, or outbox.
- Keto moves off-box and sync latency becomes user-visible — switch to outbox (or accept the latency).
- Scale or throughput makes orphan accumulation excessive (reconciliation can't keep up) — switch to queued (fewer orphans) or outbox.

### What we did NOT consider necessary

- A *new* admin grant mutation in the app for emergency permission grants. `CreateBasegroup` stays removed (no Keto analog for runtime basegroup creation); `AddUserToBasegroup` is retained as a thin wrapper (see "Reconsidered 2026-04-20" above) which covers the admin-grant use case without introducing anything new.
- Cross-store transaction coordination (XA, two-phase commit). Keto doesn't support XA; the use case doesn't justify standing up a transaction coordinator.

---

## Backup strategy (Chunk 12)

### Hard requirement that drives the design

After cutover, permission state lives in Keto. SQL tables (`user_to_group_association` and friends) are vestigial — they continue to be written for backwards compat with `check()` / `groupfinder()`, but they are NOT to be read for permission decisions, and they are NOT to be used as a fallback source even in recovery scenarios. The point of the migration is to genuinely move permission state out of the main DB.

This requirement closes off the most architecturally clean backup approach.

### Options considered

| Option | Mechanism | Pros | Cons | Verdict |
|---|---|---|---|---|
| **A — Rebuild Keto from main DB on restore** | Skip Keto backups entirely. Migration script (Chunk 6) doubles as DR rebuild tool. | Zero cross-DB consistency problem; saves storage; Keto corruption recoverable any time | **Violates hard requirement** — backup process would derive Keto from `user_to_group_association`, defeating the divorce. Forward-incompatible if SQL permission writes are eventually removed entirely. | Rejected by requirement |
| **B — Separate Keto dump + reconciliation on restore** | `pg_dump` Keto's database immediately after main DB dump in cron. Restore: restore both, then reconciliation script removes orphans. | Permission state independently captured; consistent with divorce requirement; forward-compatible | Cross-store window between dumps creates inconsistency that must be reconciled; some asymmetries persist (see below); reconciliation script becomes load-bearing | **Chosen** |
| **C — Cluster-level pg_basebackup + WAL archiving (PITR)** | Replace pg_dump with physical cluster backup. Cross-DB consistency for free. | Architecturally cleanest; no reconciliation needed; absorbs Keto without special handling | Significant operational lift (WAL archiving, retention, recovery tooling); separate concern from Keto migration; current daily pg_dump infra would need to be replaced | Reserved for future — natural upgrade if RPO/RTO needs ever tighten |

Option C remains genuinely on the table for any future serious-DR work. It would obsolete this Chunk 12 design (backup absorbs Keto without special handling), but absent driving requirements the current pg_dump-based infra works.

### Research findings that informed the choice

- **PostgreSQL `pg_export_snapshot()` does NOT give cross-database consistency.** Tom Lane's pg-hackers thread (2011, still the design basis) establishes that snapshots are DB-scoped for vacuum safety — cross-DB import is "permitted but racy" because `GetOldestXmin` ignores the source DB's xmin when computing vacuum cutoffs in the target DB. `pg_dumpall` has never wired up cross-DB snapshot coordination.
- **`pg_basebackup` + WAL archiving (PITR) is the canonical cluster-consistent answer** in PG (Option C above).
- **Ory publishes no official backup guidance for Keto.** The "Prepare for production" docs are silent on backups. Community consensus on GitHub: "it's just Postgres, back it up normally" — which punts on cross-store consistency.
- **No `keto export/import` CLI exists.** Walking tuples via the API is possible but not a supported backup primitive (pagination tokens expire after 1h).
- **Reconciliation from authoritative store is a precedent pattern** (Elasticsearch rebuilt from primary DB, materialized views, CQRS read models, SpiceDB's Tiger Cache). We don't take that approach (Option A) because of the hard divorce requirement, but Option B's reconciliation step is a smaller version of the same pattern — orphan removal only.

### Backup design (Chunk 12 implementation sketch)

**Backup:** add a line to the daily cron that runs `pg_dump keto -Fc -f /backup/keto-YYYYMMDD.dump` immediately after the existing main DB dump. Window between the two dumps is seconds to minutes; some inconsistency is inherent and accepted.

**Restore:**
1. Restore main DB from main dump.
2. Restore Keto database from Keto dump.
3. Run `python -m lingvodoc.scripts.reconcile_keto <config.ini>` (script lives in Chunk 11).

**Reconciliation logic (Chunk 11):**
- Per namespace: list all Keto tuples (direct SQL on `keto.relation_tuples` is faster than API pagination; we have access).
- Cross-reference with main DB:
  - Compound IDs (`{cid}_{oid}`): check `(client_id, object_id)` exists in the corresponding lingvodoc table (Dictionary, Perspective, etc.).
  - Single int IDs: check exists in `Organization`.
  - User subjects (`User:{uid}`): check user exists.
  - Wildcard tuples (`__all__`): skip (no object to check).
- Any tuple referencing a non-existent object or user: delete via `keto_client.delete_tuple()`.
- Removal-only. Never adds missing tuples.

### Asymmetries accepted by this design

| Scenario | Outcome at restore time | Severity |
|---|---|---|
| Tuple granted between dumps for object created between dumps | Orphan tuple → removed by reconciliation | Clean |
| Tuple granted between dumps for object that existed at T1 | Tuple persists (extra grant compared to main-DB-T1 state) | Acceptable |
| Tuple revoked between dumps (object exists at T1) | Tuple missing in restored Keto (revocation effectively persisted) | Acceptable |
| Object existed at T1, deleted between T1-T2 (eager Keto-tuple delete fired during the deletion) → restored to T1 | Object exists in main DB but no Keto tuples for it → owner can't access | **Rare but real**; recovery via operator paths (below) |
| User existed at T1, deleted between T1-T2 → restored | Tuples for this user are missing in Keto | Same shape as above |

### Operator recovery paths for the "deleted-between-dumps" cases

When the rare missing-tuple case occurs in production restores, recovery is operator-driven. The in-app `AddUserToBasegroup` mutation (retained as a thin wrapper — see "Reconsidered 2026-04-20" above) covers the common case of re-granting a user a wildcard-level basegroup; Keto API/CLI handles the object-specific cases.

| Path | When | Cost |
|---|---|---|
| Other user with same access re-grants via normal mutations | Multi-user shared resources (most dictionaries with editors, all org-shared perspectives) | Low |
| Admin via retained `AddUserToBasegroup` GraphQL mutation | Wildcard-level basegroup grants (all-objects for a given subject/action) | Low — familiar app API |
| Admin via Keto REST API: `curl -X PATCH /admin/relation-tuples ...` | Object-specific single-owner private resources | Requires server shell access |
| Admin via Keto CLI: `keto relation-tuple create dictionary:393_4 edit User:5` | Same as above | Slightly nicer than curl |
| Admin direct SQL on Keto's `relation_tuples` table | Last resort if Keto API unavailable | Crude but works |

### Refinement considered but rejected

**"Derive missing owner permissions from object metadata + creation defaults."** Each lingvodoc object has a `client_id` (creator's client). Default permission sets per object type are encoded in creation code (e.g., `create_dictionary` grants owner permissions X/Y/Z). Reconciliation could in principle, for objects with no Keto tuples, look up the creator and apply default permissions — without reading `user_to_group_association`, so technically respecting the divorce.

Rejected because:
- Per-object-type default permission logic must be factored out and kept in sync with creation code forever.
- The frequency of the missing-tuple case (deleted-between-dumps + restore) is too low to justify the complexity.
- Operator recovery paths are simple and sufficient.

### Future-revisit triggers

- If RPO/RTO needs ever tighten significantly → migrate to Option C (pg_basebackup + PITR at cluster level), which obsoletes this Chunk 12.
- If Keto moves off-box → reconciliation logic stays the same (cluster-layout-independent), but the dump line in cron may need to point at a different host, and direct-SQL access for reconciliation may not be available (would need to pull tuples via Keto API instead).
- If the missing-tuple case becomes frequent enough to be operationally painful → reconsider the rejected refinement (derive from creation defaults), or explicit owner-permission backup tied to creation events.

---

## What we explicitly chose NOT to do

- **OPL rewrites for wildcards** — deferred; only useful if hierarchical inheritance is added later.
- **Separate Keto Postgres instance** — unnecessary, adds ops surface.
- **Keto as a docker-compose service** — unnecessary, adds network overhead.
- **Sync of perspective state / is_active to Keto** — fragile, no upside.
- **Migrate `check()` and `groupfinder()`** — legacy, out of scope. User said explicitly to leave them alone.
- **Admin user 1 bypass** — present in legacy `groupfinder()` but NOT in `check_direct()`. New `check_keto()` also doesn't add it; admin-ness is expressed via `__all__` wildcard grants on the relevant namespaces.
- **Scope to only live-used subjects** — basegroup has 15 subjects but GraphQL callsites touch ~6 live. We still migrate all 15 because the DB grants are there and any new call site would silently deny if a subject were missing.

## Open questions / deferred decisions

- ~~Whether to run a dual-write "shadow mode" period comparing old vs new results before cutover.~~ **Resolved 2026-04-23 → 2026-04-26**: pre-production shadow window discharged across four iteratives — Chunk 11 (`bnwqwkvb2` 274/397, 0 mismatches), Chunk 11.5 (`bzr8iowqa` 273/397, 0 mismatches), Chunk 11.7 (`bk7216j76` 273/397, 0 mismatches), Chunk 11.9 (`bql1perf1` 273/397, 0 mismatches). Production shadow recommendation to the future deployment plan stands — see "Production shadow as ultimate assurance" below.
- Production-side post-cutover monitoring (log-line / counter / metrics): deferred to deployment plan — production logging is ERROR-only so the dev-mode pseudocode doesn't transfer; final implementation choice depends on operational context that doesn't exist yet. See "Post-cutover monitoring" below.

## Why pre-rollout parity sweeps (Chunk 7.5)

Discussion 2026-04-22. Permission systems have a particularly nasty failure mode: wrong-allow leaks data, wrong-deny locks users out. Both surfaces are user-visible immediately. The default verification (Chunk 7's ~20 hand-picked spot-checks + Chunk 11's shadow mode) covers two ends of a spectrum:

- Spot-checks: high-confidence per-tuple but tiny coverage (20 tuples out of millions of possible permission combinations).
- Shadow mode: high coverage but only over what production traffic happens to exercise during the shadow window. AND per the deferred decision, we cannot guarantee a production shadow window will exist.

Pre-rollout parity sweeps fill the middle: high coverage AND deterministic, runnable on any data snapshot, time-budgetable. The six procedures (A/B/E/F/G/H) each catch a different bug class:

- A (exhaustive grant-row sweep) catches migration encoding errors on positive cases. Self-test is non-negotiable: a tool that silently reports "all clear" when broken is worse than no tool.
- B (random no-grant matrix sweep) catches false positives in `check_keto()` — granting access where none should exist.
- E (semantic edge cases) catches semantic errors in `check_keto()` body that other procedures might miss because their sample density is too low to hit specific quirks (anonymous + Published, deactivated user, approve_entities bypass, etc.).
- F (property-based fuzz) catches boundary bugs in encoding / wildcard logic that hand-picked or grant-derived sets miss.
- G (write-path verification) catches Chunk 9 write-through bugs. Read-side parity (A) doesn't exercise the write path; need this to verify both directions.
- H (Keto schema health) catches Keto config bugs — namespace.ts errors that the daemon loads but produces wrong answers from.

### Why not a "known divergence rules" exclusion list

Considered. Rejected on user feedback 2026-04-22.

The motivating concern was: `check_keto()` has an intentional difference from `check_direct()` — no by-organization fallback (per Chunk 7). A naive parity check could flag this divergence as a bug.

But: the divergence is unobservable in current data because `organization_to_group_association` has zero rows. Both functions return False for org-grant queries — the divergence is vacuous, not observable in test results.

Two future scenarios:

1. Org grants stay empty forever → parity checks keep passing because nothing exercises the divergence.
2. Org grants are reintroduced → the namespace schema (Chunk 3) and `check_keto()` body (Chunk 7) need redesign to handle them. The verification tool ALSO needs redesign at that moment.

In both cases an exclusion-rules list adds nothing of value. Worse, it actively hides the bug class it claims to filter — if a future maintainer forgets to add the org-fallback to check_keto, the exclusion rule would silently mask the resulting test failures.

Net: verification expects EXACT parity. If parity is ever expected to differ, that's a redesign moment for both sides, not an exclusion rule.

### How the procedures relate to time budgets

Procedures A and E are deterministic (run-everything; bounded by data size). B, F are random-sampled and runtime-bounded. G runs in proportion to grant-helper invocation count. H is fast.

Recommended initial budgets per the script README:
- A: full sweep (~minutes for current dataset, hours for production-scale).
- B: 60 minutes / 750K samples.
- E: seconds.
- F: 60 minutes.
- G: piggyback on test-suite (no separate budget).
- H: seconds.

Re-runnable at multiple time points: now (current data), pre-deployment (latest production snapshot), after any Keto-side design change. Same procedures each time.

## Why config-flag rollback (Chunk 10)

Discussion 2026-04-22. The original Chunk 10 design had rollback as "revert the 3-line commit + redeploy." That works but takes a deploy cycle (minutes to tens of minutes depending on the target environment).

For permission systems specifically — where the failure is user-visible-immediately and has data-leak / lockout consequences — minutes-of-mitigation is too long when there's a cheaper option.

Config-flag dispatcher pattern:

```python
def check(*args, **kwargs):
    if settings.get('keto.enabled', False):
        return check_keto(*args, **kwargs)
    return check_direct(*args, **kwargs)
```

Rollback becomes: edit ini line + restart pserve. Sub-minute on most setups. The architectural delta is ~10 lines (the dispatcher) plus one ini setting. Worth the rollback-time-saving when production shadow isn't available to pre-empt the need for rollback in the first place.

The dispatcher pattern survives the eventual `check_direct()` deletion in the cleanup chunk — at that point it becomes a thin pass-through that can be inlined OR kept as a feature-flag scaffold for future similar transitions.

Forward-fix path is also simpler: roll forward (flip flag back to true) takes the same sub-minute action once a fix lands.

## Post-cutover monitoring — concern noted, deferred to deployment plan

Discussion 2026-04-22. Concern: without production shadow, how do we detect post-cutover problems quickly?

Considered: a log-line-per-permission-check with (action, subject, allowed, user_id), enabling post-hoc grep analysis to detect anomalies (e.g., "denials for subject=X spiked 200× from a known-good baseline").

The lightweight version (a few log.info calls in acl.py) appeared "essentially free" in dev where logging is verbose. **But production logging is restricted to ERROR level only** — log.info would produce nothing in prod. To actually capture the metric in production requires one of:

- Dedicated permission-check logger with INFO level + own file + rotation (a few hundred LOC + ops decisions about log location, shipping, sizing).
- Counter infrastructure (Redis or in-memory + flush).
- Structured metrics emission to an observability stack (which doesn't yet exist for this app).

**None of these are "free."** Performance estimation on production traffic volume (permission checks happen on every authenticated request) becomes a real concern.

Decision: **defer to deployment plan**. The Keto plan documents the concern + provides the dev-mode pseudocode as a starting reference, but does not commit to an implementation choice or perf budget. The deployment plan is the right place to make those decisions because it has the operational context (what observability exists, what budget is acceptable, what the alerting story is).

Draft pseudocode for the deployment plan to adapt:

```python
# in lingvodoc/lingvodoc/acl.py — DEV/PRE-PROD ONLY pseudocode
import logging
log = logging.getLogger('lingvodoc.acl.audit')

def check(client_id, request, action, subject, subject_id):
    # ... dispatcher per Chunk 10 ...
    result = check_keto(...) if settings.get('keto.enabled') else check_direct(...)
    # Production logger is ERROR-only — this WOULD log nothing in prod.
    # Deployment plan replaces with appropriate observability.
    log.info(
        "permission-check action=%s subject=%s subject_id=%s user=%s allow=%s",
        action, subject, subject_id, client_id, result)
    return result
```

The deployment plan has full freedom to swap the log call for whatever makes sense (counter, structured event, dedicated logger with separate config). The Keto plan's responsibility ends at "raise this concern explicitly so the deployment plan addresses it."

## Production shadow as ultimate assurance — STRONG recommendation

The project's established practice is cold-cutover on functionality switches. For most changes (rename a function, add a column) this works fine. Permission systems specifically have a different blast radius:

- Wrong-allow → privacy/data leak. Visible to attackers and good-faith users alike.
- Wrong-deny → users locked out. Visible immediately as 403 errors.

Both modes accumulate during a cold-cutover incident; the duration of mitigation = duration-to-detect + duration-to-rollback. With config-flag rollback (above) the second term shrinks to sub-minute. The first term shrinks dramatically with shadow mode active in production.

**STRONG RECOMMENDATION to the future deployment plan**: reconsider the cold-cutover default for this specific change. Even a TIME-BOUND production shadow (e.g., 24 hours after cutover, both functions run, mismatches logged, behaviour is `check_keto()`'s answer; after 24 hours, drop `check_direct`) catches real-traffic bugs that pre-production verification cannot reach. The infrastructure for shadow mode is already built (Chunk 11 wrapper + ini setting); leaving it on for 24 hours past cutover is essentially free.

The compensating-controls layered defense is:

1. Pre-prod parity sweeps on production-data snapshot (Chunk 7.5) — gates the deployment.
2. Config-flag rollback (Chunk 10) — minimizes time-to-mitigation.
3. Production shadow window (deferred to deployment plan, RECOMMENDED) — minimizes time-to-detect + provides forensics.
4. Post-cutover monitoring (deferred to deployment plan, scaled per ops constraints) — catches what slips through 1+3.

Each layer is independent; missing any one reduces overall confidence. Production shadow is the highest-leverage of the deployment-plan-time choices because it's cheap-once-built and catches the bug class that pre-prod fundamentally cannot.

## Rollback playbook sketch (preliminary)

The deployment plan owns the final form. The Keto plan establishes the structure:

**Trigger conditions** (any of):
- Permission-related error rate spike on production observed via monitoring (subject to what monitoring exists per deployment plan).
- User-reported permission anomaly that reproduces.
- Shadow-mode mismatch rate above some threshold (if shadow active).
- Internal smoke test post-cutover failing where it passed pre-cutover.

**Rollback mechanism** (per Chunk 10 architecture):
1. Edit production ini: `[keto] enabled = false`.
2. Restart pserve (or production-equivalent server). Sub-minute typically.
3. All subsequent permission checks use `check_direct()` immediately.

**Verification rollback worked**:
- Smoke a known-permission GraphQL query that was failing post-cutover; expect success.
- Check log for `[keto-shadow]` lines (if shadow was active) — direction of dispatch should now match `check_direct`.
- Monitoring metrics return to pre-cutover baseline within minutes.

**Post-rollback debugging**:
- Shadow-mode mismatch logs (if available) point at the (action, subject, user) tuple that diverged.
- Re-run Chunk 7.5 procedures against the latest production-data snapshot to find any case the pre-rollout sweep missed.
- If the divergence reproduces in pre-prod, bisect the responsible code (Chunk 6 migration vs Chunk 7 check_keto vs Chunk 9 write-through).
- Fix in pre-prod, re-verify with Chunk 7.5 procedures, re-deploy with `[keto] enabled = true`.

**Forward operational guidance** for the future deployment plan to expand on:
- Response runbook (who is on-call, comms templates, SLO impact disclosure).
- Specific error-rate thresholds and alert routing.
- Whether the rollback is autonomous (alert → automated flip) or requires human go-ahead (alert → human pages → human flips).

These are deployment decisions, but the structure above gives the deployment-plan author a starting outline.

## Deployment-plan production-shadow framing (D7)

The production-shadow recommendation above is strong but not a hard requirement — the deployment plan cannot be gated on something that may not be operationally feasible at deployment time. The deployment plan SHOULD structure its procedure as one of two variants, explicit about the trade-offs:

**Variant A (with production shadow)** — primary recommendation:
- Shadow mode enabled for a fixed window (e.g., 24 hours, 7 days) post-cutover.
- Mismatch logs reviewed; zero-mismatch criterion before disabling shadow.
- Benefits: catches bug classes pre-prod cannot (production user distribution, production load patterns, production-only config combinations); validates cutover timing empirically; produces reconciliation data if residual drift exists.
- Cost: the shadow window's wall time + the infrastructure to review mismatches (already built per Chunk 11).

**Variant B (without production shadow)** — acknowledged alternative if A is operationally infeasible:
- Compensating controls: extended pre-prod soak time with broader parity sweeps (Chunk 7.5 over a week instead of a day); more aggressive cutover canary (flip flag for 1% of traffic first, verify, then 10%, then 100%); faster rollback drill as a gated deployment step.
- Explicit risk acknowledgment: the pre-prod-only approach leaves a known gap on production-only bug classes.

Choice belongs to the deployment-plan authoring. Record the chosen variant + compensations clearly in the deployment plan's approval record.

## Why Chunk 7.9 static site enumeration

The existing plan had no explicit catalog step before the refactor chunks (8, 9, 9.3). Without one, scope is defined by grep + recall, which reliably misses dynamic and near-dynamic call sites in a Python codebase.

### Static vs runtime discovery — complementary, not redundant

Static discovery (Chunk 7.9) and runtime poisoning (Chunk 9.5) catch different subsets of sites:

| | Static (7.9) catches | Runtime (9.5) catches |
|---|---|---|
| Named references in source text | ✓ | ✓ if test-exercised |
| References inside untested branches | ✓ | ✗ |
| `getattr(obj, dynamic_name)` | ✗ | ✓ if test-exercised |
| Reflection / metaclass-generated | ✗ | ✓ if test-exercised |
| Query args where the class is a variable (`DBSession.query(cls_var)`) | ✗ | ✓ if test-exercised |
| Admin scripts not in test suite | ✓ | ✗ |

Either alone leaves a class of misses. Together, coverage approaches "every reference in grep-reachable or test-reachable code."

### Why two phases (Python + DB) instead of one

Python-level static tools (`ruff --select=F821`, `python -c 'import ...'`) read the source text. They find every named reference to `BaseGroup`, `Group`, etc. They DON'T find:

- Raw SQL strings: `session.execute(text("SELECT ... FROM basegroup"))`. String content is opaque to Python static analysis.
- SQLAlchemy `Table(name, meta, autoload_with=engine)` definitions that reference tables by reflection. These resolve at reflection time, not import time.
- Alembic migrations — reference tables by string (`op.add_column("basegroup", ...)`), not by class.

DB-level discovery (rename tables, observe failures) catches all of these. Postgres's own RENAME error output even lists DB-side dependents (foreign keys, views, triggers) for free — no extra tooling.

### Why no `alembic upgrade head` step

If the DB is already at HEAD, `alembic upgrade head` is a no-op (all migrations marked applied; no SQL runs). It therefore cannot surface any references to legacy tables. Running it during 7.9b would add time without signal.

Alembic-migration concerns are real but belong to Chunk 12 (which ships the drop migration and verifies it on both at-HEAD and from-empty paths). Not to 7.9.

### Why rename instead of drop

`ALTER TABLE basegroup RENAME TO basegroup_OLD_PRE_KETO` is reversible via the inverse RENAME. `DROP TABLE basegroup CASCADE` is not — recovery needs a fresh restore from dump. Rename produces the same forcing function (any access fails with "relation basegroup does not exist") without the recovery cost. Multi-day 7.9b discovery is practical.

## D5 — list-parity symmetric with cross-verification

Original draft: check-parity (broad) + edge-case list-parity (narrow). Rationale: list-parity on an object subsumes check-parity on that object (check is a subset of tuple presence; list returns all tuples), so broad list-parity "covers" check-parity at lower cost.

### Why this was wrong

**Cross-verification catches bugs that symmetric coverage alone cannot.** Check and list go through different APIs on BOTH sides:

- Keto side: `/check` uses its permission-evaluation path (may use cached rewrites, subject-set expansion, etc.). `/relation-tuples` is a raw tuple query.
- Our side: `check_direct` walks the group graph (joins BaseGroup + Group + user_to_group_association). `list_direct` enumerates different shapes (iterates groups for an object; iterates user's group memberships).

A bug on either side — Keto cache incoherence between its two APIs, OR an asymmetry in our own helpers — only surfaces if both paths are exercised over the same data. If list-parity alone is "broad" and check-parity is only "edge cases," you miss the cross-verification coverage on the >>edge-case population.

### What symmetric broad coverage buys

Running BOTH check-parity and list-parity over the same sampled (user, object) population ensures:

- Check-only bugs (Keto cache stale, our check_direct off-by-one) surface in A vs B.
- List-only bugs (Keto list pagination, our list_direct enumeration wrong) surface in C vs D.
- Asymmetric bugs (divergence between check and list on same tuple) surface ONLY under overlap — the 30% cross-verification mandate.

### Production-ratio tilt

Production uses checks >> lists (every GraphQL field → one or more checks; lists are rare). A check-only bug slipping through has higher production impact than a list-only bug. So within symmetric broad coverage, check gets proportionally more runtime budget — not scope, but volume of samples and configured runtime of fuzz procedures. Not a big tilt (20-30%); the symmetric base remains.

### What "time allocated roughly equal" means operationally

If the full pre-rollout-sweep budget is 4 hours:
- A (check exhaustive grant sweep): 45 min.
- B (check random no-grant): 45 min.
- C (list parity objects): 60 min.
- D (list parity users): 30 min.
- E (semantic edge cases): 5 min.
- F (fuzz): 30-60 min.
- G, H: 10 min each.

Check procedures (A + B) = 90 min ≈ List procedures (C + D) = 90 min. Production-ratio tilt achieved through the `--samples` parameters of A and B being higher than C and D per unit of wall time.

## initializedb.py disposition (Chunk 12)

Post-Chunk-12, the legacy permission tables are dropped via alembic migration. `initializedb.py` (which seeds admin user + admin's legacy basegroups on fresh DB provisioning) becomes either broken or gutted. How to handle?

### The conundrum

`initializedb.py` is effectively a zeroth alembic migration: it populates the seed data that the alembic chain then evolves. If it writes to tables that later migrations DROP, two failure modes:

1. Crash: `initializedb.py` runs before the drop migration on a fresh DB, writes to basegroup, then the drop migration removes those rows. No harm, but brittle.
2. Incompatible chain: `initializedb.py` assumes tables that the drop migration removes. On fresh provisioning, the `alembic upgrade head` → drop happens → initializedb runs → crash trying to write to dropped table.

Either way, the from-empty rebuild path breaks.

### Mitigating observation

The real DB state is defined by the production DB snapshot, not by `initializedb.py + alembic upgrade`. Production is never rebuilt from empty. So this is a CI / dev-environment concern, not a production concern.

### Four options

**(a) Rewrite to Keto-only.** Post-Chunk-12, `initializedb.py` seeds admin via Keto write API (`RelationshipApi.patch_relationships`). Fresh-from-empty stays functional. Pros: maintains the capability. Cons: adds Keto-specific seeding code; coupling between CI-provisioning path and Keto.

**(b) Gut to stub.** Strip the permission-seeding code. `initializedb.py` does schema setup only. Document that fresh environments must restore from a prod dump (which has admin seeded). Pros: simplest. Cons: loses from-empty capability; every dev has to get a prod dump before anything works.

**(c) Parallel script.** Keep `initializedb.py` as legacy-era only (frozen). Create new `initializedb_keto.py`. Runtime picks one based on some flag. Pros: surgical; no shared code. Cons: code duplication; two paths to maintain.

**(d) Decoupled schema-setup + separate seeding step.** `initializedb.py` does schema setup. A new step (could be inside `initializedb.py` or a sibling `seed_permissions.py`) writes the permission seed. Pre-Chunk-12 both legacy and Keto seeding coexist; Chunk 12's removal only touches the legacy block. Pros: clean decoupling; minimal churn; coexistence-during-migration is natural. Cons: two-step provisioning where it was one-step.

### Decision: (d) — committed 2026-04-24

Reasoning:
- Coexistence during the migration window matters — pre-Chunk-12 environments still need legacy seeding to work.
- Chunk 12's removal is surgical: delete the legacy block, leave the Keto seeding.
- From-empty CI rebuild stays functional throughout; no per-environment surprises.
- Code-ownership clarity: one file for schema, one file (or section) for permissions — mirrors the schema-vs-data separation Alembic already assumes.

One coupling to track: if Chunk 8b's role catalog renames relations, the Keto-seeding step's relation names must track. Flagged in the Chunk 12 acceptance checklist.

Not a hard-locked decision — if Chunk 12 authoring surfaces a concern (e.g., the admin user's seed permissions are themselves dynamic and need runtime flags), revisit (c) as a fallback. (a) and (b) are unlikely to become preferred; they've been analyzed and don't win on any dimension.

## Cross-chunk dependency graph (D6)

The chunk numbering is mostly linear, but dependencies between chunks are not always sequential. Explicit graph:

```
Chunk 1  (Wildcards decision)        : no deps
Chunk 2  (Deployment/install) ✅     : no deps (Keto binary + config installable standalone)
Chunk 3  (namespaces.ts)             : depends on 2 (Keto daemon running, parses config)
Chunk 4  (keto.yml)                  : depends on 2
Chunk 5  (keto_client.py)            : depends on 2 (runtime Keto endpoints exist)
Chunk 6  (migrate_to_keto.py) ✅     : depends on 1, 2, 3, 4, 5
Chunk 7  (check_keto function) ✅   : depends on 1, 2, 3, 4, 5
Chunk 7.5 (pre-rollout parity)       : depends on 7 (+ Keto populated via 6)
Chunk 7.9 (static site enum)         : NO deps — pure source-code analysis
Chunk 8  (grant-write refactor)      : depends on 7.9 catalog
Chunk 9  (Keto write-through)        : depends on 5, 8
Chunk 9.3 (enumeration reads)        : depends on 5, 7.9 catalog + D1 API survey
Chunk 9.5 (runtime poisoning)        : depends on 8, 9, 9.3
Chunk 10 (cutover)                   : depends on 7.5 passing + 9.5 clean
Chunk 11 (shadow + reconciliation)   : depends on 7, 8, 9 (infra built); shadow window runs between 10 and 12
Chunk 11.5 (dispatch symmetry)       : depends on 11 shadow clean (baseline behavior to preserve); unblocks Chunk 10 as genuine flag flip + Chunk 12 as surgical library-internal change
Chunk 12 (alembic drop + init-db)    : depends on 9.3 reader-migration complete + 11 clean + 11.5 complete + "no-legacy-access" criterion (7.9 catalog + 9.5 clean)
```

### Parallelism implications

- Chunk 7.5 can run concurrently with 7.9 → 8 → 9 → 9.3 → 9.5 (7.5 only needs check_keto + Keto populated; it doesn't need the refactor work).
- Chunks 3, 4, 5 can run in parallel once 2 is done.
- Chunk 11's infrastructure build can overlap with 8/9/9.3; only the shadow WINDOW sequentially depends on 10.

### Execution ordering implications

- **Cutover (Chunk 10) depends on both** 7.5 passing AND 9.5 clean. Neither alone is sufficient: 7.5 verifies Keto data parity; 9.5 verifies no remaining legacy reads in code.
- **Chunk 12 depends on 9.3 reader-migration AND 11's shadow being clean** (real-traffic verification) AND on the "no-legacy-access" criterion (7.9 + 9.5 together). The 9.3 reader-migration prereq is load-bearing: any unmigrated `for user in group.users` / `for group in user.groups` site would crash post-Chunk-12 when the legacy tables drop. (Originally framed as "deferred to cleanup release (future)" in earlier acceptance.md notes; that framing is wrong for the read-side migration — it's a Chunk-12 prereq, not a post-cutover follow-up.)


## Chunk 9.3 — basegroup_id wire format: Approach A (adjusted) vs Approach B

**Context**: Chunk 9.3 rewrites the `resolve_roles` family and the `add/delete_{dictionary,perspective}_roles` mutations to read from and write to Keto. The Keto side uses relation NAMES (strings like `"owner"`, `"can_edit"`), not integer ids. The existing GraphQL/REST wire format uses `basegroup_id` INTEGERS (e.g., `roles_ids: [Int]!`). Closing the gap requires a choice about wire format.

### D1 API survey (2026-04-24)

Frontend inspection of `lingvodoc-react`:
- ONLY ONE file in the entire frontend uses `basegroup_id`: `src/components/RolesModal/component.js`.
- All usages are **opaque-handle** (category (i) per D1 framing): integer match for set membership (`role.roles_ids.indexOf(group.id) >= 0`), integer passthrough in mutation inputs, React render key.
- ZERO semantic integer checks (no `if id == 5 then owner` patterns).

Internal backend scripts audit:
- ZERO hardcoded numeric basegroup IDs in backend code. Every site looks up basegroups dynamically by `(subject, action)`.
- Confirms no hidden consumers; the wire-format boundary is the ONLY place integers are exposed.

External consumers:
- No mobile apps, no documented third-party REST API consumers. Single frontend installation confirmed.

### Approach A (adjusted, selected) — dual-format transitional release

Emit and accept BOTH `roles_names: [String]!` (new canonical) AND `roles_ids: [Int]!` (deprecated, legacy-compat) during a transition release. `ROLE_CATALOG` in `permissions.py` handles `name ↔ id` translation for the legacy branch only. Frontend updated to use `roles_names`. Legacy path removed in a later cleanup PR (any release).

**Pros:**
- Cleaner final state; no permanent translation shim.
- Wire format self-documenting (`"can_edit"` vs opaque `5`).
- Smaller backend code surface long-term.
- No theoretical drift risk if basegroups ever changed (they don't).
- Frontend code more readable to new contributors.
- Aligns with the migration's stated goal (drop legacy permission things as completely as possible). `roles_ids` IS a legacy permission artifact.
- Doing A inline avoids doing B then A sequentially — less total work over time.

**Cons:**
- Requires coordinated frontend+backend deploy (but see "Coordinated FE+BE deploys are routine" in `~/.claude/memory/project_coordinated_deploys.md` — in lingvodoc this is routine, not a cost center).
- Dual-format during transition = slightly larger code surface for one release (small: one extra field + one extra mutation param + ROLE_CATALOG constants).
- Deploy gap between backend and frontend needs handling — compensating strategy is the dual-format window (backend accepts both formats, frontend can deploy independently within that window).
- Tests need updates (but legacy `roles_ids` coverage remains valid during the dual-format release; test updates can be deferred).

### Approach B (considered, rejected) — catalog shim, preserve wire format

Bidirectional `ROLE_CATALOG` in `permissions.py` as a PERMANENT translation layer. Backend resolvers convert relation names from Keto → integer ids via the catalog; mutations accept ints → look up relation names. Wire format unchanged; frontend untouched.

**Pros:**
- Backend-only deploy; zero frontend coordination.
- Migration risk minimized (one repo to change, one rollback path).
- Catalog is small (33 entries; basegroup frozen) and centralized.

**Cons:**
- Persistent translation layer; one more thing to maintain (marginal cost).
- Wire format remains opaque-int-coded; leaves legacy baggage visible in the GraphQL schema.
- Does NOT fully complete the "drop legacy permission things" migration goal — it preserves a legacy-shaped API.
- Creates a detour: B now + A later is MORE total work than just A now. A follow-up cleanup PR would likely happen anyway once the team realizes the wire format is the last legacy artifact.

### Decision: Approach A (adjusted)

Selected 2026-04-24 after user input clarified that:
1. Coordinated FE+BE deploy is routine in lingvodoc (not a cost center).
2. Single frontend consumer (one file) — coordination surface is minimal.
3. Migration goal argues for A: B would preserve a legacy-shaped API.
4. Sequential B-then-A is wasted work; A-now saves the detour.

Adjusted shape:
- Transition release: dual-format (`roles_names` added; `roles_ids` kept deprecated). Both paths work. Deploy backend + frontend together.
- Cleanup release: remove `roles_ids`, `rolesIds` params, and `ROLE_CATALOG`. Quiet removal; any future release.

Full file-by-file impact + the dual-format handshake documented in `chunk_9_3_api_survey.md` (survey doc, v2 rewrite of the original Approach-B recommendation).

### Tipping factors that would flip the decision back to B

- Multiple frontend installations / mobile apps / third-party API consumers with hardcoded `basegroup_id` integer assumptions — would multiply A's coordination cost. Currently zero such consumers exist; revisit if any appear.
- Coordinated deploy becoming operationally expensive — currently routine.
- Basegroup table becoming dynamic (new entries at runtime) — would make catalog drift a real risk; currently frozen.
- Migration timeline pressure requiring minimum-surface-change shipping — B is faster-to-ship but leaves the detour debt.

None of these apply as of 2026-04-24.

## Chunk 7.9b — do now vs defer

### Context

The v3 catalog (commits `f3ba1fe` + `a85b26b` + `7e0c88f`) landed as the Phase 7.9a deliverable. At that time I recommended **deferring Phase 7.9b** in the catalog's own "Limitations" section with reasoning:

- The 1 known raw SQL site (`views/v2/sync.py:276`) was already in Chunk 8's inventory — grep caught the specific site.
- SQLAlchemy reflection-based `Table(autoload_with=...)` patterns are not used in this codebase (verified).
- Any remaining DB-layer references would surface during Chunk 9.5 runtime poisoning or Chunk 7.5 pre-prod parity sweeps.

### User reconsideration 2026-04-24

User asked "if it can give us any amount of additional useful info and we can do it now, why not do it?" and asked me to remind them of the deferral context and reconsider.

### Alternatives

**A. Defer 7.9b indefinitely** (original decision, superseded).
- Pros: saves ~30-60 min of work + DB clone setup. Downstream Chunks (9.5, 7.5) catch most residual.
- Cons: gives up modest additional signal (DB-side dependents, unusual SQL-string shapes). Doesn't validate that the grep catalog is exhaustive at the DB layer.
- Verdict: acceptable baseline but not optimal.

**B. Do 7.9b now, parallel to ongoing iterative test baseline** (selected 2026-04-24).
- Pros:
  - Postgres RENAME's dependency-enumeration output is signal grep CANNOT produce — lists all FK constraints, views, triggers referencing the 4 legacy tables. This is net-new info regardless of what's in application code.
  - Adds one more defense layer on top of grep + 9.5 + 7.5. Cheap insurance.
  - Validates the grep catalog's implicit claim "these are all the references at the DB layer too."
  - If no new findings: catalog strengthens with a documented "7.9b validated zero DB-layer residual" note.
  - If new findings: they get caught now rather than during cutover smoke (cheaper location to catch them).
- Cons:
  - ~30-60 min setup (dump + restore; DB clone isolation to avoid disturbing iterative baseline).
  - Slightly complicates the Phase 7.9c merge step (another output to integrate).
  - ORM smoke step originally in the plan is skipped — Chunk 9.5 subsumes it (running-tests-with-poisoned-models is strictly more thorough than starting-pserve-against-renamed-DB).
- Verdict: low cost, positive EV on additional signal. Do it.

**C. Do full 7.9b including ORM smoke and pserve startup** (rejected).
- Pros: maximum thoroughness.
- Cons: pserve-startup smoke adds setup complexity (custom .ini, background pserve lifecycle) for signal that Chunk 9.5 catches more completely via poisoned models running through the actual test suite. Diminishing returns.
- Verdict: not worth the setup overhead; defer ORM smoke to 9.5.

### Decision

**Selected: Alternative B**. Phase 7.9b runs now in background:
- Dedicated throwaway DB (`lingvodoc_keto_7_9b`), fully isolated from the shared `lingvodoc` DB used by iterative tests + pserve.
- Three operations: dump+restore, rename tables + pre-rename dependency enumeration, grep raw SQL strings.
- No pserve / ORM smoke (deferred to Chunk 9.5).
- Output: `/tmp/keto-7-9b/` with progress.log, rename.log, raw_sql_grep.txt, dump_restore.log.
- Cleanup: `DROP DATABASE lingvodoc_keto_7_9b` after 7.9c merge is done.

### Why this doesn't violate earlier deferral reasoning

The deferral reasoning was "lower priority," not "zero value." The priority ordering made sense when Keto execution was unstarted and 7.9a was the load-bearing gate. Now that Chunk 8 execution has started (commits `537c9b39`, `8bf19518`, `2b9815eb`), 7.9b's modest additional signal is worth obtaining before later chunks commit further downstream — if DB-layer dependents exist that would break Chunk 12's alembic drop migration, we'd rather know now than during Chunk 12 execution.

### Acceptance criterion for 7.9b

- Background script finishes cleanly (exit 0).
- Pre-rename enumeration shows any FK / view / trigger dependents of the 4 legacy tables.
- Raw SQL grep produces a file:line list (expected: near-zero since the 1 known site is in Chunk 8 inventory).
- Findings folded into `chunk_7_9/catalog.md` as a dedicated section (zero new findings → annotated validation; non-zero → amended per-category tables).
- DB clone dropped after merge.

### Reconsideration triggers

Would revisit 7.9b's scope if:
- Chunk 9.5 surfaces dynamic-dispatch sites suggesting grep missed patterns 7.9b could have caught (would argue for ORM smoke addition).
- Chunk 12 alembic migration fails on unknown DB dependents (would argue for rerunning dependency-enumeration with broader scope).
- Additional legacy tables identified beyond the 4 initial ones (extends 7.9b scope).

## Chunk 9.5 — non-destructive logging vs destructive poisoning

### Original framing (destructive)

Plan originally specified "runtime poisoning verification": replace legacy model class bodies with versions that raise `PostKetoTrapError` on any access, run test suite, fix every reader site found. Stop criterion: zero raised errors with poisoned models in place.

This is the classical "make the wrong thing impossible" pattern. Tight; tests fail loud at every undiscovered reader.

### User reframing 2026-04-23 (non-destructive)

User pushed back: "if discovery is the goal, log every access and proceed normally — don't crash and force premature triage." Two hooks, complementary:
- SQLAlchemy `Engine.before_cursor_execute` event listener that pattern-matches statement strings against legacy table names and logs with stack trace on match.
- Python class `__init__` monkey-patches on the 4 legacy model classes; same log-and-proceed semantics.

### Comparison

| Aspect | Destructive poisoning | Non-destructive logging |
|---|---|---|
| First-run behavior | Test fails on first reader hit; have to fix and re-run before seeing the next site | Test runs to completion; full access map captured in one go |
| Effort to first signal | Iterative (run, crash, fix, run, crash, fix, ...) | Single run + analyzer |
| Information per run | "Here's the first reader" | "Here are ALL readers we exercised" |
| Risk of test-infra disruption | High — cascades from first crash can mask downstream crashes | Zero — tests run as if instrumentation isn't there |
| Coverage measurement | Hard to tell "I haven't seen reader X" vs "test path doesn't reach X" | Same — but the access counts give a useful proxy |
| Future use | Throwaway by design; remove poison after fix | Stays in tree as debugging tool, default-off; re-enable any time |
| Enforcement bar | Built-in (test failures = enforcement) | Separate decision (could add `disable()`-fallback enforcement layer later if desired) |

### Decision: non-destructive

Adopted user's reframing. Rationale beyond the table:

1. **The actual goal IS discovery** — Chunk 12 is the enforcement step (drops the tables; readers crash there). 9.5 doesn't need to enforce; it needs to find. Non-destructive matches the goal; destructive over-couples.
2. **One run vs many runs** — destructive needs N test-suite runs to find N reader sites in worst case; non-destructive needs 1.
3. **Lower opportunity cost** — non-destructive lets us run iterative full-suite once and walk the analyzer output, instead of staring at error logs after each crash.
4. **Stays useful post-9.5** — `poison_log.py` keeps living in the tree as a debugging tool. Default-off via ini flag. Re-enable any time someone suspects a regression.
5. **Same completion bar effectively** — empty new-caller-list (after 7.9-grep subtraction) is structurally equivalent to "no PostKetoTrapError." The signal is the same; the path to that signal is shorter.

### Mechanism specifics

Final hook combination in [`lingvodoc/scripts/poison_log.py`](../../lingvodoc/lingvodoc/scripts/poison_log.py):

- **SQL hook** (primary): catches every SQL execution against the engine. Catches ORM-generated, raw `text()`, `session.execute()`. Pattern: `r'\b(basegroup|"group"|user_to_group_association|organization_to_group_association)\b'` case-insensitive.
- **Class init hook** (complement): wraps `BaseGroup.__init__`, `Group.__init__`, etc. Catches Python-side instantiation. Doesn't catch hydration (uses `__new__`-style loaders), but SQL hook caught the originating SELECT, so hydrated objects are still tracked.

Combination is robust — neither alone is fully complete, together they are.

### Runtime opt-out (precise scope)

`poison_log.disable()` / `enable()` for scripts that LEGITIMATELY read legacy tables (and would otherwise drown signal in expected-noise):

- `migrate_to_keto.py` — reads legacy as migration source. Wrap main loop.
- `keto_verify/{exhaustive_grant_sweep,no_grant_matrix,object_list_parity,user_list_parity,property_fuzz}.py` — read legacy as SQL-side parity check. Same.

Everything else stays logged, including:
- `reconcile_keto.py` — reads main DB rows by ID (not legacy permission tables); shouldn't trigger; if it does → signal worth investigating.
- alembic — schema introspection of `alembic_version` only in steady state; same as reconcile.

User's framing: "if we're doing non-destructive logging, why exclude as safety? include, expect no hits, if hits, carefully consider and inspect." Adopted.

## Third "exp" stack — set up 2026-04-23

### Problem

Chunk 9.5 test run takes ~90 min. If it runs against main pserve, `setup.py develop` semantics mean any source edit to `lingvodoc/` during that window contaminates the running pserve → blocks all source-level work for 90 min.

Other queued source-level work that could run in parallel:
- Chunk 12 prep (`initializedb.py` modifications per option d, backup cron design).
- Iteration on `poison_log.py` itself if first-attempt has gaps.
- Future Chunk 11 shadow-window run wants the same kind of stack (Keto-aware backend + experimental).

### Cost / benefit

| | Cost | Benefit |
|---|---|---|
| Run 9.5 on main, hold source edits | 0 setup; 90 min source-edit lockout during run | Single stack; less to maintain |
| Set up third "exp" stack, run 9.5 there | ~15 min setup (mostly background pip+npm install); minor permanent ops surface | 90 min source edits unblocked during 9.5; reusable for future Chunk 11 shadow window + general Keto experimentation |

15 min upfront for ~90 min unlocked + future reusability tilts strongly toward the third stack. Adopted.

### Composition

| Component | Setting |
|---|---|
| Backend worktree | `/tmp/lingvodoc-exp` at current keto tip (5bf945fb) |
| Frontend worktree | `/tmp/lingvodoc-react-exp` at current keto tip (799262c3) |
| Backend venv | `~/.local/lingvodoc-exp-venv` (separate; ~5 min one-time install) |
| DB | `lingvodoc_exp` cloned from `lingvodoc_template` (seconds; alembic upgrade-head matches dump head, no migrations to apply) |
| Backend port | 6743 |
| Frontend port | 3400 |
| Redis db | 2 |
| Storage path | `/tmp/lingvodoc-exp-storage/` |
| Keto | shared with main (no `keto_exp`) |

### Why Keto shared

9.5 is about Python-level reader discovery, not Keto-state isolation. Exp's grant-writes mirror to shared `keto`, which is fine because:
- Exp's writes are the same shape as main's writes (both stacks at Keto-aware backend tips with Chunk 9 write-through).
- Procedures running against main wouldn't be confused by exp's additions (those would be additional valid grants, not orphans).
- Saves setting up a second Keto daemon + `keto_exp` DB; reduces ops complexity by ~50%.

If a future chunk genuinely needs Keto isolation between exp and main (e.g., experimentation that mutates Keto in non-mirroring ways), upgrade exp to its own Keto then. Until then, shared.

### Stable comparison

Stable stack remains pre-Keto (`598df61f` backend, `968c50a1` frontend) for iterative-test baseline replication. Three stacks total, each scoped to its purpose:

| Stack | Backend | Frontend | DB | Purpose |
|---|---|---|---|---|
| **main** | keto tip + Keto-aware | keto tip | `lingvodoc` (shared) | Production-like dev stack; Keto acceptance procedures |
| **stable** | pre-Keto (`598df61f`) | pre-Keto (`968c50a1`) | `lingvodoc_stable` | Iterative test baseline (pre-Keto reference) |
| **exp** | keto tip + Keto-aware | keto tip | `lingvodoc_exp` | Chunk 9.5 + future Chunk 11 shadow runs (Keto-aware experimentation without disturbing main) |

Each isolated at DB + redis-db + ports + storage levels. Shared: PostgreSQL server, Keto daemon, MinIO, dedoc, Apertium.

## Dedicated Keto daemon for exp — Chunk 11 shadow-mode prep (2026-04-23)

### Why this is revisited

The "Third 'exp' stack" section above explicitly anticipated this:

> If a future chunk genuinely needs Keto isolation between exp and main
> (e.g., experimentation that mutates Keto in non-mirroring ways), upgrade
> exp to its own Keto then.

Chunk 11 is that future chunk. Shadow mode runs `check_shadow()` which
internally dispatches to BOTH `check_direct()` (hits exp's `lingvodoc_exp`)
and `check_keto()` (hits the shared `keto` daemon), then compares answers
and logs any `[keto-shadow] mismatch`. For the mismatch log to be
trustworthy **as a signal about code correctness**, the two stores must
be internally self-consistent for exp — i.e. `lingvodoc_exp`'s SQL state
and the Keto state exp sees must both reflect only exp's writes.

With shared Keto, that invariant is lost the moment any other stack
writes a Keto tuple: if main runs a role-grant during exp's shadow
window, `check_keto()` for that object returns "allow" but exp's
`check_direct()` over `lingvodoc_exp` returns "deny" (main's write
never reached `lingvodoc_exp`). A spurious mismatch log entry
indistinguishable from a real `check_keto` bug.

### Options considered

| Option | Cost | Benefit | Problem |
|---|---|---|---|
| A. Shared daemon + stop main pserve for the shadow window | ~0 setup; main goes unavailable for the run duration (~2-3h) | Cleanest data; no parallel-stack complexity | Disruptive; dev work on main blocks during the window; coordination overhead if run is restarted |
| B. Second Keto daemon for exp (new ports, `keto_exp` DB) | ~30 min setup (config copy, new DB from template, launch, point exp at new URLs); small permanent ops surface | Permanent write-isolation for exp; main keeps running unimpeded; same resolution pattern already used for `lingvodoc` → `lingvodoc_exp`/`lingvodoc_stable` — now applied to Keto | Two Keto daemons to monitor (trivial — they're small, pid-tracked) |
| C. Accept contamination; filter mismatch log on analysis | 0 setup; analysis-side complexity during log classification | Zero infra change | Makes every mismatch log entry ambiguous; undermines the signal Chunk 11 is designed to produce |

B wins. The 30-min setup is amortized across Chunks 11 + 10 cutover
execution + any future shadow-style workloads, and it aligns Keto
with the existing per-stack isolation pattern for everything else.

### Decision

Add a **dedicated Keto daemon for exp**:
- Separate config: `/etc/keto/keto_exp.yml` (copy of `keto.yml` with DSN + ports replaced).
- Separate DB: `keto_exp`, cloned from `keto_template`.
- Separate ports: `4468` (read) / `4469` (write). The default daemon stays on `4466/4467` for main.
- Exp's `development.ini` `[keto]` section overridden to point at the new ports.
- Daemon runs as a background process at dev-time (same shape as pserve), not wired into `/etc/init.d/` — this is dev-only infrastructure; production still has one Keto daemon.

See [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md) "Keto isolation (for write-comparison workloads)" for the mechanics.

Updates to the "Keto shared" guidance in `parallel_stack_isolation.md:22`:
the default is still "leave shared" for read-only workloads (most dev
usage), but shadow/cutover-class workloads upgrade to per-stack.

### Setup as executed (2026-04-23)

| Component | Setting |
|---|---|
| DB | `keto_exp` (cloned from `keto_template`; 440,391 tuples) |
| Config file | `/etc/keto/keto_exp.yml` (sibling of `/etc/keto/keto.yml`, DSN + ports changed) |
| Read port | 4476 (main daemon: 4466) |
| Write port | 4477 (main daemon: 4467) |
| Daemon launch | `sudo nohup /usr/local/bin/keto serve -c /etc/keto/keto_exp.yml >> /var/log/keto_exp.log 2>&1 &` (background, not init.d) |
| Exp pserve endpoint override | `/tmp/lingvodoc-exp/development.ini` `[keto]` section: `read_url = http://127.0.0.1:4476`, `write_url = http://127.0.0.1:4477` |
| Verified | `curl http://127.0.0.1:4476/health/ready` → `{"status":"ok"}`; GraphQL `roles { roles_users }` on exp returns populated data (exercises Phase 4a reader path `keto_client.list_permissions_on_object`) |

Port choice rationale: the default Keto daemon binds 4466 (read) + 4467
(write) + 4468 (metrics, by default) + 4469 (OPL, by default), so the
next free pair for a second daemon starts at 4476 (skipping 4470-4475
as a convention buffer for other services; arbitrary but consistent).

Persistence note: `/etc/keto/keto_exp.yml` and the `keto_exp` database
survive container restart via the existing `lingvodoc-pgdata` volume
(DB) and the container's rootfs (config). The daemon process itself is
NOT registered with init.d — it's launched ad-hoc by whoever is running
shadow/cutover work, by convention. Production deployments have a
single Keto daemon (as before); the second daemon is dev-only.

## Template reset before comparison-valid runs — when and why

### The rule

Whenever a run's results are going to be **compared against a
baseline or a prior run** — pass count, mismatch log, parity count,
anything that needs to reflect code differences rather than accumulated
state drift — paired-reset both the stack's data DB AND its Keto DB to
their templates **immediately before launching the run**, with no
intermediate permission-mutating activity between the reset and the
launch.

The rule is about the comparison requirement, not about which chunk
the run belongs to. Apply it whenever you want a clean comparison —
regardless of whether that's for a specific plan chunk, a regression
investigation, a performance benchmark, or anything else.

### Example applications (not exhaustive)

- **Chunk 7.5 parity sweeps** (A/B/C/D/E/F/G/H) — if re-run.
- **Chunk 9.7 `_for_user`-overload parity sweep** — same-state precondition for the sweep to be meaningful.
- **Chunk 11 shadow-window iterative** — `[keto-shadow]` mismatch log must reflect code divergence only, not state drift.
- **Chunk 10 cutover iterative** — pass-count delta vs stable baseline must reflect code changes.
- **Any future iterative/sweep** whose result is compared to a baseline or to another run.

### Where this doesn't apply

- Exploratory sanity checks (does this endpoint return 200?).
- Chunk 9.5-style instrumentation discovery (signal is "did this code path execute?", not "how many").
- Any run where the absolute answer matters and prior-run comparability isn't the point.

### "Immediately before" means what

The reset should be the **last DB-touching operation** before the
iterative/sweep launch. Between reset and launch, acceptable:

- Starting the Keto daemon (no writes — it just connects).
- `alembic upgrade head` on the data DB (deterministic schema migration; no user data changes).
- Starting pserve (no writes on startup).
- Flipping ini flags and restarting pserve (config change, no DB writes).

NOT acceptable between reset and launch:

- Signin probes (creates Client rows).
- GraphQL probes that mutate state (role grants, dictionary creation, etc.).
- Read-only parity sweeps that happen to touch Client-creation during bootstrap (script-level paster bootstrap generally doesn't, but verify).
- Any intermediate run of `keto_verify/*` scripts that write state — check the script's docstring before relying on it as "probably read-only".

If intermediate activity happened inadvertently, re-reset. The cost
is seconds; the cost of an ambiguous mismatch log entry is a
multi-hour investigation that concludes "it was stale state".

### Why this matters retroactively

The pre- and post-Phase-4a exp iteratives were both run against
`lingvodoc_exp` without a reset between them. Both were within
selenium flake of the stable baseline (271 → 266 vs 273 pre-Keto),
so the verdict held, but the delta **could** partly reflect
accumulated SQL/Keto state rather than code-path differences. The
within-flake outcome made the accounting moot, but the margin was
less comfortable than it could have been if both runs had started
from identical state.

### Why this matters prospectively

Chunk 11 shadow mode produces two signals:

- Pass-count delta — noise-floor sensitive; accumulated state reduces comparability.
- `[keto-shadow] mismatch` log entries — state-sensitive; a mismatch on a pre-existing drift artifact is indistinguishable from a real code bug without the reset.

Template-reset brings both signals to clean conditions at t=0.

### Paired reset procedure

See [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md)
"Per-stack reset workflow (paired data+Keto reset for shadow/cutover
runs)" for mechanics. Wall time: ~5-10 seconds.

### Cost of reset vs cost of not resetting

Reset is essentially free (Postgres copy-on-write template cloning is
seconds even for GB-sized DBs). Skipping the reset carries the risk of
a spurious mismatch chase (can cost hours of root-cause investigation
that turns out to be accumulated-state residue). Always reset for
comparison-valid runs.

## Chunk 11.5 — read/write architectural symmetry

Scoped 2026-04-23, after Chunk 11 shadow-window attempt #2 surfaced
the creation.py Chunk 8 miss and prompted a broader look at the
write-side architecture.

### The observation that triggered this

User review of the codebase noted:

- **Read side** (`acl.py`) has a clean dispatch pattern:
  `check_dispatch` routes to one of `check_direct` / `check_keto` /
  `check_shadow` based on `KETO_ENABLED` + `SHADOW_MODE` ini flags.
  Three backends cleanly separated; cutover is a config flag flip.
  `check_shadow` runs both backends, compares answers, logs mismatches.
- **Write side** (`permissions.py`) has **only one shape**: every
  helper (`grant_user_permission`, `grant_user_permission_dedup`,
  `grant_user_permissions_bulk`, `revoke_user_permission`,
  `add_user_to_organization`, `remove_user_from_organization`,
  `grant_user_permission_wildcard`) is a hard-coded dual-write
  (SQL write + Keto write, no runtime selection).
- **Enumeration-read side** (`keto_client.list_*`, called directly
  by Phase 4a-migrated sites) has **only one shape**: Keto-only.
  No `_direct` equivalent; the Phase 4a migration deleted the
  pre-Phase-4a SQL enumeration code.

Two architectural asymmetries:

1. **Reads are runtime-switchable; writes + enumeration-reads are
   not.** Flipping `KETO_ENABLED=true` routes all `check_*` calls to
   Keto but leaves writes still dual-writing and enumeration-reads
   already-Keto-only.
2. **Reads have a shadow mode that logs divergence; writes and
   enumeration-reads don't.** We can't independently confirm "is
   Keto accurately reflecting SQL writes?" beyond per-call shadow,
   which is indirect.

### Why this matters — Chunk 10 + 12 readiness

**Chunk 10 (cutover)** as originally scoped: "flip the 3 `check_direct`
call sites to `check_keto` OR equivalent via dispatcher." This only
affects the read side. Writes continue dual-writing (so SQL stays
populated post-cutover until Chunk 12's alembic drop). Enumeration
reads continue Keto-only (unaffected by the flip).

But the "cutover is a flag flip" characterisation is only half-true
in this asymmetric world:

- Yes, reads flip to Keto instantly via the flag.
- Writes STILL dual-write (no flag to turn that off).
- Post-flip, if ANY write path has a latent Keto-only bug, we have
  no way to exercise it before Chunk 12 commits to the drop.

**Chunk 12 (alembic drop)** as originally scoped: "DROP TABLE
basegroup, group, user_to_group_association, organization_to_group_association
CASCADE." Alembic-side this is simple. Code-side, the current
write helpers crash the moment those tables are gone (every
`grant_user_permission` calls `_ensure_group_and_membership` which
queries Group and creates new rows). So Chunk 12 AS-IS requires a
big refactor pass at alembic-drop time: rewrite every helper's SQL
half to "not present", in the same commit / release as the drop.

Under pressure, with no rollback granularity.

### What symmetry buys

Apply the dispatch pattern to writes + enumeration reads:

- Adding `grant_dispatch` + `grant_direct` + `grant_keto` + `grant_shadow`
  (and siblings for revoke, bulk, org) **pre-creates the "Keto-only
  write" path**. We can exercise it BEFORE Chunk 10 cutover by flipping
  a flag on exp stack. If Keto writes have a bug, we find it under
  controlled conditions, not after crossing the one-way door.
- Adding `list_permissions_on_object_dispatch` + `_direct` + `_keto` +
  `_shadow` **pre-creates parity-checking for enumeration reads**.
  Same benefit — we can verify Keto enumerations match SQL enumerations
  before committing.
- **Chunk 10 becomes a genuine flag flip** for reads AND writes AND
  enumerations. Rollback is "flip the flag back"; no code change.
- **Chunk 12 becomes surgical**: for each dispatcher, delete the
  `_direct` backend body. That's ~8 function-body deletions inside
  `permissions.py`, not a scattered callsite rewrite. Alembic drop
  proceeds cleanly because nothing touches the dropped tables anymore.

### The "is this just gold-plating?" worry

A refactor that adds code explicitly to make a later refactor smaller
could be premature. Counter-arguments specific to this case:

1. **The Chunk 11 finding (creation.py) ALREADY demonstrates the
   risk** — Chunk 8's site inventory missed the creation-path auto-grants
   because they were nested inside non-permission-named files. Chunk 12
   under pressure would likely hit similar surprises. Better to discover
   them now, with the dispatcher's test infrastructure, than at alembic-
   drop time.
2. **The "`_direct` backend" code ALREADY EXISTS** — it's the current
   body of each dual-write helper minus the `_keto_write_tuples_safe`
   call. Extracting it into a named function is mechanical and low-risk.
3. **The "`_keto` backend" code ALREADY EXISTS** — it's the current
   `_keto_write_tuples_safe(...)` call. Extracting it is similarly
   mechanical.
4. **Test coverage is better done now** — Chunk 7.5's procedure G
   validates write-path shape; running it post-refactor validates that
   no behavior changed, while the procedures are still set up and the
   dev team is still in the "verify keto" mental model. Post-Chunk-12,
   the procedures themselves would need rewriting.

### Alternatives considered

| Option | Work now | Work at Chunk 10 + 12 | Risk profile | Verdict |
|---|---|---|---|---|
| **Option A — do nothing new** (current state) | 0 | Chunk 10 affects reads only; Chunk 12 is a code-wide refactor pass at alembic-drop time (~4-8 hours under pressure; every helper in permissions.py + creation-site callers) | High — no pre-cutover validation of Keto-only writes; Chunk 12 can't be incrementally validated | **Rejected** |
| **Option B — partial: encapsulate only creation sites** (an earlier lighter-weight version of this chunk) | ~2-3h: add `grant_default_permissions`, refactor ~8 creation sites | Chunk 10 affects reads only; Chunk 12 still a large refactor for grant_user_permission + siblings | Partial — fixes the creation-site-specific bug class found in Chunk 11 but doesn't address write-dispatch asymmetry broadly | Superseded by Option C |
| **Option C — full dispatch symmetry** (this chunk) | ~1-2 days: add dispatch + 3 backends for each write kind, same for enumeration reads, encapsulate creation sites | Chunk 10 truly a flag flip; Chunk 12 deletes `_direct` function bodies (~30 min) | Lowest — pre-cutover validation available for all backends; both Chunk 10 and 12 become operationally small | **Chosen** |
| Option D — partial: write dispatch only, skip enumeration-read dispatch | ~1 day | Chunk 10 mostly a flag flip; Chunk 12 partial surgical + partial refactor for enumerations | Medium — inconsistent; some sites switchable, others not | Rejected (inconsistency not worth the saved day) |
| Option E — defer everything to Chunk 10/12 | 0 | Maximum pressure at the worst moments | Highest | Rejected |

### The write-side shadow mode — minimal, option A per earlier discussion

For reads, `check_shadow` is valuable because it **compares return
values** from two backends. For writes, there are no return values
to compare — each backend either succeeds or raises. Two options
were considered for write-side shadow:

- **Minimal (chosen)**: `grant_shadow` just calls `grant_direct` then
  `grant_keto`, functionally identical to today's dual-write behavior.
  Keto-side failure handling is already in `_keto_write_tuples_safe`
  (logs `[keto-write] write_tuples failed (...)` on exception, doesn't
  raise). No new signal generated by the "shadow" label; the value is
  purely architectural consistency.
- **Extended**: additionally do a post-write verification read on both
  backends + log any divergence. Rejected because (a) it roughly
  doubles write cost; (b) reconcile already provides this signal at
  a more appropriate granularity (batch, not per-call); (c) the
  semantic value of write-side post-verify is low — the `_keto`
  write either returns 200 (tuple persisted) or raises (tuple not
  persisted), there's no ambiguous-middle-ground to detect.

So `grant_shadow` is primarily a naming consistency thing. The
cost of implementing it is trivial; the "why have it at all"
answer is "symmetry with `check_shadow` makes the dispatch pattern
uniform and lets us reason about the architecture without special
cases."

### Single flag vs split flags

Considered: should `KETO_ENABLED` affect both reads and writes, or
should we add `KETO_WRITES_ENABLED` as a separate flag?

**Chosen: single flag.** A split would let us roll reads out ahead
of writes (or vice versa), but:

- Writes and reads must be consistent for the app to function. Any
  in-request sequence like "grant → check" requires both sides to
  see the same backend. Split flags create more failure modes, not
  fewer.
- The cutover plan (Chunk 10) is "flip and monitor, revert if bad".
  Granular revert options don't help if the bug is in the
  Keto-side plumbing that both reads and writes depend on.
- If future pressure demands granular control, we can add split
  flags then with concrete use cases informing the design.

### Cost-benefit summary

**Costs:**

- ~1-2 days of careful refactor work (extract + wire, plus tests).
- Additional temporary code: dispatch layer + `_direct` backend
  copies. Post-Chunk-12, the `_direct` backends + dispatch scaffolding
  get deleted (~30 min).
- Test re-validation cost: fast gates + thorough gates + iterative
  re-run + cutover rehearsal (~3-4 hours wall including iteratives,
  most of it waiting).

**Benefits:**

- Chunk 10 becomes a clean flag flip with pre-validated Keto-only
  path. Minimal risk at the highest-stakes moment.
- Chunk 12 becomes a library-internal surgical change, not a
  codebase-wide refactor under pressure.
- Pre-cutover rehearsal is cheap + meaningful (flip flag on exp,
  run iterative, compare).
- Architectural symmetry → easier reasoning, easier code review.
- Catches any latent Keto-side write bug under controlled
  conditions rather than during cutover.
- The creation-site encapsulation that originally motivated this
  discussion (Chunk 11 attempt #2 finding) is delivered as a natural
  consequence.

**Weak benefit**: write-side shadow mode doesn't add meaningful new
signal beyond what `_keto_write_tuples_safe` already logs.
Acknowledged; the dispatch layer is valuable without relying on
shadow being a novel detector.

### Acceptance — why this specific procedure selection

Chunk 7.5 has 8 parity procedures (A-H) + Chunk 9.7 added I. Not
all are equally relevant for validating a write-side-dispatch refactor.
Selected for Chunk 11.5's "fast gates" + "thorough gates":

| Procedure | Runtime | Why it's relevant here | Selected for |
|---|---|---|---|
| A — exhaustive grant sweep | ~6 min | Validates that existing SQL grants map to correct Keto tuples; covers the dispatcher for reads on a comprehensive real-data base | Thorough |
| B — no-grant matrix | ~2h | Random no-grant probes; signal overlaps with I's random-input coverage | Skipped (overlap) |
| C — object list parity | ~17 min | Directly validates `list_permissions_on_object_dispatch` for every object | Thorough |
| D — user list parity | ~25s | Validates `list_permissions_of_user_dispatch` | Thorough |
| E — semantic edge cases | seconds (9 checks) | Anon/Published/deactivated/wildcard edge cases; relevant because the dispatcher wraps the code paths that handle these | Fast |
| F — property fuzz | 10 min | Random probing; overlaps with I at this point | Skipped |
| G — write-path verification | seconds (12 checks) | **Direct target of the refactor** — "do the write helpers produce expected SQL+Keto?" is exactly what this chunk changes | Fast (required) |
| H — schema health roundtrip | seconds (15 ns) | Per-namespace insert/check/delete/check — end-to-end exercise of writes through dispatcher | Fast |
| I — `_for_user` parity (10k) | ~70s | Exercises check-side dispatcher on random inputs | Fast |

G + H + E + I run in under 3 minutes combined — cheap to rerun on
every commit during refactor development. A + C + D add broad
coverage at larger cost. Shadow iterative + cutover rehearsal are
the behavioral final-check.

### Timing within the plan

- **Before Chunk 11.5 can start**: Chunk 11 shadow window must be
  clean (attempt #3 or subsequent). We're refactoring helpers whose
  current behavior needs to be the baseline.
- **After Chunk 11.5**: Chunk 10 cutover is unblocked as a genuine
  flag flip. The cutover rehearsal acceptance bar previews Chunk 10's
  result.
- **After Chunk 10**: Chunk 12 alembic drop becomes surgical — delete
  the `_direct` backend bodies + drop the tables. No callsite churn.

The chunk adds ~1-2 days of work to the plan's overall timeline.
Justified by the risk reduction at Chunk 10 + 12, which are the
highest-stakes moments.

## Post-iterative integrity sweep — new routine practice (2026-04-23)

### The observation that triggered this

During Chunk 11.5 acceptance, procedure D was run against the
post-Chunk-11-shadow-iterative state of `lingvodoc_exp` + `keto_exp`
and reported 2 divergences: user 5 and user 1 had more SQL grants than
Keto tuples across multiple namespaces, pointing at ~17 test-created
dictionaries where SQL side got auto-grants but Keto tuples never
appeared.

But: the shadow iterative itself had reported **zero `[keto-shadow]
mismatch` entries** across the full run. How can per-call shadow be
clean yet the aggregate state be divergent?

Answer: **shadow mode catches drift at CHECK time, not at WRITE time**.
A write path that silently fails Keto (e.g., missing dual-write call,
not an exception) won't log anything, and the drift stays invisible
unless something later CHECKS permission on the affected (user, object)
pair. If the test created a dictionary and moved on without checking
permissions on it, shadow saw nothing.

This is a structural gap in shadow mode's coverage, not a bug in the
implementation. Reconcile covers it for orphans (tuples without
matching objects), but reconcile doesn't catch the inverse class:
matching-but-missing (SQL has grant, Keto doesn't).

### The rule

After each full iterative run (shadow window, cutover, or any future
comparison-valid iterative), **run the fast+thorough Chunk-7.5/9.7
integrity sweep on the post-iterative state before declaring the run
clean**:

- G — write-path verification (seconds)
- H — schema health roundtrip (seconds)
- E — semantic edge cases (seconds)
- I — `_for_user` parity sweep (~70s for 10k samples)
- D — user list parity (~25s for 1k samples)
- (optional) C — object list parity (~2 min for 10k samples)
- (optional) A — exhaustive grant sweep (~6 min for all grants)

Total cost: **~3 min fast gates + ~10 min optional thorough gates**.
Runs against the iterative-completed state, in-place, no reset needed.

If any divergence surfaces, it's a **signal that the iterative
exercised a code path that produced SQL↔Keto drift**. The divergence
gets root-caused (find the offending write path) before marking the
iterative clean. Typically this means another Chunk-8-class amendment
— a write site that bypasses the dual-write helper chain.

### Applies to

- Chunk 11 shadow iterative (retroactive: attempt #3 was declared ✅
  on zero mismatches; post-iterative D would have caught the
  17-dictionary drift, which we now know points at a still-unfixed
  write path).
- Chunk 11.5 shadow re-run (current, in flight).
- Chunk 10 cutover iterative.
- Any future iterative run involving write activity.

### Does NOT apply to

- Pre-iterative runs (template state has its own parity invariants —
  see keto_sql_count_parity.md).
- Runs whose purpose is write-side stress-testing (the sweep would
  be the primary verification, not a follow-up).

### Relation to existing Chunks

This makes the Chunk 7.5 procedure set (and Chunk 9.7 Procedure I)
**double-purpose**:
1. Pre-rollout parity verification (their original Chunk 7.5 intent).
2. **Post-iterative integrity sweep** (added by this rule).

The procedures don't need to change; only how often + when we run them.

### Open item — resolved 2026-04-24 (subprocess-spawn ACL inheritance)

Initial candidates suspected (REST dict create at
`views/v2/dictionary.py:145-150`, or some `gql_sync.py` /
`gql_convert_dictionary.py` path) were **incorrect**. The Chunk 11.5
shadow re-run (task `b4mwfnro6`) completed with 0 `[keto-shadow]`
mismatches, and post-iterative Procedure D surfaced a REDUCED drift
pattern (17 dicts → 4 dicts on `user_id=5`) that traced to a
different root cause entirely.

**Root cause**: `lingvodoc/__init__.py:867` calls
`multiprocess.set_start_method("spawn")`.
`lingvodoc/queue/mock/celery.py:32` uses `multiprocess.Process(target=func,
...)` to run "celery tasks" in spawned subprocesses during development.
Spawn mode creates a fresh Python interpreter per subprocess;
module-level globals in `lingvodoc.acl` (`SHADOW_MODE`, `KETO_ENABLED`)
re-initialize to `False` since `acl.configure(**)` runs only in the
pserve wsgi `main()` factory, never in the subprocess. Inside the
subprocess, `grant_dispatch` reads these defaults and routes to
`grant_direct` — SQL only, no Keto mirror.

**Evidence chain** (from b4mwfnro6 investigation):
1. Procedure D: 4 SQL-only dicts on `user_id=5` (julianor) —
   `(11843, 2)`, `(11847, 1)`, `(11848, 1)`, `(11850, 1)`
2. `grep "'subject_client_id': 11843"` in pserve log: 0 hits. ZERO
   `INSERT INTO "group"` statements in pserve's 2.3 GB SQL echo for
   any of the 4 client IDs — writes happened OUTSIDE pserve's
   SQLAlchemy session.
3. Process tree: defunct Python child of pserve (`1431171 [python]
   <defunct>`) — confirms subprocess activity.
4. Test cross-reference by offset-to-time: first dict `(11843, 2)`
   was created exactly while `test_import_starling_dict_02.test_import_starling_dict`
   was running (offset 3520s of 6719s iterative, test at 3514–3554s).
   Last dict `(11850, 1)` coincides with
   `test_localization.test_create_corpus_loc`. Both paths go through
   subprocess-spawned converter tasks (Starling CSV import +
   corpus conversion).
5. Sibling dict `(11842, 4)` — created by same user:5 in the same
   iterative, but via a NON-subprocess path — HAS full Keto mirror.
   Confirms difference is the code path that produced the grants,
   not a bug in Keto / Postgres / dispatch itself.

**Why shadow mismatches were zero despite drift**: shadow mode logs
`[keto-shadow] mismatch` when a CHECK (read) disagrees between
`check_direct` and `check_keto`. In the subprocess bug: SQL has
grant, Keto doesn't; `check_direct` returns True, `check_keto` returns
False, so the pair disagrees — BUT the check only fires when code
actually calls `acl.check_dispatch` on that object. The 4 dicts were
created + moved on; no subsequent check path exercised them during
the iterative, so shadow never compared. The 20 `[keto-list-shadow]`
mismatches DID capture this at list-aggregate granularity (user:5
full permission set comparison) — a different shadow code path.

The Chunk 11.5 callsite-refactor scope is **confirmed complete** for
in-process paths. The subprocess gap is an adjacent architectural
issue, addressed by the Chunk 11.5.1 fix (see the dedicated rationale
section below).

### Also updates the "Template reset before comparison-valid runs"
section (above) with:

- Explicit "verify post-reset counts match template" step as the
  reliable detector for silent incomplete resets.
- Troubleshooting note documenting the 2026-04-23 observation where
  an apparently-successful reset left iterative state behind.

See reference/parallel_stack_isolation.md "Per-stack reset workflow"
section for the full procedure + troubleshooting.


## Chunk 11.5.1 — subprocess-spawn ACL config propagation (2026-04-24)

### The gap

`lingvodoc.acl` keeps two config flags as module-level globals:
`KETO_ENABLED` and `SHADOW_MODE`. Both are assigned by `acl.configure()`,
called once from `lingvodoc/__init__.py:main()` when reading the
`[keto]` section of the .ini. That's sufficient for the pserve
process and any code path that runs in it.

Background work executes via `@app.task` decorated functions. In
production, celery is a real broker with long-lived pre-spawned
workers — they get initialized the same way pserve does, and
historically carry module-level config through their own startup
sequence. In development, `lingvodoc/queue/mock/celery.py` substitutes
a minimal in-repo mock:

```python
class MockTask:
    def delay(self, *args, **kwargs):
        p = Process(target=func, args=args, kwargs=kwargs)
        p.start()
        return True
```

That `Process` comes from `multiprocess` (third-party fork of
`multiprocessing`) with `start_method="spawn"` (set in
`lingvodoc/__init__.py:867`). Spawn means a brand-new Python
interpreter — `lingvodoc.acl` re-imports fresh with
`SHADOW_MODE=False, KETO_ENABLED=False`, and `configure()` is never
called. Grants written from the subprocess go through
`grant_dispatch` → `grant_direct` (SQL only) regardless of what the
.ini says.

This is invisible while legacy SQL tables are the source of truth
(Chunks 1–9). It becomes visible at Chunk 11 shadow window (missed
dual-writes → SQL-ahead-of-Keto drift → Procedure D surfaces it)
and becomes a HARD failure post-Chunk-12 (legacy tables gone; any
subprocess write to SQL-only path would raise against missing
tables).

### Alternatives considered

**(a) `paster.bootstrap(ini)` in subprocess**

Re-run the wsgi `main()` factory in the subprocess. Captures
everything: acl config, cache config, keto client endpoints, routes,
policies, SMTP, celery init.

Pros:
- Catches all future additions to config uniformly.
- Single mechanism; no explicit list of what crosses the boundary.

Cons:
- Heavy: 100s of ms to re-parse ini, re-create SQLAlchemy engine,
  re-register routes, etc.
- Side effects: `main()` registers Pyramid routes, binds the engine,
  potentially re-spawns subprocesses-of-subprocess. Replay of
  unintended init work.
- Double-initialization: engine reconfigured in subprocess scope may
  interact badly with the subprocess's own SQL connection pool.
- Novel pattern for this codebase: no other subprocess bootstrap
  uses paster.bootstrap; introducing it would diverge from the
  existing `cache_kwargs` → `initialize_cache()` norm.

**(b) New top-level `settings['acl']` threaded through call sites**

Pass an `acl_kwargs` dict through N call sites to subprocess task
entry points, analogous to how `cache_kwargs` is currently threaded.

Pros:
- Semantically clean — ACL config isn't caching config.

Cons:
- Surface cost: tens of callsites. Every place that currently does
  `cache_kwargs = info.context["request"].registry.settings["cache_kwargs"]`
  + passes `cache_kwargs` into a task wrapper + the task wrapper
  calls `initialize_cache(cache_kwargs)` in the subprocess would
  need mirror edits for `acl_kwargs`.
- High churn for config that's 2 booleans.

**(c) Environment variables**

Read `KETO_ENABLED` + `SHADOW_MODE` from env at `lingvodoc.acl` module
import. Subprocess inherits parent's env vars for free (both fork
and spawn on POSIX).

Pros:
- Zero call-site cost.
- Subprocess inherits transparently.

Cons:
- Couples module-import-time to config — different pattern from
  current `configure()` function approach. Harder to unit-test
  the acl module in isolation.
- Runtime config changes (between pserve start and subprocess spawn)
  wouldn't propagate (not a concern today; config is startup-only).
- Pollutes global env namespace with lingvodoc-specific vars.
- Requires all subprocesses to come from a lineage with the env set
  (not a problem in practice but another implicit dependency).

**(d) Piggyback on `cache_kwargs` → `initialize_cache()`** — selected

The codebase already has this channel. `settings['cache_kwargs']` is
populated in `main()`, carried explicitly to every subprocess task
entry point (each reads
`info.context["request"].registry.settings["cache_kwargs"]` and
passes the value into the spawned function), and the subprocess
calls `initialize_cache(cache_kwargs)` as part of its own startup.
Stashing `settings['cache_kwargs']['__acl__'] = acl_kwargs` extends
the payload without touching any call site; `initialize_cache` grows
one branch to pop `__acl__` and call `acl.configure(**)`.

Pros:
- Minimal surface: 2 files modified
  (`lingvodoc/__init__.py` + `lingvodoc/cache/caching.py`).
- Idiomatic: matches existing subprocess-bootstrap pattern.
- Explicit: what crosses the subprocess boundary is visible and
  auditable.
- Fast: microseconds (assigns 2 module globals in the receiver).
- No Pyramid side-effects in subprocess.
- No env-var pollution.

Cons:
- Semantic leak: ACL config transported under a key named
  `cache_kwargs`. Mitigated by the `__` prefix (Python convention
  for "internal") and an explicit comment at the touchpoint.
  Candidate for future refactor to a unified
  `subprocess_init_kwargs` top-level setting.

### Comparison table

| Dimension | (a) paster.bootstrap | (b) separate settings['acl'] | (c) env vars | (d) piggyback (selected) |
|-----------|----------------------|------------------------------|---------------|-------------------------|
| Files modified | 1 + subprocess wrappers | ~N (call sites + signatures) | 1 | 2 |
| Performance overhead | 100s of ms per spawn | O(1) | O(1) | O(1) |
| Side effects in subprocess | route binds, engine re-init, etc. | None | None | None |
| Idiomatic to repo | No (novel) | Duplicates `cache_kwargs` pattern | Novel | Matches existing |
| Catches future module-level config automatically | Yes | No (explicit) | No (explicit) | No (explicit) |
| Semantic cleanliness | Mixed | Clean | Okay | Leaky (documented) |
| Unit-testability of acl module | Unchanged | Unchanged | Worse (env-coupling) | Unchanged |

### Two propagation gaps, one mechanism

Initial fix (commit `0bd88286` / workspace `a37180f6`) propagated only
`__acl__` — the production-relevant gap (acl.SHADOW_MODE /
KETO_ENABLED). Post-fix verification on exp surfaced a second gap of
the same shape: `lingvodoc.keto_client` also keeps `READ_URL` and
`WRITE_URL` as module-level globals, set by `keto_client.configure()`
in `main()`. Subprocess re-import resets to defaults
(`localhost:4466/4467`).

Verification trail (instructive — first single-test post-fix run was
expected to land Keto mirror but didn't):
1. Diagnostic stderr in `convert_start` → confirmed subprocess
   receives `cache_kwargs` with `__acl__` and `acl.SHADOW_MODE=True`
   after `initialize_cache`.
2. Diagnostic in `grant_dispatch` → confirmed all 25 grant_dispatch
   calls in the subprocess routed to `grant_shadow` (SHADOW_MODE=True).
3. Diagnostic in `grant_shadow` → confirmed `grant_keto` returned OK
   on every call (no exception, no `[keto-write]` failure).
4. Snapshot of new dict in DB: SQL has 8 grants, **keto_exp has 0**.
5. Counted Keto API calls in pserve log: 144 GETs to `:4476` (reads,
   from probe scripts) but only 1 PATCH to `:4477` — far fewer than
   the ~25 expected. Investigation: `keto_client.write_tuples` →
   `_rel_api.patch_relationships()` → talks to `WRITE_URL` which in
   subprocess defaults to `:4467` (the MAIN keto, not `keto_exp`).
   The PATCHes succeeded — they just landed in the wrong daemon's DB.

For production this gap is moot — Keto runs on the default ports
there, so even with subprocess defaults the URLs are still correct.
But for the exp test setup (which uses dedicated `keto_exp` on
`4476/4477` to isolate writes from the main keto daemon), subprocess
writes silently land in the WRONG Keto instance. PATCH calls succeed
(no `[keto-write]` failure log entries) but the data goes into the
unintended daemon's DB.

Extended fix (commit `c105e8b0` / workspace `25891347`) adds
`__keto_client__` alongside `__acl__`, single `SPECIAL_KEYS` tuple in
caching.py, no extra machinery. Cleanup is identical — both extracted
before Redis init, both re-applied via their respective `configure()`
functions. keto_client is configured BEFORE acl in the receiver, so
any subsequent acl-side keto traffic hits the right URL.

Post-extended-fix verification: re-ran `test_import_starling_dict_02`,
new dict (11958, 1) has all 8 DICTIONARY_DEFAULTS Keto tuples on
keto_exp for user_id=5. Drift on this single dict: 0.

### Future config items in this pattern

If any other `lingvodoc/<module>.py` adopts the same module-level
configurable-singleton pattern (called once from `main()`), the same
gap would apply. Verified candidates:
- `lingvodoc.scripts.poison_log` — already opt-out at runtime (Chunk
  9.5); not subprocess-relevant.
- SMTP / signup / desktop / locale config — read-only settings dict,
  not module-level mutables.

If the list grows, the future-refactor candidate (rename to
`subprocess_init_kwargs`) becomes more compelling.

### Scope of the fix

The fix applies wherever `initialize_cache(cache_kwargs)` runs in the
subprocess. That includes every converter task that goes through the
mock celery path:

- `lingvodoc/utils/starling_converter.py:convert_start` — confirmed
  calls `initialize_cache(cache_kwargs)` at line 462.
- `lingvodoc/utils/corpus_converter.py` task wrapper (to verify).
- `lingvodoc/scripts/dictionary_dialeqt_converter.py` task wrapper
  (to verify).
- `lingvodoc/scripts/convert_five_tiers.py` task wrapper (to verify).
- `lingvodoc/views/v2/phonology.py` — phonology worker pool. Doesn't
  create dicts or grants, so unaffected by the bug, but if it happens
  to call `initialize_cache` it'll also pick up the fix benignly.

All tasks launched via `MockTask.delay()` that don't currently call
`initialize_cache` in their subprocess startup would not get the
fix automatically. Part of acceptance is confirming the test
suite's writes go through paths that DO call `initialize_cache`.
The iterative re-run post-fix is the end-to-end coverage check.

### Relation to Chunk 10

Without this fix, Chunk 10's `[keto] enabled = true` flip would
leave subprocesses reading `KETO_ENABLED=False` (default) →
`grant_dispatch` routes to `grant_direct` → SQL write attempted →
post-Chunk-12 (tables dropped) this RAISES. So this fix is a
**Chunk 10 prerequisite**, not just a shadow-window cosmetic cleanup.

### Future refactor candidate

If subprocess bootstrap grows more module-level config items (e.g.,
`poison_log` flag, `keto_client` endpoint overrides), the
`cache_kwargs` carrier name becomes increasingly misleading. A
natural refactor: rename the slot to `subprocess_init_kwargs` with
sub-keys `cache`, `acl`, `keto_client`, etc.; `initialize_cache`
becomes one of several initializers invoked from a
`bootstrap_subprocess(subprocess_init_kwargs)` entry point. Call
sites remain unchanged (same dict, new name). Tracked as a
Chunk-12-adjacent code-cleanup candidate.

## Chunks 11.7 + 11.8 — pre-Chunk-12 dispatch-shape conformance

Drafted 2026-04-25 in response to user discussion enumerating 14 items
previously called "out of Chunk 11.5 scope" and pushing for a stronger
bar than the original "Chunk 12 will fix the callsites".

### The user-stated bar

Verbatim from the 2026-04-25 discussion:

> I would like even before chunk 12 for everything, all the writes and
> all the reads to either be explicitly ignored with clear and set plan
> on what to do with it in chunk 12, or be refactored into the standard
> direct/keto/shadow/dispatch way, so that it's controllable with a flag
> flip and then can be refactored in the chunk 12 after removal of
> BaseGroup, Group etc. simply and cleanly by just removing the direct,
> shadow and dispatch branches.

This raises the bar above the prior framing. Pre-discussion plan-state
treated some sites (the original §3.1–§3.7 enumeration in Chunk 12)
as "they currently dual-write correctly via aliases; refactor at
Chunk 12 alongside alembic drop". User's bar collapses that into "no
— pre-Chunk-12, every site must already be in dispatch shape OR be
explicitly ignored, so that Chunk 12 is just deletion".

### 3-tier categorization

To operationalize the bar, every site that touches BaseGroup / Group /
user_to_group_association is categorized into one of three buckets:

| Bucket | Criterion | Where it goes |
|---|---|---|
| **A1** | Site bypasses dispatch today → would return *wrong answers* under `KETO_ENABLED=true` (SQL truth vs Keto truth divergence) | **Chunk 11.7** (cutover-correctness; pre-Chunk-10 prerequisite) |
| **B'** | Site dispatches correctly today (alias chain reaches `*_dispatch`) but flows Group/BaseGroup ORM instances through callsite OR enumerates BaseGroup table — works through cutover, breaks at alembic drop | **Chunk 11.8** (callsite-shape cleanup; post-Chunk-10, pre-Chunk-12) |
| **C** | Legacy out-of-scope code that the Keto transition deliberately leaves alone — gets comment-out + `raise NotImplementedError` | **Chunk 12** (alongside alembic drop) |

Why the user's "either dispatch shape or explicit C" bar maps to A1 + B'
(both before C): A1 is forced-by-correctness (would otherwise crash the
cutover); B' is forced-by-the-user-bar (keeps the alembic drop
surgical). Without B' as its own chunk, Chunk 12 would be a
"refactor + alembic drop + bucket-C deletion" all-in-one — too large,
too risky, too entangled.

### "Orchestrator vs primitive" — when to split into a quartet

Discussion clarified that "in dispatch shape" doesn't mean every helper
gets a literal `_direct` / `_keto` / `_shadow` / `_dispatch` quartet. The
quartet is needed for primitives that genuinely have different
per-backend implementations (the storage-touching functions in
`permissions.py`). For *orchestrators* — functions that don't talk to
storage themselves, only call other dispatched primitives — the quartet
would just be 4 functions calling the same primitives differently
labeled.

Working example: `utils/creation.py:edit_role`. Its body splits into:
1. A permission check (lines 922-941) that walks `group.users` directly — bucket A1, needs replacement by `check_dispatch_for_user`.
2. A mutation portion (lines 945-975) that calls `revoke_user_permission` + `add_user_to_group`, both already dispatching.

The user proposed `edit_role_direct/keto/shadow/dispatch` quartet. The
counter-proposal: refactor `edit_role`'s **inputs** to be keto-clean
(`(namespace, action)` instead of `role_id`), replace its inline check
with `check_dispatch_for_user`, and let it remain a single function. The
mutation primitives it calls already dispatch — splitting the
orchestrator into 4 doesn't add anything.

The criterion that matters: **"no Group/BaseGroup ORM instance flowing
through callsite, no direct user_to_group_association SQL"**. If both
are clean, the function is dispatch-shape regardless of whether it has a
quartet structure.

### Per-item analysis from the 2026-04-25 discussion

User enumerated 14 items. Verified placement after spot-checking each:

| # | Site | Bucket | Notes |
|---|---|---|---|
| 1 | `views/v2/sync.py` | C | User decision: out of Keto-transition scope; "if revived, treated as separate feature later". Comment-out + NIE in Chunk 12. |
| 2 | `acl_by_groups()`, `acl_by_groups_single_id()`, `acl_by_subject_override()` in models.py | C | User initially hypothesized unused — verified IN USE by legacy `acl.check()` (acl.py:239,244,249) AND by SQLAlchemy `__acl__` getter properties (models.py:2454, 2467, 2479, 2592, 2611) which power Pyramid resource-traversal ACL. But the entire chain is in the explicitly-out-of-scope legacy `check()` / `groupfinder()` machinery (plan.md preamble). Goes to C. Audit-then-delete in Chunk 12. |
| 3 | `views/v2/views.py:create_group` | A1 | Confirmed at lines 985-994. SQL-only Group construction — write doesn't reach Keto. **Open question**: live or dead? Audit pserve route hits → refactor or delete. |
| 4 | `utils/creation.py:edit_role` | A1 (inline check) + B' (write portion) | Inline permission gate at 922-941 walks SQL directly → A1. Mutation portion (945-975) dispatches via aliases → B'. Split across 11.7 + 11.8. |
| 5 | `views/v2/dictionary.py` REST role-mgmt | B' | 4 sites at 872, 913, 980, 1026. BaseGroup-by-name lookup feeds aliased dispatch chain. → 11.8 BASEGROUP_NAMES_REVERSE. |
| 6 | `schema/gql_basegroup.py:121` (`AddUserToBasegroup`) | B' | Already refactored in Chunk 8 to call `grant_user_permission(... subject_override=True)`. Just needs name→(ns,action) lookup replacement. → 11.8. The `BaseGroup` GraphQL type itself goes away in Chunk 12 alongside the model. |
| 7 | `scripts/initializedb.py` | already-planned | Plan option (d), Keto-seed landed `130a059d`; legacy seed removal in Chunk 12. No re-categorization needed. |
| 8 | `check_perspective_perm` / `check_dictionary_perm` × 3 files (corpus_converter / dialeqt / convert_five_tiers) | A1 | Verified bodies: direct `BaseGroup × Group × user_to_group_association` JOINs. Bypass `check_dispatch` entirely. **Real bypass-divergence sites the original plan missed.** |
| 9 | `views/v2/lexical_entry.py:637-639` | A1 | Direct-SQL CHECK for `lexical_entries_and_entities/create` on perspective. **Real bypass-divergence site missed.** |
| 10 | `views/v2/merge.py` BaseGroup uses + `utils/merge.py:check_user_merge_permissions_direct` | mixed | merge.py:148, 427, 430 (BaseGroup lookups feeding dispatch) → 11.8 B'. utils/merge.py:435-456 (direct `user_to_group_association` CHECK) → 11.7 A1. Plan §3.6 had only the first three; missed the second — **real bypass-divergence site missed**. |
| 11 | `views/v2/organization.py:178-184, 192-199` | B' | Membership writes route through `add_user_to_organization` (dispatched). Per-basegroup Group iteration via `BaseGroup.filter_by(subject='organization')` then `add_user_to_group(user, group)` — dispatches via alias chain. → 11.8 (use `grant_default_permissions` over a new `ORGANIZATION_MEMBERSHIP_DEFAULTS`). |
| 12 | `views/v2/search.py:basic_search` | A1 | Direct-SQL CHECK as a JOIN-side filter on candidate result set. **Real bypass-divergence site missed.** Different shape from per-call checks — see chunk_11_7/README.md "Search basic_search filter" for the option-a / option-b refactor approaches. |
| 13 | "How to ensure all sites caught" (general point) | methodology | User proposed rename-Group gambit; rejected (see "Why not the rename-Group gambit" below). Adopted: grep sub-cycle + analyzer + Procedure D + shadow iterative, in the Chunks-9.5 / 11 / 11.5 cycle that already worked. |
| 14 | `gql_userrequest.py` / `userrequests.py` `grant_permission` + `add_dict_to_grant` branches | A1 (data shape + alembic) + B' (handler post-cutover cleanup) | Storage shape (`additional_metadata['roles']` → `role_tuples`) + Alembic A → 11.7. Handler dual-write removal + Alembic B → 11.8. User's denormalized-tuples-not-Keto-graph approach adopted (preserves auditability; Keto subject-set graph deferred as future-improvement). |

**The 4 newly-discovered A1 sites (8, 9, 10-extension, 12)** are
the most important value the 2026-04-25 discussion produced — these
are pre-cutover bugs that would have surfaced at Chunk 10 flag flip
as silent answer divergence. The plan's Chunk 9.3 reader-migration
catalog missed them; without 11.7, Chunk 10 would have been
unsafe.

### Two alembic migrations vs one + derived-on-read (Item 14)

Decision 2026-04-25: **two separate alembic migrations**, with
`roles` field present-but-unused for the Chunk 10 → Chunk 11.8
window.

Alternative considered: single alembic adds `role_tuples` derived
on-read from `roles` for the cutover release; second alembic
(deferred to 11.8) drops `roles`.

Comparison:

| Dimension | Two alembics + dual-write window (chosen) | One alembic + on-read derivation |
|---|---|---|
| Alembic count | 2 (A in 11.7, B in 11.8) | 1 (in 11.7); 11.8 just drops |
| Code complexity (handler) | Reads `role_tuples` directly; `add_dict_to_grant` dual-writes both lists | Reads `role_tuples` derived per-call from `roles` (BaseGroup lookup needed); `add_dict_to_grant` writes only `roles` |
| Data-at-rest shape | Matches code expectations (data has what code reads) | Data has `roles` only; `role_tuples` is a code-derived view |
| Rollback safety | `roles` present + accurate through Chunk 11.8 → can revert cutover code without data restore | `roles` is the only stored shape → can revert trivially |
| Performance | Read from JSON column, no per-call lookup | Per-call BaseGroup lookup to derive tuples |
| Failure mode if data drifts (e.g. concurrent writer) | Easy to detect (compare `roles` vs `role_tuples` derivation) | Cannot detect — `role_tuples` is computed each time |

Chosen the two-alembic path because:
- Data-at-rest matching code expectations is the safer invariant. Future
  bugs in the on-read derivation would silently produce wrong tuples
  (BaseGroup lookup miss → silent skip of role).
- The "one less alembic" win of the alternative is small. Alembic
  migrations are cheap to write, cheap to apply, easy to reason about.
- The dual-write-window cost (handler writes both `roles` and `role_tuples`
  in `add_dict_to_grant`) is local to one branch in 2 files.
- Rollback safety is symmetric: both approaches leave `roles` recoverable
  through the Chunk 10 → 11.8 window.

### Why not the rename-Group gambit

User proposed: rename `Group` → `_Group_` in models.py, let imports
break, fix one usage, repeat until app starts cleanly. Discovers
hidden usages via Python's import-time errors.

Rejected because:
- SQLAlchemy declarative class processing happens at module import.
  The `Group` class isn't just imported in places — it's bound into
  relationship/backref machinery on `User`, `Organization`,
  `BaseGroup` simultaneously. First import after rename fails inside
  models.py itself; no usage information surfaces.
- To get past the first import, you'd need a placeholder `Group` class
  with the right relationship bindings. At that point you've added
  scaffolding rather than removed code, and the gambit's information
  value drops.
- Existing tools cover the same ground:
  - **Grep** finds every literal symbol reference (proven in Chunk 7.9
    method note: ruff F821 fails the same way for the same reason;
    grep doesn't).
  - **Analyzer** (`scripts/analyze_legacy_access_log.py` over a
    pserve+iterative cycle) finds runtime callsites that grep misses
    (dynamic dispatch, getattr, etc.). Auto-tag mechanism keeps the
    catalog current.
  - **Procedure D** (user-list parity) catches CHECK divergence at the
    behavior level — a missed CHECK callsite produces a wrong answer
    that D surfaces. **Already proved its value** this cycle: caught
    the Chunk 11.5.1 subprocess-spawn drift after the in-process
    refactor was clean.
  - **Shadow iterative** under SHADOW_MODE=true catches dual-write
    divergence at the behavior level — a missed WRITE callsite
    produces a `[keto-shadow]` mismatch.

The four together approach exhaustiveness without the
import-machinery-breakage cost.

### Methodology for 11.7 site discovery

Bounded cycle (stop when two consecutive iterations surface zero new
sites):

1. **Grep sub-cycle**: `Grep` for each legacy symbol; cross-check hits
   against the chunk_11_7/README.md "Site list". Re-grep after each
   site refactor lands; sites should monotonically shrink toward
   bucket-B' + bucket-C residual.
2. **Analyzer re-run** after pserve+iterative cycle — `[keto-9.5]`
   entries not already auto-tagged or in catalog = candidate misses.
3. **Procedure D + shadow iterative** as the final behavioral gates.

The "sub-cycle of grep alone" is sufficient until two clean rounds
in a row, then promote to analyzer + behavioral. User accepted this
in the discussion: "if can't catch more with a subcycle like 'grep' →
'process' → 'grep more' → 'process more' → 'grep more', that seems fine".

### Chunk-split decision: 11.7 + 11.8 separate, vs folded

User confirmed two separate chunks. Reasoning:
- 11.7 is **forced-before-Chunk-10** (cutover-correctness). Has its
  own behavioral acceptance bar — shadow + cutover rehearsal both
  clean before declaring ✅.
- 11.8 is **forced-before-Chunk-12** but **not before Chunk 10**
  (callsite-shape only; no behavioral risk at flag flip). Wants its
  own bake-in window after Chunk 10 lands so the cutover stabilizes
  before the cleanup-side refactor introduces any unexpected
  interactions.
- Each can be reviewed independently. 11.7 reviewers focus on
  cutover-correctness (does this CHECK go through dispatch? does this
  WRITE reach Keto?); 11.8 reviewers focus on callsite-shape (is this
  callsite keto-clean? do the new constants match prod data?).
- The "single chunk" alternative would conflate these axes, making
  review harder and hiding risk between the cutover-relevant changes
  and the cosmetic-shape changes.

Cost: one extra chunk in the plan (now 11 total + 0.5 + 0.7 + 0.8 +
0.1 = 14 ish). Acceptable given the gain.

### Cost-benefit summary for 11.7 + 11.8

**Pre-discussion plan-state** (Chunk 10 right after Chunk 11.5.1, Chunk
12 picks up the 7-item §3 enumeration as part of alembic-drop):
- Chunk 10 cutover would have flipped flag with 4 known A1 sites
  unrefactored (8, 9, 10-extension, 12 from above). Result: silent
  answer divergence on convert-five-tiers, dialeqt-conversion,
  corpus-conversion, lexical-entry-move, search results, merge
  permissions. Some surfaced as test failures; some quietly returned
  wrong answers.
- Chunk 12 would have been a multi-day refactor + alembic drop +
  bucket-C cleanup all in one commit — high blast radius, hard to
  review, hard to bisect on regression.

**Post-discussion plan-state** (11.7 → 10 → bake → 11.8 → 12):
- Chunk 10 is a real flag flip. All callsites either dispatch (A1
  done) or are bucket C (sync.py NIE'd in 12, deferred deliberately).
- Chunk 11.8 is a low-behavioral-risk shape cleanup with its own
  acceptance bar. Lands at its own pace post-cutover-bake.
- Chunk 12 reduces to: delete `_direct` / `_shadow` from permissions.py
  (4 functions × ~40 lines each), delete classes from models.py
  (BaseGroup, Group, association tables), bucket-C deletions
  (sync.py NIE, legacy `check()` + `__acl__`), alembic drop
  migration. Surgical commit, ~30 min of careful work + test cycle.

**Cost**: two new chunks of work (~6h + ~4h estimated, + the alembics
+ the iteratives + the bake-in calendar time between Chunk 10 and 11.8).

**Benefit**: cutover-correctness assured before flag flip; Chunk 12 made
surgical; review burden distributed across three reviewable
commits/chunks instead of one mega-commit.

### Sequencing summary

```
  ✅ 11 + 11.5 + 11.5.1 + 11.7 + 11.9 (as of 2026-04-26 04:43 UTC)
       ↓
  Cutover rehearsal iterative under KETO_ENABLED=true
       (single-pass gate covering BOTH 11.7 dispatch refactor and
        11.9 REST traversal-ACL refactor; per cutover_rehearsal_protocol.md)
       ↓
  Chunk 10    (flag flip; production cutover)
       ↓
  Bake-in     (≥7 days clean operation)
       ↓
  Chunk 11.8  (B' sites + Alembic B drop roles)
       ↓
  Chunk 12    (alembic drop + permissions.py cleanup + bucket C deletion +
               groupfinder unwire + acl_by_* shim deletion)
       ↓
  Plan close-out (outcome.md)
```

Note: this section was drafted 2026-04-25 when the planned chunk set
was 11.7 + 11.8 only. Chunk 11.9 (REST traversal-ACL Keto-ization)
emerged from the Item 2 audit later that day and was inserted between
11.7 and Chunk 10 — see "Item 2 audit findings" + "Chunk 11.9" sections
below for the full history. The diagram above incorporates the 11.9
insertion + the cutover rehearsal step as the canonical readiness
gate.

### Files added by this categorization decision

- `chunk_11_7/README.md` — site-by-site work plan
- `chunk_11_8/README.md` — site-by-site work plan
- This rationale.md section
- plan.md — Chunk 11.7 + Chunk 11.8 sections + status table rows + sequencing diagram + Chunk 12 §3 redirection note + Chunk 12 sequencing update

### Open items at draft time (resolve before 11.7 execution)

1. ~~**`views/v2/views.py:create_group` audit**~~ — **resolved 2026-04-25 via local-evidence sweep**. Comprehensive grep across:
   - FE codebase (`lingvodoc-react/src`): zero references to POST /group, /group endpoint, or `createGroup` (any-case)
   - Backend code (`lingvodoc/lingvodoc/`): only the route declaration (`__init__.py:380`) + the view (`views.py:971-994`) themselves; **zero internal subrequest invocations**
   - Test suite (`lingvodoc-tests/`): zero references
   - Local pserve logs (pyramid.log + 8 rotations): no `/group` access log records (caveat: pyramid.log is application/SQL log; no URL-level access logging happens here)
   
   **Strong evidence the endpoint is dead.** Recommendation: **bucket-C delete** in Chunk 11.7 (with the inline `# Chunk 11.7 deletion: views/v2/views.py:create_group endpoint had no callers in FE / BE / tests as of 2026-04-25; deleted to remove pre-cutover SQL-only Group construction. If a production-side audit surfaces an external caller, resurrect from git history and refactor as Bucket A1 per chunk_11_7/README.md.` comment). Caveat to flag in chunk_11_7 acceptance: a production-side access-log audit (which can't be done from this dev environment) should confirm zero hits over a 30-day window before deletion is fully confident; if any hit, switch to refactor-instead-of-delete.
2. ~~**`acl.py` legacy `check()` + traversal-ACL audit**~~ — **resolved 2026-04-25, see "Item 2 audit findings — REST traversal-ACL chain is live" below**. Bucket-C deletion not viable; new dedicated chunk required (Chunk 11.9).
3. ~~**`search.py:basic_search` profiling**~~ — **resolved 2026-04-25 via code-read + pattern-precedent**. Decision: **Option B** (SQL `tuple_().in_(allowed_set)` with Keto-pre-fetched set). Reasoning:
   1. Pattern already exists in `views/v2/search.py:advanced_search` line 238: `tuple_(LexicalEntry.parent_client_id, LexicalEntry.parent_object_id).in_(perspectives)` — known-good shape in the same file.
   2. Broad searchstrings (likely from FE) can return large result sets; SQL upstream filtering scales better than Python post-filter.
   3. Wildcard-admin path (existing line 49 check, refactored to `check_dispatch_for_user(user, 'view', 'lexical_entries_and_entities', None)`) handles the unbounded allowed_set case separately. Non-admin allowed_set is bounded by user's actual perspective access — typically 10-100 perspectives, max few thousand for power users; well within PostgreSQL `tuple_().in_()` capacity.
   
   Refactor shape: pre-fetch `allowed_view = list_permissions_of_user_dispatch(user.id).get('lexical_entries_and_entities', {})` keys (perspective subject_ids encoded as `'cid_oid'`); decode back to `{(cid, oid)}` set; pass via `tuple_(LexicalEntry.parent_client_id, LexicalEntry.parent_object_id).in_(set)` filter, drop the Group×BaseGroup JOINs entirely. For `can_add_tags=True` path: also pre-fetch `allowed_create` similarly; intersect; same IN-filter. Performance estimate: 1 extra Keto call (~10-50ms) per request; SQL plan should be similar or faster than current.
4. ~~**`organization.py` constants**~~ — **resolved 2026-04-25**: `psql -d lingvodoc -tAc "SELECT id, subject || '/' || action FROM basegroup WHERE subject='organization' ORDER BY id;"` returned exactly 3 rows: organization/create (id=3), organization/edit (id=18), organization/approve (id=32). So `ORGANIZATION_MEMBERSHIP_DEFAULTS = (('organization', 'create'), ('organization', 'edit'), ('organization', 'approve'))`. Note: `members` relation exists only in Keto's namespace (populated from `user_to_organization_association`), NOT as a basegroup, so it's NOT in this list — handled separately by `add_user_to_organization_dispatch`.
5. ~~**`role_tuples` derivation completeness**~~ — **resolved 2026-04-25 via two-pass design**: Alembic A runs in two passes. Pass 1 (pre-flight): scan all `Grant.additional_metadata['roles']`; for each role-id check if `Group.id` exists; collect orphan map `{grant_id: [orphan_role_ids]}`; don't modify anything. Decision gate: if total orphans == 0 → proceed to pass 2; if > 0 → abort migration with the orphan map logged, require operator triage. Pass 2 (mutation): runs only after pass 1 clean; resolves each role-id → `(namespace, action, encoded_object)` triple, writes to `additional_metadata['role_tuples']`, preserves `roles`. Idempotent on re-run.

## Item 2 audit findings — REST traversal-ACL chain is live (2026-04-25)

**Stance going in**: assumed `acl.check()` + `acl.groupfinder()` + `acl_by_*` + model `__acl__` getters were all dead-code legacy machinery — bucket C deletion candidate. Plan preamble said "Not touched: `check()`, `groupfinder()`" which I read as "out of scope because also unused".

**What the audit found**: the REST traversal-ACL chain is **load-bearing for live FE traffic**. ~50 REST routes wire `factory='lingvodoc.models.<X>Acl'` against `ACLAuthorizationPolicy` (declared in `__init__.py:1016-1020`). 14 ACL factory classes (`LanguageAcl`, `PerspectiveAcl`, `DictionaryAcl`, `LexicalEntriesEntitiesAcl`, `PerspectiveEntityAcl`, `LexicalViewAcl`, `DictionaryRolesAcl`, `DictionaryStatusAcl`, `PerspectivePublishAcl`, `ApproveAllAcl`, `TranslationAcl`, `GrantAcl`, `AuthenticatedAcl`, `AdminAcl`) declared in models.py, all but `AdminAcl` and `AuthenticatedAcl` inherit `ACLMixin` / `SimpleAclMixin` / `NoIdAclMixin` whose `__acl__` properties walk `BaseGroup × Group × user_to_group_association` via `acl_by_*`.

### Empirical verification (audit experiment 2026-04-25)

Methodology: instrumented `acl_by_groups`, `acl_by_groups_single_id`, `acl_by_subject_override`, and `groupfinder` with file-based stderr trace (`/tmp/acl_trace.log`); restarted main pserve (PID 943068 → 1809668); curled REST endpoints with various permission shapes; reverted; restarted clean (PID 1810335).

Findings:

| Request | Permission decorator | Acl factory | Result | Trace |
|---|---|---|---|---|
| `GET /dictionary/998/8/roles` (anon) | `permission='view'` | `DictionaryRolesAcl` (ACLMixin) | HTTP 403 | `acl_by_groups('8', '998', 'dictionary_role')` fired |
| `PUT /dictionary/998/8` (anon) | `permission='edit'` | `DictionaryAcl` (ACLMixin) | HTTP 403 | `acl_by_groups('8', '998', 'dictionary')` fired |
| `POST /graphql` (anon) | none | none | HTTP 200 | nothing fired |
| `GET /translationgist/{id}` (anon) | none | `TranslationAcl` | HTTP 200 | nothing fired |
| `GET /language/{id}` (anon) | none | `LanguageAcl` | HTTP 500 | nothing fired |

Interpretation:
- **The chain fires for any view with `permission='X'`** that uses a non-trivial Acl factory. Even a 403 response means the table walk happened (and didn't yield a matching tuple) — the table walk IS the load-bearing computation.
- GraphQL doesn't go through the chain — it uses its own `acl_check` path (calling `acl.check_dispatch` via `Context.acl_check_if`).
- GET routes WITHOUT `permission='X'` don't trigger the chain (Pyramid only invokes `ACLAuthorizationPolicy.permits` when a permission is declared).

This means at Chunk 12 alembic drop, **every REST endpoint with `permission='create'/'edit'/'view'/'delete'` + a non-AdminAcl factory breaks**. That includes (extracted from `view_config` grep): all dictionary CRUD (`dictionary.py:206, 244, 750, 800, 958, 1090`), all lexical-entry mutations (`lexical_entry.py:411, 495, 496, 529, 549`), all language CRUD (`language.py:77, 109, 142`), all translations REST (`translations.py:42, 63, 88, 149, 174`), grants (`grant.py:106, 119, 166`), some merge.py + group_entity.py + userrequests.py.

### Why this was missed earlier

Plan preamble line 25 said: "Not touched: `check()`, `groupfinder()`, anything outside `check_direct` call sites (for checks) and outside the 7.9 catalog (for enumeration reads)."

The "Not touched" framing was accurate as a description of *what was refactored*, but it **didn't account for the consequence** that the legacy-table dependency persists in the entire REST traversal-ACL chain (groupfinder + `acl_by_*` + `__acl__` getters + Acl factory classes) and breaks at alembic drop. The original gap analysis treated REST as "GraphQL is the modern path; REST is legacy and ignorable" — empirically wrong.

The user's discussion 2026-04-25 also initially treated the legacy chain as bucket C, until the audit experiment confirmed live use.

### Implication for the plan

`groupfinder` + `acl_by_*` + `__acl__` getters cannot go to bucket C as deletion targets. They need a real refactor before Chunk 12 alembic drop, OR the alembic drop breaks REST permission resolution completely.

**New chunk required**: **Chunk 11.9 — REST traversal-ACL Keto-ization**. Sits between 11.7 and Chunk 10 (cutover-correctness for REST permissions). Drafted in the next rationale section.

### Bucket re-categorization

| Component | Old bucket (before audit) | New bucket (after audit) |
|---|---|---|
| `acl_by_groups`, `acl_by_groups_single_id`, `acl_by_subject_override` (models.py) | C (delete in Chunk 12) | **A1 → Chunk 11.9** (refactor to dispatch) |
| `groupfinder` (acl.py) | C (delete in Chunk 12) | **handled in Chunk 11.9 + cleanup in Chunk 12** (output becomes unused after 11.9; can be unwired + deleted in 12) |
| Model `__acl__` getter properties (ACLMixin / SimpleAclMixin / NoIdAclMixin in models.py) | C (delete in Chunk 12) | **A1 → Chunk 11.9** (signature change to pass request through to refactored `acl_by_*`) |
| `acl.check()` (legacy permission-check function — separate from `groupfinder`) | C (delete in Chunk 12) | **C — confirmed dead** per static analysis (only caller is the legacy `check_direct()`'s comparator path; can be deleted alongside `acl_by_*` cleanup in 12) |
| 14 Acl factory classes (`DictionaryAcl` etc. in models.py) | C (delete in Chunk 12) | **stays valid post-11.9** (no signature changes; mixins refactored under them); deleted in Chunk 12 only if Pyramid traversal-ACL system is also stripped (otherwise kept as factories) |

### Methodology lesson

The 7.9 static catalog + the runtime analyzer (Chunks 9.5 + 11.5) caught references to legacy symbols inside *function bodies that we'd identified for refactor*. They did NOT catch the load-bearing infrastructural use because:
- 7.9 catalogued symbol references but didn't trace through Pyramid's auth-policy callback mechanism — `groupfinder` is referenced once in `__init__.py:1017` and then invoked indirectly by Pyramid for every request.
- The runtime analyzer (`[keto-9.5]`) tagged direct ORM queries; auto-tag suppresses noise from already-known sites. `acl_by_*` got auto-tagged as known-noise once seen, masking that they were active in production traffic.
- Procedure D (user-list parity) compared SQL vs Keto for the same user — identified divergence in dispatch coverage, but didn't touch the question of "is the SQL truth being consulted by anything that shouldn't be?".

**Recommendation for future audits**: when claiming a function is "out of scope" because it's "legacy", verify with a runtime trace that the function isn't actually invoked on live traffic. The 30-minute experiment we ran here would have closed this gap two months ago if executed during 7.9 or 9.5.

## Chunk 11.9 — REST traversal-ACL Keto-ization (drafted 2026-04-25)

Triggered by Item 2 audit findings above. Required to keep REST endpoints with `permission='X'` decorators working through Chunk 12 alembic drop.

### The user's proposed strategy

Per discussion 2026-04-25:

> let's go with 1 [refactor `groupfinder` + `acl_by_*` to use Keto]; I don't think we need to refactor groupfinder, just refactor acl_by_* functions to use our check_direct/keto/shadow/dispatch way, and then groupfinder should no longer have any uses and could be simply dropped later on chunk 12.

Refined strategy: refactor only `acl_by_*` (with the standard `_direct/_keto/_shadow/_dispatch` quartet); leave `groupfinder` essentially untouched in 11.9; drop `groupfinder` in Chunk 12.

### Why this works (the key insight)

Pyramid's permission-check flow:
1. `AuthTktAuthenticationPolicy.effective_principals(request)` calls `groupfinder(client_id, request)` → returns principal-string set like `{"create:perspective:5_3", "view:dictionary:998_8", "Admin"}`.
2. View permission check: `ACLAuthorizationPolicy.permits(context, principals, permission)` where `context` = the Acl factory instance.
3. `ACLAuthorizationPolicy` iterates `context.__acl__` (which calls `acl_by_*`) and matches each `(Allow, principal_str, perm)` against the principals set.

`groupfinder` and `acl_by_*` are tightly coupled: their principal-string formats must match for ACL matching to succeed. Today both walk the same SQL tables and produce the same `"{action}:{subject}:{cid}_{oid}"` strings.

**The refactor insight**: if `acl_by_*_keto` returns `(Allow, Authenticated, action)` tuples instead of group-specific principal strings, the ACL match becomes "any authenticated user gets all the actions Keto says they have on this resource". The `Authenticated` principal is in Pyramid's defaults — no group-string indirection needed.

This makes `groupfinder`'s output **mostly irrelevant** under `KETO_ENABLED=true`:
- `Authenticated` is always in principals (Pyramid built-in)
- `Admin` is added by groupfinder for user.id=1 (still useful for AdminAcl-decorated routes)
- The group-string output (`"create:perspective:5_3"` etc.) becomes unused dead weight

`groupfinder` is still WIRED in `__init__.py:1017` as the auth callback — Pyramid still calls it on every request, it still walks Group×BaseGroup, the result is computed and discarded. Wasteful but harmless until alembic drop.

In Chunk 12: unwire `groupfinder` (`callback=None` in `__init__.py:1017` — one-line change), then delete the function. After alembic drop, the table walk would crash, but unwiring it first means it never runs.

### Refactor design

**`permissions.py`** (or `acl.py` — placement TBD at execution time):

```python
def acl_by_groups_direct(object_id, client_id, subject, request):
    """Current SQL-walk behavior, signature-extended with `request` parameter
    (needed by _keto branch; _direct ignores it). Body identical to current
    acl_by_groups in models.py."""
    # ... existing body ...

def acl_by_groups_keto(object_id, client_id, subject, request):
    """Keto-derived ACL. Returns (Allow, Authenticated, action) tuples for
    each action the requesting user has on (subject, encoded_object). Includes
    wildcard (subject_override) handling — wildcards add (Allow, Authenticated, action)
    same as per-object grants. Special-cases the Published-perspective + 
    approve_entities Everyone-view path that the legacy direct branch handles.
    """
    from pyramid.security import Allow, Authenticated, Everyone
    acls = []
    
    # Special case: Published / Limited-access perspective gets Everyone view+preview
    # for approve_entities subject (preserves anonymous-read semantics)
    if subject == 'approve_entities' and client_id and object_id:
        persp = DBSession.query(DictionaryPerspective).filter_by(
            client_id=client_id, object_id=object_id).first()
        if persp and persp.state in ('Published', 'Limited access'):
            acls += [(Allow, Everyone, 'view'), (Allow, Everyone, 'preview')]
    
    # Resolve user from request; anonymous → return only Everyone-acls (if any)
    userid = request.authenticated_userid if request else None
    if not userid:
        return acls
    client = DBSession.query(Client).filter_by(id=userid).first()
    if not client:
        return acls
    user_id = client.user_id
    
    # Per-object grants from Keto
    obj_str = encode_object((client_id, object_id) if client_id else object_id)
    user_perms = keto_client.list_permissions_of_user(user_id)
    namespace_perms = user_perms.get(subject, {})
    
    # Add (Allow, Authenticated, action) for each granted action on this object
    for action in namespace_perms.get(obj_str, []):
        acls.append((Allow, Authenticated, action))
    # Wildcard (subject_override) grants apply to any object
    for action in namespace_perms.get(ALL, []):  # ALL = '__all__'
        acls.append((Allow, Authenticated, action))
    
    return acls

def acl_by_groups_shadow(object_id, client_id, subject, request):
    """Run both, compare DECISION outcomes (not raw ACL shapes — they differ
    by design), log mismatches. Returns the direct-branch ACL (Pyramid uses it).
    
    Decision comparison: for each (action) in the union of actions appearing
    in either ACL list, compute would-direct-permit vs would-keto-permit
    given the request's principals. Log mismatches with full context.
    """
    direct = acl_by_groups_direct(object_id, client_id, subject, request)
    try:
        keto = acl_by_groups_keto(object_id, client_id, subject, request)
    except Exception as exc:
        log.warning("[keto-acl-shadow] keto branch raised %s: %s — using direct",
                    type(exc).__name__, exc)
        return direct
    
    _compare_acl_decisions(direct, keto, request, subject, object_id, client_id)
    return direct

def acl_by_groups_dispatch(object_id, client_id, subject, request):
    from lingvodoc import acl as _acl
    if _acl.KETO_ENABLED:
        return acl_by_groups_keto(object_id, client_id, subject, request)
    if _acl.SHADOW_MODE:
        return acl_by_groups_shadow(object_id, client_id, subject, request)
    return acl_by_groups_direct(object_id, client_id, subject, request)
```

Same shape for `acl_by_groups_single_id_*` and `acl_by_subject_override_*`.

**`models.py` ACLMixin / SimpleAclMixin / NoIdAclMixin updates**:

```python
class ACLMixin(object):
    @classmethod
    def get_subject(cls):
        return cls.subject

    def __acl__(self):
        from lingvodoc.permissions import acl_by_groups_dispatch
        object_id = self.request.matchdict.get(self.object_id, None)
        client_id = self.request.matchdict.get(self.client_id, None)
        return acl_by_groups_dispatch(object_id, client_id, self.subject, self.request)

    def __init__(self, request):
        self.request = request
```

(SimpleAclMixin and NoIdAclMixin updated identically.)

### Shadow-comparison shape

The non-trivial part. `acl_by_groups_direct` returns `[(Allow, "create:perspective:5_3", "create"), ...]`; `acl_by_groups_keto` returns `[(Allow, Authenticated, "create"), ...]`. These have different principal-string schemes — comparing the lists for equality won't work.

What matters for production correctness: **would Pyramid have permitted the same actions** given the request's principals? So shadow comparison evaluates each ACL list against the principals set and compares outcomes.

```python
def _compare_acl_decisions(direct_acls, keto_acls, request, subject, object_id, client_id):
    """For each action seen in either ACL, evaluate whether direct vs keto
    would permit. Log mismatches. Used in shadow mode."""
    actions = set()
    for _allow, _principal, action in direct_acls + keto_acls:
        if hasattr(action, '__iter__'):
            continue  # ALL_PERMISSIONS or similar — handle separately if needed
        actions.add(action)
    
    principals = request.effective_principals  # invokes auth policy → groupfinder
    for action in actions:
        direct_permits = _evaluate_acl(direct_acls, principals, action)
        keto_permits = _evaluate_acl(keto_acls, principals, action)
        if direct_permits != keto_permits:
            log.warning(
                "[keto-acl-shadow] mismatch on action=%s subject=%s obj=(%s,%s): "
                "direct=%s keto=%s principals=%r",
                action, subject, client_id, object_id,
                direct_permits, keto_permits, principals)

def _evaluate_acl(acls, principals, action):
    """Mirrors ACLAuthorizationPolicy.permits's iteration logic."""
    for allow, principal, perm in acls:
        if principal in principals:
            if hasattr(perm, '__iter__'):
                if action in perm:
                    return allow == Allow
            elif perm == action:
                return allow == Allow
    return False
```

### Sites changing

- `lingvodoc/permissions.py` — adds the 3-quartet `acl_by_groups_{direct,keto,shadow,dispatch}` plus `acl_by_groups_single_id_*` plus `acl_by_subject_override_*` plus `_compare_acl_decisions` + `_evaluate_acl` helpers
- `lingvodoc/models.py` — `acl_by_groups`, `acl_by_groups_single_id`, `acl_by_subject_override` either DELETED (if moved to permissions.py) or kept as backwards-compat aliases delegating to permissions.py; `ACLMixin.__acl__`, `SimpleAclMixin.__acl__`, `NoIdAclMixin.__acl__` updated to call `acl_by_groups_dispatch` etc. with `self.request` passed through
- No view_config changes; no Acl factory class changes

### Acceptance

- Structural: import + smoke load
- Repeat the audit experiment (instrumented trace + curl 4-5 REST endpoints with `permission='X'`):
  - Default mode: `acl_by_groups_dispatch` → `acl_by_groups_direct` (current behavior). Same 403/200 outcomes as today.
  - SHADOW_MODE: same outcomes; `[keto-acl-shadow] mismatch` logs only on real divergence.
  - KETO_ENABLED: outcomes match direct mode for representative requests.
- Smoke: log into FE, exercise dictionary CRUD + lexical entry mutations + grant flows under each mode; manually verify same UX.
- Iterative: shadow + cutover-rehearsal under SHADOW_MODE / KETO_ENABLED. Pass count within selenium flake of stable baseline.

### Sequencing

```
  ✅ 11.5 + 11.5.1
       ↓
  Chunk 11.7  (A1 sites in business logic + Alembic A)
       ↓
  Chunk 11.9  (REST traversal-ACL Keto-ization — this chunk)
       ↓
  Chunk 10    (flag flip)
       ↓
  Bake-in
       ↓
  Chunk 11.8  (B' sites + Alembic B)
       ↓
  Chunk 12    (alembic drop + groupfinder unwire + bucket-C deletion)
```

11.7 and 11.9 can in principle land in either order (no functional dependency between them) — both must complete before Chunk 10. Suggested order: 11.7 first because its scope is well-defined and mostly tested already through the existing dispatch chain; 11.9 second because its shadow-comparison shape is novel and benefits from having the Procedure-D-style verification mature.

### What this chunk does NOT do

- Does NOT refactor `groupfinder` body (per user's preferred scope)
- Does NOT unwire `groupfinder` from auth policy callback (Chunk 12)
- Does NOT delete `acl.check()` legacy function (Chunk 12 — confirmed unused by audit)
- Does NOT change view_config decorators or Acl factory classes (callsites/factories preserved)
- Does NOT touch GraphQL acl_check chain (already migrated via `acl.check_dispatch`)

### Open questions (resolve at execution)

1. **Performance impact of Keto-call-per-ACL-build**: every REST request with `permission='X'` triggers `keto_client.list_permissions_of_user(user_id)` (cached?) plus possibly `list_permissions_on_object` if the keto branch needs object-side data. Profile representative requests; cache `list_permissions_of_user` per-request. **Status 2026-04-26**: 11.9 shadow iterative completed in ~110 min (same as 11.7 shadow; no measurable wall-time regression). Per-request caching deferred to a follow-up performance-tuning chunk if production load shows degradation. Acceptable for cutover.
2. ~~**Org-membership-derived principals**~~ — **resolved 2026-04-25**. Historical decision (Chunk 3 design, see line 186-200 of this file) explicitly omits org→permissions subject-set rules from OPL because `organization_to_group_association` has 0 rows in production. Re-verified current data 2026-04-25: `organization_to_group_association = 0 rows`; `user_to_organization_association = 1 row`; `organization = 6 rows`. So the one user with org membership has 0 org-derived permissions (the `org.groups` inner loop iterates empty); groupfinder's org-derived principal contribution is vacuous across all users. **`acl_by_*_keto` does not need to enumerate org memberships.** Add comment in `acl_by_*_keto` body noting the assumption + pointing at this rationale section, so that if/when org→permissions becomes a real feature (would require populating `organization_to_group_association` AND adding a `members` subject-set rule in `namespaces.ts`), the code-side work needed is signposted. Also add a one-line check (e.g., assert at module-import time, or a periodic sanity probe in monitoring) that fires if `organization_to_group_association` row count rises above zero — surfaces the assumption violation immediately rather than via a slow correctness drift.
3. ~~**`AuthenticatedAcl` factory**~~ — **resolved 2026-04-26 during Phase A audit**. AuthenticatedAcl inherits `ACLMixin` for `__init__` but **overrides `__acl__`** to return `[(Allow, Authenticated, ALL_PERMISSIONS)]` statically. Same shape as `AdminAcl`, `RootAcl`, `ApproveAllAcl`: static-ACL factories that don't call `acl_by_*`. No refactor needed in 11.9. Documented in chunk_11_9/README.md "Acl factory classes inventory" table.
4. ~~**Reliance on `request.effective_principals` in shadow comparison**~~ — **resolved 2026-04-26 during Phase D + Phase E custom probe**. No recursion observed: `__acl__` runs after authentication, principals are cached. Phase D live-trace experiment + Phase E per-Acl-shape probe both ran shadow mode without recursion or hang.
5. ~~**`PerspectivePublishAcl`, `ApproveAllAcl`**~~ — **resolved 2026-04-26 during Phase A audit**. PerspectivePublishAcl inherits ACLMixin without overriding __acl__ → automatically gets the Phase B mixin update. ApproveAllAcl is a static-ACL factory (returns `[(Allow, Everyone, ALL_PERMISSIONS)]`) → no refactor needed. The 2 custom-`__acl__` overrides that DO need explicit Phase B updates are PerspectiveEntityAcl + LexicalViewAcl (resource-resolution before delegating to acl_by_groups_dispatch). All updated. Documented in chunk_11_9/README.md.


## Org-membership: revert to SQL — discussion 2026-04-26

### The triggering question

After the cutover rehearsal regression surfaced a second bypass class (`gql_organization.py:resolve_members` walking `self.dbObject.users` SQL ORM relationship → stale under KETO_ENABLED because `add_user_to_organization_keto` no longer writes SQL), I implemented the standard fix: a `list_organization_members_{direct,keto,shadow,dispatch}` quartet in permissions.py, refactored gql_organization.py to use it (commit `d98bd1f8`).

User question 2026-04-26 mid-implementation:

> was there any specific reason `user_to_organization_association` was decided to be transferred to Keto? cause e.g. it's somewhat inconsistent with the case of grants, where grant-user association is kept in the db, in the `grant.owners` json attribute to be specific.

The question prompted a re-examination of the original Chunk 3 OPL design decision and a small structural discussion that warrants its own decision record.

### The original design rationale (Chunk 3)

Per rationale.md "Why organization has a dual role" (lines 196-202 of this file, drafted at Chunk 3 design time):

`organization` was treated as dual-purposed:

1. **Permission target** — `BaseGroup.subject = 'organization'` with actions `approve/create/edit`. Existing data, ~3 basegroups, populated.
2. **Principal container** — users join orgs via `user_to_organization_association`, AND org membership *can imply permissions* via subject-set rules (e.g., a future OPL rule `dictionary:X#editor = organization:Y#members ∪ ...`).

The OPL composes both roles cleanly in a single `organization` namespace with target relations + a `members` principal relation. That structural elegance was the argument for migrating `user_to_organization_association → organization:X#members@User:Y` Keto tuples — to align the Keto data with the OPL's principal-container semantics.

### The architectural inconsistency surfaced 2026-04-26

The user's question pointed at `grant.additional_metadata['owners']` as a counter-example: a similar "list of users with structural relationship to a resource" pattern, but stored as JSON in SQL — never moved to Keto. Two near-identical patterns, two different decisions.

Possible reconciliations of the inconsistency (considered + dismissed):

1. **"`owners` is metadata not membership"**: thin distinction — semantically both are "list of users in a structural role on a resource". Implementation difference (JSON vs normalized table) was historical, not principled.
2. **"`organization#members` is referenced by OPL subject-set rules; `grant#owners` isn't"**: TRUE in design intent. But in PRACTICE the OPL never grew such rules — `organization#members` is declared but never used as a subject-set, just as a flag.
3. **"Org-membership feeds into derived permissions via `organization_to_group_association → Group → grants`"**: the original rationale, but `organization_to_group_association = 0 rows in production` (per Chunk 3 Open Q2 + 2026-04-25 re-verification). The derived-permissions feature is dead code; org membership is functionally just a boolean.

So the structural argument is real-but-thin. The implementation cost of keeping org-membership in Keto includes:

- A whole bypass class for `org.users` ORM walks (we just discovered + partially fixed it; more sites likely lurk in any future code that touches org membership)
- The `add/remove_user_to_organization_{direct,keto,shadow,dispatch}` quartet in permissions.py
- A new `list_organization_members_{direct,keto,shadow,dispatch}` quartet I just wrote (commit `d98bd1f8`)
- Special-case handling in `migrate_to_keto.py` (the "+1 from org membership" verification handling)
- Subprocess Keto-config propagation must include org-membership write paths
- Any future test suite that creates orgs needs to handle dual-write semantics

### Alternatives considered

**Option A: Keep `user_to_organization_association → organization#members` in Keto (status quo before this discussion)**
- Pro: structural alignment with OPL design intent; future-proofs the principal-container subject-set use case
- Pro: code-at-rest matches the design doc
- Con: implementation cost above (bypass class + quartet + migration special-case)
- Con: future-feature is currently aspirational; no plan to wire subject-set rules
- Con: inconsistent with `grant.owners` precedent — different rules for the same conceptual shape

**Option B: Revert org-membership to SQL-only (chosen)**
- Pro: simpler — no dispatch quartet, no Keto write/read for membership, no bypass class
- Pro: consistent with `grant.owners` pattern (both are "user-in-structural-role-on-resource" → SQL JSON or normalized SQL table)
- Pro: removes a class of cutover regressions structurally (any code that walks `org.users` just keeps working)
- Pro: deletes a Keto namespace relation (`organization#members`) → smaller OPL surface
- Con: forfeits future "subject-set permission derivation via organization membership" without a re-think
- Con: requires reverting recent commit + migrating-script adjustment + cleanup of Keto's existing `organization:X#members` tuples

**Option C: Defer the decision; keep `members` in Keto for now, address inconsistency in Chunk 12 cleanup**
- Pro: minimal disruption right now
- Con: ongoing complexity of fixing org-bypass sites for sites we haven't yet refactored
- Con: each new feature touching org membership has to navigate the dispatch shape
- Con: defers a decision that has a clear answer (the inconsistency is not actually defensible on practical grounds)

### Decision: Option B

Chosen because:

1. **The structural argument has thin practical backing.** The original design had `members` as a Keto relation to enable future subject-set rules (`dictionary:X#editor = organization:Y#members`). That feature has zero current implementation, no roadmap entry, and never appeared in OPL beyond the relation declaration itself. If revived later, the user/org/group/role architecture would deserve a fresh architectural pass anyway (likely informed by what the use case actually needs at that point).
2. **The grant.owners precedent is established.** Membership-style "list of users with a structural relation to this resource" already lives in SQL JSON for grants. The same pattern for orgs is a natural extension, not a deviation.
3. **It eliminates a bypass class rather than mitigating it.** The `org.users` bypass we just discovered would have analogues anywhere code touches org membership; refactoring all such sites + the dispatch quartet + subprocess propagation is real ongoing maintenance. Keeping membership SQL-side makes this category of bug structurally impossible.
4. **Reversibility is symmetric.** If the principal-container use case becomes real later, adding back a Keto representation is a focused change at that time. The current move-and-revert isn't wasted — it captured the design exploration in writing.
5. **Practical data is vacuous.** `user_to_organization_association = 1 row in production`. The migration is dropping (or will drop) a single tuple from Keto. Not consequential operationally.

### Consequences / what should be done

Changes to land:

**Code-side:**
1. Revert `commit d98bd1f8` (the `list_organization_members_{direct,keto,shadow,dispatch}` quartet in permissions.py + the gql_organization.py refactor of resolve_members + membership gates).
2. Revert the `add_user_to_organization_{direct,keto,shadow,dispatch}` quartet collapse: keep ONLY `add_user_to_organization_direct` (writes SQL `org.users.append`); rename to just `add_user_to_organization` (no dispatch needed). Same for `remove_user_from_organization`.
3. The `add/remove_user_to_organization` aliases in permissions.py (lines 553-560) collapse to direct SQL writes.
4. `views/v2/organization.py` reverts the in-progress refactor (uncommitted): keep `organization.users` SQL ORM walks as-is.
5. `gql_organization.py:resolve_members` reverts to `for dbuser in self.dbObject.users` (already-committed refactor in d98bd1f8 reverted).

**OPL-side:**
6. `lingvodoc/keto/namespaces.ts` — remove the `members` relation from the `organization` class.

**Migration-side:**
7. `lingvodoc/scripts/migrate_to_keto.py` — remove the `user_to_organization_association` migration block. Update verification expectations: `organization` namespace count = N (basegroup-derived only), no longer "N + 1 from org membership."
8. Keto data cleanup: drop existing `organization:X#members@User:Y` tuples from `keto` and `keto_exp` databases. One tuple in current data per the rationale notes.

**Plan/rationale doc-side:**
9. This discussion section preserved as the decision record.
10. The Chunk 3 §"Why organization has a dual role" already amended above to point here.
11. Chunk 6 acceptance line "user_to_organization_association rows | 1" entry — annotate that org-membership is no longer migrated to Keto.
12. Any other rationale.md / plan.md / acceptance.md mention of "+1 from org membership" or `add_user_to_organization_keto` — update / strikethrough.

**Bypass audit follow-up:**
13. The `bypass_audit.md` "A1" table — remove the org-membership entry from the cutover-blockers list (it's structurally not a bypass under the new world).
14. The remaining 5 A1 sites in bypass_audit.md are unaffected by this decision; refactor them per the original audit plan.

Sequencing: revert org-membership-to-SQL in its own commit; then continue the bypass refactor for the remaining 5 A1 sites; then re-run cutover rehearsal.

### What this preserves vs forfeits

Preserves:
- All BaseGroup-based org permissions (`organization/create/edit/approve` actions) continue to live in Keto exactly as they do today.
- All write-through dispatch behavior for permissions on orgs.
- All shadow-mode signal collection during the dual-write era.

Forfeits:
- The future "subject-set permission derivation via org membership" use case requires a fresh architectural pass when it becomes a real requirement. (No code currently expects this; no users are blocked by this.)
- A small symmetry between OPL declared relations and migrated data (the `members` relation in the OPL would have been declared-but-empty post-revert; cleaner to remove the declaration too).
