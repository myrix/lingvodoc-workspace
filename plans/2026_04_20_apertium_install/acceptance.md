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
