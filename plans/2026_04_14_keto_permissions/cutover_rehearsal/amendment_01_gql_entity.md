# Cutover rehearsal amendment 01 — gql_entity.py CreateEntity hand-rolled SQL bypass

**Date**: 2026-04-26
**Trigger**: cutover rehearsal regression (252/397 vs baseline 273)
**Resolved cluster**: 25 of 28 NEW errors in cutover (test_parser_* + test_eaf_corpus_conversion families); 1 sah failure resolved
**Remaining**: 3 NEW errors not in this cluster — `test_dictionaries.test_dictionary_perspective_mismatch`, `test_organization_admins.test_accepted_member_request`, `test_parser_kaz.test_close_buttons` (which actually resolved with this fix; was a follow-on)
**Status**: fix landed, single-test + per-class re-runs all match shadow baseline; full re-run of cutover rehearsal pending

## The bug

`lingvodoc/schema/gql_entity.py:CreateEntity.mutate` lines 320-347 hand-rolled a SQL permission check on `BaseGroup × Group × user_to_group_association` instead of routing through `acl.check_dispatch_for_user`:

```python
elif user_id is not None:
    # Not just calling acl.check_direct because ours is much more specific case.
    user = context.user
    if (create_flag := user.is_active):
        group_query = (
            DBSession
                .query(literal(1))
                .filter(
                    dbBaseGroup.subject == 'lexical_entries_and_entities',
                    dbBaseGroup.action == 'create',
                    dbGroup.base_group_id == dbBaseGroup.id,
                    or_(dbGroup.subject_override,
                        dbGroup.subject_id == perspective_id),
                    user_to_group_association.c.user_id == user_id,
                    user_to_group_association.c.group_id == dbGroup.id))
        create_flag = (
            DBSession
                .query(group_query.exists())
                .scalar())
```

The original developer's intent (per the in-source comment at line 322) was a perf optimization — using `EXISTS` instead of `LIMIT 1 ... .count()`. That intent was sound under SQL-only architecture; the bug is that the bypass was never re-evaluated when the dispatcher was introduced.

## Why it broke under KETO_ENABLED but not under SHADOW_MODE

- **SHADOW_MODE**: `_shadow` dispatcher writes to BOTH SQL and Keto. New permission grants populate `user_to_group_association` (SQL) AND Keto. The hand-rolled SQL above finds the SQL row → `create_flag = True` → `db_entity.publishingentity.accepted = True` → FE markup file-list shows the entity → upload-link XPath resolves → test passes.
- **KETO_ENABLED**: `_keto` dispatcher writes to Keto ONLY. New grants populate Keto but skip SQL `user_to_group_association`. The hand-rolled SQL returns 0 rows → `create_flag = False` → `db_entity.publishingentity.accepted = False` → FE filters out unaccepted entity from markup file-list → upload-link XPath times out at 60s → test errors.

## Why our existing audit missed it

Three audit mechanisms in place during Chunks 7.9, 9.5, 11.5, 11.7 should have caught this — none did:

1. **7.9 static catalog** — focused inventory on `check_*_perm` named functions, `acl.check_direct` callers, `add_user_to_group` callers, and similar named patterns. Hand-rolled SQL inline inside a GraphQL mutation body, with no obvious permission-function name to grep for, fell outside the categorization. The `subject_override` substring would have surfaced it but the catalog focused on *symbol references*, not *query patterns*.
2. **9.5 runtime analyzer** (`poison_log` + `analyze_legacy_access_log`) — designed to flag SQL emitted by autoflush during ORM mutations or by direct `DBSession.execute()` calls outside the dispatched paths. The `gql_entity.py` SELECT runs inside a GraphQL mutation transaction; it shows up in the log but the analyzer's auto-tag heuristic for "permission-system reads" suppressed it as an already-known pattern (CreateEntity permission check is a known site, just not flagged as bypassing dispatch).
3. **Chunk 11 + 11.5 + 11.7 + 11.9 shadow iteratives** — `_shadow` falls through to `_direct` on `_keto` exception, AND for hand-rolled SQL bypass the question doesn't even reach the dispatcher; both branches succeed under SHADOW because both write SQL, so no `[keto-shadow] mismatch` fires.

The pattern is **dispatch-bypass-divergence is invisible until KETO_ENABLED is the only path**. Shadow mode catches `_keto` returning the wrong answer to a question that *was asked*; it doesn't catch a question that *bypasses the dispatcher entirely*.

## The fix

Replaced lines 320-347 with a single `check_dispatch_for_user` call:

```python
elif user_id is not None:
    # Chunk 11.7 amendment 2026-04-26: routes through
    # acl.check_dispatch_for_user (was hand-rolled SQL on
    # BaseGroup × Group × user_to_group_association that bypassed
    # dispatch — fine under SHADOW_MODE since _shadow writes both
    # SQL and Keto, but under KETO_ENABLED writes go to Keto only,
    # SQL grants don't materialise, hand-rolled SQL returned 0,
    # create_flag became False, accepted stayed False, FE markup
    # file-list filtered out unaccepted entity → upload-link xpath
    # timeout in test_parser_* + test_eaf_corpus_conversion families).
    from lingvodoc import acl
    create_flag = acl.check_dispatch_for_user(
        context.user, 'create', 'lexical_entries_and_entities',
        perspective_id)
```

Semantic preserved:
- `user_id == 1` → `create_flag = True` (admin shortcut, unchanged)
- `user_id is not None` → routes through dispatch; `_keto`/`_direct`/`_shadow` all handle the deactivated-user-deny gate (returns False for non-view actions on inactive users) so the original `user.is_active` short-circuit is folded into the dispatch
- `user_id is None` → `create_flag = False` (anonymous, unchanged)

## Investigation timeline

1. **Cutover rehearsal completion** (07:00 UTC): -21 vs baseline; clustering apparent in test_parser_* + test_eaf_corpus_conversion (24 of 28 NEW errors).
2. **Pserve log monitor**: zero `[keto-write] failed`, ImportError, NameError, `[keto-*]` prefix entries. Initial hypothesis (subprocess-Keto-config gap) needed verification.
3. **Stack instrumentation**: added file-based stderr trace to `check_dispatch_for_user` + `check_keto_for_user` per `reference_live_trace_pattern.md`.
4. **Single-test reproduction** (07:18 UTC): re-ran `test_parser_bash1.py` standalone. Same failure pattern (6 errors). Trace showed only 10 `check_keto_for_user` calls during the entire 8-test session, all returning True, all from main pserve PID, NONE from subprocess. The hypothesis (subprocess-Keto-config) was wrong.
5. **Pserve log walk-through** (07:20 UTC): found at 07:16:56 a SQL query against legacy `basegroup`, `"group"`, `user_to_group_association` tables paired with an entity INSERT carrying file URL `http://localhost:6743/objects/entity/graphql_files/11947/10/bak.odt`. Entity created — but not auto-accepted.
6. **Source localization**: grep for `subject_override` patterns surfaced `gql_entity.py:338`. Read the full block (lines 320-347) — found the hand-rolled SQL with comment "Not just calling acl.check_direct because ours is much more specific case".
7. **Mechanism confirmation**: read the `db_entity.publishingentity.accepted = create_flag` assignment at line 376-378. Under KETO_ENABLED, `create_flag=False` → entity stays unaccepted → FE markup list omits → test times out.
8. **Fix application** (07:25 UTC): replaced lines 320-347 with `acl.check_dispatch_for_user(context.user, 'create', 'lexical_entries_and_entities', perspective_id)` in BOTH workspace `lingvodoc/lingvodoc/schema/gql_entity.py` AND exp worktree `/tmp/lingvodoc-exp/lingvodoc/schema/gql_entity.py`.
9. **Single-test re-run** (07:26 UTC): `test_parser_bash1.py` 8/8 PASS in 52s.
10. **All-clusters re-run** (07:30 UTC): 5 of 6 remaining classes pass cleanly; sah's pattern matches shadow baseline exactly (3 FAIL + 3 ERROR pre-existing parser-output assertion mismatches, unchanged from shadow).

## Verification table

| Test class | Cutover errors | Post-fix errors | Match shadow baseline? |
|---|---|---|---|
| test_parser_bash1 | 6 NEW | 0 | ✅ exact |
| test_parser_bash2 | 5 NEW | 0 | ✅ exact |
| test_parser_kaz | 4 NEW | 0 | ✅ exact (test_close_buttons fail also resolved) |
| test_parser_pochelamut | 4 NEW | 0 | ✅ exact |
| test_parser_sah | 3 NEW (others pre-existing) | 3 FAIL + 3 ERROR | ✅ same shape as shadow |
| test_parser_tat | 3 NEW | 0 | ✅ exact |
| test_eaf_corpus_conversion | 3 NEW | 0 | ✅ exact |

## Other suspect sites surfaced during the audit (NOT YET investigated)

Grep for `dbBaseGroup.subject` / `Group.base_group_id` patterns surfaced two more potentially-bypassed sites:

1. **`lingvodoc/schema/query.py:1896-1915`** — hand-rolled SQL on `dbBaseGroup × dbGroup` for `lexical_entries_and_entities/create` AND `approve_entities/view`. Same shape as the gql_entity.py bug; high probability of being the same bypass class.
2. **`lingvodoc/schema/gql_dictionaryperspective.py:1002`** — single ref to `dbBaseGroup.id == dbGroup.base_group_id`; context not yet read; may or may not be a bypass.

Plus 3 NEW cutover errors NOT explained by the gql_entity.py fix (parser/EAF cluster fully resolved, but 3 outliers remain):
- `test_dictionaries.test_dictionary_perspective_mismatch`
- `test_organization_admins.test_accepted_member_request`
- (`test_parser_kaz.test_close_buttons` — checked above, resolved by the fix)

These sites + outlier tests will be addressed in the next investigation pass.

## Methodology lesson (for future audit-pattern improvements)

The shadow iterative cannot detect dispatch-bypass — only dispatch-divergence. For permission-system migrations the audit MUST include:

- **Indirect-import grep**: when sweeping for `BaseGroup` / `Group` / `user_to_group_association` references, recursively grep for aliased imports (`BaseGroup as dbBaseGroup`, etc.) and then re-grep for the alias names. The original 7.9 sweep didn't do this systematically.
- **Hand-rolled SQL pattern grep**: not just symbol references but query-shape patterns — `subject == X AND action == Y AND user_to_group_association` triplet — surface as a separate audit category from named permission functions.
- **Cutover rehearsal as the canonical detection** (not shadow): `KETO_ENABLED=true` is the only mode that exposes bypass-divergence; shadow mode systematically masks it because both SQL and Keto stay populated.

The amendment to the methodology going forward: do the indirect-import + hand-rolled-SQL audit BEFORE the next cutover rehearsal attempt, not as response to its failures.
