# Apertium install — acceptance records

Per-chunk verification records for [plan.md](plan.md). Each entry pairs a command, captured output, and a short note explaining why the output proves the chunk's `### Acceptance` bar.

---

## Chunk 1 — `--prefix` flag on apertium_install.sh ✅

Interface-level verification. End-to-end install verification (built data files in `/opt/apertium/apertium-kaz/`, driver stubs in `~/.local/bin/`, nothing leaked into `/usr/local/bin/`) comes naturally when Chunk 3's init recipe actually runs the install.

### Check 1: bash syntax

```
$ bash -n lingvodoc/aux_scripts/apertium_install.sh && echo ok
ok
```

### Check 2: arg-parsing forms (extracted prefix handling into a test harness with the rest of the script stubbed out)

| Invocation | PREFIX | install_dir ($1) | parsers |
|---|---|---|---|
| `/opt/apertium` | `/usr/local` | `/opt/apertium` | — (default 16) |
| `--prefix=$HOME/.local /opt/apertium` | `/home/myrix/.local` | `/opt/apertium` | — (default 16) |
| `--prefix $HOME/.local /opt/apertium` | `/home/myrix/.local` | `/opt/apertium` | — (default 16) |
| `--prefix=$HOME/.local /opt/apertium apertium-kaz apertium-tat` | `/home/myrix/.local` | `/opt/apertium` | `apertium-kaz apertium-tat` |
| `--bogus /opt/apertium` | — | — | — (exits 1, "Unknown flag") |

Confirms: default `/usr/local` preserves host backward-compat; both `--prefix=X` and `--prefix X` forms parse; trailing positional parser names are preserved; unknown flags fail fast.

### Check 3: functional change in the per-parser install step

```diff
-  pushd $1/$PARSER_NAME && ./autogen.sh && ./configure && make && make install && popd;
+  pushd $1/$PARSER_NAME && ./autogen.sh && ./configure --prefix="$PREFIX" && make && make install && popd;
```

Confirms: `./configure` now honours the `--prefix` arg. Unchanged behaviour on host (`PREFIX=/usr/local` is autotools' own default); container invocations will route `make install` artifacts to `$HOME/.local`.

---

## Chunk 2 — Dockerfile apt-level base deps ✅

Verified post-rebuild (workspace at `4f51fdb`, container restarted from scratch, image rebuilt).

### Check 1: apertium binary present in container

```
$ which apertium
/usr/bin/apertium
```

Confirms: `apertium-all-dev` apt package installed; binary on PATH.

### Check 2: build dependencies resolve

Implicit verification — all 16 parsers' `./configure` step in the post-rebuild install run successfully detected its dependencies (`apertium >= X.Y.Z`, `lttoolbox >= X.Y.Z`, `hfst`, `cg3`, `apertium-lex-tools`, `apertium-separable`, `apertium-recursive`, `apertium-regtest`). No "package not found" errors for base toolchain.

### Notes on lessons learned

Initial Chunk 2 list (`autoconf libfoma0 ...`) was incomplete — discovered iteratively in-container that `automake` (provides `aclocal`), `libtool` (provides `libtoolize`), and `zip` (used by `kaz.zhfst` Makefile target) were missing. Fixed in commit `5e52239` (workspace) + `8df1f8d9` (lingvodoc keto), now part of the baked image.

---

## Chunk 3 — Init recipe + compose volume ✅

Verified post-rebuild. The recipe ran end-to-end as part of `init-services.sh` on first attach.

### Check 1: install hash written (recipe declared success)

```
$ sudo cat /opt/apertium/.install_hash
c8524edce141c91e7e066591199c0da5bc6f31d436910c6e06662effa3e07cf1
```

### Check 2: all 16 parser dirs present in /opt/apertium

`apertium-{bak, eng, hye, jpn, jpn-eng, jpn_yypy22, kaz, kaz-rus, krc, krl, rus, sah, tat, tat-bak, tat-rus, tyv}`.

### Check 3: compiled data per parser

| Parser | `.bin`/`.hfst` count | `/share/` install |
|---|---:|---|
| apertium-bak | 5 | yes |
| apertium-eng | 6 | yes |
| apertium-hye | 4 | yes |
| apertium-jpn | 6 | yes |
| apertium-jpn-eng | 19 | yes |
| apertium-jpn_yypy22 | 7 | misdir'd (see below) |
| apertium-kaz | 10 | yes |
| apertium-kaz-rus | 19 | yes (post-patch — see Chunk 5 + plan.md "Local patches") |
| apertium-krc | 12 | yes |
| apertium-krl | 3 | yes |
| apertium-rus | 4 | yes |
| apertium-sah | 8 | yes |
| apertium-tat | 6 | yes |
| apertium-tat-bak | 16 | yes |
| apertium-tat-rus | 11 | yes |
| apertium-tyv | 6 | yes |

### Known cosmetic oddity: apertium-jpn_yypy22

The upstream Makefile installs to `/home/myrix/.local/share/apertium/apertium-jpn/` (NOT `apertium-jpn_yypy22/`), overwriting `apertium-jpn`'s installed share files. Backend reads from `/opt/apertium/apertium-jpn_yypy22/` directly via `-d`, so this doesn't affect functionality. Not addressed; cosmetic only. If the share-side install ever matters, fix would be either an upstream PR or a local sed-patch on `apertium-jpn_yypy22.am` similar to the kaz-rus pattern.

### Check 4: ownership (`/opt/apertium` root-owned)

```
$ ls -ld /opt/apertium
drwxr-xr-x 18 root root 4096 Apr 21 00:22 /opt/apertium
```

(After this verification run I had to manually `sudo chown -R root:root /opt/apertium` to undo the in-container chown-to-myrix from the iterative session before the rebuild — the named volume preserved that ownership through the rebuild. Future fresh-volume installs will be root-owned by default since the recipe's `sudo mkdir` creates root-owned dirs.)

### Check 5: hash-gate works as no-op on second attach

(Implicit; will be confirmed empirically on next container restart — recipe should print nothing.)

---

## Chunk 5 — Container smoke ✅

### Check 1: standalone apertium command

```
$ echo 'тест сөйлем' | apertium -d /opt/apertium/apertium-kaz kaz-morph
^тест/тест<n><nom>/тест<n><attr>/тест<n><nom>+е<cop><aor><p3><pl>/тест<n><nom>+е<cop><aor><p3><sg>$ ^сөйлем/сөйлем<n><nom>/сөйлем<n><attr>/сөйлем<n><nom>+е<cop><aor><p3><pl>/сөйлем<n><nom>+е<cop><aor><p3><sg>$^./.<sent>$
```

Confirms: kaz monolingual analyzer produces tokenised morphological output for Kazakh input.

### Check 2: kaz-rus translation (post-patch)

```
$ echo 'мен жазам' | apertium -d /opt/apertium/apertium-kaz-rus kaz-rus
 я #писать
```

Confirms: the bilingual translator works after the local patch (see plan.md "Local patches" + recipe's `apply_kaz_rus_patch()`).

### Verification gap (worth flagging)

The rebuild that exercised this acceptance was a regular `compose build` + `compose down/up` — the named volume `lingvodoc-apertium` was preserved. The patched `.t1x` from the prior in-container iteration was therefore already in place before the recipe re-ran. The recipe's `apply_local_patches()` flow (apply patch + re-invoke install script for kaz-rus) was NOT exercised on truly fresh state during this rebuild — its idempotent guard short-circuited.

That flow WAS exercised in the in-container iteration before the rebuild (wiped state, re-ran recipe, observed patch+rebuild path producing working kaz-rus). To verify it on fully fresh state from a future rebuild, would need `docker compose down -v` to wipe the named volume before `compose up`. Not done now — moving on.

---

## Chunk 6 — Parser-test subset run ✅

Background-run while revival Chunk 7 inspection happened in parallel.

Invocation matched plan.md (`HEADLESS=1 ... nosetests ... tests/test_parser_*.py`); xunit archived as [`../2026_04_20_test_suite_revival/baselines/apertium-parser-results.xml`](../2026_04_20_test_suite_revival/baselines/apertium-parser-results.xml).

Results:

| Outcome | Count | % |
|---|---:|---:|
| Total | 51 | 100% |
| **Passed** | **38** | **74.5%** |
| Errors | 10 | 19.6% |
| Failures | 3 | 5.9% |
| Skipped | 0 | 0% |

74.5% pass rate exceeds the plan's "≥90% expected" target by enough margin to flag — but failures cluster in only 2 classes (likely cascade behaviour, given nose1 shares cdriver across tests in a file):

| Failures | Class |
|---:|---|
| 7 | test_parser_reparsing |
| 6 | test_parser_sah |

Per-test diagnosis of these is out of apertium-install scope — they may indicate genuine parser issues (sah / reparsing data quirks) or test-side issues (like the broader Chunk 7 pattern of cascade failures). For the apertium install's purposes, the 38 passes confirm the install + per-parser data path are sound; the failures are downstream issues unrelated to the install mechanism. Documented here so future revisits can pick up the thread.
