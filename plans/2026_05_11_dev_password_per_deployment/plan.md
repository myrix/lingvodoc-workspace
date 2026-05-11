# Per-deployment dev password — replace committed shared hash

Replace the committed shared dev bcrypt hash in `.devcontainer/init-lingvodoc.sh`
(plaintext `G59TVXu2unvbtg`, baked since the recipe was written) with a
per-deployment randomly-generated password, in line with the guidance in
`reference/dev_mode_host.md` ("Retention: Keep the generated password
somewhere local and uncommitted").

Currently the dev password is committed in two places:
- `.devcontainer/init-lingvodoc.sh:77` — bcrypt hash, applied to users 1/5/141.
- `lingvodoc-tests/frontend/config/config.py:31` — plaintext `G59TVXu2unvbtg`,
  fallback default for `PASSWORD_DICT` env var.

Goal: per-deployment generation + file-persisted plaintext + env-passed
test integration + zero committed credentials.

See `rationale.md` for the why and the all-users trade-off.

## Chunks

### A. Init-recipe generation + bake

- A.1 In `.devcontainer/init-lingvodoc.sh`, before the existing
  test-password reset block: generate a random 22-char URL-safe password
  via the lingvodoc venv's `secrets.token_urlsafe(16)`; bcrypt-hash via
  `passlib.hash.bcrypt.encrypt()` (matches dev_mode_host.md +
  backend's hashing call).
- A.2 Save plaintext to `~/.local/lingvodoc-dev-password` (single line,
  chmod 600). Under the `~/.local/` named volume → persists across
  container restarts; re-generated on each seed-sentinel re-trigger
  (so file ↔ template hash always paired).
- A.3 Replace the committed-hash UPDATE with a dynamic UPDATE that
  applies the generated hash to **all users**, not just 1/5/141 (see
  rationale for the trade-off — log-in-as-anyone convenience vs. wider
  surface).
- A.4 Guard on `[ ! -x "$VENV/bin/python" ]`: skip password gen+bake
  if venv missing, same pattern as the existing alembic-skip. Templates
  still get created (just without the password bake); next re-seed once
  venv is up will pick it up.

### B. Test integration

- B.1 `iterative-launch`: read password from
  `~/.local/lingvodoc-dev-password`; build
  `PASSWORD_DICT="{'modis':'<pwd>','julianor':'<pwd>','test':'<pwd>'}"`;
  add to the env-var line at the nosetests launch (line ~204 of the
  current script).
- B.2 `lingvodoc-tests/frontend/config/config.py`: drop the literal
  `password = "G59TVXu2unvbtg"` (or change to a placeholder that
  guarantees test failure if env isn't set, so a misconfigured run
  fails loudly rather than silently using the old password). Decision
  to make at execution time.

### C. Docs

- C.1 `.devcontainer/init-lingvodoc.sh` comment block: remove the
  misleading "documented in reference/dev_mode_host.md" line; add a
  pointer to the file location and to the new dev_mode_host.md section
  describing the auto-gen flow.
- C.2 `reference/dev_mode_host.md` "Test users — password reset"
  section: rewrite to describe the auto-gen as the default, with the
  manual `secrets.token_urlsafe + bcrypt.encrypt` recipe kept as a
  fallback for "I want to set a different password by hand".

### D. Apply on this dev container + smoke

- D.1 Force a seed re-trigger: stop pserve (if running); remove
  `/var/lib/postgresql/.lingvodoc_seeded`; re-run the init recipe
  (or detach+attach the container). Verify file appears with a fresh
  password; verify `passhash` UPDATE applied to all users; verify
  `lingvodoc_template` and `lingvodoc_empty_template` re-created with
  the new hash baked in.
- D.2 Manual smoke: log in via central frontend with the new password
  as `modis`.
- D.3 Iterative smoke: launch a single short selenium test via
  `iterative-launch exp tests/test_localization.py` (or similar tiny
  test); verify it logs in successfully with the env-passed password.

### E. Cleanup / commit

- E.1 Verify no remaining references to the literal `G59TVXu2unvbtg`
  or the literal hash `tNxWXqi4Puyc...` anywhere in the workspace
  (grep both).
- E.2 Commits split across the three repos as appropriate
  (workspace = init recipe + iterative-launch + docs;
  lingvodoc-tests = config.py).

## Acceptance / outcome

`acceptance.md` per chunk; `outcome.md` only at plan closure.
