# xal_proxy memory leak — investigation plan

Branch: `xal_proxy` in both `lingvodoc/` and `lingvodoc-react/`.
Function under suspicion: `ListChanges` / inner `process_db_objects` in
`lingvodoc/lingvodoc/schema/gql_sync_xal.py:434-705` (recursion at
gql_sync_xal.py:618-642; CTE construction at gql_sync_xal.py:558-577;
finally-block expunge_all+gc.collect at gql_sync_xal.py:694-698).

Goal: identify root cause(s) of the per-call memory growth observed by
Vladimir Monakhov on the proxy/sync flow, and mitigate as far as possible.

See `rationale.md` for hypothesis, decision rationale, and full
empty-template + measurement procedures.

## Stack layout (decided)

| | Centralized | Xal/proxy |
|---|---|---|
| Backend ini | `development.ini` | `development-xal.ini` |
| Backend port | 6543 | 7543 |
| Frontend port | 3200 | 4200 |
| Frontend env | `PROD=http://localhost:6543` | `PROD=http://localhost:7543 LINGVODOC_BUILD_TYPE=proxy` |
| Postgres DB | `lingvodoc` (re-init from `lingvodoc_template`) | `lingvodoc_exp` (re-init from new `lingvodoc_empty_template`) |
| Redis | port 6379 db 0 | port 6379 db 1 |
| Storage path | `/tmp/` (prefix :6543) | `/tmp/` (prefix :7543) |

Note: `lingvodoc_exp` is the iterative test suite's stack DB. This
investigation displaces it on the exp stack while it runs (no
concurrent iterative).

## Chunks

### A. Setup — empty template + ini wiring

- A.1 Create `lingvodoc_empty_template` (clone `lingvodoc_template` →
  TRUNCATE all `public.*` tables RESTART IDENTITY CASCADE → mark
  `datistemplate=true, datallowconn=false`). One-time; persists. Cheap
  to clone for each xal-side reset.
- A.2 Add `reference/empty_template_creation.md` (symmetric to the
  `lingvodoc_template` section in `reference/parallel_stack_isolation.md`).
- A.3 Edit `development-xal.ini`:
  - `[cache:redis:args]` → `host=localhost port=6379 db=1`
- A.4 Edit `development.ini`:
  - `[cache:redis:args]` → `host=localhost port=6379 db=0`

### B. Setup — DBs initialized + passwords reset

- B.1 Re-init `lingvodoc` from `lingvodoc_template`; `alembic upgrade head`.
- B.2 Re-init `lingvodoc_exp` from `lingvodoc_empty_template`;
  `alembic upgrade head` against it.
- B.3 Apply test-password reset (per
  `reference/dev_mode_host.md` "Test users — password reset") to
  `lingvodoc`. Generated password recorded in
  `plans/.../local_creds.md` (gitignored — never committed). The xal DB
  has no users.

### C. Setup — services up

- C.1 Two pserve processes: `development.ini` (6543) + `development-xal.ini` (7543).
- C.2 Two npm dev servers: 3200 (centralized) + 4200 (xal proxy).
- C.3 Smoke: hit `http://b.localhost:4200/dictionaries_all`, log in via
  central frontend, confirm a dictionary list loads end-to-end.

### D. Reproduce baseline leak

- D.1 Wrap the xal pserve with RSS sampling — read
  `/proc/$pid/status` VmRSS before/after each `ListChanges` request,
  append to `plans/.../baseline/rss.csv`.
- D.2 Click 5 dictionaries in sequence on
  `b.localhost:4200/dictionaries_all`; record RSS delta per click;
  compare to colleague's tracemalloc shape. Establish leak signature
  (linear / plateau / accelerating).

### E. Diagnostic — locate the actual holder

Colleague's tracemalloc shows ~700 MB SQLAlchemy internals retained
(compiler/event/schema/elements/Column/_anonymous_label). `expunge_all()`
operates on the Session identity map only — doesn't touch engine /
event-registry / dialect caches. We go deeper:

- E.1 Replicate tracemalloc per-request snapshot diff locally; confirm
  signature matches colleague's.
- E.2 SQLAlchemy engine-cache introspection:
  - `engine._compiled_cache` size (if any)
  - `sqlalchemy.event.registry._key_to_collection` size delta per call
  - dialect type-compiler / identifier-preparer caches
- E.3 `gc.get_referrers()` walk on a sample retained `Column` /
  `_anonymous_label` instance — pin the GC root holding it alive.
  This is the diagnostic that closes the case.
- E.4 Hypothesis under test: **anonymous CTE/Label objects accumulate
  in SQLAlchemy event registry and/or engine plan cache, registered
  by `.cte()` calls in `process_db_objects` and never released.** Match
  rate of `Column` count growth to recursion call count would confirm.

### F. Mitigation — apply, measure, iterate

Candidate mitigations, ordered by cost / blast radius:

- F.1 **Engine query-cache cap**: `create_engine(..., query_cache_size=0)`
  or small bounded value. Cheap; trades CPU for retention. First test
  because it's a one-line change.
- F.2 **Drop & recreate the SA Engine** at end of `ListChanges`.
  Heavy-handed (kills pool) but isolates whether engine state is the
  holder.
- F.3 **Replace per-call `.cte()` with reusable Core constructs** (e.g.,
  parameterized subquery built once outside the recursion). Targets the
  per-CTE event-listener registration directly.
- F.4 **Re-architect `process_db_objects` to non-recursive batched
  queries** (collect IDs per table, one bulk SELECT per table, no
  per-node CTE). Largest change; probably the cleanest fix.

For each mitigation: re-run D.2's 5-click sweep, compare RSS + Column
count vs baseline, record in `findings/<mitigation>.md`.

### G. Wrap-up

- G.1 `outcome.md` — what worked, residual leak (if any), recommended
  PR scope for upstream.
- G.2 If a mitigation lands as the chosen fix, draft the diff against
  local `xal_proxy` (NOT pushed; user does the upstream merge by hand).

## Acceptance / outcome

`acceptance.md` updated per chunk as each lands. `outcome.md` written
only at plan closure (whole investigation done — not per chunk).
