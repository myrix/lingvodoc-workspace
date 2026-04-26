# Combined cutover-rehearsal + rename-gambit + poison_log validation — 2026-04-26

## The triggering question

User question 2026-04-26 (after `audit_completeness.md` "we're complete" claim):

> just to double check cause we're repeatedly hit by missed refactor sites, how are we sure we don't need more audit checks, or new things like rename gambit?

Honest answer: we shouldn't be sure based on current methodology alone. Across this session, "audit complete" claims were wrong 4 times — each broader pattern surfaced more A1 sites:

- Pass 1: `gql_entity.py` only (1 site)
- Pass 2: 5 more sites via Patterns A + C grep
- Pass 3: 3 more via Patterns E + F (broader instance-access + wildcard-filter)
- Pass 4: 4 more via tightened in-context grep on dictionary.py role handlers
- Pass 5 (current claim): 0 new via 9-pattern static + runtime poison_log on 4 test classes

The pattern of finds suggests we're approaching saturation but doesn't prove it. Pass-5's static grep is pattern-based — easy to imagine a 10th pattern we haven't grep'd for. Pass-5's runtime poison_log covered ~4 test classes ≈ ~10-15% of total test code paths; the other 85% might exercise sites both static grep AND runtime poison_log missed.

## The strongest available checks we haven't done

| Check | What it gives | Cost | Why we want it |
|---|---|---|---|
| **Rename gambit (proxy variant)** | Ground truth on EVERY file that imports legacy symbols. Python's import system can't be fooled — no pattern blindspot can hide an import. The proxy variant logs warnings without breaking pserve, so it can run alongside other instrumentation. | 30-60 min setup | Catches what pattern-grep cannot: dynamic imports, eval, getattr-style access, conditional imports inside test branches, anything import-system-routed |
| **Full iterative under KETO_ENABLED with poison_log** | ~10x more runtime coverage than the 4-class smoke. The 110-min iterative exercises ~273 passing test paths covering most production code paths. Poison_log catches every legacy-table SQL access during that broad exercise. | 110+ min wall (no incremental cost over plain cutover rehearsal) | Catches A1 sites that ARE accessed during real user flows but didn't fail my narrow smoke tests |
| **Cutover rehearsal full re-run** | Empirical end-to-end test under production-cutover semantics. Any A1 site that breaks tests user-visibly surfaces here. | Same 110 min | The ultimate signal — what production cutover would actually look like |

## Decision: combine all three in one iterative

The three checks are independent mechanisms (different ini flags, different instrumentation channels) and don't interfere with each other:

- **Cutover rehearsal**: `[keto] enabled = true` + `shadow_mode = false` → dispatch routes to `_keto`
- **poison_log**: `[keto] log_legacy_table_access = true` → SQL-engine event listener + class `__init__` monkey-patches log every legacy-table access
- **Rename-gambit proxy**: a `_LegacyProxy` wrapper installed in `lingvodoc/models.py` for BaseGroup / Group / user_to_group_association / organization_to_group_association that logs `[rename-gambit]` per attribute access; original class remains accessible via the proxy so pserve still starts cleanly

Combining them in one iterative run produces 3 independent signals from one wall-clock cost (~110-120 min):

| Signal | Captures | Failure mode |
|---|---|---|
| Test pass/fail count | A1 sites whose bypass causes user-visible failures under KETO_ENABLED | Test failures cluster reveals which flows are broken |
| `[keto-9.5-poison]` log entries | Every legacy-table SQL execution + class-`__init__` instantiation | Unexpected callsites = potential A1 (post-classify against expected B'/Bucket-C) |
| `[rename-gambit]` log entries | Every attribute access on the renamed legacy classes | Files NOT in the AST inventory but appearing in the log = static-audit miss |

Triangulation: if a real A1 site exists, it should show up in at least one of these signals. If all three signals are clean (or only show expected B'/Bucket-C entries), we have very strong assurance.

## Log volume + rotation

poison_log + rename-gambit add per-access logging with stack traces. Estimated volume: ~10s of thousands of multi-line entries over the 110-min iterative.

Pyramid filelog handler currently in exp dev.ini:
```
args = ('%(here)s/pyramid.log', 'a', 67108864, 32)  # 64 MB × 32 = 2 GB cap
```

This is the post-Chunk-9.5 sizing per `reference/parallel_stack_isolation.md`. Should still be enough for combined run, but if log volume hits the cap and rotates out early entries, we'd lose forensic value.

**Decision**: bump to 64 MB × 64 = 4 GB cap as a safety margin for this combined run. Reverted post-analysis if not needed long-term.

## Implementation sequence

1. **Bump exp dev.ini log rotation** to 64 MB × 64.
2. **Implement rename-gambit proxy** in workspace `lingvodoc/lingvodoc/models.py`:
   - Rename `BaseGroup` → `_BaseGroup_KETO_DEPRECATED` (and same for `Group`, `user_to_group_association`, `organization_to_group_association`).
   - Internal models.py uses (relationship/backref machinery) updated to the new names.
   - Add `_LegacyProxy` class that wraps each legacy symbol and logs `[rename-gambit]` warnings on attribute access.
   - Re-export each as the original name via the proxy.
   - Smoke: pserve starts cleanly; `pyramid.log` shows `[rename-gambit]` warnings on initial access.
3. **Sync to exp** (workspace lingvodoc → /tmp/lingvodoc-exp/lingvodoc/).
4. **Smoke single test class** (`test_organization_admins.py`) to confirm proxy doesn't break things.
5. **Enable poison_log** in exp dev.ini (`log_legacy_table_access = true`).
6. **Paired template reset** per `reference/parallel_stack_isolation.md` (drop + recreate `lingvodoc_exp` + `keto_exp`; flush Redis db 2). Apply Alembic A `c11745701ab1`.
7. **Restart exp pserve + keto_exp daemon**; verify `/health/ready` OK.
8. **Pre-iter sweeps** (G + H + E + I-10k + D) to capture clean baseline.
9. **Launch combined iterative** under `KETO_ENABLED=true` (~110-120 min wall) — same launch command as `cutover_rehearsal_protocol.md` but with both extra instruments active.
10. **Persistent monitor** on pserve log for `[keto-write] failed` / ImportError / NameError / UndefinedTable signals (per protocol).
11. **On completion**:
    - Capture artifacts to `cutover_rehearsal_v2/` directory: `run.log`, `results.xml`, `pyramid.log` (gzipped), `pre_*.log`, `post_*.log`.
    - Run post-iter G/H/E/I/D sweeps.
    - Analyze 3 signals:
      - Pass count vs stable baseline (273): ±5 = clean, >5 below = investigate failures
      - poison_log unique callsites vs expected bucket inventory
      - rename-gambit unique source-file accesses vs AST inventory
    - For any new finding: refactor + re-run.
12. **Revert instrumentation** post-analysis: rename gambit proxy out of workspace lingvodoc + exp; poison_log re-disabled; log rotation back to 64 × 32 if not needed long-term.

## Failure-mode handling

If the combined run surfaces issues:

| Symptom | Action |
|---|---|
| Test pass count drops vs baseline by >5 | Investigate failure cluster (per cutover_rehearsal_protocol.md "Failure-handling decision tree"). Likely an A1 site that wasn't caught. |
| poison_log shows callsite NOT in expected B'/Bucket-C inventory | New A1 candidate. Read the site, classify, refactor if A1. |
| rename-gambit shows file NOT in AST inventory | Indicates dynamic import or grep miss. Audit the file, add to inventory, refactor if it's an A1 use. |
| All 3 signals clean | Audit demonstrably complete; declare cutover-ready with very high confidence; revert instrumentation; update plan + acceptance docs; user proceeds with production flag flip. |

## What "complete" will mean post-this-validation

Three independent strong methodologies converging on "no new A1 sites":

1. Static grep — 9 patterns + AST-based import inventory
2. Runtime poison_log — full iterative coverage (273+ test paths exercised)
3. Rename-gambit proxy — Python import system ground truth

If all three converge, no further audit-side checks are productively available without exotic methodology (full code coverage profiling, mutation testing, etc.). At that point the residual risk is "a code path not exercised by ANY test AND not captured by static grep AND not triggering a proxy access" — which is vanishingly small.

If we want even-more belt-and-suspenders post-this, the production-shadow recommendation in rationale.md "Production shadow as ultimate assurance" remains the strongest possible check (real production traffic patterns).
