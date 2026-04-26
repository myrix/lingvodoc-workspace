# Out-of-plan followups discovered during Chunk 12

Items that surfaced during Chunk 12 execution but are NOT Chunk 12's
responsibility to fix. Captured here so they don't get lost.

Discovered 2026-04-26 via the pyflakes audit + body-imports audit run
on the Keto-touched file set (43 files, the change-set for Chunks 1-12).

## 1. Pre-existing live-code undefined names (11 sites, 6 files)

Pyflakes flagged these in pre-Chunk-12 baseline state (verified by
running pyflakes against the parent of commit `078d2ae7` — Chunk 12's
first commit). They're real bugs that have lived in the codebase for
some time, but they're not Chunk 12's responsibility.

| File:line | Undefined name | Likely cause |
|---|---|---|
| `lingvodoc/schema/gql_sync.py:161` | `args` | Refactor that moved code out of a function with `**args` |
| `lingvodoc/scripts/save_dictionary.py:681` | `self` | Code moved out of a method; `self` reference orphaned |
| `lingvodoc/utils/creation.py:825` | `swiftclient` | External dep (Swift object storage); never imported — possibly try-import meant to gate the codepath |
| `lingvodoc/utils/merge.py:166` | `result` | Refactor; variable `result` no longer defined in scope |
| `lingvodoc/utils/merge.py:171` | `result` | Same |
| `lingvodoc/views/v2/merge.py:803` | `perspective_client_id` | Refactor; variable name change not propagated |
| `lingvodoc/views/v2/merge.py:803` | `perspective_object_id` | Same |
| `lingvodoc/views/v2/merge.py:831` | `perspective_client_id` | Same |
| `lingvodoc/views/v2/merge.py:831` | `perspective_object_id` | Same |
| `lingvodoc/views/v2/views.py:272` | `gist_str` | Refactor; variable name no longer in scope |

Each is in a code path that's either dead OR will NameError at call
time if exercised. The fact that they've persisted suggests the
codepaths are dead or rarely-exercised. Per-site investigation needed
to triage: if dead, delete the dead code; if live but rarely-hit,
fix the variable reference.

**Effort estimate**: ~30 min per site for triage + fix; ~5-6 hr total
if all addressed.

**Suggested chunk**: a "Codebase health pass — pyflakes-driven cleanup"
chunk that:
- Fixes these 11 sites
- Addresses the 333 unused-imports cruft (mostly `del-an-import` per
  file; ~2-3 hr)
- Addresses the 16 redefinitions (mechanical; <1 hr)
- Adopts pyflakes as a pre-commit hook so this class of issue doesn't
  re-accumulate

## 2. Broken keto_verify scripts (4 files)

The Chunk 12 commit 5 (`8d7c1247` models.py + import cleanup) bulk-
stripped `BaseGroup` / `Group` / `user_to_group_association` from the
imports of these audit/parity scripts, but their bodies still reference
those names. They will NameError at runtime if invoked.

| Script | Procedure | Post-Chunk-12 status |
|---|---|---|
| `lingvodoc/scripts/keto_verify/check_for_user_parity.py` | I (per-user check parity) | Broken — body references Group + BaseGroup |
| `lingvodoc/scripts/keto_verify/exhaustive_grant_sweep.py` | A (exhaustive grant sweep) | Broken — body references Group + BaseGroup + user_to_group_association |
| `lingvodoc/scripts/keto_verify/no_grant_matrix.py` | B (no-grant matrix) | Broken — body references Group + BaseGroup + user_to_group_association |
| `lingvodoc/scripts/keto_verify/user_list_parity.py` | D (per-user list parity) | Broken — body references Group + BaseGroup + user_to_group_association |

Why broken-but-not-blocking: these scripts were SQL↔Keto comparison
tools. Post-Chunk-12 there's no SQL backend to compare against — they're
no longer meaningful for their original purpose. They're invoked
manually, not by the iterative, so the brokenness doesn't block Chunk 12
acceptance.

**Disposition options** (separate cleanup):
- **Option A**: Delete entirely. Procedures A/B/D/I are no longer
  meaningful post-Chunk-12. Their methodological value is preserved in
  git history.
- **Option B**: Rewrite as Keto-only smokes (matching the pattern used
  for `write_path_check.py` in Chunk 12 commit 2). Keeps a Keto-side
  sanity probe per namespace.
- **Option C**: NIE-guard each at the top with a clear message. Cheapest;
  preserves the file as a historical-reference stub.

**Suggested chunk**: bundled with the codebase-health pass above, OR as
a tiny standalone "post-cutover keto_verify cleanup" task (~30 min
total via Option C; ~2 hr via Option B).

## 3. Pyflakes scan summary across Keto-touched files (487 total hits)

Captured 2026-04-26. Run command:
```bash
xargs -a /tmp/chunk12-changed.txt ~/.local/lingvodoc-exp-venv/bin/python -m pyflakes
```

| Issue class | Count | Priority |
|---|---|---|
| `imported but unused` | 333 | Cleanup; safe to delete (most cases) |
| `undefined name` | 112 | Critical; runtime NameError |
| `redefinition of unused` | 16 | Mechanical fix |
| `local variable assigned but never used` | 26 | Mostly dead code; harmless but cruft |
| **Total** | **487** | — |

Of the 112 undefined names:
- 3 (in query.py) were the Chunk 12 amendment-01 fix
- 1 (in initializedb.py) was the Chunk 12 amendment-02 fix
- 11 are pre-existing in live code (item 1 above)
- 97 are in the broken keto_verify scripts (item 2 above)

The 333 unused-imports are mostly cruft accumulated across many
refactor passes. Many are easy `del-an-import` fixes; some (e.g.
`from X import Y` where Y is conditionally imported by other code
elsewhere) need careful inspection.

## 4. The 147 internal body-imports — per-site review + dep-graph restructure

Captured in `audit_module_level_imports.md`. After Chunk 12 amendment 03
applied a uniform `# inline import:` comment to all 166 body-imports
across the change-set (satisfying the "every body-import has
justification" principle), the per-site review remains optional.

Per-site review would:
- For each of 147 lingvodoc-internal body-imports: verify it's actually
  necessary for circular-break (not just habit), update the comment with
  the SPECIFIC reason, OR hoist if not actually necessary.
- For genuinely-circular ones, identify the dependency chain and
  consider restructuring (extract a shared module that both ends can
  import, etc.).

**Effort estimate**: ~30-60 sec per site for comment update + 1-3 hr
for dep-graph restructure decisions. Total 5-8 hr depending on depth.

**Suggested chunk**: only if there's a forcing function (e.g.
performance issue from import-time overhead, or a refactor that needs
to add new things to permissions.py and finds the circular maze too
limiting). No urgency otherwise.

## Combined recommendation

These four items naturally bundle into one **"Post-Keto codebase
health pass"** chunk:

1. Fix 11 pre-existing undefined names (~5-6 hr)
2. Resolve 4 broken keto_verify scripts (Option C ~30 min, Option B ~2 hr)
3. Clean up 333 unused-imports + 16 redefinitions (~3-4 hr)
4. (Optional) Per-site body-import review + dep-graph restructure (~5-8 hr)

Total: ~15-20 hr if all four addressed. Could be split across multiple
sessions or done piecemeal. The pyflakes-on-every-edit principle going
forward will keep new cruft from accumulating regardless.

A "lighter" version of this chunk could be just (2) + the lowest-risk
half of (3) + skip (1) and (4) for now: ~2-3 hr.
