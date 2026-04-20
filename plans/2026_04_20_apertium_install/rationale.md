# Apertium install — rationale

Extended reasoning for decisions in [plan.md](plan.md).

## data-path-is-all-that-matters

The backend invokes apertium as:

```python
os.system(f'apertium -d /opt/apertium/apertium-{lang} ...')
```

The `-d <dir>` flag tells the apertium binary to look up its dictionaries, transducers, and rules in that directory — bypassing the default `/usr/local/share/apertium/` lookup path.

This has a specific implication: **per-parser `make install` is vestigial for our backend.** What the backend needs is the built data files (`.bin`, `.hfst`, etc.) in `/opt/apertium/apertium-<lang>/`, which `./configure && make` produces inside the parser source tree. `make install` only copies those files to the prefix — it doesn't transform them.

So why keep `make install` at all?

- **Parity with host install.** Host users may rely on the global `apertium-<lang>` driver scripts in `/usr/local/bin/` for other work. Preserving that keeps the script's external interface consistent across host and container.
- **`--prefix` is the minimum-diff solution.** Adding an optional flag routes those vestigial binaries to `~/.local/bin/` in the container — clean separation without forking install paths.

The alternative (skip `make install` via a `--no-install` flag, or split clone+build and install into separate modes) would be more surgical but forks the code path between host and container. Rejected on maintenance grounds.

## Named volume vs bind-mount of host `/opt/apertium`

Bind-mount was considered since it would mean "host install → container sees immediately." Rejected because:

- **Linux ELF binaries break across host/container libc divergence.** A parser built with the host's linker may have symbol mismatches when executed under the container's `/lib/ld-linux-*`. Even when it works today, any distro upgrade on either side breaks it silently.
- **macOS portability.** If this container ever runs on macOS, binary compat is gone. Container-native build trees side-step the question entirely.
- **Rebuild cost.** Parsers compile ~2–5 min each × 16 = up to ~1h cold. We don't want to re-pay that on every image rebuild. Named volume survives rebuilds cleanly (named-volume first-mount semantics: first mount copies image's empty path; thereafter masks with volume content — we never lose the built tree).
- **No cross-project sharing use case.** Each project's container has its own `/opt/apertium` — no gain from unifying.

Named volume gives: isolated, container-native, persistent, matches existing pattern (`lingvodoc-home-cache`, `lingvodoc-home-local`).

## Hash-gated init recipe

The install is expensive (~30–60 min first time). Running unconditionally on every container start (even as a fast no-op check) is wasteful; checking a hash gate is sub-second.

Hash-gating pattern (same as Chunk 1's `40-lingvodoc-venv.sh` recipe):

1. Compute hash of `(parser list string, recipe version)`.
2. Compare against `/opt/apertium/.install_hash`.
3. Match → `exit 0` fast.
4. Mismatch or missing → run install, update hash.

Recipe version is a hardcoded constant bumped when the install flow changes. This separates "parser list change" from "install mechanism change" — both reasons to re-run. Putting both into the hash input means any change causes a fresh install on next attach.

## Why apt base deps in Dockerfile (not init recipe)

Trade-off: Dockerfile bakes things into the image (rebuild cost + image size), init recipe runs on every first-container-up for that image.

Apertium apt packages (~hundreds of MB: `lttoolbox`, `apertium-all-dev`, `hfst`, `cg3`, etc.) change rarely — Ubuntu repo + Apertium nightly don't ship new releases often.

- **Baked in image:** one-time ~2 min during image build; every fresh attach gains ~2 min.
- **Init recipe:** costs ~2 min on every first-container-up (after image rebuild).

Payback is < 1 container recreation. Image is the right home.

Parser *trees* change occasionally (upstream bugfixes, new releases), are large (~GB), and live on the volume — init recipe is the right home for them.

## Full 16-parser list

Host script's hardcoded default, kept unchanged:

```
apertium-kaz, apertium-tat, apertium-rus, apertium-kaz-rus, apertium-tat-rus,
apertium-sah, apertium-bak, apertium-tat-bak, apertium-tyv, apertium-eng,
apertium-hye, apertium-krc, apertium-krl, apertium-jpn, apertium-jpn-eng,
apertium-jpn_yypy22
```

Kept identical for host/container consistency. Subset selection (e.g. "only install kaz/tat for speed") would diverge container from host and break the "drop-in" invariant of the install script. The user's explicit direction was "full parser list, all 16 of them currently."

## Chunk 6 (parser subset) vs final full baseline

The full pre-Keto baseline is in test-suite revival Chunk 8 — roughly 3h wall-clock. Parser subset alone is ~30 min.

Rationales for a separate Chunk 6:

- **Earlier signal.** If an install flake or parser-specific quirk breaks things, we want to know in 30 min, not 3 hours deep.
- **Parallelisable with xpath-fix inspection.** Parser subset can run in background while revival Chunk 7 inspection phase (no test runs) happens concurrently. A full baseline can't be parallelised with any test-running work.
- **Scope separation.** Chunk 6 proves "apertium install works." Chunk 8 measures "pre-Keto test-suite fingerprint." Different questions, different chunks.
