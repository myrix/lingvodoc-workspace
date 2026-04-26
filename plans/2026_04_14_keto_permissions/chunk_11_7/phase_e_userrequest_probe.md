# Chunk 11.7 Phase E — userrequest accept-handler probe

**Result: 3/3 PASS** (default + shadow + keto modes).

## Why a custom probe

The selenium iterative test suite has **zero coverage** of the
`accept_userrequest` flow that drives the Phase D refactored handlers
(see phase_e_fast_gates.md "Test-coverage audit"). The `test_grants.py`
+ `test_grants_user_submenu.py` only verify static grants-page labels
— they don't fabricate a UserRequest or invoke
`accept_userrequest`.

Without this probe, the Phase D refactor (read role_tuples → dispatch
via `grant_user_permission_from_role_tuple`) would land into Chunk 10
production cutover untested at runtime.

## Probe design

Located at `phase_e_userrequest_probe.py` next to this doc.

Mimics the handler's accept-loop:

```python
for rt in grant.additional_metadata['role_tuples']:
    grant_user_permission_from_role_tuple(user, rt)
```

against a real Grant + non-owner User on `lingvodoc_exp`. Snapshots
SQL + Keto state pre/post, asserts expected deltas, rolls back SQL +
revokes Keto tuples written. Net state: zero permanent changes.

Tested under three flag modes per [acl.py](../../../lingvodoc/lingvodoc/acl.py)
precedence rules:
1. **default** (KETO_ENABLED=False, SHADOW_MODE=False) → SQL only
2. **shadow** (SHADOW_MODE=True) → SQL + Keto
3. **keto** (KETO_ENABLED=True) → Keto only (Chunk 10 cutover preview)

Test fixtures (lingvodoc_exp data):
- `Grant.id=1` — smallest grant with role_tuples populated post-Alembic-A
  (172 role_tuples; owners=[5])
- `User.id=6` — neamelina, not in grant 1's owners, has some pre-existing
  permissions (727 sql_groups before test)

## Run output (2026-04-26 00:21 UTC, exp stack PID 1826679)

| Mode | role_tuples | sql_added | keto_missing_after | result |
|---|---|---|---|---|
| default | 172 | 124 | 124 | **PASS** |
| shadow | 172 | 124 | 0 | **PASS** |
| keto | 172 | 0 | 0 | **PASS** |

Full log: `phase_e_userrequest_probe.log`.

### Interpretation

- **172 role_tuples → 124 SQL inserts**: user 6 (neamelina) already has
  some of those Group memberships from prior data. `grant_direct`
  idempotently skips already-present memberships. Net 124 new SQL
  rows. Expected behavior.
- **default mode keto_missing=124**: dispatch routes to `grant_direct`,
  no Keto writes. The 124 missing entries match the 124 SQL inserts —
  user 6 doesn't have those Keto perms, but we didn't expect to add
  them in default mode. Expected.
- **shadow mode keto_missing=0**: all 172 expected Keto perms present
  post-dispatch (mix of newly-written + pre-existing from prior dual-
  write runs). Expected.
- **keto mode sql_added=0**: dispatch routes to `grant_keto`, no SQL
  writes. Expected (Chunk 10 cutover preview).
- **keto mode keto_missing=0**: all 172 expected Keto perms present.
  Expected.

### What this verifies

- **Read path**: `grant.additional_metadata['role_tuples']` is iterated
  correctly (172 entries enumerated).
- **Tuple resolution**: `grant_user_permission_from_role_tuple` resolves
  every triple to a valid `(basegroup, subject_id)` and dispatches —
  zero failures across 172 × 3 modes = 516 dispatch calls.
- **Per-mode correctness**:
  - default: SQL writes happen, no Keto
  - shadow: both happen
  - keto: only Keto happens
- **Cleanup**: rollback + Keto-tuple revocation works; lingvodoc_exp
  state is restored after the probe runs.

### What this does NOT verify

- The full GraphQL `accept_userrequest` mutation wrapping (auth,
  request body parsing, response serialization). The probe bypasses
  those layers and calls the inner dispatch directly. This is
  intentional — the GraphQL layer was untouched in Phase D; only the
  inner handler logic changed.
- The `add_dict_to_grant` accept branch (different code path; dual-
  writes BOTH `roles` AND `role_tuples`). Could be added as a future
  probe extension if needed; current data + selenium tests don't
  drive it either, so coverage gap is symmetric.
- Real-time concurrent access. The probe runs sequentially.

## Status

Phase E userrequest-handler verification: **PASS**. Combined with the
fast/thorough gates (G+H+E+I+D+C all 0 failures), Phase E pre-iterative
verification is complete.

Remaining Phase E items: shadow iterative (~2h, full 397-test run for
regression coverage of Phase A + B sites + general regression
detection) and cutover rehearsal iterative (~2h).
