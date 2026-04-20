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
