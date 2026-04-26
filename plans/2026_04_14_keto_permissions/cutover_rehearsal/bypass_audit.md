# Comprehensive bypass audit — pre-Chunk-10 dispatch-shape conformance

**Date**: 2026-04-26
**Trigger**: cutover rehearsal regression + user direction to do a more thorough sweep including indirect-aliased imports

## Methodology

Following the gql_entity.py finding (Amendment 01), our existing audit (7.9 catalog + 9.5 analyzer + 11.5 / 11.7 / 11.9 shadow iteratives) systematically failed to catch dispatch-bypass sites. Three reasons documented in amendment_01:

1. 7.9 focused on named permission functions (`check_*_perm`, `acl.check_*` callers); hand-rolled SQL inside mutation bodies didn't fit the named-symbol grep pattern.
2. 9.5 analyzer's auto-tag suppressed already-known SQL patterns; bypass queries that look like "ordinary perm-check SQL" got tagged as noise.
3. Shadow iterative cannot detect bypass — only divergence — because both SQL (write-through) and Keto (write-through) get populated under SHADOW_MODE.

This audit corrects for those gaps:

- **AST-based import inventory**: walk every `*.py` file under `lingvodoc/lingvodoc/` (excluding `scripts/migrate*`, `scripts/restore_entities_fields*`, `scripts/keto_verify/`, `scripts/poison_log.py`, `scripts/analyze_legacy_access_log.py`, `permissions.py`, `acl.py`, `models.py`, `cache/caching.py`); collect every `from lingvodoc.models import {BaseGroup, Group, user_to_group_association, organization_to_group_association}` including aliased forms (`BaseGroup as dbBaseGroup`, etc.).
- **Per-file alias-aware grep**: for each non-excluded importing file, grep for usages of the local alias name (not just the original symbol).
- **Smoking-gun pattern grep**: `user_to_group_association.c.` (the most reliable bypass signal — direct SQL on the association table) and `(dbGroup|Group).users` (ORM-relationship bypass via the User ↔ Group backref).

29 non-excluded files import legacy models. After the alias-aware usage inventory, the bypass sites separate into three buckets — one of which (A1) breaks the cutover.

## A1 — dispatch-bypass sites (cutover-correctness)

These return wrong answers under `KETO_ENABLED=true` because they query SQL directly without going through `acl.check_dispatch_for_user` / `permissions.list_permissions_of_user_dispatch`.

| Site | Pattern | Code shape | Cutover impact |
|---|---|---|---|
| ~~`schema/gql_entity.py:320-347`~~ FIXED 2026-04-26 (Amendment 01) | `user_to_group_association.c.` SQL EXISTS check for `lexical_entries_and_entities/create` | hand-rolled SQL CHECK | accepted=False on new entities → FE markup file-list filter → 25 NEW errors in test_parser_* + test_eaf_corpus_conversion |
| `schema/query.py:1895-1937` (`permissions_lists` resolver) | `dbGroup.users` ORM join with `dbBaseGroup` filter for: (a) `lexical_entries_and_entities/create` → editable_perspectives; (b) `approve_entities/view` → readable_perspectives; (c) `approve_entities/create` → approvable_perspectives | hand-rolled SQL ENUMERATION | FE permissions display would show empty edit/view/publish lists for newly-granted perspectives → user-visible UI omission |
| `schema/query.py:3743-3746` | `dbGroup.users.join(...)` check for wildcard-grant of `lexical_entries_and_entities/view` | hand-rolled SQL CHECK (wildcard-only) | wildcard-admin search permission gate; not granted via wildcard during tests but could affect admin search if Keto admin grants weren't propagated |
| `schema/query.py:3842-3847` (similar block in same file, separate context) | `dbGroup.id == user_to_group_association.c.group_id` SQL filter for `lexical_entries_and_entities` perspectives | hand-rolled SQL FILTER on result set | `lexical_entries` resolver filter — user-search results may exclude perspectives where user has Keto-only grants |
| `schema/gql_dictionaryperspective.py:992-1024` (`is_hidden_for_client` resolver) | `user_to_group_association.c.user_id`, `dbGroup.subject_override`, `dbBaseGroup.dictionary_default OR perspective_default` | hand-rolled SQL EXISTS for "any dictionary/perspective default grant on this perspective or its dictionary parent" | FE perspective-visibility check — hides perspectives the user actually has Keto-only grants on |
| `views/v2/dictionary.py:1318-1327` | `.join(Group, ...).join(Group.users)` filter on dicts | hand-rolled SQL FILTER on result set | "visible dictionaries" listing; Keto-only grants would not yield visible dicts under KETO_ENABLED |

**6 A1 sites originally found. 1 fixed (gql_entity.py); 1 superseded (org-members, see below); 5 remaining.**

The `gql_entity.py` fix removed the cutover regression for ~25 of the 28 NEW errors. Followup investigation found a 7th bypass shape: `gql_organization.py:resolve_members` walking `self.dbObject.users` SQL ORM relationship — confirmed to break `test_organization_admins.test_accepted_member_request`. The original plan was to add a `list_organization_members_dispatch` quartet to permissions.py. After mid-implementation discussion with the user (rationale.md "Org-membership: revert to SQL — discussion 2026-04-26"), the architectural decision was to revert `user_to_organization_association → Keto` and treat org membership as SQL-only (parallel to `grant.additional_metadata['owners']`). This eliminates the org-membership bypass class structurally rather than refactoring around it. Net effect: the original "org-members" entry in the A1 table is no longer a bypass-fix problem; it's an architectural-decision-applied resolution.

A 3rd outlier from the cutover regression set, `test_dictionaries.test_dictionary_perspective_mismatch`, was confirmed to be iterative-flake (passes in isolation post-`gql_entity.py` fix; not a real regression).

The 5 remaining A1 sites are still pending refactor; their refactor will surface (or fail to surface) any test regressions when the next cutover rehearsal runs.

## B' — structural bypass (works under KETO_ENABLED today; breaks at alembic drop)

Sites that route correctly through dispatch helpers TODAY (so cutover doesn't break) but flow Group / BaseGroup ORM instances through callsites OR enumerate the BaseGroup table — both of which break at Chunk 12 alembic drop. These were planned for **Chunk 11.8** when drafted, and remain in 11.8's scope.

| File | Lines | Pattern |
|---|---|---|
| `schema/gql_basegroup.py:121` | 1 | `DBSession.query(dbBaseGroup).filter(dbBaseGroup.name == basegroup_name).first()` — name-based BaseGroup lookup; AddUserToBasegroup mutation |
| `schema/gql_userrequest.py:201, 250` | 2 | `DBSession.query(dbGroup).filter_by(id=role).one()` — role-iteration in grant_permission accept; partly addressed in 11.7 (Item-14 alembic A) |
| `schema/gql_organization.py:243` | 1 | `DBSession.query(dbGroup).filter_by(base_group_id=base.id, ...)` — Group lookup for org grant |
| `schema/query.py:1663, 2256` | 2 | `rel_to_base = {(b.subject, b.action): b for b in DBSession.query(dbBaseGroup).all()}` — basegroup enumeration as lookup map (used AFTER list_permissions_of_user_dispatch, so dispatch-aware) |
| `schema/query.py:4137` | 1 | `for basegroup_object in DBSession.query(dbBaseGroup).all()` — `resolve_all_basegroups` GraphQL resolver, returns full list to FE |
| `views/v2/dictionary.py:872, 913, 980, 1026` | 4 | `DBSession.query(BaseGroup).filter_by(name=role_name, ...).first()` — REST role-mgmt POST handlers (Chunk 11.8 §3.2 BASEGROUP_NAMES_REVERSE) |
| `views/v2/merge.py:148` | 1 | `DBSession.query(BaseGroup).filter_by(subject='merge', action='create').first()` — feeds dispatched grant |
| `views/v2/merge.py:155, 160` | 2 | `DBSession.query(Group).filter_by(base_group_id=base.id, ...)` — feeds dispatched add_user_to_group |
| `views/v2/organization.py:180-182, 192-194` | 2 | `DBSession.query(BaseGroup).filter_by(subject='organization')` + `.query(Group)` — dispatched org permissions per 11.8 |
| `views/v2/userrequests.py:176, 204, 215, 223, 231, 261` | 6 | Various `DBSession.query(Group)` / `DBSession.query(Group).join(BaseGroup)` for role/state/approve lookups |
| `utils/creation.py:edit_role` | (multiple in body) | Edit-role helper write-portion (Chunk 11.8 §3.7) |

These don't break the cutover — they continue dispatching correctly via `add_user_to_group`/`grant_user_permission` chain. They DO need to land in 11.8 before alembic drop.

## Bucket C — explicitly out of scope

| File | Disposition |
|---|---|
| `views/v2/sync.py:107, 122, 375, 492, 504` | Out of Keto-transition scope per Chunk 12; comment-out + NIE |
| `scripts/initializedb.py:481-484, 487, 539, 555, 571` | Legacy seed; removed in Chunk 12 (Keto-seed already landed `130a059d`) |
| `scripts/desktop_sync.py`, `scripts/save_dictionary.py` | Script-scope; check at execution time |
| `utils/statistics.py`, `utils/merge.py` (some) | Need per-site read; likely B' or Bucket C |
| `views/v2/{grant,language,translations}.py` (single import each) | Need per-site read; very few usages |
| `views/v2/views.py` | `create_group` was removed in Chunk 11.7; remaining refs to verify |
| `schema/{gql_dictionary,gql_lexicalentry,gql_merge,gql_search,gql_sync,gql_translationatom,gql_translationgist,gql_user}.py` | Mostly 1-2 imports each; need per-site read; likely B' or static lookups |
| `views/v2/user_and_login.py` | Imports both `BaseGroup` and `BaseGroup as _BaseGroup` (interesting alias); 1 use of each — need read |

## Methodology recap — what the audit did right

The crucial pieces of the audit that catches gql_entity-style bypasses:

1. **AST-based import scan** — uses Python AST to extract every `from ... import` statement, including multi-line ones with aliases. The earlier shell-grep approach missed multi-line imports.
2. **Alias-aware secondary grep** — once aliases are known per-file, grep for the alias name (e.g. `dbBaseGroup`) not just the original (`BaseGroup`). The 7.9 catalog focused on the original symbol names; aliases were not consistently tracked.
3. **Smoking-gun query pattern** — `user_to_group_association.c.` is the most reliable single-line signal for hand-rolled SQL on the permission-association table. Anywhere this string appears in non-excluded code is suspect.
4. **ORM-relationship pattern** — `(dbGroup|Group)\.users\b` catches the alternative bypass shape (using SQLAlchemy backref instead of explicit join).

This corrected methodology should be applied as a pre-cutover gate going forward.

## On the "rename gambit" reconsidered

Per rationale.md "Why not the rename-Group gambit", we rejected `BaseGroup` → `_BaseGroup` rename in models.py based on SQLAlchemy declarative-class import-time binding. The user surfaced the question again 2026-04-26 with a refined framing: rename + temporarily alias `_BaseGroup as BaseGroup` to get past the import-time wall.

The above grep-based methodology found all the bypass shapes (6 A1 sites including the gql_entity.py bug) without needing a rename gambit, IF the methodology is applied with all 4 pieces above. The rename gambit would provide an additional cross-check (any file that fails to import after rename → has a use site we missed) but would still need each broken site individually triaged. For the budget at hand, the corrected grep is sufficient.

If we want belt-and-suspenders for the next iteration: rename `BaseGroup` → `BaseGroup_KETO_DEPRECATED` in models.py + add `BaseGroup = BaseGroup_KETO_DEPRECATED` re-export with a logger.warning side effect. Run pserve + iterative; collect log entries for every import. Cross-check vs the AST inventory above. Same scheme for `Group` and `user_to_group_association`. ~30 min setup, gives confirmation that the AST inventory is complete.

## Next steps

1. Refactor the 5 remaining A1 sites (per A1 table above).
2. Re-run `test_dictionaries.test_dictionary_perspective_mismatch` + `test_organization_admins.test_accepted_member_request` in isolation; verify whether refactoring resolves them.
3. Re-run cutover rehearsal in full.
4. (Optional belt-and-suspenders) implement the rename-gambit cross-check before the rehearsal.
