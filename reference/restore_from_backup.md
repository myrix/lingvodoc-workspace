# Restoring lingvodoc from backup (post-Keto)

End-to-end procedure for restoring lingvodoc to operation from `pg_dump`
backups, in the post-Keto-cutover world (Chunk 12 of
`plans/2026_04_14_keto_permissions/`).

This runbook is **draft**. The cron-side and operational-monitoring
specifics are server-environment-dependent and will firm up during Chunk
12 execution. Pre-cutover (current state) the only relevant change vs.
the pre-Keto restore procedure is the addition of step 3 (Keto restore)
and step 5 (reconcile).

## Backup invariants (recap from rationale.md)

Per the [Backup strategy](../plans/2026_04_14_keto_permissions/rationale.md)
discussion, post-cutover backups follow **Option B**: separate `pg_dump`
of Keto's database immediately after the main DB dump in the same cron
script, with reconciliation on restore to handle the cross-store window.

The chosen tradeoffs:
- Permission state is genuinely captured separately (consistent with the
  hard-divorce requirement — SQL `user_to_group_association` is no
  longer the source of truth for permissions).
- Cross-store window between the two dumps creates inconsistency that
  reconciliation handles (orphan tuples dropped; missing tuples for
  objects that lived only in the cross-window are accepted as a rare
  recovery case — operator paths cover them).

## Cron addition (server-side)

Production server's nightly backup script — typically wraps the existing
main DB dump like:

```bash
TS=$(date +%Y%m%d-%H%M%S)
pg_dump lingvodoc | xz -9 > /backup/lingvodoc-${TS}.sql.xz
# Keto dump goes immediately after (Chunk 12 addition):
pg_dump keto | xz -9 > /backup/keto-${TS}.sql.xz
```

Both dumps share the same `${TS}` suffix → restore procedure pairs them
by timestamp. Storage cost: Keto's database is small (`relation_tuples`
table + Keto metadata) — expect ~1/10 the size of the main DB.

The cron script itself lives **server-side**, not in the repo. This doc
is the canonical reference for what to add.

## Restore procedure

Assumes a fresh-or-clean target environment with PostgreSQL + Keto +
Python venv already set up (typical post-rebuild state).

### Step 1 — Stop the application services

```bash
sudo systemctl stop lingvodoc      # or whatever process manager runs pserve / gunicorn
sudo systemctl stop keto
```

Application stopped first so no in-flight requests see the partial
restore state. Keto stopped so Step 3 can drop+recreate its database
without "database is being accessed by other users" errors.

### Step 2 — Restore the main DB

```bash
sudo -u postgres psql -c "DROP DATABASE IF EXISTS lingvodoc;"
sudo -u postgres psql -c "CREATE DATABASE lingvodoc;"
xzcat /backup/lingvodoc-${TS}.sql.xz | sudo -u postgres psql lingvodoc
```

The `${TS}` is the chosen backup timestamp (use the latest paired pair
from `/backup/`).

### Step 3 — Restore the Keto DB

```bash
sudo -u postgres psql -c "DROP DATABASE IF EXISTS keto;"
sudo -u postgres psql -c "CREATE DATABASE keto;"
xzcat /backup/keto-${TS}.sql.xz | sudo -u postgres psql keto
```

Same `${TS}` as Step 2 — pairs the dumps by timestamp.

### Step 4 — Start Keto

```bash
sudo systemctl start keto
# Wait for the daemon to be ready
until curl -fsS http://127.0.0.1:4466/health/ready 2>/dev/null | grep -q '"status":"ok"'; do
    sleep 1
done
echo "Keto ready"
```

Keto starts before the application because Step 5 (reconciliation) calls
Keto, and the application needs Keto answers to serve requests.

### Step 5 — Run reconciliation

```bash
cd /path/to/lingvodoc-backend
/path/to/venv/bin/python -m lingvodoc.scripts.reconcile_keto production.ini
```

The reconciliation script (Chunk 11):
- Walks every Keto tuple per namespace
- For each non-wildcard tuple, checks the corresponding main DB row
  exists (by namespace-to-table mapping)
- Drops orphan tuples (whose subject objects no longer exist in main DB)
- Skips wildcard tuples (object='__all__' has no concrete subject_id to
  verify)

**What reconciliation handles**: the cross-store dump-window drift —
objects deleted between the main-DB dump and the Keto dump have stale
Keto tuples; reconciliation drops them.

**What reconciliation does NOT do**: never adds missing tuples (per the
hard-divorce requirement — SQL is no longer the source of truth for
permissions). Missing tuples are handled by the operator-recovery paths
below.

Expected output: per-namespace `walked / kept / dropped / wildcard`
counts. On a clean restore (no recent activity around the backup
window), `dropped` should be near zero. Performance bar: <30 min for
~440k tuples; the validated dry-run result is ~5 min on the dev DB.

**Optional count parity sanity-check** after reconciliation, before
Step 6: run the comparison described in
[keto_sql_count_parity.md](keto_sql_count_parity.md) — Keto tuple
count should equal `user_to_group_association` +
`user_to_organization_association`. A mismatch at this stage points
at a reconcile over-drop (walked too many as orphans) or a backup-pair
inconsistency (the two dumps weren't close enough in time); either
warrants investigation before the application is exposed.

### Step 6 — Start the application

```bash
sudo systemctl start lingvodoc
```

### Step 7 — Smoke verification

A few permission checks confirm post-restore state is sane:

```bash
# Anonymous-view check on a known Published perspective:
curl -s "http://localhost:6543/dictionary/<known_cid>/<known_oid>/perspective/<persp_cid>/<persp_oid>/lexical_entries"
# Should return 200 with entries (not 403).

# Admin login (modis / G59TVXu2unvbtg on dev; production creds elsewhere):
curl -c /tmp/admin-cookies.txt -X POST http://localhost:6543/signin \
    -H "Content-Type: application/json" \
    -d '{"login":"<admin>","password":"<password>"}'

# Then a permission-gated GraphQL query that exercises check_keto():
curl -b /tmp/admin-cookies.txt -X POST http://localhost:6543/graphql \
    -d '{"query":"query { dictionary(id: [<cid>, <oid>]) { roles { roles_users { user_id roles_names } } } }"}'
# Should return populated roles_users (not [] for an admin user).
```

If both succeed, restore is complete. Application back in service.

## Accepted asymmetries (why some "weird" cases are intentional)

The cross-store dump window means a few rare scenarios produce surprising
post-restore state. These are documented as **acceptable** trade-offs of
Option B; they are NOT bugs to fix in the restore procedure:

| Scenario | Outcome at restore | Recovery |
|---|---|---|
| Tuple granted between dumps for object created between dumps | Orphan tuple → removed by reconciliation in Step 5 | Operator re-grant via in-app mutation if user complains |
| Tuple granted between dumps for object that existed at T1 (main-DB dump time) | Tuple persists (extra grant compared to main-DB-T1 state) | None needed — extra grant for an existing object |
| Tuple revoked between dumps (object exists at T1) | Tuple missing in restored Keto (revocation effectively persisted) | None needed — revocation persisted as desired |
| Object existed at T1, deleted between T1-T2 (eager Keto-tuple delete fired during the deletion) → restored to T1 | Object exists in main DB but no Keto tuples for it → owner can't access | Operator recovery (below) |
| User existed at T1, deleted between T1-T2 → restored | Tuples for this user are missing in Keto | Same as above |

## Operator recovery paths (for the "deleted-between-dumps" cases)

When the rare missing-tuple case occurs in production restore, recovery
is operator-driven. Several paths cover different cases:

| Path | Best for | Cost |
|---|---|---|
| Other user with same access re-grants via the app's normal mutations (`add_dictionary_roles` / `add_perspective_roles`) | Multi-user shared resources (most dictionaries with editors, all org-shared perspectives) | Low — uses the app UI / normal API |
| Admin uses the retained `AddUserToBasegroup` GraphQL mutation | Wildcard-level basegroup grants (all-objects for a given subject/action) | Low — familiar app API |
| Admin uses Keto REST API: `curl -X PATCH http://127.0.0.1:4467/admin/relation-tuples ...` | Object-specific single-owner private resources | Requires server shell access |
| Admin uses Keto CLI: `keto relation-tuple create dictionary:<cid>_<oid> edit User:<uid>` | Same as above | Slightly nicer than curl |
| Admin direct SQL on Keto's `relation_tuples` table | Last resort if Keto API unavailable | Crude but works |

In practice, the multi-user-resource case dominates and recovery via the
normal app API is enough.

## Smoke test for the runbook itself (development environment)

To validate this runbook end-to-end before relying on it in production:

1. On a dev container, take fresh dumps:
   ```bash
   pg_dump lingvodoc | xz -9 > /tmp/lingvodoc-test-restore.sql.xz
   pg_dump keto       | xz -9 > /tmp/keto-test-restore.sql.xz
   ```
2. Generate some "between dumps" drift artificially:
   - Create a dictionary, grant a user permission on it (creates a Keto
     tuple referencing the new object).
   - Delete a different object (eager Keto-tuple delete fires).
3. Walk through Steps 1-7 using the dumps from step 1.
4. Confirm reconciliation drops the expected orphan(s); confirm the
   missing-tuple case behaves per the table above.

This smoke is itself part of the Chunk 12 acceptance bar (see
[plan.md Chunk 12](../plans/2026_04_14_keto_permissions/plan.md#chunk-12-backup-setup-post-cutover)).

## Future evolution

If RPO/RTO requirements ever tighten significantly, the recommended
upgrade path is **Option C** from rationale.md: cluster-level
`pg_basebackup` + WAL archiving (PITR). That obsoletes most of this
runbook because Keto's database lives on the same Postgres server as
the main DB; a cluster-level backup + restore captures both consistently
without separate dumps + reconciliation.

Until that pressure exists, Option B + this runbook is sufficient.
