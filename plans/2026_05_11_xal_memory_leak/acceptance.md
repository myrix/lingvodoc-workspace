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
