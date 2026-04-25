# Chunk 11.8 — Callsite-shape cleanup (post-cutover, pre-alembic-drop)

Site-by-site work plan for the chunk that converts the remaining
"dispatch-via-aliases-with-Group-instance-inputs" sites into
keto-clean shape (`(namespace, action, subject_id)` inputs, no
Group/BaseGroup ORM instance flowing through callsite). Result:
Chunk 12 alembic drop becomes a surgical commit (delete
`_direct`/`_shadow` branches in `permissions.py` + drop tables +
delete model classes), not a code-wide refactor.

Triggered by the same 2026-04-25 discussion that produced Chunk 11.7.
Full categorization in
[rationale.md "Chunks 11.7 + 11.8 — pre-Chunk-12 dispatch-shape
conformance"](../rationale.md#chunks-117--118--pre-chunk-12-dispatch-shape-conformance).

## Scope criterion (what makes a site bucket B')

A site lands in 11.8 if it satisfies BOTH:

1. Currently dispatches correctly through `add_user_to_group` /
   `grant_user_permission` / `revoke_user_permission` /
   `add_user_to_organization` / `remove_user_from_organization` aliases
   (which collapse to `*_dispatch` per Chunk 11.5). At runtime, both
   SQL and Keto sides receive the write under SHADOW_MODE; under
   KETO_ENABLED only Keto.
2. **AND** flows a Group or BaseGroup ORM instance into the dispatch
   call, OR enumerates BaseGroup table by `filter_by(...)`. Such
   sites work fine while the SQL tables exist (the lookup succeeds,
   the dispatched primitive uses only the `.subject` / `.action`
   attributes from the BaseGroup), but FAIL at Chunk 12 alembic drop
   when the lookup itself returns nothing.

Sites that already dispatch with `(namespace, action, subject_id)`
inputs are already keto-clean and need no change here.

## Site list

Verified 2026-04-25 against `/tmp/lingvodoc-exp/`.

### BaseGroup-by-name lookups → BASEGROUP_NAMES reverse-table

| File:line | Lookup pattern | Replacement |
|---|---|---|
| `lingvodoc/views/v2/dictionary.py:872, 913, 980, 1026` | `BaseGroup.filter_by(name=role_name, ...).first()` inside `edit_dictionary_roles` / `edit_perspective_roles` POST handlers | Add a reverse `BASEGROUP_NAMES_REVERSE: dict[str, tuple[str, str]]` constant in `permissions.py` (inverse of existing `BASEGROUP_NAMES`). Replace lookup with `(namespace, action) = BASEGROUP_NAMES_REVERSE[role_name]`, then call `grant_dispatch` / `revoke_dispatch` with `(namespace, action, subject_id=...)`. |
| `lingvodoc/schema/gql_basegroup.py:121` (`AddUserToBasegroup`) | `dbBaseGroup.filter(dbBaseGroup.name == basegroup_name).first()` | Same — `(ns, action) = BASEGROUP_NAMES_REVERSE[basegroup_name]`, then `grant_dispatch(user, ns, action, subject_override=True)` (the wildcard-grant case; `permissions.grant_user_permission_wildcard` already does this internally — just bypass the now-unused `db_basegroup` argument shape). |

### BaseGroup-by-id lookups → namespace+action passed in

| File:line | Lookup pattern | Replacement |
|---|---|---|
| `lingvodoc/utils/creation.py:edit_role:904-915` | `BaseGroup.filter_by(id=role_id, dictionary_default=..., perspective_default=...)` then `Group.filter_by(base_group_id=base.id, ...)` | Refactor signature: `edit_role(dict_or_persp, user_id, namespace, action, client_id, organization=False, action_op="add")` (rename the function-arg `action` to `action_op` to disambiguate from the permission action). Drop the BaseGroup lookup; pass `namespace`, `action` to dispatch primitives directly. Drop the Group lookup (used only for the inline permission check, which is gone after 11.7). The remaining body becomes a single `grant_dispatch` / `revoke_dispatch` call. **Caller signature impact**: every `edit_role` callsite must update to pass `(namespace, action)` instead of `role_id`. Caller-side conversion via `permissions.ROLE_ID_TO_NAME` reverse map (already present from Chunk 9.3) — `subject_action_str = ROLE_ID_TO_NAME[role_id]`, then split on the last `_` to extract subject + action. |

### Per-basegroup Group iteration in organization.py

| File:line | Pattern | Replacement |
|---|---|---|
| `lingvodoc/views/v2/organization.py:178-184` (add side) | `add_user_to_organization(user, organization)` then `for base in BaseGroup.filter_by(subject='organization'): group = Group.filter_by(...); add_user_to_group(user, group)` | Replace the BaseGroup enumeration + per-Group dispatch with `grant_default_permissions(users=[user], subject_id=organization.id, defaults=ORGANIZATION_DEFAULTS_FULL)` where `ORGANIZATION_DEFAULTS_FULL = (('organization', 'approve'), ('organization', 'create'), ('organization', 'edit'))`. **Note**: existing `ORGANIZATION_DEFAULTS = (('organization', 'edit'),)` is the *creator-defaults* list (one action). The org-membership adds-all-org-permissions case needs a separate constant or an explicit list. Recommended: add a new constant `ORGANIZATION_MEMBERSHIP_DEFAULTS` that mirrors what `BaseGroup.filter_by(subject='organization').all()` returns today (the four organization-namespace actions). Verify by `psql -d lingvodoc -tAc "SELECT subject || '/' || action FROM basegroup WHERE subject='organization' ORDER BY id;"` at execution time. |
| `lingvodoc/views/v2/organization.py:192-199` (remove side) | mirror — `remove_user_from_organization(user, organization)` then per-base `revoke_user_permission` | Replace with a similar bulk-revoke. Helper option: add `revoke_default_permissions(users, subject_id, defaults)` to `permissions.py` mirroring `grant_default_permissions`. Body iterates the same `defaults` list calling `revoke_dispatch` per entry. |

### Minor BaseGroup lookups in merge.py

| File:line | Lookup | Replacement |
|---|---|---|
| `lingvodoc/views/v2/merge.py:148` | `BaseGroup.filter_by(subject='merge', action='create').first()` then a permission check | The lookup feeds into a permission gate; replace with `check_dispatch_for_user(user, 'create', 'merge', subject_id)` directly. (If the existing flow checks against multiple subject_ids, loop the check.) |
| `lingvodoc/views/v2/merge.py:427, 430` | `BaseGroup.filter_by(subject='approve_entities', action='create' / 'delete').first()` for the bulk-approve flow | Replace with direct dispatch calls `(approve_entities, create)` and `(approve_entities, delete)` against the list of subject_ids. |

### `state_group` / `approve_group` Group lookups in userrequests.py

| File:line | Pattern | Replacement |
|---|---|---|
| `lingvodoc/views/v2/userrequests.py:181, 192, 200, 208` | `Group.join(BaseGroup).filter(Group.subject_client_id=..., Group.subject_object_id=..., BaseGroup.subject=..., BaseGroup.action=...).first()` | These queries find specific Group rows for `(subject, action, subject_id)` triples. The "first()" pattern suggests the caller wants to know whether a specific permission exists for an object. Replace with `keto_client.list_permissions_on_object('perspective_status', f"{cid}_{oid}")` returning `{user_id: ['edit', ...]}` — the caller then checks `'edit' in result.get(user_id, [])`. Or, if the caller only needs presence: `keto_client.check('perspective_status', f"{cid}_{oid}", 'edit', any_user_id)` — but `any_user_id` shape doesn't fit; better to use `list_permissions_on_object_dispatch`. **Read each call's actual usage at execution time and pick the closest replacement primitive.** |

### Item-14 handler post-cutover dual-write removal

In Chunk 11.7 the handlers (`views/v2/userrequests.py:152` and
`schema/gql_userrequest.py:181`) read from `additional_metadata['role_tuples']`.
The `add_dict_to_grant` branch updates BOTH `roles` AND `role_tuples` in
lockstep during the dual-write window (Chunks 11.7 → 10 → 11.8 timespan).

In Chunk 11.8, AFTER Alembic B drops the `roles` field from existing
data, the handlers stop touching `roles` entirely. Remaining writes are
to `role_tuples` only.

### Alembic B (Chunk 11.8): drop `roles` from Grant.additional_metadata

Mirror of Alembic A (Chunk 11.7) but in reverse:

```python
# Pseudo
def upgrade():
    for grant in session.query(Grant).filter(
            Grant.additional_metadata.has_key('roles')).all():
        if 'roles' in (grant.additional_metadata or {}):
            del grant.additional_metadata['roles']
            flag_modified(grant, 'additional_metadata')

def downgrade():
    # No-op or repopulate from role_tuples (best-effort)
    raise NotImplementedError(
        "Roles field removal is one-way. To roll back, reverse to "
        "Alembic A migration revision and let it repopulate from role_tuples.")
```

Verification: post-migration, `SELECT count(*) FROM grant
WHERE additional_metadata ? 'roles';` returns 0.

Hard prerequisite: Chunk 10 cutover stable for at least one full
release cycle. If we have to roll back the cutover, we'd want `roles`
present so the legacy code paths (deleted in 11.8 but conceptually
restorable from git) can read it.

## Discovery + verification

### Discovery

- **Final grep sweep** before declaring 11.8 complete:
  `Grep("BaseGroup\\|user_to_group_association\\|dbBaseGroup\\|dbGroup",
  path="lingvodoc/", glob="*.py")` should return ONLY:
  - `lingvodoc/permissions.py` (the `_direct` backends — to be deleted in 12)
  - `lingvodoc/models.py` (the class definitions — to be deleted in 12)
  - `lingvodoc/acl.py` (the legacy `check()` / `groupfinder()` — bucket C, to be deleted in 12)
  - `lingvodoc/views/v2/sync.py` (bucket C — comment-out + NIE in 12)
  - `lingvodoc/scripts/initializedb.py` (legacy seed — to be deleted in 12)
  - `lingvodoc/scripts/migrate*` and `lingvodoc/scripts/restore_entities_fields/` (excluded scope)
  - `lingvodoc/scripts/migrate_to_keto.py` (excluded scope)

  Anything else is a missed callsite — investigate before marking 11.8 ✅.

### Verification

| Stage | Coverage | Pass criterion |
|---|---|---|
| Structural | Imports compile; new constants present; signature changes propagated to all callers | No ImportError, no TypeError on call |
| Smoke (~5 min) | Each refactored REST/GraphQL endpoint exercised once | Manual pass; no `[keto-9.5]` from refactored sites |
| Fast gates G+H+E+I-10k | Read-side dispatch invariants | All 0 divergence |
| Procedure D + C | Per-user + per-object list parity | 0 divergences |
| Iterative under KETO_ENABLED=true (~2h) | End-to-end Keto-only post-shape-cleanup | Pass count within selenium flake of 11.7 cutover-rehearsal baseline |

The shadow iterative is OPTIONAL at this stage (Chunk 10 has flipped;
SHADOW_MODE is no longer the production config). Run only if the
refactor's dispatch routing is suspected to have drifted.

## Files this chunk modifies

### lingvodoc/

- `lingvodoc/permissions.py` — adds `BASEGROUP_NAMES_REVERSE`, `ORGANIZATION_MEMBERSHIP_DEFAULTS`, `revoke_default_permissions`
- `lingvodoc/views/v2/dictionary.py` — 4 BaseGroup-by-name lookups replaced
- `lingvodoc/schema/gql_basegroup.py` — `AddUserToBasegroup` lookup replaced; consider deprecating the `BaseGroup` GraphQL type at this stage (it wraps `dbBaseGroup` — non-functional after Chunk 12 model drop, so flagging it deprecated here is informational)
- `lingvodoc/utils/creation.py:edit_role` — signature change + body rewrite + caller updates
- `lingvodoc/views/v2/organization.py` — add/remove sides rewritten via `grant_default_permissions` / `revoke_default_permissions`
- `lingvodoc/views/v2/merge.py` — 3 BaseGroup lookups replaced
- `lingvodoc/views/v2/userrequests.py` — `state_group` / `approve_group` lookups replaced; `add_dict_to_grant` branch drops `roles` write
- `lingvodoc/schema/gql_userrequest.py` — handler mirror updated identically
- `lingvodoc/alembic/versions/<new_id>_drop_grant_roles.py` — Alembic B: data migration removing `roles`

### plans/

- `plans/2026_04_14_keto_permissions/chunk_11_8/` — this README + iter-* artifacts
- `plans/2026_04_14_keto_permissions/plan.md` — status table flip to ✅ on acceptance
- `plans/2026_04_14_keto_permissions/acceptance.md` — verification record

## Sequencing

- **Prerequisite**: Chunk 10 cutover landed and stable in production for at least one bake-in cycle (period TBD by deployment plan; suggest minimum 7 days of clean operation before 11.8 lands).
- **Unblocks**: Chunk 12 (alembic drop + code-side `_direct`/`_shadow` deletion + sync.py bucket-C handling). After 11.8 the only sites referencing BaseGroup/Group/user_to_group_association are the bucket-C exceptions + permissions.py/models.py themselves — Chunk 12 is purely deletion.
- **Rollback consideration**: Alembic B is one-way (drops `roles` data). If the cutover rolls back to legacy SQL truth between Chunk 10 and Chunk 11.8, `roles` is still present + accurate. After Alembic B runs, rollback to legacy SQL truth requires a custom data-recovery step (re-derive `roles` from `role_tuples` via reverse `keto_client.encode_object` plus a BaseGroup lookup — possible but involves running on a database that still has the BaseGroup table, which is true through the rest of 11.8 + into Chunk 12 just before alembic-drop). After Chunk 12 alembic-drop, recovery to legacy is no longer possible.

## What this chunk does NOT do

- Does not change runtime behavior under KETO_ENABLED=true (refactor is callsite-shape only; the dispatched primitives behave identically before and after).
- Does not delete `permissions.py` `_direct` / `_shadow` backends (Chunk 12).
- Does not drop `BaseGroup`, `Group`, `user_to_group_association`, `organization_to_group_association` from models.py (Chunk 12).
- Does not run the alembic-drop migration (Chunk 12).
- Does not modify `views/v2/sync.py` (bucket C — Chunk 12 comment-out + NIE).
- Does not modify `acl.py` legacy `check()` / `groupfinder()` (bucket C).
