# Chunk 11.7 Phase E — shadow iterative + post-iterative sweep

**Result: ✅ exact stable-baseline match, zero shadow mismatches.**

## Run

| Field | Value |
|---|---|
| Started | 2026-04-26 00:26:33 UTC |
| Ended | 2026-04-26 02:16:53 UTC |
| Wall | 1h 50min 20s |
| Background task | `bk7216j76` |
| Stack | exp (port 6743, lingvodoc_exp + keto_exp) |
| Code tip | keto branch `05473ca9` (Phases A–D) |
| Mode | SHADOW_MODE=true (per `[keto] shadow_mode = true` in dev.ini) |
| Pre-run | paired template reset (lingvodoc_exp + keto_exp dropped + recreated; Redis db 2 flushed); Alembic A applied (8 grants migrated, 0 orphans) |

## Test results

| Metric | Result | Stable baseline |
|---|---|---|
| Tests | 397 | 397 |
| Errors | 99 | 99 |
| Failures | 21 | 21 |
| Skip | 4 | 4 |
| **Passed** | **273** | **273** |

**Exact match. Zero regressions across all 397 tests.**

## Shadow-mode signals (from `/tmp/exp_pserve_shadow_iter.log`)

| Signal | Count |
|---|---|
| `[keto-shadow] mismatch` (per-call check divergence) | **0** |
| `[keto-list-shadow] mismatch` (enumeration-list divergence) | **0** |
| `[keto-write] (write_tuples\|delete_tuple) failed` | **0** |
| `[Chunk 11.7]` fallback warnings (handler had `roles` but no `role_tuples`) | **0** |
| `grant_user_permission_from_role_tuple` no-BaseGroup warnings | **0** |

The fallback-warning count of 0 confirms Alembic A migrated all 8 grants
cleanly — no handler ever fell back to the legacy `roles` + `Group.id`
lookup path.

## Post-iterative integrity sweep

Routine practice per rationale.md "Post-iterative integrity sweep — new
routine practice (2026-04-23)". Run immediately after iterative wraps,
against the same exp stack with paired-template-reset → iterative-write
state intact (i.e., the iterative leaves the DBs in a representative
post-load state; sweep verifies parity holds even after that mutation
load).

| Procedure | Coverage | Result |
|---|---|---|
| G — `write_path_check` | grant helpers + bulk roundtrip | **12 passed, 0 failed** |
| H — `schema_health` | 15 namespaces, insert→check→delete→check | **15 passed, 0 failed** |
| E — `semantic_edge_cases` | anon, Published, deactivated, wildcard (9 cases) | **9 passed, 0 failed** |
| I-10k — `check_for_user_parity` | 10k random tuples through `check_shadow_for_user` | **10000 ran, 0 mismatched, 0 raised** |
| D — `user_list_parity` (canonical) | 50 sampled users SQL↔Keto namespace counts | **50 users, 0 divergences** |

All sweeps clean post-iterative. The 110 minutes of mutation load
(grant flows, dictionary CRUD, lex entry mutations, etc.) didn't
introduce any drift between SQL and Keto truth.

## Combined Phase E status: ✅

| Stage | Result |
|---|---|
| Structural (pserve smoke through phases A–D) | ✅ |
| Fast/thorough gates (G+H+E+I+D+C, pre-iterative) | ✅ all 0 failures (see [phase_e_fast_gates.md](../phase_e_fast_gates.md)) |
| Custom userrequest probe (3 modes × 172 dispatches) | ✅ 3/3 PASS (see [phase_e_userrequest_probe.md](../phase_e_userrequest_probe.md)) |
| **Shadow iterative (SHADOW_MODE=true, 397 tests)** | **✅ 273 passed, 0 mismatches — exact baseline match** |
| Post-iterative integrity sweep (G+H+E+I+D) | ✅ all 0 failures |
| Cutover rehearsal iterative (KETO_ENABLED=true) | not yet run |

## Artifacts

- `run.log` — nosetests stdout/stderr (test progress chars + selenium screenshots-failure paths)
- `results.xml` — junit-xml of all 397 test outcomes
- `sweep_G.log` / `sweep_H.log` / `sweep_E.log` / `sweep_I-10k.log` / `sweep_D.log` — sweep procedure outputs
- `/tmp/exp_pserve_shadow_iter.log` — full pserve log during iterative (110 min worth of SQL + GraphQL + REST traffic; not committed due to size; preserved on local disk through next paired template reset)

## Next-step gate: cutover rehearsal iterative

To finalize Chunk 11.7 ✅ + unblock Chunk 10:

1. Paired template reset (lingvodoc_exp + keto_exp + Redis db 2)
2. Apply Alembic A again (idempotent post-Pass-1-clean)
3. Set `[keto] enabled = true` in exp dev.ini (KETO_ENABLED=True; SHADOW_MODE
   becomes irrelevant per acl.py:88-89 precedence rule)
4. Restart exp pserve + keto_exp
5. Launch iterative — same nosetests command as shadow run
6. Expected: pass count within selenium flake (typically ±5) of shadow run's
   273. Any test regression specifically in Keto-driven paths is the signal.
7. Post-iterative sweep G+H+E+I+D — all 0 failures expected.
