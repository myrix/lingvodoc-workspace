# Chunk 11.9 — REST traversal-ACL Keto-ization

Site-by-site work plan for the chunk that closes the **REST permission
gap** discovered by the 2026-04-25 audit experiment: the legacy
traversal-ACL chain (`acl_by_*` + ACL-mixin `__acl__` + Acl factory
classes wired to `ACLAuthorizationPolicy`) is load-bearing for ~50 REST
routes with `permission='X'` decorators. Without this chunk, Chunk 12
alembic drop kills REST permission resolution.

Triggered by 2026-04-25 audit findings + user discussion. Full
discussion in
[rationale.md "Item 2 audit findings — REST traversal-ACL chain is live"](../rationale.md#item-2-audit-findings--rest-traversal-acl-chain-is-live-2026-04-25)
and
[rationale.md "Chunk 11.9 — REST traversal-ACL Keto-ization"](../rationale.md#chunk-119--rest-traversal-acl-keto-ization-drafted-2026-04-25).

## Scope criterion

Sites that produce ACL lists for Pyramid's `ACLAuthorizationPolicy.permits`
by walking `BaseGroup × Group × user_to_group_association`. Three
module-level functions in `models.py` + their consumers (mixin classes
+ custom `__acl__` overrides in specialized Acl classes).

## Site list

Verified 2026-04-25 against `/home/myrix/claude-code/lingvodoc/workspace/lingvodoc/lingvodoc/`.

### The 3 ACL-builder functions (the actual refactor targets)

| Function | File:line | Used by |
|---|---|---|
| `acl_by_groups(object_id, client_id, subject)` | `models.py:2389` | `ACLMixin.__acl__` (compound-id resources: dictionary, perspective, etc.) + 2 custom-`__acl__` Acl classes |
| `acl_by_groups_single_id(object_id, subject)` | `models.py:2414` | `SimpleAclMixin.__acl__` (single-int resources: organization) |
| `acl_by_subject_override(subject)` | `models.py:2433` | `NoIdAclMixin.__acl__` (wildcard-only resources: grant) |

Each gets the standard `_direct/_keto/_shadow/_dispatch` quartet
treatment. Move out of `models.py` into `permissions.py` (keeping
backwards-compat aliases in `models.py` if any external imports
exist — verify at execution time).

### Mixin classes that consume them

| Mixin | File:line | Used by Acl factory classes |
|---|---|---|
| `ACLMixin` | `models.py:2446` | LanguageAcl, PerspectiveAcl, PerspectiveStatusAcl, PerspectiveCreateAcl, DictionaryAcl, DictionaryStatusAcl, DictionaryRolesAcl, PerspectiveRolesAcl, CreateLexicalEntriesEntitiesAcl, LexicalEntriesEntitiesAcl, TranslationAcl, PerspectivePublishAcl, AuthenticatedAcl†, RootAcl† |
| `SimpleAclMixin` | `models.py:2460` | OrganizationAcl |
| `NoIdAclMixin` | `models.py:2473` | GrantAcl |

Each `__acl__` method updated to call `acl_by_*_dispatch` and pass
`self.request` through (signature change: new `request` param on the
quartet functions).

† AuthenticatedAcl + RootAcl override `__acl__` themselves (return
static `[(Allow, Authenticated, ALL_PERMISSIONS)]` and `[]`
respectively) — they inherit ACLMixin only for `get_subject` /
`__init__`. **No refactor needed for these two**; their static `__acl__`
doesn't touch any legacy table.

### Acl factory classes inventory (20 total)

For audit reference:

| Class | Subject | Refactor needed? | Why |
|---|---|---|---|
| AdminAcl | (n/a, plain `object`) | No | Static `[(Allow, 'Admin', ALL_PERMISSIONS)]` — no acl_by_* call |
| AuthenticatedAcl | 'no op subject' | No | Static `[(Allow, Authenticated, ALL_PERMISSIONS)]` |
| RootAcl | 'no op subject' | No | Returns `[]` |
| ApproveAllAcl | (n/a, plain `object`) | No | Static `[(Allow, Everyone, ALL_PERMISSIONS)]` |
| LanguageAcl | 'language' | Inherited via ACLMixin update | |
| PerspectiveAcl | 'perspective' | Inherited via ACLMixin update | |
| PerspectiveStatusAcl | 'perspective_status' | Inherited via ACLMixin update | |
| PerspectiveCreateAcl | (subject not declared at class level — verify) | Inherited via ACLMixin update | Verify subject declaration at execution time |
| OrganizationAcl | 'organization' | Inherited via SimpleAclMixin update | |
| GrantAcl | 'grant' | Inherited via NoIdAclMixin update | |
| DictionaryAcl | 'dictionary' | Inherited via ACLMixin update | |
| DictionaryStatusAcl | 'dictionary_status' | Inherited via ACLMixin update | |
| DictionaryRolesAcl | 'dictionary_role' | Inherited via ACLMixin update | |
| PerspectiveRolesAcl | 'perspective_role' | Inherited via ACLMixin update | |
| CreateLexicalEntriesEntitiesAcl | 'lexical_entries_and_entities' | Inherited via ACLMixin update | |
| LexicalEntriesEntitiesAcl | 'lexical_entries_and_entities' | Inherited via ACLMixin update | |
| TranslationAcl | 'translations' | Inherited via ACLMixin update | |
| PerspectiveEntityAcl | 'lexical_entries_and_entities' | **Custom `__acl__` override** | Walks Entity → parent → parent → calls `acl_by_groups`. Update its `__acl__` to call `acl_by_groups_dispatch(perspective.object_id, perspective.client_id, self.subject, self.request)`. |
| PerspectivePublishAcl | 'approve_entities' | Inherited via ACLMixin update | The Published-perspective Everyone-view fast-path is INSIDE acl_by_groups (lines 2393-2398) — preserved by keto branch identically. |
| LexicalViewAcl | 'lexical_entries_and_entities' | **Custom `__acl__` override** | Walks LexicalEntry → parent → calls `acl_by_groups`. Same treatment as PerspectiveEntityAcl. |

Refactor scope: 3 quartets in `permissions.py` + 3 mixin updates + 2
custom `__acl__` updates. View_configs / route declarations / Pyramid
auth-policy wiring NOT touched.

## Refactor design

### Per-quartet shape (using `acl_by_groups` as the example)

```python
# permissions.py (or new acl_factory_helpers.py — placement TBD)

from pyramid.security import Allow, Authenticated, Everyone, ALL_PERMISSIONS
from lingvodoc.models import (
    DBSession, Client, DictionaryPerspective,
    BaseGroup, Group, user_to_group_association,
)
from lingvodoc import keto_client
from lingvodoc.keto_client import ALL, encode_object


def acl_by_groups_direct(object_id, client_id, subject, request):
    """Current SQL-walk behavior. Body identical to legacy acl_by_groups
    in models.py (lines 2389-2411). `request` parameter accepted but
    unused by direct branch — kept for signature symmetry with _keto."""
    acls = []
    groups = (DBSession.query(Group).filter_by(subject_override=True)
              .join(BaseGroup).filter_by(subject=subject).all())
    if client_id and object_id:
        if subject in ['approve_entities']:
            persp = DBSession.query(DictionaryPerspective).filter_by(
                client_id=client_id, object_id=object_id).first()
            if persp and persp.state in ('Published', 'Limited access'):
                acls += [(Allow, Everyone, 'view'), (Allow, Everyone, 'preview')]
    groups += (DBSession.query(Group)
               .filter_by(subject_client_id=client_id, subject_object_id=object_id)
               .join(BaseGroup).filter_by(subject=subject).all())
    for group in groups:
        bg = group.parent
        if group.subject_override:
            principal = f"{bg.action}:{bg.subject}:{group.subject_override}"
        else:
            principal = f"{bg.action}:{bg.subject}:{group.subject_client_id}:{group.subject_object_id}"
        acls.append((Allow, principal, bg.action))
    return acls


def acl_by_groups_keto(object_id, client_id, subject, request):
    """Keto-derived ACL. Returns (Allow, Authenticated, action) tuples
    for each action the requesting user has on (subject, encoded_object).
    Plus per-resource Everyone-view fast-path for Published perspectives
    (matches direct-branch semantics for anonymous read).

    NOTE: Org-derived permissions are NOT enumerated here. Production has
    0 rows in organization_to_group_association (re-verified 2026-04-25);
    Chunk 3 OPL design explicitly omitted org→permissions subject-set
    rules. If/when org→permissions becomes a real feature, this function
    needs extension AND namespaces.ts needs a `members` subject-set rule.
    See rationale.md "Open Question 2" resolution + Chunk 3 design.
    """
    acls = []

    # Special-case: Published / Limited-access perspective gets Everyone view+preview
    # for approve_entities subject (preserves anonymous-read semantics)
    if subject == 'approve_entities' and client_id and object_id:
        persp = DBSession.query(DictionaryPerspective).filter_by(
            client_id=client_id, object_id=object_id).first()
        if persp and persp.state in ('Published', 'Limited access'):
            acls += [(Allow, Everyone, 'view'), (Allow, Everyone, 'preview')]

    # Resolve user from request; anonymous → return only Everyone-acls (if any)
    if request is None:
        return acls
    userid = request.authenticated_userid
    if not userid:
        return acls
    client = DBSession.query(Client).filter_by(id=userid).first()
    if not client:
        return acls
    user_id = client.user_id

    # Per-object grants from Keto
    obj_str = encode_object((client_id, object_id) if client_id else object_id)
    user_perms = keto_client.list_permissions_of_user(user_id)
    namespace_perms = user_perms.get(subject, {})
    for action in namespace_perms.get(obj_str, []):
        acls.append((Allow, Authenticated, action))
    # Wildcard (subject_override) grants
    for action in namespace_perms.get(ALL, []):
        acls.append((Allow, Authenticated, action))

    return acls


def acl_by_groups_shadow(object_id, client_id, subject, request):
    """Run both, compare DECISION outcomes (not raw ACL list shapes —
    they differ by design between direct and keto branches). Returns
    the direct-branch ACL (Pyramid uses it). Logs decision mismatches
    with full context."""
    direct = acl_by_groups_direct(object_id, client_id, subject, request)
    try:
        keto = acl_by_groups_keto(object_id, client_id, subject, request)
    except Exception as exc:
        log.warning("[keto-acl-shadow] keto branch raised %s on (%s, %s, %s): %s — using direct",
                    type(exc).__name__, subject, client_id, object_id, exc)
        return direct
    _compare_acl_decisions(direct, keto, request, subject, object_id, client_id)
    return direct


def acl_by_groups_dispatch(object_id, client_id, subject, request):
    """Flag-controlled dispatcher matching the standard pattern."""
    from lingvodoc import acl as _acl
    if _acl.KETO_ENABLED:
        return acl_by_groups_keto(object_id, client_id, subject, request)
    if _acl.SHADOW_MODE:
        return acl_by_groups_shadow(object_id, client_id, subject, request)
    return acl_by_groups_direct(object_id, client_id, subject, request)
```

Same shape for `acl_by_groups_single_id_*(object_id, subject, request)`
and `acl_by_subject_override_*(subject, request)`.

### Shadow-comparison helpers

```python
def _evaluate_acl(acls, principals, action):
    """Mirror of ACLAuthorizationPolicy.permits's iteration. Returns
    True if the given action is permitted by `acls` for `principals`,
    False if denied or not addressed."""
    for allow_or_deny, principal, perm in acls:
        if principal in principals:
            if hasattr(perm, '__iter__') and not isinstance(perm, str):
                if action in perm:
                    return allow_or_deny == Allow
            elif perm == action:
                return allow_or_deny == Allow
    return False


def _compare_acl_decisions(direct_acls, keto_acls, request, subject, object_id, client_id):
    """For each action seen in either ACL, evaluate whether direct vs
    keto would permit. Log mismatches."""
    actions = set()
    for _, _, perm in direct_acls + keto_acls:
        if hasattr(perm, '__iter__') and not isinstance(perm, str):
            # ALL_PERMISSIONS — handle as a wildcard match against any action
            # the other side mentions; punt on by skipping in the simple case
            continue
        actions.add(perm)
    if not actions:
        return

    principals = request.effective_principals if request else []
    for action in actions:
        d = _evaluate_acl(direct_acls, principals, action)
        k = _evaluate_acl(keto_acls, principals, action)
        if d != k:
            log.warning(
                "[keto-acl-shadow] mismatch on action=%s subject=%s "
                "obj=(client_id=%s, object_id=%s): direct_permits=%s "
                "keto_permits=%s principals=%r",
                action, subject, client_id, object_id, d, k, principals)
```

### Mixin updates in `models.py`

```python
class ACLMixin(object):
    @classmethod
    def get_subject(cls):
        return cls.subject

    def __acl__(self):
        # Chunk 11.9: route through dispatch; pass request for keto branch.
        from lingvodoc.permissions import acl_by_groups_dispatch
        object_id = self.request.matchdict.get(self.object_id, None)
        client_id = self.request.matchdict.get(self.client_id, None)
        return acl_by_groups_dispatch(object_id, client_id, self.subject, self.request)

    def __init__(self, request):
        self.request = request


class SimpleAclMixin(object):
    @classmethod
    def get_subject(cls):
        return cls.subject

    def __acl__(self):
        from lingvodoc.permissions import acl_by_groups_single_id_dispatch
        oid = self.request.matchdict.get(self.id, None)
        return acl_by_groups_single_id_dispatch(oid, self.subject, self.request)

    def __init__(self, request):
        self.request = request


class NoIdAclMixin(object):
    @classmethod
    def get_subject(cls):
        return cls.subject

    def __acl__(self):
        from lingvodoc.permissions import acl_by_subject_override_dispatch
        return acl_by_subject_override_dispatch(self.subject, self.request)

    def __init__(self, request):
        self.request = request
```

### Custom `__acl__` overrides — PerspectiveEntityAcl, LexicalViewAcl

```python
# PerspectiveEntityAcl — was lines 2587-2592
def __acl__(self):
    from lingvodoc.permissions import acl_by_groups_dispatch
    object_id = self.request.matchdict.get('object_id', None)
    client_id = self.request.matchdict.get('client_id', None)
    levoneent = Entity.get((client_id, object_id))
    perspective = levoneent.parent.parent
    return acl_by_groups_dispatch(
        perspective.object_id, perspective.client_id, self.subject, self.request)


# LexicalViewAcl — was lines 2604-2611
def __acl__(self):
    from lingvodoc.permissions import acl_by_groups_dispatch
    acls = []
    object_id = self.request.matchdict['object_id']
    client_id = self.request.matchdict['client_id']
    lex = DBSession.query(LexicalEntry).filter_by(client_id=client_id, object_id=object_id).first()
    parent = lex.parent
    return acls + acl_by_groups_dispatch(
        parent.object_id, parent.client_id, self.subject, self.request)
```

## Why `groupfinder` is left untouched in 11.9

Per user discussion 2026-04-25, scope-minimal: **refactor only `acl_by_*`**.

The keto branch returns `(Allow, Authenticated, action)` tuples instead
of group-specific principal strings. The ACL match against principals
becomes "any authenticated user gets the actions Keto says they have".
`Authenticated` is in Pyramid's default principal set regardless of
what `groupfinder` returns.

So under `KETO_ENABLED=true`:
- `groupfinder` is still wired in `__init__.py:1017` and Pyramid still
  calls it on every request.
- It still walks `Group × BaseGroup` to compute group-string principals.
- The result is computed and **discarded** — ACL match doesn't consult
  the group-string principals (only `Authenticated` matters).
- Wasteful (extra DB query per request) but harmless.

After alembic drop, the Group-walk would crash. **Chunk 12 unwires
groupfinder** (one-line change `callback=groupfinder` → `callback=None`
in `__init__.py:1017`, OR a trivial Admin-only callback) THEN deletes
the function.

## Discovery + verification

### Discovery (final pre-cutover audit)

1. **Repeat the trace experiment** that established Item 2's findings:
   instrument `acl_by_*_direct` + `acl_by_*_keto` + `acl_by_*_shadow`
   with file-based stderr trace; restart pserve; curl 4-5 representative
   REST endpoints with various permission shapes; verify expected
   dispatch routing fires under each of (default / SHADOW_MODE /
   KETO_ENABLED) modes.

2. **Final grep sweep**: `Grep("acl_by_groups\\|acl_by_groups_single_id\\|acl_by_subject_override", path="lingvodoc/")`
   should return ONLY:
   - `lingvodoc/permissions.py` — the new quartet definitions
   - `lingvodoc/models.py` — backwards-compat shims (if kept) OR cleaned out entirely
   - `lingvodoc/acl.py` — legacy `check()` function (still bucket C; deletion in Chunk 12)
   - `lingvodoc/scripts/restore_entities_fields/` and `lingvodoc/scripts/migrate/` — excluded scope

   Anything else = missed callsite (e.g., a custom `__acl__` override I missed in this README's site list).

### Verification

| Stage | Coverage | Pass criterion |
|---|---|---|
| Structural | Imports + signatures compile; mixin updates landed; smoke load | No ImportError on pserve start |
| Audit-experiment regression | Trace + curl 4-5 representative REST endpoints under each mode | Same HTTP status codes as today's main stack; dispatch routing fires correctly |
| Smoke (~10 min, manual via FE) | Login → exercise dictionary CRUD + lexical entry mutations + grant flows under each mode | Same UX visually verified |
| Shadow iterative (~2h) under SHADOW_MODE=true | End-to-end behavioral; covers Item 2 path that previous shadow runs didn't (REST permission resolution) | Zero `[keto-acl-shadow] mismatch` log entries; pass count within selenium flake of stable baseline |
| **Cutover rehearsal iterative (~2h)** under KETO_ENABLED=true | End-to-end Keto-only across both GraphQL + REST permission paths | Pass count within selenium flake of shadow run; this is the real Chunk 10 preview |

Both iteratives start from paired template-reset state per
`reference/parallel_stack_isolation.md`.

## Files this chunk modifies

### lingvodoc/

- `lingvodoc/permissions.py` — adds the 3 quartets (`acl_by_groups_*`, `acl_by_groups_single_id_*`, `acl_by_subject_override_*`) + `_compare_acl_decisions` + `_evaluate_acl` helpers
- `lingvodoc/models.py`:
  - `acl_by_groups`, `acl_by_groups_single_id`, `acl_by_subject_override` — either kept as backwards-compat aliases delegating to permissions.py OR deleted (decided at execution based on whether external import sites exist)
  - `ACLMixin.__acl__`, `SimpleAclMixin.__acl__`, `NoIdAclMixin.__acl__` — call dispatch with `self.request` passed through
  - `PerspectiveEntityAcl.__acl__`, `LexicalViewAcl.__acl__` — same pattern (pass request through)

### NOT modified

- `lingvodoc/acl.py` — `groupfinder` untouched (per user-preferred minimal scope; Chunk 12 unwires + deletes)
- `lingvodoc/__init__.py` — auth-policy wiring untouched (Chunk 12 unwires)
- View_config decorators — preserved across all 50 routes
- Acl factory class declarations (LanguageAcl, PerspectiveAcl, ..., 20 total) — preserved
- Routes (`__init__.py:add_route(..., factory=...)` declarations) — preserved
- GraphQL `acl_check` chain — already migrated via `acl.check_dispatch`

## Sequencing

- **Prerequisite**: Chunks 11.5 + 11.5.1 ✅ (dispatch infrastructure in place)
- **Parallel-able with Chunk 11.7**: no functional dependency; both must complete before Chunk 10. Suggested order: 11.7 first (mature dispatch shape; verification pattern already proven), 11.9 second (novel shadow-comparison shape; benefits from 11.7's verification practice maturing).
- **Unblocks**: Chunk 10 cutover (now safe across BOTH GraphQL + REST permission paths)
- **Followed by**: Chunk 10 production flag flip; bake-in; Chunk 11.8; Chunk 12

## Open questions (verify at execution time)

1. **Performance impact of Keto-call-per-ACL-build**: Every REST request with `permission='X'` triggers `keto_client.list_permissions_of_user(user_id)` from inside `acl_by_*_keto`. For requests that hit multiple Acl factories (multi-resource batch endpoints), this could amplify. **Mitigation candidates**: per-request cache (memoize by `user_id` for the lifetime of one request — natural place is on `request.environ` or a Pyramid `request.registry` slot). Profile representative requests under load before deciding.

2. ~~**Org-membership-derived principals**~~ — **resolved 2026-04-25**: production has 0 rows in `organization_to_group_association`; explicit Chunk 3 OPL design decision; `acl_by_*_keto` doesn't enumerate org permissions. See rationale.md Open Item 2 resolution + the `acl_by_groups_keto` body comment in this README. Add a one-line sanity probe (assert at module-import or periodic monitoring check) that fires if `organization_to_group_association` row count rises above zero — surfaces assumption violation immediately.

3. **`AuthenticatedAcl` + `RootAcl` + `AdminAcl` + `ApproveAllAcl` factories**: Static `__acl__` returns no acl_by_* call. **No refactor needed.** Verify at execution by grep.

4. **`PerspectiveCreateAcl`** (models.py:2513): subject declaration not visible in the file slice I read. Verify class body at execution time — if it inherits ACLMixin's `subject = ?`, declaration must be present. If subject is something other than the standard namespaces, may need special handling.

5. **Reliance on `request.effective_principals` in shadow comparison**: triggers `groupfinder` (Pyramid auth callback). Recursion concern? `__acl__` runs after authentication, so principals are already cached. Should be safe; verify at execution by adding a stack-depth guard initially and removing if no recursion observed.

6. **Backwards-compat shims**: `acl_by_groups` etc. may have external import sites in scripts (`scripts/migrate/`, `scripts/restore_entities_fields/` — these are excluded scope but might import). Verify with grep before deleting from models.py; if external imports exist, keep shims that delegate to `acl_by_*_dispatch`.

## Lessons from Chunk 11.7 execution that inform 11.9

Captured 2026-04-26 during Phase E of 11.7 (while shadow iterative was
running). These directly shape 11.9's acceptance plan.

### 1. Selenium-test coverage audit before relying on iterative

Chunk 11.7 Phase E (`phase_e_userrequest_probe.md` "Test-coverage
audit") found that the selenium suite has **zero coverage** of the
`accept_userrequest` flow — the iteratives wouldn't have caught a
Phase D bug. Decision: write a custom probe.

**For 11.9, the same audit must run before assuming iteratives suffice.**
Specifically: which REST endpoints with `permission='X'` decorators
are actually exercised by the selenium suite? Endpoints that ARE
exercised (dictionary CRUD, lex entry mutations, language CRUD,
translations REST, role mgmt, search) get coverage from iteratives;
endpoints that are NOT exercised need targeted probes. Quick grep
mapping needed before declaring Phase E ✅.

Prior expectation was that ~50 REST endpoints would be exercised by
iteratives — likely true for the active CRUD paths but worth
confirming per-endpoint, not assumed wholesale.

### 2. Custom-probe pattern works (3-mode coverage)

`chunk_11_7/phase_e_userrequest_probe.py` exercised the userrequest
handler under default + shadow + keto modes (172 dispatch calls × 3
modes = 516 successful dispatches, zero failures). The same pattern
applies for 11.9:

- Pick a representative REST endpoint with each Acl factory shape
  (ACLMixin, SimpleAclMixin, NoIdAclMixin, custom `__acl__` overrides)
- Snapshot the ACL list returned by `acl_by_groups_dispatch` /
  `acl_by_groups_single_id_dispatch` / `acl_by_subject_override_dispatch`
  under each mode
- Verify ACL list equivalence (or decision equivalence) across modes
- Optionally trace through `ACLAuthorizationPolicy.permits` to verify
  the principal-string match yields the right answer

Probe shape: bootstrap pyramid + DBSession; flip `acl.KETO_ENABLED` /
`acl.SHADOW_MODE` flags directly; snapshot+compare; rollback. ~30-60
min to write, faster verification than waiting for iterative.

### 3. Live-trace experiment is the canonical "is this actually called?"
audit

The 2026-04-25 trace experiment (instrumenting `acl_by_*` +
`groupfinder` with file-based stderr trace, then curling REST endpoints)
was decisive in proving the legacy chain is live. Same experiment shape
applies post-11.9 to verify:

- `acl_by_*_dispatch` actually fires (not bypassed somewhere)
- The right backend is selected per mode (`_direct` in default, `_keto`
  under KETO_ENABLED, `_shadow` under SHADOW_MODE)
- The Authenticated-principal ACL match yields the same HTTP outcomes
  as the legacy direct-branch ACL match (per representative request)

Pattern: instrument all 3 quartets' branches with file-based trace;
restart pserve; curl 4-5 representative endpoints with various
permission shapes (anon GET dictionary_roles, anon PUT dictionary,
authenticated GET, etc.) under each mode; revert; restart clean.

This is **stronger evidence than fast gates** because it confirms
runtime routing. Should be part of 11.9 Phase E acceptance.

### 4. Shadow-comparison shape novelty — extra-careful verification

11.7's dispatch refactor reused existing direct/keto/shadow patterns.
11.9 introduces a NEW shape: shadow comparison at the
**permission-decision** level (not ACL-list level), because
direct-branch ACLs use group-string principals and keto-branch ACLs
use `Authenticated`. The `_evaluate_acl(acls, principals, action)`
helper mirrors `ACLAuthorizationPolicy.permits` iteration logic —
**any bug in `_evaluate_acl` would mask real divergences**.

Pre-execution sanity check: write a unit test for `_evaluate_acl` that
covers:
- principal in principals + action match → True
- principal in principals + action mismatch → False
- principal not in principals → False (regardless of action)
- ALL_PERMISSIONS handling (perm is iterable)
- Empty acls list → False
- Empty principals list → False (except for Everyone-shaped acls)

Roughly 6-10 hand-curated assertions. Cheap insurance.

### 5. Keto write-failure resilience proven; reuse pattern

Phase D's `_keto_write_tuples_safe` log-don't-raise wrapper has been
exercising in production-like flows for chunks 9-11. 11.9 can rely on
the same pattern for `_keto_delete_tuple_safe` cleanup paths in shadow
mode (Keto failures during shadow comparison shouldn't break the
direct-branch return).

### 6. Idempotency assertions in write-side helpers

Phase D's `role_tuple_for_group` / `_add_rt` dedup pattern
(set-based) is the canonical shape. 11.9's shadow-comparison helpers
should similarly avoid double-counting ACLs that appear in both
branches.

### 7. Iterative verification timing pattern

Phase E's "fast gates first, then iterative in background" pattern
worked well — ~5 min of fast gates gave high confidence the refactor
was sound, then the 2h iterative ran as background regression
coverage. Same pattern for 11.9:

- 11.9 fast gates: G+H+E+I+D+C (read-side dispatch invariants —
  the same set as 11.7's gates, since the refactor doesn't change
  these paths' shape)
- 11.9 custom probe: per-Acl-factory-shape probe, all 3 modes
- 11.9 iterative: shadow + cutover-rehearsal, 2h each, background

Estimated 11.9 wall time: 30-60 min refactor + 30 min probe + 5 min
fast gates + 4-5h iteratives (background). Comparable to 11.7.

### 8. Rollback safety pattern

11.7 left the `roles` field present-but-unused through Chunk 10 →
11.8 bake-in window for rollback safety. 11.9 has no equivalent
data-side rollback concern — the refactor is purely code-shape, so
rollback = revert the lingvodoc commits. Keep this in mind: 11.9
acceptance can be more aggressive than 11.7 because rollback is
cheaper.

## What this chunk does NOT do

- Does NOT refactor `groupfinder` body (Chunk 12 unwires + deletes per user-preferred minimal scope)
- Does NOT change view_config decorators (50 routes preserved)
- Does NOT change Acl factory class declarations (20 classes preserved)
- Does NOT change Pyramid auth-policy wiring in `__init__.py:1016-1020` (Chunk 12)
- Does NOT delete legacy `acl.check()` (Chunk 12 — confirmed dead-code by audit)
- Does NOT touch GraphQL `acl_check` chain (already migrated via `acl.check_dispatch`)
- Does NOT touch `views/v2/sync.py` (still bucket C)
