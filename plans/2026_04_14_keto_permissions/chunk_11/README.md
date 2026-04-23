# Chunk 11 — shadow-window execution (in progress)

Captures the shadow-window iterative runs on exp stack. See
[../plan.md Chunk 11](../plan.md#chunk-11-shadow-mode--reconciliation-script)
for chunk design + acceptance bars; reconcile-side work is already ✅ and
recorded in [../acceptance.md](../acceptance.md#chunk-11--reconcile--check_shadow--reconcile-bar-).

## Attempts

| Attempt | Task id | Start (UTC) | End (UTC) | Result |
|---|---|---|---|---|
| #1 | `bv1h39csw` | 2026-04-23 15:13 | killed 15:18 | Killed after ~5 min — minor intermediate activity between paired reset and iterative launch (signin probe + GraphQL reads) violated the "reset immediately before launch" rule; restarted cleanly |
| #2 | `bg6ibksam` | 2026-04-23 15:18 | 17:14 | Ran to completion. 397 tests → **269 passed** (within ±20 flake band vs stable 273). **76 `[keto-shadow] mismatch` entries** surfaced. Full mismatch log: [`bg6ibksam_mismatches.log`](bg6ibksam_mismatches.log). |
| #3 | `bnwqwkvb2` | 2026-04-23 17:39 | (in flight) | Re-run after Chunk 8 amendment (`620a1075`) + analyzer fix (`5638907e`). Expected: zero mismatches. |

## Attempt #2 — findings

All 76 mismatches share a single signature:

- **Direction**: 100% `direct=True keto=False` (SQL says allow, Keto says deny).
- **Subject scope**: objects with `client_id` in the 11829-11842+ range — test-suite-created during this run.
- **User**: `user_id=5` (julianor, the test suite's primary actor).
- **Namespace × action breakdown**:

| Namespace × action | Count |
|---|---:|
| `lexical_entries_and_entities#view` | 37 |
| `perspective#edit` | 17 |
| `lexical_entries_and_entities#create` | 14 |
| `dictionary#delete` | 5 |
| `lexical_entries_and_entities#delete` | 2 |
| `dictionary#edit` | 1 |

### Root cause

`lingvodoc/utils/creation.py`:

- `create_dbperspective` (line 195-202): seeds default perspective roles by constructing a new `Group` for each `BaseGroup.filter_by(perspective_default=True)` and assigning users via `new_group.users = uniq_list(...)` — direct SQLAlchemy M2M collection assignment.
- `create_dbdictionary` (line 245-250): same shape for `dictionary_default` basegroups.

Both writes populate `user_to_group_association` on the SQL side via
SQLAlchemy autoflush but **never invoke the dual-write helper chain**
(`grant_user_permission` → `_keto_write_tuples_safe` → Keto). So Keto
tuples for these auto-grants never exist; any later permission check
on the created object via `check_keto` returns False.

### Why Chunk 8 didn't catch it

Chunk 8 covered the **explicit-grant paths** (`add_dictionary_roles`,
`add_perspective_roles`, etc.) — the user-facing mutations. The
**implicit auto-grant at object-create time** was nested inside
`utils/creation.py`, a file whose name doesn't hint at permissions.
Structural code review focusing on the role-API surface missed it.

### Why Chunk 9.5 didn't catch it (the interesting one)

The Chunk 9.5 poison_log **did** capture the SQL emissions at
`creation.py:196` and `:246` — `grep creation.py` on the
post-Phase-4a pserve log shows hits on those exact lines. But the
analyzer's then-current filter categorized them as **EXPECTED**:

- The analyzer loaded a set of catalog-known file **basenames** from
  `chunk_7_9/catalog.md`.
- `creation.py` was in the catalog — for the symbols `add_user_to_group`
  and `edit_role`.
- Any hit whose frame-file basename was in the catalog got routed to
  EXPECTED (hidden under `--show-expected`), regardless of which
  symbol inside the file actually emitted the SQL.

So `creation.py:create_dbdictionary:246` — a symbol never cataloged —
was suppressed purely because its file-basename shared space with
other cataloged symbols. The signal was present; the filter hid it.

### Fixes

Three commits address the three layers of this finding:

1. **Analyzer fix** (lingvodoc subrepo `5638907e`): change
   `load_catalog_known_files()` → `load_catalog_known_sites()`. Parses
   catalog.md's `### In <file>` subsections + following `| symbol | :line |`
   rows to build a set of `(basename, symbol)` pairs. The filter now
   requires an exact match — a file with some cataloged symbols still
   surfaces its non-cataloged symbols as NEW.

   Re-running the analyzer on the post-Phase-4a pserve log with this
   filter confirms `creation.py:create_dbperspective:196, :202`,
   `create_dbdictionary:246, :252`, + others now surface as NEW. See
   sample output in [`analyzer_rerun_post_fix.txt`](analyzer_rerun_post_fix.txt).

2. **Chunk 8 amendment** (lingvodoc subrepo `620a1075`): rewrite both
   `create_dbperspective` and `create_dbdictionary` to add+flush the
   group first, then loop over unique users calling
   `add_user_to_group(u, new_group)` — the Chunk 8 dual-write wrapper.
   Same pattern already used correctly elsewhere in creation.py
   (`create_dblanguage`, `create_gists_with_atoms`) and in other
   create-path files (`gql_organization.py`, `gql_translationatom.py`,
   `gql_translationgist.py`, `user_and_login.py:new_user`).

3. **Catalog amendment** (workspace `6b29755`): add the four
   creation.py writer functions to the 7.9 catalog's `### In
   lingvodoc/utils/creation.py` table + introduce a "Dynamic findings
   appendix" section at the end of catalog.md for future post-close
   retroactive additions.

### Lesson for the plan

The workflow assumed:

> Catalog (Chunk 7.9, static) ≈ ground truth for "known sites";
> poison_log (Chunk 9.5, dynamic) catches things static missed;
> shadow window (Chunk 11) catches semantic drift.

Actual:

> Catalog's coverage is per-symbol, not per-file; a file that has
> SOME cataloged symbols isn't fully audited. The analyzer's
> basename-only filter conflated "file audited" with "all symbols in
> file audited". Shadow window exposed the conflation by finding an
> actual bug the instrumentation had visually "cleared".

The analyzer is now stricter; the catalog appendix captures the
additions. Any future analogous finds should go through the same
surface-via-stricter-analyzer → fix-code → amend-catalog sequence.

## Attempt #3 — expected

Running against lingvodoc tip `620a1075` (Chunk 8 amendment) +
`5638907e` (analyzer filter); paired `lingvodoc_exp` +
`keto_exp` template reset immediately before launch.

Expected result: `[keto-shadow] mismatch` count == 0 across the full
iterative → Chunk 11 shadow acceptance bar ✅.

If zero: update plan.md + acceptance.md with Chunk 11 ✅; proceed to
Chunk 10 cutover per critical sequencing.

If non-zero: classify new mismatches (same shape of analysis as
attempt #2) → additional fixes → re-run → until clean.
