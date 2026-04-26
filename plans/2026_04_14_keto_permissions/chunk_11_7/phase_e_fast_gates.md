# Chunk 11.7 Phase E — fast/thorough gates

Run 2026-04-26 00:03–00:06 against the exp stack (lingvodoc_exp DB,
keto_exp daemon on 4476/4477) post-Phase-D code (workspace `keto`
branch tip `05473ca9`, exp worktree HEAD `05473ca9`).

Alembic A (`c11745701ab1_grant_role_tuples`) applied to `lingvodoc_exp`
prior to gates: 8 grants migrated, 0 orphans (Pass 1 clean), role_tuples
populated with 9 namespaces present (dictionary, dictionary_role,
dictionary_status, perspective, perspective_role, perspective_status,
lexical_entries_and_entities, approve_entities, merge — matches
DICTIONARY_DEFAULTS + PERSPECTIVE_DEFAULTS).

## Gate results

| Gate | Coverage | Runtime | Result |
|---|---|---|---|
| G — `write_path_check` | 4 single-grant helpers + bulk; SQL+Keto roundtrip | ~1s | **12 passed, 0 failed** |
| H — `schema_health` | per-namespace insert→check→delete→check, 15 namespaces | ~1s | **15 passed, 0 failed** |
| E — `semantic_edge_cases` | anon, Published-perspective, deactivated user, wildcard precedence (9 cases) | ~3s | **9 passed, 0 failed** |
| I-10k — `check_for_user_parity` | random (user, ns, action, subject_id) × 10k through `check_shadow_for_user` | ~64s | **10000 ran, 0 mismatched, 0 raised** |
| D — `user_list_parity` | per-user SQL↔Keto namespace-counts, default 50 sampled users | ~2s | **50 users, 0 divergences** |
| C — `object_list_parity` | per-object SQL↔Keto subject-set parity, 5000 requested (3927 actual after namespace caps) | ~68s | **3927 objects, 0 divergences overall** |

## What this verifies

**Read-side dispatch invariants**: G+H+E+I+D+C cover every check + list
primitive in the dispatch family. Refactor preserves behavior across
all of them.

**Write-path baseline**: G covers the 4 single-grant helpers + bulk.
Doesn't exercise the new `grant_user_permission_from_role_tuple` path
(no test in keto_verify/* targets userrequest accept handlers).

**Bypassed-CHECK sites refactor**: E + I exercise general
`check_dispatch` / `check_dispatch_for_user` paths; the specific
refactored sites in corpus_converter / dialeqt / convert_five_tiers
(Phase A) aren't called from these gates (they're only called from
their respective converter scripts, not from per-checked tests).
Iterative tests would exercise some of them.

**`basic_search` refactor (Phase B)**: not exercised by keto_verify/*
gates. Iterative tests include search-related tests that would cover.

**Item-14 alembic A + handler refactor (Phase D)**: alembic A applied
cleanly with zero orphans. Handler refactor is data-shape-correct (verified
by the role_tuples derivation + spot-check of role_tuple shapes). Behavioral
verification of the accept handler under load = iterative tests.

## What this does NOT verify

- The 2 modified userrequest accept handlers (grant_permission +
  add_dict_to_grant) under realistic GraphQL/REST traffic.
- `basic_search` REST endpoint under realistic queries.
- `lexical_entry` move under realistic load.
- `edit_role` REST endpoint under realistic load.
- The duplicated `check_*_perm` functions in 3 converter scripts —
  only invoked when those scripts run conversions.
- End-to-end iteration pass count vs stable baseline.

These all require the iterative test suite. Two next-step iteratives:
- **Shadow iterative** (~2h) under SHADOW_MODE=true — exercises all
  refactored handlers; should report zero `[keto-shadow]` /
  `[keto-list-shadow]` mismatches; pass count within selenium flake of
  stable baseline (273).
- **Cutover rehearsal iterative** (~2h) under KETO_ENABLED=true — Chunk
  10 cutover preview. Pass count within selenium flake of shadow run.

Both require paired template reset per
`reference/parallel_stack_isolation.md`.

## Live state at end of Phase E gates

- Exp pserve PID 1826679 listening on 6743 (post-Phase-D code; alembic
  A applied; default flag mode SHADOW_MODE=False, KETO_ENABLED=False).
- Main pserve PID 1825121 listening on 6543 (post-Phase-D code; alembic
  A applied to `lingvodoc` DB).
- Stable pserve PID 1077767 listening on 6643 (pre-Keto baseline,
  unchanged).
- DBs: `lingvodoc` and `lingvodoc_exp` both at alembic head
  `c11745701ab1`. `lingvodoc_stable` unchanged.
- Keto daemons: main `keto` on 4466/4467, `keto_exp` on 4476/4477. Both
  running clean.
