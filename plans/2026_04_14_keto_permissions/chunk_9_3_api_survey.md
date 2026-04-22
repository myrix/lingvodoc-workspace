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

### Recommendation: Approach B for Keto migration; revisit A as separate follow-up

For this migration:

- **Approach B** keeps coordinated-deploy risk to ZERO. The Keto migration is already complex; minimizing surface change is high-value.
- The catalog is small (33 entries; basegroup is frozen) and trivially maintainable.
- Single point of translation (in `permissions.py`); no scattered conversion code.
- Approach A becomes possible AS A FOLLOW-UP once Keto is bedded in. If pursued later, the catalog can be deleted with one PR coordinated with one frontend PR.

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

## Files modified by this decision

When Chunk 9.3 executes (per Approach B):

- `lingvodoc/permissions.py` — add `ROLE_CATALOG` + `ROLE_ID_TO_NAME` constants
- `lingvodoc/schema/gql_dictionary.py:resolve_roles` — read from Keto, convert relation names → integer ids via ROLE_ID_TO_NAME, return same `UserAndOrganizationsRoles` shape
- `lingvodoc/schema/gql_dictionaryperspective.py:resolve_roles` — same
- `lingvodoc/schema/query.py:resolve_all_basegroups` — possibly unchanged (still queries basegroup table for the metadata fields the frontend needs: name, action, subject, defaults). NOTE: post-Chunk-12 the basegroup table is dropped — this resolver needs to source its data from somewhere (the same hand-curated ROLE_CATALOG, expanded with name/subject/action/defaults; or an in-code constant `ALL_BASEGROUPS` list).
- `add_dictionary_roles` / `delete_dictionary_roles` / `add_perspective_roles` / `delete_perspective_roles` mutations — accept ints, look up via ROLE_CATALOG to get relation names, write to Keto
- `views/v2/dictionary.py:view_dictionary_roles` / `edit_dictionary_roles` — REST counterparts get same treatment

**Frontend (`lingvodoc-react`): zero changes** under Approach B.

---

## Open follow-up (post-Chunk-12)

If the team wants to clean up the wire format later:

1. Backend: deprecate `roles_ids` field, add `roles_names` field (both populated for one release).
2. Frontend: switch consumer to `roles_names` (one PR; one file: `RolesModal/component.js`).
3. Backend: remove `roles_ids` in next release; delete ROLE_CATALOG and inverse.

This is a separate plan, not part of the Keto migration.
