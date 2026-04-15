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

### Shared PostgreSQL, not a separate instance

Ory Keto's DSN takes any PostgreSQL database. It doesn't require its own server, just its own database (schema). Running a second PG instance would double the memory footprint and operational surface area for no benefit. The `keto` database and `lingvodoc` database coexist in the same PG server, in the same `lingvodoc-pgdata` volume — just two separate schemas.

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

### Single-int object IDs need no special namespace declaration

`organization` objects use bare int IDs (`organization:1`). `dictionary` objects use compound IDs (`dictionary:393_4`). But OPL doesn't constrain the shape of object IDs — they're arbitrary strings per Keto's design. The same `class dictionary` declaration accepts `dictionary:anything` as a valid object name. No split-by-id-shape needed.

---

## Chunk 4 rationale: Keto configuration (keto.yml)

### Single `keto.yml` vs paired dev/prod config files

Lingvodoc's main config (`development.ini` + `production.ini`) and docker configs (`docker_dev.ini` + `docker.ini`) both follow the paired-files pattern — both environments committed in the repo. I considered the same for Keto (`keto-development.yml` + `keto-production.yml`) but went with a single `keto.yml` for these reasons:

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

### REST API: expose for debugging

Keto serves both gRPC and REST on the same bind address and ports. Our app uses gRPC (via generated stubs — Chunk 5), but the REST endpoints remain available. No config flag needed. During migration and debugging, `curl 'http://127.0.0.1:4466/relation-tuples?namespace=dictionary&object=393_4'` is a much faster way to inspect tuple state than writing a Python harness.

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

## What we explicitly chose NOT to do

- **OPL rewrites for wildcards** — deferred; only useful if hierarchical inheritance is added later.
- **Separate Keto Postgres instance** — unnecessary, adds ops surface.
- **Keto as a docker-compose service** — unnecessary, adds network overhead.
- **Sync of perspective state / is_active to Keto** — fragile, no upside.
- **Migrate `check()` and `groupfinder()`** — legacy, out of scope. User said explicitly to leave them alone.
- **Admin user 1 bypass** — present in legacy `groupfinder()` but NOT in `check_direct()`. New `check_keto()` also doesn't add it; admin-ness is expressed via `__all__` wildcard grants on the relevant namespaces.
- **Scope to only live-used subjects** — basegroup has 15 subjects but GraphQL callsites touch ~6 live. We still migrate all 15 because the DB grants are there and any new call site would silently deny if a subject were missing.

## Open questions / deferred decisions

- Python gRPC client: generate stubs from .proto files directly vs use the `ory-client` Python package (REST-based, would be a semantic change from gRPC). Deferred to Chunk 5.
- Whether to run a dual-write "shadow mode" period comparing old vs new results before cutover. Deferred to Chunk 9; probably yes.
