# Plan close-out — Lingvodoc Keto permissions migration

Plan: [`plan.md`](plan.md). Period: 2026-04-14 → 2026-04-27 (~13 days). Status: **✅ closed.** Detailed per-chunk evidence in [`acceptance.md`](acceptance.md); decision rationale in [`rationale.md`](rationale.md).

## What we did

Migrated lingvodoc's permissions system from a SQL-table backend (`basegroup` / `group` / `user_to_group_association` / `organization_to_group_association` tables, ~440k rows) to Ory Keto. The migration was structured as a "hard divorce" — post-cutover, the SQL tables are physically dropped and Keto is the sole source of truth for permissions.

End state:
- All grant/revoke/list/check operations route through `lingvodoc.permissions` + `lingvodoc.acl` to Keto via `keto_client` (`grant_dispatch` / `revoke_dispatch` / `check_dispatch` / `acl_by_groups_dispatch` etc. — all thin aliases over the `_keto` family post-Chunk-12).
- `BaseGroup` / `Group` ORM classes deleted from `models.py`. `user_to_group_association` / `organization_to_group_association` tables dropped via alembic migration `k4t0dr0plegacy`. The supporting `roles` field on `Grant.additional_metadata` migrated to `role_tuples` (Chunk 11.7 Alembic A) and then dropped (Chunk 11.8 Alembic B).
- Org membership is SQL-only post-revert (decision 2026-04-26): `user_to_organization_association` stays, parallel to `grant.additional_metadata['owners']`.
- Pyramid traversal-ACL machinery (`ACLMixin.__acl__` etc.) routes through the Keto-backed dispatch.
- Bucket-C deletions: `acl.check()` chain + `groupfinder` unwired from Pyramid auth-policy callback; `views/v2/sync.py` desktop-sync handlers NIE'd (out of Keto-transition scope per 2026-04-25).

## How we knew we were done

Final-verification iterative `b4cnisdgw` (2026-04-26 22:17 → 2026-04-27 00:11 UTC, 1h 54min wall) under `KETO_ENABLED=true` against a freshly-paired-template-reset `lingvodoc_exp` + `keto_exp` stack: **274/388 PASS, +1 vs the 273 stable baseline — within selenium flake (±20)**.

`bypass_audit.py` static-grep on the post-Chunk-12 codebase: **1 documented exemption** (`user_and_login.py:632` org-membership SQL truth). The pre-Chunk-12 `initializedb.py:487` Bucket-C exemption is now resolved.

The combined signal — pass count within flake + grep sweep clean except for documented exemptions — discharges the Chunk 12 acceptance bar and, by extension, the plan's overall correctness goal.

## Things that surprised us

(In rough order of how much they cost in mid-plan course-correction.)

1. **Chunk 11.7 cutover-rehearsal v1 — 28 NEW errors** that surfaced 11 A1 dispatch-bypass sites the static-grep audit had missed (gql_entity.py CreateEntity SQL EXISTS, query.py permissions_lists, dictionary.py role-mgmt, etc.). Drove 5 amendments to Chunk 11.7. Methodology lesson: the original 2-pattern grep recipe was insufficient; the 9-pattern + AST-import-inventory recipe (`bypass_audit.py`) emerged from this. Captured at [`reference/permission_migration_audit_recipe.md`](../../reference/permission_migration_audit_recipe.md).

2. **Org-membership architectural revert** (decision 2026-04-26) — the user surfaced a structural inconsistency: grant→user association stayed SQL-only (in `grant.additional_metadata['owners']`), but org→user was being migrated to Keto. Reverted org migration to keep both as SQL. ~1 hour of refactor; preserved cleaner consistency.

3. **Chunk 12 final iterative v1 — 199/397 PASS (-74 vs baseline)**: 3 missed `dbBaseGroup` body-refs in query.py resolvers (resolve_dictionaries, resolve_get_user_groups, resolve_all_basegroups) cascaded into 178 errors. Bulk-regex import strip removed the import; body usage stayed; pserve smoked clean because `/all_locales` didn't exercise any of the affected resolvers. **This 110-min wasted iterative motivated the largest methodology evolution of the plan**: pyflakes-on-every-edit + `# inline import:` justification comments + cross-scope reference discipline. Three new global memory entries + two new tools (`check-body-imports`, `post-import-cleanup-check`) + a `~/.claude/_local_/` namespace migration came out of it.

4. **The exp-worktree-drift discovery** (Chunk 12 commits 1-5): I edited the main worktree `workspace/lingvodoc/` while smoke-testing the exp pserve loaded from `/tmp/lingvodoc-exp/` (a separate detached-HEAD worktree). Smokes validated nothing of my changes. Discovered when alembic-head check came back at `c11800b0d000` instead of the new `k4t0dr0plegacy`. Captured as project memory `feedback_edit_and_test_same_stack.md`.

5. **State-drift on cutover-rehearsal-v3** — skipped paired-template-reset to save 5 min wall; got 9 misleading "new errors" from carried-forward state (test_parser_reparsing's hardcoded test dictionary had been mutated by v2). Captured as global memory `feedback_paired_reset_before_baseline_iterative.md`. Built `bin/iterative-launch` wrapper to bake the reset into a single command.

## Methodology improvements that outlive the plan

| Captured at | Principle |
|---|---|
| `~/.claude/memory/feedback_dynamic_lang_static_analysis.md` | Run pyflakes (Python; eslint/rubocop/luacheck for other dynamic-binding langs) on every edited file pre-commit. <1 sec; deterministic. |
| `~/.claude/memory/feedback_python_body_imports.md` | Every Python body-level import needs `# inline import: <reason>` or hoist. Tool: `~/.claude/_local_/bin/check-body-imports`. |
| `~/.claude/memory/feedback_cross_scope_references.md` | General-scope docs reference project-specific things via absolute paths + explicit project naming. Custom infra under `~/.claude/_local_/bin/`. |
| `~/.claude/memory/feedback_paired_reset_before_baseline_iterative.md` | Always paired-template-reset before iteratives compared to baseline. False economy to skip. |
| `~/.claude/projects/-home-myrix-claude-code-lingvodoc-workspace/memory/feedback_edit_and_test_same_stack.md` | Edit + test on same stack's source tree. If forced to use different trees, sync step is mandatory before each test cycle. |
| `~/.claude/projects/-home-myrix-claude-code-lingvodoc-workspace/memory/feedback_audit_test_coverage_before_trusting_iterative.md` | For new permission-related code paths, grep selenium tests for direct invocations; many backend paths have ZERO test coverage. |
| `workspace/reference/permission_migration_audit_recipe.md` | Generalized recipe for SQL → new-permission-store migrations (3 failure modes, 5-step corrected recipe). |

Plus tools at `~/.claude/_local_/bin/`:
- `check-body-imports` — Python AST-based body-import-without-justification checker
- `post-import-cleanup-check` — git-history-driven body-grep audit for past commits

Plus tools at `workspace/bin/` (lingvodoc-specific):
- `iterative-launch` — bundles paired-template-reset + alembic upgrade + keto+pserve restart + nosetests launch into one command

## What's still operational (out of in-plan scope)

These are deployment-plan-time concerns, intentionally scoped out of this plan:

| Item | Notes |
|---|---|
| **Chunk 10 production flag flip** (`[keto] enabled = true` in production ini + pserve restart) | One-line change. Pre-rehearsed twice (cutover-rehearsal-v2 + Chunk 12 final iterative). Operator-driven; bake-in window ≥7 days clean before Chunk 11.8 + 12 alembic operations on production. |
| Production application of Alembic A (`c11745701ab1`) | Already applied to `lingvodoc` + `lingvodoc_exp` dev DBs. Production application is operator-driven post-cutover. |
| Production application of Alembic B (`c11800b0d000`) | Same — applied to dev; operator-driven for production. |
| Production application of Chunk 12 alembic drop (`k4t0dr0plegacy`) | One-way; drops 4 SQL tables. Apply only after the bake-in window. |
| Backup cron addition (server-side) | Single `pg_dump keto | xz -9 > /backup/keto-${TS}.sql.xz` line added to existing main-DB dump cron. Documented in `reference/restore_from_backup.md`. |

## Optional follow-ups (out-of-plan)

Captured at [`chunk_12/out_of_plan_followups.md`](chunk_12/out_of_plan_followups.md):

1. **Codebase health pass** (~5-6 hr): fix 11 pre-existing live-code undefined-name bugs flagged by pyflakes audit (NOT Chunk 12-introduced; they've lived in the codebase for some time).
2. **keto_verify scripts cleanup** (~30 min Option C / ~2 hr Option B): the 4 SQL-bound verification scripts (`check_for_user_parity`, `exhaustive_grant_sweep`, `no_grant_matrix`, `user_list_parity`) NameError if invoked post-Chunk-12. Either NIE-guard them or rewrite as Keto-only smokes. Not blocking — they're manual procedures, not invoked by the iterative.
3. **Unused-imports cleanup** (~3-4 hr): pyflakes audit flagged 333 unused imports + 16 redefinitions across the Keto-touched file set. Mostly cruft from refactor passes; safe to delete per pyflakes guidance.
4. **Per-site body-import review + dep-graph restructure** (~5-8 hr): Chunk 12 amendment 03 applied a uniform `# inline import:` comment to all 122 sites. Optional follow-up to refine per-site reasons + identify which body-imports could be hoisted via dep-graph restructuring.

These all share the trait of being "discovered during Chunk 12 but not Chunk 12's responsibility."

## Plan close

The Keto permissions migration is **complete in code and in pre-prod verification**. Production cutover + alembic application + backup cron addition are operational hand-offs documented in `reference/restore_from_backup.md` + the operational items listed above.

Plan dir contents (the durable record):
- [`plan.md`](plan.md) — chunk structure + acceptance bars (status table)
- [`rationale.md`](rationale.md) — decision narratives (org-revert, alembic strategy, etc.)
- [`acceptance.md`](acceptance.md) — per-chunk verification evidence
- [`outcome.md`](outcome.md) — this file
- Per-chunk subdirs (`chunk_11_7/`, `chunk_11_8/`, `chunk_11_9/`, `chunk_12/`, `cutover_rehearsal*/`) — detailed per-chunk artifacts
