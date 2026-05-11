# Rationale — per-deployment dev password

## Context

`reference/dev_mode_host.md` "Test users — password reset" prescribes
per-deployment password generation: `secrets.token_urlsafe(16)` →
`bcrypt.encrypt()` → `UPDATE passhash` → store plaintext in
`~/dev-notes.txt` or a password manager. Explicit: "**Never** in a
file under a git working tree, even gitignored — accidental
`git add -A` can stage it."

In practice, two places deviate:

1. `.devcontainer/init-lingvodoc.sh:77` bakes a committed bcrypt hash
   into `lingvodoc_template` for users 1/5/141. The script comment
   claims this is "documented in reference/dev_mode_host.md" — it
   isn't; that doc describes per-deployment generation, not a
   shared committed hash.
2. `lingvodoc-tests/frontend/config/config.py:31` carries the matching
   plaintext `G59TVXu2unvbtg` as the default fallback for
   `PASSWORD_DICT`. So both halves of the credential are committed.

The deviation grew organically: tests need a known password to log in
during selenium runs; the init recipe bakes it in for clone-and-go
ergonomics. Each layer is reasonable in isolation; together they
violate the documented practice.

## Why fix

- **Strict security hygiene**: per-deployment unique credentials are
  better than committed shared ones, even when the deployment is
  dev-only. Different dev environments having identical credentials
  is a documented anti-pattern (and a real cross-environment leak
  vector if a snapshot or backup escapes).
- **Documentation truthfulness**: comments that point at docs they
  contradict erode trust in both. Either the doc or the script needs
  to change; the doc's guidance is the right one to keep.
- **Listing examples incentivizes reuse**: even calling out the
  literal `G59TVXu2unvbtg` in any reference page would push
  adopters to copy it into their environment, defeating per-deployment
  uniqueness. Better to leave only the procedure, not the value.

## Why bake into the seeded template (not just live `lingvodoc`)

The init recipe runs on container seed; `lingvodoc_template` snapshot
is taken inside the same one-shot block. If we set the passhash on
live `lingvodoc` AFTER the template snapshot, every clone of the
template (including `iterative-launch`'s per-stack DBs) would come up
with the OLD hash and need a manual passhash UPDATE per clone.

Baking before the snapshot means every clone is immediately
authenticatable with the same per-deployment password — same ergonomics
the current shared-hash design provides, just with a different (random)
hash baked.

## Why all users (not just 1/5/141)

The current init recipe targets only `modis` (uid 1), `julianor` (uid
5), `test` (uid 141) — the three users referenced in test fixtures.

Argument for expanding to all users:

- **Convenience**: log-in-as-anyone is useful for testing user-isolation
  bugs, permission edge cases, or behaviors that depend on a specific
  user's data shape (e.g. "this dictionary's owner is user 412 — let me
  log in as them and see what they see").
- **Uniformity**: easier to reason about ("every user has the dev
  password") than the carve-out ("these 3 users do").
- **Reset robustness**: if a future test or fixture references a fourth
  user, no init-script edit needed.

Argument against (the trade-off):

- **Wider surface if container leaks**: every account in the dev
  container's DB becomes accessible with one password. The dev DB is
  cloned from a prod-derived dump (sensitive data already), so the
  marginal risk increase is real but not the dominant concern.
- **Mitigated by per-deployment randomness**: a leaked dev container
  exposes 798 accounts in THAT container only, with a password that
  doesn't open any other deployment.

Decision: **all users**. Convenience outweighs the surface increase
given the dev-only context and the per-deployment randomness mitigation.
This decision should be re-visited if the dev container ever becomes
network-exposed.

## File location: `~/.local/lingvodoc-dev-password`

Considered alternatives:

- `~/dev-notes.txt` (per dev_mode_host.md retention guidance):
  free-form notes file; overwriting it programmatically would clobber
  user notes. Rejected.
- `/var/lib/postgresql/.lingvodoc_dev_password` alongside the seed
  sentinel: paired lifecycle (wipe pgdata → file gone too). But
  postgres-owned; iterative-launch (running as myrix) would need
  sudo to read it. Friction. Rejected.
- `~/.local/lingvodoc-dev-password` (chosen): under named volume
  `~/.local/` per workspace conventions; myrix-owned, no-sudo read;
  re-generated on each seed-sentinel re-trigger so file ↔ template
  hash are always in sync.

Format: single-line plaintext, no trailing newline, chmod 600.
Consumers parse it raw.

## Lifecycle invariant

The file and the seeded template's bcrypt hash are paired by
construction: both are written inside the seed-block (sentinel-gated,
one-time). On re-seed (sentinel removed), both are re-generated
together. There is no path where the file says one password and the
template hash represents another.

If the user deliberately wants a fresh password (e.g., suspect leak):
remove `/var/lib/postgresql/.lingvodoc_seeded` + reattach container.

## Why not just delete the literal in `config.py`

`lingvodoc-tests/frontend/config/config.py:31` is a fallback default
when `PASSWORD_DICT` env isn't set. Two options at execution time:

- **Drop the literal**: tests fail loudly when run without env. Forces
  callers to set the env explicitly. Cleaner; catches misconfiguration.
- **Replace with placeholder** (e.g. `"unconfigured-password"`): tests
  fail at login, but with a less-informative error.

Decision pending; lean toward option 1 (drop the literal). Defers to
plan execution.

## What this plan does NOT do

- Doesn't touch production credentials (init recipe is dev-only;
  comment confirms "Production deploys never use this template").
- Doesn't introduce password-rotation policy. Re-generation is
  manually triggered (drop sentinel + reattach).
- Doesn't change the bcrypt cost factor (`$12$`) or the underlying
  hashing call site in the backend.
- Doesn't address the dump-data sensitivity question — that's a
  separate concern about `data/*.sql.xz`.

## Dependencies / risks

- **Venv ordering**: the init recipe needs the lingvodoc venv (for
  `passlib.hash.bcrypt.encrypt`). Currently venv is set up by a
  recipe that runs before this script in normal init order
  (40-lingvodoc-venv.sh, planned per init-lingvodoc.sh comments;
  in this container the venv exists already). Guard added: skip
  password bake if venv missing (templates still get created;
  re-seed picks up password later when venv is up).
- **iterative-launch dependency**: the test runner needs to read the
  file before launching nosetests. If the file is missing
  (e.g. someone re-seeded with venv broken), tests should fail at
  startup with a clear error rather than silently use the old
  fallback literal.
- **Cross-repo commit coordination**: workspace + lingvodoc-tests
  changes need to land together (or the iterative is broken in
  between). Per `project_coordinated_deploys.md` memory, coordinated
  multi-repo deploys are routine here; treat as zero-cost.
