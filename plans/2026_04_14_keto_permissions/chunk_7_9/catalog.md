# Chunk 7.9 catalog — legacy permission symbol references

**Generated:** 2026-04-24 by Chunk 7.9a static site enumeration sweep.
**Revision:** v3 (recursive closure via transitive propagation).

## Status of phases

| Phase | Status | Output |
|---|---|---|
| 7.9a Python-level static discovery | ✅ comprehensive (v3) | This file + `catalog_raw_v2.txt` (raw grep), per-round inventory below |
| 7.9b DB-level table-rename + dependency audit | ✅ executed 2026-04-24 | "Phase 7.9b results" section below; zero new findings, validates v3 catalog at DB layer |
| 7.9c Merge | ✅ validation-mode (no catalog-table updates needed) | This file (v3 + 7.9b section) |

## Method

**v3 = recursive closure of permission-symbol references.** Generalizes v2's "instrumented attributes" into the algorithm:

```
frontier  = { initial: BaseGroup, Group, user_to_group_association, organization_to_group_association }
explored  = {}
catalog   = []

while frontier:
    sym = frontier.pop()
    explored.add(sym)
    for each grep hit on sym:
        catalog.append((file, line, sym))
        if defines_propagative_symbol(hit):       # function, attribute, alias, decorator
            new_sym = extract_defined_symbol(hit)
            if new_sym not in explored:
                frontier.add(new_sym)
```

**"Propagative"** = at runtime, accessing/calling this symbol reaches a permission entity. Per-site judgment recorded inline. False positives are cheap (catalog noise); missed sites are expensive (rewrite blind spots). Bias toward inclusion when uncertain.

**Convergence**: Round 3 in this codebase. Round 4 callers exist (e.g., 48 GraphQL resolvers using `acl_check_by_id`) but they're leaf-level API endpoints — propagative call sites, not new propagative symbols. Catalog stops adding new search symbols at Round 3.

## Source-repo branch

Throwaway branch `keto-7-9-throwaway` (forked off `keto` 3c088167); model deletions in `models.py`. Not merged. Reverted.

## Script exclusion filter

Per plan.md "Script scope": `lingvodoc/scripts/migrate/`, `lingvodoc/scripts/restore_entities_fields/`, `lingvodoc/scripts/migrate_to_keto.py`, `**/alembic/**`.

---

## Round 0 — initial symbols (4)

The original permission entities defined in `models.py`.

| Symbol | Refs | Location |
|---|---:|---|
| `BaseGroup` | 221 (whole-word) | `models.py:2046` (deleted in throwaway) |
| `Group` | 249 (~244 after noise filter) | `models.py:2055` |
| `user_to_group_association` | 60 | `models.py:2011` |
| `organization_to_group_association` | 16 | `models.py:2016` |

Aliases (same objects, different import-time names):
| Alias | Refs | Source |
|---|---:|---|
| `dbBaseGroup` | 67 | `BaseGroup as dbBaseGroup` |
| `dbGroup` | 73 | `Group as dbGroup` |

---

## Round 1 — instrumented attributes (10 derived symbols)

From the SQLAlchemy `relationship(...)` declarations in `models.py`:

```python
# Group ↔ User    via user_to_group_association
Group.users          # forward
User.groups          # backref

# Group ↔ Organization    via organization_to_group_association
Group.organizations  # forward
Organization.groups  # backref

# BaseGroup ↔ Group    direct
BaseGroup.groups     # forward
Group.BaseGroup      # backref (CamelCase)

# Group.parent ↔ BaseGroup.group    secondary
Group.parent
BaseGroup.group
```

Plus accessing the FK columns and other state attributes:
- `group.base_group_id`, `group.subject_client_id`, `group.subject_object_id`, `group.subject_override`

| Pattern | Sites | Propagative judgment |
|---|---:|---|
| `group\.users` (loose: `*_group.users`) | 83 | Y — every access materially reaches `user_to_group_association` |
| `group\.organizations` | 17 | Y — same, via `organization_to_group_association` |
| `group\.BaseGroup` | 2 | Y — backref to BaseGroup row |
| `group\.parent` | 10 | Y — via Group.parent relationship |
| `group\.base_group_id` | 3 | Y — FK column = legacy schema |
| `group\.subject_client_id` | 11 | Y — column on legacy table |
| `group\.subject_object_id` | 11 | Y |
| `group\.subject_override` | 15 | Y — wildcard flag, schema-coupled |
| `\buser\.groups\b` | 4 | Y — backref to Group |
| `\borg\.groups\b` | 1 | Y — same |
| `\borganization\.groups\b` | 0 | (no var-name match; covered by org.groups) |

ORM loader strings (only one match):
| Pattern | Sites | Propagative |
|---|---:|---|
| `joinedload('BaseGroup')` | 1 (`acl.py:89`) | Y |
| All other `joinedload`/`selectinload` permission relations | 0 | — |

---

## Round 2 — helper functions / wrappers / GraphQL types (28 derived symbols)

Functions whose body materially propagates to Round 0 or Round 1 entities. Each is a named symbol; deleting the entity definition would force rewriting these.

### In `lingvodoc/acl.py`

| Symbol | Sig / Line | Refs | Propagative judgment |
|---|---|---:|---|
| `groupfinder` | `(client_id, request, factory, subject)` `:47` | 4 | Y — used by Pyramid auth callback |
| `check` | `(client_id, request, action, subject, subject_id)` `:150` | (skipped — name too generic to grep usefully; counted via callers of dispatcher) | Y — the legacy umbrella |
| `check_direct` | `(...)` `:192` | 5 | Y — the legacy direct-DB check |
| `check_keto` | `(...)` `:410` | 4 | Y — the new Keto check (in scope as part of migration) |
| `get_effective_client_id` | `:36` | (~10 sites; some non-permission-related uses) | Mostly N — handles delegated auth, only borderline propagative |

### In `lingvodoc/models.py` (module-level helpers below the class definitions)

| Symbol | Line | Refs | Propagative |
|---|---|---:|---|
| `acl_by_groups` | `:2389` | 7 | Y |
| `acl_by_groups_single_id` | `:2414` | 4 | Y |
| `acl_by_subject_override` | `:2433` | 2 | Y |

### In `lingvodoc/utils/creation.py`

| Symbol | Line | Refs | Propagative |
|---|---|---:|---|
| `add_user_to_group` | `:74` | 41 (in 14 files) | Y — primary grant helper |
| `edit_role` | `:873` | 16 (in 5 files) | Y — secondary grant/revoke helper |
| `create_dbperspective` | `:~195` | 0 (leaf) | N — writer site (dual-write after Chunk 8 amendment `620a1075`); default-basegroup loop + `add_user_to_group` for creator/attached/owner. Cataloged retroactively after Chunk 11 shadow window surfaced its pre-amendment direct-SQL-only assignment. |
| `create_dbdictionary` | `:~245` | 0 (leaf) | N — writer site (dual-write after Chunk 8 amendment `620a1075`); same shape as `create_dbperspective`. |
| `create_dblanguage` | `:~365` | 0 (leaf) | N — writer site; already dual-writes via `add_user_to_group` (has since Chunk 8). |
| `create_gists_with_atoms` | `:~825` | 0 (leaf) | N — writer site; already dual-writes via `add_user_to_group`. |

### In `lingvodoc/schema/query.py`

| Symbol | Line | Refs | Propagative |
|---|---|---:|---|
| `Context.acl_check_if` | `:9366` | 11 (across 7 files) | Y — cache wrapper for check_direct, the actual hot path |
| `Context.acl_check` | `:9405` | 37 (37 `.acl_check` matches) | Y — non-cached variant |
| `Context.acl_check_with_id_if` | `:9428` | 1 | Y |
| `resolve_get_user_groups` | `:1647` | 1 (resolver) | Y — enumeration read |
| `resolve_basegroup` | `:2625` | 1 | Y — single-entity read |
| `resolve_group` | `:2635` | 1 | Y — same |
| `resolve_all_basegroups` | `:4086` | 1 | Y — admin enumeration |

### In `lingvodoc/schema/gql_dictionaryperspective.py`

| Symbol | Line | Refs | Propagative |
|---|---|---:|---|
| `Perspective.resolve_roles` | `:1628` | 0 (resolver) | Y — enumeration output |

### In `lingvodoc/schema/gql_basegroup.py` + `gql_group.py` (GraphQL type files)

| Symbol | Line | Disposition |
|---|---|---|
| `gql_basegroup.BaseGroup` (Graphene type wrapping `dbBaseGroup`) | `:22` | Y — propagative (GraphQL output type for permission entity); deleted in Chunk 12 |
| `gql_basegroup.CreateBasegroup` (mutation) | `:80` | Y — already in Chunk 8 deletion list |
| `gql_basegroup.AddUserToBasegroup` (mutation) | `:133` | Y — already in Chunk 8 thin-wrapper conversion list |
| `gql_group.Group` (Graphene type wrapping `dbGroup`) | `:11` | Y — same disposition as gql_basegroup.BaseGroup |

### In `lingvodoc/views/v2/views.py`

| Symbol | Line | Refs | Disposition |
|---|---|---:|---|
| `fix_groups` (REST view) | `:210` | (route only) | Y — D3: convert to Keto-equivalent no-op |
| `add_role` (helper, deletion candidate) | `:280` | (verify zero callers) | Y — Chunk 8 deletion candidate |

### In `lingvodoc/views/v2/dictionary.py`

| Symbol | Line | Disposition |
|---|---|---|
| `view_dictionary_roles` | `:760` | Y — enumeration read; Chunk 9.3 |
| `edit_dictionary_roles` | `:793` | Y — write path (locks `user_to_group_association`!); Chunk 8/9 |

### In `lingvodoc/views/v2/sync.py`

| Symbol | Line | Disposition |
|---|---|---|
| `basic_tables_content` | `:98` | Y — uses BaseGroup as one of the synced tables; sync layer must adapt or skip permission tables |
| `diff_group_server` | `:363` | Y — sync diff for groups; same as above |

### In `lingvodoc/utils/corpus_converter.py`

| Symbol | Line | Refs | Propagative |
|---|---|---:|---|
| `check_perspective_perm` | `:279` | (file-local) | Y |
| `check_dictionary_perm` | `:292` | (file-local) | Y |

### Same shape in conversion scripts (in scope, not excluded)

- `lingvodoc/scripts/convert_five_tiers.py:315 check_perspective_perm`, `:328 check_dictionary_perm`
- `lingvodoc/scripts/dictionary_dialeqt_converter.py:599 check_perspective_perm`, `:613 check_dictionary_perm`

All Y propagative; each keeps its own grant-write paths via direct ORM (per Chunk 8 plan note: not refactored via helpers, but Keto-aware paths added at call-site level).

---

## Round 3 — decorators / second-order wrappers (2 derived symbols)

### `acl_check_by_id` decorator

- Defined: `lingvodoc/schema/gql_holders.py:81`
- Body: wraps `info.context.acl_check_if(action, subject, kwargs.get(id_key))`
- Refs: **48** (across the codebase)
- Propagative: Y — every decorated resolver has a permission-check side effect via `acl_check_if`

48 sites use this decorator. Each is a propagative call site (the resolver materially uses permissions at runtime), but the resolver itself is NOT a new propagative symbol — it's a leaf-level API endpoint.

### `fetch_object` decorator (with ACL parameters)

- Defined: `lingvodoc/schema/gql_holders.py:537`
- Body: when called as `@fetch_object(ACLSubject=..., ACLKey='id')`, internally calls `context.acl_check('view', ACLSubject, cls.id)`
- Total `fetch_object` refs: **130**
- ACL-using subset: **3** (`fetch_object.*ACLSubject`)
- Propagative: Y for the 3 ACL-using sites; N for the other 127 (used purely as attribute fetcher, no permission interaction)

**Per-site judgment matters here**: most `fetch_object` uses are NOT propagative. Only the 3 sites with `ACLSubject` parameters need rewriting under Chunk 9.3 / Chunk 10.

---

## Round 4 — convergence point

Round 4 would be the callers of Round 3 symbols. For `acl_check_by_id`: 48 GraphQL resolver methods. Each is a propagative *call site* (materially uses permissions at runtime via the decorator) but **not a new propagative symbol** — they're business logic, not permission helpers.

Round 4 sites are catalogued as call sites in Round 3's "48 references", but the resolver names themselves are NOT added to the search frontier. Convergence reached.

If a future inspection finds a Round 4 caller that DOES define another propagative wrapper (e.g., a higher-level decorator that wraps several `acl_check_by_id`-decorated resolvers), that would extend to Round 5. Spot-check: grep for `@acl_check_by_id` in same file as another `def` whose body delegates to ACL — none found in this codebase.

---

## Per-file Pareto (top 30, density-based)

Aggregated across ALL pattern matches above (a single line matching multiple patterns counted multiple times — Pareto signal, not exact site count). Numbers in *italics* increased from v2 due to adding Round 2/3 symbols.

| File | Match-density | Notes |
|---|---:|---|
| `lingvodoc/scripts/initializedb.py` | 94 | DOMINANT — admin user + admin's groups seeded here. Chunk 12 disposition (option d) |
| `lingvodoc/views/v2/merge.py` | 78 | Role copy during merge + grant/revoke flows |
| `lingvodoc/views/v2/dictionary.py` | 63 | Role mgmt REST endpoints |
| `lingvodoc/acl.py` | 60 | check_direct + groupfinder internals — Chunk 10 cutover removes most |
| `lingvodoc/schema/query.py` | 58 *(+ 11 Round-2 acl_check_if callers)* | Cross-cutting permission queries |
| `lingvodoc/views/v2/userrequests.py` | 54 | REST counterparts of user-request flow |
| `lingvodoc/utils/creation.py` | 54 *(+ 41 add_user_to_group + 16 edit_role)* | Dictionary creation seeds grants; central grant helper definitions |
| `lingvodoc/scripts/dictionary_dialeqt_converter.py` | 40 | Conversion-time grants (in scope per "Script scope") |
| `lingvodoc/views/v2/lexical_entry.py` | 36 | Permission-checked lex entry CRUD |
| `lingvodoc/scripts/convert_five_tiers.py` | 35 | Conversion-time grants (in scope) |
| `lingvodoc/utils/corpus_converter.py` | 29 | Corpus convert → seed grants |
| `lingvodoc/models.py` | 29 | Class definitions + module-level acl_by_groups family |
| `lingvodoc/schema/gql_entity.py` | 24 *(via acl_check_by_id)* | Permission-checked entity ops |
| `lingvodoc/views/v2/sync.py` | 23 | Includes the raw-SQL bulk insert site |
| `lingvodoc/schema/gql_dictionaryperspective.py` | 22 *(+ resolve_roles + edit_role callers)* | resolve_roles + grants |
| `lingvodoc/views/v2/views.py` | 21 | fix_groups + add_role + general admin |
| `lingvodoc/schema/gql_userrequest.py` | 19 | Role grant approval flow |
| `lingvodoc/schema/gql_basegroup.py` | 18 *(+ Round-2 type defs)* | Type wrapping + admin mutations |
| `lingvodoc/schema/gql_lexicalentry.py` | 17 *(via acl_check_by_id)* | Permission-checked lex entry GraphQL |
| `lingvodoc/schema/gql_holders.py` | (Round-2 decorators here) | Defines acl_check_by_id (48 callers) + fetch_object (3 ACL sites) |
| `lingvodoc/views/v2/search.py` | 12 | Permission-filtered search |
| `lingvodoc/schema/gql_organization.py` | 11 *(+ add_user_to_group callers)* | Org-level grants + membership |
| `lingvodoc/views/v2/organization.py` | 10 *(+ 3 add_user_to_group callers)* | Org REST endpoints |
| `lingvodoc/schema/gql_dictionary.py` | 10 *(+ add_user_to_group + edit_role callers)* | Permission management |
| `lingvodoc/schema/gql_user.py` | 8 *(+ 1 add_user_to_group)* | User permission listing |
| `lingvodoc/views/v2/user_and_login.py` | 8 *(+ 1 add_user_to_group)* | Login flow checks user's groups |
| `lingvodoc/views/v2/translations.py` | 8 *(+ 1 add_user_to_group)* | Translation perm checks |
| `lingvodoc/schema/gql_translationgist.py` | 6 *(+ 1 add_user_to_group)* | TG perm checks |
| `lingvodoc/schema/gql_translationatom.py` | 6 *(+ 1 add_user_to_group)* | TA perm checks |
| `lingvodoc/schema/gql_sync.py` | 4 | Sync perm checks |

(Tail: ~15 more files with 1-3 matches each.)

---

## Category mapping to rewrite chunks

| Category | Symbol examples | Target chunk |
|---|---|---|
| Round 0 imports | `from lingvodoc.models import BaseGroup, Group, ...` | Chunk 12 (mechanical removal alongside class deletion) |
| Round 0 class refs | `dbBaseGroup`, `BaseGroup.subject == ...`, `Group.subject_client_id == ...` | Chunk 8 (write paths) + Chunk 9.3 (enum paths) + Chunk 10 (check paths) — per-site routing |
| Round 0 constructors | `BaseGroup(...)`, `Group(...)` (45 + 32 sites) | Chunks 8 + 9 (grant-write paths) + Chunk 12 (deletion in models.py) |
| Round 1 instrumented attrs (enum) | `group.users`, `user.groups`, `group.organizations`, `org.groups` | Chunk 9.3 (enumeration reads → Keto list helpers) |
| Round 1 instrumented attrs (write) | `group.users.append(...)`, `group.users.remove(...)` | Chunks 8 + 9 |
| Round 1 columns | `group.subject_*`, `group.subject_override` | Chunk 9.3 (rewritten when surrounding code is rewritten) |
| Round 2 acl helpers | `check_direct`, `acl_by_groups`, `Context.acl_check_if`, `Context.acl_check` | Chunk 10 cutover (sites → `check_keto`) + Chunk 12 (delete check_direct etc.) |
| Round 2 grant helpers | `add_user_to_group`, `edit_role` | Chunk 8 (merge into new helpers) + Chunk 9 (Keto mirror) |
| Round 2 GraphQL types | `gql_basegroup.BaseGroup`, `gql_group.Group` types | Chunk 12 (delete with model deletion) — frontend dependency check needed |
| Round 2 enum/admin sites | `view_dictionary_roles`, `resolve_roles`, `resolve_all_basegroups`, `fix_groups` | Chunk 9.3 (rewrite to Keto reads) + D3 (`fix_groups` no-op) |
| Round 2 conversion-script helpers | `check_perspective_perm`, `check_dictionary_perm` | Chunks 8 + 9 — direct ORM with Keto-aware additions per script-exclusion note |
| Round 2 admin mutations | `CreateBasegroup`, `AddUserToBasegroup` | Chunk 8 (delete + thin-wrapper) |
| Round 3 decorators | `acl_check_by_id` (48 sites), `fetch_object(ACLSubject=...)` (3 sites) | Chunk 10 (decorator body switches to `check_keto`); 48 + 3 leaf sites unchanged |
| Round 4 leaf resolvers | 48 `@acl_check_by_id`-decorated GraphQL resolvers | No rewrite — the decorator change covers them |

---

## Known limitations

1. **Pareto density count multi-counts** lines matching multiple patterns. Real distinct site:line count per file is lower (estimated 60-80% of density count). For exact site-by-site work-list, use `catalog_raw_v2.txt`.

2. **`Group` whole-word has noise**: ~3 false positives (log message strings) + 1 from `from lingvodoc.schema.gql_group import Group`. Negligible.

3. **Variable name coverage incomplete**: scanned `group`, `g`, `org`, `organization`, `user` as left-of-dot variable names. Did not exhaustively scan: `bg`, `base`, `gr`, `usr`, `ug` (less common). Loose pattern (no word boundary) catches `new_group`, `winner_group`, etc.

4. **Inherently-generic attribute names** (`.users`, `.groups`, `.parent`, `.organizations`): patterns counted here use entity-typed-variable names (`group.users`, not `.users`) to filter most non-permission noise. Some sites with renamed variables (e.g., `for u in members:` where members was bound from `g.users`) escape grep.

5. **Dynamic dispatch invisible to grep**: `getattr(obj, 'users')`, `query(cls_var)`, reflection-based access — not detectable statically. **This is what Chunk 9.5 (runtime poisoning verification) catches.** Static catalog provides baseline; runtime poisoning catches the residual.

6. **Phase 7.9b (DB-level rename) deferred**: would catch raw SQL strings and ORM reflection paths beyond grep's reach. Lower priority because:
   - The 1 known raw SQL site (`views/v2/sync.py:276`) is already in Chunk 8's inventory.
   - SQLAlchemy reflection-based `Table(autoload_with=...)` patterns are not used in this codebase (verified).
   - Any remaining DB-layer references would surface during runtime poisoning (9.5) or pre-prod parity sweeps (7.5).

7. **Round 4+ leaf sites not enumerated as new symbols**, only as call sites of Round 3 decorators. Each acl_check_by_id-decorated resolver is propagative-at-runtime but is rewritten "for free" when the decorator body changes (Chunk 10). If finer-grained per-resolver tracking is needed, expand from the `catalog_raw_v2.txt` lines for `acl_check_by_id`.

8. **Round 2 Context.acl_check** is grepped via `.acl_check` pattern (37 sites); some matches may be method-call-on-other-context instances of an unrelated `acl_check` method (verified spot-check: all 37 are Pyramid request-context Context.acl_check). Borderline-noise risk acknowledged but not material.

## Frontier exhaustion check

Symbols added to frontier across all rounds:

- Round 0: 4 (BaseGroup, Group, user_to_group_association, organization_to_group_association)
- Round 0 aliases: 2 (dbBaseGroup, dbGroup)
- Round 1: 11 (instrumented attributes from `relationship(...)` lines + FK columns)
- Round 2: 28 (acl helpers, grant helpers, query.py acl_check methods, GraphQL type wrappers, view-function helpers, conversion-script helpers)
- Round 3: 2 (acl_check_by_id, fetch_object's ACL variant)

**Total: ~47 propagative symbols**, producing ~600+ raw site:line references (per-symbol counts above; Pareto density inflates due to multi-counting).

Frontier is empty after Round 3 inspection. No new symbols added on a probe of Round 4 candidates (resolver methods).

## Next steps

1. **Chunk 8** (grant-write helper refactor) is now exhaustively-informed. Its scope is the union of:
   - Round 0 constructor-call sites (`BaseGroup(...)` × 45, `Group(...)` × 32)
   - Round 1 write-direction instrumented attrs (`.users.append`, `.users.remove`, `.groups.append`)
   - Round 1 raw SQL site (1)
   - Round 2 grant helpers (`add_user_to_group`, `edit_role`) — 41 + 16 = 57 sites — NEW v3 finding
   - Round 2 conversion-script helpers (`check_perspective_perm`, `check_dictionary_perm` × 3 files) — leave as direct ORM with added Keto calls

2. **Chunk 9.3** (enumeration reads + role catalog) scope:
   - Round 1 read-direction instrumented attrs (`.users` enum, `.groups` enum, `.organizations` enum)
   - Round 2 enum/admin sites (`view_dictionary_roles`, `resolve_roles` family, `resolve_all_basegroups`, `Context.acl_check_with_id_if`)
   - D3: `fix_groups` no-op conversion

3. **Chunk 10** (cutover) scope:
   - Round 2 acl helpers' callers (`check_direct` 5 sites, `Context.acl_check` 37 sites, `Context.acl_check_if` 11 sites, `acl_by_groups` 7 sites)
   - Round 3 decorator body change (`acl_check_by_id`) — 48 leaf resolvers automatically covered
   - 3 specific `fetch_object(ACLSubject=...)` sites need separate inspection

4. **Chunk 12** (committed removal):
   - Drop alembic migration for the 4 tables
   - Delete model classes from `models.py` + module-level `acl_by_groups` family
   - Delete `gql_basegroup.py` + `gql_group.py` GraphQL type files
   - Strip Round 0 imports across all 24+ files (mechanical)
   - `initializedb.py` per option (d) decoupling

5. **Chunk 9.5** (runtime poisoning) — closes the dynamic-dispatch gap that grep cannot see. v3 catalog is the static ceiling; 9.5 catches the residual.

6. **Phase 7.9b** can be revisited if 9.5 surfaces sites that grep didn't catch AND don't appear to be dynamic dispatch. Until then, deferred.

---

## Phase 7.9b results (executed 2026-04-24)

Ran the DB-level static-enumeration phase on a throwaway `lingvodoc_keto_7_9b` DB (dump+restore from `lingvodoc`, separate from shared DB to avoid disturbing iterative tests + pserve). Background task `b1pmt1en0`. Restore 407s; rename + grep <1s.

### Dependency-audit results (Postgres pre-rename enumeration)

**External foreign keys referencing the 4 legacy tables**: 1 (all intra-group)

| Constraint | In table | References |
|---|---|---|
| `group_base_group_id_fkey` | `group` | `basegroup` |

**Views referencing the 4 tables**: 0
**Triggers on the 4 tables**: 0

**Post-rename `\d` sanity**:
- `basegroup_OLD_PRE_KETO`: referenced by `group_OLD_PRE_KETO` only (the intra-group FK moved with the rename as expected).
- `group_OLD_PRE_KETO`: 
  - references `basegroup_OLD_PRE_KETO` (intra-group, as above)
  - references `objecttoc(client_id, object_id)` via `group_subject_id_fkey` — this is a Group→objecttoc reference; an FK FROM the legacy table TO the main-DB table. Dropping `group` removes this FK cleanly; `objecttoc` is untouched.
  - referenced by `user_to_group_association_OLD_PRE_KETO` + `organization_to_group_association_OLD_PRE_KETO` (intra-group).

### Raw SQL string grep results

**Count: 0 hits.**

Patterns exercised (scope: non-excluded `lingvodoc/**/*.py`):
- `FROM\s+basegroup`, `INTO\s+basegroup`, `UPDATE\s+basegroup`
- `FROM\s+user_to_group_association`, `INTO\s+...`, `UPDATE\s+...`
- `FROM\s+organization_to_group_association`, `INTO\s+...`, `UPDATE\s+...`
- `FROM\s+"group"`, `INTO\s+"group"`, `UPDATE\s+"group"`

No raw SQL string references exist in backend code.

### Validation of v3 catalog claims

7.9b result **validates** the v3 catalog's implicit claim that grep-level Python-layer discovery covered the DB layer too:

1. ✅ No external (non-legacy) table references legacy tables via FK. Chunk 12's `DROP TABLE ... CASCADE` alembic migration has no external dependents to fail on.
2. ✅ No views or triggers depend on legacy tables. Chunk 12 drop is side-effect-free at the DB-object-graph level.
3. ✅ No raw SQL strings referencing legacy tables anywhere in backend. The 1 raw-SQL site already in Chunk 8's inventory (`views/v2/sync.py:276` `user_to_group_association.insert().values(...)`) uses Python ORM-level reference, not a string; grep correctly caught it via the Python symbol scan. No separate "raw SQL via string" category exists.

### No new sites added to the catalog

All 4 categories from v3 remain authoritative. No per-category count changes.

### DB cleanup

Throwaway DB `lingvodoc_keto_7_9b` can be dropped after this commit lands. Manual cleanup: `psql -U postgres -c 'DROP DATABASE lingvodoc_keto_7_9b'`.

### Phase 7.9c verdict

**Zero new findings → validation mode**. The v3 catalog stands as Phase 7.9c's output, with this Phase 7.9b section as annotation "validated at DB layer, no residual sites."

## Dynamic findings appendix — post-7.9 retroactive additions

Catalog amendments made AFTER initial 7.9 close, as runtime signals
(Chunk 9.5 poison_log) and shadow-window testing (Chunk 11) surfaced
sites the static enumeration didn't categorize:

### 2026-04-23 — creation.py writer sites

Surfaced by: Chunk 11 shadow-window iterative (76
`[keto-shadow] direct=True keto=False` mismatches) + Chunk 9.5
analyzer re-run with the (file, symbol) filter fix (lingvodoc subrepo
`5638907e`). Added to `### In lingvodoc/utils/creation.py` table above:

- `create_dbperspective` (~:195) — writer; fixed in `620a1075`.
- `create_dbdictionary` (~:245) — writer; fixed in `620a1075`.
- `create_dblanguage` (~:365) — writer; already OK (uses `add_user_to_group`).
- `create_gists_with_atoms` (~:825) — writer; already OK.

**Lesson**: the original 7.9 pass catalogued propagative helpers
(`add_user_to_group`, `edit_role`) but not the per-file writer
functions that CALL those helpers (or that do their own direct
writes). File-level basename matching in the Chunk 9.5 analyzer
suppressed the non-cataloged writer sites when the file was
already present in the catalog for some helper. Fix: analyzer now
filters by (file, symbol) pair; catalog amendment pattern (this
appendix) captures future analogous finds.
