# Chunk 9.3 — D1 API survey: basegroup_id consumer inspection

**Generated:** 2026-04-24

**Goal:** determine whether the bidirectional `basegroup_id ↔ relation_name` catalog is needed for Chunk 9.3, by enumerating frontend consumers of permission integer IDs and classifying their usage.

---

## Backend wire-format inventory

### GraphQL query fields returning basegroup_id integers

| Field | Type | Source |
|---|---|---|
| `Dictionary.roles { roles_users roles_organizations }` | `UserAndOrganizationsRoles` (records carry `roles_ids: [Int]`) | `lingvodoc/schema/gql_dictionary.py:725 resolve_roles` |
| `Perspective.roles { roles_users roles_organizations }` | same | `lingvodoc/schema/gql_dictionaryperspective.py:1628 resolve_roles` |
| `all_basegroups` (query.py) | List[BaseGroup] (each record has `id: Int`, `action`, `name`, `subject`, `dictionary_default`, `perspective_default`) | `lingvodoc/schema/query.py:4086 resolve_all_basegroups` |

### GraphQL mutations accepting basegroup_id integers

| Mutation | Input shape | Backend |
|---|---|---|
| `add_dictionary_roles($id, $userId, $rolesIds: [Int]!)` | List of basegroup ids | Backend handler in `gql_dictionary.py` |
| `delete_dictionary_roles(...)` | same | same |
| `add_perspective_roles($id, $userId, $rolesIds: [Int]!)` | same | `gql_dictionaryperspective.py` |
| `delete_perspective_roles(...)` | same | same |

### REST endpoints

`views/v2/dictionary.py:760 view_dictionary_roles` — REST counterpart to the GraphQL query. Same wire format (returns lists of basegroup_ids).

`views/v2/dictionary.py:793 edit_dictionary_roles` — REST counterpart of the mutations. Takes basegroup_id lists.

---

## Frontend consumer inventory

### Files using basegroup_id

**Total: 1 file across the entire `lingvodoc-react` repo.**

`src/components/RolesModal/component.js` — the dictionary/perspective roles editor modal. This is the SOLE consumer of the role-id wire format.

## Backend hardcoded-literal audit (2026-04-24, refined)

Survey patterns run over `lingvodoc/` (excluding `scripts/migrate/`, `scripts/restore_entities_fields/`, `scripts/migrate_to_keto.py`, `**/alembic/**`):

| Pattern | Hits |
|---|---:|
| `role_ids? = <int>` / `roles_ids? = <int>` (assignment) | 0 |
| `basegroup_id = <int>` / `basegroup.id = <int>` | 0 |
| `(BaseGroup\|Group\|dbBaseGroup\|dbGroup).id == <int>` | 0 |
| `query(...).filter_by(id=<int>)` on BaseGroup/Group queries | 0 |
| `role_ids = [<digits>...]` list literal | 0 |
| Inline GraphQL `roles_ids: [<digits>]` in backend code | 0 |
| `role == <int>` / `basegroup == <int>` nearby | 0 |
| Comments referencing numeric role IDs | 0 |
| `base_id = <int>` | **1** — `views/v2/views.py:248` inside `fix_groups()` |
| `role_id = <int>` (keyword arg) | 0 |
| `edit_role(..., <int>, ...)` positional | 0 |
| `BaseGroup(id=<int>)` / `Group(base_group_id=<int>)` constructor | 0 |
| `base_group_id = <int>` | 0 |

**One match found** — `views/v2/views.py:248 base_id = 26` is inside the `fix_groups()` REST handler, which is already slated for **D3 resolution** (convert to Keto-equivalent no-op; see plan.md Chunk 9.3). That body gets replaced during Chunk 9.3 execution; the literal disappears as a side effect.

**Conclusion**: post-Chunk-9.3 the backend has ZERO hardcoded basegroup integer literals. Every reference uses dynamic `(subject, action)` lookup. Approach A has no hidden internal-consumer obstacles regardless of transition-release vs cleanup-release timing.

### Usage patterns within `RolesModal/component.js`

#### Pattern 1 — opaque key for matching (line 198)

```javascript
const permissions = groups.map(group => ({
  group,
  users: rolesUsers
    .filter(role => role.roles_ids.indexOf(group.id) >= 0)   // ← integer match
    .map(role => find(allUsers, u => u.id === role.user_id))
}));
```

`role.roles_ids.indexOf(group.id) >= 0` — integer-based set membership. `group.id` comes from `all_basegroups` query; `role.roles_ids` comes from `roles { roles_users { roles_ids } }`. Both ints. No semantic check, just identity-based matching.

#### Pattern 2 — opaque key for mutation input (lines 127, 140, 153)

```javascript
mutation({ variables: { id, userId: user.id, rolesIds: [role.group.id] } });          // line 127
mutation({ variables: { id, userId: selectedUser, rolesIds: permissions.map(p => p.group.id) } });  // line 140
deleteRole({ variables: { id, userId: user, rolesIds: permissions.map(p => p.group.id) } });        // line 153
```

`role.group.id` (basegroup id) passed verbatim to mutation. No transformation.

#### Pattern 3 — display key (line 256)

```javascript
<Table.Row key={role.group.id}>
```

React rendering key. Just needs to be unique per render.

### Classification per D1 framing

Every basegroup_id usage in the frontend falls into category **(i) opaque handles** per the D1 framing in `chunk_7_9/catalog.md`:

> (i) opaque handles (display-lookup keys) → switch payloads to Keto relation names; NO bidirectional catalog needed.

There are **zero** semantic checks (`if id == 5 then owner` or similar). The frontend treats `group.id` purely as an identifier for matching `groups` against `roles_ids` and as the wire-level identifier for mutation payloads.

---

## Decision: bidirectional catalog NOT needed for correctness, but recommended for migration safety

### Two viable approaches

**Approach A — wire-format rename (no catalog needed)**

- Backend payload: `roles_users: [{user_id: Int, role_names: [String]}]` (was `roles_ids: [Int]`)
- Backend mutation input: `rolesNames: [String]!` (was `rolesIds: [Int]!`)
- Frontend: use string comparison instead of `indexOf` integer match.
- Coordinated backend + frontend deploy required.

**Approach B — catalog shim (preserves wire format)**

- Bidirectional `ROLE_CATALOG = {'owner': 5, 'can_edit': 7, ...}` + inverse `ROLE_ID_TO_NAME` in `lingvodoc/permissions.py`.
- Backend READ resolvers convert relation names from Keto → integer ids via `ROLE_ID_TO_NAME` before returning.
- Backend WRITE mutations convert incoming `rolesIds: [Int]` → relation names via `ROLE_CATALOG` before writing to Keto.
- Frontend untouched.
- Persistent translation layer; deploy is backend-only.

### Initial recommendation (B) — SUPERSEDED 2026-04-24

Original recommendation was Approach B (catalog shim, preserve wire format, backend-only deploy). Superseded after user input:
- Coordinated frontend+backend deploys are routine in lingvodoc (see project memory "Coordinated FE+BE deploys are routine"). A's primary con evaporates.
- Single frontend installation confirmed — no other basegroup_id consumers.
- Internal-scripts survey (2026-04-24, refined 2026-04-24 with broader patterns) found ONE hardcoded basegroup integer literal: `views/v2/views.py:248 base_id = 26` inside `fix_groups()`. This endpoint is already slated for D3 no-op conversion (Chunk 9.3 execution removes the body). Post-migration, zero hardcoded basegroup integer literals remain. Every other basegroup reference uses dynamic `(subject, action)` lookup.
- Migration goal (drop legacy permission things as completely as possible) argues for A — B leaves behind a shim that would become a detour-then-cleanup sequence.
- Sequential B-then-A is wasted work when A is affordable up front.

### Revised recommendation — Approach A (adjusted) with dual-format transitional release

Specification:

**Backend during transition** (one release cycle):
- Emit BOTH `roles_names: [String]!` (new canonical) AND `roles_ids: [Int]!` (deprecated, legacy-compat) on `UserAndOrganizationsRoles`.
- Accept BOTH `rolesNames: [String]!` AND `rolesIds: [Int]!` in `add_dictionary_roles`, `delete_dictionary_roles`, `add_perspective_roles`, `delete_perspective_roles` mutations. At least one must be supplied; if both, `rolesNames` wins (document in mutation doc string).
- REST endpoints (`view_dictionary_roles`, `edit_dictionary_roles`) same shape: emit + accept both.
- `ROLE_CATALOG` in `lingvodoc/permissions.py` handles `name ↔ id` translation for the legacy path only; consulted for emit-`roles_ids` and accept-`rolesIds` branches.

**Frontend during transition**:
- `RolesModal/component.js`: switch to `roles_names` queries + mutations. Single file; single PR.
- Type defs updated (`$rolesNames: [String]!`).

**Deployed together** per established coordinated-deploy procedure.

**After transition** (separate future PR, can be any release):
- Remove the `roles_ids` field + `rolesIds` mutation parameter from backend.
- Remove `ROLE_CATALOG` from `permissions.py`.
- Nothing changes frontend-side (already on `roles_names` from the transition deploy).

### Tests
- Existing tests (that use `roles_ids`) remain valid during transition since the compat layer keeps both fields working.
- New tests added for `roles_names` path alongside.
- After the cleanup PR: update tests to drop `roles_ids` coverage; either convert them to `roles_names` or delete redundant cases.

### Catalog seeding

Catalog is **hand-curated**, not DB-derived:

```python
# lingvodoc/permissions.py (Chunk 9.3 addition if catalog approach taken)

# Static map: human-readable role name (Keto relation) ↔ basegroup integer id.
# Hand-curated because:
#   - basegroup table is frozen (no new entries created at runtime)
#   - DB-derived would need import-time read; static is faster + works offline
#   - 33 entries is small enough to inline cleanly
ROLE_CATALOG = {
    # Format: <relation_name>: <basegroup_id>
    # Generated from: SELECT id, subject || '_' || action AS relation, name FROM basegroup ORDER BY id;
    # (Filled at Chunk 9.3 execution time from a fresh DB snapshot.)
}

ROLE_ID_TO_NAME = {v: k for k, v in ROLE_CATALOG.items()}
```

The actual 33 entries are filled in during Chunk 9.3 execution from `SELECT id, subject || '_' || action FROM basegroup` against a fresh prod-data snapshot.

---

## Files modified by this decision (Approach A adjusted)

### Transition release (during Chunk 9.3)

Backend:
- `lingvodoc/permissions.py` — add `ROLE_CATALOG` + `ROLE_ID_TO_NAME` constants (legacy-compat helpers; removed in cleanup release).
- `lingvodoc/schema/gql_dictionary.py:resolve_roles` — read from Keto; emit BOTH `roles_names` and `roles_ids` on `UserAndOrganizationsRoles` (the latter via `ROLE_ID_TO_NAME`).
- `lingvodoc/schema/gql_dictionaryperspective.py:resolve_roles` — same.
- `add_dictionary_roles` / `delete_dictionary_roles` / `add_perspective_roles` / `delete_perspective_roles` mutations — accept BOTH `rolesNames` (preferred) and `rolesIds` (legacy); translate `rolesIds` → relation names via `ROLE_CATALOG` before writing to Keto.
- `lingvodoc/schema/query.py:resolve_all_basegroups` — post-Chunk-12 concern: basegroup table is dropped; this resolver's data must come from a hand-curated source. Options: (a) serve from `ROLE_CATALOG` + static metadata constants (most likely); (b) deprecate the field entirely if `all_basegroups` is only used by RolesModal (survey confirms YES — only consumer). Decision: remove `all_basegroups` in the transition deploy as well; `RolesModal` will get role metadata from the same source as `roles_names`.
- `views/v2/dictionary.py:view_dictionary_roles` / `edit_dictionary_roles` — REST counterparts: emit+accept both formats, translate via ROLE_CATALOG.

Frontend (`lingvodoc-react`):
- `src/components/RolesModal/component.js` — single file change: switch queries + mutations to `roles_names: [String]!` / `rolesNames` params. Drop integer-based comparisons (`indexOf`) in favor of string-based (`includes`).
- GraphQL type defs updated via generated schema artifact (same deploy).

Tests:
- Existing tests (that exercise `roles_ids`) remain valid during transition due to compat layer.
- Add `roles_names`-path coverage alongside.

### Cleanup release (post-Chunk-12, separate PR)

Backend:
- Remove `roles_ids` field from `UserAndOrganizationsRoles`.
- Remove `rolesIds` parameter from the 4 mutations.
- Remove `ROLE_CATALOG` + `ROLE_ID_TO_NAME` from `permissions.py`.
- Remove `resolve_all_basegroups` (if kept in transition as a thin shim).

Frontend: unchanged (already on `roles_names` since transition deploy).

Tests: drop `roles_ids`-path coverage; simplify to `roles_names`-only.

Quiet removal — any release, no user-visible change if transition deploy was clean.
