# Chunk 11.5 + 11.5.1 — execution narrative

## Outcome at a glance

| Stage | Task / commit | Result |
|---|---|---|
| Chunk 11.5 structural refactor | lingvodoc commits `435cba2d`, `7984fbd3`, `342640d8`, `01327125`, `d26290dd` | ✅ all in-process callsites dispatched |
| Chunk 11.5 shadow iterative | task `b4mwfnro6` (2026-04-23 21:11–23:03 UTC) | 271 pass / 397 / 101 errors / 21 fail / 4 skip; **0 `[keto-shadow]` mismatches** |
| Post-iterative G/H/E/I sweep | 12/12, 15/15, 9/9, 10000/10000 | ✅ all pass |
| Post-iterative procedure D | 4-dict drift on user_id=5 | ⚠️ root-caused → Chunk 11.5.1 |
| Chunk 11.5.1 fix (acl) | exp `0bd88286` / workspace `a37180f6` | ⚠️ partial — dispatch routes correctly but Keto writes hit wrong daemon |
| Chunk 11.5.1 fix (keto_client URLs) | exp `c105e8b0` / workspace `25891347` | ✅ subprocess writes land in keto_exp |
| Chunk 11.5.1 single-test verify | post-extended-fix run, new dict (11958, 1) has 8 DICTIONARY_DEFAULTS Keto tuples | ✅ |
| **Chunk 11.5.1 iterative re-run** | task `bzr8iowqa` (2026-04-24 01:43–03:33 UTC, 6595s); paired template reset verified pre-launch | ✅ **273 passed (exact stable baseline)**, 0 `[keto-shadow]`, 0 `[keto-list-shadow]`, 0 `[keto-write]` |
| Post-iterative sweep | H 15/15, E 9/9, G 12/12, I 10000/10000, **D 0 divergences** | ✅ — canonical Chunk 11.5 + 11.5.1 ✅ bar discharged |

**Both Chunk 11.5 and 11.5.1 ✅ as of 2026-04-24 03:35 UTC.** D reported 0 divergences on the fully-fixed iterative; canonical bar discharged.

## The Chunk 11.5 acceptance run (b4mwfnro6)

Launched 2026-04-23 21:11 UTC on lingvodoc keto branch tip `d26290dd` (all 5 Chunk 11.5 commits applied). Strict 4-stage paired template reset verified pre-launch (0 pre-reset rows in pg_database, 440390 SQL + 440391 Keto post-restore, redis DBSIZE=0 post-flush). `[keto] shadow_mode = true` in exp dev.ini.

Completed at 23:03 UTC after 6719s (~1h52m). Three behavioral bars:

| Bar | Threshold | Result |
|---|---|---|
| Pass count vs stable baseline | 273 ± flake | 271 (Δ=−2, within flake) ✅ |
| `[keto-shadow]` mismatch count | 0 | 0 (full 8M-line pserve log) ✅ |
| Procedure D | 0 divergences | **1 divergence (4-dict drift on user_id=5)** ⚠️ |

The first two bars match attempt #3 (`bnwqwkvb2`, 274 pass / 0 mismatches). Procedure D was not run on attempt #3 — would have surfaced the same bug class earlier.

## Procedure D divergence

```
[keto-verify-D] DIVERGENCE user_id=5
  ns=approve_entities             direct=1944 keto=1939
  ns=dictionary                   direct=1279 keto=1275
  ns=dictionary_role              direct=1277 keto=1273
  ns=dictionary_status            direct=1277 keto=1273
  ns=lexical_entries_and_entities direct=1944 keto=1939
  ns=merge                        direct=1278 keto=1274
  ns=perspective                  direct=3222 keto=3213
  ns=perspective_role             direct=1944 keto=1939
  ns=perspective_status           direct=1944 keto=1939
  ns=translations                 direct=1551 keto=1536
```

Pattern: SQL ahead of Keto across all dict-adjacent namespaces. Diff in `dictionary` ns (4) is the canonical "missing dicts" count. Other namespaces match a "4 dicts × 2 perspectives + 1 perspective for one dict" structure (perspective Δ=9; dictionary_role Δ=4 since those are dict-level only).

### The 4 SQL-only dicts

```
(11843, 2)  md = {'license': 'proprietary'}                                       created 22:10:24
(11847, 1)  md = {'license': 'proprietary', 'source_blob_id': [11846, 2]}         created 22:11:43
(11848, 1)  md = {'license': 'proprietary', 'source_blob_id': [11846, 8]}         created 22:11:52
(11850, 1)  md = {'license': 'proprietary', 'source_blob_id': [11849, 2]}         created 22:12:43
```

Each dict has 8 default grants in SQL (DICTIONARY_DEFAULTS) for user_id=5 (julianor). Each has **0 Keto tuples** (verified via direct Keto API query across 5 dict-related namespaces).

Pre-Chunk-11.5: 17-dict drift. Post-Chunk-11.5: 4-dict drift. The refactor eliminated ~76% of the previous drift (in-process REST + GQL paths), leaving 4 dicts from the still-buggy class.

## Investigation: how the 4 dicts ended up SQL-only

### Step 1 — confirm Keto state

Direct API query: 0 Keto tuples for any of `11843_2`, `11847_1`, `11848_1`, `11850_1` across `dictionary`, `dictionary_role`, `dictionary_status`, `merge`, `perspective` namespaces. SQL Group rows for these subjects exist with `created_at` timestamps inside the iterative window (22:10–22:13).

### Step 2 — pserve log search for the writes

Searched the 2.3 GB exp pserve log (`/tmp/exp-pserve-11-5-shadow-v2.log`) for the SQL INSERT params that would have created the Group rows:

```bash
grep -oE "'subject_client_id': [0-9]+" pserve.log | sort -u
# returns: 11829, 11831, 11842, 11856, 11862, 11863, 11864, 11865, 11868,
#          11869, 11882, 11893, 11904, 11913
# notably ABSENT: 11843, 11847, 11848, 11850
```

309 Group INSERTs total in pserve log; **zero** matched the four problem clients. Group UUIDs from the SQL Group rows (e.g. `894cc5d8-f72f-4c1a-be0b-57bcb75bc73f`) also returned 0 hits in pserve log.

Conclusion: the writes happened OUTSIDE pserve's SQLAlchemy session.

### Step 3 — process tree

```
pserve 1390319
├── multiprocess.resource_tracker (1407625)
└── [python] <defunct> (1431171)
```

Defunct Python child of pserve: subprocess activity confirmed.

### Step 4 — multiprocess audit

```
$ grep -rnE "multiprocess|set_start_method|MockTask|Process\(" lingvodoc/
lingvodoc/__init__.py:867        multiprocess.set_start_method("spawn")
lingvodoc/queue/mock/celery.py:32   p = Process(target=func, args=args, kwargs=kwargs)
lingvodoc/queue/mock/celery.py:33   p.start()
```

`MockTask.delay()` is the in-dev substitute for celery; spawns a fresh Python process per task. Spawn mode: subprocess re-imports `lingvodoc.acl` with module-level `SHADOW_MODE = False` and `KETO_ENABLED = False` (the defaults in acl.py:51-52).

`acl.configure(shadow_mode=true)` is called only in `lingvodoc/__init__.py:949` inside the wsgi `main()` factory — never re-runs in the subprocess.

### Step 5 — test cross-reference

Cross-referenced the 4 dict creation timestamps against the iterative test timeline (cumulative `time` from `results.xml`, anchored at iterative start 21:11:44 UTC):

| Dict | Created at | Offset | Test running |
|---|---|---|---|
| (11843, 2) | 22:10:24 | 3520s | `test_import_starling_dict_02.test_import_starling_dict` |
| (11847, 1) | 22:11:43 | 3599s | `test_language.test_to_rus` (likely tail-end async from prior starling task) |
| (11848, 1) | 22:11:52 | 3608s | `test_localization.test_user_context_loc` (likely tail-end async) |
| (11850, 1) | 22:12:43 | 3659s | `test_localization.test_create_corpus_loc` |

First and last are unambiguously subprocess-driven conversion paths (Starling CSV import + corpus creation). The middle two are likely tail-end async writes from subprocess work that started in a previous test and completed during the next.

### Step 6 — sibling control case

Dict `(11842, 4)` was created by user:5 in the same iterative window (22:10:03, just 21s before `(11843, 2)`) but via a NON-subprocess code path. It HAS full Keto mirror (4 tuples for user:5 in `dictionary` namespace via direct Keto API). This rules out infrastructure-level Keto issues (network, schema, write permissions) and confirms the difference is the code path that produced the grants.

### Conclusion

Subprocess-spawn ACL inheritance gap. NOT a Chunk 11.5 callsite-refactor miss.

## Chunk 11.5.1 fix design

See plan.md "Chunk 11.5.1: Subprocess ACL config propagation" + rationale.md "Chunk 11.5.1 — subprocess-spawn ACL config propagation" for full design + alternatives + comparison table.

Selected approach: piggyback on the existing `cache_kwargs` → `initialize_cache()` subprocess-bootstrap channel.

Two files modified:
- `lingvodoc/lingvodoc/__init__.py:937-955` — stash `acl_kwargs` under `settings['cache_kwargs']['__acl__']` after `acl.configure(**)`.
- `lingvodoc/lingvodoc/cache/caching.py:52-61` — pop `__acl__` from args before Redis init, call `acl.configure(**)` with popped values.

Trade-off: semantic leak (ACL config under a `cache_kwargs` key). Mitigated by `__` prefix + comment + future-refactor candidate noted.

## Verification protocol

Sequenced for confidence:

1. **Pre-fix root-cause confirmation** (single-test):
   - Snapshot user:5 SQL+Keto dict counts.
   - Run minimal sequence: `test_user_sign.py + test_import_starling_dict_02.py`.
   - Re-snapshot. Expect: SQL_count = prev+1, Keto_count = prev (the new dict is SQL-only).
   - Verify the new dict has 0 Keto tuples for user:5 (unambiguous).

2. **Apply fix** (2 files), commit on lingvodoc keto branch.

3. **Post-fix root-cause closure** (single-test):
   - Re-snapshot.
   - Re-run same sequence on fixed code.
   - Re-snapshot. Expect: SQL_count = prev+1, **Keto_count = prev+1**.
   - Verify the new dict has 8 DICTIONARY_DEFAULTS Keto tuples for user:5.

4. **Additional single-test check** (corpus path): same shape using `test_user_sign.py + test_localization.test_create_corpus_loc`.

5. **Full-iterative re-run** (2h):
   - Fresh paired template reset (4-stage verified per `reference/parallel_stack_isolation.md`).
   - `[keto] shadow_mode = true` in exp dev.ini.
   - Launch full iterative.
   - Post-iterative G+H+E+I+D sweep.
   - **Procedure D must report 0 divergences.** This is the canonical Chunk 11.5 + 11.5.1 ✅ bar.

If any step fails, root-cause and iterate from that step. The single-test pre/post pattern gives tight-loop signal before committing 2h to the full iterative.

## Why shadow checks were 0 despite 4-dict drift

`[keto-shadow] mismatch` fires only when `acl.check_dispatch` is called on a (user, action, subject) triple that has divergent `check_direct`/`check_keto` answers. The 4 dicts were created and never CHECKED during the rest of the iterative — no UI flow asked "can user:5 edit dict (11843, 2)?" so the per-call shadow path never compared the two backends.

The 20 `[keto-list-shadow]` mismatches DID capture the drift — but at list-aggregate granularity (full per-user permission set comparison, fired by `list_permissions_of_user_shadow`). Those entries (1+ MB each due to dumping the entire user dict) are noisier and weren't part of the Chunk 11 acceptance bar.

This is a structural gap in shadow mode's coverage (write paths that don't get checked stay invisible). The post-iterative integrity sweep rule (rationale.md "Post-iterative integrity sweep — new routine practice") was added precisely to catch this class — and it did, on the very next iterative.

## Files & paths reference

- Iterative pserve log: `/tmp/exp-pserve-11-5-shadow-v2.log` (2.3 GB)
- Iterative results: `/tmp/keto-clean/chunk-11-5-shadow-v2/results.xml` + `run.log`
- Sweep logs: `/tmp/keto-clean/chunk-11-5-sweep/{H,E,G,I-10k,D}.log`
- Chunk 11.5 lingvodoc commits: `435cba2d`, `7984fbd3`, `342640d8`, `01327125`, `d26290dd`
- Chunk 11.5.1 fix commit: TBD (will land after verification)
