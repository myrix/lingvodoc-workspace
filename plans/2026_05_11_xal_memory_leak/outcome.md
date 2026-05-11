# Outcome — xal_proxy memory leak investigation

**Resolved.** Per-call memory growth on the central backend reduced
from ~18.5 GB to ~300-400 MB on a representative perspective (~45-60×
less, ~97-98% reduction). Per-call elapsed time reduced from ~450 s
to ~11-13 s (~35-40× speedup). Colleague's reported "central server
crashes from swelling" condition fully eliminated.

## What was wrong

`lingvodoc/schema/gql_sync_xal.py:process_db_objects` Python-recursed
over an arbitrary FK graph for the proxy/sync flow. Each recursion
node built a fresh `DBSession.query(model).filter(*dbFilter).cte()`
selectable + two queries against it. The `.cte()` calls registered
DDL events in SQLAlchemy's module-level
`sqlalchemy.event.registry._key_to_collection`. Each event registration
held strong refs via the dispatch class chain; nothing released them
when the CTE went out of scope. Per-call growth was unbounded —
~18.5 GB on a 12K-LE / 69K-entity perspective. `expunge_all()`
(which the colleague had tried) operates on the Session identity map,
not the event registry, so it had no effect.

## Fix (final shape)

Lives at `gql_sync_xal.py:_walk_perspective_bulk` (lingvodoc commit
`391f6780` on `xal_proxy`). Replaces the per-FK-node Python recursion
with a fixed handful of bulk queries (~12-15) plus 3 recursive CTEs
(Language ancestors, DictionaryPerspectiveToField self-refs, Entity
self-+link-refs). The Entity recursive CTE additionally writes its
result rows into a temp table (`CREATE TEMP TABLE … ON COMMIT DROP AS
WITH RECURSIVE …`), and subsequent stages (PublishingEntity,
ParserResult) join against that temp table directly — eliminating
the Python<->SQL round-trip of all entity IDs. Reads through `text()`
raw SQL (RowProxy result, not ORM hydration); a local `_row_to_dict`
helper bridges RowProxy <-> ORM by applying the `EpochType`
TypeDecorator equivalent manually for `created_at`/`updated_at`.
Big IN-clauses use `ids_to_id_query()` (existing codebase helper —
SQL VALUES subquery) to avoid postgres' stack-depth limit on
literal-tuple IN.

The original `process_db_objects` recursion is kept in place as
the authoritative reference for what the function computes. The
attempt-2/3 improvements (drop the per-call `.cte()`; cache the
parameterized Query) are also preserved on the recursion path —
they constitute meaningful improvements independently of the
bulk-walk replacement.

## Verification

Bit-for-bit pickle-output comparison (deep-equal, stripping the
save-time `stamp` annotation and `_sa_instance_state`) against a
baseline captured with the pre-fix code:

| Test | Result |
|---|:---:|
| direct GraphQL `action='create'` on small persp (11459, 117397) | identical |
| direct GraphQL `action='create'` on large persp (5476, 2) | identical |
| direct GraphQL `action='edit'` | identical |
| `foreign_side=True` (sync_point passed via variables) | identical (incl. `clients` + `roles`) |
| E2E via curl through proxy chain (xal `/signin/desktop` → list_changes via xal → cross_request → central bulk-walk) | works, RSS bounded |
| Browser-driven E2E via selenium (PerspectiveView Synchronize button) | works, sync completes, RSS stable |

## Memory + time

| Perspective | Original RSS | Final RSS | Reduction | Original time | Final time | Speedup |
|---|---:|---:|---:|---:|---:|---:|
| (11459, 117397) [3K entities] | 942 MB | ~26-65 MB | ~15-35× | 30 s | 1-3 s | ~10-30× |
| (5476, 2) [69K entities] | 18.5 GB | ~300-400 MB | ~45-60× | ~450 s | 11-13 s | ~35-40× |

Per-call growth is now bounded (not compounding across calls). What
remains is heap-fragmentation territory (Python's allocator keeping
freed memory in its arena rather than returning to OS) — measured by
multi-call testing where successive deltas were ~similar in magnitude,
not adding up linearly.

## Commits

Plan-internal investigation log: `plans/2026_05_11_xal_memory_leak/acceptance.md`.

On `lingvodoc.git` branch `xal_proxy` (top to bottom):

| Commit | Subject |
|---|---|
| `391f6780` | cleanup for upstream — strip diagnostics, rename, lift imports |
| `75aced2d` | store full entity rows in temp + read via RowProxy |
| `bbb2d632` | fix entity-CTE SQL syntax for action='edit' |
| `c03f9633` | temp-table for entity IDs — eliminates Python<->SQL roundtrip |
| `d5940c03` | bulk-walk replacement for process_db_objects recursion |
| `7c4281b6` | cache parameterized Query per (model, suff, action) |
| `e1709039` | fix attempt: drop per-CTE construct in get_db_objects |
| `f84b8591` | (diagnostic) add gc/SA-engine diagnostic dump for chunk E |
| `4743a88e` | (diagnostic) instrument ListChanges with 3-sample-per-call RSS logging |

The final cumulative shape (`391f6780`) is what should go upstream.
The two diagnostic commits at the bottom (`4743a88e`, `f84b8591`)
were stripped by `391f6780`; the four substantive commits in between
(`e1709039`, `7c4281b6`, `d5940c03`, `c03f9633`, `bbb2d632`, `75aced2d`)
are progressive optimizations and can be squashed into one cleaner
"replace per-FK-node recursion with bulk-walk" commit for the
upstream PR if preferred.

## Side artifacts (kept)

- `lingvodoc_reduced_template` — a Postgres template with
  user-data tables truncated but auth + system bootstrap rows kept;
  created during chunk-G browser-test setup. Could be wired into
  `.devcontainer/init-lingvodoc.sh` alongside `lingvodoc_template`
  and `lingvodoc_empty_template` if a use case emerges.
- `lingvodoc_empty_template` — fully-empty schema-only template,
  created earlier in the investigation when "empty xal" was thought
  to be the required setup. Wired into init recipe already. Not
  actively consumed; see `reference/empty_template_creation.md`.
- Companion plan dir `plans/2026_05_11_dev_password_per_deployment/`
  scaffolded during chunk B for the separate work of replacing the
  committed shared dev bcrypt hash with a per-deployment generated
  password — independent of this investigation; not executed.

## What's not done (deferred)

- Squash/curate the lingvodoc commits into a smaller series for
  upstream PR if the colleague prefers fewer commits.
- The two `gql_sync_xal.py` deps (`psutil`, `objgraph`) that aren't
  in `server-requirements*.txt` — debug additions by the colleague.
  Should either be added to the requirements file or removed from
  the unconditional import block. (Currently installed manually
  in our dev venv to get pserve to start.)
- The 7s remaining cost of the two ~69K-row fetches (Entity +
  PublishingEntity) is now dominated by raw network/row-parse, not
  Python overhead. Could conceivably be further reduced via postgres
  COPY protocol, but probably not worth the complexity.
- The same per-call `.cte()`-creates-fresh-event-registry-entries
  pattern that caused this leak exists at lower scale in other
  endpoints in the codebase (7 recursive-CTE call sites in
  `gql_language.py`, `utils/statistics.py`, `utils/creation.py`,
  `scripts/list_cognates.py`). Each builds a fresh recursive CTE
  per call — same anti-pattern, just at single-instance scale.
  Worth noting; not within scope of this investigation.
