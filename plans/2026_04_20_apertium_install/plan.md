# Apertium install

**Concise, actionable plan. For tradeoffs and decision rationale, see [rationale.md](rationale.md). Verification records: [acceptance.md](acceptance.md).**

**Chunk status convention** (three states):

- `(draft)` suffix → chunk is under discussion; design may still change.
- no marker → finalized in plan, not yet executed AND verified.
- `✅` suffix → executed AND its acceptance bar exercised; verification recorded in acceptance.md.

## Context

Lingvodoc's backend invokes Apertium morphological-analysis parsers via `os.system('apertium -d /opt/apertium/apertium-<lang> ...')`. Currently the container has neither the `apertium` binary nor the `/opt/apertium/` data tree, so `test_parser_*` tests in the Selenium suite time out. Baseline 2 of the test-suite revival (see [../2026_04_20_test_suite_revival/acceptance.md](../2026_04_20_test_suite_revival/acceptance.md) "Baseline 2") shows ~28 parser-test failures traceable to this gap.

Apertium is also a general dev capability: the host-style dev flow in [`reference/dev_mode_host.md`](../../reference/dev_mode_host.md) depends on it for any parser work. Bringing it into the container matches host behaviour and unblocks both test revival and future parser development.

Existing artifact: `lingvodoc/aux_scripts/apertium_install.sh` — host install script; takes positional `<install_dir>` (required), plus optional trailing positional parser names. Extend it rather than replacing, and keep a single code path for host + container.

## Scope

- **In:** Extend `apertium_install.sh` with optional `--prefix` flag. Install apt-level base deps via Dockerfile. Auto-install all 16 parsers via hash-gated init recipe to a named-volume-backed `/opt/apertium`. Host-doc update. Smoke + parser-subset verification.
- **Out:** Porting to non-Apertium tools. Modifying the backend's `os.system` apertium invocation. Host apt-repo changes (host setup stays separately documented).

## Design decisions

- **Data path only.** Backend invokes `apertium -d /opt/apertium/apertium-<lang>` — the `-d` flag tells apertium to read dictionaries/transducers/rules from that directory, bypassing `/usr/local/share/apertium/` (the default `make install` destination). In-container `make install` artifacts are vestigial for backend correctness; we route them to `~/.local/` via `--prefix` so `/usr/local/bin/` stays clean. See [rationale.md §data-path-is-all-that-matters](rationale.md#data-path-is-all-that-matters).
- **Named volume** `lingvodoc-apertium:/opt/apertium`. Per-parser binaries + data; ~GB. Persists across image rebuilds. Same pattern as `lingvodoc-home-cache`, `lingvodoc-home-local`. Not a bind-mount because Linux ELF binaries + macOS portability.
- **Full 16-parser list** (unchanged from `apertium_install.sh`'s current default): kaz, tat, rus, kaz-rus, tat-rus, sah, bak, tat-bak, tyv, eng, hye, krc, krl, jpn, jpn-eng, jpn_yypy22.

---

## Chunk 1: `--prefix` flag on apertium_install.sh ✅

**File:** `lingvodoc/aux_scripts/apertium_install.sh` (existing; extend in place).

**Interface** (flags first, POSIX-style):

```
apertium_install.sh [--prefix <dir>] <install_dir> [parser1 parser2 ...]
```

- `--prefix <dir>` (optional). Default `/usr/local` — preserves existing host behaviour. In the container we'll invoke with `--prefix=$HOME/.local`.
- `<install_dir>` (positional, required) — directory that receives the cloned + built parser trees. For us: `/opt/apertium`.
- Trailing parser names (optional). If absent, install all 16 from the hardcoded default list.

**Implementation shape:**

```bash
PREFIX=/usr/local
while [[ "${1:-}" == --* ]]; do
    case "$1" in
        --prefix) PREFIX="$2"; shift 2 ;;
        --prefix=*) PREFIX="${1#*=}"; shift ;;
        *) echo "unknown flag: $1"; exit 1 ;;
    esac
done

# ... existing $1 validation for install_dir ...
INSTALL_DIR="$1"; shift
if [ $# -gt 0 ]; then PARSER_LIST=("$@"); else PARSER_LIST=( ...default 16... ); fi

# ... existing apt repo + base-dep install unchanged ...

for PARSER_NAME in "${PARSER_LIST[@]}"; do
    # ... existing clone/pull logic ...
    pushd "$INSTALL_DIR/$PARSER_NAME" \
        && ./autogen.sh \
        && ./configure --prefix="$PREFIX" \
        && make \
        && make install \
        && popd
done
```

### Acceptance

- Host-side (sanity): `apertium_install.sh /opt/apertium apertium-kaz` still works; default `/usr/local` prefix behaviour unchanged.
- `apertium_install.sh --prefix=$HOME/.local /opt/apertium apertium-kaz` (container): succeeds.
- `/opt/apertium/apertium-kaz/` contains built data files after run (`.bin`, `.hfst` or similar).
- `$HOME/.local/bin/` has the per-parser driver; `/usr/local/bin/` unchanged.

---

## Chunk 2: Dockerfile apt-level base deps ✅

**File:** `.devcontainer/Dockerfile`.

**Adds** (new `RUN` block before the `COPY init.d/` blocks):

- Apertium nightly apt repo: `curl -sS https://apertium.projectjj.com/apt/install-nightly.sh | bash`.
- Base packages: `lttoolbox apertium-all-dev apertium-lex-tools apertium-separable hfst libhfst-dev cg3 cg3-dev autoconf libfoma0`.
- `locale-gen en_US.UTF-8 && update-locale` (script's original preamble).

These packages change rarely — cheap to bake in; saves ~2 min on every fresh attach.

### Acceptance

- After rebuild: `apertium --version` prints a version inside container.
- `which apertium` → `/usr/bin/apertium`.
- `dpkg -l | grep apertium-all-dev` shows the package installed.

---

## Chunk 3: Init recipe + compose volume ✅

**New file:** `.devcontainer/50-lingvodoc-apertium.sh`.

**Hash-gated.** Hash = (parser-list hash) + (recipe-version string). Sentinel at `/opt/apertium/.install_hash`. On hash match → `exit 0` fast. On mismatch or first run:

```bash
/home/myrix/claude-code/lingvodoc/workspace/lingvodoc/aux_scripts/apertium_install.sh \
    --prefix=$HOME/.local \
    /opt/apertium
# No trailing parser names → installs the default 16.
```

Always `exit 0` (non-zero exit from init.d recipe blocks init-services.sh and container entry).

**Compose changes** (`.devcontainer/docker-compose.yml`):

- Add `lingvodoc-apertium:/opt/apertium` to the `claude` service's `volumes:` list.
- Declare `lingvodoc-apertium:` in the top-level `volumes:` block.

**Dockerfile:**

- `COPY 50-lingvodoc-apertium.sh /usr/local/bin/init.d/50-lingvodoc-apertium.sh`
- `RUN chmod +x /usr/local/bin/init.d/50-lingvodoc-apertium.sh`

### Acceptance

- **First container-up:** recipe runs, clones + builds all 16 parsers. Expect ~30–60 min wall. `/opt/apertium/.install_hash` written. `/opt/apertium/` has 16 `apertium-*` subdirs, each with built data files.
- `$HOME/.local/bin/` contains per-parser drivers; `/usr/local/bin/` has no `apertium-<lang>-*` binaries (prefix isolation confirmed).
- **Second container-up** (same compose, same parser list): recipe is sub-second no-op.

---

## Chunk 4: Host docs ✅

**File:** `reference/dev_mode_host.md` — append a new "Apertium install (host)" subsection.

**Contents:** example invocation `apertium_install.sh /opt/apertium`; note timing (~30–60 min first time); note `--prefix` flag is available and optional (default `/usr/local`); cross-link to this plan for the container side.

### Acceptance

- Subsection present, text consistent with the script's final interface after Chunk 1 lands.

---

## Chunk 5: Container smoke ✅

**Goal:** catch catastrophic install issues before committing ~20–30 min to Chunk 6.

Two checks inside the container:

1. **Standalone apertium:** `echo 'тест' | apertium -d /opt/apertium/apertium-kaz` (or similar small input per the parser's expected format). Expect morphological output (tokens with `^...$` markers).
2. **Single Selenium parser test:** `nosetests tests/test_parser_kaz.py:<one_test>` via the same HEADLESS/PORTAL_SERVER_URL/SELENIUM_BROWSER envs as revival Chunk 5. Expect it to pass (or at minimum, not fail with a parser-not-found TimeoutException).

Fast: ~1 min total.

### Acceptance

- Step 1: apertium emits tokenised morphological output.
- Step 2: chosen parser test passes end-to-end.

---

## Chunk 6: Full parser-test subset run (background) ✅

**Goal:** confirm apertium install works for all 16 languages end-to-end through Selenium, not just the Kaz spot-check.

**Invocation** (launched in background, concurrent with revival Chunk 7 inspection phase):

```bash
cd lingvodoc-tests/frontend
HEADLESS=1 PORTAL_SERVER_URL=http://localhost:3200 SELENIUM_BROWSER=chrome \
  /home/myrix/.local/lingvodoc-tests-venv/bin/nosetests \
  --nocapture --nologcapture --with-xunit \
  --xunit-file=/tmp/apertium-parser-results.xml \
  tests/test_parser_*.py
```

Estimate: 52 parser tests × ~24s avg ≈ **20–30 min**.

**Archive:** `/tmp/apertium-parser-results.xml` → `plans/2026_04_20_test_suite_revival/baselines/apertium-parser-results.xml` (keeps all baselines co-located).

**Concurrency rule:** do NOT run any other nosetests during Chunk 6 — shared `:3200` / `:6543` / DB state. Revival Chunk 7's inspection phase is inspection-only during this window; validation runs wait for Chunk 6 to complete.

### Acceptance

- xunit produced and archived.
- Pass/fail counts + classification recorded in [acceptance.md](acceptance.md).
- Expected: ≥90% of parser tests pass. Any unexpected failures investigated (missing parser data, language-specific quirk, fresh apertium install flake, etc.).

---

## Files added by this plan

In **workspace repo:**
- `.devcontainer/50-lingvodoc-apertium.sh` (Chunk 3)
- `plans/2026_04_20_apertium_install/{plan.md, rationale.md, acceptance.md}`

## Files modified by this plan

In **workspace repo:**
- `.devcontainer/Dockerfile` — base apt deps + COPY of new recipe (Chunks 2, 3)
- `.devcontainer/docker-compose.yml` — `lingvodoc-apertium` volume mount + declaration (Chunk 3)
- `reference/dev_mode_host.md` — apertium install section (Chunk 4)

In **lingvodoc repo:**
- `lingvodoc/aux_scripts/apertium_install.sh` — extend with `--prefix` flag (Chunk 1)
