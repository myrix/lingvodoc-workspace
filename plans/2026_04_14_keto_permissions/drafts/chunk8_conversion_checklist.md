# Chunk 8 — per-file conversion checklist

Operator's checklist for executing Chunk 8 (the SQL-only grant-write refactor). Drafted 2026-04-21 during the pre-Keto baseline run.

For each file: existing patterns, helper to call, expected diff shape. Validation step after each batch (run a sanity smoke per the plan's acceptance bar).

All line numbers refer to the lingvodoc subrepo (`keto` branch) at the snapshot taken during the baseline-run prep. Re-grep before editing to catch any drift.

## Setup (do once)

1. Copy `plans/2026_04_14_keto_permissions/drafts/permissions_chunk8.py` to `lingvodoc/lingvodoc/permissions.py`.
2. Run `python -c "from lingvodoc.permissions import grant_user_permission; ..."` in the backend venv to confirm import resolves.
3. Smoke a couple of helper calls against a known user/basegroup to confirm behaviour matches `add_user_to_group`.

## Wrapper conversion (low-risk first)

**`lingvodoc/utils/creation.py:74-76`** — `add_user_to_group(user, group)`. Reduce to a thin wrapper that defers to `permissions.grant_user_permission`.

Before:
```python
def add_user_to_group(user, group):
    if user not in group.users:
        group.users.append(user)
```

After:
```python
def add_user_to_group(user, group):
    """
    Thin wrapper retained for backward compat with the 18 production callers
    that already import this helper. New code should call
    permissions.grant_user_permission(user, basegroup, ...) directly.
    """
    from lingvodoc.permissions import grant_user_permission
    grant_user_permission(
        user,
        group.parent,
        subject_id=(group.subject_client_id, group.subject_object_id) if not group.subject_override else None,
        subject_override=group.subject_override,
    )
```

**Validation**: import + invoke against a known group; verify `user_to_group_association` row exists.

## Direct `.users.append` / `.groups.append` site conversions

For each site, the conversion: lookup the basegroup + subject_id from the surrounding context (already known by the calling code in most cases), call `grant_user_permission` with those args.

| File | Lines | Conversion |
|---|---|---|
| `lingvodoc/utils/creation.py` | 76, 936 | Both call `group.users.append(user)`. The helper at 74-76 is being converted (above). The 936 site is in another flow (look at context); convert similarly. |
| `lingvodoc/views/v2/dictionary.py` | 897 | `group.users.append(user)` — convert to `grant_user_permission(user, basegroup, subject_id=...)`. The basegroup + subject_id are already in scope at this site. |
| `lingvodoc/views/v2/views.py` | 226, 244, 261 | `winner.users.append(user)` — these are in the group-dedup flow. Per rationale, this is net-nil for Keto, but the SQL-side append still happens. Replace with `grant_user_permission` for consistency. |
| `lingvodoc/views/v2/views.py` | 290 | `group.users.append(admin)` — inside `add_role()` which is being **deleted entirely** (see "Dead code removal" in plan.md Chunk 8). No conversion needed. |
| `lingvodoc/views/v2/views.py` | 1039 | `group.users.append(curr_user)` — convert. |
| `lingvodoc/views/v2/userrequests.py` | 153, 227, 233, 247, 413, 419 | Mix of `.users.append` (group) and `.groups.append` (admin → group, bidirectional). Both shapes resolve to the same association. Convert all to `grant_user_permission`. |
| `lingvodoc/views/v2/merge.py` | 178, 191, 341, 354 | `existing.users.append(user)` / `new_group.users.append(user)`. Each is paired with a `.users.remove` site (176, 189, 339, 352) — atomic move-user pattern. Convert append → `grant_user_permission`, remove → `revoke_user_permission`. Order: revoke first, then grant (matches existing code's call order). |
| `lingvodoc/schema/gql_userrequest.py` | 181, 248 | `group.users.append(user)` / `admin.groups.append(group)`. Convert. |

## Organization-membership site conversions

| File | Lines | Conversion |
|---|---|---|
| `lingvodoc/views/v2/organization.py` | 87, 160 | `organization.users.append(user)` → `add_user_to_organization(user, organization)`. |
| `lingvodoc/views/v2/organization.py` | 165 | (Probably; verify) — `add_user_to_group(user, group)` to a basegroup-related Group. Already covered by the wrapper conversion. |
| `lingvodoc/views/v2/organization.py` | 172 | `organization.users.remove(user)` → `remove_user_from_organization(user, organization)`. |
| `lingvodoc/views/v2/organization.py` | 177 | `group.users.remove(user)` → `revoke_user_permission(user, basegroup, subject_id=...)`. |
| `lingvodoc/schema/gql_organization.py` | 234 | `dborganization.users.append(user)` → `add_user_to_organization(user, dborganization)`. |
| `lingvodoc/schema/gql_organization.py` | 239 | `add_user_to_group(user, group)` — already covered by wrapper. |
| `lingvodoc/schema/gql_organization.py` | 247 | `dborganization.users.remove(user)` → `remove_user_from_organization`. |
| `lingvodoc/schema/gql_organization.py` | 252 | `group.users.remove(user)` → `revoke_user_permission`. |
| `lingvodoc/schema/gql_userrequest.py` | 260 | `organization.users.append(user)` → `add_user_to_organization`. |

## Bulk SQL site

**`lingvodoc/views/v2/sync.py:274-277`** — replace the for-loop with one call to `grant_user_permissions_bulk`:

Before:
```python
for entry in server['user_to_group_association']:
    if not DBSession.query(user_to_group_association).filter_by(user_id=entry[0], group_id=entry[1]).first():
        insertion = user_to_group_association.insert().values(user_id=entry[0], group_id=entry[1])
        DBSession.execute(insertion)
```

After:
```python
from lingvodoc.permissions import grant_user_permissions_bulk
grant_user_permissions_bulk(server['user_to_group_association'])
```

## Revocation sites (group permissions)

| File | Lines | Conversion |
|---|---|---|
| `lingvodoc/utils/creation.py` | 933 | `group.users.remove(user)` → `revoke_user_permission`. |
| `lingvodoc/views/v2/dictionary.py` | 1008 | Same. |
| `lingvodoc/views/v2/merge.py` | 176, 189, 339, 352 | Pair with grant conversions (above). |

## Dead code removal

- `lingvodoc/schema/gql_basegroup.py:80 CreateBasegroup` → DELETE the class entirely.
- `lingvodoc/schema/gql_basegroup.py:133 AddUserToBasegroup` → CONVERT to thin wrapper per plan.md "Reconsidered" subsection. Body shrinks to ~5 lines: auth check, basegroup lookup by name, single `grant_user_permission_wildcard(user_id, bg.subject, bg.action)` call.
- `lingvodoc/schema/query.py:143, 9281` → REMOVE the 2 lines that import + register `CreateBasegroup`. Keep the `AddUserToBasegroup` references.
- `lingvodoc/views/v2/views.py:280-292 add_role()` → DELETE the function entirely. Confirm zero callers (`grep -rn 'add_role(' lingvodoc/lingvodoc/`).

## Per-batch validation

After each file's conversion (or every ~3 files for batches), run the sanity smoke from plan.md Chunk 8 acceptance:

```bash
# In the backend venv:
pserve development.ini &
# Then exercise via REST: create a small dictionary, approve a user-request,
# and verify resulting user_to_group_association rows match the pre-refactor
# shape (no missing rows, no duplicates).
```

## Final acceptance checks (after all batches)

Per plan.md Chunk 8 "Acceptance":

1. `from lingvodoc.permissions import grant_user_permission, ...` imports cleanly.
2. `grep -rn "\.users\.append(" lingvodoc/lingvodoc/ --include="*.py"` finds only script-dir occurrences.
3. `grep -rn "user_to_group_association\.insert" lingvodoc/lingvodoc/ --include="*.py"` finds only script-dir occurrences.
4. `grep -rn "CreateBasegroup\|^def add_role" lingvodoc/lingvodoc/ --include="*.py"` returns empty.
5. `AddUserToBasegroup` grep-hits legitimately as the thin wrapper (do NOT include it in the "dead code gone" check).
6. Sanity smoke: create dictionary + approve user-request flows produce identical SQL state vs. pre-refactor.

Behavioural drift, if any, will surface in Chunk 11 shadow mode — that's the point of the SQL-only-now / Keto-mirror-later split.
