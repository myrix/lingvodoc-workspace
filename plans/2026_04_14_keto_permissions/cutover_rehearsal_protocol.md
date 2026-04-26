# Cutover rehearsal protocol — pre-Chunk-10 readiness gate

Single-pass acceptance gate for the production cutover (Chunk 10 flag
flip). Runs after both Chunk 11.7 ✅ AND Chunk 11.9 ✅; replaces the
pair of cutover-rehearsal iteratives originally planned (one per
chunk) since shadow iteratives proved direct == keto for each
refactor's paths separately.

## When to run

After 11.9 acceptance is complete:
- 11.9 fast gates clean (G+H+E+I+D)
- 11.9 custom probe (per-Acl-shape × 3 modes × 2 users) PASS
- 11.9 shadow iterative ✅ (273 ± flake passed; 0 `[keto-acl-shadow]` mismatches)
- 11.9 post-iterative sweep G+H+E+I+D clean

## What it verifies

The Chunk 10 cutover behavior: `KETO_ENABLED=true` in production. Every
permission check + grant write + ACL build routes through the `_keto`
backend exclusively. Specifically:

- Phase 11.7 dispatch refactor (Phase A bypassed-CHECK sites, Phase B
  basic_search Option B, Phase D userrequest accept handlers, Alembic
  A `role_tuples`) operating under Keto-only mode
- Phase 11.9 REST traversal-ACL refactor (acl_by_*_dispatch quartet,
  ACLMixin/SimpleAclMixin/NoIdAclMixin updates, custom-`__acl__`
  overrides) operating under Keto-only mode

The combined Keto-only behavior across all 397 tests is the canonical
signal that production cutover is safe.

## Pre-flight checklist

Before launching:

1. Workspace lingvodoc keto branch tip = post-11.9 final commit
2. Exp worktree synced to that tip (`cd /tmp/lingvodoc-exp/lingvodoc && git checkout <tip>`)
3. Paired template reset done (per `reference/parallel_stack_isolation.md` "Per-stack reset workflow"):
   - Stop exp pserve + keto_exp daemon (force-kill if hangs)
   - Drop `lingvodoc_exp` + `keto_exp` databases
   - Create from `lingvodoc_template` + `keto_template`
   - Flush Redis db 2
4. Apply Alembic A to fresh `lingvodoc_exp` (idempotent post-Pass-1-clean)
5. Restart keto_exp daemon, wait `/health/ready` ok
6. Edit `/tmp/lingvodoc-exp/development.ini` `[keto]` section:
   ```ini
   [keto]
   read_url = http://127.0.0.1:4476
   write_url = http://127.0.0.1:4477
   enabled = true                         # ← was: ; enabled = false
   shadow_mode = false                    # ← was: shadow_mode = true
   ```
   Note: KETO_ENABLED takes precedence over SHADOW_MODE per acl.py:88-89,
   so leaving shadow_mode=true would also work; but explicitly setting
   shadow_mode=false matches the production config more cleanly.
7. Restart exp pserve, redirecting to a dedicated log file:
   ```bash
   cd /tmp/lingvodoc-exp
   nohup /home/myrix/.local/lingvodoc-exp-venv/bin/pserve development.ini > /tmp/exp_pserve_cutover_rehearsal.log 2>&1 &
   ```
   Verify port 6743 up.
8. Smoke 4-5 representative REST endpoints + 1 GraphQL query: same HTTP
   outcomes as shadow run. (Anonymous gets 403 on protected routes;
   admin gets 200 if cookie-auth.)

## Launch command

Same as the 11.7 + 11.9 shadow iteratives:

```bash
cd /home/myrix/claude-code/lingvodoc/workspace/lingvodoc-tests/frontend
ITER_OUT=/home/myrix/claude-code/lingvodoc/workspace/plans/2026_04_14_keto_permissions/cutover_rehearsal
mkdir -p "$ITER_OUT"
echo "START $(date -u +%FT%TZ)" > "$ITER_OUT/run.log"
HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3400 SELENIUM_BROWSER=chrome \
    /home/myrix/.local/lingvodoc-tests-venv/bin/nosetests \
    --nocapture --nologcapture \
    --with-xunit --xunit-file="$ITER_OUT/results.xml" \
    tests/ >> "$ITER_OUT/run.log" 2>&1
echo "END $(date -u +%FT%TZ)" >> "$ITER_OUT/run.log"
```

Run as a background task (~110 min wall expected).

## Monitor (during iterative)

Persistent monitor on exp pserve log for any signal that would indicate
the Keto-only path is producing wrong answers:

```bash
tail -n 0 -F /tmp/exp_pserve_cutover_rehearsal.log 2>/dev/null \
  | grep -E --line-buffered \
    '\[keto-write\] (write_tuples|delete_tuple) failed|grant_user_permission_from_role_tuple.*no BaseGroup|ImportError|UndefinedTable|NameError'
```

Note: `[keto-shadow]` / `[keto-list-shadow]` / `[keto-acl-shadow]`
patterns won't fire under KETO_ENABLED=true (those are shadow-mode-only
helpers). The signals to watch are:
- `[keto-write] failed` — Keto write/delete RPC failures (would have been
  recoverable under SHADOW since SQL was the source of truth, but under
  KETO_ENABLED these mean LOST WRITES — operator alert)
- `no BaseGroup` warnings — the alembic A migration's BaseGroup lookups
  failing post-data-migration (shouldn't happen on clean lingvodoc_exp
  template but defensive)
- `ImportError` / `UndefinedTable` — code referencing legacy tables
  expecting them to exist (would surface gaps in Phase A/B/D refactors)
- `NameError` — typos / undefined symbols introduced by refactor

## Acceptance bars

| Stage | Pass criterion |
|---|---|
| Iterative pass count | Within selenium flake (typically ±5) of stable baseline (273) |
| Pserve log signals | Zero entries from the monitor pattern above |
| Post-iter G — SQL-side checks | **Expected to FAIL** (2-3 failures, count varies by post-revert state — see "Note on Procedure G" below). Under KETO_ENABLED=true, dispatch routes to `_keto` which doesn't write SQL — the failures confirm cutover semantic. **Keto-side checks must still PASS.** |
| Post-iter H+E+D sweep | All 0 failures (these don't depend on dual-write semantic) |
| Post-iter I-10k | **Direction-of-mismatch matters** (see "Note on Procedure I" below). `direct=False, keto=True` for any post-cutover-created grants is EXPECTED and not a bug. `direct=True, keto=False` would be a real bug. |
| Smoke regression on representative endpoints | Same HTTP status codes as shadow run |

**Note on Procedure G under KETO_ENABLED=true**: G was designed for the dual-write era (Chunks 9-11 shadow mode). Its SQL-side assertions assume `grant_*` dispatches to `_direct` (which writes SQL) or `_shadow` (which writes both). Under KETO_ENABLED=true, dispatch routes to `_keto` exclusively — SQL is bypassed by design. So G failures are EXPECTED semantic confirmations, not refactor regressions. Pre-org-membership-revert (commit d538e65e), 3 SQL-side checks failed (`grant_user_permission: SQL user in group.users`, `add_user_to_organization: SQL user in org.users`, `grant_user_permissions_bulk: SQL row inserted`). Post-revert, only 2 fail (the `add_user_to_organization` Keto-members check is gone since org membership is SQL-only — the SQL side now succeeds for that test). Future enhancement: add a `--mode keto` flag to G that flips its assertion polarity for SQL-side checks.

**Note on Procedure I under KETO_ENABLED=true**: I was designed for the dual-write era (compares `check_direct_for_user` vs `check_keto_for_user` results across random samples; expects parity). Under KETO_ENABLED=true, dispatch routes new grants to Keto only — SQL `user_to_group_association` becomes intentionally stale relative to Keto for any post-cutover write. So Procedure I will surface mismatches for any randomly-sampled (user, ns, action, subject_id) tuple where the grant was created post-cutover. **Direction matters:**

| Direction | Meaning under KETO_ENABLED |
|---|---|
| `direct=True, keto=False` | **BUG** — SQL has a grant Keto missed; would indicate a write-path bypass that lost data |
| `direct=False, keto=True` | **EXPECTED** — Keto has a post-cutover grant; SQL doesn't (by design) |

Acceptable result: any number of `direct=False, keto=True` mismatches; ZERO `direct=True, keto=False` mismatches. The cutover rehearsal v1 + v2 each had exactly 1 such expected mismatch on the randomly-sampled `(801, 'dictionary', 'create', [10000026, 10000026], False, True)` tuple, which is a test-created post-cutover grant. Future enhancement: add a `--mode keto` flag to I that only flags the bug-direction; or sample only from migrate-time tuples.

## Post-iterative actions

1. Capture artifacts in `cutover_rehearsal/` directory:
   - `run.log` — nosetests stdout/stderr
   - `results.xml` — junit-xml
   - `pserve.log` — full pserve log during iterative (do NOT commit if >100K lines; preserve on disk)
   - `sweep_{G,H,E,I-10k,D}.log` — post-iter sweep outputs
   - `README.md` — written status writeup mirroring chunk_11_7/shadow_iter/README.md shape
2. Commit acceptance writeup
3. Update plan.md status table:
   - Mark Chunk 10 row "ready to flip flag in production"
   - Update "Currently unblocked for" line
4. Update acceptance.md with Chunk 10 readiness entry
5. Hand-off note to whoever flips the production flag (likely the user):
   - Flag location: `/etc/lingvodoc/development.ini` (or whatever prod uses)
   - One-line change: `[keto] enabled = true`
   - Restart pserve to pick up
   - Bake-in window suggestion: ≥7 days clean operation before Chunk 11.8 lands

## What this rehearsal does NOT replace

- **Production load characteristics**: exp stack runs nosetests, which is
  selenium-driven traffic to 88 test files. Production hits real-user
  patterns (concurrent grant flows, large search queries, etc.). The
  rehearsal verifies behavior; production verifies performance and
  concurrency.
- **Real-time monitoring infrastructure**: post-flip production should
  have alerting on `[keto-write] failed` log frequency + Keto daemon
  health. Setting that up is part of Chunk 10 deployment, not the
  rehearsal.
- **Rollback drill**: the cutover is reversible by flipping `[keto]
  enabled = false` and restarting pserve. The rehearsal doesn't
  exercise the rollback path; that's a separate deployment-plan
  consideration.

## Failure-handling decision tree

If the rehearsal shows regressions:

| Symptom | Likely cause | Action |
|---|---|---|
| Pass count drops below baseline by >10 | Some flow's Keto answer differs from SQL — narrow by failing-test class | Review the 11.7 / 11.9 refactor for the test's code path; add to `[keto-shadow]` log signal under SHADOW_MODE to localize the divergence; fix; rerun |
| `[keto-write] failed` entries in log | Keto daemon flake or write-shape bug | Check keto_exp daemon log; if persistent, root-cause the write-shape (unlikely post-Chunks-9 + 11.5) |
| `ImportError` / `UndefinedTable` | Code references a legacy table/symbol that doesn't exist post-refactor | Trace symbol; either add back to imports OR remove the dead reference |
| Sweep G/H/E/I/D non-zero | Drift between SQL and Keto truth introduced by iterative load | Investigate per-procedure: which (user, ns, action, subject_id) tuple diverged; localize to a refactored or unrefactored callsite |

## Estimated wall

- Pre-flight: 5 min (paired reset + alembic + restart + smoke)
- Iterative: ~110 min background
- Post-iter sweep: 3 min
- Documentation + commit: 10 min

Total active: ~20 min hands-on. Background: ~110 min.
