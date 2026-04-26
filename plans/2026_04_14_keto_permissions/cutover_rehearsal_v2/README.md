# Cutover rehearsal v2 — combined validation iterative

Per `combined_validation_plan.md`. In flight as of 2026-04-26 09:31:23 UTC.

## Setup

| Field | Value |
|---|---|
| Started | 2026-04-26 09:31:23 UTC |
| Background task ID | `b4dkgttc4` |
| Stack | exp (pserve PID 2035689 → may have been replaced; iterative-time PID determined at completion) |
| Code tip (workspace lingvodoc keto branch) | `142dcb44` (Chunk 11.7 amendment 05) |
| Instrumentation in exp worktree (uncommitted) | rename-gambit proxy appended to `/tmp/lingvodoc-exp/lingvodoc/models.py` (lines 2774-2841 — 68-line block beginning with "TEMPORARY 2026-04-26 — rename-gambit module-attribute access logger"). To revert: delete that block. |
| ini settings (uncommitted in `/tmp/lingvodoc-exp/development.ini`) | `[keto] enabled = true` + `shadow_mode = false` + `log_legacy_table_access = true` |
| Pyramid log rotation | `args = ('%(here)s/pyramid.log', 'a', 67108864, 64)` — 64 MB × 64 = 4 GB cap (bumped from 64 × 32 = 2 GB pre-iter for safety margin) |
| Pre-run | paired template reset (lingvodoc_exp + keto_exp dropped + recreated from templates; Redis db 2 flushed); Alembic A `c11745701ab1` already at template head; migrate_to_keto.py --reset against fresh keto_exp (440,390 user_to_group tuples migrated cleanly; org-membership SKIPPED per the post-revert script) |

## Pre-iter sweeps

| Gate | Result | Notes |
|---|---|---|
| G — `write_path_check` | **8 passed, 2 failed** | EXPECTED: SQL-side checks (`grant_user_permission: SQL user in group.users`, `grant_user_permissions_bulk: SQL row inserted`) fail by design under KETO_ENABLED — dispatch routes to `_keto`. The `add_user_to_organization` Keto-side check that previously failed is gone post-revert (org membership SQL-only, no Keto check). |
| H — `schema_health` | **15/15 passed** | All 15 namespaces clean. `organization` namespace now has 3 relations (was 4 with 'members'). |
| E — `semantic_edge_cases` | **9/9 passed** | All quirks handled |
| I-10k — `check_for_user_parity` | **0 mismatched / 0 raised / 10000 ran** | Post-template-reset state |
| D — `user_list_parity` | **50 users, 0 divergences** | Canonical clean — `list_permissions_of_user_direct` no longer enumerates org membership entries (post-revert), so direct ↔ keto parity holds exactly |

## Three signals being captured

| Signal | Mechanism | Where logged |
|---|---|---|
| Test outcomes | nosetests xunit | `results.xml` + `run.log` |
| Legacy-table SQL access | `[keto] log_legacy_table_access = true` → poison_log SQL hook + class-`__init__` wrappers | `[keto-9.5-poison]` lines in `/tmp/lingvodoc-exp/pyramid.log` (rotated up to 4 GB) |
| Legacy-symbol module access | `_RenameGambitProxy.__getattribute__` on `lingvodoc.models` (instrumentation appended to `/tmp/lingvodoc-exp/lingvodoc/models.py`) | `[rename-gambit]` lines in same `pyramid.log` |

## What "complete" will mean post-this-iterative

Three independent strong methodologies converging on "no new A1 sites":

1. Test outcomes: pass count within selenium flake of stable baseline (273); failure clusters absent OR explained as pre-existing (parser_sah pattern from cutover_rehearsal v1 baseline).
2. poison_log captures: every callsite classifiable as expected (B' for 11.8, Bucket C for 12, or excluded helper-internal lookup like `grant_default_permissions` BaseGroup-resolve).
3. rename-gambit captures: every source file in the inventory either in the AST inventory (29 files) OR the excluded helpers (acl.py + permissions.py = 2 more = 31 total). NO unexpected file = audit demonstrably complete.

If all three converge, audit demonstrably complete with very high confidence.

## Failure modes + actions

Per `combined_validation_plan.md` "Failure-mode handling":

| Symptom | Action |
|---|---|
| Test pass count drops vs baseline by >5 | Investigate failure cluster; refactor any new A1 found; re-run |
| poison_log unique callsite NOT in expected B'/Bucket-C inventory | Read site, classify, refactor if A1 |
| rename-gambit unique source-file NOT in 31-file inventory | Audit file, add to inventory, refactor any A1 use |
| All three signals clean | Declare audit complete + cutover-ready; revert instrumentation; user proceeds with production flag flip |

## Post-iter actions (TBD on completion)

1. Capture artifacts to this directory: `run.log`, `results.xml`, `pyramid.log` (gzipped if large), `pre_*.log` (already here), `post_*.log` (TBD).
2. Run post-iter G+H+E+I+D sweeps.
3. Analyze 3 signals.
4. Either: declare clean + revert instrumentation OR refactor + re-run.
5. Update plan.md + acceptance.md if clean.

## Revert checklist (when audit declared complete)

- [ ] Remove rename-gambit block from `/tmp/lingvodoc-exp/lingvodoc/models.py` (lines 2774-2841)
- [ ] Set `[keto] log_legacy_table_access = false` in `/tmp/lingvodoc-exp/development.ini`
- [ ] Optionally revert `[keto] enabled = true` → `false` if exp stack needs to be available for non-rehearsal experiments
- [ ] Optionally revert log rotation `64 → 32` if 4 GB cap not needed long-term
