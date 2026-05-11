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
- B.3 pending — passwords for users 1/5/141 are already reset in the
  cloned `lingvodoc` because `init-lingvodoc.sh` bakes the bcrypt
  hash into the seeded template at seed time. Hash prefix verified
  (`$2a$12$tNxWXqi4Puyc5RX77V…` matches the literal in the init
  script). What's missing is the plaintext password to log in with —
  not stored locally (no `~/dev-notes.txt`). Need to ask the user.
