# Ory Keto Integration — Lingvodoc

**Concise, actionable plan. For tradeoffs, DB stats, and why-decisions, see [rationale.md](rationale.md).**

**Chunk status convention** (three states):

- `(draft)` suffix → chunk is under discussion; design may still change.
- no marker → finalized in plan (approved + written), not yet executed AND verified.
- `✅` suffix → executed AND its acceptance bar (`### Acceptance` subsection) was actually exercised; verification record in [acceptance.md](acceptance.md).

"Code committed but not yet verified" stays unmarked — track execution-without-acceptance via git history of the affected files. See `acceptance.md` for the verification records that justify each `✅`.

## Context

Migrating from a custom ReBAC-like permission system (BaseGroup/Group/user_to_group_association tables) to Ory Keto. The current `check_direct()` in [lingvodoc/lingvodoc/acl.py](../../lingvodoc/lingvodoc/acl.py) is replaced by a new `check_keto()`. `check()`/`groupfinder()` are legacy and out of scope.

## Scope

- **Replace:** `check_direct()` → `check_keto()` at 3 direct call sites:
  - [query.py:9369](../../lingvodoc/lingvodoc/schema/query.py#L9369) (inside `Context.acl_check_if()` cache wrapper — covers all 46 indirect GraphQL callers)
  - [merge.py:499](../../lingvodoc/lingvodoc/views/v2/merge.py#L499) (`create` on `lexical_entries_and_entities`)
  - [merge.py:502](../../lingvodoc/lingvodoc/views/v2/merge.py#L502) (`delete` on `lexical_entries_and_entities`)
- **Migrate:** all basegroup permission data — 33 basegroup rows, ~197k group rows, ~440k user_to_group_association rows.
- **Replace (enumeration reads):** all code sites that READ permissions via legacy models (`.users`, `.groups`, `dbGroup`, `dbBaseGroup`, etc.) must switch to Keto-backed reads. Sites catalogued by Chunk 7.9; rewrites happen in Chunk 9.3.
- **Not touched:** `check()`, `groupfinder()`, anything outside `check_direct` call sites (for checks) and outside the 7.9 catalog (for enumeration reads).

## Script scope (global across chunks)

**Excluded from Keto-awareness work entirely** — these scripts do not need rewrites, must be filtered out of 7.9 / 9.5 discovery sweeps via path filter:

- `lingvodoc/scripts/migrate/` — legacy 2→3 migration; one-off; never re-run.
- `lingvodoc/scripts/restore_entities_fields/` — one-off restore utility.
- `lingvodoc/scripts/migrate_to_keto.py` — the Keto-population script itself; by design reads legacy models.
- Any new Keto-era scripts added during Chunks 6–12 (enumerate explicitly as added).

**IN scope (not excluded, deserve attention):**

- `lingvodoc/scripts/initializedb.py` — runs on every fresh DB provisioning; seeds admin user + admin's legacy basegroups. Disposition handled in Chunk 12 per option (d) — see [rationale.md §"initializedb.py disposition"](rationale.md).
- `lingvodoc/scripts/convert_five_tiers.py` — conversion utility; not one-shot in the sense of irrelevance.
- `lingvodoc/scripts/dictionary_dialeqt_converter.py` — similar.

**Rule:** anything under `lingvodoc/scripts/` NOT on the excluded list is in scope. Excluded list lives here (auditable in review), not only in tooling filters.

## Frontend changes in scope

This plan may freely make coordinated changes to both `lingvodoc` (backend) and `lingvodoc-react` (frontend). Per established project practice (see `~/.claude/memory/project_coordinated_deploys.md`), coordinated FE+BE deploys are routine in lingvodoc — don't treat frontend-touching as a cost in design decisions. Specifically relevant to Chunk 9.3 which rewrites `UserAndOrganizationsRoles` wire format (decision: Approach A per `chunk_9_3_api_survey.md`, dual-format transitional release). Single frontend installation — no other consumers to coordinate with.

## Plan status — at a glance

Snapshot 2026-04-26 15:10 UTC (post Chunk 11.8 cutover-rehearsal-v3 ✅; Chunk 10 + Chunk 12 unblocked).

| Chunk | Status | Notes / remaining bar |
|---|---|---|
| 1 — Wildcards (BatchCheck + `__all__`) | ✅ design | decision chunk; verification rolled into 7 + 11 |
| 2 — Deployment & install | ✅ | binary baked in image, init recipe, daemon healthy |
| 3 — Namespace design (OPL) | ✅ design | minimal OPL; all decisions captured |
| 4 — keto.yml config | ✅ design | minimal config; decisions captured |
| 5 — Python Keto client (REST) | ✅ design | REST chosen over gRPC; client exists |
| 6 — Data migration script | ✅ | 440k+ tuples migrated cleanly; idempotency reverified post-isolation |
| 7 — `check_keto()` function body | ✅ | 5 acceptance bullets all met |
| 7.5 — Pre-rollout parity sweeps | ✅ | A/B/C/D/E/F/G/H all canonically clean post template-DB isolation; ~1.74M probes total, zero unexplained drift; G now 12/12 incl. bulk path |
| 7.9 — Static site enumeration | ✅ | catalog has 47 propagative symbols, ~600 site:line refs; phases a + b done |
| 8 — Grant-write refactor + dead code removal | ✅ (amended) | structural ✓ + manual smoke ✓ + procedure G. **Amendment II landed 2026-04-23**: Chunk 11 shadow window surfaced a missed writer site (`utils/creation.py:create_dbperspective`/`create_dbdictionary` bypassing dual-write helper via direct ORM M2M assignment); fixed in lingvodoc `620a1075`. Amendment policy remains open for future findings. |
| 9 — Keto write-through on grant helpers | landed; behavioral via shadow window | manual smoke ✓ via REST + GraphQL paths; full behavioral via Chunk 11 shadow execution |
| 9.3 — Enumeration-reads refactor | ✅ structural + post-Phase-4a iterative (no regression vs flake; analyzer surfaces zero new actionable readers); behavioral coverage via shadow window still ahead | All 4 steps landed: D1 survey + Step 3 dual-format wire (earlier) + Step 2 helpers (`0bd2fdc4`) + Step 4 site rewrites (`1ffcd4ce` — 25 sites across 15 files; user-form acl overloads added; new `grant_user_permission_dedup` helper; scripts in scope). Post-Phase-4a iterative confirms reader-migration coverage (catalog readers no longer dominate analyzer output; `[keto-9.5]` total entries dropped 2215 → 1193). May still receive retroactive amendments if subsequent runs surface missed sites — same shape as Chunk 8 amendment policy. |
| 9.5 — Runtime legacy-table-access discovery | ✅ (amended) — original analyzer passes clean; 2026-04-23 retroactive filter fix landed after Chunk 11 shadow window exposed a blind spot | poison_log + analyzer (`ae73502c` auto-tag) + opt-out wrapping committed. Pre-Phase-4a baseline (271/397; 5 NEW sites all expected/noise) and post-Phase-4a re-run (266/397, within flake; same 5 NEW sites with auto-tag now applied + permissions.py line shifts) both captured at [`chunk_9_5/`](chunk_9_5/) and [`chunk_9_5/post-phase-4a/`](chunk_9_5/post-phase-4a/). Workflow doc + per-run interpretation procedure at [`chunk_9_5/analyzer_workflow.md`](chunk_9_5/analyzer_workflow.md). **Analyzer filter fix 2026-04-23** (lingvodoc `5638907e`): basename-only catalog match → `(file, symbol)` match; surfaced previously-hidden creation.py writer sites retroactively. Post-✅ amendment section in `chunk_9_5/README.md`. |
| 9.7 — Post-rollout `_for_user`-overload parity sweep | ✅ — 10k + 100k sample sweeps both report `mismatched=0 raised=0` | Procedure I (random-input sweep through `check_direct_for_user` vs `check_keto_for_user`) — `keto_verify/check_for_user_parity.py` (lingvodoc subrepo `40a4a4d4`). Ran against template-reset exp stack (paired `lingvodoc_exp` + `keto_exp`; 440,391 tuples both sides). 786 active users × 34 (ns, action) pairs; 25/34 had real subject_id samples, 9 wildcard-only. Runtime: 10k in ~68s, 100k in ~750s. Artifacts: [chunk_9_7/run_10k.log](chunk_9_7/run_10k.log), [chunk_9_7/run_100k.log](chunk_9_7/run_100k.log). |
| 10 — Cutover | **READY TO FLIP FLAG IN PRODUCTION** — cutover rehearsal v2 ✅ (combined cutover + poison_log + rename-gambit; 277/397 PASS, all 3 audit signals clean — see [`cutover_rehearsal_v2/conclusion.md`](cutover_rehearsal_v2/conclusion.md)) | Hand-off: edit production ini `[keto] enabled = true`, restart pserve, smoke representative GraphQL + REST, bake-in ≥7 days clean before Chunk 11.8 lands. Dispatcher + KETO_ENABLED ini flag in place (`d9bc9345`); A1 dispatch-bypass refactors complete across 11 sites (amendments 01-05) + org-membership architectural revert. |
| 11 — Shadow mode + reconciliation | ✅ — shadow iterative attempt #3 (`bnwqwkvb2`) completed 2026-04-23 19:36 UTC with 274/397 passed (above stable baseline 273) and **zero `[keto-shadow] mismatch` entries** | shadow dispatcher + ini flag (`c03dca76`); reconcile dry-run + drift test ✅. Shadow window discharged by attempt #3 after creation.py dual-write fix (lingvodoc `620a1075`). Full narrative: [`chunk_11/`](chunk_11/) + [`acceptance.md` Chunk 11 section](acceptance.md#chunk-11--reconcile--check_shadow--reconcile-bar-). |
| 11.5 — Write-side + enumeration-read dispatch symmetry | ✅ — post-Chunk-11.5.1 iterative `bzr8iowqa` (2026-04-24 01:43–03:33 UTC, 6595s) completed clean: **273 passed (exact stable baseline match)**, 0 `[keto-shadow]`/`[keto-list-shadow]`/`[keto-write]` mismatches. Post-iterative sweep H 15/15, E 9/9, G 12/12, I 10000/10000, **D 0 divergences** | Core refactor: extends dispatch pattern to writes + enumeration reads, encapsulates creation-pattern sites via `grant_default_permissions(...)` with DEFAULTS constants + `move_users_between_subjects` helper, backwards-compat aliases kept. First acceptance run (b4mwfnro6) surfaced subprocess-spawn config-inheritance gap → Chunk 11.5.1 follow-up fix (see below). Final acceptance: 5 lingvodoc commits for 11.5 (`435cba2d`, `7984fbd3`, `342640d8`, `01327125`, `d26290dd`) + 2 for 11.5.1 (`a37180f6`, `25891347`). |
| 11.7 — Cutover-correctness refactor (NEW 2026-04-25) | ✅ (5 amendments + 1 architectural revert) — post-Phase-D shadow iterative `bk7216j76` clean (273/397). Then **cutover rehearsal v1** surfaced 28 NEW errors → led to **5 amendments** (01: `gql_entity.py` CreateEntity SQL EXISTS bypass; 02→reverted in favor of org-membership architectural revert; 03: 5 query.py / gql_dictionaryperspective.py / dictionary.py A1 sites; 04: 3 more A1 sites via broader pattern grep; 05: 4 dictionary.py role-mgmt permission gates) + the **org-membership-to-Keto architectural revert** (`d538e65e`). **Cutover rehearsal v2** (combined cutover + poison_log + rename-gambit) ✅ 277/397 PASS, all 3 audit signals clean. | Execution: 5 lingvodoc commits for original Phase A-D (`58782991`, `f00b9748`, `ea276987`, `05473ca9`) + 1 alembic migration (`c11745701ab1`); 5 amendments (`5ad35e1b`, `bfcf4d7e`+`d538e65e`, `4e53f06e`, `5cd2e461`, `142dcb44`); workspace artifacts in [`chunk_11_7/`](chunk_11_7/) + [`cutover_rehearsal/`](cutover_rehearsal/) + [`cutover_rehearsal_v2/`](cutover_rehearsal_v2/). Audit-completeness writeup at [`cutover_rehearsal/audit_completeness.md`](cutover_rehearsal/audit_completeness.md). |
| 11.8 — Callsite-shape cleanup (NEW 2026-04-25) | ✅ — cutover-rehearsal-v3 iterative `bebysrwcm` (2026-04-26 13:15–15:06 UTC, 1h 50min) completed clean: **273/397 PASS = stable baseline EXACT MATCH**, -4 vs v2 within selenium flake. Pserve log: 0 critical signals. Post-iter sweeps clean (G 7/0/3-skipped via new --mode keto; H 15/15; E 9/9; D 50/0; I 0 bug-direction mismatched + 1 expected keto-only-extra via new --mode keto). bypass_audit.py: 3 → 2 hits (only documented known exemptions remain). | Execution: 1 lingvodoc commit (`d5771a04` Phase A-H all sites + Alembic B `c11800b0d000`); workspace artifacts in [`cutover_rehearsal_v3/`](cutover_rehearsal_v3/). Refactored 8 site-clusters: dictionary.py role-mgmt 4 sites, gql_basegroup.AddUserToBasegroup, creation.edit_role, gql_organization+organization.py UpdateOrganization, merge.py merge_dictionaries permission gate, userrequests.py state_group/approve_group dropped, userrequests+gql_userrequest add_dict_to_grant `roles` write removed. Alembic B (one-way) drops `roles` from data — applied to lingvodoc + lingvodoc_exp DBs (8 grants cleaned). |
| 11.9 — REST traversal-ACL Keto-ization (NEW 2026-04-25) | ✅ — post-Phase-E shadow iterative `bql1perf1` (2026-04-26 02:53–04:43 UTC, 1h 50min) completed clean: **273 passed (exact stable baseline match)**, **0 `[keto-acl-shadow]` mismatches** (the novel signal from 11.9's `_compare_acl_decisions` helper) + 0 across all other shadow-mode signal families. Pre-iter G/H/E/I/D all 0 failures; per-Acl-shape probe (3 shapes × 2 users + decision-level) ALL PASS; `_evaluate_acl` unit test 12/12 PASS; Phase D live-trace verified DIRECT/SHADOW/KETO routing across 3 modes; post-iter sweep G/H/E/I/D all 0 failures. Combined with Chunk 11.7 ✅, ready for cutover rehearsal | Execution: 2 lingvodoc commits (`cfe577e3` Phase A — quartet in permissions.py + shims; `cb1f2e0f` Phase B — mixin + custom __acl__ updates); workspace artifacts in [`chunk_11_9/`](chunk_11_9/) (phase_d_live_trace.md, phase_e_acl_dispatch_probe.{py,log}, test_evaluate_acl.{py,log}, shadow_iter/{README.md,results.xml,run.log,pre_*.log,post_*.log}). |
| 12 — Backup setup + alembic drop + initializedb + bucket-C deletion | ✅ — final verification iterative `b4cnisdgw` (2026-04-26 22:17 → 2026-04-27 00:11 UTC, 1h 54min) **274/388 PASS, +1 vs 273 baseline = within selenium flake**. Final grep sweep clean (bypass_audit.py: 1 documented exemption only — user_and_login.py:632 org-membership SQL truth; initializedb.py:487 Bucket C exemption RESOLVED in Chunk 12). | 7 main commits + 3 amendments on lingvodoc keto branch. Bucket-C deletions: acl.check chain + groupfinder unwire + acl_by_* shims + sync.py NIE. Code cleanup: permissions.py _direct/_shadow + bulk family deletion (1481→640 lines) + dispatch→keto aliases; models.py BaseGroup/Group/associations deletion; 17 files import-cleaned for add_user_to_group; 14 schema files import-cleaned for BaseGroup/Group; initializedb legacy basegroup seed removed. Alembic drop migration moved to versions/ + applied to lingvodoc_exp (4 tables dropped clean). gql_basegroup.BaseGroup type kept for FE compat with synthetic _BaseGroupRow backing. Restore runbook finalized. **Amendments**: 01 fixed 3 dbBaseGroup body-refs in query.py (motivated the pyflakes-on-every-edit methodology); 02 fixed initializedb.py base_groups dangling ref; 03 added `# inline import:` justification comments to 122 body-imports across 33 files. |

**Critical sequencing**: 9.3 reader migration MUST complete before 12's alembic drop. The "deferred to cleanup release (future)" framing in earlier acceptance.md notes is wrong for the read-side migration — it's a Chunk 12 prerequisite, not a post-cutover follow-up.

**Sequencing as of 2026-04-26 15:10 UTC** (cutover rehearsal v2 ✅ + Chunk 11.8 ✅ — Chunk 10 + Chunk 12 unblocked):

```
  ✅ 11 + 11.5 + 11.5.1 + 11.7 (5 amendments + org-revert) + 11.9
       (as of 2026-04-26 04:43 UTC for 11.9; subsequent amendments
        for 11.7 through 2026-04-26 09:25 UTC)
       ↓
  ✅ Cutover rehearsal v1 (`btdx8g9ty` 2026-04-26 04:53–07:00 UTC) —
     surfaced 28 NEW errors → drove amendments 01-05 + org-revert.
       ↓
  ✅ Cutover rehearsal v2 (`b4dkgttc4` 2026-04-26 09:31–11:21 UTC,
     combined: cutover-rehearsal + poison_log + rename-gambit) —
     **277/397 PASS** all 3 audit signals clean. Audit demonstrably
     complete. See [`cutover_rehearsal_v2/conclusion.md`](cutover_rehearsal_v2/conclusion.md).
       ↓
  ✅ Chunk 11.8 — B' callsite-shape cleanup (8 site-clusters
     refactored) + Alembic B (`c11800b0d000` drops `roles` from
     Grant.additional_metadata, one-way; applied to lingvodoc +
     lingvodoc_exp DBs). Cutover-rehearsal-v3 (`bebysrwcm` 2026-04-26
     13:15–15:06 UTC): **273/397 PASS = stable baseline EXACT MATCH**.
     See [`cutover_rehearsal_v3/README.md`](cutover_rehearsal_v3/README.md).
       ↓
  Chunk 10    — flag flip (KETO_ENABLED=true) — production cutover
       ↓                  one-line `[keto] enabled = true` in prod ini +
                          restart pserve + ≥7-day bake-in. Per the
                          deployment plan; out of scope for this plan.
                          (In-plan-scope cutover validation: cutover-
                          rehearsal-v2 + cutover-rehearsal-v3 both ✅.)
       ↓
  ✅ Chunk 12 — final cleanup (7 commits + 3 amendments; 2026-04-26 → 04-27):
                          + bucket-C: acl.check chain + groupfinder unwire +
                            acl_by_* shims + sync.py NIE
                          + permissions.py _direct/_shadow + bulk family deletion
                            (1481→640 lines); dispatch→keto aliases
                          + models.py BaseGroup/Group/associations deletion
                          + 17 files import-cleaned for add_user_to_group
                          + 14 schema files import-cleaned for BaseGroup/Group
                          + initializedb legacy basegroup seed removed
                          + alembic drop migration drafts/→versions/ + applied
                            to lingvodoc_exp (4 tables dropped clean)
                          + gql_basegroup.BaseGroup type kept for FE compat
                            with synthetic _BaseGroupRow backing
                          + restore runbook finalized
                          + amendment 01: 3 query.py dbBaseGroup body-refs fix
                            (motivated pyflakes-on-every-edit methodology)
                          + amendment 02: initializedb.py:431 base_groups
                            dangling ref fix
                          + amendment 03: 122 body-imports got
                            `# inline import:` justification comments
                          ↓
                          ✅ Final iterative `b4cnisdgw` (1h 54min wall):
                            274/388 PASS, +1 vs 273 baseline, within flake.
                          ↓
                          ✅ Plan close-out: see outcome.md
```

**Plan status**: ✅ **CLOSED** — all in-plan-scope chunks complete; outcome captured in [`outcome.md`](outcome.md). The remaining operational work — **Chunk 10 production flag flip** (one-line ini change + restart in production) and operator-driven application of Alembic B + the Chunk 12 alembic drop in production — are deployment-plan-time concerns, intentionally out of this plan's scope.

Chunks ✅: 1-9.5, 9.7, **11**, **11.5**, **11.5.1**, **11.7** (post 5 amendments + org-revert), **11.9**, **cutover-rehearsal-v2** (combined-validation audit-complete), **11.8** (B' callsite cleanup + Alembic B), **12** (post 3 amendments — see Chunk 12 row above) — as of 2026-04-27 00:11 UTC. See [`cutover_rehearsal_v2/conclusion.md`](cutover_rehearsal_v2/conclusion.md) for the Chunk 11.7 audit-completeness triangulation; see [`outcome.md`](outcome.md) for the plan close-out.

Completed runs:
- Stable iterative (2026-04-23 03:03 UTC): 397 tests / 100 errors / 20 failures / 4 skip → **273 passed**, beats 248-baseline by 25.
- Pre-Phase-4a exp iterative (2026-04-23 04:27 UTC): 397 tests / 101 / 21 / 4 → **271 passed**, within 2 of stable. Analyzer findings: zero actionable (5 NEW-file sites all expected/noise); see [chunk_9_5/](chunk_9_5/).
- Post-Phase-4a exp iterative (2026-04-23 06:42 UTC): 397 tests / 107 / 20 / 4 → **266 passed**, within 7 of stable (selenium flake band ±20). Analyzer findings: zero actionable (same 5 NEW sites; auto-tag now applied to autoflush noise; `[keto-9.5]` total entries dropped 2215 → 1193, -46%); see [chunk_9_5/post-phase-4a/](chunk_9_5/post-phase-4a/).
- Chunk 9.7 parity sweep (2026-04-23 14:55 UTC): 10,000 iterations, `mismatched=0 raised=0`, ran against paired template-reset `lingvodoc_exp` + `keto_exp`. 786 active users × 34 (ns, action) pairs (25 with real subject_ids, 9 wildcard-only). Runtime ~68s. See [chunk_9_7/run_10k.log](chunk_9_7/run_10k.log).
- Chunk 9.7 parity sweep — 10x scale (2026-04-23 15:07 UTC): 100,000 iterations, `mismatched=0 raised=0`. Runtime ~12.5 min. See [chunk_9_7/run_100k.log](chunk_9_7/run_100k.log). Confirms the first-pass clean result wasn't artifact of small sample size.
- Chunk 11 shadow iterative attempt #2 `bg6ibksam` (2026-04-23 17:14 UTC): 397 / 103 / 21 / 4 → **269 passed**, 76 `[keto-shadow] direct=True keto=False` mismatches — all from `utils/creation.py` auto-grant paths bypassing dual-write. Drove three fixes: lingvodoc `620a1075` (creation.py dual-write), `5638907e` (analyzer filter), workspace `6b29755` (catalog amendment). See [chunk_11/README.md](chunk_11/README.md) + [chunk_11/bg6ibksam_mismatches.log](chunk_11/bg6ibksam_mismatches.log).
- **Chunk 11 shadow iterative attempt #3 `bnwqwkvb2` (2026-04-23 19:36 UTC) ✅**: 397 / 99 / 20 / 4 → **274 passed** (above stable baseline 273, within flake), **zero `[keto-shadow] mismatch` entries**. Chunk 11 shadow bar fully discharged. See [chunk_11/bnwqwkvb2_run.log](chunk_11/bnwqwkvb2_run.log) + [chunk_11/bnwqwkvb2_results.xml](chunk_11/bnwqwkvb2_results.xml).

## Stack composition (live during plan development)

Three isolated stacks running side-by-side throughout this plan's execution. Each scoped to a single purpose; full per-stack DB + redis-db + ports + storage isolation via the template-DB pattern (see [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md)). Shared: PostgreSQL server, Keto daemon, MinIO, dedoc, Apertium.

| Stack | Backend tip | Frontend tip | DB | Redis db | Backend port | Frontend port | Storage | Purpose |
|---|---|---|---|---|---|---|---|---|
| **main** | `keto` tip (Keto-aware: Chunks 8/9/9.3/10/11-wiring) | `keto` tip | `lingvodoc` (shared) | 0 (default) | 6543 | 3200 | `/tmp/` | Production-like dev stack; Keto acceptance procedures (A/B/C/D/E/F/G/H); manual smokes |
| **stable** | pre-Keto (`598df61f`) | pre-Keto (`968c50a1`) | `lingvodoc_stable` | 1 | 6643 | 3300 | `/tmp/lingvodoc-stable-storage/` | Iterative test baseline (pre-Keto reference; never touches Keto code paths) |
| **exp** | `keto` tip + Keto-aware | `keto` tip | `lingvodoc_exp` | 2 | 6743 | 3400 | `/tmp/lingvodoc-exp-storage/` | Chunk 9.5 + future Chunk 10/11 execution runs; Keto-aware experimentation without disturbing main |

The exp stack stays as durable infrastructure post-9.5 — same stack hosts Chunks 10 + 11 execution. Stable stack stays for the long-term pre-Keto comparison baseline (its purpose is preserved across the entire plan + into Chunk 11's shadow window comparison).

See rationale.md "Third 'exp' stack — set up 2026-04-23" for the cost/benefit analysis behind adding exp.

---

## Chunk 1: Wildcards — BatchCheck + `__all__` sentinel

**Decision:** `Group.subject_override=true` wildcards map to Keto tuples with a sentinel object string `__all__`. `check_keto()` resolves "specific OR wildcard" via a single `BatchCheck` RPC containing both entries.

**Object-id encoding:**

| Shape | Example | Keto object |
|---|---|---|
| Compound `(client_id, object_id)` | `('dictionary', 'edit', (393, 4))` | `"393_4"` |
| Single int | `('organization', 'edit', 1)` | `"1"` |
| Wildcard (`subject_override=true`) | `('dictionary', 'create', all)` | `"__all__"` |

Delimiter `_` for compound IDs. Keto treats object names as opaque strings; `_` is a pure identifier character with no reserved meaning in URLs, regex, filesystems, or shell — safer than `/` for log-parsing and tooling interop. Real object_ids are bigints (digits only), so `_` can't collide with any digit pattern.

**Keto tuples:**
```
dictionary:393_4#edit@User:5
organization:1#edit@User:1
dictionary:__all__#create@User:7
```

**`check_keto()` behavior:**
- `subject_id = None` → single `Check`: `{namespace}:__all__#{action}@User:X`
- Otherwise → `BatchCheck` with two entries: specific object + `__all__`. Allowed if either returns true.

**OPL config:** minimal — namespace declarations only, no `permits` blocks.

### Acceptance

Pure decision chunk — design self-evident. Verification of correctness happens in Chunk 7 (`check_keto()` exercises the wildcard OR pattern) and Chunk 11 (shadow mode confirms wildcard semantics match `check_direct()` on live traffic).

---

## Chunk 2: Deployment & Installation ✅

**Keto version:** v26.2.0 (latest stable, CalVer, March 2026).

**Deployment model:** Keto runs as a **native binary inside the same container** as the app. Communicates with the app over localhost (gRPC on 4466 read / 4467 write). No new docker-compose service, no cross-container network.

**Database:** Keto gets its **own database** (`keto`) on the **shared PostgreSQL server** already running in the container. No separate PG instance, no new volume — the `keto` database lives alongside `lingvodoc` inside the existing `lingvodoc-pgdata` volume.

### File placement

Two locations with different audiences:

1. **Backend repo** (`lingvodoc/keto/`) — Keto's schema config that's tightly coupled to backend data models. Lives next to the backend code that defines those models; this is also where host/production deployments source the config from.

   ```
   lingvodoc/keto/
   ├── namespaces.ts              # OPL schema — Chunk 3
   ├── keto.yml                   # Keto daemon config — Chunk 4
   └── keto.service               # systemd unit template (host deployment)
   ```

2. **Workspace devcontainer** (`.devcontainer/`) — container init recipe + the SysV init script that recipe installs. These follow the Phase-C init.d/recipes pattern and are container-shape-specific (paths under `/usr/local/bin/init.d/`, `service` command, etc.), so they belong with the other devcontainer files, not in the backend repo.

   ```
   .devcontainer/
   ├── 30-keto.sh                 # init.d recipe — installs config + starts Keto
   └── keto.init.d                # SysV init script for /etc/init.d/keto
   ```

### Container install (Dockerfile changes)

Edits to [.devcontainer/Dockerfile](../../.devcontainer/Dockerfile):

1. Download and install Keto binary (system-wide, image-baked):
   ```dockerfile
   RUN KETO_VERSION=v26.2.0 && \
       curl -fsSL "https://github.com/ory/keto/releases/download/${KETO_VERSION}/keto_26.2.0-linux_64bit.tar.gz" \
         | tar xz -C /usr/local/bin/ keto && \
       chmod +x /usr/local/bin/keto
   ```

2. Install the Keto recipe into `init.d/` so it runs on every container start, alongside the existing `10-postgres.sh` and `20-redis.sh`:
   ```dockerfile
   COPY 30-keto.sh /usr/local/bin/init.d/30-keto.sh
   RUN chmod +x /usr/local/bin/init.d/30-keto.sh
   ```

   The numeric prefix (`30`) places it after Postgres (`10`) and Redis (`20`) but before the lingvodoc DB seeding (`99-lingvodoc.sh`) — Keto needs Postgres up to run migrations, but doesn't depend on the lingvodoc DB.

**No build-time DB creation or migration** — moved to runtime in `30-keto.sh` because Keto config files live in the bind-mounted backend repo and aren't available during image build.

### Container init recipe (`.devcontainer/30-keto.sh` → `/usr/local/bin/init.d/30-keto.sh`)

Mirrors the style of the other recipes (idempotent; bails gracefully if prerequisites missing):

```bash
#!/bin/bash
# Install Keto config + start service. Depends on 10-postgres.sh having run.
set -o pipefail

KETO_SRC=/home/myrix/claude-code/lingvodoc/workspace/lingvodoc/keto
command -v keto >/dev/null || exit 0
[ -d "$KETO_SRC" ] || exit 0

# Install config files from backend repo into FHS paths.
# Re-installs every start so edits to lingvodoc/keto/ propagate after restart.
sudo install -m 755 /home/myrix/claude-code/lingvodoc/workspace/.devcontainer/keto.init.d \
                    /etc/init.d/keto
sudo mkdir -p /etc/keto
sudo install -m 644 "$KETO_SRC/keto.yml"      /etc/keto/keto.yml
sudo install -m 644 "$KETO_SRC/namespaces.ts" /etc/keto/namespaces.ts

# Create keto database if it doesn't exist (idempotent).
sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='keto'" | grep -q 1 \
  || sudo -u postgres createdb keto

# Apply missing Keto migrations — safe to run every start.
sudo /usr/local/bin/keto migrate up -c /etc/keto/keto.yml --yes

# Start the service (no-op if already running).
sudo service keto start
```

The `init-lingvodoc.sh` (now `99-lingvodoc.sh` in init.d) is **not** modified — it stays focused on lingvodoc DB seeding only.

### SysV init script (`.devcontainer/keto.init.d` → `/etc/init.d/keto`)

A standard LSB init script. Starts `/usr/local/bin/keto serve -c /etc/keto/keto.yml` as a daemon; writes PID to `/var/run/keto.pid`; supports start/stop/restart/status. Matches the style of the existing `/etc/init.d/postgresql` and `/etc/init.d/redis-server` that ship in the base image.

For host/production deployment, `lingvodoc/keto/keto.service` is the systemd-equivalent unit (separate from the container's SysV script — the host doesn't use SysV).

### Host install (outside container, real Ubuntu 24.04)

For production deployment on an actual Ubuntu host, the deployment script (out of scope for this chunk — future) does essentially what `init-lingvodoc.sh` does, but uses systemd instead:

1. Install Keto binary to `/usr/local/bin/keto`
2. `cp lingvodoc/keto/keto.yml /etc/keto/keto.yml`
3. `cp lingvodoc/keto/namespaces.ts /etc/keto/namespaces.ts`
4. `cp lingvodoc/keto/keto.service /etc/systemd/system/keto.service` (has `After=postgresql.service` and `Restart=on-failure`)
5. `createdb keto` (once)
6. `keto migrate up -c /etc/keto/keto.yml --yes`
7. `systemctl enable --now keto`

### Files added by this chunk

In the **lingvodoc backend repo**:
- `lingvodoc/keto/namespaces.ts` — OPL schema (Chunk 3)
- `lingvodoc/keto/keto.yml` — Keto daemon config (Chunk 4)
- `lingvodoc/keto/keto.service` — systemd unit template (host deployment)

In the **workspace repo**:
- `.devcontainer/30-keto.sh` — init.d recipe (installs config, creates DB, runs migrations, starts service)
- `.devcontainer/keto.init.d` — SysV init script

### Files modified by this chunk

In the **workspace repo**:
- `.devcontainer/Dockerfile` — download Keto binary; `COPY 30-keto.sh /usr/local/bin/init.d/`

`.devcontainer/init-lingvodoc.sh` is **not** modified — Keto setup lives in its own recipe (`30-keto.sh`), not in the lingvodoc DB-seeding recipe.

### No changes to `.devcontainer/docker-compose.yml`

Keto runs inside the existing `claude` service container, uses localhost networking, and uses the existing `lingvodoc-pgdata` volume indirectly (Keto's tables live in a separate database on the same PG server). No new service, no new volume, no new port publishing.

### Acceptance

After `docker compose build claude && docker compose up -d` and a fresh attach:

- `/usr/local/bin/keto version` reports `v26.2.0`.
- `ls /usr/local/bin/init.d/` includes `30-keto.sh` next to `10-postgres.sh`, `20-redis.sh`, `99-lingvodoc.sh`.
- After `init-services.sh` runs (via `terminal-start.sh`): `service keto status` says running; `ss -tlnp | grep -E "(4466|4467)"` shows two LISTEN entries on 127.0.0.1; `curl http://127.0.0.1:4466/health/ready` returns `{"status":"ok"}`; both `keto` and `lingvodoc` databases exist on the shared Postgres.
- A REST insert + check round-trip on a sample tuple returns `{"allowed":true}` (smoke proof that namespace schema loaded and the write path works).

---

## Chunk 3: Namespace Design (OPL file)

**File:** `lingvodoc/keto/namespaces.ts` (in backend repo; installed to `/etc/keto/namespaces.ts` at runtime by `init-lingvodoc.sh` — see Chunk 2).

**Approach:** Minimal OPL — namespace + relation declarations only, no `permits` blocks. 17 classes total: `User` + `organization` + 15 resource namespaces (one per `BaseGroup.subject` value). Relation names exactly match `BaseGroup.action` values. Namespace names exactly match `BaseGroup.subject` values in snake_case for 1:1 mapping with existing DB data — no transformation logic needed in the migration script.

**File contents** (see [lingvodoc/keto/namespaces.ts](../../lingvodoc/keto/namespaces.ts)):

```typescript
import { Namespace } from "@ory/permission-namespace-types"

class User implements Namespace {}

class organization implements Namespace {
  related: {
    approve: User[]
    create: User[]
    edit: User[]
    members: User[]     // subject-set source for user→org membership
  }
}

class dictionary implements Namespace {
  related: { create: User[]; delete: User[]; edit: User[] }
}
class perspective implements Namespace {
  related: { create: User[]; delete: User[]; edit: User[] }
}
class dictionary_role implements Namespace {
  related: { create: User[]; delete: User[]; view: User[] }
}
class perspective_role implements Namespace {
  related: { create: User[]; delete: User[]; view: User[] }
}
class dictionary_status implements Namespace { related: { edit: User[] } }
class perspective_status implements Namespace { related: { edit: User[] } }
class approve_entities implements Namespace {
  related: { create: User[]; delete: User[]; view: User[] }
}
class lexical_entries_and_entities implements Namespace {
  related: { create: User[]; delete: User[]; view: User[] }
}
class language implements Namespace {
  related: { create: User[]; delete: User[]; edit: User[] }
}
class translations implements Namespace { related: { delete: User[]; edit: User[] } }
class translation_string implements Namespace { related: { create: User[] } }
class edit_user implements Namespace { related: { edit: User[] } }
class grant implements Namespace { related: { approve: User[]; create: User[] } }
class merge implements Namespace { related: { create: User[] } }
```

**Future-use note embedded as a comment in the file:** if organization-mediated grants are re-enabled, update each resource namespace's relation types from `User[]` to `(User | SubjectSet<organization, "members">)[]` to allow subject-set tuples like `dictionary:393_4#edit@organization:7#members`. Currently omitted since `organization_to_group_association` has 0 rows.

**Tuple examples this schema accepts:**
```
dictionary:393_4#edit@User:5
dictionary:__all__#create@User:7
organization:1#edit@User:1
organization:7#members@User:5          # future use
```

### Acceptance

- File present at `lingvodoc/keto/namespaces.ts` and gets installed to `/etc/keto/namespaces.ts` by `30-keto.sh`.
- Keto daemon loads it without error at startup (verified by clean `/var/log/keto.log` — no schema-parse errors).
- Inserting a tuple in each declared namespace via REST succeeds (Chunk 2 smoke covers `dictionary`; full per-namespace coverage comes via the migration script in Chunk 6).

---

## Chunk 4: Keto Configuration (keto.yml)

**File:** `lingvodoc/keto/keto.yml` (in backend repo; installed to `/etc/keto/keto.yml` at runtime by `init-lingvodoc.sh` — see Chunk 2).

**Role:** Development-tuned Keto daemon config. Inline comments document which values production typically overrides; production deployers customize the file on their servers rather than maintaining a parallel `keto-production.yml` in the repo.

**Key settings:**

| Setting | Value | Notes |
|---|---|---|
| `dsn` | `postgres://postgres@/keto?host=/var/run/postgresql&sslmode=disable` | Unix socket + trust auth (matches `development.ini` DB pattern) |
| `namespaces.location` | `file:///etc/keto/namespaces.ts` | Absolute path; same value on host deployments |
| `serve.read.host/port` | `127.0.0.1 / 4466` | Localhost-only; no external access |
| `serve.write.host/port` | `127.0.0.1 / 4467` | Same rationale |
| `log.level` | `debug` | Matches `development.ini` `level = DEBUG` for main logger |
| `log.format` | `text` | Human-readable for dev; flip to `json` for production |
| `log.leak_sensitive_values` | `false` | Never enable — dev or prod |
| `tracing.provider` | `""` | No distributed tracing; add OTel here if introduced later |

**No `version` key:** Optional in v26.2.0's config schema. Ory's own example configs still use `v0.6.0-alpha.1` from years ago, making the field effectively legacy. Omitted for cleanliness.

**REST API also exposed:** Keto's gRPC ports serve both gRPC and REST on the same bind address. No config flag needed. Useful for ad-hoc `curl localhost:4466/relation-tuples?...` debugging.

**File contents:** see [lingvodoc/keto/keto.yml](../../lingvodoc/keto/keto.yml).

### Acceptance

- File parses without schema-validation errors (`keto migrate up -c /etc/keto/keto.yml` does not abort with config errors). Note: `tracing.provider: ""` fails this check — the block must be omitted entirely if no tracer is configured. (Discovered during Chunk 2 execution.)
- Keto daemon starts cleanly with this config and serves on the documented ports.

---

## Chunk 5: Python Keto Client (REST via `ory-keto-client`)

**Decision:** Use the `ory-keto-client` PyPI package (REST over urllib3) as the transport. gRPC via generated stubs was the faster alternative on localhost (~0.5–1 ms/request + some CPU) but rejected on maintenance/complexity grounds. See [rationale.md](rationale.md) Chunk 5 for the full comparison and the criteria that would flip the decision.

**Package:** `ory-keto-client>=25.4.0,<26` — add to [lingvodoc/server-requirements-1.txt](../../lingvodoc/server-requirements-1.txt). Auto-generated by Ory from Keto's OpenAPI spec; tracks Keto releases. 25.4.0 is API-compatible with the v26.2.0 server for the endpoints we use: `check_permission`, `batch_check_permission`, `patch_relationships`.

> **Note:** the correct package is `ory-keto-client` (self-hosted Keto REST API), **not** `ory-client` (which is the Ory Network / SaaS SDK and contains no Keto classes).

**File:** `lingvodoc/lingvodoc/keto_client.py` — sibling of [acl.py](../../lingvodoc/lingvodoc/acl.py). Thin wrapper. Module-level `ApiClient` singletons (thread-safe; urllib3 `PoolManager` handles connection keep-alive). Sync only — matches Pyramid WSGI.

**Public API (4 functions):**

| Function | Use site | Underlying call |
|---|---|---|
| `check(ns, obj, rel, user_id) -> bool` | Anywhere a single check is enough | `PermissionApi.check_permission` |
| `batch_check(entries) -> list[bool]` | `check_keto()` wildcard OR pattern (Chunk 1) | `PermissionApi.batch_check_permission` |
| `write_tuples(entries)` | Migration script (Chunk 6); runtime grants | `RelationshipApi.patch_relationships` (insert) |
| `delete_tuple(ns, obj, rel, user_id)` | Ungrant operations | `RelationshipApi.patch_relationships` (delete) |

**Subject encoding:** user subjects as opaque strings `f"User:{user_id}"`. Object IDs stringified (`"393_4"`, `"1"`, `"__all__"` — see Chunk 1).

**Endpoint URLs via `.ini`, not hardcoded.** `keto_client` exposes a startup-time `configure(read_url=None, write_url=None)` that overrides module-level defaults. Endpoint URLs live in a `[keto]` section of the `.ini` file, matching the existing `[cache:redis:args]` pattern.

Added to [development.ini](../../lingvodoc/development.ini):
```ini
[keto]
read_url = http://127.0.0.1:4466
write_url = http://127.0.0.1:4467
```

Wired in [lingvodoc/__init__.py](../../lingvodoc/lingvodoc/__init__.py) immediately after the cache block:
```python
if parser.has_section('keto'):
    from lingvodoc import keto_client
    keto_client.configure(**dict(parser.items('keto')))
```

Defaults remain baked in for code paths that bypass the Pyramid app factory (unit tests, standalone scripts like the migration script in Chunk 6). The committed `production.ini` has not been updated since its initial commit; real production runs on a custom config file maintained server-side. The `[keto]` section for production goes into that server-side custom config (alongside the real DB DSN, SMTP credentials, etc.), not into the committed `production.ini`.

**Mandatory in-source comment:** top-of-file module docstring must explicitly document (1) REST was chosen for simplicity/maintenance ease, (2) it is probably **not** the most performant transport (gRPC saves ~0.5–1 ms/request on localhost), (3) if Keto call performance ever becomes a concern, gRPC is the escape hatch — with a pointer to the proto files (`proto/ory/keto/relation_tuples/v1alpha2/` in ory/keto v26.2.0, services `CheckService` and `WriteService`). The public wrapper API is designed to be transport-agnostic: a future gRPC swap changes only the internals.

**Verification at execution time:** exact class/method names from `ory_keto_client.models` (`BatchCheckPermissionBody`, `RelationQuery`, `Relationship`, `RelationshipPatch`) come from research summaries, not a tested install. First run must confirm imports resolve; small renames are possible.

**File contents:** see [lingvodoc/lingvodoc/keto_client.py](../../lingvodoc/lingvodoc/keto_client.py).

### Acceptance

- `python -c "from lingvodoc import keto_client"` succeeds in the project venv (imports resolve; no `ImportError` from optimistic class-name guesses).
- `keto_client.check(...)`, `batch_check(...)`, `write_tuples(...)`, `delete_tuple(...)` round-trip cleanly against the running Keto daemon (insert → check returns True → delete → check returns False). Easiest as a small ad-hoc Python script before cutover; no formal test infra required.
- After Pyramid app startup with a `[keto]`-equipped `.ini`, `keto_client._read_url` / `_write_url` reflect the configured endpoints (sanity-check that the `configure()` hook fires).

---

## Chunk 6: Data Migration Script ✅

**Purpose:** one-shot script that reads existing permission data from the SQL DB and populates Keto with the equivalent relation tuples. Run once per environment as part of the cutover from the old permission system to `check_keto()`.

**File:** `lingvodoc/lingvodoc/scripts/migrate_to_keto.py`. Invocation:

```
python -m lingvodoc.scripts.migrate_to_keto <config.ini> [--reset] [--dry-run] [--batch-size N]
```

Bootstrap via `pyramid.paster.bootstrap(config_path)` — matches the existing script convention (see [deleted_at_fix.py](../../lingvodoc/lingvodoc/scripts/deleted_at_fix.py)) and auto-configures `keto_client` from the `.ini`'s `[keto]` section via the hook added in Chunk 5.

**What gets migrated:**

| Source | Count | Keto tuple shape |
|---|---|---|
| `user_to_group_association` × `Group` × `BaseGroup` (wildcard, `subject_override=true`) | hundreds | `{subject}:__all__#{action}@User:{uid}` |
| Same chain (compound object) | ~440k | `{subject}:{cid}_{oid}#{action}@User:{uid}` |
| Same chain (single-int object — 6 groups, all `organization`) | handful | `organization:{oid}#{action}@User:{uid}` |
| `user_to_organization_association` | 1 | `organization:{oid}#members@User:{uid}` |
| `organization_to_group_association` | 0 | skipped (empty; no SubjectSet tuples per Chunk 3) |

**Critical: Keto duplicate-insert is NOT idempotent.** Verified against Keto source (`internal/persistence/sql/relationtuples.go:InsertRelationTuple`): every insert generates a fresh UUID `shard_id` and uses it as part of the composite primary key, so the same logical tuple can be inserted many times as duplicate rows. No `ON CONFLICT DO NOTHING`, no unique constraint on tuple content. Re-running the script naively would multiply all 440k tuples. Design implications baked in below.

**CLI flags:**

| Flag | Behavior |
|---|---|
| `--reset` | Delete all tuples in target namespaces before inserting. **Required** for any re-run on a non-empty Keto. Destructive — operator must opt in explicitly. |
| `--dry-run` | Read everything, print summary (counts per namespace, sample tuples) to stdout. No writes to Keto. |
| `--batch-size N` | Tuples per `write_tuples()` call. Default: **1000**. |

**Default behavior without `--reset`:** pre-check each target namespace. If any contain tuples, abort with a message pointing at `--reset`. This is defense-in-depth against accidental re-runs on production.

**Prerequisite (Chunk 5 addendum):** add `delete_tuples_by_namespace(namespace: str)` to `lingvodoc/keto_client.py`. Wraps the `ory-keto-client` `RelationshipApi.delete_relationships(namespace=...)` call. Exact method name verified at implementation time.

**Script structure (sketch):**

```python
# Bootstrap auto-configures keto_client via __init__.py [keto] reader.
pyramid_env = paster.bootstrap(config_path)

if not args.dry_run:
    if args.reset:
        for ns in TARGET_NAMESPACES:
            keto_client.delete_tuples_by_namespace(ns)
    else:
        assert_namespaces_empty(TARGET_NAMESPACES)   # aborts if populated

query = (
    DBSession.query(
        BaseGroup.subject, BaseGroup.action,
        Group.subject_client_id, Group.subject_object_id, Group.subject_override,
        user_to_group_association.c.user_id,
    )
    .join(Group, Group.base_group_id == BaseGroup.id)
    .join(user_to_group_association,
          user_to_group_association.c.group_id == Group.id)
)

batch, total, last_report = [], 0, time.monotonic()
for subject, action, cid, oid, override, uid in query.yield_per(2000):
    obj = encode_object(cid, oid, override)     # "__all__" | f"{cid}_{oid}" | str(oid)
    batch.append((subject, obj, action, uid))
    if len(batch) >= args.batch_size:
        flush(batch, dry_run=args.dry_run)
        total += len(batch); batch.clear()
    if time.monotonic() - last_report >= 0.5:
        log.info(f"migrated {total} tuples")
        last_report = time.monotonic()
flush(batch, dry_run=args.dry_run)

# Then user_to_organization_association -> members tuples
migrate_org_membership(args)

# Verification
if not args.dry_run:
    verify_counts()   # aborts with nonzero exit if any namespace's SQL count != Keto count
```

**Error handling:**

| Error type | Response |
|---|---|
| Transient (connection refused, timeout, 5xx) | Retry 3× with exponential backoff (1s, 2s, 4s); abort if all fail |
| Data (malformed group row: cid=NULL, oid=NULL, override=false) | Abort immediately with clear message — forces explicit fix, no silent skip |
| `--reset` target non-empty after delete | Abort (indicates concurrent writes or Keto bug) |

**Progress reporting.** Time-based (every 0.5 s wall-clock), not batch-based. Rate-agnostic: works whether the migration takes 3 seconds (localhost dev) or 30 seconds (slow Keto). Produces ≤ 2 lines/second — inside the "several per second" target.

**Verification (in-script, not deferred to Chunk 11).** For each target namespace: count SQL rows that would produce tuples there vs actual Keto tuple count. Report mismatches with details. Non-zero exit code on mismatch. Shadow mode in Chunk 11 remains useful for a different purpose (check *semantics* match, not just tuple counts).

**Files added by this chunk:**
- `lingvodoc/lingvodoc/scripts/migrate_to_keto.py`

**Files modified by this chunk:**
- `lingvodoc/lingvodoc/keto_client.py` — add `delete_tuples_by_namespace()`

### Acceptance

Run against the dev DB (sentinel-restored from `data/*.sql.xz`):

- `python -m lingvodoc.scripts.migrate_to_keto development.ini --dry-run` reports per-namespace tuple counts that match expected SQL-side counts (sanity check vs the rationale.md numbers: ~440k compound tuples, ~hundreds of wildcard tuples, ~1 organization-membership tuple).
- `python -m lingvodoc.scripts.migrate_to_keto development.ini --reset` (after a fresh run) populates Keto, then the in-script verification step reports zero count mismatches and exits 0.
- A spot-check via REST: pick a known SQL grant for user_id=1 (admin) and confirm the corresponding Keto tuple exists (`curl /relation-tuples?namespace=...&object=...&subject_id=User:1`).
- Re-running without `--reset` aborts with a clear "non-empty namespace" message (defense-in-depth check works).

---

## Chunk 7: `check_keto()` function body ✅

**File:** `lingvodoc/lingvodoc/acl.py` — add `check_keto()` next to existing `check_direct()` ([acl.py:192](../../lingvodoc/lingvodoc/acl.py#L192)). No call sites flipped yet — that's Chunk 10.

**Signature** must match `check_direct()` exactly (same args, same return type) so the Chunk 10 cutover is a one-line swap at each site:

```python
def check_keto(client_id, request, action, subject, subject_id) -> bool:
```

`subject_id` shapes (verbatim from `check_direct()`):

| Shape | Meaning | Keto object encoding (Chunk 1) |
|---|---|---|
| `(client_id, object_id)` tuple | Compound resource id | `f"{cid}_{oid}"` |
| `int` | Single-id resource (`organization` only in practice) | `str(oid)` |
| `None` | Wildcard / anonymous | `"__all__"` (or special-case path; see below) |

### Pre-check special cases (in order)

The three cases live as pre-checks before any Keto call. **No new Keto tuples** are written for these — they're behavioral state of the perspective/user, not grants.

**1. Anonymous user (no `client_id` or no `user`).** Mirrors `check_direct()` lines 206–221:
- Resolve `subject_id` → `(subject_client_id, subject_object_id)`. If not a tuple, return False.
- Look up `DictionaryPerspective` by that id. If state is `'Published'` or `'Limited access'` AND action is `'view'` or `'preview'`, return True; otherwise False.
- This case never reaches Keto.

**2. `subject == 'approve_entities'` with tuple `subject_id`.** Mirrors `check_direct()` lines 230–238:
- Look up `DictionaryPerspective`. If state is `'Published'` or `'Limited access'` AND action is `'view'` or `'preview'`, return True (early bypass — no Keto call).
- Otherwise fall through to the normal Keto check below.

**3. Deactivated user (`not user.is_active`) with non-`'view'` action.** Mirrors `check_direct()` lines 242–243 and 311–312:
- Return False early. No Keto call.

### Main check (Keto)

After pre-checks, the actual permission decision uses `keto_client.batch_check()` with two entries — specific object + `__all__` wildcard — per Chunk 1's wildcard OR pattern:

```python
specific_obj = encode_object(subject_id)        # "393_4" | "1" | …
entries = [
    (subject, specific_obj, action, user.id),   # specific
    (subject, "__all__",    action, user.id),   # wildcard
]
return any(keto_client.batch_check(entries))
```

Where `encode_object(subject_id)`:
- Tuple `(cid, oid)` → `f"{cid}_{oid}"`
- Int `oid` → `str(oid)`

`encode_object` lives in `keto_client.py` (sibling of `check_keto`'s call). Note: `migrate_to_keto.py` carries its own local 3-arg variant (`encode_object(cid, oid, override)`) that takes raw SQL fields and dispatches to the same encoded form — kept local because the migration script reads pre-merged columns straight off the `Group` row, while `keto_client.encode_object(subject_id)` takes the already-merged shape used at check sites.

### Difference from `check_direct()`: no by-organization fallback

`check_direct()` walks `user_to_organization_association` + `organization_to_group_association` as a fallback grant path (lines 278–301). Per Chunk 3 + Chunk 6, we omitted SubjectSet tuples from the namespace schema and migration script because `organization_to_group_association` has 0 rows. So `check_keto()` has no organization-grant walk — it would never find anything.

If org-mediated grants are re-enabled in the future, both the namespace schema (Chunk 3) and `check_keto()` would need updates: schema gains `(User | SubjectSet<organization, "members">)[]` relation types, and `batch_check()` entries gain a third form using `subject_set` instead of `subject_id`. The Chunk 3 future-use comment already calls this out.

### `client_id` resolution

`check_direct()` calls `get_effective_client_id(client_id, request)` first (acl.py:198) to handle delegated/sudo'd auth. `check_keto()` does the same — it's a request-context concern, not a Keto concern.

### Files added by this chunk

None — `check_keto()` is added inside the existing `acl.py`.

### Files modified by this chunk

- `lingvodoc/lingvodoc/acl.py` — add `check_keto()` function (does not touch `check_direct()`).
- `lingvodoc/lingvodoc/keto_client.py` — add `encode_object(subject_id)` helper.

### Acceptance

Tested in a Python REPL inside the running container with the dev DB seeded and `migrate_to_keto.py --reset` already run (so Keto contains the equivalent of all SQL grants):

- **Signature parity:** `from lingvodoc.acl import check_keto, check_direct; assert check_keto.__code__.co_argcount == check_direct.__code__.co_argcount` (sanity check that Chunk 10's call-site swap will be drop-in).
- **Anonymous Published-perspective view:** `check_keto(None, request, 'view', 'perspective', (cid, oid))` returns True for a known Published perspective; False for the same perspective when its state is `'WiP'`.
- **`approve_entities` bypass:** `check_keto(client_id, request, 'view', 'approve_entities', (cid, oid))` returns True for a Published perspective even when no SQL/Keto grant exists for that user.
- **Deactivated-user deny gate:** for `user_id=141` (the test deactivated account from `reference/dev_mode_host.md`), `check_keto(141, request, 'edit', 'dictionary', (cid, oid))` returns False even when matching grants exist; `check_keto(141, request, 'view', ...)` returns True if grants exist.
- **Spot-check parity with `check_direct()`:** for ~20 hand-picked (subject, action, subject_id, user) tuples covering wildcard grants, specific grants, and no-grant cases, `check_keto()` returns the same answer as `check_direct()`. Full parity check is Chunk 11's shadow mode — this is the smoke level.

---

## Chunk 7.5: Pre-rollout parity sweeps ✅

**Goal:** strong pre-production correctness assurance for `check_keto()` vs `check_direct()`. Designed to land BEFORE the deployment plan that does production rollout (which is a future, separate plan), and run NOW against current data + later against the latest production-data snapshot before the actual rollout decision.

**Why this chunk** (full reasoning in [rationale.md §"Why pre-rollout parity sweeps"](rationale.md)): we have no guarantee of production shadow mode at deployment time. Whatever assurance we want has to come from pre-production verification on production-derived data. This chunk packages all the procedures that don't fit naturally elsewhere into one batch — designed once, reused at multiple time points (now, before deployment-plan rollout, after any related design change).

### Procedures

Eight independent verification procedures (six check-parity + two list-parity), each with its own self-test and acceptance bar. Run-time-bounded so each can be invoked for "as long as we have." Implemented as scripts under `lingvodoc/scripts/keto_verify/`.

**Symmetric check-parity + list-parity**: check- and list-parity have symmetric broad scope. Per [rationale.md §"D5 — list-parity symmetric with cross-verification"](rationale.md), they are not mathematically redundant:
- Check uses Keto's `/check` API + our `check_direct` code path.
- List uses Keto's `/relation-tuples` API + our legacy-ORM enumeration code path.
- Different code paths on BOTH sides. A bug on either side (Keto cache incoherence between check and list APIs, OR asymmetry in our helpers) surfaces only under cross-verification.

**Cross-verification mandate**: at least 30% of tuples exercised in procedure A (check-parity) MUST also be exercised in procedure C (list-parity) on the same (user, object) or (user, namespace) scope. Same underlying data, two API paths, two code paths — any disagreement is a load-bearing finding.

**A. Exhaustive grant-row sweep + self-test.** Iterate every `(user_id, basegroup, subject, subject_id)` grant in SQL via `user_to_group_association`/`group_to_basegroup_association`. For each, assert `check_keto(user, action, subject, subject_id) == True` for the action implied by the basegroup. **Self-test before the real sweep**: deliberately introduce a known mismatch (e.g., synthetic Keto tuple removed for one hand-picked grant) and confirm the tool catches it; if self-test passes, trust the tool's output for the real sweep. Catches migration encoding bugs on positive cases.

**B. Random no-grant matrix sweep.** Sample N perspectives × M users × all actions. For each combination NOT covered by an SQL grant row, assert `check_keto(...) == check_direct(...) == False`. Random sampling — runtime-bounded (`--samples=N` arg). Catches false positives in `check_keto()` (returning True where it shouldn't).

**C. Object-level list-parity sweep.** For each sampled object (perspective, dictionary, organization, ... — across all 15 resource namespaces): `list_keto(namespace, object)` returns relation tuples via Keto's `/relation-tuples` API; `list_direct(namespace, object)` walks the legacy ORM (`Group` filter by subject + users). Assert `set(keto_tuples) == set(direct_tuples)` grouped by `{subject_id → [relations]}`. Sample breadth: same population scope as A (broad across all namespaces). Cross-verification targets: at least 30% overlap with A's sampled tuples. Runtime-bounded (`--samples=N` or `--duration=Ns`). Catches: missed enumeration rewrites (Chunk 9.3), Keto cache incoherence between check and list APIs, asymmetric drift in our helpers that only shows on enumeration paths.

**D. Per-user list-parity sweep.** For each sampled user: `list_permissions_of_user_keto(user_id)` vs a legacy-ORM equivalent that walks `user_to_group_association` → `Group` → `BaseGroup`. Assert same `{namespace → object → [relations]}` structure. Smaller sample than C (users << objects); covers the "all my permissions" UX path (e.g., admin user lookup, user profile permission view).

**E. Semantic edge-case assertions.** Small dedicated test script (~10-20 assertions) that hits documented quirks with explicit expected outcomes:
- Anonymous user + Published perspective → allow.
- Anonymous user + WiP perspective → deny.
- Deactivated user (e.g. `user_id=141`) + view action with grant → allow.
- Deactivated user + edit action with grant → deny.
- `approve_entities` subject bypass for admin.
- Wildcard `subject_override=True` precedence over specific grants.
- Org-mediated grant queries → deny (currently zero org grants in data; both `check_direct` and `check_keto` correctly return False).

These assertions are reviewer-readable: a human can confirm each is the desired semantic in 5 minutes. Catches semantic errors in `check_keto()` body (Chunk 7) that other procedures might miss because they sample at low coverage.

**F. Property-based fuzz.** Generate random plausible (user_id, action, subject, subject_id) tuples — both within and outside the granted set — and assert parity between `check_keto` and `check_direct`. Runtime-bounded (`--duration=Ns`). Catches boundary bugs that deterministic procedures might miss (subject_id encoding edge cases, wildcard logic corners).

**G. Write-path verification.** Sequence of live grant operations through the Chunk-9 grant helpers, then re-run procedure A's parity sweep. Verifies grants made through the new path land correctly in BOTH SQL and Keto, not just verifies pre-existing grants. Can piggyback on the test-suite differential — `test_*_roles` tests exercise grant operations.

**H. Keto daemon schema health check.** Independent of the permission verification proper:
- Keto daemon loads `namespaces.ts` without warnings or errors in its own log.
- Synthetic per-namespace test: write a tuple, read it back via `check`, assert shape matches expected. Verifies Keto-daemon-level roundtrip for each namespace.

Catches Keto config bugs (wrong relation type, wrong subject shape) that produce silent-wrong-answers from `check_keto`.

### Notes on intentional divergences

Verification expects EXACT parity between `check_keto` and `check_direct`. There is currently no documented intentional divergence in observable behavior (the documented "no by-organization fallback" difference is unobservable: `organization_to_group_association` has zero rows, so both functions return False for org-grant queries vacuously). Any divergence found by these procedures is a real bug.

If a future redesign introduces an intentional behavior difference (e.g., re-enables org-mediated grants), that redesign moment includes redesigning the verification procedures to match. There is no general "exclusion rules" mechanism — that would risk masking the exact bug class these procedures exist to find.

### Files added by this chunk

- `lingvodoc/lingvodoc/scripts/keto_verify/exhaustive_grant_sweep.py` (procedure A)
- `lingvodoc/lingvodoc/scripts/keto_verify/no_grant_matrix.py` (procedure B)
- `lingvodoc/lingvodoc/scripts/keto_verify/object_list_parity.py` (procedure C)
- `lingvodoc/lingvodoc/scripts/keto_verify/user_list_parity.py` (procedure D)
- `lingvodoc/lingvodoc/scripts/keto_verify/semantic_edge_cases.py` (procedure E)
- `lingvodoc/lingvodoc/scripts/keto_verify/property_fuzz.py` (procedure F)
- `lingvodoc/lingvodoc/scripts/keto_verify/write_path_check.py` (procedure G)
- `lingvodoc/lingvodoc/scripts/keto_verify/schema_health.py` (procedure H)
- `lingvodoc/lingvodoc/scripts/keto_verify/README.md` (how to invoke each, recommended run-time budget per environment)

### Acceptance

- All eight procedures runnable + self-test passes for A and C (C's self-test: synthetically extra tuple on one object in Keto → parity must flag).
- Run on the current pre-Keto data snapshot (after Chunks 6+7+8+9+9.3 are in place):
  - A: 100% positive parity over the entire grant set, exit 0.
  - B: zero false positives over a configured sample size (recommended initial: 1000 perspectives × 50 users × all actions ≈ 750K checks).
  - C: zero divergences over a configured object-sample size (recommended initial: 5000 objects stratified across all 15 namespaces).
  - D: zero divergences over a configured user sample (recommended initial: 500 users stratified by permission count).
  - Cross-verification: at least 30% of A's sampled tuples also exercised in C.
  - E: all assertions pass.
  - F: zero mismatches over the configured runtime (recommended initial: 60 minutes).
  - G: parity preserved after grant operations.
  - H: Keto daemon healthy, all namespaces roundtrip cleanly.
- Run-time budgets per procedure documented in the script README so the deployment plan knows how long each takes for sizing.

### What this chunk does NOT do

- Does not switch any production reads to `check_keto()` (Chunk 10).
- Does not require shadow mode (Chunk 11) to be active.
- Does not address production-rollout operational concerns — those go to the future deployment plan.

---

## Chunk 7.9: Static site enumeration ✅

**Goal:** produce an exhaustive, reviewable catalog of source-code locations that reference legacy permission models and tables. This catalog is the work-list for Chunks 8 and 9.3 (rewrites); gaps here become blind spots there.

**Analysis-only chunk**. Nothing lands in main from this work. Performed on a throwaway branch + throwaway DB clone; output is a single markdown catalog.

**Why static (not only runtime)**: Python's dynamic dispatch means `ruff` and grep miss some call sites; but many references surface statically if the referenced symbol disappears. Static discovery catches everything that names the symbol, regardless of test coverage. Runtime discovery (Chunk 9.5) complements by covering dynamic cases the tests exercise. Both together approach exhaustiveness.

**Why no alembic step**: DB is at HEAD. `alembic upgrade head` is a no-op; it won't surface any references to legacy tables. Concerns about alembic migration correctness live in Chunk 12 (the drop migration), not here. See [rationale.md §"Why Chunk 7.9 static site enumeration"](rationale.md) for full reasoning.

### Phase 7.9a — Python-level static discovery

On a throwaway branch of `lingvodoc` backend:

1. Delete from `models.py`: the `BaseGroup`, `Group`, `user_to_group_association`, `organization_to_group_association` class/table definitions. Delete all related relationships that reference these (e.g., `User.groups`, `Group.users`, `Organization.groups`).
2. **Grep-based symbol catalog (primary tool).** Run a pattern-categorized grep for legacy symbol references across `lingvodoc/` (excluding the path-filter list). Categorize by usage pattern (import, enumeration read, grant write, revocation, query, admin mutation). See `chunk_7_9/catalog.md` from the first-cut run for the exact patterns + their counts.

   **Why grep, not ruff F821**: `ruff --select=F821` was tried first per the original plan. It proved insufficient because `from lingvodoc.models import BaseGroup` SATISFIES name-resolution from ruff's perspective regardless of whether `BaseGroup` actually exists in `models.py`. Ruff therefore caught only the 10 references inside `models.py` itself; the other ~200 references across 24+ files were invisible. Grep does not have this limitation — text-scan finds every literal occurrence. Recorded in `chunk_7_9/catalog.md` "Method note" for posterity. (The model-deletion step above is still useful — it surfaces the `models.py`-internal refs and gives a runtime forcing function for any subsequent dynamic-discovery work.)

3. (Best-effort) Run `python -c "import lingvodoc.SUBMODULE"` for each submodule. Note: `lingvodoc/__init__.py` imports `acl.py` which imports legacy models, so most submodule imports fail the same way (cascade). Per-module signal would require parsing `import` statements via AST rather than executing them. **Deferred** as a refinement; the grep catalog already gives the file-level + line-level signal needed to drive Chunks 8 + 9.3.

4. Revert the branch (don't merge; don't commit the deletions).

Output: structured catalog (`chunk_7_9/catalog.md` summary + `catalog_raw.txt` raw grep output by category), aggregated per source file and per usage pattern.

### Phase 7.9b — DB-level static discovery

On a **throwaway DB clone** (separate DB on the shared Postgres, `lingvodoc_keto_7_9b`, populated via `pg_dump lingvodoc | psql lingvodoc_keto_7_9b`; must not disturb the shared `lingvodoc` DB used by pserve + iterative tests):

1. Rename legacy tables + capture Postgres dependency output:
   ```sql
   -- Pre-rename: enumerate FKs, views, and triggers referencing the 4 tables
   -- Then perform:
   ALTER TABLE basegroup RENAME TO basegroup_OLD_PRE_KETO;
   ALTER TABLE "group"   RENAME TO group_OLD_PRE_KETO;
   ALTER TABLE user_to_group_association         RENAME TO user_to_group_association_OLD_PRE_KETO;
   ALTER TABLE organization_to_group_association RENAME TO organization_to_group_association_OLD_PRE_KETO;
   ```

   **Rename, don't drop**: reversible via inverse `ALTER`, zero data loss, multi-day discovery is safe. Postgres RENAME preserves FK/view/trigger dependencies (they move along with the renamed table) but the pre-rename enumeration of dependencies IS the valuable signal — it shows what other DB objects refer to these 4 tables.

2. `rg` for raw SQL table-name references in backend code (scope: `FROM basegroup`, `INTO basegroup`, `UPDATE basegroup`, same for other 3 tables, careful about English word "group" via SQL context gates).

3. **Optional: ORM smoke** — start a pserve against the renamed DB, run a brief test-suite fragment. Execute-time failures name call sites via `psycopg2.errors.UndefinedTable`. **Deferred in practice** since Chunk 9.5 runtime poisoning subsumes it (exercises code paths dynamically); the grep + dependency-audit deliverables are the unique 7.9b value.

Output: `chunk_7_9/catalog.md` Phase 7.9b section with DB-dependency listing + raw SQL grep results.

### Phase 7.9c — merge

Union 7.9a (Python grep catalog) + 7.9b (DB-layer findings) into `chunk_7_9/catalog.md`. If 7.9b surfaces references not in 7.9a's catalog, fold them into the per-category tables. If zero new findings, amend the catalog's "Limitations" section noting 7.9b validated no additional sites exist at the DB layer. The existing `chunk_7_9/catalog.md` v3 already has the structure; 7.9b findings get appended as a dedicated section.

### Script exclusion filter

Per "Script scope" in plan.md preamble, exclude from both 7.9a and 7.9b:
- `lingvodoc/scripts/migrate/`
- `lingvodoc/scripts/restore_entities_fields/`
- `lingvodoc/scripts/migrate_to_keto.py`
- Any Keto-era scripts introduced by this plan

The exclusion list lives in a small file `chunk_7_9_exclusions.txt` next to the runner script, so both phases use the same filter.

### Files added by this chunk

- `plans/2026_04_14_keto_permissions/chunk_7_9_catalog.md` — the output catalog.
- `plans/2026_04_14_keto_permissions/chunk_7_9_exclusions.txt` — path-filter list.
- (The throwaway branch is not merged; the throwaway DB clone is discarded.)

### Files modified by this chunk

None landing in main. Branch and DB clone are scoped artifacts.

### Execution record (2026-04-24)

- **Phase 7.9a**: ✅ v3 catalog landed (commits `f3ba1fe` + `a85b26b` + `7e0c88f`). ~47 propagative symbols, ~600+ raw site:line references, recursive closure through Round 3.
- **Phase 7.9b**: ✅ ran 2026-04-24 on throwaway `lingvodoc_keto_7_9b` DB; zero new findings. DB dependency audit: only 1 FK on the 4 tables (intra-legacy `group_base_group_id_fkey`), zero views, zero triggers referencing them externally. Raw SQL grep: 0 hits. Validates v3 catalog at DB layer.
- **Phase 7.9c**: ✅ validation-mode merge — zero new findings, annotated in `chunk_7_9/catalog.md` "Phase 7.9b results" section.

### Acceptance

- ✅ v3 catalog exists and is non-empty.
- ✅ Sites grouped by category.
- ✅ Category counts within expected rough scale — grants ~45 constructors + 32 appends + 10 removes; enumeration reads 83 `group.users` + 17 `group.organizations` + etc.; admin mutations 8 (4 `CreateBasegroup` + 4 `AddUserToBasegroup`).
- ✅ Spot-check includes `gql_dictionary.py:725 resolve_roles` + `views/v2/merge.py:172/185/335/348` role-copy sites.
- ✅ 7.9b reports DB-side dependents cleanly.
- ✅ 7.9 catalog referenced from Chunk 8 and Chunk 9.3 as the work-list.

Full verification record: [acceptance.md §"Chunk 7.9 — Static site enumeration"](acceptance.md).

---

## Chunk 8: Grant-write refactor + dead code removal ✅

**Pure SQL-path refactor.** No Keto involvement — Chunk 9 adds that on top as a separate, reviewable change. Goal: consolidate ~50 scattered grant-write sites into a small family of designated helpers so Chunk 9 has one place to add Keto writes.

Fresh inventory (against current `heavy_refactor` / `keto` branches, April 2026 — existing numbers in [rationale.md](rationale.md) "Runtime grant-write inventory" are close but ~1–2 different per category due to branch drift):

| Pattern | Prod sites | Files |
|---|---|---|
| `add_user_to_group(user, group)` helper call | **21** | `gql_{user,basegroup,organization,translationatom,translationgist,dictionary}.py`, `views/v2/{organization,user_and_login,dictionary,translations,language}.py`, `utils/creation.py` |
| Direct `.users.append(user)` / `.groups.append(group)` (bypasses helper) | **~22** | `utils/creation.py`, `views/v2/{dictionary,views,userrequests,merge}.py`, `schema/gql_userrequest.py` |
| Raw SQL `user_to_group_association.insert().values(...)` | **1** | `views/v2/sync.py:276` |
| `.users.remove(user)` revocations | **10** | `schema/gql_organization.py`, `views/v2/{organization,merge,dictionary}.py`, `utils/creation.py` |
| Organization membership writes — `organization.users.append(user)` | **5** | `schema/{gql_userrequest,gql_organization}.py`, `views/v2/organization.py`, `views/v2/userrequests.py` |

**Scope informed by Chunk 7.9 catalog**: the site inventory above reflects the pre-catalog state; final site list is the intersection of this inventory with Chunk 7.9's `chunk_7_9_catalog.md` grant-write category. Additional sites surfaced by 7.9 are added; sites in this inventory but not in 7.9's catalog are investigated (either the catalog missed something — file an amendment — or the inventory is stale).

**Script-dir note**: `scripts/convert_five_tiers.py`, `scripts/migrate/__init__.py`, `scripts/initializedb.py`, `scripts/dictionary_dialeqt_converter.py` all DO grant-writes via direct ORM, but are NOT in this chunk's helper-refactor scope (one-shot / bootstrap code, not runtime grant paths). Their Keto-awareness is handled separately:
- `migrate/` + `restore_entities_fields/` + `migrate_to_keto.py`: excluded globally per "Script scope" in plan preamble.
- `initializedb.py`: Chunk 12 per option (d) — see [rationale.md §"initializedb.py disposition"](rationale.md).
- `convert_five_tiers.py`, `dictionary_dialeqt_converter.py`: keep in scope; add Keto-aware grant paths alongside the existing SQL writes (mirrors the Chunk 9 pattern at the call-site level, without using the Chunk 8 helpers).

### Helper API

All helpers live in a new module `lingvodoc/permissions.py` (sibling of `acl.py`). Importing from `lingvodoc.permissions` replaces direct ORM manipulation at the call sites. All are sync and pure-SQL in Chunk 8; Chunk 9 adds Keto tuple writes inside each.

```python
def grant_user_permission(user, basegroup, subject_id=None, subject_override=False):
    """
    Grant `user` the permission identified by `basegroup` on the resource
    identified by `subject_id` (or wildcard if `subject_override=True`).
    Creates the Group row if it doesn't exist; idempotent on the
    user_to_group_association side (no duplicate row if user already in group).
    """

def grant_user_permissions_bulk(entries):
    """
    Bulk version for the one Chunk-6-surveyed caller in views/v2/sync.py.
    `entries` is an iterable of (user_id, group_id) pairs matching the current
    raw-SQL insert's shape. Preserves bulk efficiency (single multi-row insert).
    """

def revoke_user_permission(user, basegroup, subject_id=None, subject_override=False):
    """
    Inverse of grant_user_permission. No-op if the grant doesn't exist
    (idempotent).
    """

def add_user_to_organization(user, organization):
    """
    organization.users.append(user), with the existing dedup check
    (if user not in organization.users).
    """

def remove_user_from_organization(user, organization):
    """
    organization.users.remove(user). No-op if user wasn't a member.
    """
```

**Retained compatibility**: the existing `add_user_to_group(user, group)` (in `utils/creation.py`) stays as a thin wrapper calling `grant_user_permission` — lets the 21 existing callers keep working without all being touched in one PR, and keeps the incremental migration small per-file.

### Dead code removal + one thin-wrapper conversion

Deleted in the same PR:

- `schema/gql_basegroup.py:80 CreateBasegroup` — admin-only GraphQL mutation, zero callers. **No Keto analog** — basegroups are defined in `namespaces.ts` (loaded at Keto daemon startup), there's no runtime "create a basegroup" path.
- `schema/query.py:143, 9281` — the 2 lines that import + register `CreateBasegroup` as a Mutation field.
- `views/v2/views.py:280 add_role()` — unused helper that creates a new `BaseGroup` at runtime. Same "no Keto analog" issue as `CreateBasegroup` + confirmed zero callers via grep.

Converted to thin wrapper (retained):

- `schema/gql_basegroup.py:133 AddUserToBasegroup` — admin-only GraphQL mutation. Unlike `CreateBasegroup`, this operates on an existing basegroup (namespace-defined), so it maps cleanly to `grant_user_permission_wildcard(user_id, bg.subject, bg.action)`. Dropping the Group lookup/create (Keto has no Group object) reduces the mutation body to ~5 lines: auth check, basegroup lookup by name, single helper call. Rationale: asymmetric future-proofing — wrapper maintenance is near-zero, rebuild cost if an external admin caller surfaces later is non-trivial. See [rationale.md §Chunk 8 "Reconsidered: AddUserToBasegroup kept as wrapper"](rationale.md).

### Files added

- `lingvodoc/permissions.py` — the 5 helpers above.

### Files modified

In the **lingvodoc backend repo**:

- `lingvodoc/utils/creation.py` — `add_user_to_group` becomes a thin wrapper around `grant_user_permission`; ~2 direct `.users.append` sites in the same module converted.
- `lingvodoc/views/v2/sync.py` — single raw SQL caller → `grant_user_permissions_bulk`.
- `lingvodoc/views/v2/organization.py` — org append/remove + group grants via new helpers.
- `lingvodoc/views/v2/dictionary.py` — direct appends/removes converted.
- `lingvodoc/views/v2/merge.py` — 4 append + 4 remove sites converted.
- `lingvodoc/views/v2/userrequests.py` — 5 append sites + admin.groups.append bidirectional pairs converted.
- `lingvodoc/views/v2/views.py` — winner.users.append sites (4) + delete `add_role()`.
- `lingvodoc/schema/gql_userrequest.py` — 2 append sites.
- `lingvodoc/schema/gql_organization.py` — 1 org append + 2 removes.
- `lingvodoc/schema/gql_basegroup.py` — delete `CreateBasegroup`; convert `AddUserToBasegroup` to a thin wrapper around `grant_user_permission_wildcard`.
- `lingvodoc/schema/query.py` — remove the 2 `CreateBasegroup` references (import at line 143, Mutation-field registration at line 9281). `AddUserToBasegroup` references (lines 141, 9282) stay.

Total: 11 files modified, 1 added.

### What this chunk does NOT do

- No Keto tuple writes (Chunk 9).
- No call-site changes to `check_direct()` (Chunk 10).
- No shadow mode (Chunk 11).
- No semantic changes. Every pre- and post-refactor grant operation must produce identical DB state on identical input.

### Acceptance

- **Import + call works**: `from lingvodoc.permissions import grant_user_permission; ...` imports cleanly; calling each helper against a sample user + group produces the expected `user_to_group_association` row.
- **Grep confirms convergence**: `grep -rn "\.users\.append(" lingvodoc/lingvodoc/ --include="*.py"` and `grep -rn "user_to_group_association\.insert" lingvodoc/lingvodoc/ --include="*.py"` find only script-dir (one-shot) occurrences after the refactor — no production runtime code does raw ORM/SQL grants.
- **Dead code gone**: `grep -rn "CreateBasegroup\|^def add_role" lingvodoc/lingvodoc/ --include="*.py"` returns empty. `AddUserToBasegroup` legitimately grep-hits as the retained thin wrapper — verify its body consists solely of auth check + basegroup lookup + single `grant_user_permission_wildcard` call (no direct ORM writes, no Group lookup/create).
- **Behavioral acceptance (deferred to Chunk 11 shadow mode)**: any semantic drift between the old and new grant paths surfaces when `check_direct()` and `check_keto()` disagree under real traffic. This is explicitly why Chunk 8 is SQL-only — drift is diagnosable against a single source of truth (the SQL DB) before Keto is introduced into the write path.
- **Sanity smoke**: exercise a few flows manually via pserve + REST: create a dictionary (grants perspective creators permissions to author), approve a user-request (grants the requested permission). Verify resulting `user_to_group_association` rows match what the old path would have produced.

### Execution order

1. Write `permissions.py` with the 5 helpers (+ docstrings, no Keto).
2. Wire `add_user_to_group` as a wrapper. Verify existing call sites still work (smoke: `python -c "from lingvodoc.utils.creation import add_user_to_group; ..."` against a known user/group).
3. Convert direct `.users.append` sites file-by-file, one commit per file where practical (keeps PR reviewable). Run the sanity smoke (step above) after each batch.
4. Convert the raw SQL `sync.py` site.
5. Convert org-membership writes.
6. Convert revocation sites.
7. Delete dead code (`CreateBasegroup`, `add_role()` + `CreateBasegroup`'s import + Mutation-field registration in `query.py`).
8. Convert `AddUserToBasegroup` to thin wrapper (drop Group lookup/create; single helper call). `schema/query.py` references stay.
9. Final grep-based acceptance check.

---

## Chunk 9: Keto write-through on grant helpers

Mechanical follow-on to Chunk 8. Add eager synchronous Keto tuple writes inside each of the 5 grant helpers introduced by Chunk 8. No call-site changes — only the helpers' bodies gain Keto mirroring.

### Per-helper additions

Each helper does its SQL work first, then immediately calls `keto_client.write_tuples(...)` (or `delete_tuple(...)` for revocations) before returning. Object encoding via `keto_client.encode_object()` (already exists, see Chunk 7).

```python
# permissions.py — shape after Chunk 8 + Chunk 9 additions

from lingvodoc import keto_client
from lingvodoc.keto_client import encode_object, ALL

def grant_user_permission(user, basegroup, subject_id=None, subject_override=False):
    # --- SQL (Chunk 8 body, unchanged) ---
    # ...creates Group row if needed; inserts user_to_group_association row...

    # --- Keto mirror (Chunk 9 addition) ---
    obj = ALL if subject_override else encode_object(subject_id)
    keto_client.write_tuples([
        (basegroup.subject, obj, basegroup.action, user.id)
    ])


def grant_user_permissions_bulk(entries):
    # --- SQL (Chunk 8 body) ---
    # ...single multi-row insert into user_to_group_association...

    # --- Keto mirror (Chunk 9 addition) ---
    # Translate (user_id, group_id) pairs into Keto tuple shapes. Need
    # to look up the basegroup + subject_id for each group_id. Pre-fetch
    # groups in bulk to avoid N+1.
    keto_client.write_tuples(keto_tuples_for(entries))


def revoke_user_permission(user, basegroup, subject_id=None, subject_override=False):
    # --- SQL ---
    # ...removes user_to_group_association row...

    # --- Keto mirror ---
    obj = ALL if subject_override else encode_object(subject_id)
    keto_client.delete_tuple(basegroup.subject, obj, basegroup.action, user.id)


def add_user_to_organization(user, organization):
    # --- SQL ---
    # ...organization.users.append(user)...

    # --- Keto mirror ---
    keto_client.write_tuples([
        ('organization', str(organization.id), 'members', user.id)
    ])


def remove_user_from_organization(user, organization):
    # --- SQL ---
    # ...organization.users.remove(user)...

    # --- Keto mirror ---
    keto_client.delete_tuple('organization', str(organization.id), 'members', user.id)
```

### Error handling

SQL is the source of truth during the dual-write period (up through Chunk 10 cutover). If Keto writes raise:

- **Log, don't raise.** Keto unavailability mustn't break permission grants in the app.
- **Shadow mode (Chunk 11) catches the drift** — a missed Keto write produces a mismatch when the affected grant is later checked via `check_keto()` vs. `check_direct()`.
- **Reconciliation (Chunk 11) cleans up orphans** periodically.

Eager synchronous writes (not queued / async) because:
- Intra-request `check_keto()` calls after a grant in the same request must see the grant.
- Batched GraphQL mutations often do grant-then-check within one request — queueing would produce false-negative checks.
- PostgreSQL sequences don't rewind on rollback, so orphan-tuple risk (SQL succeeds, request-late exception rolls SQL back, Keto write already happened) is bounded and reconciliation-recoverable.

Full reasoning (alternatives: queued before-commit hook, transactional outbox, compensating delete) in [rationale.md](rationale.md) "Dual-write strategy".

### Files modified

- `lingvodoc/lingvodoc/permissions.py` — 5 helper bodies gain Keto calls (no new functions).
- `lingvodoc/lingvodoc/keto_client.py` — possibly: add a `keto_tuples_for(entries)` convenience builder for the bulk case. Defer to execution time whether it's worth a helper vs. inline list comprehension.

> **Forward-pointer**: `keto_client.py` later gains the read-side enumeration helpers (`list_permissions_on_object`, `list_permissions_of_user`, `copy_all_relations`) as part of Chunk 9.3 Step 2 (commit `0bd2fdc4`). Those are the read-path counterparts to Chunk 9's write-through helpers, and live in the same module by design.

### What this chunk does NOT do

- No changes to `check_direct()` call sites (Chunk 10).
- No shadow-mode comparison (Chunk 11).
- No reconciliation (Chunk 11).
- No removal of SQL writes — dual-write means SQL *and* Keto, not Keto-only.

### Acceptance

- `grep -n "keto_client" lingvodoc/lingvodoc/permissions.py` shows a `write_tuples` / `delete_tuple` call in each of the 5 helpers.
- Integration smoke: call `grant_user_permission` against a sample (user, basegroup, subject_id); verify a row exists in `user_to_group_association` AND a matching tuple appears in Keto (via `curl http://127.0.0.1:4466/relation-tuples?namespace=...&object=...&subject_id=User:X`).
- Same pattern for `revoke_user_permission` — both SQL row and Keto tuple gone after the call.
- Same pattern for `add_user_to_organization` / `remove_user_from_organization` via the `organization` namespace + `members` relation.
- Keto-unavailable smoke: stop Keto (`sudo service keto stop`), call `grant_user_permission` — SQL row still appears, warning logged, helper returns successfully. `service keto start` afterwards.

---

## Chunk 9.3: Enumeration-reads refactor + role catalog decision

**Status as of 2026-04-23 evening**:
- ✅ **D1 API survey**: complete — see `chunk_9_3_api_survey.md` + rationale.md "Approach A vs B" decision (Approach A — dual-format transitional release)
- ✅ **Step 3 dual-format scaffolding**: ROLE_CATALOG + ROLE_ID_TO_NAME + resolve_role_ids in `permissions.py`; `gql_dictionary.py` + `gql_dictionaryperspective.py` `resolve_roles` dual-emit (`roles_ids` + `roles_names`); 4 mutations dual-accept; frontend RolesModal dual-read with legacy-mutation fallback
- ✅ **Step 2 Keto-read helpers** (commit `0bd2fdc4` lingvodoc subrepo): `list_permissions_on_object`, `list_permissions_of_user`, `copy_all_relations` in `keto_client.py`
- ✅ **Step 4 site rewrites** (commit `1ffcd4ce` lingvodoc subrepo): 25 sites across 15 files migrated. Groups A (enumerations → `list_permissions_on_object`), B (user-perms → `list_permissions_of_user`), C (predicates → `acl.check_dispatch`), D (merge.py role-copy with bulk User-fetch + fix_groups D3 no-op), and scripts (convert_five_tiers + dialeqt_converter via new `grant_user_permission_dedup`). New helpers: `permissions.grant_user_permission_dedup` (Keto check-before-insert) + `acl.check_{dispatch,direct,keto,shadow}_for_user` (user-form overloads for callers without a Pyramid request). Untouched: `acl.py:189` legacy fallback inside check_direct (kept as the shadow-mode comparator). See acceptance.md "Chunk 9.3 — Step 4 (Phase 4a) execution" for full inventory + smoke results.
- ⏳ **Behavioral validation**: pending. AST-parse + module-import smoke ✓; the iterative test suite + Chunk 11 shadow window are the per-call behavioral bar.
- ⚠ **MUST land before Chunk 12** (alembic drop of legacy permission tables) — Step 4 satisfies this prereq structurally; final ✅ is gated on shadow-window validation. May still receive retroactive amendments if Chunk 9.5 surfaces missed sites (same amendment policy as Chunk 8).

**Goal:** rewrite all **permission enumeration read** sites (as opposed to check sites handled in Chunks 7+10 and grant-write sites in Chunks 8+9) to use Keto's `/relation-tuples` API instead of walking legacy ORM relationships (`group.users`, `user.groups`, `org.groups`, direct `dbGroup` / `dbBaseGroup` queries).

**Scope driven by 7.9 catalog ∪ 9.5 analyzer findings** (enumeration-reads category). 7.9-known major sites:

- `schema/gql_dictionary.py:725` `resolve_roles` (Dictionary GraphQL roles field) + `:98` sibling shape
- `schema/gql_dictionaryperspective.py:1628` `resolve_roles`
- `schema/gql_holders.py:1126/1129` `UserAndOrganizationsRoles.resolve_roles_*`
- `views/v2/dictionary.py:776/779` roles listing
- `schema/query.py:2238` `for group in user.groups` (all-permissions-of-user; the `TODO: LOOK AT ME this is really bad` site)
- `views/v2/merge.py:172, 185, 335, 348` role copy during merge
- `views/v2/userrequests.py:348, 523` + `schema/gql_userrequest.py:394, 513` grant/revoke flows
- `acl.py:130` `for group in org.groups` (inside legacy check logic; may be gone after Chunk 10, but catalog will tell)
- `views/v2/views.py:fix_groups` (D3 resolution: convert to Keto-equivalent no-op)

### Step 1: D1 API survey (role-ID shape decision)

Before writing code, enumerate every output shape and input shape that currently carries `basegroup_id` (integer) to frontend / REST consumers:

1. GraphQL types returning `basegroup_id` lists: `UserAndOrganizationsRoles.roles_users`/`roles_organizations`, any similar on perspective/language.
2. GraphQL mutations accepting `basegroup_id` inputs: grant-role, revoke-role, merge-role-copy.
3. REST endpoints: `views/v2/` role-listing, role-grant shapes.
4. Frontend usage pattern — inspect `lingvodoc-react` to determine if IDs are used as:
   - (i) opaque handles (display-lookup keys) → switch payloads to Keto relation names; NO bidirectional catalog needed.
   - (ii) display-lookup keys only → same as (i).
   - (iii) semantic checks (`if id == 5 then owner`) → bidirectional catalog REQUIRED for API compat.

**Output of survey**: a short section in `chunk_9_3_api_survey.md` recording which category each shape falls into, and the decision: **catalog needed (yes/no)**.

### Step 2: Keto-read helpers

Add to `lingvodoc/keto_client.py` or sibling module:

```python
def list_permissions_on_object(namespace, object_id) -> dict[int, list[str]]:
    """
    Return {user_id: [relations...]} for all tuples matching the object.
    Paginated transparently.
    """

def list_permissions_of_user(user_id) -> dict[str, dict[str, list[str]]]:
    """
    Return {namespace: {object_id: [relations...]}} for all tuples with subject_id=User:<user_id>.
    """

def copy_all_relations(src_namespace, src_object, dst_namespace, dst_object):
    """
    Merge-flow helper: list all tuples on src, create identical tuples on dst.
    Single round-trip via Keto's batch patch API.
    """
```

### Step 3: Role catalog (conditional on D1 outcome)

If D1 survey returns "catalog needed" (category iii found anywhere):

- Add `lingvodoc/permissions.py::ROLE_CATALOG` — bidirectional map. Populated by reading the existing `basegroup` table at module import (migration-era safety) or by hand-curated static constants (post-migration cleanliness). Decision: hand-curated static constants (constants don't decay with DB changes; basegroup is frozen anyway).
- Shape: `ROLE_CATALOG = {'owner': 5, 'can_edit': 7, ...}` and inverse `ROLE_ID_TO_NAME`.
- Used by enumeration output sites that must preserve basegroup_id API shape.

If D1 returns "not needed": skip this step, rewrite outputs to use Keto relation names directly. Document in the survey file.

### Step 4: Call-site rewrites (driven by 7.9 catalog)

Per catalog, convert each enumeration-read site:

- `resolve_roles` family → `list_permissions_on_object(namespace, object) → UserAndOrganizationsRoles(...)` with ROLE_CATALOG mapping if needed.
- `for group in user.groups` → `list_permissions_of_user(user.id)` → same shape.
- Merge role-copy → `copy_all_relations(src, dst)`.
- `fix_groups` endpoint (D3 resolution): convert body to `return {}` with a docstring + single log line "no-op: Keto does not accumulate duplicate group rows." Route and auth preserved.

### Files added

- `lingvodoc/lingvodoc/permissions.py` (extend with ROLE_CATALOG if D1 requires)
- `plans/2026_04_14_keto_permissions/chunk_9_3_api_survey.md` — D1 survey output
- Keto-read helpers in `keto_client.py` (or a new `lingvodoc/keto_reads.py` if volume warrants)

### Files modified

Per 7.9 catalog enumeration-reads category. Expected: ~8-12 files across `schema/gql_*.py` and `views/v2/*.py`.

### What this chunk does NOT do

- Does not change grant-write sites (Chunks 8 + 9 already cover).
- Does not delete the legacy relationship definitions on `User`/`Group` (Chunk 12). Old code that still reads via `group.users` will continue to work until the legacy model is removed.
- Does not flip the check sites (Chunk 10).

### Acceptance

- D1 survey file exists; per-shape category recorded; decision (catalog yes/no) logged.
- Every site in 7.9 catalog's enumeration-reads category: EITHER rewritten here OR explicitly marked deletion-candidate (with Chunk-12 linkage) OR marked stuck-with-reason-X (expected small number).
- Smoke: a GraphQL query that hits `Dictionary.roles` returns the same shape pre- and post-rewrite (pick a dictionary with known roles, compare output JSON).
- `fix_groups` endpoint returns `{}` on call; legacy dedup path is gone; log line fires.
- Grep confirms: no remaining `for user in group.users` or `for group in user.groups` in production (non-excluded) Python code.

---

## Chunk 9.5: Runtime legacy-table-access discovery

**Goal:** catch references that Chunk 7.9's static discovery + Chunks 8/9/9.3's rewrites together missed. Specifically: dynamic dispatch (`getattr`), reflection, late-bound queries (`DBSession.query(cls_var)`), raw `text()` SQL, test-coverage blind spots for code paths that are exercised but don't match static patterns.

**Timing**: runs AFTER Chunks 8 + 9 + 9.3 have landed in main. All known sites rewritten; this chunk catches what was missed.

**Method (revised 2026-04-23 — non-destructive logging)**: rather than crashing on access (the original "poisoning" framing), instrument every access to log it with a stack trace and proceed normally. Separates *discovery* (the actual goal) from *enforcement* (a separate decision, not entangled). Makes a single full test-suite run produce the complete access map instead of "until first crash" map.

See [rationale.md "Chunk 9.5 — non-destructive vs destructive poisoning decision"](rationale.md) for the cost/benefit comparison that drove this change.

### Mechanism

`lingvodoc/scripts/poison_log.py` — a debugging-only module that, when enabled via `[keto] log_legacy_table_access = true` ini setting, installs two complementary hooks at app startup:

1. **SQLAlchemy `Engine.before_cursor_execute` hook** — fires on EVERY SQL execution against the engine. Pattern-matches the statement string against `r'\b(basegroup|"group"|user_to_group_association|organization_to_group_association)\b'` (case-insensitive). On match: log `[keto-9.5] sql=<statement>; stack=<traceback>` at warning level.
   - Catches: ORM-generated SELECT/INSERT/UPDATE/DELETE, raw `text()`, `session.execute()`, alembic queries.
   - Coverage: every code path using `paster.bootstrap` (= pserve, migrate_to_keto, reconcile_keto, keto_verify procedures, alembic via env.py).

2. **Python class `__init__` monkey-patches** — wraps `BaseGroup.__init__`, `Group.__init__`, `user_to_group_association.__init__`, `organization_to_group_association.__init__`. On call: log `[keto-9.5] cls=BaseGroup args=...; stack=<traceback>`, then proceed to original constructor.
   - Catches: manual instantiation paths that may not yet have triggered SQL.
   - Doesn't catch SQLAlchemy hydration (uses `__new__`-based loaders) — but that's fine because the SQL hook caught the originating SELECT.
   - Combination of both hooks is robust: each covers what the other might miss.

Both hooks are non-destructive: log + proceed, never raise. Test suite runs the same as before; we just collect a side-channel record of every legacy-table touch.

### Runtime opt-out

`poison_log.py` exposes `disable()` / `enable()` for scripts that LEGITIMATELY read legacy tables as part of their job (and would otherwise drown the signal in expected-noise):

- `lingvodoc/scripts/migrate_to_keto.py` — reads legacy tables as the migration source. Wraps its main loop in `disable()` ... `enable()`.
- `lingvodoc/scripts/keto_verify/{exhaustive_grant_sweep,no_grant_matrix,object_list_parity,user_list_parity,property_fuzz}.py` — read legacy as the SQL-side of parity checks. Same wrapping.

Everything else stays logged. Notably:
- **`reconcile_keto.py`** is NOT opted out — it reads main DB rows by ID (dictionary, perspective, etc.), NOT legacy permission tables. It SHOULDN'T trigger the hook. If it does, that's signal worth inspecting.
- **alembic** — schema introspection touches `alembic_version` table only in steady state. SHOULDN'T trigger. If it does, signal.
- **All app code** — full coverage; the whole point of the chunk.

### Test mechanics

Because the instrumentation is non-destructive:

1. Enable flag in target stack's `development.ini`, restart pserve.
2. Run the FULL iterative test suite in one go (~90 min). Test failures unrelated to legacy-table access are existing test issues, irrelevant to 9.5.
3. Run keto_verify procedures (their wrapped sections won't pollute the log).
4. Capture the `[keto-9.5]` entries from `pyramid.log`.
5. Run analyzer to dedupe by caller frame and diff against the 7.9 catalog.

### Where to run (third "exp" stack — set up 2026-04-23)

To avoid blocking source edits on the main pserve for 90 min during the test run, 9.5 runs against a third isolated stack ("exp") set up specifically for Keto-aware experimentation. See [reference/parallel_stack_isolation.md](../../reference/parallel_stack_isolation.md) for the third-stack setup pattern (template-DB clone, separate venv + ports + redis db).

Exp stack composition:
- Backend worktree `/tmp/lingvodoc-exp` at current keto tip (Keto-aware: Chunks 8/9/9.3/10/11-wiring all included)
- Frontend worktree `/tmp/lingvodoc-react-exp` at current keto tip
- Venv `~/.local/lingvodoc-exp-venv`
- DB `lingvodoc_exp` cloned from `lingvodoc_template`
- Ports 6743 (backend) / 3400 (frontend)
- Redis db=2
- Storage `/tmp/lingvodoc-exp-storage/`
- **Keto: shared with main** — 9.5 is about Python-level reader discovery; Keto-state isolation isn't needed. Saves setting up keto_exp + a second Keto daemon. Future Chunk 11 shadow-window run could keep using shared Keto for the same reason, OR upgrade to keto_exp clone if shadow runs need that level of separation.

The exp stack stays as durable infrastructure post-9.5 — same stack hosts the eventual Chunk 11 shadow-window execution.

### Signal interpretation

Strict bar: **no false positives** in the final new-caller list.

Workflow per new caller:
1. Inspect the stack trace's deepest non-framework frame → file:line.
2. Cross-reference against 7.9 catalog. If it's already-known (and was supposedly migrated), the migration was incomplete — re-do under appropriate Chunk 8/9/9.3 scope.
3. If genuinely new (7.9-grep missed it), classify:
   - **Real reader** that depends on legacy-table data → migrate.
   - **Schema-introspection / dev-tooling** that just touches the table for metadata → add to runtime opt-out (with explicit comment explaining why it's safe).

Re-run after each batch of fixes; iterate until new-caller list is empty.

### Files added

- `lingvodoc/scripts/poison_log.py` — the two hooks + ini-flag wiring + `enable()`/`disable()` API.
- `lingvodoc/scripts/analyze_legacy_access_log.py` — dedupes log entries by caller frame, diffs against 7.9 catalog, produces new-caller list.

### Files modified (transient)

- `lingvodoc/__init__.py` — read `log_legacy_table_access` from `[keto]` section, conditionally import `poison_log` to install hooks.
- `lingvodoc/development.ini` — documented `log_legacy_table_access` flag (off by default).
- `lingvodoc/scripts/migrate_to_keto.py` + `lingvodoc/scripts/keto_verify/*.py` (5 files) — wrap legitimate legacy reads in `disable()` ... `enable()`.

`poison_log.py` stays in the codebase post-9.5 as a debugging tool (mirrors how `check_shadow` stays in `acl.py` after Chunk 11). Default-off via the ini flag. Re-enable any time for re-investigation.

### Acceptance

- Full iterative test-suite run against exp stack with `log_legacy_table_access=true`: completes (independent of pass/fail count — the test outcomes are unrelated to 9.5's signal).
- All keto_verify procedures + migrate_to_keto re-run with poison_log enabled: their opt-out wrappers verified (no log entries from inside their `disable()` blocks).
- Analyzer output: new-caller list (after dedup + 7.9 subtraction) is empty, OR every entry is investigated and either migrated or added to the opt-out list with documented justification.
- Append to `chunk_7_9/catalog.md` a "9.5 dynamic findings" section listing sites surfaced (if any), for audit trail.

---

## Chunk 9.7: Post-rollout `_for_user`-overload parity sweep

Runs AFTER Chunks 9.3 (reader migration) + 9.5 (runtime-access audit) and
BEFORE Chunk 10 (cutover). Validates that the user-form overloads added
in Phase 4a (`acl.check_{direct,keto,shadow}_for_user`) agree
on randomized inputs — a targeted complement to Chunk 7.5's pre-rollout
A/B/C/D/E/F/G/H sweeps, which ran before the `_for_user` overloads existed.

### Why a separate chunk (not part of 7.5 or 11)

- **Chunk 7.5 is explicitly pre-rollout**; the `_for_user` overloads post-date
  it. Retrofitting "Procedure I" under a chunk named "Pre-rollout parity
  sweeps" would misrepresent the temporal scope.
- **Chunk 11 is shadow-window + reconciliation**; its iterative shadow
  activity is a different workload (log-driven, slow, coverage-driven
  by test fixtures) than a targeted synthetic-inputs sweep (fast,
  even, small). Keeping them in separate chunks clarifies that they
  discharge different risks.
- Scoping-between-9.5-and-10 makes the sequencing explicit: all
  reader-migration + runtime-access work must be done (so we're not
  chasing phantom bugs during the sweep), and cutover must still be
  ahead (so any bug found has a natural pre-cutover fix window).

### What it does

- Uses `acl.check_shadow_for_user()` as the compare harness — it
  internally calls `check_direct_for_user()` + `check_keto_for_user()`
  and already has `[keto-shadow] mismatch` logging wired.
- Samples ~10k iterations over random (user, namespace/action,
  subject_id) tuples against a freshly template-reset `lingvodoc_exp`
  + `keto_exp` pair (template-paired-consistent by construction, so
  any observed mismatch is a code bug, not state drift).

### Input sampling

Each iteration:

1. Pick a random active `User` from `lingvodoc_exp`.
2. Pick a random `(namespace, action)` pair from the 34 valid
   combinations (keto_template relation breakdown / `chunk_7_9/catalog.md`).
3. Pick a `subject_id`:
   - 50% — real: sample from `Group.subject_{client_id,object_id}`
     for that (namespace, action) pair. Exercises the allow path.
   - 25% — bogus high-range id. Exercises the deny path.
   - 25% — wildcard (`None`). Exercises the wildcard-OR path on the
     overloads specifically.
4. Call `check_direct_for_user()` + `check_keto_for_user()` directly;
   count mismatches + exceptions.

### Files added by this chunk

- `lingvodoc/lingvodoc/scripts/keto_verify/check_for_user_parity.py` —
  the sweep script. Follows the shape of existing
  `lingvodoc/scripts/keto_verify/*.py` procedures (bootstrap Pyramid
  via `paster`, DBSession + `acl` + `keto_client`, CLI flags for
  `--samples` and `--seed`, `[keto-verify-I]` log label).

### Acceptance

- Sweep runs against post-template-reset exp stack with
  `log_legacy_table_access = true` kept off for speed (the sweep
  itself is short, and the check_direct_for_user path is understood).
  Report: `ran=N mismatched=0 raised=0` (N≥10,000).
- If mismatches surface: log the (user, namespace, action,
  subject_id, direct, keto) tuple for each; diagnose whether the
  divergence is in `check_direct_for_user`, `check_keto_for_user`,
  or an asymmetry in how compound vs single-int subject_ids are
  handled. Fix; re-run until clean.
- On clean result: Chunk 9.7 ✅; Chunk 11 unblocked for shadow-window
  iterative execution.

### What this chunk does NOT do

- Does not re-run the iterative; that's Chunk 11's job.
- Does not touch `check_direct` or `check_keto` (the request-form
  originals); the overloads share their semantic bodies, so a bug
  in the body would surface in Chunk 7.5 already.
- Does not attempt to comprehensively cover all namespaces with real
  subject_id samples — namespaces that are wildcard-only at the dataset
  level (e.g., `dictionary#create` if no scoped grants exist) use
  `subject_id=None` even in the "real" case bucket. Acceptable because
  the wildcard path is still a valid path through the overload code.

---

## Chunk 10: Cutover

Small atomic change — the prep was the hard part. Once Chunks 6, 7, 8, 9 are all in place and Keto is populated via `migrate_to_keto.py --reset` (run against the target DB), flip the 3 `check_direct()` call sites to `check_keto()`.

### Prerequisites (verified before cutover)

- Chunk 6 executed against target DB: `migrate_to_keto.py --reset` completed; per-namespace tuple counts verified; migration success recorded in `acceptance.md`.
- Chunk 9 deployed: all grant paths dual-write to SQL + Keto. Any grants made between migration and cutover are reflected in Keto.
- Chunks 11 + 11.5 + 11.5.1 + 11.7 + 11.9 ✅: shadow mode has run cleanly across four full iteratives (273-274/397 passed each, exact stable baseline match within selenium flake; zero `[keto-shadow]` / `[keto-list-shadow]` / `[keto-acl-shadow]` / `[keto-write]` / `[Chunk 11.7]` fallback signals). All A1 sites refactored into dispatch shape (cutover-correctness assured for both GraphQL and REST permission paths).
- **Cutover rehearsal iterative ✅** under `KETO_ENABLED=true` per [`cutover_rehearsal_protocol.md`](cutover_rehearsal_protocol.md) — single-pass operational gate covering both 11.7's dispatch refactor and 11.9's REST traversal-ACL refactor. Pass count within selenium flake of shadow run; post-iter G/H/E/I/D sweep clean (with G's 3 SQL-side failures expected by design under `KETO_ENABLED=true`, see protocol doc).

### Changes

> **Execution note (post-Chunk-9/11 wiring landed)**: the dispatcher (`acl.check_dispatch`) and `KETO_ENABLED` ini flag landed in commits `c03dca76` + `d9bc9345`. The 3 call sites already route through `check_dispatch`, NOT `check_direct` directly. Cutover is now a flag flip — `[keto] enabled = true` in the deployed ini + restart pserve. No source changes required at execution time. The "3-line rename" framing below describes the original pre-dispatcher design; the rollback section's dispatcher description is the actually-landed shape.

Three lines flip from `check_direct` to `check_keto` (no other code changes):

- `lingvodoc/lingvodoc/schema/query.py:9369` — inside `Context.acl_check_if()` cache wrapper (covers all 46 indirect GraphQL callers).
- `lingvodoc/lingvodoc/views/v2/merge.py:499` — `create` permission check on `lexical_entries_and_entities`.
- `lingvodoc/lingvodoc/views/v2/merge.py:502` — `delete` permission check on `lexical_entries_and_entities`.

The signature of `check_keto` is identical to `check_direct` (Chunk 7 acceptance bullet 1 verified this), so the flip is a pure rename at each site.

### Files modified

In the **lingvodoc backend repo**:
- `lingvodoc/lingvodoc/schema/query.py` — 1 line.
- `lingvodoc/lingvodoc/views/v2/merge.py` — 2 lines (same import at the top, or swap two callsites if imported locally).
- Possibly `lingvodoc/lingvodoc/views/v2/merge.py` imports — changes `acl_check_direct` → `check_keto` alias.

### What this chunk does NOT do

- Delete `check_direct()`. Keep it available for emergency revert + for Chunk 11's shadow-mode comparator. Deletion happens in a later cleanup chunk (post-cutover stability period).
- Remove SQL-side grant writes from the helpers. Keto becomes authoritative for checks but SQL continues to be written (dual-write) during the bake-in period; separate decision when to stop writing SQL permission data (out of this chunk's scope).

### Acceptance

The original 3-line grep-rename checks below describe the pre-dispatcher Chunk 10 design and no longer apply (the dispatcher landed in `c03dca76` + `d9bc9345`; cutover is now a flag flip, not a code edit). Current operational acceptance for Chunk 10:

- **Pre-flip**: cutover rehearsal iterative ✅ (see Prerequisites above) — production cutover semantic empirically verified on the exp stack under `KETO_ENABLED=true` against fresh paired-template-reset DBs.
- **At-flip**: `[keto] enabled = true` set in production ini; pserve restarted; `/health/ready` returns OK; smoke a representative GraphQL query (a known-permission read returns data, not 403) + a representative REST endpoint (anon GET on a Published-perspective dictionary route returns 200, anon GET on a WiP-perspective dictionary route returns 403).
- **Post-flip monitoring**: pserve log monitored for the patterns specified in `cutover_rehearsal_protocol.md` "Monitor" section: zero `[keto-write] failed` / `ImportError` / `UndefinedTable` / `NameError` over the bake-in window. Note: shadow-mode `[keto-*shadow]` patterns won't fire under `KETO_ENABLED=true`; those signal categories belong to pre-cutover phases.

The legacy grep-style checks (preserved for archaeology, no longer the operational bar):

- `grep -n "check_direct" lingvodoc/lingvodoc/schema/query.py` → no match (was 1 line, now 0).
- `grep -n "acl_check_direct\|check_direct" lingvodoc/lingvodoc/views/v2/merge.py` → no match at the 499/502 call sites.
- `grep -n "check_keto" lingvodoc/lingvodoc/schema/query.py lingvodoc/lingvodoc/views/v2/merge.py` → 3 hits, matching the 3 sites above.

These no longer hold because the 3 sites now route via `check_dispatch` (the dispatcher), not via either `check_direct` or `check_keto` directly.

### Rollback

**Architecture: config-flag-driven, not code-driven.** Per [rationale.md §"Why config-flag rollback"](rationale.md), the 3 call sites do NOT directly call `check_keto()`. They call a thin dispatcher:

```python
# in lingvodoc/lingvodoc/acl.py (added in this chunk)
def check(*args, **kwargs):
    if settings.get('keto.enabled', False):
        return check_keto(*args, **kwargs)
    return check_direct(*args, **kwargs)
```

The 3 call sites flip from `check_direct` to `check` (the dispatcher). The `[keto] enabled = true|false` setting in `development.ini` (or production equivalent) controls runtime behaviour.

**Rollback procedure** if shadow mode or smoke surfaces problems post-cutover:

1. Set `[keto] enabled = false` in the deployed ini.
2. Restart pserve (or whatever production server uses) — sub-minute on most setups.
3. Behaviour reverts to `check_direct` immediately on next request. No code revert, no redeploy cycle.
4. Investigate via shadow-mode logs (if Chunk 11 active) or per-request post-mortem. Fix. Flip flag back to `true`.

The 3-line dispatcher pattern survives the cleanup chunk that eventually deletes `check_direct()` — at that point the dispatcher becomes a thin pass-through that can be inlined OR kept for future similar feature flags. Decision deferred to that cleanup time.

**Compared to commit-revert + redeploy:**

| Step | Code-revert + redeploy | Config-flag flip |
|---|---|---|
| Time to mitigation | minutes (build + deploy cycle) | sub-minute (ini edit + restart) |
| Risk during rollback | non-zero (deploy cycle issues) | very low (text edit + signal) |
| Forward fix path | redeploy fix | re-flip flag after fix lands |

The architectural delta is a couple dozen lines plus one ini setting; well worth the rollback-time saving when production shadow isn't available.

---

## Locked-in decisions for remaining chunks

Agreed but not yet expanded into their own chunks:

### Permission-check special cases

Anonymous view of Published/Limited-access perspectives, `approve_entities` perspective-state bypass, and deactivated-user deny gate all live as pre-checks in `check_keto()` body. No syncing runtime state to Keto.

### Dual-write strategy: eager synchronous Keto writes

Grant helpers do their SQL work, then immediately call `keto_client.write_tuples(...)` synchronously before returning. Keto state is current intra-transaction (so subsequent `check_keto()` calls in the same request see grants made earlier in the request). On rollback, orphan Keto tuples remain — harmless because PostgreSQL sequences don't rewind (consumed IDs are permanently retired) and reconciliation (Chunk 11) cleans up periodically.

Considered alternatives (queued before-commit hook, queued + Context cache, compensating delete, transactional outbox) and revisit triggers documented in [rationale.md](rationale.md) "Dual-write strategy".

### Backup strategy: separate Keto dump + reconciliation on restore (Option B)

Keto's database dumped via `pg_dump` immediately after the main DB dump in cron. Restore: restore both, then reconciliation script (Chunk 11) drops orphan tuples whose object/subject IDs don't exist in main DB. Asymmetries (extra grants, missing revocations, rare deleted-between-dumps cases) accepted; recovery for the rare cases is operator-driven.

Option A (rebuild Keto from main DB) was architecturally cleaner but ruled out by the hard divorce-from-SQL requirement below. Option C (cluster-level pg_basebackup + WAL archiving / PITR) reserved for future serious-DR work — would obsolete this design but absorbs Keto without special handling. Full analysis in [rationale.md](rationale.md) "Backup strategy".

### Hard requirement: no SQL-permission read fallback after cutover

Permissions live in Keto. SQL `user_to_group_association` and friends are not consulted for permission decisions or recovery scenarios — even though they continue to be written for backwards compat with `check()` / `groupfinder()`. The point of the migration is to genuinely move permission state out of the main DB; a SQL fallback would defeat that. The rare missing-tuple-after-restore case is handled via operator recovery paths (other user with same access re-grants via normal mutations; admin via Keto API/CLI/direct SQL on Keto's tables).

---

## Chunk 11: Shadow mode + reconciliation script

Two related responsibilities bundled because they share the same Keto-tuple-iteration plumbing and the same operational concern (Keto-vs-DB drift detection).

### Scope of shadow mode

This Keto plan is **preparation**; actual production rollout is a separate future deployment plan. Production shadow mode is **NOT GUARANTEED** — it depends on operational decisions made at deployment time, which may follow the project's established practice of cold-cutover (no shadow window in prod) or may grant a shadow exception given the blast-radius of permission systems.

This chunk's scope:

- **In:** the shadow-mode wrapper, ini setting, and reconciliation script. Built as infrastructure usable in BOTH pre-production AND production.
- **In:** **pre-production** shadow mode validation — running `check_shadow()` during the test suite + Chunk 7.5 procedures, on a production-data snapshot.
- **NOT in this plan:** the deployment plan's decision on whether to enable shadow on production. **STRONGLY RECOMMENDED in rationale.md** as the ultimate assurance for this class of change; the deployment plan SHOULD reconsider the cold-cutover default for permission systems specifically. But that's a deployment-plan decision, not a Keto-plan decision.

### What Chunk 11 execution looks like in our dev-only environment

This has come up more than once and is worth pinning down: we don't have production traffic to shadow against. In this setup, Chunk 11 shadow mode = a full test-suite run against a Keto-aware backend with `shadow_mode = true` enabled. That single run produces BOTH signals at once:

- **Per-call semantic signal**: the `[keto-shadow] mismatch: ...` log entries captured during the run. Zero entries across the full suite means `check_keto` and `check_direct` agreed on every exercised code path.
- **Aggregate behavioral signal**: test pass/fail counts vs the pre-Keto baseline captured by the iterative plan (`plans/2026_04_22_test_suite_iterative/baselines/`). Because `check_shadow` returns `check_direct()`'s answer during the shadow window, any pass-count delta is attributable to things other than permission logic (code churn, UI drift, etc.) — but a regression correlated with a shadow mismatch indicates a real `check_keto` bug.

Implication: we do NOT need a separate "post-Keto test-pass baseline" captured elsewhere. The Chunk 11 run IS that baseline. And the single run produces both signals — no need for two separate runs.

Where to run it: the main dev stack (with Keto) is the right target, once template-DB isolation for the stable stack is in place so that Chunk 11's permission-mutation load doesn't cross-contaminate any concurrent iterative work.

### Shadow mode — what + why

Run `check_direct()` and `check_keto()` in parallel on every permission check; log mismatches without affecting behaviour (the production answer remains `check_keto()`'s post-cutover, but `check_direct()` runs alongside as a verifier). Catches:

- **Chunk 8 refactor bugs** — a grant-helper that miswrites the SQL side relative to the prior direct ORM pattern.
- **Chunk 9 write-through bugs** — a Keto write that's missing or has wrong tuple shape.
- **Chunk 6 migration omissions** — basegroup/group rows that didn't get tuple-mirrored.
- **Chunk 7 `check_keto()` implementation errors** — wildcard OR-pattern wrong, namespace encoding wrong, etc.

### Where shadow hooks in

Sequencing: shadow mode runs DURING the period between Chunk 9 (Keto write-through live) and Chunk 10 (cutover flips reads to Keto). At that point Keto is being written to but not read from. Shadow mode adds a low-cost read for verification.

Mechanism: a wrapper `check_shadow(*args, **kwargs)` that:

1. Calls `check_direct(*args, **kwargs)` → SQL answer.
2. Calls `check_keto(*args, **kwargs)` → Keto answer.
3. Compares; on mismatch, logs `[keto-shadow] mismatch: subject=X action=Y subject_id=Z user=U direct=true keto=false` (or vice versa) plus enough context to reproduce.
4. Returns `check_direct()`'s answer (production answer is unchanged during this window).

Toggle: a `[keto] shadow_mode = true|false` ini setting. Default `false` outside the Chunk 9–10 window. Settable per-deploy without code change.

The 3 `check_direct()` call sites switch to `check_shadow()` for the shadow window, then to `check_keto()` at Chunk 10 cutover. The wrapper itself (a few dozen lines in `lingvodoc/acl.py`) stays in the codebase as a debugging tool — flip the ini setting at any future point to re-enable shadow comparison.

### Reconciliation — what + why

Keto tuples can drift from the main DB through several mechanisms:

- **DB row deletion** (e.g., a perspective is hard-deleted) without a corresponding Keto tuple delete (Chunk 9 covers grants/revocations but not object lifecycle deletes).
- **Backup/restore asymmetries** (covered in Chunk 12 — restoring main DB at T1 + Keto at T2 leaves Keto tuples for objects deleted between T1 and T2).
- **Failed Keto writes** during Chunk 9's eager-synchronous flow (transaction rollback leaves SQL clean but may leave Keto tuples for the unrolled state — the rationale's "orphan accumulation" case).

Reconciliation script `lingvodoc/scripts/reconcile_keto.py` walks Keto tuples per-namespace, identifies orphans (tuples whose subject_id refers to a non-existent main-DB row), and **drops only**. Does NOT insert missing tuples — this is the hard-divorce requirement: SQL is no longer the source-of-truth for permissions post-cutover, so we don't trust it to materialise Keto state.

### Reconciliation algorithm

For each namespace in [`namespaces.ts`]:

1. Iterate all tuples via `RelationshipApi.get_relationships(namespace=ns)` (REST-paginated, batches of 1000).
2. For each tuple:
   - Skip if `object == "__all__"` (wildcard tuples have no concrete subject_id; they map 1:1 to existing basegroups, which are static).
   - Parse object as `(client_id, object_id)` tuple from the encoded form (`"123_4"` → `(123, 4)`; see Chunk 1 encoding).
   - Query main DB: does the corresponding row exist? (Per-namespace SQL: `SELECT 1 FROM <table> WHERE client_id = ? AND object_id = ? LIMIT 1`. The namespace-to-table mapping is hardcoded in the script — short list, ~15 entries.)
   - If row missing → delete the tuple via `RelationshipApi.delete_relationships(namespace=ns, object=obj)`.
3. Per-namespace summary: walked, kept, dropped counts.

### Operational use of reconciliation

- **Periodic hygiene cron** — daily, after the backup. Logs per-namespace drop counts; alert if drops > N% (suggests something upstream is leaking).
- **As a step in Chunk 12's restore procedure** — after restoring main DB and Keto from backups, run reconcile to drop orphans introduced by the snapshot offset.
- **As a debugging aid** — invoke ad-hoc when permission anomalies are reported, to see if Keto has stale state.

### Files added by this chunk

- `lingvodoc/lingvodoc/scripts/reconcile_keto.py` — the reconciliation script.

### Files modified by this chunk

> **Execution note (wiring landed)**: `check_shadow` + the 3-way `check_dispatch` shipped in commits `c03dca76` (shadow wrapper + 3 call sites routed via dispatcher) and `d9bc9345` (KETO_ENABLED added; dispatcher precedence: KETO_ENABLED → check_keto, SHADOW_MODE → check_shadow, default → check_direct). Shadow-window execution is now: flip `[keto] shadow_mode = true` + restart pserve + run iterative + capture mismatch log. No source changes at execution time. The list below describes the originally-planned shape; treat it as design intent rather than residual work.

- `lingvodoc/lingvodoc/acl.py` — add `check_shadow()` wrapper next to `check_direct` and `check_keto`.
- `lingvodoc/lingvodoc/keto_client.py` — add `iter_relationships(namespace, page_size=1000)` paginator if not already present (the existing `_rel_api_read` may already cover this; verify at execution time).
- `lingvodoc/development.ini` — add `[keto] shadow_mode = true` for the shadow window.
- The 3 `check_direct()` call sites — temporarily call `check_shadow()` instead. Reverted to `check_keto()` at Chunk 10 cutover. (Acceptable to do all of this in a single commit and ship as a feature-flagged behaviour change; ini setting controls runtime activation.)

### Acceptance

- **Shadow mode passive correctness**: with shadow_mode on and Chunks 6/7/8/9 live, exercising a representative sample of permission flows (login, dictionary view, grant, revoke, org join) produces ZERO unexplained `[keto-shadow] mismatch` log lines. Any mismatches are root-caused before Chunk 10 cutover.
- **Reconciliation correctness on synthetic case**: insert a Keto tuple for a non-existent object_id (e.g., via `keto relation-tuple create`), run reconcile, observe the tuple gets dropped and counted in the dropped-per-namespace summary. Insert a tuple for an existing object_id, observe it's preserved.
- **Reconciliation idempotency**: running reconcile twice in a row → second run reports 0 dropped per namespace.
- **Reconciliation skips wildcards**: tuples with `object == "__all__"` are never iterated by the orphan-check (they have no subject_id to verify against). Inspect the script's per-tuple loop logs to confirm.
- **Performance bar**: full reconcile pass over the production tuple set (~440k user grants per the rationale's count snapshot) completes in <30 min wall. If it doesn't, the page size or namespace-batching needs tuning before cron deployment.

### What this chunk does NOT do

- Does not flip the production permission check to `check_keto()` (that's Chunk 10).
- Does not remove `check_direct()` (kept as the comparator + emergency revert path).
- Does not handle missing-tuple cases by *creating* tuples (hard-divorce requirement).
- Does not address mid-restore staleness for very-recently-modified objects (Chunk 12 documents accepted asymmetries).

---

## Chunk 11.5: Write-side + enumeration-read dispatch symmetry

Scoped and designed 2026-04-23, after Chunk 11 shadow-window attempt #2
surfaced a Chunk 8 miss in `utils/creation.py` and prompted a review of
the write-side architecture vs. the read-side architecture. Goal: extend
the clean `dispatch / direct / keto / shadow` pattern that reads have
(`acl.check_dispatch`, etc.) to writes and to enumeration reads. Result:
Chunk 10 cutover becomes a genuine flag flip for *both* directions, and
Chunk 12 alembic drop becomes a surgical library-internal change rather
than a codebase-wide refactor under pressure.

See [rationale.md "Chunk 11.5 — read/write architectural symmetry"](rationale.md#chunk-115--readwrite-architectural-symmetry)
for the full decision + alternatives considered.

### Scope

Three concrete additions / refactors:

#### 1. Write-side dispatch in `permissions.py`

For each write "kind", introduce four variants mirroring the read-side shape:

| Kind | Dispatcher | Backends |
|---|---|---|
| Single grant | `grant_dispatch(user, basegroup, subject_id, subject_override)` | `grant_direct`, `grant_keto`, `grant_shadow` |
| Single grant, dedup | `grant_dedup_dispatch(...)` | Same three + a Keto check-before-insert on the keto leg |
| Bulk grant | `grant_bulk_dispatch(entries)` | `grant_bulk_direct`, `grant_bulk_keto`, `grant_bulk_shadow` |
| Single revoke | `revoke_dispatch(user, basegroup, subject_id, subject_override)` | `revoke_direct`, `revoke_keto`, `revoke_shadow` |
| Org membership grant | `add_user_to_organization_dispatch(user, organization)` | direct / keto / shadow — special-case namespace=`organization` relation=`members`; SQL side uses `organization.users` M2M not Group |
| Org membership revoke | `remove_user_from_organization_dispatch(...)` | Same |

Dispatch rules (identical to reads):
- `KETO_ENABLED=true` → route to `_keto` backend.
- `SHADOW_MODE=true` → route to `_shadow` backend (runs both, see nuance below).
- Default → route to `_direct` backend.

Write-side `_shadow` is **option A per discussion**: just call `_direct` then `_keto`, functionally equivalent to today's dual-write. Doesn't add a post-write verification read (that would duplicate what reconcile already does). Value is architectural consistency, not a new signal.

**Backwards compatibility**: existing names (`grant_user_permission`, `grant_user_permission_dedup`, `grant_user_permissions_bulk`, `revoke_user_permission`, `add_user_to_organization`, `remove_user_from_organization`, `grant_user_permission_wildcard`) stay as aliases pointing at `grant_dispatch` with appropriate parameter shaping. No callsite churn required for the refactor itself.

#### 2. Enumeration-read dispatch in `permissions.py` (or `acl.py`)

Currently `keto_client.list_permissions_on_object` and
`list_permissions_of_user` are called directly by Phase 4a-migrated sites.
They're Keto-only; no `_direct` equivalent. To match the per-call dispatch pattern:

| Helper | Dispatcher | Backends |
|---|---|---|
| List subjects with a relation on an object | `list_permissions_on_object_dispatch(namespace, obj)` | `list_permissions_on_object_direct` (reconstitutes the pre-Phase-4a ORM enumeration — walk BaseGroup × Group × user_to_group_association for the object), `list_permissions_on_object_keto` (current `keto_client.list_permissions_on_object`), `list_permissions_on_object_shadow` |
| List permissions held by a user | `list_permissions_of_user_dispatch(user_id)` | `_direct`, `_keto`, `_shadow` |

The `_direct` variants must be written fresh — they were deleted or subsumed during Phase 4a. Temporary code that lives until Chunk 12.

The shadow variants here DO produce comparison signal (like `check_shadow`) — both backends return a data structure; we compare sets and log divergences.

#### 3. Creation-site encapsulation

Encapsulate the "grant default permissions for a newly-created object" pattern into a helper backed by the new dispatch:

```python
# In permissions.py:
PERSPECTIVE_DEFAULTS = [
    # Current data from BaseGroup.filter_by(perspective_default=True).all():
    ('perspective', 'edit'), ('perspective', 'delete'),
    ('lexical_entries_and_entities', 'view'),
    ('lexical_entries_and_entities', 'create'),
    ('lexical_entries_and_entities', 'delete'),
    ('perspective_role', 'create'),
    ('perspective_role', 'delete'),
    ('perspective_role', 'view'),
    ('perspective_status', 'edit'),
    ('approve_entities', 'view'),
    ('approve_entities', 'create'),
    ('approve_entities', 'delete'),
    # (derived from live lingvodoc_template query at Chunk 11.5 execution time)
]

DICTIONARY_DEFAULTS = [
    # From BaseGroup.filter_by(dictionary_default=True).all():
    ('dictionary', 'edit'), ('dictionary', 'delete'),
    ('dictionary_role', 'create'), ('dictionary_role', 'delete'),
    ('dictionary_role', 'view'),
    ('dictionary_status', 'edit'),
    ('perspective', 'create'),
    ('merge', 'create'),
    # (same derivation)
]

def grant_default_permissions(users, subject_id, defaults):
    """Grant each (namespace, action) in `defaults` to each user for
    subject_id. Routes through grant_dispatch per call — so dual-write
    / Keto-only / shadow is controlled by the same flags as single
    grants. Dedup-safe by default (uses grant_dedup_dispatch).
    """
    for namespace, action in defaults:
        for user in users:
            grant_dedup_dispatch(
                user=user, namespace=namespace, action=action,
                subject_id=subject_id)
```

Callsites in `utils/creation.py` + similar patterns in `gql_organization.py`, `gql_translationatom.py`, `gql_translationgist.py`, `views/v2/user_and_login.py`, and the hard-coded-basegroup-name sites collapse to a single `grant_default_permissions(...)` call.

**Post-Chunk-12 simplification**: the BaseGroup lookup inside `grant_dedup_dispatch`'s `_direct` backend disappears; the `_keto` backend's signature (namespace + action directly) stays — callers don't change.

### Files expected to change

#### `lingvodoc/permissions.py`

- Adds the dispatch + direct + keto + shadow variants for each write kind (see table above).
- Adds the PERSPECTIVE_DEFAULTS, DICTIONARY_DEFAULTS (and similar for other resource types with auto-grants) constants.
- Adds `grant_default_permissions`.
- Keeps existing function names as aliases; tags them `# kept for backwards compat; delegates to grant_dispatch` with a `# remove in Chunk 12 cleanup` pointer.
- Adds the enumeration-read dispatch variants (could alternatively live in `acl.py` or a new `enumerations.py` — placement TBD at execution time based on import cycle considerations).

#### Callsites

- `utils/creation.py`: rewrite `create_dbperspective`, `create_dbdictionary`, `create_dblanguage`, `create_gists_with_atoms` to use `grant_default_permissions` + the relevant DEFAULTS constant.
- `schema/gql_organization.py:mutate`: same refactor (organization creation's auto-grants).
- `schema/gql_translationatom.py`, `gql_translationgist.py`: same.
- `views/v2/user_and_login.py:new_user`: same.
- Phase 4a-migrated callers of `keto_client.list_permissions_on_object` / `list_permissions_of_user`: switch to `list_*_dispatch` (cosmetic; semantically identical while `KETO_ENABLED` is its current value).

### Acceptance

Staged progression — cheap gates first, expensive ones last.

#### Structural

- All new dispatch/direct/keto/shadow functions exist and are imported cleanly.
- Backwards-compat aliases preserved; existing callers continue to work unchanged.
- `grant_default_permissions` + DEFAULTS constants present and cover all encapsulated sites.

#### Smoke (~5 min)

Manual GraphQL mutations against exp stack:

1. In default dispatch mode: add role → verify SQL row created + Keto tuple created.
2. In default dispatch mode: remove role → verify both sides deleted.
3. Create a new dictionary → verify SQL auto-grants + Keto tuples both present for creator.
4. Flip `SHADOW_MODE=true` + restart: repeat #1; verify same + `[keto-shadow]` logs fire showing both backends invoked.

#### Fast gates (minutes)

Re-run lightweight Chunk 7.5 / 9.7 procedures. These directly probe the refactor:

| Procedure | Runtime | What it covers |
|---|---|---|
| **G — write-path verification** | seconds (12 checks) | 4 single-grant helpers + grant_user_permissions_bulk produce expected SQL+Keto. Directly exercises the `grant_{dispatch,direct,keto,shadow}` refactor — G's entire purpose is "did the write helpers produce identical output?". If anything in the dispatch layer misroutes, G surfaces it. |
| **H — schema health roundtrip** | seconds (15 namespaces) | Per-namespace insert → check → delete → check. End-to-end write → read cycle covering every namespace. Catches dispatcher bugs that G might miss if G's sample doesn't touch a given namespace. |
| **E — semantic edge cases** | seconds (9 cases) | Anon / Published-perspective / deactivated user / wildcard — read-side edge cases. If enumeration-read dispatch introduction disturbs the semantic-edge handling, E surfaces it. |
| **I — `_for_user` parity sweep (10k)** | ~70s | Random (user, ns, action, subject_id) through `check_shadow_for_user`. Exercises the full request-path check chain under dispatch; low-cost confirmation that refactor didn't disturb anything on the read side. |

**Gating**: all four must report zero divergences / zero failures before proceeding to thorough gates.

#### Thorough gates (~10-30 min)

- **A — exhaustive grant sweep** (~6 min, 440k grants): broad read-side read-after-write — every existing grant is still queryable identically via the dispatcher. If list-enumeration dispatch has a shape bug, A's SQL↔Keto comparison surfaces it.
- **C — object list parity** (~17 min, 100k samples): per-object SQL↔Keto subject-set parity. Specifically exercises the new `list_permissions_on_object_dispatch`-shaped paths.
- **D — user list parity** (~25s, 4k samples): per-user SQL↔Keto namespace counts. Exercises `list_permissions_of_user_dispatch`-shaped paths.

Skip B (no-grant matrix, ~2h) and F (property fuzz, 10 min but its signal overlaps with I at this point).

**Gating**: all must report zero divergences. Any divergence is a refactor bug; diagnose before continuing.

#### Behavioral gates

- **Pre-iterative state** (mandatory sub-bar for the two iteratives below): paired-template-reset (DB + Keto + Redis) done immediately before each iterative launch, via `workspace/bin/iterative-launch <stack>` (per `reference/parallel_stack_isolation.md`). Without it the iterative result is state-drift suspect and does NOT satisfy the iterative bars.
- **Shadow iterative re-run** (~2h): with `SHADOW_MODE=true`, iterative completes with zero `[keto-shadow] mismatch` entries. This confirms the refactor preserved the dual-write semantics that Chunk 11 attempt #3 should validate. If Chunk 11 attempt #3 is clean, re-running under the refactored code is mostly a regression check.
- **Cutover rehearsal iterative** (~2h, strongly recommended per earlier discussion): with `KETO_ENABLED=true` (writes + reads + enumerations all route to Keto-only), iterative completes with pass count within selenium flake of the shadow run's baseline. This is a Chunk-10 preview: proves the dispatch machinery works end-to-end in the Keto-only configuration BEFORE Chunk 10 commits to it.

**Gating**: Chunk 11.5 ✅ only on clean result from all of: structural + smoke + fast gates + thorough gates + shadow iterative + cutover rehearsal. If any stage fails, diagnose → fix → rerun from that stage onward.

### Files NOT expected to change

- `lingvodoc/acl.py` (the check_* family): already has clean dispatch; no change needed.
- `lingvodoc/keto_client.py`: the Keto-side helpers stay exactly as they are; the new dispatch layer wraps them.
- Chunk 12 alembic migration: unchanged; just drops tables as planned.

### What this chunk does NOT do

- Does not flip `KETO_ENABLED=true` in production config (that's Chunk 10).
- Does not drop `_direct` backend implementations (that's Chunk 12 — once flipped to Keto-only, `_direct` is unreachable and the function bodies get deleted).
- Does not rewrite org-membership's special-case SQL shape (the `organization.users` M2M vs. Group-mediated mismatch). The dispatcher wraps it; the shape difference persists until Chunk 12.
- Does not attempt to collapse single grant and bulk grant into a single helper. Single and bulk remain distinct for performance reasons (bulk is one Keto RPC for N entries).

### Sequencing

- **Prerequisite**: Chunk 11 shadow window clean (attempt #3 or subsequent). We want the current dual-write shape validated before refactoring it — the refactor preserves behavior.
- **Unblocks**: Chunk 10 cutover (as a genuine flag flip) and Chunk 12 alembic drop (as a library-internal change).
- **Risk gate**: if the refactor surfaces bugs in the dispatcher wiring, fix before Chunk 10. Previously-clean Chunk 11 attempt #3 is the behavioral baseline; post-11.5 shadow re-run should match it.

---

## Chunk 11.5.1: Subprocess ACL config propagation (2026-04-24)

Adjacent fix surfaced by Chunk 11.5 acceptance. NOT a callsite-refactor miss — the 5 Chunk 11.5 commits ARE complete for in-process scope. This is an architectural gap in subprocess bootstrap.

See [`chunk_11_5/README.md`](chunk_11_5/README.md) for the full investigation narrative + verification protocol, and [rationale.md "Chunk 11.5.1 — subprocess-spawn ACL config propagation"](rationale.md#chunk-1151--subprocess-spawn-acl-config-propagation-2026-04-24) for alternatives considered + comparison table.

### The gap (one-paragraph summary)

`lingvodoc/__init__.py:867` calls `multiprocess.set_start_method("spawn")`. `lingvodoc/queue/mock/celery.py:32` (`MockTask.delay`) uses `multiprocess.Process(target=func, ...)` to run "celery tasks" in subprocesses during dev. Spawn = fresh Python interpreter per subprocess; `lingvodoc.acl` re-imports with default `SHADOW_MODE=False, KETO_ENABLED=False` because `acl.configure(**)` runs only in the pserve wsgi `main()` factory, never in the subprocess. Subprocess writes go through `grant_dispatch` → `grant_direct` (SQL only). Surfaced by Chunk 11.5 acceptance procedure D: 4 dicts on user_id=5 (julianor) with SQL grants and zero Keto mirror — corresponds to `test_import_starling_dict_02` + `test_localization.test_create_corpus_loc` + tail-end async writes.

### Fix design

Piggyback on the existing `cache_kwargs` → `initialize_cache()` subprocess-bootstrap channel. Stash `acl_kwargs` under `settings['cache_kwargs']['__acl__']` in `__init__.py` after `acl.configure(**acl_kwargs)`. In `caching.py:initialize_cache()`, pop `__acl__` before passing remaining args to Redis, and call `acl.configure(**)` with the popped values.

Selection rationale: minimal surface (2 files, no callsite churn), matches existing subprocess-bootstrap idiom, fast (microseconds), no Pyramid side-effects. Tradeoff: semantic leak (ACL config under a key named `cache_kwargs`); mitigated by `__` prefix + comment + future-refactor note. Alternatives `paster.bootstrap`, separate `settings['acl']`, env vars all rejected — see rationale.md for the comparison table.

### Files to modify

- `lingvodoc/lingvodoc/__init__.py:937-955` — after `acl.configure(**acl_kwargs)` and `keto_client.configure(**keto_section)`, stash both under `settings['cache_kwargs']['__acl__']` and `settings['cache_kwargs']['__keto_client__']` (handle the case where cache_kwargs is None — skip the stash).
- `lingvodoc/lingvodoc/cache/caching.py:52-61` — `initialize_cache(args)` extracts `__acl__` + `__keto_client__` from args (without mutating the caller's dict, since pserve's settings['cache_kwargs'] is shared) and calls `keto_client.configure(**)` then `acl.configure(**)` before constructing the Redis client. The dict-copy filter also protects Redis(**redis_args) from the unknown special kwargs.

### Two propagation gaps in one fix (2026-04-24 finding)

Initial fix (commit `0bd88286` → workspace `a37180f6`) propagated only `__acl__`. Verification on exp showed the per-call dispatch routing now goes through `grant_shadow` correctly (subprocess sees `acl.SHADOW_MODE=True`), but Keto writes still didn't land on `keto_exp`. Diagnosis: `lingvodoc/keto_client.py` has its OWN module-level `READ_URL` / `WRITE_URL` defaults pointing to `localhost:4466/4467` — overridden by `keto_client.configure()` in `main()` for the pserve, BUT the same spawn-defaults issue applies. Subprocess writes were succeeding (PATCH 204) — they just landed on the WRONG Keto daemon (the main `keto`, not `keto_exp`).

Production isn't directly affected (default ports), but the propagation belongs in the same patch since the root cause is identical (module-level config not crossing spawn boundary). Extended fix in commit `c105e8b0` → workspace `25891347` adds `__keto_client__` alongside `__acl__`, with a single `SPECIAL_KEYS = ('__acl__', '__keto_client__')` tuple in caching.py to avoid hard-coding key strings twice.

### Verification protocol

1. **Pre-fix root-cause confirmation** — run minimal sequence (`test_user_sign.py + test_import_starling_dict_02.py`) on current code state. Snapshot user:5 SQL+Keto dict counts before/after; expect +1 SQL-only dict (confirms subprocess bypasses Keto).
2. **Apply fix** (2 files above), commit on lingvodoc keto branch.
3. **Post-fix root-cause closure** — same minimal sequence on fixed code. Expect +1 SQL dict AND +1 Keto mirror (8 DICTIONARY_DEFAULTS tuples for user:5 on the new dict).
4. **Additional single-test check** — `test_localization.test_create_corpus_loc` (corpus_converter path); same pattern.
5. **Full-iterative re-run** — fresh paired template reset, full 2h iterative, post-iterative G+H+E+I+D. **Procedure D must report 0 divergences.** This is the canonical Chunk 11.5 + 11.5.1 ✅ bar.

### Sequencing

- **Prerequisite**: Chunk 11.5 acceptance run completed (b4mwfnro6, ✓ structurally + 0 shadow mismatches; D drift identified + root-caused).
- **Unblocks**: Chunk 11.5 ✅ status, then Chunk 10 cutover.
- **Hard prerequisite for Chunk 10**: without this fix, `[keto] enabled = true` would still leave subprocesses routing to `grant_direct`. Post-Chunk-12 (legacy SQL tables dropped), subprocess writes would raise. So this fix is on the cutover critical path.

### Future refactor candidate

If subprocess bootstrap grows more module-level config items (poison_log, keto_client endpoint overrides), the `cache_kwargs` carrier name becomes increasingly misleading. Natural refactor: rename slot to `subprocess_init_kwargs` with sub-keys `cache`, `acl`, etc. Tracked as a Chunk-12-adjacent code-cleanup candidate.

---

## Chunk 11.7: Cutover-correctness refactor (NEW 2026-04-25)

Drafted 2026-04-25 in response to user discussion enumerating 14 items
previously called "out of Chunk 11.5 scope". Strengthens the bar from
the original "Chunk 12 will fix the callsites" to "every read/write
either dispatches via the standard direct/keto/shadow/dispatch chain
or is an explicit bucket-C exception". This chunk handles the subset
that would produce **divergent answers** at flag flip (bucket A1).
The shape-only cleanup goes to Chunk 11.8; bucket-C exceptions to
Chunk 12.

See [`chunk_11_7/README.md`](chunk_11_7/README.md) for the full
site-by-site work plan + per-site refactor approaches + alembic
migration design + verification protocol.

See [rationale.md "Chunks 11.7 + 11.8 — pre-Chunk-12 dispatch-shape
conformance"](rationale.md#chunks-117--118--pre-chunk-12-dispatch-shape-conformance)
for the categorization framework, the per-item analysis, the
"orchestrator vs primitive" distinction, the two-alembic-vs-one
sequencing decision, and the rejection of the rename-Group discovery
gambit.

### Scope

**A1 sites** — those that bypass the dispatch family today and would
return SQL-truth answers under `KETO_ENABLED=true` (Keto-truth
elsewhere). Two shapes:

1. **Direct-SQL CHECK sites (5)** — query
   `BaseGroup × Group × user_to_group_association` directly to resolve
   a permission decision without `acl.check_*` / `permissions.list_*`:
   - `lingvodoc/utils/corpus_converter.py:279,292` — `check_perspective_perm`, `check_dictionary_perm`
   - `lingvodoc/scripts/dictionary_dialeqt_converter.py:602,616` — duplicate copies
   - `lingvodoc/scripts/convert_five_tiers.py:316,329` — third copies
   - `lingvodoc/views/v2/lexical_entry.py:637-639` — `lexical_entries_and_entities/create` check during entry move
   - `lingvodoc/views/v2/search.py:49-50, 101, 128-129, 133` — `basic_search` filter (different shape — needs `list_permissions_of_user_dispatch` pre-fetch + post-filter, OR SQL `IN (...)` from the allowed-subject_id set)
   - `lingvodoc/utils/merge.py:435-456` — `check_user_merge_permissions_direct`
   - `lingvodoc/utils/creation.py:edit_role:922-941` — inline permission gate walking `group.users` / `org.groups` / `override_group.users`

2. **SQL-only WRITE site (1)** — landing in SQL only, never reaching Keto:
   - `lingvodoc/views/v2/views.py:985-994` — `create_group` REST endpoint constructing `Group(id=req['id'], ...)` directly. **Open question for execution time**: is this endpoint live in production? Audit pserve route hits over a representative window before deciding refactor-vs-delete (delete = bucket C if dead).

3. **Item-14 data migration (1 alembic)** — `grant.additional_metadata['roles']`
   stores `Group.id` ints; for the cutover to be correct, callers must
   read permission triples from a Keto-clean source. Convert storage to
   `additional_metadata['role_tuples']` as a list of `(namespace, action, encoded_object)`.
   - **Alembic A**: copy `roles` → `role_tuples` (preserve `roles` for rollback).
   - Handler refactor (`views/v2/userrequests.py:151-152` + `schema/gql_userrequest.py:180-181`): switch read site to `role_tuples`; in `add_dict_to_grant`, dual-write to BOTH lists during the dual-write window.
   - Alembic B (drops `roles`) lives in **Chunk 11.8**, after Chunk 10 cutover stabilizes — see `chunk_11_7/README.md` "Item-14 alembic migrations" for the why-two-alembic decision.

### Refactor approach

| Site shape | Replacement |
|---|---|
| Direct-SQL CHECK (5 of 6 above) | `acl.check_dispatch_for_user(user, action, namespace, subject_id)` |
| basic_search filter | `permissions.list_permissions_of_user_dispatch(user.id)` pre-fetch + Python post-filter (option a, default — profile-decide at execution if option b SQL `IN (...)` is needed for performance) |
| SQL-only Group construction | `grant_dispatch(user, basegroup, subject_id=...)` per user; drop the explicit `Group(id=req['id'], ...)` construction |
| Item-14 storage | Alembic A data migration adds `role_tuples` alongside `roles`; handlers read `role_tuples`, dual-write both during dual-write window |

### Files expected to change

- `lingvodoc/utils/corpus_converter.py`, `lingvodoc/scripts/dictionary_dialeqt_converter.py`, `lingvodoc/scripts/convert_five_tiers.py` — `check_*_perm` rewrites
- `lingvodoc/views/v2/lexical_entry.py` — line 637 check rewrite
- `lingvodoc/views/v2/search.py` — `basic_search` filter rewrite
- `lingvodoc/utils/merge.py` — `check_user_merge_permissions_direct` rewrite + rename to `check_user_merge_permissions`
- `lingvodoc/utils/creation.py:edit_role` — inline permission gate (lines 922-941) rewrite (write-side stays for 11.8)
- `lingvodoc/views/v2/views.py` — `create_group` rewrite OR delete (audit-decided)
- `lingvodoc/views/v2/userrequests.py`, `lingvodoc/schema/gql_userrequest.py` — `grant_permission` + `add_dict_to_grant` handler refactor
- `lingvodoc/alembic/versions/<new_id>_grant_role_tuples.py` — Alembic A: copy `roles` → `role_tuples`

### Acceptance

Same staged ladder as Chunk 11.5, with cutover rehearsal as the
canonical bar (not just a recommendation):

| Stage | Bar |
|---|---|
| Structural | Imports + signatures compile |
| Smoke (~5 min, manual GraphQL + REST) | Each refactored site exercised once; tail pserve.log shows zero `[keto-shadow]` / `[keto-9.5]` / `[keto-write]` entries from refactored sites |
| Fast gates (G+H+E+I-10k, ~2 min) | All 0 divergence |
| Procedure D (~25s) | 0 divergences (canonical from Chunk 11.5.1) |
| Procedure C (~17 min, 100k samples) | 0 divergences |
| **Pre-iterative state** | Paired-template-reset (DB + Keto + Redis) done immediately before each iterative launch, via `workspace/bin/iterative-launch <stack>` (per `reference/parallel_stack_isolation.md`). Without it the iterative result is state-drift suspect and does NOT satisfy the iterative bars below. |
| Shadow iterative (~2h) under SHADOW_MODE=true | 0 `[keto-shadow]` and 0 `[keto-list-shadow]`; pass count within selenium flake of stable baseline (273) |
| **Cutover rehearsal iterative (~2h)** under KETO_ENABLED=true | Pass count within selenium flake of shadow run; this is the actual Chunk 10 preview |

### Sequencing

- **Prerequisite**: Chunks 11.5 + 11.5.1 ✅
- **Unblocks**: Chunk 10 cutover (now safe across ALL read/write sites, not just dispatched-via-aliases majority)
- **Followed by**: Chunk 10 production flag flip; then bake-in; then Chunk 11.8

### What this chunk does NOT do

- Does not flip `KETO_ENABLED=true` (that's Chunk 10).
- Does not refactor sites that currently dispatch via aliases — those go in 11.8.
- Does not touch `lingvodoc/views/v2/sync.py` (bucket C — out of Keto-transition scope per user 2026-04-25).
- Does not delete `permissions.py` `_direct` / `_shadow` backends (Chunk 12).
- Does not drop the `roles` field on Grant — that's Alembic B in 11.8 (decided 2026-04-25 to use the safer two-alembic + dual-write-window path; rationale.md "Two alembic migrations vs one + derived-on-read" has the comparison).
- Does not delete BaseGroup / Group / user_to_group_association from models.py (Chunk 12).

---

## Chunk 11.8: Callsite-shape cleanup (NEW 2026-04-25)

Drafted 2026-04-25 alongside Chunk 11.7. Where 11.7 closes the
cutover-correctness gap (sites whose answers would diverge at flag
flip), 11.8 closes the **shape-cleanup** gap: sites that today
dispatch correctly through `add_user_to_group` /
`grant_user_permission` / etc., but flow Group/BaseGroup ORM
instances OR enumerate the BaseGroup table — both of which break at
Chunk 12 alembic drop. After 11.8, every callsite uses keto-clean
inputs `(namespace, action, subject_id)`, and Chunk 12's alembic
drop becomes purely deletion.

See [`chunk_11_8/README.md`](chunk_11_8/README.md) for the full
site-by-site work plan + per-site refactor approaches + Alembic B
design.

### Scope

**B' sites** — dispatch correctly today (no cutover divergence) but
fail at alembic drop:

1. **BaseGroup-by-name lookups** — replace with new `BASEGROUP_NAMES_REVERSE` constant (inverse of existing `BASEGROUP_NAMES` from `permissions.py`):
   - `lingvodoc/views/v2/dictionary.py:872, 913, 980, 1026` — REST role-mgmt POST handlers (4 sites)
   - `lingvodoc/schema/gql_basegroup.py:121` — `AddUserToBasegroup` mutation

2. **BaseGroup-by-id lookups** — replace with `(namespace, action)` passed in:
   - `lingvodoc/utils/creation.py:edit_role:904-915` — signature change `role_id` → `namespace, action`; callers update via `permissions.ROLE_ID_TO_NAME` reverse map (already present from Chunk 9.3)

3. **Per-basegroup Group iteration**:
   - `lingvodoc/views/v2/organization.py:178-184, 192-199` — replace BaseGroup enumeration + per-Group dispatch with `grant_default_permissions(...)` / new `revoke_default_permissions(...)` over a new `ORGANIZATION_MEMBERSHIP_DEFAULTS` constant (full list of organization namespace actions)

4. **Minor BaseGroup lookups in merge.py** (plan §3.6 originals):
   - `lingvodoc/views/v2/merge.py:148, 427, 430` — replace with direct dispatch calls passing `(namespace, action)`

5. **`state_group` / `approve_group` Group lookups in userrequests.py**:
   - `lingvodoc/views/v2/userrequests.py:181, 192, 200, 208` — replace with `keto_client.list_permissions_on_object_dispatch(...)` per call (specific replacement primitive depends on the actual usage at each site)

6. **Item-14 handler post-cutover dual-write removal + Alembic B**:
   - **Alembic B**: drop `roles` from Grant.additional_metadata (one-way; no auto-downgrade)
   - Handlers stop touching `roles` (write `role_tuples` only)

### Files expected to change

- `lingvodoc/permissions.py` — adds `BASEGROUP_NAMES_REVERSE`, `ORGANIZATION_MEMBERSHIP_DEFAULTS`, `revoke_default_permissions`
- `lingvodoc/views/v2/dictionary.py` — 4 lookups replaced
- `lingvodoc/schema/gql_basegroup.py` — `AddUserToBasegroup` lookup replaced; flag `BaseGroup` GraphQL type as deprecated (final removal in Chunk 12)
- `lingvodoc/utils/creation.py:edit_role` — signature change + body rewrite + caller updates
- `lingvodoc/views/v2/organization.py` — both sides rewritten via grant/revoke_default_permissions
- `lingvodoc/views/v2/merge.py` — 3 lookups replaced
- `lingvodoc/views/v2/userrequests.py`, `lingvodoc/schema/gql_userrequest.py` — `state_group`/`approve_group` lookups + `add_dict_to_grant` `roles` write removal
- `lingvodoc/alembic/versions/<new_id>_drop_grant_roles.py` — Alembic B

### Acceptance

| Stage | Bar |
|---|---|
| Structural | Imports + signature changes compile; all `edit_role` callers updated |
| Smoke (~5 min) | Each refactored REST/GraphQL endpoint exercised once; no `[keto-9.5]` from refactored sites |
| Fast gates (G+H+E+I-10k) | All 0 divergence |
| Procedure D + C | 0 divergences |
| **Pre-iterative state** | Paired-template-reset (DB + Keto + Redis) done immediately before iterative launch, via `workspace/bin/iterative-launch <stack>` (per `reference/parallel_stack_isolation.md`). Without it the iterative result is state-drift suspect and does NOT satisfy the iterative bar below. |
| Iterative under KETO_ENABLED=true (~2h) | Pass count within selenium flake of 11.7 cutover-rehearsal baseline |
| **Final grep sweep** | `Grep("BaseGroup\|user_to_group_association\|dbBaseGroup\|dbGroup", path="lingvodoc/")` returns ONLY: permissions.py (`_direct` backends), models.py (class defs), acl.py (legacy `check()`/groupfinder bucket C), views/v2/sync.py (bucket C), scripts/initializedb.py (legacy seed), excluded scripts. Anything else = missed callsite. |

Shadow iterative is OPTIONAL (Chunk 10 has flipped; SHADOW_MODE no
longer the production config). Run only if dispatch routing
suspected to have drifted.

### Sequencing

- **Prerequisite**: Chunk 10 cutover landed and stable in production for ≥7 days clean operation
- **Unblocks**: Chunk 12 (alembic drop becomes surgical commit — only `_direct`/`_shadow` deletion + bucket-C deletion + table drops)
- **Rollback**: Alembic B is one-way. Rollback to legacy SQL truth is possible through Chunk 11.8 (BaseGroup table still present, `roles` could be re-derived from `role_tuples` if needed). After Chunk 12 alembic-drop, rollback to legacy is no longer possible.

### What this chunk does NOT do

- Does not change runtime behavior under `KETO_ENABLED=true` (refactor is callsite-shape only).
- Does not delete `permissions.py` `_direct` / `_shadow` backends (Chunk 12).
- Does not drop BaseGroup / Group / user_to_group_association from models.py (Chunk 12).
- Does not run the alembic-drop migration (Chunk 12).
- Does not touch `views/v2/sync.py` (bucket C — Chunk 12 comment-out + NIE).
- Does not touch `acl.py` legacy `check()` / `groupfinder()` (bucket C — Chunk 12, but see Chunk 11.9 finding that re-categorizes some legacy items).

---

## Chunk 11.9: REST traversal-ACL Keto-ization (NEW 2026-04-25)

Drafted 2026-04-25 in response to Item 2 audit finding (rationale.md
"Item 2 audit findings — REST traversal-ACL chain is live"). The
audit experiment (instrumented `acl_by_*` + `groupfinder` traces +
curled REST endpoints) confirmed the legacy traversal-ACL chain is
load-bearing for ~50 REST routes with `permission='X'` decorators.
Cannot be deleted as bucket C; must be refactored before Chunk 10
flag flip OR Chunk 12 alembic drop breaks REST permission resolution
completely.

See [rationale.md "Chunk 11.9 — REST traversal-ACL Keto-ization"](rationale.md#chunk-119--rest-traversal-acl-keto-ization-drafted-2026-04-25)
for the full design including: per-quartet function pseudocode,
shadow-comparison shape (decisions-not-shapes), `groupfinder`
treatment (untouched in 11.9, deleted in 12), open questions.

### Scope

Refactor the 3 module-level functions in `lingvodoc/models.py` that
build ACL lists from `BaseGroup × Group × user_to_group_association`
joins:

- `acl_by_groups(object_id, client_id, subject)` (compound-id resources: dictionary, perspective, etc.)
- `acl_by_groups_single_id(object_id, subject)` (single-int resources: organization)
- `acl_by_subject_override(subject)` (wildcard-only resources)

Each gets the standard `_direct` / `_keto` / `_shadow` / `_dispatch`
quartet treatment. Move out of `models.py` into `permissions.py`
(or `acl.py`) — placement decided at execution.

The 3 mixin classes in `models.py` that consume these (`ACLMixin`,
`SimpleAclMixin`, `NoIdAclMixin`) get their `__acl__` methods
updated to call the new `acl_by_*_dispatch` and pass `self.request`
through. Mixin signatures otherwise unchanged.

The 14 Acl factory classes (`DictionaryAcl`, `PerspectiveAcl`, etc.)
are NOT changed — they inherit the updated mixins. View_configs are
NOT changed — same `factory='lingvodoc.models.<X>Acl'` declarations
work.

### Key design decisions

1. **`_keto` branch returns `(Allow, Authenticated, action)` tuples**
   instead of group-specific principal strings. ACL match becomes
   "any authenticated user gets the actions Keto says they have".
   `Authenticated` is in Pyramid's default principal set — no
   group-string indirection needed.

2. **`groupfinder` left untouched in 11.9** (per user 2026-04-25
   discussion). Its group-string output becomes mostly-unused under
   `KETO_ENABLED=true` (only `Admin` for user.id=1 still relevant).
   Pyramid still calls it on every request; it still walks
   Group×BaseGroup; result is computed and discarded. Wasteful but
   harmless until alembic drop. **Chunk 12 unwires** it
   (`callback=None` in `__init__.py:1017`, one-line change) and
   deletes the function.

3. **Shadow-mode comparison is decisions-not-shapes**. Direct branch
   returns `(Allow, "create:perspective:5_3", "create")` style;
   keto branch returns `(Allow, Authenticated, "create")` style.
   Comparing raw lists won't work because shapes differ by design.
   Instead, evaluate each ACL list against the request's principal
   set per-action and compare permit/deny outcomes. New helper
   `_evaluate_acl(acls, principals, action)` mirrors
   `ACLAuthorizationPolicy.permits` iteration logic.

4. **Special-case Published-perspective `Everyone` view path**
   preserved in `_keto` branch identically to `_direct` (anonymous
   read of published lexical entries semantically required;
   Everyone→view+preview tuples added regardless of Keto).

### Files to modify

- `lingvodoc/permissions.py` (or new `acl_factory_helpers.py`) — adds the 3 quartets + `_compare_acl_decisions` + `_evaluate_acl` helpers
- `lingvodoc/models.py`:
  - `acl_by_groups`, `acl_by_groups_single_id`, `acl_by_subject_override` — either kept as backwards-compat aliases delegating to permissions.py OR deleted (their callers — the mixins — get updated to use the dispatch directly)
  - `ACLMixin.__acl__`, `SimpleAclMixin.__acl__`, `NoIdAclMixin.__acl__` — call `acl_by_groups_dispatch(object_id, client_id, subject, self.request)` etc.
- `lingvodoc/acl.py` — no changes (groupfinder untouched; `check()` not touched here either, deletion in 12)
- View_configs / Acl factory classes / Pyramid auth-policy wiring — NO changes

### Acceptance

| Stage | Bar |
|---|---|
| Structural | Imports + signature changes compile; mixins updated; smoke load |
| Audit-experiment regression | Repeat the 2026-04-25 trace experiment under each mode (default / SHADOW_MODE / KETO_ENABLED). All 4-5 representative REST endpoints (anon GET dictionary_roles, anon PUT dictionary, GraphQL POST, etc.) produce same HTTP status codes as today's main stack |
| Smoke (~10 min, manual via FE) | Login → exercise dictionary CRUD + lexical entry mutations + grant flows under each of the 3 modes; visually verify same UX |
| **Pre-iterative state** | Paired-template-reset (DB + Keto + Redis) done immediately before each iterative launch, via `workspace/bin/iterative-launch <stack>` (per `reference/parallel_stack_isolation.md`). Without it the iterative result is state-drift suspect and does NOT satisfy the iterative bars below. |
| Shadow iterative (~2h) under SHADOW_MODE=true | Zero `[keto-acl-shadow] mismatch` log entries (signal that direct + keto ACL decisions agree). Pass count within selenium flake of stable baseline. |
| **Cutover rehearsal iterative (~2h)** under KETO_ENABLED=true | Pass count within selenium flake of shadow run; this is the real Chunk 10 preview for the REST permission path. |

### Sequencing

- **Prerequisite**: Chunks 11.5 + 11.5.1 ✅ (dispatch infrastructure in place)
- **Parallel-able with Chunk 11.7**: no functional dependency; both must complete before Chunk 10. Suggested order: 11.7 first (mature dispatch shape), 11.9 second (novel shadow-comparison; benefits from 11.7's verification practice maturing).
- **Unblocks**: Chunk 10 cutover (now safe across BOTH GraphQL + REST permission paths)

### What this chunk does NOT do

- Does not refactor `groupfinder` body (per user's preferred minimal scope; deferred to Chunk 12 where it gets unwired + deleted).
- Does not change view_config decorators (50 routes preserved).
- Does not change Acl factory classes (14 classes preserved).
- Does not change Pyramid auth-policy wiring (deferred to Chunk 12).
- Does not delete legacy `acl.check()` (Chunk 12 — confirmed dead-code by audit).
- Does not touch GraphQL `acl_check` chain (already migrated via `acl.check_dispatch`).
- Does not touch `views/v2/sync.py` (still bucket C).

---

## Chunk 12: Backup setup (post-cutover)

Operationalise the backup strategy locked in earlier (see "Locked-in decisions" → "Backup strategy"). Separate `pg_dump` of the Keto Postgres database added to the existing main-DB dump cron, restore procedure documented end-to-end with reconciliation as a step.

### Cron addition

Existing main-DB dump cron (production server-side, not in repo) already does:

```bash
pg_dump lingvodoc | xz -9 > /backup/lingvodoc-${TS}.sql.xz
```

Add immediately after, in the same script (a single dump-script change, no new cron entry):

```bash
pg_dump keto | xz -9 > /backup/keto-${TS}.sql.xz
```

Both dumps share the same timestamp suffix → restore procedure pairs them by timestamp. Storage cost: Keto's database is small (just `relation_tuples` table + Keto's own metadata) — expect ~1/10 the size of the main DB.

### Restore procedure

Documented in `reference/restore_from_backup.md` (new doc). Step sequence:

1. Stop the lingvodoc backend (`pserve` / production app server) and Keto (`systemctl stop keto`).
2. Restore main DB: `xzcat /backup/lingvodoc-${TS}.sql.xz | psql lingvodoc`.
3. Restore Keto DB: `xzcat /backup/keto-${TS}.sql.xz | psql keto`.
4. Start Keto: `systemctl start keto`. Wait for it to be ready (`curl localhost:4466/health/ready`).
5. **Run reconciliation** (Chunk 11's script): `python -m lingvodoc.scripts.reconcile_keto`. Drops orphans introduced by the backup snapshot offset.
6. Start the lingvodoc backend.
7. Smoke: a couple of permission checks to confirm post-restore state is sane.

### Accepted asymmetries (recap from rationale.md)

- Objects deleted between T1 (main-DB dump) and T2 (Keto dump): the main DB is at T1, Keto at T2 → Keto has tuples for objects the restored DB doesn't know about. Reconcile drops them.
- Objects created between T1 and T2: main DB doesn't know about them, Keto does. Reconcile drops their tuples (since the "objects" aren't in main DB) — net effect: those objects exist in main DB, but with no permission grants. Acceptable per rationale: rare, operator can re-grant; refusing-to-add (the hard-divorce stance) avoids a different class of bug.
- Objects existed at T1, deleted between T1-T2 → restored: main DB has them, Keto has tuples for them. Tuples kept. ✓
- Objects existed at T1, deleted between T1-T2 → restored, then T2's Keto restored: main DB has them, Keto's snapshot post-deletion doesn't. Tuples missing, no auto-add. Operator-driven re-grant per rationale's documented paths.

### Files added by this chunk

- `reference/restore_from_backup.md` — the operator runbook.
- (No code; the cron-script change happens server-side, outside the repo. Documented in the runbook with the exact line to add.)

### Files modified by this chunk

- `lingvodoc/lingvodoc/scripts/initializedb.py` — per option (d), decouple schema setup from permission seeding. **Pre-Chunk-12 landed (commit `130a059d`)**: Keto-seeding blocks added (admin tuples + test-user tuples; try/except wrapped, non-fatal during transition). Both legacy and Keto seeding now coexist. **Chunk 12 work**: remove the legacy basegroup-seeding block, leaving Keto-only seeding. See [rationale.md §"initializedb.py disposition"](rationale.md) for options a/b/c/d analysis and why (d) was selected.
- **Alembic migration**: a new migration under `lingvodoc/alembic/versions/` that `DROP TABLE basegroup CASCADE`, same for `group`, `user_to_group_association`, `organization_to_group_association`. Must be verified on BOTH the at-HEAD upgrade path (drops current tables) AND on a from-empty rebuild (the full migration chain from scratch goes create-evolve-drop without error). Latter matters for CI fresh-DB provisioning and DR restores from old dumps.
- No other in-repo changes for the backup cron — server-side production cron script gets the one-line addition. (If the production cron eventually moves into the repo, that's a separate refactor.)

### Acceptance

- Restore runbook walks through dump → restore → reconcile → start, end-to-end, on a staging environment. Permission checks post-restore behave as expected.
- Cron addition lands on prod, both dump files appear in `/backup/` after the next nightly run, both restore cleanly when re-applied.
- Reconcile script (Chunk 11) integrates as the runbook's step 5 without surprises.
- Alembic drop migration passes: `alembic upgrade head` on a current DB runs cleanly and removes the 4 tables; `alembic downgrade -1` is a no-op (drops are one-way; document this in the migration docstring).
- Fresh-DB rebuild test: `createdb test_fresh && alembic -c alembic.ini upgrade head` against empty DB runs all migrations including the drop without error; initializedb.py (Keto-seeding path per option d) runs cleanly against the resulting empty schema.
- After Chunk 12 lands, `grep -rn "BaseGroup\|user_to_group_association" lingvodoc/lingvodoc/ --include='*.py' --exclude-dir=migrate --exclude-dir=restore_entities_fields --exclude=migrate_to_keto.py` returns only alembic migration history + the `_OLD_PRE_KETO` references if kept for posterity — no live production code uses legacy symbols.
- **Pre-iterative state** (mandatory sub-bar for the final verification iterative below): paired-template-reset (DB + Keto + Redis) done immediately before iterative launch, via `workspace/bin/iterative-launch <stack>` (per `reference/parallel_stack_isolation.md`). Without it the iterative result is state-drift suspect and does NOT satisfy the iterative bar.
- **Final verification iterative** (~2h, KETO_ENABLED=true, post all Chunk 12 deletions + alembic drop): pass count within selenium flake of Chunk 11.8 cutover-rehearsal-v3 baseline (273). This is the proof that bucket-C deletions + `_direct`/`_shadow` removal + table drops left no live regression.

### What this chunk does NOT do

- No SQL-permission read fallback (hard-divorce requirement).
- No automated post-restore reconciliation (operator-driven step in the runbook; could be cron'd later but adds complexity without clear win — manual step is short enough).
- No storage rotation policy changes (the main-DB cron's existing rotation handles both files since they share the timestamp suffix).

### Execution checklist (prep — 2026-04-23)

Concrete step-by-step for Chunk 12 execution. Prerequisites: Chunks 10 + 11.5 complete; `[keto] enabled = true` live in production (per Chunk 10) and holding cleanly for some bake-in period.

#### Code-side cleanup (happens in the same commit as alembic drop)

After Chunk 11.5's dispatch refactor, the "delete SQL paths" surgery is surgically localized:

1. **`lingvodoc/permissions.py`** — delete:
   - `grant_direct`, `revoke_direct`, `grant_bulk_direct`, `add_user_to_organization_direct`, `remove_user_from_organization_direct` — function bodies no longer work (tables gone).
   - `list_permissions_on_object_direct`, `list_permissions_of_user_direct` — same.
   - `grant_shadow`, `revoke_shadow`, `grant_bulk_shadow`, `add_user_to_organization_shadow`, `remove_user_from_organization_shadow`, `list_*_shadow` — shadow variants depend on `_direct`; no longer meaningful.
   - `_ensure_group_and_membership` (if still present as helper), `_keto_tuples_for_bulk_entries`, etc. — any function referring to `Group` / `BaseGroup` / `user_to_group_association`.
   - The `PERSPECTIVE_DEFAULTS` / `DICTIONARY_DEFAULTS` / `LANGUAGE_DEFAULTS` / `TRANSLATION_ATOM_DEFAULTS` / `TRANSLATION_GIST_DEFAULTS` / `ORGANIZATION_DEFAULTS` / `NEW_USER_WILDCARDS` / `BASEGROUP_NAMES` constants stay (all Keto-agnostic after the refactor).
   - `grant_default_permissions` body: remove the BaseGroup lookup; call `grant_keto` directly with (namespace, action, subject_id, user) shape. Signature unchanged for callers.
   - `move_users_between_subjects` body: same — remove BaseGroup lookup; call `grant_keto`/`revoke_keto` directly per (namespace, action).
   - `grant_dispatch` / `revoke_dispatch` / etc. simplify to just `return *_keto(...)`, OR are deleted and the alias helpers call `grant_keto` directly.
   - `grant_user_permission_wildcard` — rewrite to call `grant_keto(..., subject_override=True)` directly (no more BaseGroup lookup; pass namespace + action).

2. **`lingvodoc/models.py`** — delete:
   - `BaseGroup` class.
   - `Group` class.
   - `user_to_group_association` Table.
   - `organization_to_group_association` Table.
   - Any backrefs / relationship declarations referencing these (e.g., `User.groups`, `Organization.groups`).

3. **Widespread import cleanup** — files importing the deleted names need their imports trimmed. Grep-driven pass:

   ```bash
   grep -rn "from lingvodoc.models import.*\(BaseGroup\|Group\|user_to_group_association\|organization_to_group_association\)" lingvodoc/ --include='*.py'
   ```

   For each file: delete the dead import (if the symbol isn't used elsewhere in that file) OR remove specific uses.

4. **`lingvodoc/utils/creation.py`** — the thin wrapper `add_user_to_group(user, group)` references `group.parent` (BaseGroup) and `group.subject_{client,object}_id` — both inapplicable post-Chunk-12. Delete `add_user_to_group` entirely; remaining callers (those NOT migrated in Chunk 11.5 — see §3.1 below) need individual refactor first.

5. **`lingvodoc/scripts/initializedb.py`** — remove the legacy basegroup-seeding block (per `initializedb.py disposition` rationale). Only the Keto-seed blocks remain. `130a059d` landed the Keto-seeding; this chunk removes the SQL-seeding complement. Specific blocks to remove (by line number as of 2026-04-23):
   - `initializedb.py:481-484`: 3 `filter_by(name="Can create ...").first()` lookups for new-user wildcards.
   - `initializedb.py:429`: `Group(base_group_id=base_group.id, subject_override=True)` admin wildcard seeding.
   - `initializedb.py:539, 555, 571`: 3 `for base in BaseGroup.filter_by(*_default=True):` + `Group(parent=base, ...)` seeding loops for initial dictionary + perspectives.

#### Chunk 11.5 out-of-scope sites — re-categorized 2026-04-25

The §3.1–§3.7 enumeration below was the original Chunk 12 worklist
(written when Chunk 11.5 closed). After the 2026-04-25 dispatch-shape
conformance discussion, those sites have been **redistributed across
11.7 + 11.8 + bucket-C-in-12**:

- **A1 sites** (cutover-correctness; would diverge at flag flip) → **Chunk 11.7**:
  - §3.1 Item-14 data-shape (`additional_metadata['roles']` → `role_tuples`) → 11.7 handler refactor + Alembic A
  - §3.3 `views/v2/views.py:create_group` SQL-only Group construction → 11.7 (audit-then-rewrite-or-delete)
  - **Plus** newly-discovered direct-SQL CHECK sites the original §3 list missed:
    `corpus_converter`/`dialeqt`/`five_tiers` `check_*_perm`,
    `lexical_entry.py:637`, `search.py:basic_search`,
    `utils/merge.py:check_user_merge_permissions_direct`,
    `utils/creation.py:edit_role` inline gate. See Chunk 11.7 scope.
- **B' sites** (dispatch correctly today but flow Group/BaseGroup instances) → **Chunk 11.8**:
  - §3.2 dictionary.py REST role-mgmt by name → 11.8 BASEGROUP_NAMES_REVERSE
  - §3.5 `AddUserToBasegroup` GraphQL → 11.8 same
  - §3.6 minor merge.py BaseGroup lookups → 11.8 direct dispatch
  - §3.7 `utils/creation.py:edit_role` write portion → 11.8 signature change
  - **Plus**: `views/v2/userrequests.py` `state_group`/`approve_group` lookups (181, 192, 200, 208), organization.py per-basegroup iteration (178-184, 192-199), Item-14 handler post-cutover dual-write removal + Alembic B. See Chunk 11.8 scope.
- **Bucket C** (out of Keto-transition scope; comment-out + NIE) → **stays in Chunk 12**:
  - §3.4 `views/v2/sync.py` (4 sites) — desktop-sync export/import. User decision 2026-04-25: out of Keto-transition scope; if revived, refactored as a separate feature.
  - Legacy `acl.check()` + `acl.groupfinder()` + `acl_by_groups()` / `acl_by_groups_single_id()` / `acl_by_subject_override()` in models.py + the model `__acl__` getter properties at models.py:2454, 2467, 2479, 2592, 2611. Audit pending — likely unused per user; deletion in 12 if confirmed.

The §3 enumeration below is preserved as historical record for the
inventory it captured + because Chunk 12 still references its
patterns as the "what must NOT remain" check before alembic-drop.

##### §3.1 Role-iteration via `DBSession.query(Group).filter_by(id=role_id)` pattern

The `grant.additional_metadata['roles']` JSON column stores `Group.id` UUIDs. Accepting-a-user-request flows iterate those roles and add the user to each corresponding Group. Post-Chunk-12 there is no Group table — the stored Group.id UUIDs become meaningless. **Requires data migration of `grant.additional_metadata['roles']` storage** from `[Group.id, ...]` format to `[(namespace, action, subject_id), ...]` or equivalent triples.

Sites:
- `views/v2/userrequests.py:152` — `grant_permission` request accept: iterates `grant.additional_metadata['roles']` → `DBSession.query(Group).filter_by(id=role).one()` → `add_user_to_group(user, group)`
- `views/v2/userrequests.py:229, 234` — `participate_dict` / `add_dict_to_grant` variants: same pattern
- `views/v2/userrequests.py:411, 416` — `participate_org` variants: same pattern
- `views/v2/userrequests.py:181, 192, 200, 208` — `state_group` / `approve_group` lookups via `DBSession.query(Group).join(BaseGroup).filter(...)` — related, but query by (subject, action, subject_object_id, subject_client_id) — migrate to Keto lookup via `keto_client.check()` / `list_permissions_on_object_dispatch()`
- `schema/gql_userrequest.py:183, 251` — same role-iteration pattern at the GraphQL layer

##### §3.2 Role-management add/delete by role-name in REST dictionary endpoint

Looks up BaseGroup by human-readable role name (e.g. "Can edit dictionary options") to resolve to (subject, action) for the grant/revoke. Needs a **reverse `BASEGROUP_NAMES` lookup** (name → (subject, action)) and then grant/revoke via dispatch.

Sites:
- `views/v2/dictionary.py:872, 913, 980, 1026` — 4 sites in `edit_dictionary_roles` + `edit_perspective_roles` POST handlers

##### §3.3 Request-driven Group construction by caller-supplied `req['id']`

`views/v2/views.py:985-994` — endpoint accepts `{'id': <group_uuid>, 'base_group_id': N, 'subject_client_id': X, 'subject_object_id': Y, 'users': [uid, ...]}` and constructs `Group(id=req['id'], ...)` if not already present. Post-Chunk-12 there's no Group table to insert into. The endpoint's external contract needs a different shape — probably `(namespace, action, subject_id, users)` — and the body replaced with per-user `grant_dispatch` calls. **API shape change**; may need FE coordination.

##### §3.4 Group enumeration in sync endpoints

`views/v2/sync.py` has four sites that enumerate all Groups (`DBSession.query(Group).all()` / `DBSession.query(Group).filter_by(id=entry).first()`) — part of the desktop-sync export/import flows. Post-Chunk-12 these fail. **The sync export format** (which includes Group identifiers) needs redesign to use Keto tuples or an equivalent post-Chunk-12 identity. May be non-trivial depending on what the desktop client expects.

Sites:
- `views/v2/sync.py:107` — group enumeration in export
- `views/v2/sync.py:375` — same
- `views/v2/sync.py:492` — group enumeration in import-apply
- `views/v2/sync.py:504` — Group lookup by id in sync reconciliation

##### §3.5 Admin wildcard grant via AddUserToBasegroup GraphQL mutation

`schema/gql_basegroup.py:121` — `AddUserToBasegroup.mutate` looks up `BaseGroup` by name (via the `basegroup_name` kwarg). Straightforward refactor: use `BASEGROUP_NAMES` reverse lookup to get (subject, action), then `grant_keto(user, subject, action, subject_override=True)` directly. Small surface change, no API impact (the mutation still takes `basegroup_name` as input; just the lookup mechanism changes).

##### §3.6 Merge.py minor basegroup lookups

Three sites that query BaseGroup by (subject, action) for specific role operations:
- `views/v2/merge.py:148` — `(subject='merge', action='create')` lookup for merge permission gate
- `views/v2/merge.py:427, 430` — `(subject='approve_entities', action='create' / 'delete')` lookups for bulk-approve-entities flow

Straightforward: replace `BaseGroup.filter_by(...)` with just passing `(subject, action)` pair to dispatch helpers directly (once they're Keto-only).

##### §3.7 Edit-role helper in utils/creation.py

`utils/creation.py:edit_role` (around line 930-990) — generic helper that takes a basegroup_id and iterates to grant/revoke. Queries BaseGroup by id. Post-Chunk-12 needs rework or replacement. Chunk 11.5-refactored `schema/query.py:add_roles_bulk` already uses a list of basegroup_ids derived from DICTIONARY_DEFAULTS/PERSPECTIVE_DEFAULTS + ROLE_CATALOG — the IDs are keto-agnostic (just numeric role identifiers), but `edit_role` still does a DB lookup internally that breaks.

Site:
- `utils/creation.py:965-985` (approximate) — `edit_role` body with `DBSession.query(BaseGroup).filter_by(id=...)` / similar.

##### §3.8 Aggregate Chunk 12 code-cleanup estimate

Roughly:
- §3.1 role-iteration data migration: ~2 hours (data-migration code + callsite refactor across 10+ sites) — biggest single piece of work
- §3.2 role-mgmt reverse lookup: ~30 min (4 sites + reverse dict)
- §3.3 sync API shape: depends on FE coordination; ~1-4 hours
- §3.4 views.py req-driven create: ~30 min (if FE can be coordinated; may be dead code)
- §3.5 AddUserToBasegroup: ~15 min
- §3.6 merge minor lookups: ~15 min
- §3.7 edit_role helper: ~1 hour
- Plus: models.py class deletions, import cleanup grep pass, initializedb.py seed removal, alembic drop validation

Total estimate for Chunk 12 code-side: **~6-10 hours of careful work + test cycle**. Majority is §3.1 (data migration for `grant.additional_metadata['roles']`).

#### Alembic drop

Move the drafted migration from `drafts/` to `versions/`:

```bash
mv lingvodoc/alembic/versions/drafts/k4t0_drop_legacy_perm.py lingvodoc/alembic/versions/
```

Verify chain: `alembic heads` should show `k4t0dr0plegacy` as head. `alembic upgrade head` drops the 4 tables.

Post-drop verification:

```sql
\dt basegroup              -- should be absent
\dt "group"                -- should be absent
\dt user_to_group_association  -- should be absent
\dt organization_to_group_association  -- should be absent
```

#### Backup cron addition

Server-side, outside the repo. Add to the existing nightly dump script:

```bash
TS=$(date +%Y%m%d-%H%M%S)
pg_dump lingvodoc | xz -9 > /backup/lingvodoc-${TS}.sql.xz
pg_dump keto | xz -9 > /backup/keto-${TS}.sql.xz   # ← new line
```

Both dumps share timestamp → paired restore. Retention: whatever policy governs `lingvodoc-*.sql.xz` applies to `keto-*.sql.xz` the same way (same mtime-based cleanup or counted retention).

Verify next-night run produces both files at same timestamp + both are non-empty + xz-valid.

#### Restore runbook self-smoke

Exercise `reference/restore_from_backup.md`'s procedure end-to-end on exp stack:

1. Dump both `lingvodoc_exp` + `keto_exp` with matching timestamp.
2. Artificially introduce the "dump-window drift" cases the runbook expects:
   - Create a dictionary + grant a user permission on it (creates paired SQL row + Keto tuple).
   - Delete a different dictionary (eager Keto delete fires — should remove Keto tuple; SQL row soft-deletes).
3. Take a second pair of dumps capturing the post-drift state.
4. Walk through restore procedure steps 1-7 using the dumps:
   - Stop services → restore main DB → restore Keto → start Keto → run reconciliation → start app → smoke verification.
5. Confirm:
   - Reconcile step drops the expected orphan(s) for the "dictionary created between dumps" case — expected count matches drift-introduced count.
   - The "dictionary deleted between dumps" case leaves no residue in either store post-reconcile.
   - Permission checks post-restore work (one known Published perspective anonymous-view check; one admin-authenticated GraphQL query).
6. Document the smoke run's output in `plans/2026_04_14_keto_permissions/chunk_12/self_smoke.md` for the audit trail.

Acceptance gate: smoke completes without errors; observed reconcile counts match predicted from step 2's drift injection.

#### Sequencing within Chunk 12

Updated 2026-04-25 to reflect 11.7 + 11.8 prerequisites + bucket-C deletion scope.

```
  Prerequisites:
    Chunks 10 + 11.5 + 11.7 + 11.8 all complete
    Production on Keto, clean for bake-in period (≥7 days)
    Final grep sweep (per Chunk 11.8 acceptance) clean — only bucket-C
      + permissions.py _direct + models.py + excluded scripts referencing
      legacy symbols

  Execution order (single commit or tightly-coupled sequence):
    1. Bucket-C deletions + Chunk-11.9 follow-ups:
       a. Comment out sync.py code referencing legacy permission models;
          `raise NotImplementedError("sync.py is out of Keto-transition
          scope; if desktop-sync is revived, refactor as separate feature")`
          in functions/methods that lost code.
       b. Unwire `groupfinder` from auth-policy callback in
          `__init__.py:1017` (change `callback=groupfinder` → `callback=None`
          OR a trivial Admin-only callback). Then delete `groupfinder` in
          acl.py. Verify post-unwire that REST routes with `permission='X'`
          decorators still resolve correctly (Chunk 11.9 made the principal
          set output of groupfinder mostly unused, so unwiring is safe).
       c. Delete legacy `acl.check()` function (confirmed dead-code by 2026-04-25
          audit; see rationale.md "Item 2 audit findings" section).
       d. Delete `acl_by_groups`, `acl_by_groups_single_id`, `acl_by_subject_override`
          from models.py — they are now in permissions.py per Chunk 11.9 (or
          their backwards-compat shims in models.py if 11.9 chose that path).
          Mixin classes (`ACLMixin`, `SimpleAclMixin`, `NoIdAclMixin`) and
          their dependent Acl factory classes can be deleted IFF Pyramid's
          traversal-ACL system is also stripped (otherwise they remain as
          factory factories — see Chunk 11.9 Open Question 5). Decide at
          execution time.
    2. Land code-side cleanup (permissions.py _direct/_shadow deletion,
       models.py BaseGroup/Group/user_to_group_association deletion,
       widespread import cleanup grep pass, initializedb.py legacy seed
       removal).
    3. Verify tests + smoke still pass (G + H + E + I from keto_verify,
       now against post-cleanup code).
    4. Land alembic drop migration (move from drafts/ to versions/;
       `alembic upgrade head`).
    5. Verify post-drop state (tables absent; app starts; smoke passes).
    6. Land backup cron on server (human op, outside repo).
    7. Run restore runbook self-smoke on exp stack.
    8. Mark Chunk 12 ✅ in plan + acceptance; plan close-out begins.
```

Rollback: see Chunk 10's config-flag rollback (flip `[keto] enabled = false`). Chunk 12's alembic drop is NOT cleanly rollbackable once tables are gone — data is lost. The ability to revert is effectively gated on Chunk 10's rollback path being usable; Chunk 12 is the point-of-no-return.
