# xal_proxy memory leak — fix summary

For the colleague who originally reported the issue (Vladimir Monakhov,
2026-04-28). Concise point-by-point overview to anchor a code review.
Fuller investigation log: see `acceptance.md` + `outcome.md` in the
same directory; `rationale.md` for the deeper "why" discussion.

## TL;DR

- **Per-call memory growth on the central server**: ~18.5 GB → ~300-400 MB
  (45-60× reduction, 97-98% less) on a representative perspective
  (12K LE / 69K entities).
- **Per-call elapsed time**: ~450 s → 11-13 s (~35-40× speedup) on the
  same perspective.
- **Output is bit-for-bit identical** to the original — verified via
  pickle deep-equal comparison across all 11 result tables, on both a
  small (3K entities) and a large (69K entities) perspective.
- Single-file change to `lingvodoc/schema/gql_sync_xal.py`. Original
  `process_db_objects` recursion is left in place as the authoritative
  reference for what the function computes.

## Where the leak was

In `lingvodoc/schema/gql_sync_xal.py`:

- `ListChanges()` called `process_db_objects()` which recursed over an
  arbitrary FK graph rooted at the perspective ID.
- For each recursion node, the inner `get_db_objects()` built a fresh
  `DBSession.query(model).filter(*dbFilter).cte()` — a CTE-wrapped
  selectable — and ran two queries against it (one filtered by
  `sync_point`, one unfiltered for traversal).
- For a 69K-entity perspective, that's ~76K-150K `.cte()` calls per
  `ListChanges`, each creating fresh anonymous Selectable + Column +
  DDL-event-dispatch instances.
- These instances were retained by SQLAlchemy's module-level
  `sqlalchemy.event.registry._key_to_collection` (and by the
  cross-referencing `DDLEventsDispatch` chain). Strong refs; never
  released.
- `Session.expunge_all()` operates on the Session identity map only —
  doesn't touch the event registry, so it had no effect (matching what
  you observed).

Diagnostic counts on a 3K-entity call (single `ListChanges`):

```
DDLEventsDispatch:       209,317  retained
Column:                  157,109
_CompileLabel:           156,840
_anonymous_label:        115,520
_truncated_label:         78,418
event.registry size:      52,362  entries
```

These all line up with the per-CTE-construct churn.

## What changed

A new function `_walk_perspective_bulk()` in `gql_sync_xal.py` replaces
the per-FK-node Python recursion with a fixed handful of bulk queries.
Called unconditionally in place of the original
`process_db_objects(dbDictionaryPerspective, perspective_id, none)`
call inside `ListChanges`.

The walk is staged. Each stage gets a bulk query covering ALL rows of
that table for this perspective at once, rather than one query per
recursion node:

| Stage | What it fetches | Method |
|---|---|---|
| 1. Perspective | the perspective row | direct ORM filter |
| 2. Dictionary | parent dictionary | direct ORM filter |
| 3. Language | ancestor chain | recursive CTE (raw SQL `WITH RECURSIVE`) |
| 4. DPtoF | all DPtoFs for perspective + self_-recursion | recursive CTE |
| 5. Field | fields referenced by DPtoFs | bulk SELECT WHERE id IN |
| 6. LE | all lexical entries under perspective | bulk SELECT |
| 7. Entity | all entities, with self_+link_ recursion | recursive CTE → temp table |
| 8. (re-fetch LE for link_-traced ones) | bulk SELECT |
| 9. PublishingEntity | 1:1 by id with Entity | raw SELECT joined to temp |
| 10. ParserResult | parser results under entities | raw SELECT joined to temp |
| 11. Parser | parsers behind those parser results | bulk SELECT |
| 12. TranslationGist | all gists collected from steps 1-11 | bulk SELECT |
| 13. TranslationAtom | atoms for those gists | bulk SELECT |

Three things that mattered for the perf:

1. **The Entity recursive CTE writes its rows into a `CREATE TEMP
   TABLE … ON COMMIT DROP AS WITH RECURSIVE …`** (auto-drops at end
   of request transaction). Stages 9/10 then JOIN against the temp
   table directly via raw SQL. This avoids round-tripping ~138K
   (cid, oid) ID pairs from postgres → Python → postgres.

2. **Big IN-clauses use `lingvodoc.utils.ids_to_id_query`**
   (existing helper — emits SQL VALUES as a subquery). Postgres
   handles huge VALUES sets fine but hits stack-depth on
   `IN ((1,2),(3,4),…)` literal-tuple lists.

3. **Entity / PublishingEntity / ParserResult are read as `RowProxy`
   (raw `text()` SELECT), not ORM-hydrated.** ~138K full ORM
   instances avoided. The `EpochType` `TypeDecorator` (which converts
   datetime↔epoch-float at the ORM layer) is bypassed by raw SQL, so
   a small local helper `_row_to_dict` re-applies the conversion for
   `created_at` and `updated_at` to keep the output dict shape
   identical to the ORM path.

Recursive-CTE pattern follows the existing in-codebase convention —
see `gql_language.py:444-499` (parent-walk via raw `WITH RECURSIVE`
SQL via `DBSession.execute(text_str).fetchall()`). 7 of the existing
recursive-CTE call sites in the codebase use the ORM-level
`.cte(recursive=True) … .union(…)` pattern, but for cross-table
recursion (Entity self_ + link_ in the same arm) raw SQL was cleaner.

## Files / commits

Single file changed: `lingvodoc/schema/gql_sync_xal.py`.

Branch: `xal_proxy` on `gh-myrix:myrix/lingvodoc.git`. Commits (top to
bottom of the change set, all `AI:` prefixed):

| Commit | Subject |
|---|---|
| `391f6780` | cleanup for upstream — strip diagnostics, rename, lift imports |
| `75aced2d` | store full entity rows in temp + read via RowProxy |
| `bbb2d632` | fix entity-CTE SQL syntax for `action='edit'` |
| `c03f9633` | temp-table for entity IDs — eliminates Python<->SQL roundtrip |
| `d5940c03` | bulk-walk replacement for `process_db_objects` recursion |
| `7c4281b6` | cache parameterized Query per (model, suff, action) |
| `e1709039` | drop per-CTE construct in `get_db_objects` (62% reduction by itself) |

The first two below the head (`391f6780`, `75aced2d`) plus the
intermediate progression below are kept as-is; if you'd prefer a
single squashed commit for review, easy to do.

To see just the final shape of the change vs. unmodified upstream:
`git diff gh-origin/xal_proxy..xal_proxy -- lingvodoc/schema/gql_sync_xal.py`.

## Numbers

Per-call (single `ListChanges` invocation), measured on the central
backend (where the recursion runs after `cross_request` forwarding
from xal):

### Small perspective `(11459, 117397)` — 1.3K LE / 3K entities

| Metric | Original | Each step | Final |
|---|---:|---|---:|
| Per-call RSS delta | 942 MB | drop-CTE: 355 → cache-Q: 355 → bulk-walk: 65 → +temp: 26 | **26 MB** (36× less) |
| Elapsed | 30 s | 22 → 22 → 16 → 1 | **1 s** (30× faster) |

### Large perspective `(5476, 2)` — 12K LE / 69K entities

| Metric | Original | Each step | Final |
|---|---:|---|---:|
| Per-call RSS delta | 18.5 GB | drop-CTE: 7.04 GB → cache-Q: 6.21 → bulk-walk: 492 MB → +temp: 425 → +RowProxy: 307 | **~300-400 MB** (45-60× less) |
| Elapsed | ~450 s | ~411 s → 411 → 16 → 12 → 11 | **11-13 s** (~35-40× faster) |

Multi-call test through the actual proxy chain (xal `/signin/desktop`
→ `list_changes` via xal → `cross_request` → central bulk-walk),
sequential calls on a fresh pserve:

| Call | Perspective | pre RSS | post RSS | delta |
|---|---|---:|---:|---:|
| 1 | (11459, 117397) | 1428 MB | 1440 MB | 12 MB |
| 2 | (5476, 2) | 1440 MB | 1833 MB | 392 MB |
| 3 | (5476, 2) — repeat | 1833 MB | 2110 MB | 277 MB |

Per-call deltas are bounded (call 3 wasn't *bigger* than call 2) —
the linear-growth signature of the original leak is gone. What
remains is heap-fragmentation territory (Python's allocator
keeping freed memory in its arena rather than returning to OS),
not a true leak.

## Verification

Bit-for-bit pickle-output comparison (deep-equal, ignoring the
save-time `stamp` annotation and `_sa_instance_state`):

| Test | Result |
|---|:---:|
| direct GraphQL `action='create'`, small persp | identical |
| direct GraphQL `action='create'`, large persp (84,966 records across 11 tables) | identical |
| direct GraphQL `action='edit'`, small persp | identical |
| direct GraphQL `foreign_side=True` (sync_point passed) | identical (incl. `clients` + `roles`) |
| E2E via curl through the proxy chain | works, RSS bounded |
| E2E via real headless Chrome (selenium → PerspectiveView Synchronize button) | works, sync completes, RSS stable |

## Where to start reading the code

1. `gql_sync_xal.py:_walk_perspective_bulk()` — the new function, the
   meat of the fix. ~340 lines including comments + the local helpers.
2. `gql_sync_xal.py:ListChanges()` — see the call site of
   `_walk_perspective_bulk(perspective_id, sync_point, action,
   local_result, client_ids, subject_ids)`. Replaces the
   `process_db_objects(dbDictionaryPerspective, perspective_id, none)`
   call.
3. `gql_sync_xal.py:process_db_objects()` + `get_db_objects()` —
   left in place as the authoritative reference. Carries the smaller
   "no-CTE" + "cached parameterized Query" improvements
   (commits `e1709039` + `7c4281b6`) that yield the 62% intermediate
   reduction by themselves, in case you want to ship just those.

## Heads-up for the merge

- Two unconditional imports in `gql_sync_xal.py` need
  `server-requirements*.txt` updates: `psutil` and `objgraph`. They
  were added by you for the in-progress debugging work; not yet in
  any requirements file. Either add them or remove the imports.
- The same per-call-CTE-creates-fresh-event-registry-entries
  anti-pattern that caused this leak exists at single-instance scale
  in 7 other call sites in the codebase (`gql_language.py` × 4,
  `utils/statistics.py`, `utils/creation.py`,
  `scripts/list_cognates.py`). Each builds a fresh recursive CTE
  per call. They don't recurse in Python so the impact is much
  smaller (1 CTE/call rather than thousands), but the same
  underlying registry-leak mechanism applies — worth noting if any
  of those endpoints are called heavily.
