# Chunk 9.5 — runtime legacy-table-access discovery (iterative artifacts)

Captured artifacts from the iterative test runs that produced the Chunk 9.5
poison_log signal. See [../plan.md Chunk 9.5](../plan.md#chunk-95-runtime-legacy-table-access-discovery)
and [../rationale.md "Chunk 9.5 — non-destructive vs destructive poisoning decision"](../rationale.md)
for the chunk's design.

## Files

### Pre-Phase-4a baseline (2026-04-23 01:56 → 04:27 UTC)

Test run against the **exp** stack with:
- Backend at lingvodoc keto branch tip `bddfcb6`-equivalent (Chunks 1 → 9.3-Step-3 landed; Phase 4a not yet)
- `[keto] log_legacy_table_access = true` → poison_log installed
- Stable + main stacks running concurrently but isolated via template-DB pattern

| File | Size | Description |
|---|---|---|
| `results.xml` | 389K | nosetests xunit output: `tests=397 errors=101 failures=21 skip=4` → **271 passed** |
| `run.log` | 228K | test runner stdout/stderr (nosetests progress + Failed-on-URL screenshots) |
| `analyzer_output.txt` | <1K | `analyze_legacy_access_log.py` deduped output, diffed against `chunk_7_9/catalog.md` |

The raw `[keto-9.5]` poison_log entries are NOT committed (the source pserve
log was 2.3GB). `analyzer_output.txt` captures the deduped per-caller-site
findings — the actionable artifact.

## Analyzer findings (pre-Phase-4a)

`analyze_legacy_access_log.py` reduced 2215 `[keto-9.5]` entries → 63 unique
caller sites. 58 in catalog-known files (covered by Phase 4a's site
inventory); 5 in NEW files:

| Site | Hits | SQL kind | Disposition |
|---|---|---|---|
| `cache/through/cache.py:195 set()` | 2 | DELETE | **Genuinely new — needs migration.** Cache layer doing raw `DELETE FROM user_to_group_association`; not in 7.9 catalog. Likely a cache-invalidation path. |
| `gql_convert_dictionary.py:301 mutate()` | 2 | INSERT | **Genuinely new — Chunk 8 missed.** Raw `INSERT INTO user_to_group_association` (similar shape to the `views/v2/sync.py:276` site that Chunk 8 converted to `grant_user_permissions_bulk`). |
| `permissions.py:251 grant_user_permission()` | 4 | INSERT | **Expected.** Helper's own SQL leg of dual-write. permissions.py wasn't in 7.9 catalog because it didn't exist when 7.9 ran. |
| `permissions.py:268 grant_user_permission()` | 1 | INSERT | **Expected.** Same. |
| `permissions.py:278 grant_user_permission()` | 77 | SELECT | **Expected.** The `if user not in group.users` membership check inside the helper, before the append. |

The 3 `permissions.py` sites are the migration helper's own SQL emission
(intentional, dual-write design). They show up as "NEW" only because
permissions.py post-dates the 7.9 catalog. Will continue to appear in
post-Phase-4a runs until Chunk 12 drops the SQL tables (at which point the
helper becomes Keto-only).

The 2 actionable findings (`cache.py:195` + `gql_convert_dictionary.py:301`)
are Chunk 8 retroactive-amendment scope — they're write sites the original
inventory missed. Will be addressed before re-running iterative for
post-Phase-4a regression check.

## Pass-count comparison vs stable baseline

| Run | Code | Passed / Total | Delta from stable |
|---|---|---|---|
| Stable iterative (2026-04-23 01:10 → 03:03) | pre-Keto (`598df61f`) | 273 / 397 | baseline |
| Exp iterative (this artifact) | Keto Chunks 1 → 9.3-Step-3 + poison_log on | 271 / 397 | -2 |

2-test delta is well within the existing selenium flake band (the same suite
typically varies 5-20 tests run-to-run on identical code). Confirms Keto
write-through + dual-format wire on read + poison_log overhead don't
introduce visible regressions vs the pre-Keto baseline.

## Reproducing

If the exp stack is still up:
```bash
cd /home/myrix/claude-code/lingvodoc/workspace/lingvodoc-tests/frontend
HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3400 SELENIUM_BROWSER=chrome \
    /home/myrix/.local/lingvodoc-tests-venv/bin/nosetests \
    --nocapture --nologcapture \
    --with-xunit --xunit-file=/tmp/keto-clean/iter-exp-9.5/results.xml \
    tests/
```

If exp stack needs to be rebuilt: see [../../../reference/parallel_stack_isolation.md](../../../reference/parallel_stack_isolation.md).

## Post-Phase-4a re-run (planned next)

After commit `1ffcd4ce` (Chunk 9.3 Step 4), restart exp pserve + re-run
iterative. Expected outcomes:

1. Pass-count parity with this baseline (within selenium flake) — confirms
   no regressions from the 25-site enumeration migration.
2. Analyzer NEW-callers list (post-Phase-4a) is much smaller than (or empty
   relative to) this run's findings — confirms structural completeness of
   the migration.

Will be captured under `chunk_9_5/post-phase-4a/` with the same shape.
