# Chunk 11.7 — Cutover-correctness refactor

Site-by-site work plan for the chunk that closes the cutover-correctness
gap: every read or write that today bypasses the
`check_dispatch` / `grant_dispatch` / enumeration-dispatch family
(walks `BaseGroup × Group × user_to_group_association` directly, or
constructs a `Group` ORM row out-of-band) must either route through
the dispatch family or be explicitly out-of-scope per Chunk 12 (bucket C).

Triggered by the discussion 2026-04-25 in which the user enumerated 14
items previously called "out of Chunk 11.5 scope" and pushed for a
stronger pre-cutover bar than the original "Chunk 12 will fix the
callsites". Full discussion + categorization in
[rationale.md "Chunks 11.7 + 11.8 — pre-Chunk-12 dispatch-shape
conformance"](../rationale.md#chunks-117--118--pre-chunk-12-dispatch-shape-conformance).

## Scope criterion (what makes a site bucket A1)

A site lands in 11.7 if it would produce **divergent answers** between
`KETO_ENABLED=false` (today) and `KETO_ENABLED=true` (post-Chunk-10).
Two shapes:

1. **Bypassing CHECK** — direct SQL query against
   `user_to_group_association` (and/or `BaseGroup × Group` joins) that
   resolves a permission decision without going through any
   `acl.check_*` / `permissions.list_*` helper. Once Keto is the truth,
   such checks read stale/wrong from the soon-to-be-dropped SQL tables.
2. **Bypassing WRITE** — grant / revoke write that lands in SQL only,
   never reaching Keto. Once `KETO_ENABLED=true` the read path goes to
   Keto and finds nothing.

Sites that route through `add_user_to_group(user, group)` /
`grant_user_permission(user, basegroup, ...)` etc. are dispatched
correctly today (the alias chain ends at `grant_dispatch`) — they live
in **bucket B'** and go to Chunk 11.8, NOT here.

## Site list

Verified 2026-04-25 against `/tmp/lingvodoc-exp/` working copy.

### Direct-SQL CHECK sites (5)

| File:line | Permission checked | Replacement |
|---|---|---|
| `lingvodoc/utils/corpus_converter.py:279,292` (`check_perspective_perm`, `check_dictionary_perm`) | `lexical_entries_and_entities/create` on perspective; `perspective/create` on dictionary | `acl.check_dispatch_for_user(user, action, namespace, subject_id)` — caller already has `user_id`, so we resolve the User instance once and pass it. |
| `lingvodoc/scripts/dictionary_dialeqt_converter.py:602,616` | same two predicates | same — duplicate copy of the function above. |
| `lingvodoc/scripts/convert_five_tiers.py:316,329` | same two predicates | same — third duplicate. |
| `lingvodoc/views/v2/lexical_entry.py:637-639` | `lexical_entries_and_entities/create` on perspective (during a lexical entry move) | `acl.check_dispatch_for_user(...)` — call sits inside a `for moved_entry in ...:` loop; cache the (user, perspective_id) decision per-iteration so we don't re-check the same perspective for every entry. |
| `lingvodoc/views/v2/search.py:49-52, 100-104, 127-130, 133` (inside `basic_search`) | `lexical_entries_and_entities/view` and `create` filters across the search-result candidate set | **Decided 2026-04-25: Option B (SQL `tuple_().in_(allowed_set)`)**. The line-49 wildcard check refactors to `check_dispatch_for_user(user, 'view', 'lexical_entries_and_entities', None)` (subject_override=True case implicit). The line-100-104 / 127-130 / 133 Group×BaseGroup JOINs replace with: pre-fetch `allowed_view = {decode(k) for k in list_permissions_of_user_dispatch(user.id).get('lexical_entries_and_entities', {}).keys()}` (set of `(cid, oid)` tuples for perspectives where user has 'view'); apply via `tuple_(LexicalEntry.parent_client_id, LexicalEntry.parent_object_id).in_(allowed_view)` (pattern already in `advanced_search` line 238 — same file). For `can_add_tags=True`: also pre-fetch `allowed_create`; intersect; same IN-filter. Drop the Group/BaseGroup JOINs entirely. Performance: 1 extra Keto call (~10-50ms) per request; SQL plan similar-or-faster than current. See rationale.md Open Item 3 resolution for full reasoning. |
| `lingvodoc/utils/merge.py:435-456` (`check_user_merge_permissions_direct`) | `lexical_entries_and_entities/create` and `delete` for the user, joined with `user_to_group_association` | Replace with two `check_dispatch_for_user(user, action, 'lexical_entries_and_entities', subject_id)` calls. The function name's `_direct` suffix is misleading — it's a check that just happened to be called `_direct` in legacy code; rename when refactoring to avoid future confusion with the dispatch `_direct` backend. Suggested rename: `check_user_merge_permissions`. |
| `lingvodoc/utils/creation.py:edit_role:922-941` (inline permission gate) | walks `group.users`, `org.groups`, `override_group.users` directly | Replace with `check_dispatch_for_user(userlogged, action, namespace, (dict_or_persp.client_id, dict_or_persp.object_id))`. The `userlogged.id == 1` admin shortcut stays as-is (it's a User-side check, not a permission check). The override-fallback is automatically handled by `check_dispatch_for_user` since it resolves through `acl.check_*` family which already considers wildcards. |

### SQL-only WRITE sites (2)

| File:line | What it writes | Replacement |
|---|---|---|
| `lingvodoc/views/v2/views.py:971-994` (`create_group` REST endpoint, route `/group` POST) | constructs `Group(id=req['id'], base_group_id=..., subject_client_id=..., subject_object_id=...)` directly + adds users via `add_user_to_group` | **Resolved 2026-04-25 via local-evidence sweep: delete the endpoint** (Bucket C-style). Comprehensive grep across FE (`lingvodoc-react/src`) + backend (`lingvodoc/lingvodoc/`) + tests (`lingvodoc-tests/`) found ZERO callers. Local pyramid.log doesn't track URL-level access (application/SQL log only), so a production-side audit should still confirm zero `/group` POST hits over a 30-day window before deletion is fully confident; if any hit, switch to refactor-instead-of-delete (refactor shape: drop the `Group(id=req['id'], ...)` construction; the `add_user_to_group(curr_user, group)` calls already dispatch through `grant_dispatch`, so the endpoint reduces to: validate inputs → resolve users → for each user, `grant_dispatch(user, basegroup, subject_id=...)`. The `req['id']` field becomes ignored / deprecated). |
| `lingvodoc/views/v2/userrequests.py + schema/gql_userrequest.py` — `additional_metadata['roles']` data shape | stores `Group.id` ints; once Group table is gone, the lookup fails | Two-alembic data migration (see "Item-14 alembic migrations" section below). |

### Item-14 alembic migrations (2 of them)

The user-request transitive grant pattern stores grant-administered roles
in `grant.additional_metadata['roles']` as a list of `Group.id` ints.
Post-Chunk-12 the Group table is gone; the stored ids become meaningless.

**Migration sequencing** (decided 2026-04-25 — picked the safer 2-alembic
path over the 1-alembic + on-read-derive alternative; rationale.md
"Two alembic migrations vs one + derived-on-read" has the comparison):

1. **Alembic A (Chunk 11.7 — pre-cutover)**: copy `roles` → `role_tuples`. **Two-pass design** (resolved 2026-04-25, Open Item 5):

   **Pass 1 (pre-flight scan; non-mutating)**:
   - Iterate every `Grant` row with `additional_metadata['roles']` non-empty.
   - For each `role_id` in `roles`: check whether `Group.id == role_id` exists in the `group` table.
   - Collect orphan map `{grant_id: [orphan_role_ids]}` of role_ids that don't resolve to a Group.
   - Don't modify any data.

   **Decision gate**:
   - If total orphans == 0 → proceed to Pass 2 within the same migration call.
   - If total orphans > 0 → **abort migration with full orphan map logged**. Operator triages: either deletes orphan entries from `additional_metadata['roles']` manually OR investigates the data-quality issue that produced them. Re-run migration after triage.
   - Why abort-on-orphans rather than skip-and-log: orphan Group.id references are not normal — they suggest data drift / referential issue. Auto-skipping silently could mask a real problem; aborting + surfacing it gives the operator the choice.

   **Pass 2 (mutation; only runs if Pass 1 clean)**:
   - For each `Grant` row with `additional_metadata['roles']` non-empty:
     - For each `role_id` in `roles`:
       - SELECT (basegroup.subject, basegroup.action, group.subject_client_id, group.subject_object_id, group.subject_override) for `Group.id == role_id` JOIN `BaseGroup`.
       - Build `(namespace, action, encoded_object)` triple via the same shape used by `keto_client.encode_object`.
       - Append to `role_tuples`.
     - Set `additional_metadata['role_tuples'] = role_tuples` (preserve the original `roles` field unchanged for rollback).
     - `flag_modified(grant, 'additional_metadata')`.
   - Idempotent: re-running the migration after a Pass-1-clean state recomputes `role_tuples` deterministically from the (still present) `roles`. Skip Grants that already have `role_tuples` matching what would be derived (cheap equality check).
   - Verification: post-migration, count grants with `role_tuples` non-empty == count of grants with `roles` non-empty; per-grant len(role_tuples) >= len(roles) (>= because each Group.id maps to exactly one tuple, but duplicate Group.ids would dedupe at the tuple level — so >=, not ==, is the looser correct check).

2. **Handler refactor** lands in the same chunk (11.7), AFTER Alembic A:
   - `views/v2/userrequests.py:151-152` and `schema/gql_userrequest.py:180-181` change from `for role in additional_metadata['roles']: group = DBSession.query(Group).filter_by(id=role).one(); add_user_to_group(user, group)` to `for ns, action, encoded_obj in additional_metadata['role_tuples']: grant_dispatch(user, basegroup_lookup(ns, action), subject_id=decode_object(encoded_obj))`. Where `basegroup_lookup` is a one-time per-process cache or a direct BASEGROUP_NAMES-style constant lookup. (Final shape decided at execution time — the BaseGroup table is still present at 11.7 time, so DBSession.query(BaseGroup).filter_by(subject=ns, action=action) is acceptable; in 11.8 it'll be replaced by a constant-table lookup ahead of Chunk 12.)
   - The `add_dict_to_grant` branch updates `additional_metadata['roles']` AND `role_tuples` in lockstep — both are appended to during the dual-write window. Same shape as the current dual-write of SQL + Keto.

3. **Alembic B (Chunk 11.8 — post-cutover, pre-drop)**: drop the `roles` field.
   - Iterate Grants; for each with `additional_metadata['roles']` set, delete the key (`del additional_metadata['roles']`); `flag_modified`.
   - Drops the dual-write in handlers from step 2.
   - Verification: post-migration, no Grant has `roles` in `additional_metadata`.

Why two alembic migrations + one release between them: data-at-rest must
match the running code's expectations. Between Chunk 10 cutover and
Chunk 11.8 drop, the `roles` field is present-but-unused — that's the
rollback safety net. If we have to revert the cutover for any reason,
the legacy code paths still find `roles` populated.

### Out of scope of 11.7

These end up in 11.8 (B') — they currently dispatch correctly via the
alias chain and only break at alembic drop:

- `lingvodoc/utils/creation.py:edit_role` (write portion: BaseGroup-by-id lookup, Group instance flowing into `add_user_to_group`, organization-side `org in group.organizations` mutation)
- `lingvodoc/views/v2/dictionary.py:872, 913, 980, 1026` — REST `edit_dictionary_roles` / `edit_perspective_roles` BaseGroup-by-name lookups
- `lingvodoc/schema/gql_basegroup.py:121` — `AddUserToBasegroup` BaseGroup-by-name lookup
- `lingvodoc/views/v2/organization.py:180-184, 194-199` — BaseGroup enumeration for per-org-basegroup Group iteration
- `lingvodoc/views/v2/merge.py:148, 427, 430` — minor BaseGroup lookups for `(merge, create)` and `(approve_entities, create/delete)` (plan §3.6 originals)
- `lingvodoc/views/v2/userrequests.py:181, 192, 200, 208` — `state_group` / `approve_group` Group lookups
- `lingvodoc/views/v2/sync.py` (4 sites) — desktop-sync export/import — actually **bucket C** per user 2026-04-25 decision; "out of scope of Keto transition; if revived, treated as separate feature"
- `lingvodoc/scripts/initializedb.py` — already covered by Chunk 12 plan-side

These 11.8 + C items are NOT pre-cutover blockers because their writes
either dispatch through `add_user_to_group` / `grant_user_permission`
(which dispatch correctly), or they're in scope-excluded code (sync.py).

## Refactor approach by site shape

### "Bypassed CHECK → check_dispatch_for_user" template

```python
# Before
create_base_group = DBSession.query(BaseGroup).filter_by(
    subject='lexical_entries_and_entities', action='create').first()
user_can_create = DBSession.query(user_to_group_association, Group).filter(and_(
    user_to_group_association.c.user_id == user_id,
    user_to_group_association.c.group_id == Group.id,
    Group.base_group_id == create_base_group.id,
    Group.subject_client_id == perspective_client_id,
    Group.subject_object_id == perspective_object_id)).limit(1).count() > 0

# After
from lingvodoc.acl import check_dispatch_for_user
user = DBSession.query(User).filter_by(id=user_id).first()
user_can_create = check_dispatch_for_user(
    user, 'create', 'lexical_entries_and_entities',
    (perspective_client_id, perspective_object_id))
```

`check_dispatch_for_user` already handles `KETO_ENABLED` /
`SHADOW_MODE` flag routing; already considers wildcard
(`subject_override`) grants; already User-shaped (no
client_id-resolution needed). Imports stay clean — no `BaseGroup` /
`Group` / `user_to_group_association` after refactor.

### "Search basic_search filter" — Option B chosen (SQL `tuple_().in_()`)

Pseudocode (Option B, the chosen approach):

```python
# Before (simplified — current basic_search lines 100-104)
results_cursor = (results_cursor
    .join(Group, and_(DictionaryPerspective.client_id == Group.subject_client_id,
                       DictionaryPerspective.object_id == Group.subject_object_id))
    .join(BaseGroup)
    .join(User, Group.users)
    .join(Client)
    .filter(Client.id == request.authenticated_userid,
            Entity.content.like('%' + searchstring + '%'),
            Entity.marked_for_deletion == False))
# Then later (line 133): .filter(BaseGroup.subject=='lexical_entries_and_entities', BaseGroup.action=='view')

# After (Option B — pre-fetch allowed-set + SQL tuple IN)
from lingvodoc.permissions import list_permissions_of_user_dispatch
from sqlalchemy import tuple_

# Pre-fetch user's allowed perspectives for view (or view∩create for can_add_tags)
def _decode_compound(s):
    cid, oid = s.split('_', 1)
    return int(cid), int(oid)

ns_perms = list_permissions_of_user_dispatch(user.id).get('lexical_entries_and_entities', {})
allowed_view = {_decode_compound(k) for k, actions in ns_perms.items() if 'view' in actions and '_' in k}
if can_add_tags:
    allowed_create = {_decode_compound(k) for k, actions in ns_perms.items() if 'create' in actions and '_' in k}
    allowed_set = allowed_view & allowed_create
else:
    allowed_set = allowed_view

# Drop the Group/BaseGroup/User/Client JOINs entirely; replace with tuple IN filter
results_cursor = (results_cursor
    .filter(Entity.content.like('%' + searchstring + '%'),
            Entity.marked_for_deletion == False,
            tuple_(DictionaryPerspective.client_id,
                    DictionaryPerspective.object_id).in_(allowed_set)))
```

Wildcard-admin path (existing `if group:` branch, line 49-52 → 57-64):
the line-49 group lookup becomes `if check_dispatch_for_user(user, 'view',
'lexical_entries_and_entities', None):` — i.e., does the user have the
subject_override ('__all__') wildcard view permission. If yes, no per-result
filter needed (admin sees all results). The published_cursor branch
(lines 107-115) is permission-independent (just filters by perspective
state) and stays as-is.

Performance: 1 extra `list_permissions_of_user_dispatch` call per search
request (~10-50ms typical). For typical users `allowed_set` is 10-100
perspectives; max few thousand for power users; well within PostgreSQL
`tuple_().in_()` capacity. SQL plan should be similar-or-faster than
the current Group/BaseGroup JOIN. `list_permissions_of_user_dispatch`
ALREADY exists from Chunk 11.5 — reuse it. No new helper needed.

## Discovery + verification

### Discovery (before refactor lands)

Cycle (bounded; stop when two consecutive iterations surface zero new sites):

1. **Grep sub-cycle** — `Grep` for `BaseGroup`, `user_to_group_association`,
   `dbBaseGroup`, `dbGroup` across `lingvodoc/`. Cross-check each hit
   against the site list above; any hit not enumerated is a candidate
   miss. Re-grep after each site refactor lands; sites should monotonically
   shrink toward the bucket-B' + bucket-C residual.
2. **Analyzer re-run** (lingvodoc/scripts/analyze_legacy_access_log.py
   over a fresh pserve+iterative cycle): any `[keto-9.5]` entry that
   isn't already auto-tagged or in the catalog is a runtime callsite
   that grep missed. Catalog is at `chunk_9_5/catalog.md`; refresh after
   site changes.
3. **No rename-Group gambit** (rejected per discussion 2026-04-25): the
   "rename Group → _Group_, see what imports break" cycle was considered;
   verdict is that SQLAlchemy declarative class processing at module
   import binds `Group` into relationship/backref machinery on the
   Organization, User, BaseGroup classes simultaneously. First import
   fails, no callsite info surfaces. Grep + analyzer + Procedure D
   together cover the ground. See rationale.md "Why not the rename-Group
   gambit" for the longer reasoning.

### Verification (after refactor lands)

Same staged ladder as Chunk 11.5, with one important change: the
**cutover rehearsal iterative becomes the canonical bar**, not just a
recommendation.

| Stage | What it covers | Pass criterion |
|---|---|---|
| Structural | New imports / call shapes compile, type-check, smoke-import | No ImportError, no AttributeError on first request |
| Smoke (~5 min, manual GraphQL) | Each refactored site exercised once via REST/GraphQL — search query, dictionary merge, lex-entry move, role edit, sign-up wildcard, etc. | Manual pass + tail pserve.log shows no `[keto-shadow]` or `[keto-9.5]` entries from refactored sites |
| Fast gates G+H+E+I-10k (~2 min) | Read-side dispatch invariants | All four 0 divergence |
| Procedure D (~25s, 4k samples) | Per-user list parity | 0 divergences (the canonical bar from Chunk 11.5.1) |
| Procedure C (~17 min, 100k samples) | Per-object list parity | 0 divergences |
| Shadow iterative (~2h) under SHADOW_MODE=true | End-to-end behavioral | 0 `[keto-shadow]` AND 0 `[keto-list-shadow]` entries; pass count within selenium flake of stable baseline |
| **Cutover rehearsal iterative (~2h)** under KETO_ENABLED=true | End-to-end Keto-only | Pass count within selenium flake of the shadow run; this is the actual Chunk 10 preview |

Both iteratives start from paired template-reset state per
`reference/parallel_stack_isolation.md`.

## Files this chunk modifies

### lingvodoc/

- `lingvodoc/utils/corpus_converter.py` — `check_perspective_perm`, `check_dictionary_perm` rewritten
- `lingvodoc/scripts/dictionary_dialeqt_converter.py` — same two functions rewritten
- `lingvodoc/scripts/convert_five_tiers.py` — same two functions rewritten
- `lingvodoc/views/v2/lexical_entry.py` — `lexical_entries_and_entities/create` check at line 637 rewritten
- `lingvodoc/views/v2/search.py` — `basic_search` filter rewritten (option a default)
- `lingvodoc/utils/merge.py` — `check_user_merge_permissions_direct` rewritten + renamed to `check_user_merge_permissions`
- `lingvodoc/utils/creation.py:edit_role` — inline permission gate (lines 922-941) rewritten
- `lingvodoc/views/v2/views.py` — `create_group` endpoint rewritten OR deleted (decided at execution)
- `lingvodoc/views/v2/userrequests.py` — handler refactor for `grant_permission` and `add_dict_to_grant` branches reading `role_tuples`
- `lingvodoc/schema/gql_userrequest.py` — same handler refactor for the GraphQL mirror
- `lingvodoc/alembic/versions/<new_id>_grant_role_tuples.py` — Alembic A: data migration adding `role_tuples`

### plans/

- `plans/2026_04_14_keto_permissions/chunk_11_7/` — this README + iter-* artifacts on completion
- `plans/2026_04_14_keto_permissions/plan.md` — status table flip to ✅ on acceptance
- `plans/2026_04_14_keto_permissions/acceptance.md` — verification record

## Sequencing

- **Prerequisite**: Chunks 11.5 + 11.5.1 ✅ (cutover-ready dispatch infrastructure in place)
- **Unblocks**: Chunk 10 cutover (now safely flippable for ALL read/write sites, not just the dispatched-via-aliases majority)
- **Followed by**: Chunk 11.8 (callsite-shape cleanup + Alembic B) — runs after Chunk 10 cutover stabilizes

## What this chunk does NOT do

- Does not flip `KETO_ENABLED=true` in any environment (that's Chunk 10).
- Does not refactor sites that currently dispatch via aliases — those go in 11.8.
- Does not touch `lingvodoc/scripts/sync.py` (bucket C — out of scope of Keto transition entirely).
- Does not delete `permissions.py` `_direct` / `_shadow` backends (Chunk 12).
- Does not drop the `roles` field on Grant (that's Alembic B in 11.8).
- Does not delete BaseGroup / Group / user_to_group_association from models.py (Chunk 12).
