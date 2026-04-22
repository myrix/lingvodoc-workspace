# Chunk 7.9 catalog — legacy permission symbol references

**Generated:** 2026-04-24 by Chunk 7.9a static site enumeration sweep.

**Status:** first-cut from Phase 7.9a (Python-level static discovery via grep + ruff + limited import smoke). Phase 7.9b (DB-level rename + ORM smoke) not yet run — pending throwaway DB clone setup.

**Method note**: The original plan called for `ruff --select=F821` to catch undefined-name references after class deletion. In practice, ruff treats `from lingvodoc.models import BaseGroup` as satisfying the name even when BaseGroup no longer exists in models.py — so ruff's F821 only flagged references WITHIN models.py itself (10 sites). References in OTHER files are invisible to ruff because the import statement short-circuits its name-resolution.

Pivoted to grep-based symbol catalog, which IS genuinely static (text-scan) and DOES find all references regardless of import chain. Same goal, different tool. The original plan description of 7.9a's mechanism is amended in commit accompanying this file.

## Source-repo branch

Produced on throwaway branch `keto-7-9-throwaway` (forked off `keto` tip `3c088167`). Branch includes model deletions in `lingvodoc/models.py`:
- `user_to_group_association` Table (lines 2011-2014) — deleted
- `organization_to_group_association` Table (lines 2016-2019) — deleted
- `BaseGroup` class (lines 2046-2052) — deleted
- `Group` class (lines 2055-2112) — deleted

Branch is ephemeral. Not to be merged. Reverted after catalog extraction.

## Script exclusion filter (path-based)

Per plan.md "Script scope":
- `lingvodoc/scripts/migrate/` — excluded
- `lingvodoc/scripts/restore_entities_fields/` — excluded
- `lingvodoc/scripts/migrate_to_keto.py` — excluded
- Alembic migrations (`**/alembic/**`) — excluded

## Summary — category counts

| Category | Count | Notes |
|---|---|---|
| Direct symbol imports (from lingvodoc.models) | 24 files | Import statements listing BaseGroup / Group / user_to_group_association / organization_to_group_association |
| Enumeration: `for user in group.users` | 14 | Dominant enum pattern (resolve_roles family + views/v2) |
| Enumeration: `for org in group.organizations` | 3 | Paired with user-enum in role-listing resolvers |
| Enumeration: `for group in user.groups` | 4 | Includes the `query.py:2238` `TODO: LOOK AT ME this is really bad` site |
| Enumeration: `for group in org.groups` | 1 | Inside `acl.py:130` legacy org-fallback |
| Grant writes: `.users.append(...)` | 25 | Mix of `Group.users.append` and `Organization.users.append` — org membership not the same as group permission |
| Grant writes: `.groups.append(...)` | 7 | User ← group (admin grants, userrequest grants) |
| Grant writes: raw SQL `user_to_group_association.insert(...)` | 1 | `views/v2/sync.py:276` — the Chunk 8 bulk case |
| Revocations: `.users.remove(...)` | 10 | Mix of group + org removals |
| Queries: `DBSession.query(BaseGroup)` | 56 | Most are basegroup LOOKUPS by (subject, action) — used everywhere check-like logic exists |
| Queries: `DBSession.query(Group)` | 65 | Group lookups by (basegroup, subject_id) — check + grant-write sites |
| Queries: `DBSession.query(dbGroup)` | 14 | Same as Group but via `dbGroup` alias in schema/gql_* files |
| Admin mutations: `CreateBasegroup` | 4 | Class + 2 registration lines + references (dead per Chunk 8 plan) |
| Admin mutations: `AddUserToBasegroup` | 4 | Class + registration + references (kept as thin wrapper per Chunk 8) |

**Total reference lines across non-excluded code: ~215 distinct site:line pairs** (raw catalog in `catalog_raw.txt`).

## By file — pareto breakdown

Top contributors by reference count:

| File | ~Refs | Dominant pattern |
|---|---|---|
| `lingvodoc/schema/gql_dictionary.py` | ~35 | Role resolution + role writes + dictionary-level permission mgmt |
| `lingvodoc/schema/gql_dictionaryperspective.py` | ~30 | Same shape at perspective level |
| `lingvodoc/schema/query.py` | ~25 | Cross-cutting permission queries; includes the `user.groups` TODO site |
| `lingvodoc/views/v2/merge.py` | ~25 | Role copy during merge; grant/revoke helpers |
| `lingvodoc/views/v2/dictionary.py` | ~20 | Role mgmt REST endpoints |
| `lingvodoc/schema/gql_userrequest.py` | ~15 | User-request grant approval flow |
| `lingvodoc/acl.py` | ~20 | check_direct + groupfinder internals |
| `lingvodoc/views/v2/userrequests.py` | ~15 | REST counterparts of userrequest flow |
| `lingvodoc/views/v2/views.py` | ~10 | fix_groups + add_role + general admin |
| `lingvodoc/utils/creation.py` | ~15 | Dictionary creation → grants seed permissions |
| `lingvodoc/schema/gql_organization.py` | ~10 | Org-level grants + membership |
| `lingvodoc/scripts/initializedb.py` | ~5 | Admin seed |
| `lingvodoc/scripts/convert_five_tiers.py` | ~5 | Conversion-time grants |
| `lingvodoc/scripts/dictionary_dialeqt_converter.py` | ~5 | Same |
| ...~15 more files with 1–5 refs each | |

Exact file:line enumeration in `catalog_raw.txt`.

## Category mapping to rewrite chunks

| Category | Target chunk |
|---|---|
| CAT 1 (imports) | Removed in Chunk 12 (with class removal) |
| CAT 2 (enumeration reads `for user in group.users`, `for group in user.groups`, etc.) | **Chunk 9.3** — rewrite to Keto read helpers |
| CAT 3 (grant writes `.users.append`, `.groups.append`) | **Chunk 8** (SQL helper refactor) + **Chunk 9** (Keto mirror) |
| CAT 3c (raw SQL insert) | **Chunk 8** `grant_user_permissions_bulk` |
| CAT 4 (revocations) | **Chunk 8** `revoke_user_permission` + **Chunk 9** Keto mirror |
| CAT 5 (queries) | Mixed — check-replacement sites go to **Chunk 10**; enumeration-read sites go to **Chunk 9.3**; lookup-only sites may disappear when the outer logic is rewritten |
| CAT 6 (admin mutations) | **Chunk 8** — delete `CreateBasegroup`, convert `AddUserToBasegroup` to thin wrapper |

## Known limitations of this catalog

1. **Ruff F821 unusable as designed**: ruff trusts `from X import Y` regardless of whether Y exists in X. Only catches unqualified references in files that don't import the symbol. In a codebase with explicit imports of legacy symbols across 24+ files, ruff's F821 catches almost nothing beyond the models.py internal references. Grep is the effective static tool here.

2. **Import-smoke cascade**: `python -c "import X"` fails on almost every submodule because `lingvodoc/__init__.py` imports `acl.py` which imports BaseGroup. Every module inherits that failure. To get per-module signal would need module-isolation (likely AST parse of imports directly, not executing Python imports). Deferred.

3. **Phase 7.9b not yet run**: DB-level rename would catch raw SQL strings and ORM reflection paths. Pending throwaway DB clone setup.

4. **`DBSession.query(BaseGroup)` and `DBSession.query(Group)` counts conflate check-paths and grant-write-paths**: these sites need manual categorization during Chunks 8/9.3/10 execution to determine which target chunk they belong to.

5. **`.users.append(` and `.users.remove(` mix group-perms and org-membership**: same method name, different semantics. Categorization per-site happens during refactor.

## Next steps

1. Revert the `keto-7-9-throwaway` branch (don't merge the model deletions).
2. Commit this catalog + `catalog_raw.txt` to the plan dir.
3. Phase 7.9b (DB-level rename) — TBD. Lower priority than starting Chunk 8 refactor now that we have a grep-based catalog that covers the same static-analysis ceiling.
4. Supplement with runtime poisoning (Chunk 9.5) after rewrites land — that catches dynamic dispatch, which grep cannot.
