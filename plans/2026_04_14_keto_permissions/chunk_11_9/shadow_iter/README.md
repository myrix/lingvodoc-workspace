# Chunk 11.9 Phase E — shadow iterative + post-iter sweep

**Result: ✅ exact stable-baseline match, zero shadow mismatches across all 4 comparison families.**

## Run

| Field | Value |
|---|---|
| Started | 2026-04-26 02:53:17 UTC |
| Ended | 2026-04-26 04:43:50 UTC |
| Wall | 1h 50min 33s |
| Background task | `bql1perf1` |
| Stack | exp (port 6743, lingvodoc_exp + keto_exp) |
| Code tip | keto branch `cb1f2e0f` (11.7 Phases A–D + 11.9 Phases A–B) |
| Mode | SHADOW_MODE=true (per `[keto] shadow_mode = true` in `/tmp/lingvodoc-exp/development.ini`) |
| Pre-run | paired template reset (lingvodoc_exp + keto_exp dropped + recreated; Redis db 2 flushed); Alembic A `c11745701ab1` applied (8 grants migrated, 0 orphans) |

## Test results

| Metric | Result | Stable baseline | 11.7 shadow run |
|---|---|---|---|
| Tests | 397 | 397 | 397 |
| Errors | 99 | 99 | 99 |
| Failures | 21 | 21 | 21 |
| Skip | 4 | 4 | 4 |
| **Passed** | **273** | **273** | **273** |

**Exact match. Zero regressions.** Identical pass count to:
- Stable pre-Keto baseline
- Chunk 11.7 shadow iterative (`bk7216j76` 2026-04-26 00:26 UTC)

So the Chunk 11.9 REST traversal-ACL refactor + Chunk 11.7 dispatch refactor combined produce **identical iterative outcomes** to the legacy code, under shadow mode.

## Shadow-mode signals (from `/tmp/exp_pserve_11_9_shadow_iter.log`)

| Signal | Count |
|---|---|
| `[keto-acl-shadow] mismatch` (NEW from 11.9 — direct vs keto ACL decision divergence) | **0** |
| `[keto-shadow] mismatch` (per-call check divergence) | **0** |
| `[keto-list-shadow] mismatch` (enumeration-list divergence) | **0** |
| `[keto-write] (write_tuples\|delete_tuple) failed` | **0** |
| `[Chunk 11.7]` fallback warnings (handler had `roles` but no `role_tuples`) | **0** |
| `grant_user_permission_from_role_tuple` no-BaseGroup warnings | **0** |

The novel `[keto-acl-shadow]` signal introduced by 11.9's `_compare_acl_decisions` helper is the canonical Chunk 11.9 verification: it would fire if any direct-vs-keto ACL decision diverged for any user × resource × action across the 110-minute load. **Zero divergences observed across all permission checks during the iterative.**

## Pre-iterative gates

| Gate | Coverage | Result |
|---|---|---|
| G — `write_path_check` | grant helpers + bulk roundtrip | **12/12 passed** |
| H — `schema_health` | 15 namespaces, insert→check→delete→check | **15/15 passed** |
| E — `semantic_edge_cases` | 9 cases | **9/9 passed** |
| I-10k — `check_for_user_parity` | 10k random tuples | **10000 ran, 0 mismatched, 0 raised** |
| D — `user_list_parity` | 50 sampled users | **50 users, 0 divergences** |

## Post-iterative integrity sweep

Same G+H+E+I+D suite re-run against the iterative-mutation-state DBs (per rationale.md "Post-iterative integrity sweep — routine practice"):

| Procedure | Result |
|---|---|
| G | **12/12 passed** |
| H | **15/15 passed** |
| E | **9/9 passed** |
| I-10k | **10000 ran, 0 mismatched, 0 raised** |
| D (canonical) | **50 users, 0 divergences** |

110 min of mutation load (grant flows, dictionary CRUD, lex entry mutations, role edits, etc.) produced no SQL↔Keto drift — same clean state as 11.7 shadow run.

## Combined Phase E status: ✅

| Stage | Result |
|---|---|
| Phase A — `acl_by_*` quartet in `permissions.py` + shims | ✅ pserve smoke clean |
| Phase B — mixin + custom `__acl__` updates (5 sites) | ✅ pserve smoke clean |
| Phase C — `_evaluate_acl` unit test (12 assertions) | ✅ 12/12 PASS |
| Phase D — live-trace experiment (3 modes) | ✅ DIRECT/SHADOW/KETO routing verified |
| Phase E — per-Acl-shape probe (3 shapes × 2 users + decision-level) | ✅ 8 decision comparisons + 2 shadow-shape sanities ALL PASS |
| Phase E — pre-iter G/H/E/I/D | ✅ all 0 failures |
| **Phase E — shadow iterative (SHADOW_MODE=true, 397 tests)** | **✅ 273 passed exact baseline; 0 mismatches across 4 signal families** |
| Phase E — post-iter G/H/E/I/D sweep | ✅ all 0 failures |
| Cutover rehearsal iterative (KETO_ENABLED=true, post-11.9) | not yet run |

## Artifacts

- `run.log` — nosetests stdout/stderr (test progress chars + selenium screenshot-failure paths)
- `results.xml` — junit-xml of all 397 outcomes
- `pre_{G,H,E,I-10k,D}.log` — pre-iterative sweep outputs
- `post_{G,H,E,I-10k,D}.log` — post-iterative sweep outputs
- `/tmp/exp_pserve_11_9_shadow_iter.log` — full pserve log during iterative (NOT committed due to size; preserved on local disk through next paired template reset for postmortem if needed)

Adjacent Phase A-D artifacts in `chunk_11_9/`:
- `phase_d_live_trace.md` — 3-mode dispatch routing verification
- `phase_e_acl_dispatch_probe.{py,log}` — per-Acl-shape decision-level probe
- `test_evaluate_acl.{py,log}` — `_evaluate_acl` unit tests
- (Chunks 11.7 + 11.9 commits in lingvodoc keto branch tip `cb1f2e0f`)

## Next-step gate: cutover rehearsal iterative

Per [`cutover_rehearsal_protocol.md`](../../cutover_rehearsal_protocol.md), the cutover rehearsal under `KETO_ENABLED=true` is the canonical Chunk 10 readiness gate. Single pass covers BOTH 11.7 and 11.9 refactors (both shadow iteratives proved direct == keto for each refactor's paths). After cutover rehearsal ✅:

1. Mark Chunk 11.9 ✅ in plan + acceptance.md
2. Plan.md "Currently unblocked for" → Chunk 10 production cutover (one-line `[keto] enabled = true` in production ini + restart)
3. Bake-in window suggestion: ≥7 days clean operation before Chunk 11.8 lands
