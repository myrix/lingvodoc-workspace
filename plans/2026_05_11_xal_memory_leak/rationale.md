# Rationale — xal_proxy memory leak investigation

## Context

Conversation 2026-04-28 → 2026-04-29 between Vladimir Monakhov
(implementing the proxy sync feature on `xal_proxy` branch) and Ivan
Beloborodov (this user). Vladimir hit a per-call memory leak in the
sync function; Anthropic's chat suggested the SQLAlchemy ORM Session
as the holder; Vladimir tried `DBSession.expunge_all()` — no
improvement. Tracemalloc shows ~700 MB SQLAlchemy internals retained
per call (top hits in `sqlalchemy/event/base.py`, `sql/compiler.py`,
`sql/schema.py:1237/1238` Column ctor, `event/attr.py:319`,
`DDLEventsDispatch`, `_anonymous_label`, `_truncated_label`). Vladimir
asked Ivan to look deeper; Ivan agreed.

Local context: this dev container has the `xal_proxy` branch checked
out in both subrepos (lingvodoc backend + lingvodoc-react frontend).
Local "+" commit `f9f8d2a4 local postgres ini` re-points the ini files
at the local Unix-socket Postgres; no functional code changes vs
upstream.

## Where the leak runs (corrected during chunk C)

Initial reading of the code suggested the leak ran on the xal backend
(walking the xal DB). **Corrected after closer reading:**

`ListChanges` reads `local = settings['proxy']['local']` (gql_sync_xal.py:388).
On the xal backend `local='xal'`; on central `local='isp'`. If
`local != remote` (the `remote` parameter the GraphQL request carries),
the function returns the result of `cross_request()` (gql_sync_xal.py:651-652)
which **HTTP-forwards** the call to the remote server (using
`isp_server` or equivalent setting). The forwarded request hits
`ListChanges` on the remote side, where `local == remote`, so the
recursion executes locally on that backend.

For the colleague's reproduction (click on `b.localhost:4200`):
xal backend receives the call, sees `local='xal' != remote='isp'`,
forwards to central. **Central** runs the `process_db_objects`
recursion against its own (populated) DB. The leak occurs in
**central's** Python process.

Confirmed by the colleague's own message (28/04 18:50):
> "это приведёт к падению центрального сервера лингводока"
> ("this will lead to the central lingvodoc server crashing")

The xal DB only contributes the `sync_point` for the perspective via
`get_sync_point()` (gql_sync_xal.py:425-437). If xal lacks the
perspective's sync metadata, sync_point ≈ epoch 0 → max recursion on
central. So xal "needs to lack the perspective's sync metadata", a
much weaker requirement than "fully empty xal DB".

## What the leaking function does

`ListChanges(info, perspective_id, sync_between, action, sync_point,
foreign_side, debug_flag)` (gql_sync_xal.py:370-705) walks an
arbitrary FK graph rooted at a perspective ID. For each node:

1. Builds a CTE on the model + composite ID
   (gql_sync_xal.py:558-562).
2. Queries the CTE twice — once filtered by `sync_point`
   (gql_sync_xal.py:566-571), once for all children
   (gql_sync_xal.py:574-577).
3. Serializes changed objects into `local_result`.
4. Recurses into each child via `process_db_objects`
   (gql_sync_xal.py:618-642).

Recursion is unbounded by depth — limited only by the FK graph shape.
For a populated dictionary that's hundreds-of-thousands of queries per
`ListChanges` call. The `finally` block (gql_sync_xal.py:694-698)
does `del local_result; DBSession.expunge_all(); gc.collect()`.

## Why `expunge_all()` doesn't help (hypothesis)

`Session.expunge_all()` clears the Session's identity map — the dict
of `(class, primary_key) → instance`. It doesn't touch:

- The Engine's compiled-statement cache (per-engine plan reuse).
- The dialect's identifier-preparer / type-compiler caches.
- `sqlalchemy.event.registry._key_to_collection` — global event
  registrations keyed on the (class, identity) of every event target.
  Each fresh CTE/Selectable registers DDL events and never unregisters
  them.
- The MetaData/Schema-level Column instances built when the CTE is
  declared.

The colleague's tracemalloc top hits all line up with engine /
event-registry / Column-construction holders, not Session identity
map. Counts:

- `Column` 206,232 instances retained
- `_CompileLabel` 207,122
- `_anonymous_label` 151,462
- `_truncated_label` 103,126
- `DDLEventsDispatch` 275,451
- weakref 165,707

These are exactly the constructs that `.cte()` produces per call: each
CTE generates a fresh anonymous Selectable with its own column list,
labels, and DDL-event hookups. If they're being retained in a global
registry keyed by identity, neither `expunge_all()` nor `gc.collect()`
will reclaim them — there's a strong reference holding each one.

## Stack-layout decisions (why each)

User gave the decisions; recording the why so future-me / co-investigators
understand the trade-offs:

- **Use `lingvodoc_exp` for the xal backend.** Matches the colleague's
  "clean DB" reproduction notion (xal side is reset between runs).
  Costs us the exp-stack iterative for the duration; no iterative
  currently runs (last closed: monitor chunk 8 ✅, gitlog confirms).
  Aligns with `feedback_edit_and_test_same_stack.md` ("exp for
  destructive/isolated").
  - **Pivot mid chunk C:** initially seeded `lingvodoc_exp` from
    `lingvodoc_empty_template`. Discovered (a) `desk_signin` proxy
    auth fails on FK from `user.default_locale_id` against an empty
    `locale` table, and (b) the xal DB doesn't actually need to be
    empty for the leak — the leak runs on central, xal only
    contributes `sync_point` selection. Switched `lingvodoc_exp` to
    clone of `lingvodoc_template` (seeded). Empty template kept as a
    primitive; see `reference/empty_template_creation.md` "Status".

- **Two Redis dbs on one instance** (port 6379, db=0 + db=1). Config
  via the `db=` field in `[cache:redis:args]`. Avoids a second
  redis-server process. `db=0` vs `db=1` give logical-keyspace
  isolation — different `KEYS *` results, no cross-talk. Adequate for
  dev (not appropriate for prod, but this is dev-only).

- **Re-init `lingvodoc` one time.** Read-mostly during this
  investigation (xal frontend triggers reads against the centralized
  backend; centralized DB isn't written by the sync flow). Cheap to
  re-init if state ever drifts.

- **Empty template by truncating the existing seeded template.**
  TRUNCATE … RESTART IDENTITY CASCADE on every `public.*` table
  preserves schema + sequence definitions; much faster than
  empty-DB-+-alembic-from-scratch (alembic on lingvodoc = minutes,
  truncate of empty + small tables = seconds). Identical schema is
  guaranteed because the seeded template is already at alembic head.

## Empty-template creation procedure

(See `reference/empty_template_creation.md` for the standalone reference.)

```sql
-- 1. Clone the seeded template into a writable working copy:
CREATE DATABASE lingvodoc_empty_template TEMPLATE lingvodoc_template;

-- 2. Truncate every table in the public schema (preserves schema,
--    resets identity sequences, cascades through FKs). Note: this
--    also wipes alembic_version, which lives in public.
\c lingvodoc_empty_template
DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN SELECT tablename FROM pg_tables WHERE schemaname = 'public'
  LOOP
    EXECUTE format('TRUNCATE TABLE public.%I RESTART IDENTITY CASCADE',
                   r.tablename);
  END LOOP;
END $$;

-- 3. Restore the alembic_version marker. Claim the same schema state
--    the source template was at (capture before the truncate); this
--    way, per-clone "alembic upgrade head" correctly applies only the
--    migrations that happened since the dump was captured.
INSERT INTO alembic_version (version_num) VALUES ('b0148e63e586');

-- 4. Mark as template (read-only; can't be connected to except as TEMPLATE):
\c postgres
UPDATE pg_database
   SET datistemplate=true, datallowconn=false
 WHERE datname='lingvodoc_empty_template';
```

(The version literal `b0148e63e586` is the seeded `lingvodoc_template`'s
alembic-version — older than xal_proxy backend's source head
(`6fe531016cb5`) and unrelated to live `lingvodoc`'s previous
`k4t0dr0plegacy` (which came from a different branch's keto-cutover
migrations not present on xal_proxy). The actual one-time setup
captures the version dynamically from the cloned-template working copy
itself; see `reference/empty_template_creation.md`.)

Re-init of `lingvodoc_exp` then becomes the same shape as the existing
`iterative-launch` reset workflow, just pointing at the empty template:

```bash
sudo -u postgres psql -c "
  SELECT pg_terminate_backend(pid) FROM pg_stat_activity
   WHERE datname = 'lingvodoc_exp' AND pid <> pg_backend_pid();"
sudo -u postgres psql -c "DROP DATABASE IF EXISTS lingvodoc_exp;"
sudo -u postgres psql -c "CREATE DATABASE lingvodoc_exp TEMPLATE lingvodoc_empty_template;"
```

## Memory-measurement strategy

Combining what gives the best signal — colleague tried (1) and (3),
both are useful, but neither closes the case. (4) is what pins the
holder.

1. **RSS sampling** (`/proc/$pid/status` VmRSS) — what the OS sees.
   Ground-truth metric for "did we leak". Cheap; sample per request via
   a small Pyramid tween. CSV output enough.

2. **Tracemalloc snapshot diff** — Python-level allocation deltas by
   file:line. Reproduces colleague's evidence on local repro to
   confirm the same signature is reproducible (not server-environment-
   specific). Run on selected requests (tracemalloc roughly doubles
   memory; not free).

3. **`gc.get_objects()` + isinstance filter** — count instances of
   `Column`, `_anonymous_label`, `CTE`, etc. Confirms the type
   distribution from colleague's report on local repro.

4. **`gc.get_referrers()` walk** — the diagnostic. Pull a sample
   retained `Column` from `gc.get_objects()` and walk back to the GC
   root that's holding it alive. Tells us *what holds it*, not just
   *where it was allocated*. This is what tracemalloc alone (what
   colleague did) can't answer — and it's what closes the case.

5. **SQLAlchemy engine internals introspection** — direct read of
   `engine._compiled_cache`, `event.registry._key_to_collection`,
   dialect statement-compiler cache. Directly tests the F.1 / F.3
   mitigation hypotheses.

`tracemalloc` says "this line allocated X bytes". `gc.get_referrers()`
says "and Y is what's holding it". Without (4), we can ship a guess;
with (4), we can ship a fix.

## Mitigation order rationale

F.1 (engine query-cache cap) is first because it's a one-line config
change with no semantic risk — fast to test. If it doesn't help, the
leak isn't the plan cache; pivots to F.2/F.3.

F.2 (drop+recreate engine) is the brute-force "definitely clears
engine state" test — slow in production but a clean diagnostic.

F.3 (replace `.cte()` with reusable construct) targets the
event-registry hypothesis directly. Costs more code change but is the
right structural fix if the hypothesis holds.

F.4 (non-recursive batched queries) is the proper architectural fix
regardless of what specifically leaks — eliminates the per-call SQLA
construct churn entirely, and probably gives a large speed win too.
Largest blast radius; only worth it if F.1-F.3 don't fully close the
leak.

## Open questions / risks

- **Reproducibility on local repro.** Colleague's environment uses
  the ispras intranet Postgres + their docker stack. We're on a
  different OS/Postgres/data shape; not 100% guaranteed to leak the
  same way. D.1/D.2 confirms (or doesn't); if it doesn't reproduce
  locally we'd need to debug Vladimir's setup remotely.

- **`storage.path = /tmp/`** is shared between the two backends. The
  pickled sync results land in `/tmp/` with names that include the
  perspective ID + side ('isp' vs 'xal'). Should be no collision but
  worth a glance during D.3 smoke.

- **Apertium / parser deps** — not exercised by the dictionary-list /
  sync flow; no install needed for this investigation.

- **`xal_server` URL in `development.ini`** is `http://localhost:4200/`
  — the xal frontend, not the xal backend. The centralized backend
  proxies through the xal frontend (which then proxies the API call
  back to the xal backend on 7543 via the webpack proxy). Worth
  confirming during smoke that this routing works locally.
