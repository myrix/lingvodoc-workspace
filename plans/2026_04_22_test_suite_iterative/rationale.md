# Test-suite iterative improvement — rationale

Extended reasoning for [plan.md](plan.md). Kept separate to keep plan.md skimmable.

## Why this is a separate plan from stability

Stability plan ([../2026_04_21_test_stability/](../2026_04_21_test_stability/)) had a defined endpoint: cascade mechanism eliminated, regression bar established. Met. Closing it cleanly is more important than letting it accrete additional work.

Iterative improvement is open-ended by nature. Different rhythm:

- No "all chunks must complete" — each fix-attempt batch can stop independently.
- User check-ins drive cadence, not a goal-state.
- Confidence tags on every fix (A/B/C) reflect that not every change is a sure thing.

Putting these into the stability plan would have muddled its scope and made its closure indeterminate. Sibling plan dirs match the actual workflow.

## Why categorize by isolation behavior first

Categorization is cheap (one isolation run per failing test) and produces strong signal:

- **Isolation-pass tests** are usually NOT broken — they're symptoms of test-suite-level state issues. Fixing the upstream test (or the polluting state) recovers many at once. Cheaper unit-of-work.
- **Isolation-fail with same error** tests are usually targeted — a specific assertion is wrong. Fix-or-defer per case.
- **Different-error-on-isolation** tests are usually flaky. Lower priority to avoid chasing noise.

Without categorization, every failure looks the same and you'd chase fixes test-by-test in baseline order. With categorization, you target high-yield work first.

## Why confidence tags on every fix

The stability investigation showed that fixes can have surprising downstream effects (Chunk 5's aggregate query introduced a latent EpochType NULL-unsafety bug that didn't surface until the final baseline). The lesson: not every fix is a confident fix; tracking "we believe this works" vs "we hope this works" prevents over-confident downstream decisions.

Three-tier scheme borrowed from the user's framing in the stability plan handoff discussion:

- **A: confirmed** — repro before, repro absent after, mechanism understood.
- **B: plausible** — pass-rate improved, mechanism plausible, but didn't bisect.
- **C: speculative** — change applied, may or may not address; left as a seed.

Acceptance gates for each fix-attempt batch include the tag distribution. A batch with 80% A-confirmed is high-quality; one with 80% C-speculative is the iterative plan working as a discovery tool but not a release-blocking source of confidence.

## Why backend fixes ARE in scope here (vs the stability plan's hard scope boundary)

Stability plan had a hard scope boundary at Chunk 6 to prevent indefinite expansion ("conceptual closure of the cascade-class fix"). The iterative plan is exactly where that boundary's deferred items live. So when an N+1 surfaces here, fixing it IS in scope — that's the plan's job.

Specific carry-overs:

- `query.py:8705` sibling parserresult loop (deferred from Chunk 5).
- 3 residual `tsakorpus: exception` lines (different edge case than EpochType — discovered in Chunk 7's final baseline).
- Possible additional N+1s surfaced by isolation-pass categorization (a test failing under load but passing in isolation often points at a slow backend path).

## Why the gunicorn discussion is deferred, not foreclosed

Stability plan's Chunk 5 rationale rejected bumping waitress threads on principle ("the test suite at minimal thread pool acts as a backend-inefficiency detector — masking it would defeat the purpose"). Iterative plan inherits this philosophy by default.

But: if the iterative fixes for the underlying inefficiencies CLOSE the gap (i.e., login-timeout-cascade goes from "1-in-3 runs" to "0-in-many runs"), then stay on waitress. If they don't, gunicorn becomes a real consideration — not as masking but as production-fidelity (Jenkins uses gunicorn-2 per `docker/docker-compose.yml`; see [`reference/jenkins_scripts/`](../../reference/jenkins_scripts/) for the full pipeline including the `pgrep gunicorn` 2400s wait loop).

Decision deferred to: empirical state after several iterative-fix batches.

## Stop criterion

Open-ended by design, but with practical guides:

- **User check-in pause** — explicit pause at any point.
- **Marginal yield** — per-batch yield drops to <2 fix-recoveries per hour-of-investigation. Cue to switch to a different category or pause.
- **Diminishing returns** — when remaining failures are predominantly C-flaky or B-deferred, accept the residual as the new baseline noise floor.

Not aiming for "all green" — aiming for "as green as can be reasonably defended, with documented residual."
