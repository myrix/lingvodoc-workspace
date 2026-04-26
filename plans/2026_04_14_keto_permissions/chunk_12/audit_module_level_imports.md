# Module-level imports audit (Keto-touched files)

Captured 2026-04-26 as part of the Chunk 12 methodology discussion. The
general principle (prefer module-level imports in dynamic-binding
languages unless you genuinely need to break a circular import) is in
global memory: `~/.claude/memory/feedback_dynamic_lang_static_analysis.md`.

This audit scopes the principle to files touched by Keto-branch
commits (43 files; the change-set for Chunks 1-12).

## Method

Used Python `ast` to walk every module touched by Chunk 12 commits and
count `ImportFrom` / `Import` statements nested inside `FunctionDef` /
`AsyncFunctionDef` / `ClassDef` bodies (i.e. NOT at module scope).

## Findings

| Metric | Count |
|---|---|
| Files audited | 43 |
| Files with at least one body-level import | 33 |
| Total body-level imports | 166 |
| Average body-imports per affected file | ~5 |

### By source category

| Category | Count | Disposition |
|---|---|---|
| `lingvodoc.*` (internal modules) | 151 | Most are necessary — break circular deps between models/permissions/schema/views. Refactoring requires restructuring the module dependency graph (multi-day; out of scope). |
| Plain `import X` of stdlib (time, errno, traceback, collections) | 8 | Safely hoistable. |
| Other third-party (passlib, requests, sqlalchemy aliases) | 5 | Mostly safely hoistable. |
| Framework (pyramid.config) | 2 | Re-imports of names already at module level — likely just dead duplication. |

### Top files by body-import count

```
20  lingvodoc/schema/query.py
18  lingvodoc/schema/gql_dictionary.py
12  lingvodoc/schema/gql_dictionaryperspective.py
11  lingvodoc/views/v2/dictionary.py
10  lingvodoc/models.py
10  lingvodoc/schema/gql_userrequest.py
 9  lingvodoc/scripts/initializedb.py
 8  lingvodoc/utils/creation.py
 7  lingvodoc/views/v2/userrequests.py
 5  lingvodoc/views/v2/user_and_login.py
```

Concentration in schema + views matches expected pattern (these import
`permissions` lazily to avoid pulling models→permissions→models cycles).

### Specific safely-hoistable body-imports identified

15 non-internal body-imports across 8 files:

```
lingvodoc/__init__.py:875                     from pyramid.config import Configurator        # likely duplicate of module-level
lingvodoc/scripts/desktop_sync.py:193         import errno
lingvodoc/scripts/initializedb.py:196,508     import traceback                               # 2 sites
lingvodoc/utils/creation.py:714               import errno
lingvodoc/views/v2/dictionary.py:1310         from sqlalchemy import _tuple_, _literal       # sqlalchemy already imported
lingvodoc/views/v2/user_and_login.py:378      import requests
lingvodoc/views/v2/user_and_login.py:687      from passlib.hash import bcrypt
lingvodoc/views/v2/views.py:316               import collections
lingvodoc/schema/gql_dictionary.py:513        import time                                    # 2 sites
lingvodoc/schema/gql_dictionary.py:554,715    from gql_language import ...                   # circular — LEAVE; gql_language imports gql_dictionary
```

Net: 12-13 hoists are safe + cosmetic. Total improvement is small —
scattered across 7 files, no shared infrastructure benefit.

## Decision: defer to post-Chunk-12 cleanup chunk

**Not refactoring in this session.** Reasoning:

1. **Cost-benefit poor**: cosmetic improvement. No bug surface reduction, no
   correctness gain. Pyflakes-on-every-edit (the new methodology) catches the
   bug class that motivated this discussion regardless of import location.
2. **Mid-iterative invalidation**: the final-verification iterative is running.
   Code changes mid-flight invalidate the test target.
3. **151 lingvodoc-internal body-imports are out of scope**: refactoring those
   requires restructuring the module dependency graph (multi-day; introduces
   new circular-dep risks). Worth a dedicated chunk later if anyone takes
   it on.

Recommended follow-up chunk (post-Chunk-12):
- **Cleanup pass — chunk N**: hoist the 12-13 safely-hoistable body-imports
  (cost: ~30 min). Address the 333 unused-imports flagged by pyflakes
  across the same change-set (cost: ~2-3 hr; mostly delete-an-import
  per file). Address the 16 redefinitions (cost: <1 hr; mechanical).
  Total ~3-4 hr for non-circular-break import-cleanup. Internal
  body-import audit (the 151 lingvodoc-internal) is a separate larger
  effort not required for correctness.

## Future references

- Pyflakes on every commit will surface body-imports that become unused
  after refactor (the unused-import bug class). The lingvodoc-internal
  body-import count won't shrink without active restructuring, but
  cruft accumulation will be limited.
- For the dependency-graph restructure (the way to actually shrink the
  151 internal body-imports), tools like `pydeps` or `pyan3` produce
  visual import graphs. Useful starting point if anyone takes on that
  cleanup chunk.
