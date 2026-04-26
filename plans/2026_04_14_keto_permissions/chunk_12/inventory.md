# Chunk 12 — pre-flight inventory + execution plan (2026-04-26)

Captured before any code changes; surface narrowed from the original
plan.md "§3 enumeration" estimate (~6-10h) by post-Chunk-11.7+11.8
cleanup having already neutralized most of the live surface.

## Inventory of remaining surface

### Live SQL-permission-table references (excluding alembic/, scripts/migrate/, scripts/restore_entities_fields/, scripts/keto_verify/, scripts/poison_log.py, scripts/analyze_legacy_access_log.py)

373 grep hits for `\bGroup\b|\bBaseGroup\b` total. Distribution:

| File | Live? | Disposition |
|---|---|---|
| `permissions.py` | LIVE — `_direct` / `_shadow` backends + Group helpers | Delete `_direct` / `_shadow` quartets, helpers; collapse `_dispatch` → `_keto`; rewrite `grant_default_permissions` / `move_users_between_subjects` / `grant_user_permission_wildcard` / `grant_user_permission_from_role_tuple` bodies |
| `models.py` | LIVE — class defs at 2046, 2055; tables at 2011, 2016 | Delete BaseGroup, Group, user_to_group_association, organization_to_group_association |
| `acl.py` | DEAD — legacy `check()` chain confirmed 0 live callers (Chunk 11.9 audit re-verified by grep at 2026-04-26 inventory) | Delete `check()`, `check_direct*`, `check_shadow*`, `groupfinder`; collapse `check_dispatch*` → `check_keto*` |
| `views/v2/sync.py` | DEAD path under bucket-C (out of Keto-transition scope per 2026-04-25 user decision) | NIE — comment-out + `raise NotImplementedError` in functions that lose internals |
| `scripts/initializedb.py` | LIVE — legacy basegroup-seeding block at lines 429, 481-484, 539, 555, 571 | Delete legacy seed block (Keto seed already landed in commit 130a059d) |
| `utils/creation.py:add_user_to_group` | DEAD — only call site is `merge.py:_move_users_via_keto_enumeration:109`, which is itself dead (see below) | Delete + remove imports across 20+ files |
| `views/v2/merge.py:_move_users_via_keto_enumeration` | DEAD — defined but no live callers (the legacy callers were replaced with `move_users_between_subjects` in Chunk 11.5; only mentioned in a historical-note comment) | Delete |
| `models.py:acl_by_groups` / `acl_by_groups_single_id` / `acl_by_subject_override` shims (lines 2400, 2407, 2413) | LIVE only via `acl.py:check()` (which itself is dead) | Delete after `acl.py:check()` deletion |

### __init__.py wiring

Line 36: `from .acl import groupfinder`
Line 1023: `callback=groupfinder` in AuthTktAuthenticationPolicy

Per Chunk 11.9 audit: groupfinder's principal output is largely unused
post-Chunk-11.9 (traversal-ACL via Pyramid is bypassed in favor of
explicit dispatch calls). Disposition: change `callback=groupfinder` →
`callback=None` (Pyramid permits None; principals reduce to just the
authenticated userid).

### Alembic draft to move

`alembic/versions/drafts/k4t0_drop_legacy_perm.py`:
- `down_revision = 'b0148e63e586'` (japanese_custom_parser) — STALE.
- Current head is `c11800b0d000` (Chunk 11.8 Alembic B). Update
  `down_revision` to `c11800b0d000` before move.

### organization_to_group_association

Used in:
- `acl.py:26, 208, 385-387, 451-453, 565` — all inside legacy `check()` chain (dead)
- `permissions.py:1165-1224` — comments + sanity probe `_check_org_membership_assumption_holds()`
- `scripts/keto_verify/bypass_audit.py` + `scripts/poison_log.py` — audit patterns (keep)
- `scripts/restore_entities_fields/*` + `scripts/migrate/*` — historical (excluded)

Net: deleting `acl.py:check*` removes all live runtime use; the sanity probe in `permissions.py` can also be removed.

## Execution plan — ordered commits

Each commit is independently working (compiles + smoke). Final iterative validates the post-cleanup composite.

| # | Commit | Touches |
|---|---|---|
| 1 | Bucket-C: `acl.py` legacy `check()` chain + groupfinder unwire + delete + `models.py:acl_by_*` shim deletion | acl.py, __init__.py, models.py |
| 2 | Bucket-C: `views/v2/sync.py` NIE | views/v2/sync.py |
| 3 | `permissions.py` `_direct/_shadow` deletion + body rewrites + Group helper deletion | permissions.py |
| 4 | `utils/creation.py:add_user_to_group` deletion + `merge.py:_move_users_via_keto_enumeration` deletion + import cleanup grep pass | utils/creation.py, merge.py, ~20 importers |
| 5 | `initializedb.py` legacy-seed removal | scripts/initializedb.py |
| 6 | `models.py` class + table deletions | models.py |
| 7 | Alembic drop migration: update `down_revision` + move drafts/ → versions/ + apply to lingvodoc + lingvodoc_exp | alembic/versions/k4t0_drop_legacy_perm.py |
| 8 | Restore runbook + backup-cron docs | reference/restore_from_backup.md, plan.md update |

After commits 1-7, verification:
- Pserve smoke (start, hit /, hit /health/ready)
- G+H+E+I+D fast gates
- bypass_audit.py: must reach 0 hits (or known exemptions only)
- Final `grep -rn "BaseGroup|user_to_group_association"` must return only audit/historical files

After all commits + verification:
- Paired-template-reset → final iterative under KETO_ENABLED via `bin/iterative-launch exp`
- Compare to baseline 273; within selenium flake = ✅

## Risk register

| Risk | Mitigation |
|---|---|
| Pyramid auth-policy callback=None breaks something not predicted by 11.9 audit | Smoke after commit 1 includes a permission-protected REST endpoint (e.g. anon GET on Published-perspective dictionary) |
| Some live caller of `_direct`/`_shadow`/`acl.check` we missed in audit | Compile + smoke after commit 3; if NameError surfaces, identify caller and route to dispatch shape |
| Alembic drop fails on lingvodoc_exp due to FK/constraint surprise | CASCADE in DROP TABLE statements should handle; verify on exp first before main |
| Post-drop iterative reveals selenium tests that exercise a code path we deleted | If any cluster of NEW errors, isolate per-test; per the methodology lessons, paired-reset re-test confirms regression vs state-drift |

## Re-verification plan after Chunk 12

1. Final grep sweep per plan.md acceptance: `grep -rn "BaseGroup\|user_to_group_association" lingvodoc/lingvodoc/ --include='*.py' --exclude-dir=migrate --exclude-dir=restore_entities_fields --exclude=migrate_to_keto.py` returns ONLY:
   - alembic migration history (the drop migration itself + Alembic A + B + the original creation migrations)
   - audit scripts (`scripts/keto_verify/bypass_audit.py`, `scripts/poison_log.py`, `scripts/analyze_legacy_access_log.py`)
2. `bin/iterative-launch exp` runs cleanly through paired-reset + alembic upgrade (must successfully apply the new drop migration on a freshly-templated DB) + iterative.
3. Iterative pass count within selenium flake of 273 baseline.
