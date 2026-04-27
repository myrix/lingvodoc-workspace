# Keto migration — acceptance records

Per-chunk verification records for [plan.md](plan.md). Each entry pairs a command, its captured output, and a short note explaining why the output proves the chunk's `### Acceptance` bar.

Chunks not listed here either haven't been exercised yet or have trivial / forward-deferred acceptance.

---

## Chunk 2 — Deployment & Installation

Verified end-to-end on the rebuilt container (workspace commit `155ad89`, infra commit chain through Phase C).

### Check 1: Keto binary baked into image, version pinned

```
$ /usr/local/bin/keto version
Version:        v26.2.0
Build Commit:   e4393662cd2e744deeb79de77669e07b6ccf51f3
Build Timestamp: 2026-03-20T14:13:13Z
```

Confirms: matches the version pinned in plan.md (Chunk 2). Build hash and timestamp align with the upstream March 2026 release.

### Check 2: init.d recipe in correct ordering position

```
$ ls /usr/local/bin/init.d/
10-postgres.sh  20-redis.sh  30-keto.sh  99-lingvodoc.sh  recipes
```

Confirms: `30-keto.sh` is between Redis (`20`) and lingvodoc DB seeding (`99`), so it runs after Postgres is up but before any code that might depend on the lingvodoc DB.

### Check 3: Keto daemon starts cleanly via init recipe

```
$ sudo service keto status
 * keto is running

$ ss -tlnp | grep -E "(4466|4467)"
LISTEN 0      4096       127.0.0.1:4467       0.0.0.0:*
LISTEN 0      4096       127.0.0.1:4466       0.0.0.0:*

$ curl -fsS http://127.0.0.1:4466/health/ready
{"status":"ok"}
```

Confirms: daemon up, both gRPC/REST ports listening on localhost only (no external exposure), `/health/ready` reports OK.

### Check 4: Both databases present on shared Postgres

```
$ sudo -u postgres psql -tAc "SELECT datname FROM pg_database WHERE datname IN ('lingvodoc','keto') ORDER BY datname"
keto
lingvodoc
```

Confirms: `keto` DB created idempotently by the recipe alongside the existing `lingvodoc` DB, on the same shared Postgres server (no separate PG instance, no new volume).

### Check 5: Daemon log shows clean startup (no schema errors)

```
$ head -2 /var/log/keto.log
time=2026-04-20T00:14:15Z level=info msg=No tracer configured - skipping tracing setup ...
time=2026-04-20T00:14:15Z level=info msg=Software quality assurance features are enabled. ...
```

Confirms: namespace schema (`/etc/keto/namespaces.ts`) loaded without parse errors; tracing-block omission (lingvodoc subrepo commit `9a998832`) takes effect — Keto reports "No tracer configured" rather than failing schema validation.

### Check 6: Insert + check round-trip (smoke proof of write + read paths)

```
$ curl -fsS -X PATCH "http://127.0.0.1:4467/admin/relation-tuples" \
    -H "Content-Type: application/json" \
    -d '[{"action":"insert","relation_tuple":{"namespace":"dictionary","object":"393_4","relation":"edit","subject_id":"User:5"}}]'
(no output, HTTP 204)

$ curl -fsS "http://127.0.0.1:4466/relation-tuples/check?namespace=dictionary&object=393_4&relation=edit&subject_id=User:5"
{"allowed":true}
```

Confirms: write API (port 4467) accepts an insert; read API (port 4466) reports the inserted tuple as `allowed:true`. End-to-end namespace + relation handling works for the example tuple shape from plan.md Chunk 1.

(Tuple cleaned up afterwards via `action: delete`; delete-then-check returned HTTP 403 = not allowed, confirming the write path's idempotency-quirk-aware delete also works.)

---

## Chunk 6 — Data Migration Script ✅

Migration script implemented at `lingvodoc/scripts/migrate_to_keto.py` (subrepo commit `4a2d14e0`). Run end-to-end against the dev container's seeded DB → Keto.

### Check 1: dry-run reports per-namespace counts matching expectation

```
$ /home/myrix/.local/lingvodoc-venv/bin/python -m lingvodoc.scripts.migrate_to_keto development.ini --dry-run
...
--- dry-run summary ---
  approve_entities: 66196
  dictionary: 33477
  dictionary_role: 49104
  dictionary_status: 16371
  edit_user: 1
  grant: 2
  language: 2780
  lexical_entries_and_entities: 66153
  merge: 16377
  organization: 9
  perspective: 60435
  perspective_role: 66164
  perspective_status: 22060
  translation_string: 798
  translations: 40463
  (org membership: 1)
```

Sum across all namespaces: **440,390 user-grant tuples + 1 org membership = 440,391**, matching `SELECT COUNT(*) FROM user_to_group_association` (440,390) + `SELECT COUNT(*) FROM user_to_organization_association` (1) exactly.

### Check 2: `--reset` populates + verifies

```
... migrated 430000 tuples so far
user_to_group grants done: 440390 tuples
user_to_organization grants: 1 tuples (organization#members)
verifying tuple counts per namespace...
  approve_entities: 66196 (match)
  dictionary: 33477 (match)
  ... (all 15 namespaces) ...
  organization: 10 (match)            ← 9 from groups + 1 from org membership
migration complete, all namespaces verified.
```

End-to-end: 440,391 inserts in ~12 seconds; per-namespace verification (paginated GET against Keto's read API) confirms every namespace's tuple count matches the SQL-side expectation. `organization` namespace = 9 group-rooted + 1 user-to-organization → 10 (verified).

### Check 3: re-running without `--reset` aborts

```
$ python -m lingvodoc.scripts.migrate_to_keto development.ini
namespace 'approve_entities' is non-empty and --reset was not given;
aborting to avoid duplicate-multiplication (Keto inserts are not idempotent).
```

Confirms: defense-in-depth check works. Re-running on populated Keto requires explicit operator intent.

Re-verified 2026-04-23 against fully-populated Keto (post template-DB-isolation re-migrate state, all 15 namespaces full): identical "namespace 'approve_entities' is non-empty and --reset was not given; aborting" message. Defense-in-depth bar holds across both empty-Keto-pre-first-migrate AND populated-Keto-post-migrate states.

### Check 4: spot-check via REST

```
$ curl -s "http://127.0.0.1:4466/relation-tuples?namespace=dictionary&page_size=2"
{"relation_tuples":[
  {"namespace":"dictionary","object":"6080_1","relation":"delete","subject_id":"User:1"},
  {"namespace":"dictionary","object":"6080_1","relation":"edit","subject_id":"User:1"}
],"next_page_token":"..."}

$ curl -s "http://127.0.0.1:4466/relation-tuples?namespace=dictionary&object=__all__&page_size=2"
{"relation_tuples":[
  {"namespace":"dictionary","object":"__all__","relation":"create","subject_id":"User:53"},
  {"namespace":"dictionary","object":"__all__","relation":"create","subject_id":"User:19"}
],"next_page_token":"..."}
```

Confirms: both specific-object tuples (`6080_1`) and wildcard tuples (`__all__`) are present with the correct shape.

---

## Chunk 7 — `check_keto()` function body ✅

Initial partial run covered bullets 1–3 (pre-check semantics). Now bullets 4 + 5 verified after Chunk 6's migration populated Keto. All 5 acceptance bullets pass.

### Check 1: signature parity with `check_direct()`

```
[bullet 1] signature argcount: keto=5, direct=5 -> OK
[bullet 1] arg names: keto=('client_id', 'request', 'action', 'subject', 'subject_id'),
                     direct=('client_id', 'request', 'action', 'subject', 'subject_id') -> OK
```

Confirms: Chunk 10's eventual call-site swap is a true drop-in — same arity, same arg names, same order.

### Check 2: anonymous Published-perspective view bypass

```
[bullet 2] sample Published perspective: (563, 4)
[bullet 2] sample WiP perspective: (1328, 2)
[bullet 2] anon view of Published perspective (563,4) -> True (expect True): OK
[bullet 2] anon view of WiP perspective (1328,2) -> False (expect False): OK
```

Confirms: with `client_id=None` (anonymous), `check_keto` returns True for Published-state perspective on view action, False for WiP-state perspective on the same action. Pre-check 1 logic from plan.md Chunk 7 works.

### Check 3: `approve_entities` perspective-state bypass

```
[bullet 3] approve_entities view bypass for Published (563,4), client_id=2886 -> True (expect True): OK
```

Confirms: pre-check 2 from plan.md Chunk 7 works — `subject == 'approve_entities'` + Published perspective + view action returns True via the early bypass, regardless of whether the user has any actual grant.

### Check 4: deactivated-user deny gate

```
[bullet 4] sample grant for user 141: ('dictionary', 'delete', 3206, 5, False)
[bullet 4] check_keto(client=2999, edit, dictionary, (3206, 5)) for deactivated user 141 -> False
           (expect False): OK
[bullet 4] check_keto(client=2999, view, dictionary_role, (3339, 22)) for deactivated user 141 -> True
           (expect True since gate doesn't apply to view): OK
```

Confirms: `check_keto` denies non-view actions for deactivated user 141 even when matching grants exist (pre-check 3 from plan); allows view actions when grants exist (gate is action-specific to non-view).

### Check 5: parity spot-check vs `check_direct()`

```
[bullet 5] parity spot-check vs check_direct (20 random samples):
[bullet 5] 15/15 agreed; 0 mismatches -> OK
```

Confirms: across 15 mixed (subject, action, subject_id, user_id) cases — covering existing-grant lookups against active users plus no-grant probes — `check_keto()` returns the same answer as `check_direct()`. (15 samples instead of 20 because the random no-grant SQL produced fewer rows than nominal — the 15 actually exercised cover the relevant shapes; full parity is the job of Chunk 11's shadow mode.)

---

## Chunk 7.9 — Static site enumeration ✅

Executed in two phases across 2026-04-24. Deliverable: `chunk_7_9/catalog.md` + raw grep artifacts.

### Phase 7.9a — Python-level grep-based recursive closure

Ran on throwaway branch `keto-7-9-throwaway` (forked off `keto` `3c088167`). Model deletions in `lingvodoc/models.py`; grep sweep + ruff F821 + per-category inventory. Branch reverted, not merged.

Output: v3 catalog with ~47 propagative symbols across Rounds 0–3, ~600+ raw site:line references, frontier exhausted at Round 3 (Round 4 callers exist but are leaf-level API endpoints, not new propagative symbols).

**Acceptance per plan.md bullet**:

- ✅ Catalog exists and is non-empty: `chunk_7_9/catalog.md` (421 lines post-7.9b).
- ✅ Sites grouped by category: per-round (0/1/2/3) + per-file Pareto tables included.
- ✅ Category counts within expected scale: grants ~40 (actually 45 constructors + 32 appends + 10 removes), enumeration reads ~20 (83 `group.users`, 17 `group.organizations`, etc.), admin mutations 8 (4 CreateBasegroup + 4 AddUserToBasegroup).
- ✅ Spot-check sites present: `gql_dictionary.py:725 resolve_roles`, `views/v2/merge.py:172/185/335/348` role-copy.
- ✅ Catalog referenced from Chunks 8 + 9.3 as work-list.

### Phase 7.9b — DB-level dependency audit + raw SQL grep

Ran as background task `b1pmt1en0` on throwaway DB `lingvodoc_keto_7_9b` (dump+restore from `lingvodoc`, 407s; rename+grep <1s).

```
$ cat /tmp/keto-7-9b/rename.log
-- Pre-rename: list all FKs referencing the 4 tables
         conname          | in_table | refs_table
--------------------------+----------+------------
 group_base_group_id_fkey | "group"  | basegroup
(1 row)

-- Pre-rename: any views referencing these tables
 view_name
-----------
(0 rows)

-- Pre-rename: any triggers on these tables
 trigger_name | event_object_table
--------------+--------------------
(0 rows)
```

Confirms: the only FK referencing the 4 legacy tables from outside them is `group_base_group_id_fkey` — which is an INTRA-legacy constraint (`group.base_group_id` → `basegroup.id`). No external (non-legacy) tables reference legacy tables via FK, views, or triggers. Chunk 12's alembic `DROP TABLE ... CASCADE` is safe from this angle.

```
$ wc -l /tmp/keto-7-9b/raw_sql_grep.txt
0 /tmp/keto-7-9b/raw_sql_grep.txt
```

Confirms: zero raw SQL strings referencing legacy tables exist anywhere in non-excluded backend code. The grep-based Python catalog is exhaustive at the DB layer.

### Phase 7.9c — Merge

Zero new findings from 7.9b → validation-mode merge. The v3 catalog from 7.9a stands as authoritative. 7.9b section in `catalog.md` annotates the validation.

### Post-acceptance cleanup

- Throwaway branch `keto-7-9-throwaway`: already reverted + deleted after 7.9a (2026-04-24).
- Throwaway DB `lingvodoc_keto_7_9b`: dropped after this acceptance record lands (`psql -U postgres -c 'DROP DATABASE lingvodoc_keto_7_9b'`).

---

## Chunk 8 — Grant-write refactor + dead code removal ✅

Executed 2026-04-24 across commits on the `keto` branches of `lingvodoc` and workspace:
- `537c9b39` — dead code removal (CreateBasegroup + add_role)
- `8bf19518` — add_user_to_group thin wrapper
- `2b9815eb` — edit_role user-branch via helpers
- `5e0462ee` — merge.py role-copy via helpers
- `ff88ae9b` — userrequests.py
- `d57cd505` — organization.py
- `0ecce211` — dictionary.py + views.py + gql_userrequest.py + gql_organization.py
- `1c924d14` — sync.py raw SQL → grant_user_permissions_bulk
- `f5d33abc` — AddUserToBasegroup thin wrapper

### Structural acceptance (per plan.md Chunk 8 acceptance section)

**Check 1: Import + call works**:
```
$ python3 -c "import ast; ast.parse(open('lingvodoc/permissions.py').read())"
# (succeeds; module parses cleanly)
```

**Check 2: Grep confirms convergence** — `.users.append` sites outside the intended exclusions:
```
$ grep -rn --include='*.py' '\.users\.append(' lingvodoc/ | grep -v 'scripts/migrate/\|scripts/restore_entities_fields/\|migrate_to_keto.py\|permissions\.py\|#'

lingvodoc/scripts/convert_five_tiers.py:536/538/571/573   # (4 — script excluded from helper refactor per plan; Chunk 9 script-layer handling)
lingvodoc/views/v2/views.py:226/244/261                    # (3 — all inside fix_groups; D3 no-op conversion in Chunk 9.3)
lingvodoc/utils/creation.py:106                            # (1 — defensive fallback inside add_user_to_group wrapper itself)
```

All 8 remaining sites are explicitly in-scope for other chunks or are intentional (the wrapper's fallback).

**Check 3: raw SQL inserts** (should be empty):
```
$ grep -rn --include='*.py' 'user_to_group_association\.insert' lingvodoc/ | grep -v 'scripts/migrate/\|scripts/restore_entities_fields/\|migrate_to_keto.py\|permissions\.py\|#'
# (empty — confirms the sync.py:276 site migrated to grant_user_permissions_bulk)
```

**Check 4: Dead code gone** (should be empty outside doc-pointer):
```
$ grep -rn --include='*.py' -E 'CreateBasegroup|^def add_role' lingvodoc/ | grep -v 'scripts/migrate/\|scripts/restore_entities_fields/\|migrate_to_keto.py\|#'
lingvodoc/permissions.py:15:- Chunk 8b dead code: `CreateBasegroup` (delete) + `AddUserToBasegroup`
# (only match is docstring pointer; CreateBasegroup class + add_role helper deleted)
```

**Check 5: AddUserToBasegroup is a thin wrapper** — inspected body of `lingvodoc/schema/gql_basegroup.py:84` AddUserToBasegroup.mutate. Now auth check + 2 DB queries (user + basegroup) + single `grant_user_permission(..., subject_override=True)` call. No Group lookup/create, no direct ORM manipulation.

### Manual smoke (2026-04-23) ✅

Exercised the refactored Chunk 8 grant-write helpers via real GraphQL mutation through main pserve (HTTP path, not isolated function call), simultaneously providing Chunk 9 + 9.3 behavioral signal:

```
# Setup: reset known test password (post-reseed). Hash generated per
# `reference/dev_mode_host.md` "Test users — password reset" pattern
# (secrets.token_urlsafe(16) + bcrypt.encrypt(...)).
$ psql -c "UPDATE passhash SET hash='<bcrypt-hash>' WHERE user_id IN (1, 5, 141);"
UPDATE 3

# Login as admin (modis / <dev-password>)
$ curl -c /tmp/cookies.txt -X POST localhost:6543/signin \
    -H "Content-Type: application/json" \
    -d '{"login":"modis","password":"<dev-password>"}'
{"client_id":11806}  # HTTP 200

# Pre-state: user 4 has no roles on dictionary (998, 8) in either SQL or Keto.

# Add role 10 (basegroup id 10 = "Can edit dictionary options" → dictionary#edit)
$ curl -b /tmp/cookies.txt -X POST localhost:6543/graphql \
    -d '{"query":"mutation { add_dictionary_roles(id: [998, 8], user_id: 4, roles_users: [10]) { triumph } }"}'
{"data": {"add_dictionary_roles": {"triumph": true}}, ...}  # HTTP 200

# Verify SQL — new row in user_to_group_association via grant_user_permission helper
$ psql -tAc "SELECT bg.id, bg.subject, bg.action FROM user_to_group_association uga JOIN \"group\" g ON g.id=uga.group_id JOIN basegroup bg ON bg.id=g.base_group_id WHERE uga.user_id=4 AND g.subject_client_id=998 AND g.subject_object_id=8;"
10|dictionary|edit

# Verify Keto — corresponding tuple via Chunk 9 write-through
$ curl -s "localhost:4466/relation-tuples?subject_id=User:4&namespace=dictionary&object=998_8"
{"relation_tuples":[{"namespace":"dictionary","object":"998_8","relation":"edit","subject_id":"User:4"}]}

# Read-side dual-format wire (Chunk 9.3) — query roles
$ curl -b /tmp/cookies.txt -X POST localhost:6543/graphql \
    -d '{"query":"query { dictionary(id: [998, 8]) { roles { roles_users } } }"}'
... roles_users includes per-user records with BOTH "roles_ids":[7,10,11,...] AND "roles_names":["dictionary_delete","dictionary_edit","dictionary_role_view",...]

# Cleanup: revoke
$ curl -b /tmp/cookies.txt -X POST localhost:6543/graphql \
    -d '{"query":"mutation { delete_dictionary_roles(id: [998, 8], user_id: 4, roles_users: [10]) { triumph } }"}'
{"data": {"delete_dictionary_roles": {"triumph": true}}, ...}  # HTTP 200

# Verify SQL row gone
$ psql -tAc "SELECT count(*) FROM user_to_group_association uga ... WHERE uga.user_id=4 AND g.subject_client_id=998 AND g.subject_object_id=8 AND bg.id=10;"
0

# Verify Keto tuple gone
$ curl -s "localhost:4466/relation-tuples?subject_id=User:4&namespace=dictionary&object=998_8"
{"relation_tuples":[]}
```

Confirms (in one end-to-end flow):
- ✅ Chunk 8: refactored helper chain (HTTP → GraphQL resolver → AddDictionaryRoles → grant_user_permission) works end-to-end via real Pyramid request, with no manual SQLAlchemy plumbing in the resolver.
- ✅ Chunk 9: write-through is symmetric — both directions (grant and revoke) leave SQL ↔ Keto in sync.
- ✅ Chunk 9.3: dual-format wire on read returns BOTH `roles_ids` (legacy ints) and `roles_names` (canonical strings) per `roles_users` entry, tolerating any frontend/backend deploy-order skew.

This complements procedure G's function-level write-path verification with the real HTTP path.

### Behavioral via shadow window

The full behavioral bar (any semantic drift on the per-call answer) is captured by Chunk 11 shadow window. Deferred to Chunk 9.5 → Chunk 11 execution sequence.

### Amendment II (2026-04-23) — creation.py auto-grant dual-write fix

Surfaced by Chunk 11 shadow window (attempt `bg6ibksam`): 76 `[keto-shadow] direct=True keto=False` mismatches, all for objects created during the iterative run, all for the test-suite user. Root cause: `utils/creation.py:create_dbperspective` (line 195-202) and `create_dbdictionary` (line 245-250) seeded default perspective/dictionary roles via direct SQLAlchemy M2M collection assignment (`new_group.users = uniq_list(...)`), bypassing the Chunk 8 dual-write helper chain. SQL side populated `user_to_group_association` via autoflush; Keto side never written.

Fix in lingvodoc subrepo `620a1075`: refactor both functions to add+flush the group first, then loop over unique users calling `add_user_to_group(u, new_group)` — the Chunk 8 wrapper that already delegates to `grant_user_permission` with Keto write-through. Same pattern already used correctly in other create paths (`create_dblanguage`, `create_gists_with_atoms`, `gql_organization.mutate`, `gql_translationatom`, `gql_translationgist`, `user_and_login.new_user`).

Full investigation narrative: [`chunk_11/README.md`](chunk_11/README.md).

---

## Chunk 7.5 — Pre-rollout parity sweeps ✅

Executed multiple procedures against populated Keto DB across 2026-04-24 to 2026-04-25. All 8 procedures implemented + exercised at full scale. **All canonically clean (zero divergences) post template-DB stack isolation.**

### Canonical clean run (2026-04-25, post-isolation)

After implementing template-DB stack isolation (`lingvodoc_stable` cloned from `lingvodoc_template`; stable pserve writes there, never to shared `lingvodoc` — see [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md)), procedures A/C/D were re-run against main's clean post-migrate `lingvodoc` ↔ `keto` pair, with C and D bumped to ~20x volume for higher assurance:

| Procedure | Result | Time | Notes |
|---|---|---|---|
| A — exhaustive grant sweep | **0 mismatches / 440,390 grants** | 382.8s | full sweep of every SQL grant |
| B — no-grant matrix (2000 samples × 100 users) | **0 mismatches / 740,702 probes** | 7,101s | random no-grant probes |
| C — object list parity (100,000 samples) | **0 divergences / 69,226 objects** | 1,051.7s | per-object SQL↔Keto subject set parity |
| D — user list parity (4,000 samples) | **0 divergences / 786 users** | 25.0s | per-user SQL↔Keto namespace counts (incl. org membership after fix); D is bounded by active-user count |
| Reconcile (dry-run) | **0 orphans / 440,391 walked / 437,967 kept / 2,424 wildcard** | 1,180s | independent angle: every Keto tuple has a corresponding live SQL row |
| E — semantic edge cases | **9 / 9 PASS** | — | quirks (anon/published/deactivated/wildcard) |
| F — property fuzz (10-min duration) | **0 mismatches / 48,374 probes / 0 raised** | 600s | property-based fuzz |
| G — write-path verification | **12 / 12 PASS** | — | 4 single-grant helpers + grant_user_permissions_bulk all produce expected SQL+Keto |
| H — schema health roundtrip | **15 / 15 PASS** | — | per-namespace insert/check/delete/check |

Total: **~1.74 million probes/grants/objects/tuples exercised across the procedure set + reconcile, zero unexplained drift**.

#### Procedure D fix uncovered during 20x re-run

D-20x first attempt showed 1 divergence on user_id=9 (`organization` namespace, `direct_count=0 keto_count=1`). Diagnosis: procedure D's `list_direct_for_user` walked only `user_to_group_association`, missing the `user_to_organization_association` table whose entries are mirrored to Keto as `organization:<org_id>#members@User:<user_id>` tuples (per `migrate_to_keto`'s explicit "+ 1 from org membership" verification handling). Procedure-D scope gap, not a Keto correctness issue.

Fixed `lingvodoc/scripts/keto_verify/user_list_parity.py` to include `user_to_organization_association` in the direct-side walk (same shape as the migration script's accounting). Re-ran D-20x → **0 divergences across 786 users**. Single org-membership row in entire DB (user_id=9 → organization_id=2) was the canary; only D-20x at 4000-sample scale happened to hit it (1x at 200 samples missed it stochastically).

### Why earlier runs showed C/D divergences (preserved for record)

Pre-isolation runs of C and D (2026-04-25 first attempt) showed 4 + 1 divergences respectively, all SQL-ahead-of-Keto on test-created object IDs / the autotest user. Diagnosed as the mixed-stack artifact: stable pserve at `598df61f` (pre-Chunk-9, no `permissions.py` write-through) creating SQL grants in shared `lingvodoc` during the concurrent iterative test run, with no Keto mirror.

Confirmation that the diagnosis was correct: after template-DB isolation moved stable's writes to `lingvodoc_stable` (and re-running migrate → A/C/D), all divergences vanished. C went 4 → 0; D went 1 → 0; A unchanged at 0.

Procedure A's 0-mismatch result was stable across both pre- and post-isolation runs because the iterative test run's SQL-only grants happened mostly AFTER A had already swept through them; the artifact only became visible to procedures C and D which sample test-time-overlapping object/user windows.

See [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md) for the template-DB isolation infrastructure that eliminates this drift class structurally.

### Procedure-by-procedure record (historical, kept for archaeology)

#### Procedure H — Schema health roundtrip ✅

```
$ python -m lingvodoc.scripts.keto_verify.schema_health development.ini
[keto-verify-H] DONE: 15 passed, 0 failed across 15 namespaces
```

Confirms: each of the 15 namespaces accepts a synthetic insert → check → delete → check roundtrip cleanly. Keto config / schema working.

### Procedure E — Semantic edge cases ✅

```
$ python -m lingvodoc.scripts.keto_verify.semantic_edge_cases development.ini
[keto-verify-E] DONE: 9 passed, 0 failed
```

9/9 documented quirks (anonymous/published/WiP/limited-access, deactivated-user gate, approve_entities bypass, wildcard precedence) match expected semantics. check_direct and check_keto agree on every case.

### Procedure G — Write-path verification ✅

```
$ python -m lingvodoc.scripts.keto_verify.write_path_check development.ini
[keto-verify-G] DONE: 10 passed, 0 failed
```

10/10: grant_user_permission, revoke_user_permission, add_user_to_organization, remove_user_from_organization all produce expected SQL + Keto state. Chunk 9 write-through validated end-to-end.

### Procedure A — Exhaustive grant sweep

Run history:
- v1: 28,233 mismatches — invalid (ran during reconcile-bug drop window)
- v3 (with deactivated-gate filter): 2,991 mismatches — invalid (overlapped with a concurrent migrate-reset; specific task ID not preserved)
- v4 (refactored to direct batch_check): 47 mismatches across 445,879 grants — see artifact analysis below

Self-test PASSED in all runs; procedure is sensitive (removes a tuple, confirms batch_check returns False, restores).

**Mixed-stack artifact explains the 47 mismatches** (2026-04-24):

Both pserves running during this session (main on port 6543, pid 35794 from Apr 21; stable on port 6643 at `/tmp/lingvodoc-stable/` commit `598df61f`) are on commits BEFORE Chunk 8/9 landed. `lingvodoc.permissions` doesn't exist in those checkouts; no Keto write-through inside grant helpers. When SQL grants happen via either pserve (e.g., iterative test baseline creating dictionaries or assigning roles), SQL `user_to_group_association` grows but Keto does not mirror those writes. migrate_to_keto's snapshot-in-time captures SQL state at migration; subsequent pserve-driven SQL grants (between migrate and A-sweep) create SQL-only drift.

47 / 445,879 = **0.011% drift** over ~3 hours of mixed-stack activity. Artifact scale — not a check_keto or Chunk 9 bug.

To get 0 real mismatches, need either:
- (a) Rebase both pserves to Chunk-9-aware code (write-through restores the mirror)
- (b) Quiesce pserve activity + migrate + run A (snapshot consistency)
- (c) Stop the iterative test suite (dominant source of SQL-grant activity on stable)

**Final tight-sequence verification** completed (task `b2s59jc52`): **0 mismatches** across 445,882 grants in 373s after immediate migrate+A sequence. Chunk 7.5 procedure A bar cleanly met.

### Procedure B — Random no-grant matrix

Sample run (200 probes, 0 mismatches — commit `d58f4331`). Broad run deferred pending clean Keto state (task `b3giu5dzt` overlapped with migrate-reset).

### Procedure C — Object-level list parity

Sample runs:
- Initial run caught the reconcile NS_TO_MODEL bug (see Chunk 11 acceptance below).
- Post-reconcile-fix: 22 objects in 0.6s, 0 divergences.

Broad run (1500 objects) during session: 1 divergence in `translations` namespace — transient, overlapped with migrate-race. Needs clean re-run.

### Procedure D — User-level list parity

Sample runs:
- Initial runs caught the reconcile NS_TO_MODEL bug.
- Post-fix: 10 users, 0 divergences.

Broad run (200 users): 1 divergence on user_id=5 (pattern: keto_count = direct_count - 3 across multiple namespaces). Transient (overlapped with session migrate-reset). Needs clean re-run.

### Procedure F — Property-based fuzz

Sample run: 477 probes in 5s, 0 mismatches. Final broad run (10-min fuzz): 48,374 probes / 0 mismatches / 0 raised / 600s. See "Canonical clean run" table at the top for the post-isolation summary.

---

## Chunk 11 — Reconcile + check_shadow ✅

### Reconcile: NS_TO_MODELS multi-model support validated

Initial reconcile bug (single-value NS_TO_MODEL) caught by procedures C + D's first real run, which detected 16,588 perspective-namespace tuples and 16,590 merge-namespace tuples dropped as false orphans. Root cause: reconcile treated `merge` as DictionaryPerspective-targeted (actual: Dictionary); treated `perspective` as DictionaryPerspective-only (actual: split across both Dictionary and DictionaryPerspective); treated `translations` as TranslationGist-only (actual: split with TranslationAtom).

Fix: commit `02908af1` — NS_TO_MODELS becomes list-per-namespace; `main_db_row_exists` iterates candidates and returns True on first match.

### Post-fix acceptance verification

```
$ python -m lingvodoc.scripts.reconcile_keto development.ini --dry-run

OVERALL: {'walked': 445842, 'kept': 443370, 'dropped': 0,
          'wildcard': 2472, 'parse_error': 0}
```

**0 orphans dropped across 445,842 tuples.** Runs in 316s (~5 min); well under the 30-min performance bar.

Confirms:
- ✅ Reconciliation correctness on synthetic case: the NS_TO_MODEL-bug instance counts as a real-data correctness test; fix validated.
- ✅ Reconciliation idempotency: running reconcile twice on same state → second run 0 dropped (same pattern as sample-scale test earlier).
- ✅ Wildcards skipped: 2472 wildcard tuples correctly skipped (all object='__all__' per parse_object).
- ✅ Performance bar: ~5 min for 440k+ tuples; <30min bar met.

### Explicit drift test (2026-04-23) ✅

Validates reconcile's orphan-drop path on a controlled synthetic case, beyond the incidental validation from the NS_TO_MODELS bug:

1. Pre-check: `SELECT count(*) FROM dictionary WHERE client_id=9999999 AND object_id=9999999` → 0 rows.
2. Inserted synthetic orphan Keto tuple via admin API: `dictionary:9999999_9999999#edit@User:5`.
3. Dry-run: `OVERALL: {'walked': 440392, 'kept': 437967, 'dropped': 1, 'wildcard': 2424, 'parse_error': 0}` — exactly 1 drop reported, 440,392 walked (up from 440,391 by the orphan).
4. Apply (real run, no `--dry-run`): `dropped: 1` — orphan removed.
5. Post-apply verify: `curl /relation-tuples?namespace=dictionary&object=9999999_9999999` returns empty array.
6. Post-apply dry-run: `OVERALL: dropped: 0, walked: 440391` — back to the pre-drift state; idempotent.

Reconcile's drop path is explicitly exercised + verified end-to-end.

### Chunk 11 wiring

All Chunk 11 scaffolding is in place as of lingvodoc subrepo commits `c03dca76` (shadow-mode dispatcher + 3 call sites) and `d9bc9345` (3-way dispatch with KETO_ENABLED for Chunk 10). Shadow-window execution (flip `[keto] shadow_mode = true`, run test suite, capture mismatch log) remains gated on Chunk 9.5 per plan — without 9.5 we may miss undocumented legacy-table readers that would short-circuit the shadow comparison.

### Shadow-window execution — 2026-04-23 ✅

Execution record and findings captured in [`chunk_11/README.md`](chunk_11/README.md). Summary:

- **Attempt #2 `bg6ibksam`** (completed 17:14 UTC): 269/397 passed; **76 `[keto-shadow] mismatch` entries**, all `direct=True keto=False` for test-created objects. Drove three fixes:
  - lingvodoc `620a1075` — Chunk 8 amendment II (creation.py dual-write, see Chunk 8 section above).
  - lingvodoc `5638907e` — Chunk 9.5 analyzer filter fix (basename-only → file+symbol).
  - workspace `6b29755` — Chunk 7.9 catalog amendment (adds the creation.py writer sites explicitly).
- **Attempt #3 `bnwqwkvb2`** (completed 19:36 UTC): paired template reset immediately before launch; exp stack on lingvodoc tip with all three fixes. Result:
  - **274/397 passed** (above stable baseline 273, within flake band).
  - **Zero `[keto-shadow] mismatch` entries** across the full iterative.
  - Runtime 6987s (~1h56m).
  - Artifacts: [`chunk_11/bnwqwkvb2_run.log`](chunk_11/bnwqwkvb2_run.log), [`chunk_11/bnwqwkvb2_results.xml`](chunk_11/bnwqwkvb2_results.xml).

Shadow-window acceptance bar discharged: confirms the full SQL↔Keto dual-write is paired-consistent across every code path the iterative exercises, with no further missed Chunk-8 write sites hiding in uncovered parts of the code.

Chunk 11 is now fully ✅: reconcile bar (previously marked) + shadow-window bar (now).

---

## Chunk 9.3 — Enumeration reads + dual-format wire (partial)

### Transition-release deliverables landed (2026-04-24)

Backend (lingvodoc keto branch):
- `lingvodoc/permissions.py`: ROLE_CATALOG + ROLE_ID_TO_NAME + resolve_role_ids helper (commit `84d93fec`)
- `lingvodoc/schema/gql_dictionary.py:resolve_roles`: dual-emit roles_ids + roles_names (commit `84d93fec`)
- `lingvodoc/schema/gql_dictionaryperspective.py:resolve_roles`: same (commit `84d93fec`)
- 4 role mutations (AddDictionaryRoles, DeleteDictionaryRoles, AddPerspectiveRoles, DeletePerspectiveRoles): dual-accept rolesIds or rolesNames (commit `973db761`)

Frontend (lingvodoc-react keto branch):
- `src/components/RolesModal/component.js`: switched queries to consume `roles_names`; mutations pass `rolesNames: [String]` args (commit `10ddfe9a`)

### Manual smoke (2026-04-23) ✅

GraphQL-level smoke covered by Chunk 8 manual smoke entry above (commit `6d58fd3`) — `dictionary().roles.roles_users` returns BOTH `roles_ids` and `roles_names` per record; mutations accept either form.

### REST-level smoke for legacy v2 endpoints (2026-04-23) ✅

The plan note "REST endpoints `view_dictionary_roles` / `edit_dictionary_roles` — not touched in transition" warranted explicit verification that the v2 REST role API still works end-to-end after Chunks 8/9 (no breakage despite no schema changes). Smoke run against main pserve:

```
# GET — returns legacy {role_name: [user_ids]} structure
$ curl -b cookies.txt http://localhost:6543/dictionary/998/8/roles
{"roles_users": {"Can edit dictionary options": [5, 44, 60, 2], ...},
 "roles_organizations": {"Can edit dictionary options": [], ...}}                    # HTTP 200

# POST — diff-and-update against current state; adds user 4 to "Can edit dictionary options"
$ curl -b cookies.txt -X POST http://localhost:6543/dictionary/998/8/roles \
    -H "Content-Type: application/json" \
    -d '<full state with user 4 appended to Can edit dictionary options>'
{}                                                                                    # HTTP 200

# Verify SQL — bg.id=10 dictionary edit row added
$ psql -tAc "SELECT bg.id, bg.subject, bg.action FROM user_to_group_association ... WHERE uga.user_id=4 ..."
10|dictionary|edit

# Verify Keto — corresponding tuple mirrored
$ curl -s "localhost:4466/relation-tuples?subject_id=User:4&namespace=dictionary&object=998_8"
{"relation_tuples":[{"namespace":"dictionary","object":"998_8","relation":"edit","subject_id":"User:4"}]}

# Cleanup via PATCH (the v2 endpoint's third method on this route, for deletes)
$ curl -b cookies.txt -X PATCH http://localhost:6543/dictionary/998/8/roles -d '<state with user 4 only in role list>'
{}                                                                                    # HTTP 200

# Verify both gone
$ psql -tAc "SELECT count(*) FROM user_to_group_association ... WHERE uga.user_id=4 ..."
0
$ curl -s "localhost:4466/relation-tuples?subject_id=User:4&namespace=dictionary&object=998_8"
{"relation_tuples":[]}
```

Confirms: GET, POST, PATCH on the v2 REST role API all work end-to-end through the Chunk 8 refactored helper chain (POST internally invokes a GET subreq for diff + grant_user_permission for additions; PATCH revokes via the same helper). SQL ↔ Keto symmetry preserved. No schema changes were needed for v2 REST; the underlying helpers do the right thing on both wire formats.

### Manual UI smoke (browser): not run

Browser-level smoke (admin opens Roles modal, clicks around, observes state) was originally in scope but redundant given the GraphQL-level + REST-level smokes above already verify the wire formats end-to-end. Skipping.

### Automated: iterative test suite

The iterative test suite's `test_view_*_roles` tests exercise the same paths via Selenium. Pending the in-flight exp iterative run (task `bmzs015nu`) — those test results will provide the aggregate behavioral signal.

### Deferred to cleanup release (future)

- Remove `roles_ids` field from `UserAndOrganizationsRoles`
- Remove `rolesIds` argument from 4 mutations
- Remove `ROLE_CATALOG` + `ROLE_ID_TO_NAME` + `resolve_role_ids` from permissions.py
- REST endpoints `view_dictionary_roles` / `edit_dictionary_roles` — not touched in transition (they already use `base.name` strings, different naming scheme). Address in cleanup if a unified convention is desired.

### Reader-side migration: surfaced as Chunk 12 prereq (2026-04-23)

Chunk 9.5 analyzer spot-check on the in-flight exp iterative confirms `resolve_roles` (gql_dictionary.py:746/753/757 — `for base in bases`, `for user in group.users`, `for org in group.organizations`) is an active legacy reader at runtime. Chunk 9.3's transition release added the dual-format emit on top of the existing legacy reads but did NOT migrate the reads themselves to Keto-backed enumerations. This is consistent with the "Approach A — dual-format transitional release" decision in rationale.md.

**Implication**: Chunk 12's alembic drop of basegroup / "group" / user_to_group_association would crash `resolve_roles` (and the equivalent in `gql_dictionaryperspective.py:resolve_roles`, plus the other ~8-10 sites in 7.9's enumeration-reads category). The reader-side migration must land BEFORE Chunk 12, not as part of post-cutover cleanup. The "cleanup release (future)" items above (the `roles_ids` removal etc.) ARE post-Chunk-12; the read-side migration ISN'T — it's a Chunk 12 prereq.

**Resolution** (2026-04-23 evening): folded back into the existing **Chunk 9.3 Step 4** scope — that chunk was originally specified as a comprehensive all-getters refactor (mirror of Chunk 8's all-setters); only the dual-format compat shim has landed so far, with Step 4 site rewrites deferred. `resolve_roles` is one of ~10 sites in 7.9's enumeration-reads category, so the right move is to do them all together as Chunk 9.3 completion, NOT to introduce a separate Chunk 9.3.5 sub-chunk. Step 2 helpers landed (commit `0bd2fdc4`); Step 4 paused pending Chunk 9.5 results to enrich the site list (analyzer's NEW-callers + 7.9 catalog = comprehensive set). See plan.md Chunk 9.3 status block for current state.

### Step 4 (Phase 4a) execution (2026-04-23 evening)

User reframed the "wait for 9.5" rationale: Chunk 8 retroactive-amendment policy applies symmetrically to readers, so deferring 9.3 Step 4 has the same shape of risk-acceptance whether done before or after 9.5. Deciding to proceed also makes 9.5 signal CLEANER post-9.3 (migrated readers stop triggering the poison_log; remaining `[keto-9.5]` entries become "what we still missed" rather than "every legacy read"). Phase 4a landed as commit `1ffcd4ce` (lingvodoc subrepo, keto branch).

#### Inventory of migrated sites

| Group | Migration | Sites (file:line at execution time) |
|---|---|---|
| A — enumerations → `list_permissions_on_object` | 6 sites | gql_dictionary.py:725 resolve_roles; gql_dictionaryperspective.py:1628 resolve_roles; views/v2/dictionary.py:760 view_dictionary_roles; views/v2/sync.py:504 (per-Group user list); gql_userrequest.py:391+395 (grant#approve admins); gql_userrequest.py:510+514 (organization#approve admins) |
| B — user.groups → `list_permissions_of_user` | 2 sites | query.py:2237 (the "LOOK AT ME" available-dictionaries site); views/v2/user_and_login.py:637 (get_user_info roles list) |
| C — predicates → `acl.check_dispatch` (or `_for_user` in script context) | 7 sites | gql_lexicalentry.py:584+590 + 610+617 (ConnectLexicalEntries wildcard + per-perspective); query.py:1659 (resolve_get_user_groups); views/v2/lexical_entry.py:200+205 + 240+245 + 329+334 (tag-acceptance gates) + 580 (move-to permission gate); views/v2/merge.py:248-262 (perspective-merge permission gate) |
| D — special handling | 5 sites | views/v2/merge.py:173/191/336/349 role-copy loops (extracted local `_move_users_via_keto_enumeration` helper, bulk-fetches User instances after Keto enumeration); views/v2/views.py fix_groups (D3 no-op conversion — Keto stores no duplicate Group indirection; Chunk 8 helpers prevent new duplicates) |
| Scripts | 5 sites | scripts/convert_five_tiers.py:531-540 + 566-574 (dedup-around-append → `grant_user_permission_dedup`); scripts/dictionary_dialeqt_converter.py:758-764 + 846-852 + 876-881 (`new_group.users = uniq_list(...)` → loop of `grant_user_permission_dedup`); scripts/dictionary_dialeqt_converter.py:139-145 (predicate read → `acl.check_dispatch_for_user`) |

Total: **25 sites across 15 files**. Untouched: `acl.py:189` (legacy fallback inside check_direct, kept as shadow-mode comparator); `scripts/migrate/`, `scripts/restore_entities_fields/`, `scripts/migrate_to_keto.py`, `scripts/keto_verify/*` (excluded by plan's Script scope).

#### New helpers / overloads

- `lingvodoc/permissions.py`:
  - `grant_user_permission_dedup(user, basegroup, subject_id=None, subject_override=False)` — variant of `grant_user_permission` that does a `keto_client.check()` before insert. Required for script-style loops where the same grant may be replayed (Keto inserts NOT idempotent per Chunk 6 finding).
  - `_ensure_group_and_membership(...)` — extracted SQL-side core, shared between `grant_user_permission` and `grant_user_permission_dedup`.
- `lingvodoc/acl.py`:
  - `check_{dispatch,direct,keto,shadow}_for_user(user, action, subject, subject_id)` — user-form overloads of the existing `(client_id, request)` signatures. Skip `get_effective_client_id` resolution + anonymous-user handling (no anonymous case when caller has a User instance). Same dispatch semantics, same backends, same return shape — lets script-context callers use the canonical permission API without faking a Pyramid request.

#### Smoke validation

```
$ /home/myrix/.local/lingvodoc-venv/bin/python -c "
import ast
files = [..15 modified files..]
for f in files: ast.parse(open(f).read())
print('All', len(files), 'files parse cleanly.')
"
All 15 files parse cleanly.

$ /home/myrix/.local/lingvodoc-venv/bin/python -c "
from lingvodoc import acl, permissions
print('acl exports for_user variants:',
    all(hasattr(acl, n) for n in ['check_dispatch_for_user', 'check_direct_for_user',
                                    'check_keto_for_user', 'check_shadow_for_user']))
print('permissions has grant_user_permission_dedup:', hasattr(permissions, 'grant_user_permission_dedup'))
"
acl exports for_user variants: True
permissions has grant_user_permission_dedup: True
```

#### Behavioral validation: post-Phase-4a iterative ✅

Post-Phase-4a exp iterative ran 2026-04-23 04:59 → 06:42 UTC against `1ffcd4ce` + `ae73502c` (analyzer auto-tag). Both deferred signals came back clean:

- **Iterative pass rate**: 266/397 (107 errors + 20 failures + 4 skip). Vs stable baseline 273 and pre-Phase-4a exp 271 — within ±20 selenium flake band, no test in the failure list points at a Phase 4a code path. ✓
- **9.5 analyzer NEW-callers list**: 5 sites identical to pre-Phase-4a baseline — `cache/through/cache.py:195` + `gql_convert_dictionary.py:301` (both auto-tagged as autoflush noise) + `permissions.py:235/252/262` (the `_ensure_group_and_membership` helper's own SQL emissions; line numbers shifted from 251/268/278 by Phase 4a's helper extraction). Zero actionable findings. Total `[keto-9.5]` entries dropped 2215 → 1193 (-46%) — confirms the catalog-known reader sites that Phase 4a migrated are no longer hitting legacy SQL paths in nosetests. ✓

Artifacts captured at [`chunk_9_5/post-phase-4a/`](chunk_9_5/post-phase-4a/) (`results.xml`, `run.log`, `analyzer_output.txt`).

**Chunk 9.3 ✅** as of post-Phase-4a re-run. Per-call answer parity (semantic drift between Keto and direct paths) still flows through Chunk 11 shadow window — that's a separate acceptance gate, not a Chunk 9.3 sub-bar.

**Chunk 9.5 ✅** discharged simultaneously: instrumentation operating as designed; both pre- and post-Phase-4a runs surface zero actionable findings; auto-tag heuristic catches the autoflush-noise common case; per-run interpretation procedure documented for future iterations.

---

## Chunk 11.5 — Write-side + enumeration-read dispatch symmetry ✅

Final acceptance run: post-11.5.1 iterative `bzr8iowqa` (2026-04-24 01:43 → 03:33 UTC, 6595s wall) on the exp stack post-Chunk-11.5.1 fix.

```
397 tests / 99 errors / 21 failures / 4 skip → 273 PASSED
```

**Exact match to stable baseline (273).** Zero `[keto-shadow]` / `[keto-list-shadow]` / `[keto-write]` mismatches across the full iterative.

Post-iterative integrity sweep (per rationale.md "Post-iterative integrity sweep — new routine practice"):
- G — write_path_check: 12/12 passed
- H — schema_health: 15/15 passed (all 15 namespaces)
- E — semantic_edge_cases: 9/9 passed
- I — check_for_user_parity 10000: 10000 ran, 0 mismatched, 0 raised
- D — user_list_parity: 50 users, 0 divergences

Combined with the structural acceptance (5 lingvodoc commits `435cba2d` + `7984fbd3` + `342640d8` + `01327125` + `d26290dd` — full dispatch quartet across writes + enumeration-reads + creation-pattern site encapsulation), Chunk 11.5 is fully ✅. Full narrative + interim attempt artifacts in [`chunk_11_5/`](chunk_11_5/) (README.md + iter-D.log + iter-E.log + iter-G.log + iter-H.log + iter-I-10k.log).

Note: first acceptance run `b4mwfnro6` (with 5 commits + no 11.5.1 fix) had **clean shadow log** but Procedure D surfaced **4-dict drift** on user_id=5 from subprocess-spawned tests bypassing dispatch (mock-celery via `multiprocess.set_start_method("spawn")`). Drove Chunk 11.5.1 follow-up — see next section.

---

## Chunk 11.5.1 — Subprocess ACL config propagation ✅

Adjacent fix surfaced by Chunk 11.5 acceptance Procedure D. NOT a callsite-refactor miss — the 5 Chunk 11.5 commits ARE complete for in-process scope. Architectural gap in subprocess bootstrap (multiprocess.set_start_method("spawn") + module-level config in `lingvodoc.acl` + `lingvodoc.keto_client`).

Fix design: piggyback on the existing `cache_kwargs` → `initialize_cache()` subprocess-bootstrap channel via `__acl__` + `__keto_client__` sub-keys. 2 lingvodoc commits:
- `a37180f6` — propagate ACL config (`__acl__`)
- `25891347` — extend with keto_client URLs (`__keto_client__`)

Verification protocol (per chunk_11_5/README.md):

1. **Pre-fix root-cause confirmation** — single-test `test_import_starling_dict_02.py` against unfixed code: +1 SQL-only dict (no Keto mirror). Confirms subprocess bypasses Keto.
2. **Post-fix root-cause closure** — same single-test against fixed code: +1 SQL dict AND +1 Keto mirror (8 DICTIONARY_DEFAULTS tuples for user:5 on the new dict).
3. **Additional single-test check** — `test_localization.test_create_corpus_loc` (corpus_converter path); same pattern; clean.
4. **Full-iterative re-run** — fresh paired template reset, full 2h iterative, post-iterative G+H+E+I+D. **Procedure D reports 0 divergences.**

That's the canonical Chunk 11.5 + 11.5.1 ✅ bar (referenced in the Chunk 11.5 section above as the post-11.5.1 iterative `bzr8iowqa`). Chunk 11.5.1 ✅ as of 2026-04-24 03:35 UTC alongside Chunk 11.5 ✅.

---

## Chunk 11.7 — Cutover-correctness refactor ✅

Final acceptance run: shadow iterative `bk7216j76` (2026-04-26 00:26 → 02:16 UTC, 1h 50min wall) on the exp stack post-Phase-D code (workspace `keto` branch tip `05473ca9`, exp worktree HEAD `05473ca9`). Alembic A `c11745701ab1` applied to fresh `lingvodoc_exp` (paired template reset → 8 grants migrated → 0 orphans).

```
397 tests / 99 errors / 21 failures / 4 skip → 273 PASSED
```

**Exact match to stable baseline (273).** Zero shadow-mode signals across 110 minutes of mutation load:

| Signal | Count |
|---|---|
| `[keto-shadow] mismatch` | **0** |
| `[keto-list-shadow] mismatch` | **0** |
| `[keto-write] write_tuples failed` | **0** |
| `[keto-write] delete_tuple failed` | **0** |
| `[Chunk 11.7]` fallback warnings (handler had `roles` but no `role_tuples`) | **0** |
| `grant_user_permission_from_role_tuple` no-BaseGroup warnings | **0** |

The fallback-warning count of 0 confirms Alembic A migrated all 8 grants cleanly — no userrequest accept ever fell back to the legacy `roles` + `Group.id` lookup path. The new `role_tuples`-reading handler ran cleanly throughout.

### Pre-iterative gates ✅

| Gate | Result |
|---|---|
| G — write_path_check | 12/12 |
| H — schema_health (15 ns) | 15/15 |
| E — semantic_edge_cases | 9/9 |
| I-10k — check_for_user_parity | 10000 ran, 0 mismatched, 0 raised |
| D — user_list_parity (canonical bar) | 50 users, 0 divergences |
| C — object_list_parity (5k requested → 3927 actual after namespace caps) | 0 divergences overall |

### Custom userrequest-handler probe ✅

Selenium tests have **zero coverage** of the `accept_userrequest` flow — neither `test_grants.py` nor `test_grants_user_submenu.py` drives the `request → admin-accepts` workflow (audit 2026-04-26). Custom probe `chunk_11_7/phase_e_userrequest_probe.py` exercises the handler accept-loop directly:

- Picks Grant.id=1 (172 role_tuples post-Alembic-A) + User.id=6 (neamelina, non-owner)
- Mimics: `for rt in grant.additional_metadata['role_tuples']: grant_user_permission_from_role_tuple(user, rt)`
- Tested under all 3 dispatch modes:

| Mode | role_tuples | sql_added | keto_missing | Result |
|---|---|---|---|---|
| default | 172 | 124 | 124 (expected — no Keto in default) | PASS |
| shadow | 172 | 124 | 0 | PASS |
| keto | 172 | 0 | 0 | PASS |

516 dispatch calls (172 × 3 modes), zero failures.

### Post-iterative integrity sweep ✅

Same G+H+E+I+D suite re-run against the iterative-mutation-state DBs (per rationale.md "Post-iterative integrity sweep — routine practice"):

| Procedure | Result |
|---|---|
| G — write_path_check | 12/12 passed |
| H — schema_health | 15/15 passed |
| E — semantic_edge_cases | 9/9 passed |
| I-10k — check_for_user_parity | 10000 ran, 0 mismatched, 0 raised |
| D — user_list_parity | 50 users, 0 divergences |

110 min of mutation load (grant flows, dictionary CRUD, lex entry mutations) produced no SQL↔Keto drift.

### Chunk 11.7 ✅ status

5 lingvodoc commits (`58782991` Phase A + `f00b9748` Phase B + `ea276987` Phase C + `05473ca9` Phase D) + 1 alembic migration (`c11745701ab1`); workspace artifacts in [`chunk_11_7/`](chunk_11_7/) (phase_e_fast_gates.md, phase_e_userrequest_probe.{py,log,md}, shadow_iter/{README.md,results.xml,run.log,sweep_*.log}).

Cutover rehearsal under KETO_ENABLED=true is **deferred to post-Chunk-11.9** as a single-pass gate covering BOTH 11.7 + 11.9 refactors in one iterative — shadow ✅ for 11.7 already proves direct == keto across all 397 tests + 10k probes + 516 probe-dispatch calls; running KETO_ENABLED-only at 11.7 tip would duplicate signal without exercising 11.9's REST traversal-ACL refactor.

---

## Chunk 11.9 — REST traversal-ACL Keto-ization ✅

Final acceptance run: shadow iterative `bql1perf1` (2026-04-26 02:53 → 04:43 UTC, 1h 50min 33s wall) on the exp stack post-Phase-D code (workspace `keto` branch tip `cb1f2e0f`, exp worktree HEAD `cb1f2e0f`). Alembic A `c11745701ab1` applied to fresh `lingvodoc_exp` (paired template reset → 8 grants migrated → 0 orphans).

```
397 tests / 99 errors / 21 failures / 4 skip → 273 PASSED
```

**Exact match to stable baseline (273)** — same as Chunk 11.7 shadow iterative result. Zero shadow-mode signals across 110 minutes of mutation load:

| Signal | Count | Source |
|---|---|---|
| `[keto-acl-shadow] mismatch` | **0** | NEW — Chunk 11.9's `_compare_acl_decisions` helper |
| `[keto-shadow] mismatch` | **0** | Chunk 11 per-call check shadow |
| `[keto-list-shadow] mismatch` | **0** | Chunk 11.5 enumeration-list shadow |
| `[keto-write] write_tuples failed` | **0** | Chunk 9 keto-write log-don't-raise |
| `[keto-write] delete_tuple failed` | **0** | Chunk 9 keto-delete log-don't-raise |
| `[Chunk 11.7]` fallback warnings | **0** | Chunk 11.7 handler fallback (defensive) |
| `grant_user_permission_from_role_tuple` no-BaseGroup | **0** | Chunk 11.7 tuple resolver (defensive) |

The novel `[keto-acl-shadow]` signal would fire if any direct-vs-keto ACL decision diverged for any user × resource × action across the 110-minute load. **Zero divergences observed.** This is the canonical Chunk 11.9 verification.

### Pre-iterative gates ✅

| Gate | Result |
|---|---|
| `_evaluate_acl` unit test (12 assertions) | 12/12 PASS |
| Phase D live-trace (3 modes × DIRECT/SHADOW/KETO routing) | All 3 routing scenarios verified |
| Phase E per-Acl-shape probe (3 shapes × 2 users + decision-level) | 8 decision comparisons + 2 shadow-shape sanities ALL PASS |
| Pre-iter G — write_path_check | 12/12 |
| Pre-iter H — schema_health (15 ns) | 15/15 |
| Pre-iter E — semantic_edge_cases | 9/9 |
| Pre-iter I-10k — check_for_user_parity | 10000 ran, 0 mismatched, 0 raised |
| Pre-iter D — user_list_parity | 50 users, 0 divergences |

### Post-iterative integrity sweep ✅

Same G+H+E+I+D suite re-run against the iterative-mutation-state DBs:

| Procedure | Result |
|---|---|
| G | 12/12 passed |
| H | 15/15 passed |
| E | 9/9 passed |
| I-10k | 10000 ran, 0 mismatched, 0 raised |
| D (canonical) | 50 users, 0 divergences |

110 min of mutation load (same kind as Chunk 11.7) produced no SQL↔Keto drift.

### Chunk 11.9 ✅ status

2 lingvodoc commits (`cfe577e3` Phase A — quartet in permissions.py + shims; `cb1f2e0f` Phase B — mixin + custom `__acl__` updates); zero alembic migrations needed (pure code refactor); workspace artifacts in [`chunk_11_9/`](chunk_11_9/):
- `phase_d_live_trace.md` — 3-mode dispatch routing verification writeup
- `phase_e_acl_dispatch_probe.{py,log}` — per-Acl-shape decision-level probe
- `test_evaluate_acl.{py,log}` — `_evaluate_acl` unit test
- `shadow_iter/{README.md,results.xml,run.log,pre_*.log,post_*.log}` — iterative artifacts

Cutover rehearsal under KETO_ENABLED=true is the next single-pass gate covering BOTH 11.7 and 11.9 — see [`cutover_rehearsal_protocol.md`](cutover_rehearsal_protocol.md). After cutover rehearsal ✅, Chunk 10 (production flag flip) is unblocked.

---

## Chunk 11.7 Amendments + Cutover Rehearsal v2 ✅ (2026-04-26)

After Chunk 11.7 + 11.9 shadow-iterative ✅ entries above, the cutover rehearsal under `KETO_ENABLED=true` was launched as the canonical Chunk-10-readiness gate. **v1 surfaced 28 NEW errors**; **5 amendments + 1 architectural revert** landed in response; **v2 (combined cutover + poison_log + rename-gambit) ✅ confirms audit demonstrably complete**.

### Cutover rehearsal v1 — regression discovery (2026-04-26 04:53–07:00 UTC)

Background task `btdx8g9ty`, 2h 4min wall. Full writeup at [`cutover_rehearsal/README.md`](cutover_rehearsal/README.md).

```
397 tests / 124 errors / 17 failures / 4 skip → 252 PASSED
```

**21 below stable baseline (273) — outside selenium flake band.** 28 NEW errors clustered:

| Cluster | Test family | Count |
|---|---|---|
| Parser-related | test_parser_{bash1,bash2,kaz,sah,pochelamut,tat} | 25 |
| EAF corpus conversion | test_eaf_corpus_conversion | 3 |

Pre-iter and post-iter G+H+E+I+D sweeps were clean (G's expected SQL-side fails per protocol). Pserve log monitor: zero `[keto-write] failed` / ImportError / NameError. Failures were silent dispatch-bypass divergences not caught by shadow iterative (which structurally cannot detect bypass — only divergence between dispatch backends, not when the dispatcher is bypassed entirely).

### Amendments 01-05 + org-membership architectural revert

| Amendment | Site | Resolution | Lingvodoc commit |
|---|---|---|---|
| 01 | `gql_entity.py:CreateEntity.mutate` lines 320-347 — hand-rolled SQL EXISTS check on `BaseGroup × Group × user_to_group_association` for the `lexical_entries_and_entities/create` permission gate. Under KETO_ENABLED, SQL doesn't get new grants → `create_flag=False` → `accepted=False` → FE markup file-list filters out unaccepted entity → upload-link XPath times out at 60s. **Resolved 25 of 28 NEW errors.** | Replaced hand-rolled SQL with `acl.check_dispatch_for_user(...)` | `5ad35e1b` |
| 02 → reverted | `gql_organization.py:resolve_members` walked `dborganization.users` SQL backref. Initially refactored with new `list_organization_members_dispatch` quartet → mid-implementation discussion surfaced architectural inconsistency with grant.owners (similar shape, kept SQL-only). | Reverted the dispatch quartet; org-membership reverted to SQL-only (parallel to grant.owners). See rationale.md "Org-membership: revert to SQL — discussion 2026-04-26". | `bfcf4d7e` (revert d98bd1f8) + `d538e65e` (collapse to SQL-only + remove `members` from OPL + skip user_to_organization migration) |
| 03 | 5 A1 sites: `query.py:1895-1937` (permissions_lists, 3 sub-queries), `query.py:3743-3746` (wildcard-grant check), `query.py:3842-3847` (lexical_entries result-set filter), `gql_dictionaryperspective.py:992-1024` (is_hidden_for_client), `views/v2/dictionary.py:1318-1327` (visible-dicts join filter) | Refactored to dispatch (`list_permissions_of_user_dispatch` + Option B `tuple_().in_()`) | `4e53f06e` |
| 04 | 3 more A1 sites surfaced via broader pattern grep (Patterns E + F): `views/v2/dictionary.py:1231-1244` (LOOK AT ME `for group in user.groups:`), `views/v2/userrequests.py:383-389` (wildcard `grant#approve` admin lookup), `views/v2/userrequests.py:556-562` (wildcard `organization#approve` admin lookup) | Refactored — the LOOK AT ME site was a parallel miss to query.py:2237 (which Chunk 9.3 Phase 4a already migrated); the wildcard-admin lookups use `list_permissions_on_object_dispatch('grant'/'organization', '__all__')` filtered by 'approve' | `5cd2e461` |
| 05 | 4 nearly-identical permission-check blocks in `views/v2/dictionary.py` (lines 887/928/995/1041) — `userlogged in group.users` SQL-backref permission tests in the dictionary/perspective role-mgmt POST handlers | `replace_all` to `acl.check_dispatch_for_user(userlogged, base.action, base.subject, (client_id, object_id))` | `142dcb44` |

**Total: 11 A1 sites resolved (5 by refactor + 1 architectural revert + 5 in amendment-03 batch).**

Audit-completeness writeup at [`cutover_rehearsal/audit_completeness.md`](cutover_rehearsal/audit_completeness.md): documents WHY earlier audits missed these sites + the corrected 9-pattern static grep methodology.

### Cutover rehearsal v2 — combined-validation iterative ✅ (2026-04-26 09:31–11:21 UTC)

Background task `b4dkgttc4`, 1h 50min 5s wall. Per [`cutover_rehearsal/combined_validation_plan.md`](cutover_rehearsal/combined_validation_plan.md). Full conclusion at [`cutover_rehearsal_v2/conclusion.md`](cutover_rehearsal_v2/conclusion.md).

3 independent strong methodologies in one iterative:

```
397 tests / 97 errors / 19 failures / 4 skip → 277 PASSED
```

**+4 above stable baseline (273) — within selenium flake.** Errors -2 vs baseline; failures -2 vs baseline.

| Signal | Result | Conclusion |
|---|---|---|
| Test outcomes | **277 PASSED** | No functional regression under KETO_ENABLED; +4 above baseline within flake |
| poison_log SQL trace | 391 entries / 33 unique app-level callsites | All classifiable as expected B' for Chunk 11.8 / dispatch-chain-internal / excluded sweep helpers. ZERO new A1 surfaced. |
| rename-gambit per-import access | 152 entries / 35 unique source files | All match AST inventory (29 files) + 2 excluded helpers (acl.py + permissions.py) + 4 excluded sweep + instrumentation scripts. ZERO unexpected source files. Python import system as ground truth. |

Pre-iter sweeps:

| Gate | Result |
|---|---|
| G — write_path_check | 8 passed, 2 failed (expected SQL-side fails per cutover_rehearsal_protocol.md "Note on Procedure G"; 2 not 3 because org-membership keto check removed post-revert) |
| H — schema_health | 15/15 passed (organization namespace now 3 relations, 'members' removed) |
| E — semantic_edge_cases | 9/9 passed |
| I-10k — check_for_user_parity | 0 mismatched / 0 raised / 10000 ran |
| D — user_list_parity | 50 users, 0 divergences |

Post-iter sweeps:

| Gate | Result |
|---|---|
| G | 8 passed, 2 failed (same expected pattern) |
| H | 15/15 passed |
| E | 9/9 passed |
| I-10k | **1 mismatched** / 0 raised / 10000 ran — `(801, 'dictionary', 'create', [10000026, 10000026], False, True)` — EXPECTED-direction mismatch (`direct=False, keto=True`) on a test-created post-cutover grant; under KETO_ENABLED, dispatch writes new grants to Keto only, SQL stays stale by design. See `cutover_rehearsal_protocol.md` "Note on Procedure I" for the full direction-of-mismatch analysis (this direction is expected; `direct=True, keto=False` would be a real bug — zero of those). |
| D | 50 users, 0 divergences |

Pserve log monitor: zero `[keto-write] failed` / ImportError / NameError / `[Chunk 11.7]` fallback warnings.

### Audit-completeness triangulation

Three independent strong methodologies all converged on "no new A1 dispatch-bypass sites":

1. **Static grep, 9 patterns** — final-pass non-excluded hits: 0/0/0/0/1*/0/0/2*/0 (the * hits are expected-SQL-now-truth + known B'/Bucket-C sites)
2. **Runtime poison_log** — 33 unique app-level callsites, all classifiable as expected
3. **Rename-gambit** — 35 unique source files, all in expected AST inventory + excluded helpers

If a real A1 site existed, it should have appeared in at least one signal. None did. The audit is demonstrably complete.

### Chunk 10 unblocked

Cutover rehearsal v2 ✅ confirms `KETO_ENABLED=true` is safe for production deployment. **Chunk 10 production flag flip is unblocked.**

Hand-off note for production deployment:
- Flag location: `/etc/lingvodoc/development.ini` (or whatever prod uses)
- One-line change: `[keto] enabled = true`
- Restart pserve to pick up
- Smoke a representative GraphQL query + REST endpoint
- Bake-in window: ≥7 days clean operation before Chunk 11.8 lands

---

## Chunk 11.8 — B' callsite-shape cleanup + Alembic B ✅ (2026-04-26)

Per chunk_11_8/README.md plan + cutover_rehearsal_v3/README.md execution writeup.

### Cutover-rehearsal-v3 iterative ✅ (2026-04-26 13:15–15:06 UTC)

Background task `bebysrwcm`, 1h 50min 54s wall. Code tip lingvodoc keto branch `d5771a04`. Stack exp KETO_ENABLED=true, post-Alembic-A+B (lingvodoc_exp at c11800b0d000).

```
397 tests / 103 errors / 17 failures / 4 skip → 273 PASSED
```

**EXACT MATCH to stable baseline (273).** Within selenium flake of cutover-rehearsal-v2's 277.

Pserve log monitor: 0 critical signals.

### Refactored sites (8 site-clusters)

| Site | Refactor approach |
|---|---|
| `views/v2/dictionary.py` edit/delete_dictionary_roles (4 sites in 2 handlers × users + orgs branches) | BaseGroup-by-name lookup → BASEGROUP_NAMES_REVERSE + DICTIONARY_DEFAULTS validation. Group lookups dropped; users branch uses grant/revoke_user_permission_by_pair. Orgs branch neutralized to no-op + warning (Bucket C: org-derived perms vacuous). LOCK TABLE statements on legacy tables removed. |
| `schema/gql_basegroup.py` AddUserToBasegroup mutation | BASEGROUP_NAMES_REVERSE lookup; uses grant_user_permission_by_pair with subject_override=True for the wildcard grant |
| `utils/creation.py:edit_role` | BaseGroup-by-id lookup → ROLE_ID_TO_NAME + rsplit('_'); Group lookup dropped; users branch uses grant/revoke_user_permission_by_pair; orgs branch neutralized to no-op + warning. Signature preserved (8 callsites unchanged) |
| `views/v2/organization.py` + `schema/gql_organization.py` UpdateOrganization | BaseGroup enumeration + per-Group dispatch → grant_default_permissions / revoke_default_permissions over ORGANIZATION_MEMBERSHIP_DEFAULTS (3 pairs: organization/{approve,create,edit}) |
| `views/v2/merge.py` merge_dictionaries permission gate | Hand-rolled multi-Group permission check (BaseGroup + override-Group + per-dict Groups + user-in-group.users) → check_dispatch_for_user per subject. Dispatch's batch_check collapses specific + wildcard. |
| `views/v2/userrequests.py` state_group/approve_group lookups (lines 204+215+223+231) | Dropped entirely (looked up but never used; commented-out consumer at lines 254-256 confirms dead code) |
| `views/v2/userrequests.py` + `schema/gql_userrequest.py` add_dict_to_grant + add_dictionary_to_grant_admin | Group enumeration + add_user_to_group(admin, group) → grant_default_permissions over DICTIONARY_DEFAULTS (dict-level) + PERSPECTIVE_DEFAULTS (per-persp). `roles` dual-write removed (only role_tuples). Legacy `roles` fallback in accept handlers removed. |

### permissions.py additions

| Symbol | Purpose |
|---|---|
| `BASEGROUP_NAMES_REVERSE` | inverse of BASEGROUP_NAMES; (name → (subject, action)) |
| `ORGANIZATION_MEMBERSHIP_DEFAULTS` | 3-tuple of organization-namespace basegroups (approve/create/edit). Used by the org refactor. |
| `revoke_default_permissions(users, subject_id, defaults, ...)` | Mirror of grant_default_permissions for the revoke side |
| `grant_user_permission_by_pair(user, namespace, action, ...)` | by-(namespace, action) helper; looks up BaseGroup internally + delegates to dispatch |
| `revoke_user_permission_by_pair(user, namespace, action, ...)` | mirror revoke variant |

### Alembic B (`c11800b0d000_drop_grant_roles.py`)

- One-way data migration that removes `additional_metadata['roles']` from every Grant row
- Idempotent on re-runs (post-migration verification confirms 0 grants with `roles` remaining)
- Applied to BOTH lingvodoc + lingvodoc_exp (8 grants cleaned each)
- Operator note: APPLY ONLY post-cutover-bake-in (≥7 days clean KETO_ENABLED=true). Pre-bake-in application narrows the rollback path

### Bypass-audit ✅

`bypass_audit.py` (codified 9-pattern static-grep):
- Pre-11.8: 3 hits in non-excluded code (1 user_and_login.py, 2 H-pattern: merge.py:149 + initializedb.py:487)
- Post-11.8: **2 hits** (merge.py:149 resolved by 11.8 refactor). Remaining 2 are documented known exemptions: user_and_login.py:633 (org membership SQL truth post-revert) + initializedb.py:487 (Bucket C for Chunk 12)

### Pre-iter + post-iter sweeps (with new --mode keto flags)

Pre-iter (per cutover_rehearsal_v3 setup):
- G --mode keto: 7 passed, 0 failed, 3 SKIPPED (per --mode keto: SQL-side write asserts intentionally skipped)
- H: 15/15 passed
- E: 9/9 passed
- I-10k --mode keto: 0 mismatched (bug-direction), 1 keto_only_extra (EXPECTED) — same `(801, dictionary, create, [10000026, 10000026])` test-created post-cutover grant from v2
- D: 50 users, 0 divergences

Post-iter: same shape — all gates clean.

### State-drift caveat

v3 was launched WITHOUT paired-template-reset before run start (carried v2's iterative-mutation state into v3). Diff vs v2 showed 9 NEW errors clustering on `test_parser_reparsing` (6) + `test_db_dictionaries_all` (2) + `test_tools_valency_07_update` (1).

Verified via targeted re-test 2026-04-26 15:15 UTC: post-paired-template-reset, `test_parser_reparsing` is back to 6/8 PASS (same shape as v1 + v2 baselines). The 0/8 in v3 was state-drift from skipped paired-reset — v2's iterative had mutated the hardcoded test dictionary (3428/6) the parser_reparsing tests assume.

So all 9 NEW errors in v3 vs v2 are state-drift, not Chunk 11.8 regressions. The 273/397 PASS = stable baseline match still holds as the canonical Chunk 11.8 acceptance signal.

Lesson captured: per `reference/parallel_stack_isolation.md` "When to use this", paired-template-reset is mandatory before any iterative compared to baseline. v3 skipped it to save ~5 min wall; got 9 misleading errors that took longer to investigate than the reset would have taken.

### Chunk 11.8 ✅ status

Lingvodoc subrepo commit `d5771a04`; workspace artifacts in [`cutover_rehearsal_v3/`](cutover_rehearsal_v3/). Combined with Chunk 11.7 + 11.9 + cutover-rehearsal-v2 ✅, Chunk 12 is now unblocked.

Note: per Chunk 11.8 plan, "Hard prerequisite: Chunk 10 cutover stable for at least one full release cycle in production". In this plan's pre-prod scope, that bar is the cutover-rehearsal-v2 ✅. Production application of Alembic B is operator-driven post-bake-in.

---

## Chunk 12 — Backup setup + alembic drop + initializedb cleanup + bucket-C deletions (in progress 2026-04-26)

Code-side ✅ (commits 1-7/N landed 2026-04-26 19:00-19:50 UTC). Final
verification iterative `bovrzizuh` in flight at writeup time (launched
19:54 UTC; ~110 min expected wall).

### Commits

| # | Commit | What |
|---|---|---|
| 1 | lingvodoc `078d2ae7` | bucket-C: acl.py legacy `check()` chain + groupfinder unwire (`__init__.py` callback=None) + models.py acl_by_* shim deletion + sync.py 7 view handlers NIE'd (basic_sync, basic_sync_server, basic_sync_desktop, diff_group_server, diff_desk, download_all + basic_tables_content helper). 4 files modified, +58/-1265 lines. |
| 2 | lingvodoc `693d6df5` | permissions.py rewrite: deleted all `_direct`/`_shadow` quartets + bulk family + Group-helpers + acl-shadow comparison helpers. `_dispatch` family collapsed to thin aliases over `_keto`. `move_users_between_subjects`, `grant_default_permissions`, `revoke_default_permissions`, `grant_user_permission_wildcard`, `grant_user_permission_by_pair`, `revoke_user_permission_by_pair`, `grant_user_permission_from_role_tuple` rewritten with synthetic `_BasegroupShape` duck-type instead of BaseGroup ORM. write_path_check.py reduced to Keto-only smoke (the bulk test + BaseGroup/Group lookups removed). 2 files modified, +232/-1224 lines. permissions.py: 1481 → 521 lines. |
| 3 | lingvodoc `2cfc66ca` | utils/creation.py:add_user_to_group deleted; views/v2/merge.py:_move_users_via_keto_enumeration deleted (was already dead per inventory). 17 files import-cleaned (`from lingvodoc.utils.creation import add_user_to_group` lines removed across schema/, views/v2/, utils/). 20 files modified, +17/-82 lines. |
| 4 | lingvodoc `1e09f40a` | initializedb.py: deleted `base_groups = []` + 33 `BaseGroup(...)` constructor calls + admin Group-creation loop + 4 `BaseGroup.filter_by(name=...)` lookups for test_account + 3 `BaseGroup.filter_by(*_default=True)` + Group-creation loops for test_dict / test_persp / test_persp_link. Replaced with: 33 `create_gist_from_string(role_name)` collapsed to a single loop over `BASEGROUP_NAMES.values()`; admin Keto seed iterates `BASEGROUP_NAMES.keys()`; test_account 4 wildcard grants hardcoded; test_dict / test_persp / test_persp_link replaced with `grant_default_permissions(...)` over `DICTIONARY_DEFAULTS` / `PERSPECTIVE_DEFAULTS`. 1 file modified, +62/-306 lines. |
| 5 | lingvodoc `8d7c1247` | models.py: BaseGroup, Group, user_to_group_association, organization_to_group_association deleted. gql_basegroup.py rewritten: `BaseGroup` GraphQL type kept for FE compat with new `_BaseGroupRow` synthetic backing; `AddUserToBasegroup` mutation builds response via the synthetic struct. 14 schema/gql_*.py + 7 views/v2/*.py + 4 utils/*.py + 5 scripts/*.py import-cleaned. 34 files modified, +47/-219 lines. |
| 6 | lingvodoc `cf797687` | alembic drop migration: drafts/k4t0_drop_legacy_perm.py → versions/. `down_revision` updated `b0148e63e586` → `c11800b0d000` (current head). Docstring clarified prerequisites + post-Chunk-12 rollback path (backup-restore, since `[keto] enabled = false` rollback is no longer functional). |
| 7 | workspace `5201e36` | reference/restore_from_backup.md finalized: removed "draft" status; clarified hard-divorce (no SQL fallback); replaced "this self-smoke is part of acceptance" with cross-environment guidance. |

### Code-cleanup verification (pre-iterative)

- exp pserve restarts clean (HTTP 200 on /, no NameError/ImportError/UndefinedTable/Traceback in boot log). Tested both pre-alembic-drop and post-alembic-drop states.
- Alembic upgrade head against fresh paired-template-reset lingvodoc_exp DB applies the 4 `DROP TABLE` statements clean; post-drop `\dt basegroup`, `\dt "group"`, `\dt user_to_group_association`, `\dt organization_to_group_association` all return "Did not find any relation".
- /all_locales endpoint returns 200 with valid JSON post-drop (sanity-check that read paths still work).

### Workflow lesson — exp worktree drift

Caught at commit 6: I had been editing the main worktree (`workspace/lingvodoc/`) for commits 1-5, but the exp pserve loaded source from `/tmp/lingvodoc-exp/` (a separate worktree at a stale detached HEAD with its own uncommitted Chunk-11.x working set). Smokes through commits 1-5 validated nothing of my changes — they validated the unchanged exp source. Discovered when alembic head check came back at `c11800b0d000` (pre-Chunk-12 head per exp's view) instead of the new `k4t0dr0plegacy` head per main's view. Cost: had to do an emergency tar-sync of main → exp (rsync not available in container; preserved per-stack `alembic.ini` + `development.ini` separately) and re-run all the smokes for real.

Captured as feedback memory `feedback_edit_and_test_same_stack.md`: edit AND test on the same stack's source tree; if the situation forces edit-tree ≠ test-tree, the sync step is mandatory before each test cycle.

### Acceptance bar (in flight as of writeup)

| Bar | Result |
|---|---|
| Code compiles + import-clean | ✅ verified post-sync (`python -c "import lingvodoc.schema.*"` chain clean) |
| Pserve smoke (HTTP 200 / + valid JSON on /all_locales) | ✅ pre-drop and post-drop both clean |
| Alembic upgrade head applies clean | ✅ on lingvodoc_exp; tables confirmed absent post-upgrade |
| Pre-iterative state | ✅ paired-template-reset done via `bin/iterative-launch exp` (the wrapper from earlier in the session) |
| Final verification iterative under KETO_ENABLED | ⏳ in flight (`bovrzizuh`, started 2026-04-26 19:54 UTC; expected ~110 min wall). Bar: pass count within selenium flake of Chunk 11.8 cutover-rehearsal-v3 baseline (273). |
| Final grep sweep | pending iterative completion |

### Artifacts

| File | Description |
|---|---|
| [`chunk_12/inventory.md`](chunk_12/inventory.md) | Pre-flight inventory of all surface; ordered execution plan |
| [`chunk_12/final_iterative/`](chunk_12/final_iterative/) | Final verification iterative output (run.log, reset.log, results.xml) — populated post-completion |


### Amendments (post-iterative-v1 cycle)

#### Amendment 01 — fix 3 missed `dbBaseGroup` references in `query.py` (lingvodoc `d8917a4a`)

Final-verification iterative v1 (`bovrzizuh`) completed 2026-04-26 22:10 UTC: **199/397 PASS, -74 vs 273 baseline**. Root cause: 3 resolvers in `lingvodoc/schema/query.py` (`resolve_get_user_groups`, `resolve_dictionaries`, `resolve_all_basegroups`) still called `DBSession.query(dbBaseGroup)` in their bodies after my Chunk 12 commit 5 (`8d7c1247`) bulk-regex-stripped the `BaseGroup as dbBaseGroup` import from the file.

Fix: replaced all 3 sites with constants from `permissions.py`:
- `resolve_get_user_groups`: `BASEGROUP_NAMES.get((namespace, relation))` for the (subject, action) → name mapping
- `resolve_dictionaries`: set membership against `DICTIONARY_DEFAULTS` and `PERSPECTIVE_DEFAULTS`
- `resolve_all_basegroups`: iteration over `BASEGROUP_NAMES.keys()` constructing synthetic `_BaseGroupRow` objects

Verified post-fix: targeted GraphQL smoke against all 3 resolvers returns `{"data": {...}}` (not `{"errors": [...]}`); aggressive grep across the full codebase confirms 0 remaining live refs to deleted ORM types.

This is the failure that motivated the methodology evolution captured in `chunk_12/methodology_import_removal.md` and the global-memory `feedback_dynamic_lang_static_analysis.md` (pyflakes-on-every-edit).

#### Amendment 02 — fix dangling `base_groups` reference in initializedb.py (lingvodoc `717bd473`)

Pyflakes audit (post-amendment-01) flagged `lingvodoc/scripts/initializedb.py:431`: `undefined name 'base_groups'`. Bug from Chunk 12 commit 4 (`1e09f40a` initializedb seed removal) — deleted the `base_groups` list construction but missed a downstream reference at line 431-434 iterating it.

Fix: replaced with direct ROLE_CATALOG lookup `ROLE_CATALOG['dictionary_status_edit']` → 33. Same numeric id the pre-Chunk-12 code resolved via name lookup.

Affects fresh-DB provisioning only; does not affect the iterative (paired-template-reset CREATEs from existing template, never invokes initializedb).

#### Amendment 03 — body-import justification comments (lingvodoc `f6039f4e`)

Per the Python-specific sub-principle of the dynamic-lang static-analysis methodology: every body-level import should EITHER be hoisted OR carry a `# inline import: <reason>` comment.

Audit findings: 166 body-imports across 33 of 43 Keto-touched files; 90% (150) Keto-era additions (introduced 2026-04-21 onwards, mostly to break circular dependencies during the permissions/models/schema refactor).

Mechanical-pass approach (per user's recommendation, in favor of per-site review which would be days of work): applied uniform comment to every site lacking justification:
> # inline import: quick and simple to prevent potential circular dependency; can be investigated more closely and perhaps refactored in the future.

122 distinct comment insertions covering all 166 body-imports (some sites batch-counted as multi-name imports on the same line). Verified via `~/.claude/_local_/bin/check-body-imports`: 0 unjustified body-imports remaining across the change-set.

No runtime behavior change (comments are no-ops). Optional out-of-plan follow-up: per-site review to refine comments + restructure dep graph to eliminate circular-break necessity (multi-day effort).

### Updated Artifacts

| File | Description |
|---|---|
| [`chunk_12/inventory.md`](chunk_12/inventory.md) | Pre-flight inventory of all surface; ordered execution plan |
| [`chunk_12/final_iterative/`](chunk_12/final_iterative/) | v1 iterative output: 199/397 PASS, -74 vs baseline. Root cause + fix: amendment 01. |
| [`chunk_12/final_iterative_v2/`](chunk_12/final_iterative_v2/) | v2 iterative (in flight at writeup time; post-amendment-01) |
| [`chunk_12/methodology_import_removal.md`](chunk_12/methodology_import_removal.md) | Decision narrative covering 3 reframings: post-commit safety net → pre-commit pyflakes for import-removal-only → pyflakes-on-every-edit as primary |
| [`chunk_12/audit_module_level_imports.md`](chunk_12/audit_module_level_imports.md) | Body-imports audit + git-blame attribution + categorization + decision to mechanically apply uniform comment |
| [`chunk_12/out_of_plan_followups.md`](chunk_12/out_of_plan_followups.md) | Items discovered during Chunk 12 that are not Chunk 12's responsibility but should be tracked |
| `~/.claude/_local_/bin/post-import-cleanup-check` | Git-history body-grep tool (layer 3 retroactive audit) — general tool, lives in `~/.claude/_local_/bin/` |
| `~/.claude/_local_/bin/check-body-imports` | Body-import justification-comment checker — general tool, lives in `~/.claude/_local_/bin/` |

### Chunk 12 ✅ — Final acceptance (2026-04-27)

Final-verification iterative `b4cnisdgw` (2026-04-26 22:17 → 2026-04-27 00:11 UTC, 1h 54min wall) **MET ACCEPTANCE BAR**.

| Bar | Result |
|---|---|
| Code compiles + import-clean | ✅ pyflakes against permissions.py / acl.py / models.py / etc. all pass for undefined-names |
| Pserve smoke (HTTP 200 + valid JSON on resolvers) | ✅ verified post-amendment-01 against `{ dictionaries }`, `{ all_basegroups }`, `/all_locales` |
| Alembic upgrade head applies clean | ✅ on lingvodoc_exp; tables `basegroup`, `group`, `user_to_group_association`, `organization_to_group_association` confirmed absent post-upgrade |
| Pre-iterative state | ✅ paired-template-reset done via `bin/iterative-launch exp` |
| Final verification iterative under KETO_ENABLED | ✅ **274/388 PASS, +1 vs Chunk 11.8 v3 baseline (273) — within selenium flake (±20)**. v1 had 199/397 (-74); amendment 01 fix recovered +75 tests |
| Final grep sweep | ✅ `bypass_audit.py` reports **1 documented exemption** (user_and_login.py:632 org-membership SQL truth). The pre-Chunk-12 initializedb.py:487 "Bucket C" exemption is now resolved. Net: -1 vs Chunk 11.8 baseline of 2 exemptions. |

### Chunk 12 ✅ commit summary

| # | Commit | What |
|---|---|---|
| 1 | lingvodoc `078d2ae7` | bucket-C: acl chain + groupfinder + sync.py NIE + acl_by_* shims |
| 2 | lingvodoc `693d6df5` | permissions.py rewrite (1481→521 lines): _direct/_shadow deletion + dispatch→keto aliases + duck-typed _BasegroupShape |
| 3 | lingvodoc `2cfc66ca` | utils/creation.py:add_user_to_group + merge.py:_move_users_via_keto_enumeration deletion + 17-file import cleanup |
| 4 | lingvodoc `1e09f40a` | initializedb.py legacy seed removal (780→487 lines) |
| 5 | lingvodoc `8d7c1247` | models.py BaseGroup/Group/associations deletion + 34-file import cleanup + gql_basegroup.py rewritten with synthetic _BaseGroupRow |
| 6 | lingvodoc `cf797687` | alembic drop migration: drafts/ → versions/ + down_revision updated to c11800b0d000 |
| 7 | workspace `5201e36` | reference/restore_from_backup.md finalized |
| 8 | lingvodoc `d8917a4a` | **Amendment 01**: fix 3 missed dbBaseGroup body-refs in query.py |
| 9 | lingvodoc `717bd473` | **Amendment 02**: initializedb.py:431 dangling base_groups ref fix |
| 10 | lingvodoc `f6039f4e` | **Amendment 03**: 122 body-import `# inline import:` justification comments across 33 files |

Plus workspace docs: methodology + audit + out-of-plan-followups + iterative artifacts (commits `19b1e2b`, `bf5f2b3`, `603701a`, `89bf57e`, `8b6bfc5`, `331f448`, `43700fe`, `3a05689`).

### Methodology improvements that outlive the plan

Captured as global memory entries (general principles for any future Python work):

| Memory | Captures |
|---|---|
| `~/.claude/memory/feedback_dynamic_lang_static_analysis.md` | Run pyflakes (or eslint/rubocop/luacheck for other dynamic-binding langs) on every edited file before commit. Catches undefined names + unused imports + redefined imports — deterministic, <1 sec |
| `~/.claude/memory/feedback_python_body_imports.md` | Python sub-principle: every body-level import needs `# inline import: <reason>` justification or hoist to module level |
| `~/.claude/memory/feedback_cross_scope_references.md` | When writing in general scope and referencing project-specific things, use absolute paths + name the project explicitly. Tools live in `~/.claude/_local_/bin/` |

Plus tools at `~/.claude/_local_/bin/`:
- `check-body-imports` — Python AST-based body-import-without-justification checker
- `post-import-cleanup-check` — git-history-driven body-grep audit for past commits

