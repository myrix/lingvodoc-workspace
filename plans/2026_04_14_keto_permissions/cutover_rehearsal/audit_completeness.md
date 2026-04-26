# Bypass-audit completeness conclusion — 2026-04-26

This document closes the question "is the bypass audit actually complete?" raised mid-investigation when amendment 04 surfaced 3 more A1 sites that the original audit (Chunk 7.9 catalog + first-pass `bypass_audit.md`) had missed. Combines static + runtime methodologies for triangulated assurance.

## Why earlier audits missed sites

The Chunk 7.9 catalog + the original `bypass_audit.md` first pass focused on 2 patterns:

- Pattern A: `user_to_group_association.c.` (raw SQL on the perm-association table)
- Pattern C: `(dbGroup|Group).users` (ORM backref enumeration)

These caught most A1 sites. They missed:

- **Hand-rolled SQL inside mutation bodies that didn't use the smoking-gun substring** — e.g., `gql_entity.py:CreateEntity.mutate` lines 320-347 used `dbGroup.subject_id == perspective_id` + `dbBaseGroup.subject == 'lexical_entries_and_entities'` style filters. The query DID use `user_to_group_association.c.` so Pattern A would have caught it; but the original 7.9 catalog focused on *named permission helpers* (`check_*_perm`, `add_user_to_group`, etc.) and didn't iterate the broader query-shape patterns. This is the gap that the gql_entity.py amendment 01 closed.
- **Boolean-context permission tests** like `if userlogged in group.users:` — the lowercase `group.users` form in a boolean test, not in a SQL `.filter()` chain. Caught by a tightened Pattern E (`\b(user|userlogged|...)\.(groups|organizations)\b`) on the second pass.
- **Wildcard-admin lookups** like `DBSession.query(Group).join(BaseGroup).filter(... Group.subject_override == True ...).one()` followed by `for user in group.users: ...`. Caught by Pattern F (`Group.subject_override`).
- **Single ORM-relationship walks**: `for group in user.groups:` (LOOK AT ME pattern) — caught by Pattern E.

The original Chunk 9.5 runtime analyzer (poison_log + analyze_legacy_access_log) was supposed to be the runtime cross-check, but its auto-tag heuristic suppressed already-known patterns including the SQL these bypass sites emit (looks like ordinary BaseGroup-join SQL).

The Chunk 11 + 11.5 + 11.7 + 11.9 shadow iteratives **structurally cannot** detect dispatch-bypass — they only detect dispatch-divergence, and bypass under SHADOW returns the same answer as direct because both SQL and Keto stay populated.

## The corrected methodology — 9 patterns

Combined static-grep recipe used in the second pass + final pass:

| Pattern | Description | Final-pass non-excluded hits |
|---|---|---|
| A | `user_to_group_association\.c\.` | 0 |
| B | `organization_to_group_association\.c\.` | 0 |
| C | `\b(dbGroup\|Group)\.users\b` | 0 |
| D | `\b(dbUser\|User)\.groups\b` | 0 |
| E | `\b(user\|userlogged\|admin\|client\|creator\|owner)\.(groups\|organizations)\b` | 1 (expected: org membership SQL post-revert) |
| F | `\b(dbGroup\|Group)\.subject_override\b` | 0 |
| G | `\b(dbBaseGroup\|BaseGroup)\.(dictionary_default\|perspective_default)\b` | 0 |
| H | `filter.*subject_override\s*=\s*True` | 2 (initializedb.py legacy seed = Bucket C; merge.py:149 = B' for 11.8) |
| I | `\b(user\|userlogged\|admin\|client)\s+in\s+(group\|override_group\|perm_group)\.users\b` | 0 |

**Total NEW A1 sites lurking after the second pass: ZERO.**

## Runtime cross-check via poison_log

Independent from the static grep, the existing 9.5 instrumentation (poison_log) was re-enabled briefly on the exp stack:
- `[keto] log_legacy_table_access = true` set in `/tmp/lingvodoc-exp/development.ini`
- pserve restarted; HOOK installed for SQL-execution + class-`__init__` events on the 4 legacy tables (basegroup, "group", user_to_group_association, organization_to_group_association)
- 4 representative test classes run end-to-end with `KETO_ENABLED=true`: test_organization_admins (10/10 PASS), test_parser_bash1 (8/8 PASS), test_view_lexical_roles (matches shadow baseline), test_dashboard_dictionaries (2/2 PASS)
- 38 distinct `[keto-9.5-poison]` capture frames, 19 unique callsite locations

All 19 unique callsites classified:

| Callsite | Classification | Notes |
|---|---|---|
| `permissions.py:798` `grant_default_permissions` | EXPECTED B' | BaseGroup lookup to resolve (subject, action) → basegroup row before grant_dispatch. 11.8 BASEGROUP_NAMES_REVERSE eliminates the lookup. |
| `gql_dictionary.py:987, 995, 1013, 1018` `mutate` | EXPECTED B' (chain) | Dictionary creation: triggers `create_dbdictionary` → `grant_default_permissions` chain. Same root cause as #1. |
| `gql_holders.py:100, 132, 555` `wrapper` | EXPECTED dispatch chain | `acl_check_if`/`acl_check` decorator wrappers; routes through `acl.check_dispatch`. Under DEFAULT mode the SQL-backed direct backend would fire; under KETO mode any incidental BaseGroup row read for ID resolution. |
| `gql_organization.py:146, 149, 165` `mutate` | EXPECTED B' (chain) | Organization create → `grant_default_permissions` over ORGANIZATION_DEFAULTS. Same root cause as #1. |
| `query.py:2283` `resolve_dictionaries` | EXPECTED dispatch chain | The `rel_to_base = {(b.subject, b.action): b for b in DBSession.query(dbBaseGroup).all()}` map already documented as B' in `bypass_audit.md`. Used AFTER `list_permissions_of_user_dispatch`. |
| `query.py:4166` `resolve_all_basegroups` | EXPECTED B' | GraphQL field returning the list of all BaseGroups; FE permission UI consumes it. 11.8 + 12 cleanup. |
| `query.py:9503` `acl_check` | EXPECTED dispatch chain | The `Context.acl_check` GraphQL helper; routes through `acl.check_dispatch`. |
| `utils/creation.py:202, 252, 800, 822` `create_perspective`/`create_dbdictionary`/`create_gists_with_atoms` | EXPECTED B' (chain) | Same as #1: each creation routine internally calls `grant_default_permissions`. |
| `views/v2/views.py:1257` `graphql` | EXPECTED routing | Entry point for GraphQL requests; downstream chain hits dispatch. |

**Zero NEW A1 sites surfaced by the runtime cross-check.** All 38 captures are sourced from the dispatch-chain BaseGroup row lookups (B' for 11.8 cleanup) or from chain-internal helper functions; none represent a hand-rolled SQL CHECK or hand-rolled ORM-backref permission test outside of the planned 11.8 scope.

## Triangulation

Static grep (9 patterns) + runtime poison_log (38 captures across 19 distinct callsites) + cutover-rehearsal-driven test failures (which we systematically refactored as they surfaced) — three independent methodologies converging on the same conclusion:

> All A1 dispatch-bypass sites have been identified and refactored. The remaining legacy-model uses are all in the planned-cleanup buckets:
> - **Bucket B'** for Chunk 11.8 (BaseGroup-by-name lookups in dictionary REST role-mgmt POST handlers, AddUserToBasegroup mutation, edit_role helper, organization REST per-basegroup iteration, userrequests state_group/approve_group lookups, query.py basegroup enumeration maps)
> - **Bucket C** for Chunk 12 (sync.py NIE'd, initializedb legacy seed removal, legacy `acl.check()` / `groupfinder()` / model `__acl__` getter / Acl factory cleanup)
> - **Excluded scripts** (migrate_to_keto, restore_entities_fields, keto_verify procedures, poison_log, analyze_legacy_access_log)

## On the rename gambit

Per the user's question whether we should also implement the rename gambit (rename `BaseGroup` → `BaseGroup_KETO_DEPRECATED` + alias re-export with logger.warning) as additional belt-and-suspenders:

- The corrected static + runtime methodology above gives 3 independent confirmations that the audit is complete. The rename gambit would be a 4th independent methodology.
- Time-cost: ~30-60 min to set up + revert (rename in models.py, add re-export proxy with `__getattr__` warning, restart pserve, exercise, revert).
- Information-value: would confirm the static + runtime conclusion. Wouldn't add new findings unless one of those 38 callsites was somehow missing from BOTH the static inventory AND the runtime trace, which is quite unlikely.

**Conclusion**: the rename gambit is documented as a future option (recipe below) but not executed in this iteration since the static + runtime cross-check is sufficient. If a fourth A1 site does surface in the next cutover rehearsal despite the current audit, the rename gambit becomes the natural next step.

### Rename gambit recipe (future option)

```python
# In lingvodoc/models.py — temporary instrumentation:
class _BaseGroup_KETO_DEPRECATED(Base):
    # ... original BaseGroup body ...
    pass

import logging as _audit_log
_audit_logger = _audit_log.getLogger('keto-rename-gambit')

class _LegacyProxy:
    def __init__(self, real_cls, name):
        self._real_cls = real_cls
        self._name = name
    def __getattr__(self, attr):
        import traceback
        _audit_logger.warning(
            "[rename-gambit] %s.%s accessed from:\n%s",
            self._name, attr, ''.join(traceback.format_stack()[-6:-1]))
        return getattr(self._real_cls, attr)

BaseGroup = _LegacyProxy(_BaseGroup_KETO_DEPRECATED, 'BaseGroup')
# Same for Group, user_to_group_association, organization_to_group_association.

# Restart pserve. Run the iterative test suite + log pyramid.log for
# `[rename-gambit]` lines. Distinct callsites = the COMPLETE inventory of
# legacy-model use. Cross-check against the AST inventory + the bypass
# patterns; any mismatch is a missed site.
```

Caveats:
- The proxy pattern works for class attribute access but not for `isinstance` checks or constructor calls — would need separate handling for those.
- SQLAlchemy declarative class processing happens at module import; the proxy must be installed AFTER the original class is fully bound to relationship/backref machinery.
- Restoring after the experiment requires a clean revert (no committed instrumentation).

## Final A1-site inventory (chronological order)

| # | File | Site | Resolution | Commit |
|---|---|---|---|---|
| 1 | `schema/gql_entity.py:320-347` | CreateEntity hand-rolled SQL EXISTS | Refactor to `acl.check_dispatch_for_user` | lingvodoc `5ad35e1b` |
| 2 | `schema/gql_organization.py:67-77` (resolve_members) + 239+253 (membership gates) | `dborganization.users` SQL backref | Architectural revert: org membership SQL-only | lingvodoc `bfcf4d7e` (revert d98bd1f8) + `d538e65e` (collapse to SQL-only) |
| 3 | `schema/query.py:1895-1937` (`permissions_lists`) | 3 parallel SQL queries on dbGroup × dbBaseGroup × dbGroup.users | Pre-fetch via `list_permissions_of_user_dispatch` + per-(ns,action) ID sets | lingvodoc `4e53f06e` |
| 4 | `schema/query.py:3743-3746` | Wildcard-grant check via `dbGroup.users` join | `acl.check_dispatch_for_user(..., None)` | lingvodoc `4e53f06e` |
| 5 | `schema/query.py:3842-3847` | SQL-correlated subquery on user_to_group_association joined to dbPerspective | Option B `tuple_().in_(allowed_set)` | lingvodoc `4e53f06e` |
| 6 | `schema/gql_dictionaryperspective.py:992-1024` (`is_hidden_for_client`) | 3-OR hand-rolled SQL EXISTS (wildcard + specific persp + parent dict for dictionary_default) | `list_permissions_of_user_dispatch` + DICTIONARY_DEFAULTS / PERSPECTIVE_DEFAULTS check | lingvodoc `4e53f06e` |
| 7 | `views/v2/dictionary.py:1318-1327` (`view_published_dictionaries`) | JOIN onto Group × Group.users | Option B `tuple_().in_(allowed_set)` | lingvodoc `4e53f06e` |
| 8 | `views/v2/dictionary.py:1231-1244` (LOOK AT ME author-filter) | `for group in user.groups:` ORM walk | `list_permissions_of_user_dispatch` + DICTIONARY_DEFAULTS / PERSPECTIVE_DEFAULTS | lingvodoc `5cd2e461` |
| 9 | `views/v2/userrequests.py:383-389` (grant#approve admin lookup) | `Group.subject_override == True` + `group.users` | `list_permissions_on_object_dispatch('grant', '__all__')` filtered by 'approve' | lingvodoc `5cd2e461` |
| 10 | `views/v2/userrequests.py:556-562` (organization#approve admin lookup) | Same shape as #9 | Same approach | lingvodoc `5cd2e461` |
| 11 | `views/v2/dictionary.py:887/928/995/1041` + 896/937/1004/1050 (4 role-mgmt permission gates) | 3-branch hand-rolled (specific + org-derived + wildcard) | Single `acl.check_dispatch_for_user` per gate (org-derived dropped, vacuous) | lingvodoc `142dcb44` |

11 A1 sites total, in 3 files (after consolidation): `schema/query.py`, `schema/gql_entity.py`, `schema/gql_organization.py`, `schema/gql_dictionaryperspective.py`, `views/v2/dictionary.py`, `views/v2/userrequests.py`. All resolved.

## Recommended pre-cutover gate (going forward)

Before any subsequent cutover rehearsal:

1. Run the 9-pattern static grep recipe above — verify 0 new hits in non-excluded code.
2. Re-enable `[keto] log_legacy_table_access = true` for a brief poison_log capture window during a subset of representative test classes; verify all captured callsites are in the planned-cleanup buckets (B'/Bucket C/excluded helpers).
3. Cross-check the AST-based import inventory against the runtime-captured callsites for any AST-known imports that produced no runtime captures (suggests cold-path uses) or runtime captures from files NOT in the AST inventory (suggests dynamic imports — should be impossible but worth confirming).
4. (If still in doubt:) implement the rename-gambit recipe above as an extra-paranoid 4th methodology.

This recipe is the corrected pre-cutover audit, replacing the original 7.9-catalog-only approach that proved insufficient.
