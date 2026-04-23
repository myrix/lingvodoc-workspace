# Chunk 9.5 — analyzer interpretation workflow

Companion to `analyze_legacy_access_log.py` and the per-run artifacts in
this directory. Documents the discussion that led to the current
interpretation workflow, the auto-tag heuristic, and what to do when the
auto-tag isn't enough.

## Background

The `[keto-9.5]` poison_log captures every SQL statement that mentions a
legacy permission table (`basegroup`, `"group"`, `user_to_group_association`,
`organization_to_group_association`) with a stack trace, plus every direct
`__init__` call on the legacy ORM classes. The analyzer dedupes by caller
frame (the deepest non-framework frame in each trace) and diffs against
the Chunk 7.9 catalog.

The output buckets sites into:
- **EXPECTED sites** — `(basename, symbol)` pair is in 7.9 catalog's
  `### In <file>` tables. Already known; Phase 4a handles the migration.
  Hidden by default; use `--show-expected` to list them.
- **NEW sites** — `(basename, symbol)` pair not in catalog. The actionable
  signal: either Chunk 8/9.3 missed a site, or there's a benign reason
  (the file post-dates 7.9, the access is an autoflush artifact, etc.).

The analyzer additionally hints when a NEW site's file-basename IS in
the catalog but the specific symbol isn't — prints `[file basename in
catalog but symbol X not among cataloged symbols]`. This distinguishes
"file never cataloged" from "file partially cataloged, this symbol
missed".

> **History note** (2026-04-23): the original analyzer filtered by
> basename only — any site in a catalog-known file went to EXPECTED
> regardless of symbol. The 2026-04-23 Chunk 11 shadow window surfaced
> 76 mismatches from `creation.py:create_dbperspective` /
> `create_dbdictionary` — sites whose hits were present in the
> poison_log but hidden by the basename-only filter because
> `creation.py` was cataloged for unrelated symbols (`add_user_to_group`,
> `edit_role`). Filter was tightened to `(file, symbol)` in lingvodoc
> subrepo `5638907e`; catalog amended with the missing writer symbols
> in workspace `6b29755`. Full narrative at
> [../chunk_11/README.md](../chunk_11/README.md).

## The autoflush-attribution problem

Discovered during the pre-Phase-4a analyzer review (2026-04-23). When
SQLAlchemy autoflushes during a session operation, the SQL is emitted
INSIDE a `flush()` / `commit()` / `_autoflush()` call — which can be in
completely unrelated code:

- A cache layer's `DBSession.flush()` after `cache.set(...)` is the
  observed flush trigger, but the actual mutation that staged the
  user_to_group_association change happened earlier in the request.
- A `transaction.manager.commit()` at a transaction boundary commits
  everything pending; the per-row mutations were staged elsewhere.
- An autoflush during `session.query(...).update(...)` (the implicit
  flush before that statement runs) emits SQL for unrelated pending state.

The analyzer's "deepest non-framework caller" heuristic correctly
identifies the closest lingvodoc/* frame in the stack — but for
autoflush-emitted SQL, that frame is the flush trigger, not the actual
SQL-staging mutation. The mutation site has already returned to the
caller and isn't in the stack at SQL execution time.

This is a fundamental limitation of stack-based attribution. It can
only be fixed by hooking SQLAlchemy events earlier in the lifecycle
(at `session.add()` / `session.delete()` / collection-mutation events
rather than at `before_cursor_execute`). That's a bigger undertaking.

## Decision: auto-tag the obvious cases, do the rest manually

Considered alternatives:

### (1) Build poison_log v2 hooked at SQLAlchemy unit-of-work staging

Cost: ~1-2 days of work; brittle across SQLAlchemy versions; would
require deep familiarity with SA's `dependency.py` and `unitofwork.py`
internals.

Benefit: precise attribution of every staged mutation, no autoflush
artifacts.

Decision: **rejected for now**. The benefit doesn't justify the cost
when (a) the volume of analyzer output is small (≤10 NEW sites per
run typically), and (b) human interpretation is still required even
with precise attribution (each site needs "is this already covered?
is it noise? does it use a Chunk-8 helper?" judgment).

### (2) Improve the existing analyzer to skip flush/commit frames and walk back

Cost: ~30 lines, ~30 min of work; introduces another heuristic that
might walk back too far (skipping into framework code) or not far
enough (stopping at another flush trigger).

Benefit: would auto-attribute autoflush emissions to a deeper
lingvodoc/* frame.

Decision: **rejected**. The "next deeper lingvodoc frame" isn't
necessarily the actual mutation site either — it might be another
intermediate function. The deeper-walk heuristic is just trading one
attribution error for another.

### (3) Auto-tag obvious noise, do the rest manually  ← chosen

Cost: ~10 lines, 10 min; no semantic interpretation, just a hint based
on "what's at this source line".

Benefit: when a site's `file:line` is literally `DBSession.flush()` or
`transaction.manager.commit()`, the analyzer prints `[likely autoflush
noise: source line is \`...\`]`. The human reading the report sees the
hint and discounts that site without chasing it.

Implementation: `autoflush_noise_tag(file_path, line_no)` reads the
source line via `linecache.getline()` and matches against a small set
of regex patterns (`DBSession.flush(`, `.flush()`, `transaction.manager.commit(`,
etc.). Returns a tag string or None. Called from `emit_site` and
prepended to the per-site output.

### (4) Pure manual inspection, no automation

Cost: 0 (status quo).

Benefit: forces full attention on each NEW site; no false confidence
from a heuristic.

Decision: **rejected** in favor of (3) — minimal cost to add a hint
that catches the common case; manual inspection still required for
ambiguous sites; option (4) is the fallback when the auto-tag misses.

## Operating workflow

When `analyze_legacy_access_log.py` produces output, walk the NEW-file
section:

1. **Site has `[likely autoflush noise: ...]` tag** → discount as
   autoflush artifact. The actual mutation site is upstream in the
   request and is either (a) already covered by Chunk-8 helpers or
   (b) a real miss that another site in the same run would surface
   directly. No action needed for THIS site.

2. **Site is in `permissions.py`** → expected helper SQL emission
   (the dual-write helper itself reads/writes legacy tables; will
   continue to until Chunk 12 drops them). No action needed.

3. **Site is in any other NEW file with no auto-tag** → manual
   inspection required:
   - `grep -B 0 -A 100 "\[keto-9.5\] sql=<distinguishing snippet>" /tmp/<pserve-log>`
   - Read the deepest 5-10 frames before the framework chain
   - Classify: real write/read site → migrate; autoflush trigger the
     auto-tag missed → consider extending `AUTOFLUSH_NOISE_PATTERNS`;
     known site at a different line number → harmless drift.

4. **Document the per-run classification** in the chunk_9_5 directory
   (in the README, or in a per-run subdirectory if multiple runs
   accumulate). Future runs should be diffable against past
   classifications.

## When to revisit the heuristic

Trigger conditions for reconsidering automation level:

- A run produces >20 NEW sites and most are autoflush noise the auto-tag
  doesn't catch → extend `AUTOFLUSH_NOISE_PATTERNS`.
- A run produces a real bug that the auto-tag classified as noise
  (false negative on a non-flush call) → revisit pattern set; possibly
  switch to "tag but still flag" instead of "tag and trust".
- Multiple runs surface the same un-handled-noise pattern → time to
  build poison_log v2 (option 1 above).

Until any of those: simple beats clever. The current setup catches the
~80% case automatically, the human handles the rest in minutes per run.

## Pre-Phase-4a baseline run (2026-04-23) — example application

5 NEW sites observed. Auto-tag classification:

| Site | Tag | Manual classification | Action |
|---|---|---|---|
| `cache/through/cache.py:195` | ✓ autoflush noise | confirmed (line 195 = `DBSession.flush()`) | none — autoflush trigger |
| `gql_convert_dictionary.py:301` | ✓ autoflush noise | confirmed (line 301 = `transaction.manager.commit()`) | none — commit trigger |
| `permissions.py:251` | (no tag) | helper's own INSERT (dual-write design) | none — expected |
| `permissions.py:268` | (no tag) | same | none — expected |
| `permissions.py:278` | (no tag) | helper's `if user not in group.users` SELECT | none — expected |

**Net actionable findings: zero.** Workflow caught all 5 sites correctly
between auto-tag (2) and manual inspection of `permissions.py` (3).
Time spent on manual classification: ~5 minutes total.
