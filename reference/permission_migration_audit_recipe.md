# Permission-system migration audit recipe

Generalized methodology for auditing dispatch-bypass risk during a SQL → Keto-style permission-system migration. Extracted from the lingvodoc Keto migration's Chunk 11.7 audit cycle (plans/2026_04_14_keto_permissions/) and the cutover_rehearsal v1 → v2 lessons.

The recipe is reusable for any migration where:

- The old system reads/writes permission state from a set of **legacy SQL tables** (e.g., `BaseGroup`, `Group`, `user_to_group_association`).
- The new system reads/writes the same conceptual data from a **different store** (e.g., Ory Keto, Permify, OpenFGA, or any new SQL schema).
- A **dispatch layer** routes operations between old and new during the transition (`*_direct` / `*_keto` / `*_shadow` / `*_dispatch` quartet pattern).
- A **cutover** flips the dispatch routing from "old or shadow" to "new only".

The audit's job is to find every callsite that bypasses the dispatch layer — i.e., reads or writes the legacy tables directly. Such callsites are silent under SHADOW mode (because the legacy store stays populated by the dispatch's dual-write) but produce wrong answers post-cutover (because the legacy store stops being updated, so reads return stale data and writes go nowhere relevant).

## Why naive audits fail

Three common failure modes from the lingvodoc cycle:

1. **Static catalog focused on named permission helpers** — finds every `check_*_perm()` function, every `add_user_to_group()` caller, every `acl.check()` invocation. Misses **hand-rolled SQL inside mutation bodies** (e.g., `gql_entity.py:CreateEntity` had a `DBSession.query(literal(1)).filter(BaseGroup.subject == ..., user_to_group_association.c.user_id == ...).exists().scalar()` block hand-rolled for performance — no named function to grep for).

2. **Runtime analyzer with auto-tag suppression** — captures every legacy-table SQL hit but auto-tags "expected" patterns as noise. Bypass queries that look like ordinary BaseGroup-join SQL get tagged as expected and silently dropped.

3. **Shadow iterative** — captures DIVERGENCE between dispatch backends but cannot capture BYPASS where the dispatcher is never called. Under SHADOW mode the legacy store stays populated by the `_shadow` dispatcher's dual-write, so a bypass that reads the legacy store directly returns the same answer as the dispatched read. The bug is invisible.

The lingvodoc cycle hit each of these failure modes; cutover_rehearsal v1 surfaced 28 NEW errors driven by 1 missed bypass site (gql_entity.py CreateEntity) plus subsequent expansion found 10 more.

## The corrected recipe

### 1. AST-based import inventory

Walk every `*.py` file in the codebase under audit. For each, parse the AST and extract `from <legacy_models_module> import` statements, capturing **aliases** (`from lingvodoc.models import BaseGroup as dbBaseGroup` → record both names). Per-file inventory of which legacy symbols are imported under which alias.

Why AST and not grep: multi-line imports like
```python
from lingvodoc.models import (
    BaseGroup as dbBaseGroup,
    Client,
    DBSession,
    ...
)
```
are easy to grep wrong. AST gets it right.

Why alias-aware: if a file does `import BaseGroup as dbBaseGroup`, then later usage like `dbBaseGroup.subject == 'X'` won't match a grep for `BaseGroup`. The original lingvodoc 7.9 catalog focused on the original symbol name and missed alias usages.

### 2. Smoking-gun pattern grep

Run a fixed set of regex patterns that catch the most common bypass shapes. The lingvodoc set is 9 patterns; tune for your specific schema.

The patterns aim to catch BOTH:
- Raw SQL on association tables (e.g., `user_to_group_association.c.user_id`)
- ORM-relationship walks that traverse permission-derivation paths (e.g., `Group.users`, `User.groups`, `instance.groups`, `instance.organizations`)
- Filter conditions that target legacy schema columns (e.g., `Group.subject_override`, `BaseGroup.dictionary_default`)
- Lookup-then-walk patterns (e.g., `DBSession.query(Group).filter_by(subject_override=True).first()` followed by iterating `.users`)
- Boolean-context permission tests (e.g., `if user in group.users:`)

Each pattern catches a different bypass shape. The 9-pattern set was settled on after v1+v2 of the lingvodoc audit; the cycle showed each newly-added pattern surfaced fresh sites, until the set saturated (final audit pass: 0 hits in non-excluded code beyond known-and-documented exemptions).

The reusable script for lingvodoc's specific patterns: `lingvodoc/lingvodoc/scripts/keto_verify/bypass_audit.py`. Adapt the `PATTERNS` list for your schema.

### 3. Excluded-paths list

Audit excludes the dispatch primitives themselves + migration tooling + sweep procedures + debug instrumentation. Each excluded file should have a clear documented reason (e.g., `permissions.py` IS the dispatch layer; `migrate_to_keto.py` LEGITIMATELY reads legacy tables to populate the new store; `keto_verify/*` scripts run direct comparison and need to call both backends).

Document known exemptions in non-excluded code separately. As the migration progresses (B' callsite cleanup, Bucket C deletions), the exemption count shrinks toward zero.

### 4. Runtime cross-check (optional but high-value)

Run the audit's STATIC output through a runtime cross-check to catch dynamic imports / conditional imports / getattr-routed access that AST-based parsing wouldn't see.

Two flavors:

**Poison-log style**: instrument the SQL engine + class `__init__` of each legacy table/class. Log every access during a representative test run (full iterative ~110 min). Compare against the AST inventory; new files in the runtime log = candidate misses.

**Rename-gambit style**: subclass the module type for the module that exports legacy symbols; override `__getattribute__` to log every access to a watched symbol. Per-import logging via Python's import system. Restart pserve + run iterative; cross-check against AST inventory.

Lingvodoc cycle did both (poison_log was pre-existing from Chunk 9.5; rename-gambit was newly-built for cutover_rehearsal v2). Both confirmed the AST inventory was complete; rename-gambit was lighter-weight (per-import single-line log entries vs poison_log's full SQL stack traces).

### 5. Cutover-rehearsal as the final empirical test

Even with strong static + runtime cross-checks, run a full cutover rehearsal under "new system only" mode (the equivalent of `KETO_ENABLED=true`). Compare test pass count vs the dual-write baseline. Any regression cluster = a bypass site that all static + runtime checks missed.

The lingvodoc cycle had v1 cutover-rehearsal regression of -21 tests, which drove 5 amendments + an architectural revert. v2 was clean (+4 above baseline within selenium flake), confirming the static+runtime+rehearsal triangulation.

Note: cutover rehearsal under "new system only" requires:
- Paired template-DB reset for repeatable starting state
- Migration from legacy → new run cleanly
- Test suite that exercises a representative fraction of production code paths

## Methodology lessons captured

For future similar migrations:

| Lesson | Rationale |
|---|---|
| Pattern-grep alone is insufficient | Misses hand-rolled SQL that doesn't match named-helper patterns. Need 9+ pattern coverage for high-confidence saturation. |
| Shadow iterative cannot detect bypass | Only detects dispatch-backend disagreement, not dispatch-bypass. Cutover rehearsal is the empirical proof. |
| Use multiple independent methodologies | Static grep + AST inventory + poison_log + rename-gambit + cutover rehearsal — 5 independent signals. If a bypass exists, at least one should catch it. |
| Track DIRECTION-of-mismatch | Under "new system only" mode, `direct=False, new=True` is EXPECTED (new system has post-cutover writes, old doesn't). Only `direct=True, new=False` is a real bug. Procedures designed for dual-write era need a `--mode` flag to flip assertion polarity. |
| Track-and-document expected exemptions | Non-zero hits aren't all bugs. Documenting WHY each surviving hit is allowed turns the audit from a binary pass/fail into a regression-detection tool. |
| Architecture revert is a valid response | When a bypass class is hard to refactor (e.g., 4+ callsites with same pattern), reconsider whether the data should have been migrated at all. Lingvodoc reverted `user_to_organization_association → Keto` after audit surfaced repeated bypasses; eliminated the bypass class structurally. |

## See also

- `plans/2026_04_14_keto_permissions/cutover_rehearsal/audit_completeness.md` — full triangulation writeup with per-pattern hit counts + per-file classification
- `plans/2026_04_14_keto_permissions/cutover_rehearsal/combined_validation_plan.md` — the v2 combined-iterative plan that ran cutover + poison_log + rename-gambit in one ~110 min wall
- `plans/2026_04_14_keto_permissions/cutover_rehearsal/bypass_audit.md` — the original v1 audit doc with per-site classification
- `plans/2026_04_14_keto_permissions/rationale.md` "Why not the rename-Group gambit" — discussion of rename-gambit as audit methodology
- `lingvodoc/scripts/keto_verify/bypass_audit.py` — reusable script implementing the 9-pattern + AST-inventory recipe
- `lingvodoc/scripts/keto_verify/check_for_user_parity.py` — Procedure I with `--mode dual|keto` flag
- `lingvodoc/scripts/keto_verify/write_path_check.py` — Procedure G with `--mode dual|keto` flag
