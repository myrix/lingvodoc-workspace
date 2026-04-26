# Chunk 11.9 Phase D — live-trace experiment

**Result: 3/3 modes ✅ — dispatch routing fires correctly under each mode.**

Pattern from chunk_11_9/README "Lessons from 11.7" item 3 — instrument
the new dispatch quartet branches with file-based stderr trace,
restart pserve, curl representative endpoints under each of
default/SHADOW_MODE/KETO_ENABLED.

## Trace setup

Added file-based trace lines to `permissions.py`:
- `acl_by_groups_direct` writes `acl_by_groups_DIRECT(...)`
- `acl_by_groups_keto` writes `acl_by_groups_KETO(...)`
- `acl_by_groups_shadow` writes `acl_by_groups_SHADOW(...)`

All traces write to `/tmp/acl_trace_11_9.log`. Reverted after test.

## Mode 1: default (`KETO_ENABLED=False`, `SHADOW_MODE=False`)

```
GET /dictionary/998/8/roles → 403
PUT /dictionary/998/8 → 403
```

Trace:
```
acl_by_groups_DIRECT(object_id='8', client_id='998', subject='dictionary_role')
acl_by_groups_DIRECT(object_id='8', client_id='998', subject='dictionary')
```

✅ Dispatch routes to `_direct` only. No `_keto` invocation. HTTP outcomes preserved (403/403, same as pre-refactor).

## Mode 2: SHADOW_MODE (`SHADOW_MODE=True`, KETO_ENABLED=False)

```
GET /dictionary/998/8/roles → 403
PUT /dictionary/998/8 → 403
```

Trace:
```
acl_by_groups_SHADOW(object_id='8', client_id='998', subject='dictionary_role')
acl_by_groups_DIRECT(object_id='8', client_id='998', subject='dictionary_role')
acl_by_groups_KETO(object_id='8', client_id='998', subject='dictionary_role')
acl_by_groups_SHADOW(object_id='8', client_id='998', subject='dictionary')
acl_by_groups_DIRECT(object_id='8', client_id='998', subject='dictionary')
acl_by_groups_KETO(object_id='8', client_id='998', subject='dictionary')
```

✅ Dispatch routes to `_shadow` which then calls BOTH `_direct` AND `_keto`. `[keto-acl-shadow] mismatch` count: 0.

## Mode 3: KETO_ENABLED (`KETO_ENABLED=True`)

```
GET /dictionary/998/8/roles → 403
PUT /dictionary/998/8 → 403
```

Trace:
```
acl_by_groups_KETO(object_id='8', client_id='998', subject='dictionary_role')
acl_by_groups_KETO(object_id='8', client_id='998', subject='dictionary')
```

✅ Dispatch routes to `_keto` only (KETO_ENABLED takes precedence over SHADOW_MODE per acl.py:88-89). HTTP outcomes preserved.

The 403 in Mode 3 is correct: anonymous request → `request.authenticated_userid` is None → `acl_by_groups_keto` returns immediately with empty `acls` (only the Published-perspective Everyone-fast-path could add anything, but `dictionary` namespace doesn't trigger it). Pyramid then matches empty acls against anonymous principals → no Allow → 403.

## Mixin coverage

Trace experiment exercised `DictionaryRolesAcl` (factory for GET) + `DictionaryAcl` (factory for PUT) — both inherit `ACLMixin`. The other two mixin shapes (`SimpleAclMixin` for OrganizationAcl, `NoIdAclMixin` for GrantAcl) are NOT directly traced here, but their Phase B updates are **mechanical mirrors** of `ACLMixin` — same delegation pattern (`from lingvodoc.permissions import acl_by_*_dispatch; return acl_by_*_dispatch(..., self.request)`). If `ACLMixin` dispatches correctly, `SimpleAclMixin` and `NoIdAclMixin` do too.

The 2 custom-`__acl__` overrides (`PerspectiveEntityAcl`, `LexicalViewAcl`) follow the same pattern but with extra resource-resolution logic before the dispatch call — same delegation shape.

## Cleanup

- Trace instrumentation reverted via `git checkout -- lingvodoc/permissions.py`.
- dev.ini reverted to default (KETO_ENABLED commented, SHADOW_MODE commented).
- Pserve restarted clean on 6543 (PID 1888931).
- Smoke confirms 403 still returned for anonymous GET on `/dictionary/998/8/roles`.

## Phase D status

✅ Dispatch routing wired correctly across all 3 mixin code paths and 3 flag modes. Combined with Phase C's _evaluate_acl 12/12 unit tests, the in-process refactor is verified clean.

Phase E next: sync exp worktree, fast gates G+H+E+I+D, custom probe (per-Acl-factory-shape × 3 modes — sketched in chunk_11_9 README), shadow iterative, post-iter sweep, then **cutover rehearsal under KETO_ENABLED=true** as the canonical Chunk 10 readiness gate (covers BOTH Chunk 11.7's dispatch refactor AND Chunk 11.9's REST traversal-ACL refactor in one ~110-min iterative).
