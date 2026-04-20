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

## Chunk 7 — `check_keto()` function body (partial — bullets 1–3 of 5)

Verified the three pre-check bullets that don't require Keto to be populated. Bullets 4 (deactivated-user gate) and 5 (parity spot-check vs `check_direct`) are deferred until Chunk 6 (`migrate_to_keto.py`) is executed and Keto contains real grant data — without that, the main check path always returns False and the "deactivated user denies even when grants exist" / "Keto matches SQL" semantics can't be exercised.

Pre-check verification ran via [/tmp/check_keto_acceptance.py](/tmp/check_keto_acceptance.py) (one-off helper, not committed) which uses `pyramid.paster.bootstrap('development.ini')` to get a request context, then drives `check_keto()` directly.

Note: chunk title in plan.md remains unmarked (no ✅) — `(draft)` removed since the design is finalized, but full acceptance is not yet demonstrated. ✅ comes after Chunks 6 + 11 expand the tested surface.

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

### Deferred: bullets 4 + 5

Bullet 4 (deactivated-user gate) needs at least one tuple in Keto where user_id=141 has a grant — to verify the deny gate fires *despite* a matching grant. Currently no tuples in Keto for user 141.

Bullet 5 (20-tuple parity spot-check vs `check_direct`) needs Keto to contain the equivalent of all SQL grants — i.e., the migration script in Chunk 6 must have run.

Both will be added here when Chunk 6 is executed and Keto is populated.
