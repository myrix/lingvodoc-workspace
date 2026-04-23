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
inventory); 5 in NEW files. **Manual stack-trace inspection of each NEW
site** (the `kinds` column doesn't distinguish flush-emitted SQL from
direct SQL; classification is by hand):

| Site | Hits | SQL kind | Disposition (after stack-trace inspection) |
|---|---|---|---|
| `cache/through/cache.py:195 set()` | 2 | DELETE | **Autoflush artifact — NOT a write site.** Line 195 is literally `DBSession.flush()`. The DELETE is SQLAlchemy's unit-of-work processing a SECONDARY association-table change that was staged earlier in the request (likely by a `Group.users.remove(...)` or marked-for-deletion cascade upstream of the flush). The actual mutation site is whatever code modified the session before reaching this generic flush. |
| `gql_convert_dictionary.py:301 mutate()` | 2 | INSERT | **Autoflush artifact — NOT a write site.** The trace shows the INSERT triggered by `session._autoflush()` invoked from `models.py:303 get_client_counter()` (during a `TranslationAtom(...)` constructor call inside `create_gists_with_atoms` at line 297). The actual user_to_group_association staging happened earlier in the same request and is likely already covered by Chunk 8 helpers — the analyzer's "deepest non-framework caller" frame is just the call site of the flush trigger. |
| `permissions.py:251 grant_user_permission()` | 4 | INSERT | **Expected.** Helper's own SQL leg of dual-write. `permissions.py` wasn't in 7.9 catalog because it didn't exist when 7.9 ran. |
| `permissions.py:268 grant_user_permission()` | 1 | INSERT | **Expected.** Same. |
| `permissions.py:278 grant_user_permission()` | 77 | SELECT | **Expected.** The `if user not in group.users` membership check inside the helper, before the append. |

**Conclusion**: zero actionable findings in this run. All 5 NEW sites are
either expected (the helper's own SQL emission) or analyzer artifacts
(SQLAlchemy autoflush/commit emissions whose deepest-frame attribution
points at a generic flush call, not the actual mutation site).

### Analyzer auto-tag for autoflush noise (added 2026-04-23)

The "deepest non-framework caller" heuristic works perfectly for direct
SQL execution paths but MISLEADS for SQLAlchemy autoflush — the SQL
executes during a `flush()`/`commit()` call which may be in completely
unrelated code. The actual mutation that staged the change happened
earlier in the request and isn't visible in the SQL execution stack.

The analyzer (commit landing alongside this doc) auto-tags obvious cases:
when the source line at the reported file:line is literally a flush/commit
call, the per-site output gets `[likely autoflush noise: source line is
\`...\`]`. Both `cache/through/cache.py:195` and `gql_convert_dictionary.py:301`
above are now flagged this way in the analyzer's stdout (and in the
committed `analyzer_output.txt`).

**Workflow guide**: see [analyzer_workflow.md](analyzer_workflow.md) for
the per-run interpretation procedure (tag → discount; permissions.py →
expected; everything else → manual stack-trace inspection), the
discussion of alternatives that were considered + rejected, and trigger
conditions for revisiting automation level.

## Pass-count comparison vs stable baseline

| Run | Code | Passed / Total | Delta from stable |
|---|---|---|---|
| Stable iterative (2026-04-23 01:10 → 03:03) | pre-Keto (`598df61f`) | 273 / 397 | baseline |
| Exp iterative pre-Phase-4a (2026-04-23 01:56 → 04:27) | Keto Chunks 1 → 9.3-Step-3 + poison_log on | 271 / 397 | -2 |
| Exp iterative post-Phase-4a (2026-04-23 04:59 → 06:42) | Keto Chunks 1 → 9.3-Step-4 + poison_log on (`1ffcd4ce` + `ae73502c`) | 266 / 397 | -7 |

2- and 7-test deltas are within the existing selenium flake band (the same
suite typically varies 5-20 tests run-to-run on identical code). Confirms
Keto write-through + dual-format wire on read + Phase-4a reader migration
+ poison_log overhead don't introduce visible regressions vs the pre-Keto
baseline. (If the 7-test delta tightens or widens on a re-run, treat as
flake noise unless the same tests reproduce; nothing in the failure log
points at a Phase 4a code path.)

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

## Post-Phase-4a re-run (2026-04-23 04:59 → 06:42 UTC)

Captured under [`post-phase-4a/`](post-phase-4a/). Same artifact shape as
the pre-Phase-4a baseline (`results.xml`, `run.log`, `analyzer_output.txt`).

Code: Keto branch tip `1ffcd4ce` (Phase 4a — 25-site reader+predicate
migration) + `ae73502c` (analyzer auto-tag). Same pserve config as
pre-Phase-4a baseline (`log_legacy_table_access = true`).

### Result vs expectations

| Expectation | Measured | Verdict |
|---|---|---|
| Pass-count parity (within ±20 selenium flake) vs 271/397 baseline | 266/397 (-5) | ✓ within flake |
| Analyzer total `[keto-9.5]` entries DROP from 2215 (pre) | 1193 (-46%) | ✓ confirms reduced legacy hits |
| Catalog-known files: minor drop (most files still have legacy writes via dual-write helpers) | 58 → 50 (-8) | ✓ as expected |
| NEW caller sites: zero actionable findings (after auto-tag + permissions.py expected) | 5 sites, all autoflush-tagged or permissions.py | ✓ zero actionable |

### NEW-site classification (post-Phase-4a)

| Site | Hits | Tag | Disposition |
|---|---|---|---|
| `cache/through/cache.py:195 set()` | 2 | `[likely autoflush noise]` | Same autoflush trigger as pre-Phase-4a; auto-tag now applied. No action. |
| `gql_convert_dictionary.py:301 mutate()` | 2 | `[likely autoflush noise]` | Same `transaction.manager.commit()` trigger; auto-tag now applied. No action. |
| `permissions.py:235 _ensure_group_and_membership()` | 4 | (no tag) | Helper's own SQL leg of dual-write, line shifted from 251 by `_ensure_group_and_membership` extraction. Expected. |
| `permissions.py:252 _ensure_group_and_membership()` | 1 | (no tag) | Same. |
| `permissions.py:262 _ensure_group_and_membership()` | 77 | (no tag) | The `if user not in group.users` membership SELECT inside the helper. Expected. |

**Net actionable findings: ZERO.** Phase 4a covered every legacy reader
exercised by the test suite that wasn't already in the dual-write helper.
The 5 NEW sites are exactly the 5 sites pre-Phase-4a flagged (with
`permissions.py` line numbers shifted due to the `_ensure_group_and_membership`
extraction landing in `1ffcd4ce`).

### Acceptance discharge

Three Chunk-9.5/9.3 acceptance gates discharge from this single run:

1. **Chunk 9.3 Step 4 behavioral**: pass-count within selenium flake
   (271 → 266, -5; within ±20 band). ✓
2. **Chunk 9.3 Step 4 reader-migration coverage**: catalog-known reader
   sites no longer dominate the analyzer NEW-files output; the only NEW
   sites are autoflush noise + helper SQL. ✓
3. **Chunk 9.5 acceptance**: zero actionable findings after auto-tag
   discount + permissions.py exclusion. ✓

Mark Chunk 9.3 + 9.5 ✅ in plan.md status table.

## Post-✅ amendment — analyzer filter fix (2026-04-23)

After Chunk 9.5 was marked ✅ with "zero actionable findings", the
Chunk 11 shadow-window iterative (attempt `bg6ibksam`, completed
2026-04-23 17:14 UTC) surfaced 76 `[keto-shadow] mismatch` entries
pointing at `utils/creation.py:create_dbperspective` and
`create_dbdictionary` — writer sites that had been bypassing the
dual-write helper chain since Chunk 8.

Key retroactive finding: the poison_log **had captured these sites**
(`grep creation.py /tmp/exp-pserve-4.log` shows 843 hits including
lines 196 and 246 directly). The analyzer's basename-only catalog
filter suppressed them:

- `load_catalog_known_files()` returned a set of `{'creation.py', ...}`.
- `creation.py` was in the catalog for symbols `add_user_to_group` + `edit_role`.
- All `creation.py` hits — regardless of which symbol — routed to EXPECTED.

So `create_dbdictionary:246` (a symbol never cataloged) was filtered
out because its file-basename shared space with cataloged symbols.

### Fix: filter by (file, symbol) not basename

Analyzer change in lingvodoc subrepo `5638907e`: replace
`load_catalog_known_files()` with `load_catalog_known_sites()` which
parses catalog.md's `### In <file>` subsections + following
`| symbol | :line |` table rows to build a set of `(basename, symbol)`
pairs. The filter now requires exact (file, symbol) match — a file
with some cataloged symbols still surfaces its non-cataloged symbols
as NEW. See the commit + updated script docstring for parsing
details.

Output change: NEW-sites section prints a
`[file basename in catalog but symbol X not among cataloged symbols]`
hint for the mismatched-symbol case, distinguishing it from
file-wholly-absent-from-catalog.

Validation — re-run analyzer on the post-Phase-4a pserve log with
the fix:

- Pre-fix: 58 EXPECTED / 5 NEW (all 5 non-actionable: 2 autoflush +
  3 permissions.py helper).
- Post-fix: 4 EXPECTED / 51 NEW, of which `creation.py:create_dbperspective`
  (:196, :202), `create_dbdictionary` (:246, :252), + 6 more
  writer-side sites surface cleanly. The original bug was catchable
  with the fixed filter.

### Catalog amendment

Added the four creation.py writer functions to `chunk_7_9/catalog.md`
in the `### In lingvodoc/utils/creation.py` table + a new "Dynamic
findings appendix" section documenting this retroactive addition.
See workspace commit `6b29755`.

### Lesson codified

The workflow assumption "catalog coverage is per-file" was wrong —
it's per-symbol. A file that has SOME cataloged symbols isn't fully
audited. Static enumeration (Chunk 7.9) captures propagative helpers
by design; standalone non-propagative writer functions inside the same
file can easily be missed. The analyzer's basename-only filter
conflated "file audited" with "all symbols in file audited".

Future work: see the full narrative at
[../chunk_11/README.md](../chunk_11/README.md) for the end-to-end
chain from shadow-window finding → creation.py investigation →
analyzer filter fix → catalog amendment. The takeaway for
chunk_9_5 specifically is: the auto-tag heuristic + analyzer are
both informational tools that still require the shadow-window
semantic check as the final verification. The analyzer fix closes
one known gap; others may exist.
