# Test-stability — prior-art research

Point-in-time snapshot of findings from a broad web-research pass on chromedriver flakiness in long Selenium runs, conducted 2026-04-21 in parallel with Chunk 3's full-suite repro loop. Referenced from [plan.md](plan.md) §Chunk 4 and [rationale.md](rationale.md).

Content below is the synthesis that came back from a thorough research agent given our exact symptom + ruled-out-causes brief (see §Research brief). Preserved verbatim so future sessions can audit both the answer and the question.

---

## Research brief (context given to the agent)

- **Stack:** Selenium 4.15.2 Python bindings, chromedriver 147.0.7727.101, Chrome 147.0.7727.101 (matched versions), all headless, Ubuntu 24.04 in Docker dev container.
- **Test harness:** nose1 ~397 tests / 88 files; **shared chromedriver session per file** via `setup_module`/`teardown_module`; not per-test isolation.
- **Chrome flags:** `--disable-gpu --disable-notifications --window-size=1920x1080 --enable-precise-memory-info --no-sandbox --ignore-certificate-errors --headless --lang=en`. Note legacy `--headless` (not `--headless=new`).
- **Full-suite wall time:** ~2–3 hours.
- **Symptom:** urllib3 `MaxRetryError` ("Connection refused") against chromedriver's local HTTP port mid-run. All remaining tests in the offending file cascade-fail; next file starts clean on a fresh driver. Different file hit each run; ~±20 test variance between runs.
- **Ruled out:** /dev/shm (4GB headroom), RAM (100GB+ free), zombies (init: true landed, was 2200+, now ~5), OOM (no dmesg hits).
- **Ruled out (this session):** isolated 3-file loop × 20 iterations on the 3 historically-cascaded files reproduced ZERO cascades — so it's not a single-file property; emerges from cumulative long-run state.

## Source-level interpretation of the symptom

The HTTP port going **flat-out refused** (not timeout, not 500) means **chromedriver binary itself exited** — this is distinct from "Chrome renderer crashed inside a still-running chromedriver session." All hypothesis prioritisation below is organised around this.

---

## 1. Known-issue matches (ranked by fit 1-5)

| # | Issue | Status | Fit |
|---|---|---|---|
| A | **SeleniumHQ/selenium #15632** — zombie Chrome children after `driver.quit()` in containerised env; eventually "user data directory is already in use" | Closed as dup of #15634; init/PID-1 reaping helps | **5** — matches our zombie history + per-file driver pattern almost exactly. Even with tini, residual races possible. |
| B | **SeleniumHQ/selenium #5758 / #2859** — chromedriver didn't support keep-alive; non-keep-alive clients exhaust ephemeral ports over long runs | Fixed; Python 4.x sends keep-alive by default; port-pressure still reported in edge cases | **4** — even with keep-alive defaults, a single socket-per-command path anywhere reintroduces it. Worth `ss -s` snapshots during a run. |
| C | **SeleniumHQ/selenium #14078 / #13348 / #13185** — "disconnected: not connected to DevTools" mid-run; legacy `--headless` + background tab discard / renderer OOM | Mostly env-specific, partially mitigated in Chrome 122+ | **4** — our legacy `--headless` is a smoking gun (see §2). |
| D | **SeleniumHQ/selenium #15327 / #15450 / #15806** — `session not created: user data directory is already in use` after mid-run failures leave `SingletonLock`  | Open; Chrome 129+ tightened user-data-dir validation | **3** — we use per-file drivers, but Chrome 147's stricter singleton check may catch a leftover lock from a prior file. Grep chromedriver.log for `SingletonLock`. |
| E | **Chrome blog "Removing --headless=old from Chrome"** — old headless removed in M132. In 132+ `--headless` silently maps to `--headless=new`; legacy mode's renderer bugs were never backported | Infra change | **4** — we're on 147 still passing bare `--headless` (effectively `=new` but without explicit opt-in; getting the new-mode quirks). |
| F | **crbug.com/361615573 / puppeteer #6286** — `/tmp/.org.chromium.*` and `/tmp/.com.google.Chrome.*` accumulate; deleted-but-held FDs | Open | **3** — 2–3h may be short for disk-fill, but FD accumulation plausible. |
| G | **SeleniumBase #2944, undetected-chromedriver #1923** — same MaxRetryError symptom, traced to chromedriver binary crash, not a Selenium bug | Varies | **4** — confirms the class: the error is downstream of chromedriver exiting. |

## 2. Fixes people report worked (with applicability)

| Fix | Applicability | Notes |
|---|---|---|
| `--headless=new` explicit | **High** | Legacy headless in Chrome ≥132 is gone; bare `--headless` remaps already but explicit new is what stability work since 2024 targets. Cheap; should be first change. |
| `--disable-dev-shm-usage` | **Low-Medium** | We have 4GB /dev/shm headroom — canonical reason absent. Cargo-cult in our situation. |
| Per-test driver | **Medium** | Hides the problem by resetting cumulative state every ~1min. Adds ~1-2s/test on 397 tests (~10min overhead). Mitigation, not fix. |
| `--no-sandbox` | Neutral | Already have it; required when running as root in Docker. |
| `--single-process` | **Anti** | Known to cause `disconnected: not connected to DevTools` with new headless (#14078). **Do not add.** |
| chromedriver `--readable-timeout`, `--verbose`, `--log-path` | **Medium** | `--verbose --log-path` is how we capture crash signature (already done in our Chunk 2). |
| `pkill -f chrome` between files | **Low** | Masks leaks; doesn't diagnose. Belt-and-suspenders after `driver.quit()` if needed, but if you need it you have a leak. |
| Xvfb instead of headless | **Medium** | Several 2-4h CI suites migrated to Xvfb after hitting exactly our pattern. Worth A/B if §3 log dive inconclusive. |
| Bump Chrome minor | **Low-Medium** | 147.0.7727.101 was a security rollup — no stability-cascade-shaped fixes in changelog. Try 146 or CfT 148 only after log evidence. |

## 3. Log signatures to grep for (when cascade captured)

Given our `DEBUG_WEBDRIVER=1` flag writes chromedriver verbose + Chrome `--v=1` logs, grep the cascade-iteration artifacts for these patterns:

- `unknown error: DevToolsActivePort file doesn't exist` → Chrome died during startup. **Not our pattern** (we get through setup).
- `chrome not reachable` / `no such window: target window already closed` → Chrome subprocess died but chromedriver survived — we'd see 500s, not connection refused. **Not our pattern.**
- `disconnected: not connected to DevTools` / `disconnected: unable to connect to renderer` → DevTools WebSocket dropped; usually renderer OOM inside Chrome's own memory ceiling (not cgroup). Followed by chromedriver returning 500 briefly before exiting.
- **`Failed to create a ProcessSingleton` / `The profile appears to be in use`** → stale `SingletonLock` from prior driver; current launch fails → chromedriver exits → MaxRetryError on *next* command. **High fit with our "new file cascades" pattern.**
- `Check failed:` / `Fatal error in` / `Received signal 11 SEGV_*` in chrome_debug.log → native crash; file a CfT bug.
- `[ERROR]: ... Cannot assign requested address` / `bind: address already in use` in chromedriver.log → ephemeral port exhaustion; confirm via `ss`/`netstat`.
- `IO error` / `Too many open files` → FD leak (inotify instances, shm FDs); check `ls /proc/$CD_PID/fd | wc -l` across a run.
- In chromedriver.log, **sudden absence** of subsequent `[INFO]: [sessionId]` lines after a normal command, with NO error line before process exit, is the chromedriver-died signature — correlate against its exit status.

## 4. Anti-patterns / red herrings (do NOT do)

- Blindly adding `--disable-dev-shm-usage` when /dev/shm is fine. Slows tests, zero benefit.
- **Upgrading Selenium Python bindings to 4.16+ expecting a fix.** 4.16 introduced DevTools changes that broke cases 4.15 handled (#14078, #13446). 4.15.2 is a reasonable pin; don't chase.
- Adding `--single-process`. Actively harmful with new headless.
- Increasing `command_executor` timeout. Doesn't help when the socket is refused — nothing to time out against.
- Switching to undetected-chromedriver / selenium-wire / seleniumbase. Adds variables; zero evidence any fix cumulative-state cascades (they have own long-run issues).
- `pkill -f chrome` as the "fix." Teardown hygiene improvement, not a cure.
- Raising `--shm-size`. We're not shm-starved.

## 5. Deep-cut ideas worth trying

1. **FD counter in a sidecar**: `ls /proc/<chromedriver-pid>/fd | wc -l` every 30s to a file. FD leaks from CDP websockets are a known long-run failure mode and match "unreproducible in short loops."
2. **Socket state sampling**: `ss -tan state time-wait | wc -l` + `ss -tan state close-wait | wc -l` every 30s. If TIME_WAIT climbs into thousands, we're hitting #5758-class port pressure even with keep-alive (retries/pool churn). Fix: `net.ipv4.tcp_tw_reuse=1` in container sysctls, OR constrain urllib3 pool size.
3. **`strace -f -e trace=process -p <chromedriver-pid>`** attached at run start, to a ring buffer. When it dies you'll have the signal/exit code. `SIGCHLD` loop → zombie-child accounting. `SIGABRT` + Chromium `Check failed:` → renderer protocol bug. Plain `exit_group(0)` with no error → self-quit on internal assertion.
4. **Unique `--user-data-dir=/tmp/chrome-<uuid>` per driver + explicit `shutil.rmtree` in `teardown_module`**. Chrome 131+ tightened user-data-dir validation; if any file-scoped driver leaves `SingletonLock` behind and the next file hits the same default profile, launch fails → chromedriver exits. **Single most likely explanation for "cascades only in long runs, fresh driver recovers, 3-file loop doesn't repro"** — with 88 files the birthday-paradox surface for profile collision is MUCH bigger than 3 files × 20.
5. **AppArmor / seccomp kills**: Ubuntu 24.04 has AppArmor profiles for chrome-like binaries that can randomly kill a process in a container lacking the right unconfined flag. Check `dmesg` for `audit`, `apparmor`, `seccomp` DENIED lines, not just OOM.
6. **Pin `urllib3<2.0` if on 2.x.** Selenium 4.15.2 + urllib3 2.x had a reported pool-close regression where one failed command can poison the pool and make *subsequent* commands show Connection refused even when the port is fine. Cheap test.
7. **`--crash-dumps-dir=/tmp/crashes`** in Chrome args: Chromium writes a minidump `.dmp` on native crash even in headless; look up crash signature against crbug.com.
8. **Try CfT `chrome-headless-shell`** (the resurrected old-headless) — lighter process tree; used by some teams that hit exactly this cascade problem as the final fix.

## TL;DR next-action ranking (cheapest first)

1. Keep `--verbose --log-path` chromedriver + Chrome `--enable-logging=stderr --v=1 --crash-dumps-dir=/tmp/crashes`. (We have `--verbose --log-path` already from Chunk 2; add `--crash-dumps-dir` for Chunk 5.)
2. Sample FDs + sockets every 30s in a sidecar during the next full-suite run.
3. Grep resulting logs for §3 signatures — **especially `ProcessSingleton`, `Cannot assign requested address`, `Check failed:`, `Received signal`**.
4. If ProcessSingleton → unique `--user-data-dir` per driver (deep cut #4).
5. If socket-pressure → `tcp_tw_reuse` + urllib3 audit (deep cut #2/#6).
6. If native crashes → try `--headless=new` explicitly, then chrome-headless-shell, then bisect 146 ↔ 147 ↔ 148.
7. Only after all above, per-test driver isolation as mitigation.

---

## Sources (as supplied by the research agent 2026-04-21)

- [SeleniumHQ/selenium #15632 — Zombie Chrome children after driver.quit()](https://github.com/SeleniumHQ/selenium/issues/15632)
- [SeleniumHQ/selenium #5758 — Should use HTTP keep alive to avoid port exhaustion](https://github.com/SeleniumHQ/selenium/issues/5758)
- [SeleniumHQ/selenium #2859 — Chromedriver does not support keep-alive connections](https://github.com/SeleniumHQ/selenium/issues/2859)
- [SeleniumHQ/selenium #14078 — disconnected: not connected to DevTools](https://github.com/SeleniumHQ/selenium/issues/14078)
- [SeleniumHQ/selenium #13348 — disconnected: not connected to DevTools](https://github.com/SeleniumHQ/selenium/issues/13348)
- [SeleniumHQ/selenium #13185 — "not connected to DevTools"](https://github.com/SeleniumHQ/selenium/issues/13185)
- [SeleniumHQ/selenium #15327 — User data directory is already in use](https://github.com/SeleniumHQ/selenium/issues/15327)
- [SeleniumHQ/selenium #15450 — user data directory is already in use](https://github.com/SeleniumHQ/selenium/issues/15450)
- [SeleniumHQ/selenium #15806 — custom user data directory breakage](https://github.com/SeleniumHQ/selenium/issues/15806)
- [SeleniumHQ/selenium #11985 — Chromedriver not reachable](https://github.com/SeleniumHQ/selenium/issues/11985)
- [SeleniumHQ/selenium #10974 — Port collision on linux causing chromedriver to crash](https://github.com/SeleniumHQ/selenium/issues/10974)
- [SeleniumHQ/selenium #10831 — Zombie ChromeDriver involving session request queue](https://github.com/SeleniumHQ/selenium/issues/10831)
- [SeleniumHQ/selenium #6826 — Certain exceptions cause WebDriver to become unresponsive](https://github.com/SeleniumHQ/selenium/issues/6826)
- [SeleniumHQ/selenium #8611 — RemoteDisconnected on driver.quit()](https://github.com/SeleniumHQ/selenium/issues/8611)
- [SeleniumBase #2944 — MaxRetryError HTTPConnectionPool](https://github.com/seleniumbase/SeleniumBase/issues/2944)
- [undetected-chromedriver #1923 — Failed to establish connection [WinError 10061]](https://github.com/ultrafunkamsterdam/undetected-chromedriver/issues/1923)
- [undetected-chromedriver #1363 — always zombie process](https://github.com/ultrafunkamsterdam/undetected-chromedriver/issues/1363)
- [Chromium bug 361615573 — disk space fills due to new files in tmp](https://issues.chromium.org/issues/361615573)
- [puppeteer #6286 — browser crashes as .org.chromium.Chromium* deleted files use disk space](https://github.com/puppeteer/puppeteer/issues/6286)
- [Chrome for Developers — Removing --headless=old from Chrome](https://developer.chrome.com/blog/removing-headless-old-from-chrome)
- [Chrome for Developers — Download old Headless as chrome-headless-shell](https://developer.chrome.com/blog/chrome-headless-shell)
- [Chrome 147 release notes](https://developer.chrome.com/release-notes/147)
- [ChromeDriver Logging docs](https://developer.chrome.com/docs/chromedriver/logging)
- [Zombie Drivers and Adding a Container Init Process (Pantazes 2021)](https://gwpantazes.github.io/2021/06/07/zombie-drivers-and-adding-a-container-init-process.html)
- [Navigating ChromeDriver crashes in Kubernetes (Ministry of Testing)](https://www.ministryoftesting.com/articles/navigating-chromedriver-crashes-in-kubernetes-a-tale-of-test-automation-resilience)
- [Chromium docs — linux/zygote.md](https://chromium.googlesource.com/chromium/src/+/HEAD/docs/linux/zygote.md)
- [Chromium discuss — Chrome (headless) process stuck](https://groups.google.com/a/chromium.org/g/chromium-dev/c/XChXdkqc4LY)
- [tini — A tiny but valid init for containers](https://github.com/krallin/tini)
