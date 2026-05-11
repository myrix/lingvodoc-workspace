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
