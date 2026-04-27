# Methodology — static analysis on every edit in dynamic-binding languages

Decision narrative for the methodology around static analysis when
editing Python (or other dynamic-binding) code, captured 2026-04-26
after the Chunk 12 amendment-01 incident. Per
`feedback_decision_documentation.md`, decisions involving back-and-
forth + alternatives + tradeoffs deserve full documentation.

Note: this decision evolved over several reframings during the
discussion. The narrative below shows the evolution explicitly because
each reframing was load-bearing.

## Context

During Chunk 12 (final Keto migration cleanup), I ran a bulk regex
across 14 schema files to strip `BaseGroup as dbBaseGroup` from import
blocks. The bulk strip succeeded as intended for 14 files. In one of
them — `lingvodoc/schema/query.py` — three resolver bodies still called
`DBSession.query(dbBaseGroup)`. The module imported cleanly (Python
defers name resolution to call time for function bodies), pserve booted
clean, and my targeted GraphQL smoke happened to hit only `/all_locales`
(no resolver that touched the buggy code path).

The bug surfaced 110 minutes later as 199/397 tests passing in the
final-verification iterative — a 74-test regression vs the 273 baseline.
Triage took another 30 minutes. Fix (amendment 01, commit `d8917a4a`)
was 35 lines edited across 3 sites in one file.

Total preventable cost: ~2.5 hours of wall clock + the cognitive
overhead of investigating an apparently-broad regression that turned
out to be one bug class in one file.

## Evolution of the framing (3 reframings)

### Reframing 1 — initial: post-commit safety net

Built `~/.claude/_local_/bin/post-import-cleanup-check`, which parses git diffs to find
removed imports per file and greps the post-commit file for body refs.
Tested against the buggy commit `8d7c1247` — flagged all 3 sites in
<2 sec. **Scope**: import-removal-induced bugs only; runs after commit.

### Reframing 2 — broaden timing + tool

User reframing: "shouldn't this be the standard methodology, not just
a patch? When we refactor by removing an import in a dynamic-binding
language, we should grep for the removed name and decide for each
occurrence." Plus: "are there linters that catch this kind of bug?"

Demonstrated pyflakes catches all 3 sites instantly with `pip install
pyflakes` + 1-second invocation. **Scope still narrow** (import-removal
only); but tool changed from custom-built to standard linter, and
timing moved from post-commit to pre-commit.

### Reframing 3 — broaden scope to ANY edit

User reframing: "could this instead be a general thing, not necessary
about the import removal? e.g. a principle, when changing files with
dynamic-binding language code, use the appropriate static analysis
tool to catch possible things; possible things are at least dangling
references from missing imports, and, perhaps for Python specifically,
non-module-level imports?"

Crucial insight: pyflakes catches multiple bug classes (undefined
names, unused imports, redefined imports, etc.) — not just the
import-removal failure mode. Cost is constant (<1 sec per file)
whether the edit was import-related or not. Discipline of "run
pyflakes on every edited Python file before commit" is simpler than
"run after specific operation X".

Demonstrated: pyflakes against current `permissions.py` (post my
Chunk 12 rewrite) flagged 2 unused-import bugs (`Organization`,
`ALL_PERMISSIONS`) — different bug class than dbBaseGroup, same
preventable-for-free outcome.

**This is the framing that landed**: pyflakes (or equivalent)
on every edit, regardless of whether the edit touched imports.

## Alternatives weighed

### Alternative A: post-commit retroactive audit only

(My initial framing.)

- Pros: catches bugs after they're committed but before downstream
  damage (e.g. wasted iterative). Custom tool can be tailored to the
  specific format of git diffs + import statements. Gives source-of-
  removal context (which import line removed `dbBaseGroup`) that
  static analysis doesn't.
- Cons: post-commit by construction. If a tool is "run before the
  next iterative" rather than "run before commit", several lower-
  cost-of-fixing windows pass first (commit, push, pull-request
  review, merge). Each missed window adds friction to fix.
- Verdict: **useful as one layer**, NOT as the primary safety net.

### Alternative B: pre-commit static analysis (pyflakes / pylint / ruff / mypy)

- Pros: catches `undefined name 'X'` deterministically. <1 sec per
  file. Zero config (pyflakes specifically). Industry-standard
  approach. Catches body-imports too (which the regex-based custom
  tool can't reliably parse). Generalizes to any Python project.
  Available for other dynamic-binding langs too (rubocop / eslint /
  luacheck).
- Cons: needs to be installed per venv. If not run, doesn't help.
  Doesn't tell you WHICH import removal caused the now-undefined name
  (just that the name is undefined). Doesn't catch some related
  classes (deleted-table runtime errors, dispatch routing bugs).
- Verdict: **the right primary tool** for the bug class. Cost is one
  pip install + the discipline to run it.

### Alternative C: edit-time manual grep discipline

- Pros: language-agnostic. Free (no tool install). Builds awareness.
  Catches body-imports that automated tools miss if they're scattered.
- Cons: human-fallible. Easy to forget under time pressure or in
  a multi-file bulk pass. Not deterministic.
- Verdict: **necessary as a backstop** to (B), since (B) won't catch
  bug classes static analysis can't reason about (e.g. `# noqa` lines,
  body-imports referenced via getattr, etc.). But discipline alone
  is insufficient — pyflakes would have caught this case in <1 sec
  while my manual grep didn't catch it.

### Alternative D: per-codepath behavioral smoke

- Pros: catches bug classes static analysis can't (deleted-table
  runtime errors, dispatch routing, runtime config). Validates the
  end-to-end path actually works.
- Cons: requires identifying every affected codepath and curling each
  one. Time-consuming to set up. Easy to under-cover.
- Verdict: **necessary as a final layer** for behavioral correctness
  but inefficient as the primary check for bind-time errors.

## Decision: layered methodology, pyflakes-on-every-edit as primary

| Layer | When | Tool | Catches | Scope |
|---|---|---|---|---|
| 1. Discipline | Edit time | Mental check / manual grep | Backstop for human-reviewable cases | Any edit |
| 2. Static analysis (PRIMARY) | Pre-commit | `pyflakes <file>` per edited Python file | Undefined names + unused imports + redefined imports — deterministic, <1 sec | Any edit |
| 3. Retroactive audit | Pre-iterative or pre-merge | `~/.claude/_local_/bin/post-import-cleanup-check <ref>` | Multi-commit batch sweep with source-of-removal context | Import-removal commits |
| 4. Behavioral smoke | After resolver/handler/dispatch edits | `curl` each affected resolver | Bug classes static analysis can't reason about (dispatch routing, runtime config, deleted SQL tables) | Code-touching-runtime-config edits |

**Primary tool**: pyflakes (layer 2), run on every edited Python file
before commit. The other three are backstops. Pyflakes does the
heaviest lifting at the lowest cost — covers MULTIPLE bug classes (not
just import-removal-induced), and the cost (<1 sec per file) makes it
trivial to run on every edit.

**Custom tool retained**: `~/.claude/_local_/bin/post-import-cleanup-check` (layer 3)
is now narrowly scoped to retroactive audits and multi-commit batch
sweeps. It gives source-of-removal context that pyflakes doesn't (e.g.
"this `dbBaseGroup` was undefined because commit 8d7c1247 removed the
`BaseGroup as dbBaseGroup` import from this file") — useful for
post-mortem analysis but not as a routine pre-commit check.

**Body-level imports as a style concern (Python-specific)**: pyflakes
doesn't flag `def f(): from X import Y` as a style issue. Pylint's
`import-outside-toplevel` rule does, as does ruff's `PLC0415`. Separate
opt-in tool; not part of the pyflakes-on-every-edit baseline. Open
question whether to adopt one of those linters too — see
"Reconsideration triggers" below.

**Memory entries**:
- General principle in global memory:
  `~/.claude/memory/feedback_dynamic_lang_static_analysis.md`
- Lingvodoc-specific tactics (venv pyflakes invocation paths +
  per-resolver smoke list) in project memory:
  `~/.claude/projects/.../feedback_bulk_import_cleanup_two_passes.md`

## Why module-level imports beat body-level imports (related sub-decision)

Body-level imports (`def f(): from X import Y; ...`) make import
removal HARDER:
- Bulk regex strips can't find them (not in a contiguous import block at
  top of file).
- Manual grep can miss them (scattered across many functions).
- They contribute to subtle circular-dep workarounds that are easy to
  inherit without understanding why.

Static analyzers (pyflakes etc.) DO handle body-imports correctly —
they bind/unbind names at the right scope. But the discipline of
import-strip is harder.

**Recommendation**: prefer module-level imports unless you genuinely
need to break a circular import. When you must use a body import, mark
it with `# inline import: <reason>` so future-you (or future-cleanup-
pass) knows why and can decide whether hoisting is safe.

## Reconsideration triggers

Revisit this decision if:

- A future bug surfaces that all four layers missed → identify which
  layer should have caught it, strengthen accordingly.
- Pyflakes proves to have too many false positives in this codebase to
  be useful as a pre-commit gate → switch to ruff (more accurate, also
  fast) or pylint (more comprehensive but slower).
- The custom git-history tool catches something pyflakes missed →
  document the case + decide whether pyflakes can be configured to
  catch it too.
- Static-typed migration (e.g. mypy strict mode adoption) makes
  pre-commit checks redundant for this bug class → custom tool
  becomes obsolete; layers (1)-(2) still apply for other dynamic
  patterns.

## See also

- Worked example with full failure analysis: `chunk_12/inventory.md` +
  the amendment-01 commit `d8917a4a` ("AI: Keto Chunk 12 amendment 01 —
  fix 3 missed dbBaseGroup references in query.py").
- The custom safety-net tool: `~/.claude/_local_/bin/post-import-cleanup-check`.
