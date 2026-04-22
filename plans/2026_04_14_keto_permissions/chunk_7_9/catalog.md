# Chunk 7.9 catalog — legacy permission symbol references

**Generated:** 2026-04-24 by Chunk 7.9a static site enumeration sweep.
**Revision:** v2 (substantial expansion over v1; v1 archived as `catalog_raw_v1.txt`).

## Status of Phases

| Phase | Status | Output |
|---|---|---|
| 7.9a Python-level static discovery | ✅ comprehensive (v2) | This file + `catalog_raw_v2.txt` |
| 7.9b DB-level table-rename + ORM smoke | ⏳ deferred | Lower priority — see "Limitations" |
| 7.9c Merge | implicit (v2 is the merge) | This file |

## Method note

**Original plan called for `ruff --select=F821` as the primary static tool.** First-cut sweep (v1) discovered ruff is insufficient: `from lingvodoc.models import BaseGroup` SATISFIES ruff's name resolution regardless of whether `BaseGroup` actually exists in `models.py`. Ruff caught only 10 references inside `models.py` itself; the other ~200 references across 24+ files were invisible.

**Pivoted to grep as the genuine static tool.** Plan amended in commit `5e08205`.

**v2 expansion driven by user feedback** — pointed out that the SQLAlchemy `relationship(...)` line at `models.py:2062-2064` instruments multiple attribute names that grep needs to chase by NAME (not by class):

```python
# Group ↔ User    via user_to_group_association
Group.users          # forward access
User.groups          # backref (created by backref="groups")

# Group ↔ Organization    via organization_to_group_association
Group.organizations  # forward
Organization.groups  # backref

# BaseGroup ↔ Group    direct
BaseGroup.groups     # forward (BaseGroup ← Group via base_group_id FK)
Group.BaseGroup      # backref (CamelCase!)

# Group.parent ↔ BaseGroup.group    secondary relationship
Group.parent         # forward
BaseGroup.group      # backref
```

v1 only searched class names (`BaseGroup`, `Group`) and a few specific patterns (`for X in group.users`, `.users.append(`); v2 sweeps the full attribute graph plus constructor calls plus class-level access plus loader strings.

## Source-repo branch

Produced on throwaway branch `keto-7-9-throwaway` (forked off `keto` tip `3c088167`). Branch deletes `BaseGroup`, `Group`, `user_to_group_association`, `organization_to_group_association` from `lingvodoc/models.py`. Branch is ephemeral. Reverted; not merged.

## Script exclusion filter (path-based)

Per plan.md "Script scope":
- `lingvodoc/scripts/migrate/` — excluded
- `lingvodoc/scripts/restore_entities_fields/` — excluded
- `lingvodoc/scripts/migrate_to_keto.py` — excluded
- Alembic migrations (`**/alembic/**`) — excluded

## Summary — pattern counts (v2)

### Whole-symbol references

| Pattern | Count | Notes |
|---|---|---|
| `\bBaseGroup\b` | 221 | All references including imports, queries, constructors, class-level |
| `\bGroup\b` | 249 | Includes ~3 false positives (log message strings); also catches `gql_group.Group` import lines |
| `\bdbBaseGroup\b` | 67 | `BaseGroup as dbBaseGroup` import alias usage |
| `\bdbGroup\b` | 73 | `Group as dbGroup` alias usage |
| `\buser_to_group_association\b` | 60 | Imports + raw SQL + `secondary=` declarations |
| `\borganization_to_group_association\b` | 16 | Same shape, smaller because org grants are rare |

### Instrumented forward attributes (right-of-dot, var with permission-entity name)

| Pattern | Count | Notes |
|---|---|---|
| `group\.users` | 83 | Group.users via user_to_group_association — many `new_group.users`, `winner_group.users`, etc. |
| `group\.organizations` | 17 | Group.organizations — completely missed in v1 |
| `group\.BaseGroup` | 2 | CamelCase backref from BaseGroup.groups (Group.BaseGroup) |
| `group\.parent` | 10 | Group.parent → BaseGroup |
| `group\.base_group_id` | 3 | Raw FK column |
| `group\.subject_client_id` | 11 | Raw column access |
| `group\.subject_object_id` | 11 | Raw column access |
| `group\.subject_override` | 15 | Wildcard flag |

### Backref attributes (right-of-dot, var with User/Org name)

| Pattern | Count | Notes |
|---|---|---|
| `\buser\.groups\b` | 4 | Includes the `query.py:2238` `TODO: LOOK AT ME this is really bad` site |
| `\borg\.groups\b` | 1 | Inside `acl.py:130` legacy org-fallback |
| `\borganization\.groups\b` | 0 | No matches with the long var name |

### BaseGroup attributes

| Pattern | Count | Notes |
|---|---|---|
| `basegroup\.groups` | 0 | No code uses var name `basegroup` for forward enum |
| `basegroup\.group` | 0 | Same |
| `basegroup\.subject` / `.action` / etc. | 0 | (Likely uses `bg`, `base`, etc. as var names — would need additional sweep) |

### Constructor calls (creates new instances → grant-write or seeding)

| Pattern | Count | Notes |
|---|---|---|
| `\bBaseGroup\(` | 45 | Significant — many call sites instantiate BaseGroup (initializedb, conversion scripts, dynamic creation) |
| `\bGroup\(` | 32 | Group instances created at grant-write time |
| `\bdbBaseGroup\(` | 1 | Via alias |
| `\bdbGroup\(` | 5 | Via alias |

### Class-level attribute access

| Pattern | Count | Notes |
|---|---|---|
| `\bBaseGroup\.` | 51 | `BaseGroup.subject == ...`, `BaseGroup.action`, `filter_by` etc. |
| `\bGroup\.[a-zA-Z_]` | 98 | `Group.subject_client_id == ...`, `Group.users` (class-level), etc. |

### ORM loader strings

| Pattern | Count | Notes |
|---|---|---|
| `joinedload('users')` | 0 | None found |
| `joinedload('groups')` | 0 | None found |
| `joinedload('BaseGroup')` | 1 | `acl.py:89` — the one place that uses the CamelCase backref name in a load option |
| All others | 0 | |

### Admin GraphQL mutations

| Pattern | Count | Notes |
|---|---|---|
| `\bCreateBasegroup\b` | 4 | Class def + 2 registration lines + 1 ref. Per Chunk 8, deleted. |
| `\bAddUserToBasegroup\b` | 4 | Class def + registration + refs. Per Chunk 8, kept as thin wrapper. |

### GraphQL types (separate from models classes — coordinate deletion)

- `lingvodoc/schema/gql_basegroup.py` — defines `BaseGroupGQL` GraphQL type wrapping `models.BaseGroup`. Imports `models.BaseGroup`. Disposition: deleted alongside `models.BaseGroup` in Chunk 12.
- `lingvodoc/schema/gql_group.py` — defines `Group` GraphQL type wrapping `models.Group`. Imported in `schema/query.py:213` as part of GraphQL schema registration. Same disposition: delete in Chunk 12.

## Per-file Pareto (top 30)

Aggregated across ALL pattern matches above (a single line matching multiple patterns counted multiple times — Pareto signal, not exact site count):

| File | Match-density | Notes |
|---|---:|---|
| `lingvodoc/scripts/initializedb.py` | 94 | DOMINANT — admin user + admin's groups seeded here. Chunk 12 disposition (option d) |
| `lingvodoc/views/v2/merge.py` | 78 | Role copy during merge + grant/revoke flows |
| `lingvodoc/views/v2/dictionary.py` | 63 | Role mgmt REST endpoints |
| `lingvodoc/acl.py` | 60 | check_direct + groupfinder internals — Chunk 10 cutover removes most |
| `lingvodoc/schema/query.py` | 58 | Cross-cutting permission queries; `user.groups` TODO site |
| `lingvodoc/views/v2/userrequests.py` | 54 | REST counterparts of user-request flow |
| `lingvodoc/utils/creation.py` | 54 | Dictionary creation → seed permission grants |
| `lingvodoc/scripts/dictionary_dialeqt_converter.py` | 40 | Conversion-time grants |
| `lingvodoc/views/v2/lexical_entry.py` | 36 | Permission-checked lexical entry CRUD (was missed in v1) |
| `lingvodoc/scripts/convert_five_tiers.py` | 35 | Conversion-time grants |
| `lingvodoc/utils/corpus_converter.py` | 29 | Corpus convert → seed grants |
| `lingvodoc/models.py` | 29 | Class definitions + 10 internal helper functions (`get_user_for_group` etc.) |
| `lingvodoc/schema/gql_entity.py` | 24 | Permission-checked entity ops |
| `lingvodoc/views/v2/sync.py` | 23 | Includes the raw-SQL bulk insert site |
| `lingvodoc/schema/gql_dictionaryperspective.py` | 22 | resolve_roles + grants |
| `lingvodoc/views/v2/views.py` | 21 | fix_groups + add_role + general admin |
| `lingvodoc/schema/gql_userrequest.py` | 19 | Role grant approval flow |
| `lingvodoc/schema/gql_basegroup.py` | 18 | CreateBasegroup, AddUserToBasegroup defs |
| `lingvodoc/schema/gql_lexicalentry.py` | 17 | Permission-checked lex entry GraphQL |
| `lingvodoc/views/v2/search.py` | 12 | **Was missed in v1** — search is permission-filtered |
| `lingvodoc/schema/gql_organization.py` | 11 | Org-level grants + membership |
| `lingvodoc/views/v2/organization.py` | 10 | Org REST endpoints |
| `lingvodoc/schema/gql_dictionary.py` | 10 | (Lower than expected — heavy refs already counted by `dbBaseGroup`/`dbGroup` not in this aggregate) |
| `lingvodoc/views/v2/user_and_login.py` | 8 | Login flow checks user's groups |
| `lingvodoc/views/v2/translations.py` | 8 | Translation perm checks |
| `lingvodoc/schema/gql_user.py` | 8 | User permission listing |
| `lingvodoc/views/v2/language.py` | 6 | Language ops perm checks |
| `lingvodoc/schema/gql_translationgist.py` | 6 | TG perm checks |
| `lingvodoc/schema/gql_translationatom.py` | 6 | TA perm checks |
| `lingvodoc/schema/gql_sync.py` | 4 | Sync perm checks |

(Tail: ~10 more files with 1-3 matches each.)

## Category mapping to rewrite chunks

| Category | Target chunk | Notes |
|---|---|---|
| Symbol imports (CAT 1) | Chunk 12 | Removed when classes are deleted |
| Enumeration reads — `.users` / `.groups` / `.organizations` | Chunk 9.3 | Many sites; see top-files table |
| Grant writes via constructors `BaseGroup(...)` `Group(...)` | Chunks 8 + 9 | Constructor calls = create-then-grant flow |
| Grant writes via `.append` / `.add` | Chunks 8 + 9 | Already in Chunk 8's existing inventory |
| Revocations via `.remove` | Chunks 8 + 9 | Already in Chunk 8's existing inventory |
| Class-level `BaseGroup.X` / `Group.X` filter expressions | Chunks 8 (write paths) + 10 (check paths) + 9.3 (enum paths) | Manual per-site categorization |
| Admin mutations `CreateBasegroup` / `AddUserToBasegroup` | Chunk 8 | Delete / wrapper-convert per existing plan |
| GraphQL types `gql_basegroup.py` / `gql_group.py` | Chunk 12 | Coordinate with model class deletion |
| Raw SQL on association tables | Chunks 8 + 9 | Currently 1 site at `views/v2/sync.py:276` |
| FK columns `group.base_group_id` / `subject_client_id` etc. | Chunks 8 + 9.3 | These survive when their containing query is rewritten; trapped if rewrite is incomplete |

## Known limitations of this catalog

1. **Pareto density count multi-counts lines** matching multiple patterns. Real distinct site:line count per file is lower (estimated 60-80% of density count). For exact site-by-site work-list, use `catalog_raw_v2.txt` directly.

2. **`Group` whole-word has noise**: ~3 false positives from log messages ("Group {} {} has..."), 1 from a comment, 1 from `from lingvodoc.schema.gql_group import Group`. Real count of permission-Group references is ~244, not 249. Negligible. Same applies to `BaseGroup` (lower noise).

3. **Variable name coverage incomplete**: I scanned `group`, `g`, `org`, `organization`, `user` as left-of-dot variable names. Did NOT scan: `bg`, `base`, `gr`, `usr`, `ug` (common short names), or specific patterns like `winner_group`, `new_group`, `delete_group` — these ARE captured by the loose `group\.users` (no word boundary) pattern but not by exact-match patterns like `\bgroup\.users\b`. Density count uses loose pattern.

4. **Inherently-generic attribute names** (`.users`, `.groups`, `.parent`, `.organizations`) appear in non-permission contexts (e.g., `dictionary.organizations` doesn't exist but `task.parent`, `request.user` do). Manual inspection required for each site to confirm permission relevance. The pattern counts here use entity-typed-variable names (`group.users` not `.users`) to filter most non-permission noise.

5. **Dynamic dispatch invisible to grep**: `getattr(obj, 'users')`, `query(cls_var)`, reflection-based access — not detectable statically. **This is what Chunk 9.5 (runtime poisoning verification) catches.** The two phases are complementary; neither alone is sufficient.

6. **Phase 7.9b (DB-level rename) deferred**: would catch raw SQL strings and ORM reflection paths beyond grep's reach. Lower priority because:
   - The 1 known raw SQL site (`views/v2/sync.py:276`) is already in Chunk 8's inventory.
   - SQLAlchemy reflection-based `Table(autoload_with=...)` patterns are not used in this codebase (verified via grep for `autoload`).
   - Any remaining DB-layer references would surface during runtime poisoning (9.5) or pre-prod parity sweeps (7.5).

## Next steps

1. **Chunk 8** (grant-write helper refactor) is now unblocked. Its scope is the intersection of:
   - The constructor calls (`BaseGroup(...)` × 45, `Group(...)` × 32 + `dbGroup(...)` × 5)
   - The `.append` / `.remove` patterns (already in Chunk 8 inventory)
   - The raw SQL site (1)
   - Per-site categorization of `Group.X` filter sites that are write-paths

2. **Chunk 9.3** (enumeration reads + role catalog) scope is the intersection of:
   - The `.users` / `.groups` / `.organizations` enum sites (~110 across `group.users` 83 + `group.organizations` 17 + `user.groups` 4 + `org.groups` 1 + class-level Group.X enums)
   - `resolve_roles` family in gql_dictionary, gql_dictionaryperspective, gql_holders
   - The merge role-copy (`views/v2/merge.py:172/185/335/348` paths)
   - `fix_groups` endpoint (D3: convert to no-op)

3. **Chunk 12** (committed removal) scope:
   - Drop alembic migration for the 4 tables
   - Delete model classes from `models.py`
   - Delete `gql_basegroup.py` + `gql_group.py` GraphQL types
   - `initializedb.py` per option (d) decoupling
   - Strip imports across all 24+ files (mechanical)

4. **Chunk 9.5** (runtime poisoning) — required to close the dynamic-dispatch gap that grep cannot see. This catalog provides the static baseline; 9.5 catches the residual.

5. **Phase 7.9b** can be revisited if 9.5 surfaces sites that grep didn't catch AND don't appear to be dynamic dispatch. Until then, deferred.
