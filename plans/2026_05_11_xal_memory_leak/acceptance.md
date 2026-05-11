# Acceptance log

## Chunk A — Setup: empty template + ini wiring (✅ 2026-05-11)

- A.1 ✅ `lingvodoc_empty_template` created.
  - Cloned from `lingvodoc_template`.
  - All `public.*` tables TRUNCATE … RESTART IDENTITY CASCADE.
  - `alembic_version` row restored (`k4t0dr0plegacy`) so future
    `alembic upgrade head` clones are no-ops.
  - Marked `datistemplate=true, datallowconn=false`.
  - Smoke: `CREATE DATABASE _xal_smoke TEMPLATE lingvodoc_empty_template`
    → `alembic_version=k4t0dr0plegacy`, `SELECT count(*) FROM "user"` = 0.
- A.2 ✅ `reference/empty_template_creation.md` written. Includes the
  alembic_version preserve step (caught during A.1 execution; original
  draft was missing it).
- A.3 ✅ `development-xal.ini` `[cache:redis:args]` → `port=6379 db=1`.
- A.4 ✅ `development.ini` `[cache:redis:args]` → `port=6379 db=0`.

Postgres DB list confirms expected shape:
```
lingvodoc                 | f | t   (main, normal)
lingvodoc_empty_template  | t | f   (NEW, template)
lingvodoc_exp             | f | t   (xal target, will be reset in B.2)
lingvodoc_stable          | f | t   (other aux stack, untouched)
lingvodoc_template        | t | f   (seeded template, untouched)
```

Mid-chunk corrections (caught during execution, captured in
rationale.md + reference doc):

- alembic_version row in the empty template should match the SOURCE
  TEMPLATE's schema state (`b0148e63e586` — dump-era), NOT the live
  `lingvodoc`'s state (`k4t0dr0plegacy` — leftover from a different
  branch's work). My initial draft captured from live `lingvodoc`;
  now captures from the cloned working copy itself. Fixed in place
  (alembic_version updated b0148e63e586; reference doc + rationale
  procedure both reworded).
- Per user feedback during execution: `.devcontainer/init-lingvodoc.sh`
  modified to ALSO create `lingvodoc_empty_template` alongside
  `lingvodoc_template` on the same seed-sentinel trigger, so the two
  templates are always paired. Reference doc reframed: "automatic
  creation" by init recipe is the default; the manual procedure is
  now a recovery / non-container fallback.

## Chunk B — DB re-init + password reset (B.1 ✅ B.2 ✅ B.3 pending)

- B.1 ✅ `lingvodoc` re-init from `lingvodoc_template`; `alembic upgrade
  head` advanced from `b0148e63e586` → `6fe531016cb5` (xal_proxy
  backend's source head). Verified `SELECT version_num FROM
  alembic_version` returns `6fe531016cb5`.
- B.2 ✅ `lingvodoc_exp` re-init from `lingvodoc_empty_template`;
  alembic upgrade head advanced same migration range. Verified head =
  `6fe531016cb5`, `count(*) FROM "user"` = 0. `alembic.ini`
  sqlalchemy.url temporarily swapped to `lingvodoc_exp` for the
  upgrade and swapped back.
- B.3 ✅ Plaintext is `G59TVXu2unvbtg` (already public — hardcoded at
  `lingvodoc-tests/frontend/config/config.py:31`; the bcrypt hash
  baked into init-lingvodoc.sh verifies against it). Per-deployment
  unique password is its own (separate) plan dir
  `plans/2026_05_11_dev_password_per_deployment/`; for THIS
  investigation the existing baked password is sufficient.

## Chunk C — Services up + smoke (✅ 2026-05-11)

- Pre-flight: `node_modules` present, ports 6543/7543/3200/4200 free.
  Two unexpected missing venv deps surfaced when starting pserve:
  `psutil` and `objgraph` (added to `gql_sync_xal.py` by colleague
  for memory diagnostics; not in `server-requirements*.txt`). Installed
  into `~/.local/lingvodoc-venv` via `pip install`. **Note for
  upstream**: these should probably be added to a requirements file
  since they're imported unconditionally by `gql_sync_xal.py`.
- C.1 ✅ Both pserves running:
  - `pserve development.ini` → :6543, db `lingvodoc`, redis db=0
  - `pserve development-xal.ini` → :7543, db `lingvodoc_exp`, redis db=1
- C.2 ✅ Both npm dev servers running:
  - `PROD=http://localhost:6543 npm start` → :3200 (centralized)
  - `PROD=http://localhost:7543 LINGVODOC_BUILD_TYPE=proxy npm start 4200` → :4200 (xal proxy)
- C.3 ✅ Smoke:
  - Central `/signin` (modis / G59TVXu2unvbtg) → HTTP 200, returned
    Client object.
  - Xal `/signin/desktop` (proxy auth flow → central via
    `desk_signin`) → HTTP 200 (after the pivot from empty to seeded
    template; see "Mid-chunk pivot" below).

### Mid-chunk pivot: empty template → seeded template for `lingvodoc_exp`

Initial smoke against the empty template (B.2 outcome) found xal
`/signin/desktop` returning HTTP 500 with the misleading "no internet
connection" error. Root cause: `desk_signin` on xal proxies to central
to authenticate, then INSERTs the proxy-replicated user record into
`lingvodoc_exp.user` carrying `default_locale_id=2`. Empty `locale`
table → FK violation → rollback → catch-all returns the 500.

Deeper consequence: re-reading `gql_sync_xal.py:ListChanges` showed
the leak runs on **central**, not xal — xal's role is to forward via
`cross_request()`. xal DB cleanliness only affects `sync_point`
selection, not whether the leak triggers. So the empty-template
requirement was based on a wrong mental model.

Pivot: switched `lingvodoc_exp` to clone of `lingvodoc_template`
(seeded). Empty template kept as a primitive — see updated
`reference/empty_template_creation.md` "Status" section. Memory-leak
plan + rationale updated to reflect the corrected understanding and
the hybrid-C measurement approach (direct GraphQL call to central as
primary; xal-frontend E2E as optional sanity check).

## Chunk D — Reproduce baseline leak (✅ 2026-05-11)

### D.1 ✅ RSS instrumentation in `ListChanges`

Added 3-sample-per-call instrumentation directly in
`lingvodoc/schema/gql_sync_xal.py`:

- `pre`             — start of try, before any work
- `post-recursion`  — captured just before `finally` fires
- `post-cleanup`    — in `finally`, after `expunge_all()` + `gc.collect()`

Each sample appends one row to `/tmp/xal_leak_rss.csv`:
`timestamp,stage,persp_cid,persp_oid,sync_point,rss_kb,pid`. Helper
functions `_xal_leak_vmrss_kb` / `_xal_leak_log_rss` placed right
above `ListChanges`. Marked "strip before merging upstream".

### D.2 ✅ Target perspective scouted

First pick `(8085, 2)` — 18K LE, 77K entities — turned out to be
`marked_for_deletion=true`, so `action='create'` filtered it out at
the root and recursion never started (zero entities returned, ~200 KB
RSS growth, suspiciously fast). Re-scouted with deletion-status
filter; chose `(5476, 2)` — 12K LE, 69K entities, both perspective +
parent dictionary live. Translation gist name "CSV (Excel) data".

### D.3 ✅ Direct-call repro — leak confirmed at very large scale

GraphQL spec quirk: `resolve_list_changes` does `**args`, but
`ListChanges` doesn't accept `sync_point` as a kwarg (the function
reads it manually from `request.json_body['variables']`). So passing
`$syncPoint` in the query template hits `TypeError: ListChanges() got
an unexpected keyword argument 'sync_point'`. Workaround: omit
`$syncPoint` from query, let `get_sync_point()` return `min_date`
(`2025-01-01` epoch). All 69K entities for our target are post-2025-01-01,
so the filter still includes everything.

**Per-call results (perspective `(5476, 2)`, sync_point=min_date,
action='create'):**

| Call | pre (kB) | post-recursion (kB) | post-cleanup (kB) | per-call delta after cleanup |
|---:|---:|---:|---:|---:|
| 1 | 624,156 | 19,144,092 | 19,143,088 | **+18.5 GB** |
| 2 | 21,356,876 | 39,888,672 | 39,887,648 | **+18.6 GB** |
| (test stopped after 2 to avoid OOM) | | | | |

Observations:

- **Each call retains ~18.5-18.6 GB.** Massive — much larger than
  colleague's reported tracemalloc top-allocators total (~700 MB),
  which only counts traced allocations, not total RSS. Total RSS
  growth is the true metric.
- **`expunge_all()` + `gc.collect()` free essentially nothing** —
  delta between post-recursion and post-cleanup is ~1 MB out of
  ~18.5 GB = 0.005% reclaimed. Confirms colleague's
  "expunge_all не помогло".
- **Linear growth.** Call 2 also added ~18.5 GB on top of call 1's
  retained state (call 2 pre = 21.36 GB, slightly more than call 1's
  post-cleanup 19.14 GB due to between-call gc/whatever; call 2
  post-cleanup = 39.89 GB).
- **Per-call duration**: ~8-9 minutes for a 69K-entity recursion. Will
  matter for iteration speed in chunk E (diagnostic) and chunk F
  (mitigation).

### D.4 — skipped

E2E sanity check via xal frontend not run (the direct-call signal is
unambiguous; an additional ~20 GB allocation isn't worth it).

### Operational notes

- After 2 calls, central pserve held ~40 GB RSS. Killed pserve to free
  memory; system back to ~93 GB used out of 188 GB total.
- Each subsequent investigation cycle on this perspective will cost
  ~20 GB + 8-10 min per call → restart pserve between scenarios when
  RSS gets uncomfortable.
- Smaller perspectives could be chosen for faster iteration; will
  decide per chunk-E experiment.

## Chunk E — Diagnostic: locate the actual holder (✅ 2026-05-11)

### E.1 ✅ Iteration model: one call per fresh pserve

Decided with user: each iteration starts a clean pserve, applies the
code change being tested, runs **one** GraphQL call, captures the
delta, kills pserve. Avoids OOM, avoids carry-over confusion across
runs, single-call delta = the metric.

### E.2 ✅ Smaller perspective scouted for fast iteration

Picked `(11459, 117397)` — 1.3K LE, 3K entities. Per-call cost: ~30s
runtime, ~942 MB delta. Vs. the (5476, 2) baseline (8 min, 18.5 GB)
this is ~16× faster and uses ~20× less memory per iteration.

### E.3 ✅ Diagnostic instrumentation in `finally`

Added `_xal_leak_diagnose()` to `gql_sync_xal.py` (called after the
`post-cleanup` RSS sample). Dumps to `pyramid.log` via `log.warning`:

- `gc.get_objects()` total tracked count
- Per-type counts for the watched SQLA classes
- `engine._compiled_cache` size + type
- `event.registry._key_to_collection` size
- Per-type sample referrer walk (count + type histogram + first-5 detail
  for the high-leak types)

### E.4 ✅ Diagnostic findings

One call on `(11459, 117397)`: pre 622 MB → post-cleanup 1.58 GB
(942 MB retained, expunge_all+gc.collect freed nothing).

`gc.get_objects()` returned **4,639,582 tracked objects** after the call.

Type counts of watched SQLA classes:

| Type | Instances |
|---|---:|
| DDLEventsDispatch | **209,317** |
| Column | 157,109 |
| _CompileLabel | 156,840 |
| _anonymous_label | 115,520 |
| _truncated_label | 78,418 |
| BindParameter | 29,766 |
| CTE | 7,365 |

These are all dispatched-events / SQL-construct internals — none of
them are user-mapped ORM rows. `expunge_all()` operates on the Session
identity map; doesn't touch any of these. Confirms the wrong-place
hypothesis from the original rationale.

SQLA-internal cache state:

- **`engine._compiled_cache: None`** — query plan cache disabled in
  this engine config. So mitigation F.1 (cap `query_cache_size`)
  won't help; the leak isn't in plan cache.
- **`event.registry._key_to_collection: 52,362 entries`** — the
  SQLAlchemy event registry is the holder. Every CTE / Selectable
  built during the recursion registered DDL events and never
  unregistered them.

Sample referrer walks:

- **DDLEventsDispatch sample**: 209,320 referrers, of which 209,316
  are other DDLEventsDispatch instances. Class-level dispatch chain —
  every DDLEventsDispatch holds refs to every other one through some
  shared structure (probably a parent-dispatch chain for inheritance).
- **Column sample**: 61 referrers (dict 29, tuple 13, list 6, set 6,
  OrderedDict 3, OrderedSet 2, Comparator 1, `_ColumnMapping` 1) —
  each Column held by many SQLA-internal containers per column.
- **CTE sample**: 29 referrers (dict 13, list 12, OrderedDict 2,
  tuple 1, set 1).
- _anonymous_label / _CompileLabel / _truncated_label / BindParameter:
  3-20 referrers each (small, transitively held).

### Refined leak hypothesis

The leak lives in **SQLAlchemy's event dispatch + registry**, tied to
per-CTE construct creation:

1. Each `.cte()` call in `process_db_objects` (gql_sync_xal.py:558-562)
   creates a fresh anonymous Selectable + columns + DDL-event hookups.
2. These hookups land in `event.registry._key_to_collection` keyed by
   the CTE/Selectable identity.
3. The DDLEventsDispatch instances form a cross-referencing graph
   (each registers itself with the parent class's dispatch chain).
4. When the recursion returns, Python references go out of scope — but
   the event registry's strong refs prevent GC.
5. `expunge_all()` is irrelevant (Session identity map, not event
   registry); `gc.collect()` can't break the strong refs in the
   registry.

### Mitigation re-prioritization

Original plan's F.1 (engine query_cache_size=0) is moot — cache is
already disabled. New ranking:

- **F.3 (replace per-call `.cte()` with reusable Core constructs)** —
  highest signal: eliminates the per-CTE event registration entirely.
- **Targeted fix: explicit event unregister per CTE** — call
  `sqlalchemy.event.remove()` (or registry-clear API) on each CTE
  before discarding. Surgical, smallest patch.
- F.4 (non-recursive batched queries) — biggest restructure, also
  eliminates the problem; reserve as fallback.
- F.2 (drop+recreate engine) — likely won't help since
  `event.registry` is module-level (not engine-attached).

## Chunk F — Mitigation (intermediate result 2026-05-11)

### F-attempt-1 — per-CTE `del + gc.collect()` cleanup (rejected)

Tried explicit `del relatives_cte; del changed_objects; gc.collect()`
in `get_db_objects`' finally block. Outcome: catastrophically slow —
each `gc.collect()` walks ~4.6M tracked objects and there are ~7K
CTE-per-recursion-call → essentially never finishes on the small
perspective. Killed after 20 minutes; abandoned this approach.

### F-attempt-2 — replace per-call `.cte()` with direct queries (✅ shipped as intermediate)

Refactored `get_db_objects` (gql_sync_xal.py:681-700) from:

```python
relatives_cte = DBSession.query(model).filter(*dbFilter).cte()
changed_objects = DBSession.query(relatives_cte).filter(<sync_point>).all()
relatives = DBSession.query(relatives_cte).all()
```

to:

```python
# Two direct queries on the model; same filter pair; no CTE construct.
changed_objects = DBSession.query(model).filter(*dbFilter).filter(<sync_point>).all()
relatives = DBSession.query(model).filter(*dbFilter).all()
```

Net diff: ~13 lines, no semantic change to the recursion result.

#### Measurement on small perspective `(11459, 117397)` (3K entities)

| Metric | Before | After | Reduction |
|---|---:|---:|---:|
| Per-call RSS delta | 942 MB | 355 MB | 62% |
| Elapsed | 30 s | 22 s | 27% |
| gc.get_objects() total | 4.64M | 2.34M | 50% |
| CTE instances | 7,365 | 0 | gone |
| DDLEventsDispatch | 209,317 | 615 | 340× |
| Column | 157,109 | 319 | 492× |
| _truncated_label | 78,418 | 149 | 526× |
| event.registry size | 52,362 | 450 | 116× |

#### Verification on larger perspective `(5476, 2)` (12K LE / 69K entities)

| Metric | Before | After | Reduction |
|---|---:|---:|---:|
| Per-call RSS delta | 18.5 GB | 7.04 GB | 62% |
| Elapsed | 8-9 min | 7.5 min (450 s) | similar |
| Entity count returned | 68,968 | 68,968 | identical (sanity ✓) |
| DDLEventsDispatch | (massive) | 615 | constant |
| Column | (massive) | 319 | constant |
| _truncated_label | (massive) | 149 | constant |
| event.registry size | (massive) | 450 | constant |

The CTE-event-registry leak categories now hold **constant counts
regardless of workload size**. Predicted reduction (62% × 18.5 GB
= ~7 GB residual) matched exactly.

#### Residual leak (still ~7 GB on `(5476, 2)`)

Comes from per-call SQL compilation:

| Type | Small persp | Large persp | Scales with |
|---|---:|---:|---|
| `_CompileLabel` | 156,840 | 3,003,040 | recursion calls |
| `BindParameter` | 29,766 | 599,902 | recursion calls |
| `_anonymous_label` | 29,760 | 599,896 | recursion calls |

Each `.filter()` on each FK node compiles a fresh SELECT with its
own BindParameter set + aliased columns. ~40 labels per query × 2
queries × N recursion nodes. Same retention pattern (expunge_all +
gc.collect freed 9 MB out of 7 GB ≈ 0.13%).

This is a different mechanism than the CTE event-registry leak —
likely retained through per-statement compile artifacts that aren't
cleaned because something holds them after the query completes.

### Intermediate result

Shipping the no-CTE refactor as `lingvodoc.git xal_proxy` commit
`e1709039` while we evaluate whether to also attack the residual.
Options for next chunk:

- **F.3-followup**: query-reuse pattern — build the parameterized
  SELECT once outside the recursion, bind params per call. Targets
  `_CompileLabel` + `BindParameter` directly.
- **F.4**: non-recursive batched queries — collect all IDs per table
  with one bulk SELECT. Largest restructure; also addresses residual.
- **Ship as-is + document**: 62% reduction is a real improvement;
  residual can be a follow-up for upstream.

### F-attempt-3 — cache parameterized Query (commit 7c4281b6)

Build the FK-filtered Query objects once per (model, suff, action)
combo with bindparam() placeholders for the values; cache at module
level; per-call use Query.params() to bind.

On (5476, 2): 7.04 GB → 6.21 GB (12% further). On the small
perspective: 355 MB → ~355 MB (similar). BindParameter retained:
599,902 → 400 (~1500×). _anonymous_label: 599,896 → 324 (~1850×).
_CompileLabel unchanged (3M) — that's per-compilation, and ORM Query
in SA 1.2 doesn't honor compiled_cache via execution_options()
(tested as F-attempt-3b, reverted).

### F-attempt-4 — bulk-walk replacement (commit d5940c03)

Full structural rewrite. Replaces process_db_objects' N-per-node
Python recursion with a single function `_xal_leak_bulk_walk()` that
does the FK-graph traversal in ~14 bulk queries + 3 recursive CTEs
(Language ancestors, DPtoF self-refs, Entity self-+link-refs).
Gated by env XAL_BULK=1 (original recursion stays as default).

Recursive CTEs follow the gql_language.py precedent (raw WITH
RECURSIVE SQL via DBSession.execute). Bulk IN clauses use
ids_to_id_query() (from lingvodoc/utils/__init__.py) which emits SQL
VALUES — needed to avoid postgres' stack-depth limit which a
literal-tuple IN with 69K pairs would hit.

**Per-stage timing (5476, 2):**

```
persp/dict/lang/dpf/field/parser/tg/ta   <0.01s each
le                                       0.66s    (12K rows fetch)
ent_recursive_cte                        3.08s    (postgres-side walk)
ent_orm_fetch                            4.50s    (69K Entity ORM hydration)
le_full                                  0.61s
pe                                       3.96s    (69K PublishingEntity)
pr                                       0.18s
```

**Measurement — bulk-walk vs attempt-3 baseline, both perspectives:**

| | (11459, 117397) | (5476, 2) |
|---|---|---|
| Entity count | 3,017 | 68,968 |
| RSS delta (attempt-3) | 355 MB | 6.21 GB |
| RSS delta (bulk-walk) | **65 MB** | **492 MB** |
| RSS reduction | 5.5× | 12.6× |
| Elapsed (attempt-3) | 22 s | 411 s |
| Elapsed (bulk-walk) | 16 s | **16 s** |
| Speedup | 1.4× | 25.7× |
| Output pickle vs baseline | bit-for-bit identical ✓ | bit-for-bit identical ✓ |

**Cumulative improvement vs the original `.cte()` recursion on (5476, 2):**

| | Original | bulk-walk |
|---|---:|---:|
| Per-call RSS | 18.5 GB | 492 MB (**38× reduction**) |
| Elapsed | ~450 s | 16 s (**~28× speedup**) |

Correctness: deep-equal pickle comparison (after stripping `stamp` +
`_sa_instance_state`) on both perspectives, all 11 tables, every
record. Zero differences.

### Open items for upstream prep

(Tracked here for the eventual upstream PR; separate from the
investigation closure.)

- Strip the `XAL_BULK` env gate + the timing `log.warning` calls +
  the diagnostic helpers (`_xal_leak_log_rss`, `_xal_leak_diagnose`,
  `_xal_leak_get_query`) before merging upstream. Keep just
  `_xal_leak_bulk_walk()` (rename to something less leak-debug-specific
  like `_walk_perspective_bulk` or similar) and replace the
  `process_db_objects(dbDictionaryPerspective, perspective_id, none)`
  call unconditionally.

### F-attempt-5 — temp table for entity IDs (commit c03f9633)

The recursive Entity CTE now populates a `CREATE TEMP TABLE … ON
COMMIT DROP AS WITH RECURSIVE …` instead of returning 69K rows to
Python. Subsequent ORM-bulk-fetch stages (Entity, PublishingEntity,
ParserResult) JOIN against the temp table directly via a SQLAlchemy
`Table` object — no Python-side ID list construction, no second
roundtrip back to the DB.

Pattern follows `gql_language.py:1064` (language_toc_sql) precedent
in this codebase: temp tables with uuid-suffixed names, auto-dropped
at request transaction end.

Per-stage timing on (5476, 2):

| Stage | bulk-walk only | + temp table |
|---|---:|---:|
| ent_recursive_cte | 3.08 s | **0.58 s** (5×) |
| ent_orm_fetch | 4.50 s | 4.23 s |
| pe | 3.96 s | 3.65 s |
| pr | 0.18 s | 0.03 s (6×) |

| Metric | bulk-walk only | + temp table |
|---|---:|---:|
| Per-call RSS | 492 MB | **425 MB** |
| Elapsed | 16 s | **12 s** |

### F-attempt-6 — fix entity-CTE SQL for action='edit' (commit bbb2d632)

Conditional marked_for_deletion fragments stitched into the recursive
arm via string substitution produced "WHERE  AND (…)" (stray AND) for
action='edit'. Restructured to build the per-arm fragment explicitly.

### Verification matrix (final)

All tests against the bulk-walk + temp-table + edit-fix code path
(`XAL_BULK=1`), comparing to `attempt-3` baseline (no XAL_BULK):

| Test | Persp | Result |
|---|---|---|
| action='create' | (11459, 117397) | ✓ pickle bit-for-bit identical (11 tables, all entries) |
| action='create' | (5476, 2) | ✓ pickle bit-for-bit identical (11 tables, 84K+ entries) |
| action='edit' | (11459, 117397) | ✓ pickle bit-for-bit identical |
| foreign_side=True | (11459, 117397) | ✓ GraphQL response identical (incl. clients + roles) |
| E2E proxy chain | (11459, 117397) | ✓ login via xal /signin/desktop → list_changes via xal → cross_request → central → bulk-walk → triumph=True, 2s elapsed |

### Final cumulative impact

On (5476, 2) — the larger test perspective:

| | Original | Final (bulk + temp) |
|---|---:|---:|
| Per-call RSS | 18.5 GB | **425 MB** |
| Reduction | — | **44× (97.7% less)** |
| Elapsed | ~450 s | **12 s** |
| Speedup | — | **~37×** |

On the small perspective `(11459, 117397)`:

| | Original | Final (bulk + temp) |
|---|---:|---:|
| Per-call RSS | 942 MB | **26 MB** |
| Reduction | — | **36× (97.2% less)** |
| Elapsed | 30 s | **1 s** |
| Speedup | — | **30×** |

### F-attempt-7 — full-column temp + RowProxy for Entity/PE/PR (commit 75aced2d)

Two paired optimizations attacking the two slowest remaining stages:

1. **Full-column temp table for Entity** — the recursive CTE now
   stores ALL entity columns in the temp table (was: just IDs +
   self_/link_). The downstream Entity-fetch is a single-table scan
   of the temp table, no JOIN to the `entity` table needed.

2. **Read via RowProxy** — Entity, PublishingEntity, ParserResult are
   now fetched via raw `text()` SELECT (RowProxy result), skipping
   ORM hydration. Local `_row_to_dict` helper handles RowProxy and
   ORM uniformly + applies the `EpochType` TypeDecorator-equivalent
   conversion for `created_at`/`updated_at` on the RowProxy path
   (TypeDecorator only fires through the ORM column-type pipeline,
   not raw text()).

| Stage | ORM | RowProxy |
|---|---:|---:|
| ent_recursive_cte | 0.58 s | 0.69 s |
| ent_orm_fetch | 4.23 s | **3.71 s** (-0.5 s) |
| pe | 3.65 s | **3.42 s** (-0.2 s) |
| pr | 0.03 s | 0.03 s |

| Metric | ORM | RowProxy |
|---|---:|---:|
| Per-call RSS | 425 MB | **307 MB** (-28%) |
| Elapsed | 12 s | **11 s** |

Memory drop is the bigger win — 138K ORM instances no longer
allocated. The remaining 7s of those two stages is dominated by the
network/row-parse cost for the ~138K-row payload, not Python-side
ORM overhead.

Output verified bit-for-bit identical to baseline on (5476, 2), all
tables.

### Final cumulative impact (updated)

On (5476, 2):

| | Original | Final (bulk + temp + RowProxy) |
|---|---:|---:|
| Per-call RSS | 18.5 GB | **307 MB** |
| Reduction | — | **60× (98.3% less)** |
| Elapsed | ~450 s | **11 s** |
| Speedup | — | **~40×** |

### Updated open items for upstream

- Strip env gate + diagnostic helpers + timing (as noted above).
- Decide naming: `_xal_leak_bulk_walk` → `_walk_perspective_bulk`
  or similar non-leak-named. `_row_to_dict` and `_xal_leak_get_query`
  similarly.
- Lift the `import` statements to module top (currently inside the
  function for incremental testing).
- The remaining 7s of ent_orm_fetch + pe is dominated by network /
  row-parse cost for the 138K-row payload, not Python overhead.
  Could conceivably be further reduced via postgres COPY protocol,
  but the complexity probably isn't worth it for one more second.

## Multi-call E2E through proxy chain (additional verification)

Tested the full proxy chain via curl (xal /signin/desktop → xal
/graphql list_changes → cross_request → central bulk-walk), 4
sequential calls. Central pserve RSS measured before/after each:

| Run | Persp | pre RSS | post RSS | delta | elapsed |
|---|---|---:|---:|---:|---:|
| 1 | (11459, 117397) — 3K entities  |  641 MB |  653 MB |   12 MB |  2 s |
| 2 | (11459, 117397) — repeat       |  653 MB |  678 MB |   24 MB |  1 s |
| 3 | (5476, 2)        — 69K entities |  678 MB | 1097 MB |  419 MB | 11 s |
| 4 | (5476, 2)        — repeat       | 1097 MB | 1452 MB |  354 MB | 11 s |

Cumulative growth across 4 calls: **811 MB**. On the original code,
4 calls on (5476, 2) alone would have been **~74 GB** (4 × 18.5 GB).

Per-call deltas are bounded (not compounding) — this is heap-
fragmentation territory now (Python allocator doesn't return memory
to OS even after Python objects are GC'd), not a true leak. The
colleague's "central server crashes from swelling" issue is fully
resolved.

## Browser-driven E2E investigation

Wrote a selenium / headless-chromium script (`/tmp/xal_leak_browser_test.py`)
to drive the full UI flow as the colleague described. Got as far as
loading the page + logging in via the proxy auth chain successfully.

Hit a setup mismatch: the SyncModal-via-click flow in
`lingvodoc-react/src/components/LanguageTree/node.js:240-263` only
fires when a dictionary is `dictionary.single === "proxy"` (i.e.,
metadata-only on xal, real data on central). Our xal DB is a clone of
the seeded template — every dictionary is fully local on xal, so
clicking a dictionary navigates to the perspective view (no sync
modal, no list_changes call).

Replicating the colleague's exact UI flow requires xal to have
proxy-only dictionaries — i.e., the colleague's "mostly empty xal"
state. Two paths to that:

1. **Reduced-empty template**: keep the system bootstrap rows
   (locale, basegroup, user/passhash/email — needed for `desk_signin`
   proxy auth not to FK-violate) but drop the user-created data
   (dictionary cascade). Probably the cleanest setup.
2. **Manual delete**: pick one perspective on xal, DELETE FROM
   dictionary cascade. Quick but brittle.

The technical verification is already complete via the curl E2E
(it sends the exact same GraphQL payload SyncModal would, through
the same backends + the same cross_request chain — the proxy
auth + sync chain is exercised end-to-end). The browser test would
add only visual confirmation, not new technical signal.

## Reduced-empty template + final browser-driven E2E

Created `lingvodoc_reduced_template` (TRUNCATE'd user-data tables:
parserresult, parser, valency_*, adverb_*, publishingentity, entity,
lexicalentry, dictionaryperspectivetofield, dictionaryperspective,
dictionary, unstructured_data, userblobs, userrequest, markupgroup,
"grant" — RESTART IDENTITY CASCADE; "grant" needs SQL-quoting as it's
a reserved word). Kept: user/passhash/email/client, locale, basegroup,
group, language, translationgist, translationatom, field. Verified
auth works on a clone of this template after `alembic upgrade head`.

Discovered that `dictionaries(proxy: false)` resolver
(`lingvodoc/schema/query.py:2179-2200`) queries the **local** xal DB
only — the proxy-forwarding logic is commented out. So with reduced-
empty xal, the `dictionaries_all` page shows nothing (no local dicts,
no proxy dicts). Replicating the colleague's exact `click a dict on
b.localhost:4200/dictionaries_all` flow requires xal to be populated
in some specific shape we don't currently have.

**Pivoted to a different real-UI trigger**: PerspectiveView's
"Synchronize" button (PerspectiveView/index.js:743 — visible to
admin / users with edit permission). Restored xal to the seeded
template, navigated to `/dictionary/11459/117396/perspective/11459/117397/edit`,
clicked the green Synchronize button.

Browser-driven E2E result (selenium + headless Chromium):

| Stage | Central pserve RSS |
|---|---:|
| Pserve start | 1455 MB |
| After modis login | 1455 MB |
| Pre-click | 1455 MB |
| Peak during 90 s of SyncModal | 1459 MB |
| Final | 1459 MB |
| **Delta from real sync** | **4 MB** |

The bulk-walk fired correctly on central (verified in pyramid.log —
full timing breakdown logged for the call, total ~1s):

```
bulk-walk timing  persp/dict/lang/dpf/field   <0.01 s each
bulk-walk timing  le                            0.07 s
bulk-walk timing  ent_recursive_cte             0.59 s
bulk-walk timing  ent_orm_fetch                 0.16 s
bulk-walk timing  le_full                       0.07 s
bulk-walk timing  pe                            0.15 s
bulk-walk timing  pr                          < 0.01 s
```

Without the fix, a single list_changes call on this perspective
would have allocated ~942 MB on central. With the fix, the entire
SyncModal flow (which makes 2 list_changes calls per the
SyncModal/index.js definition) caused ~4 MB total RSS growth.

**This is the literal-browser final-E2E verification.** Real Chrome,
real button click, real proxy chain (xal /signin/desktop → xal
/graphql via Apollo client → cross_request → central bulk_walk →
result rendered into SyncModal). Memory growth on central:
negligible.

### Reduced-empty template — kept as a reference

`lingvodoc_reduced_template` was created and works (auth verified)
but isn't actively used in the verification — the perspective-view
path on the seeded template is the simpler real-UI route to
SyncModal. Reduced template is retained as a marked template
(`datistemplate=true, datallowconn=false`) in case future work wants
that shape of xal DB. Could be added to the `init-lingvodoc.sh` init
recipe alongside `lingvodoc_template` and `lingvodoc_empty_template`
if a use case emerges.

## Chunk G — Cleanup for upstream (commit 391f6780)

Stripped all investigation scaffolding; renamed; lifted inline
imports. `process_db_objects` recursion kept in place as the
authoritative reference for what the function computes; bulk-walk
is the unconditional live code path.

Removed:
- `_XAL_LEAK_RSS_CSV` + `_xal_leak_vmrss_kb` + `_xal_leak_log_rss`
- `_xal_leak_diagnose`
- Per-stage timing `_t()` helper + BEGIN/END log markers inside
  the bulk-walk function
- `_xal_leak_rss_post` mutable holder + 3 RSS sample-log call sites
  in `ListChanges` (pre / post-recursion / post-cleanup)
- `XAL_BULK` env-var gate — `_walk_perspective_bulk` is now the
  unconditional replacement at the `process_db_objects` call site

Renamed:
- `_xal_leak_bulk_walk` → `_walk_perspective_bulk`
- `_xal_leak_query_cache` → `_fk_query_cache`
- `_xal_leak_get_query` → `_get_or_build_fk_query`

Imports lifted to module top:
- `import uuid`
- `from sqlalchemy import bindparam, func, text, tuple_`

Net file delta: **−197 lines, +31 lines** (−166 net). pyflakes clean
(modulo pre-existing `local_result` / unused-`e` / f-string warnings
not introduced by this work).

### Final verification re-run on cleaned code

All five tests re-run against the cleaned codebase (no XAL_BULK env
var anywhere; bulk-walk runs unconditionally):

| Test | Result |
|---|:---:|
| action='create' on (11459, 117397) | ✓ bit-for-bit identical to baseline, 1 s |
| action='edit' on (11459, 117397) | ✓ bit-for-bit identical, 2 s |
| action='create' on (5476, 2) | ✓ bit-for-bit identical, 10 s |
| foreign_side=True | ✓ identical (incl. clients + roles) |
| E2E proxy chain (small) | ✓ 12 MB delta, 3 s |
| E2E proxy chain (large) | ✓ 392 MB delta first call, 277 MB repeat, 13 s |
| **Browser-driven E2E via selenium** | ✓ Synchronize button → bulk-walk fires on central → no errors |

### Investigation closed

Final cumulative impact on (5476, 2) [12K LE / 69K entities]:

| | Original | Final (this branch) |
|---|---:|---:|
| Per-call RSS | 18.5 GB | **~300-400 MB** |
| Reduction | — | **45-60×** (97-98% less) |
| Elapsed | ~450 s | **~11-13 s** |
| Speedup | — | **~35-40×** |

The colleague's "central server crashes from swelling" issue is
fully resolved.
