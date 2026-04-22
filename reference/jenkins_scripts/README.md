# Jenkins CI shell scripts (historical reference)

Shell scripts from the pre-dev-container Jenkins CI setup at `jenkins.zeus.intra.ispras.ru/job/test_lingvodoc_frontend_copy/`. Last exercised September 2025. Reproduced here verbatim from operator's scratches (with staging credentials redacted — see "Redactions" below) so that workflow decisions in plans can reference actual prior art instead of reasoning from second-hand memory.

## Files

- [`prebuild.sh`](prebuild.sh) — pre-test cleanup: container/volume/image pruning, Chrome process kill, `docker.ini.template` substitution.
- [`test_run.sh`](test_run.sh) — actual test pipeline: dump preparation, frontend-build await, backend build-or-reuse, container bring-up, `postgres:ready` image commit on first run, backend-startup wait, `nosetests3` invocation, result post-processing.

## Redactions

The original `prebuild.sh` hardcodes two staging-environment credentials:

- `[ld_development_access_key]` — originally a staging MinIO access key (starts with `ldstagey`)
- `[ld_development_secret_key]` — the matching secret

Both values are **staging credentials, not development** (the next line of the script sets `[temp_storage_prefix]='staging/'` — same bucket scope). Committed backend files (`development.ini`, `docker.ini.template`, etc.) use these *names* as placeholder strings that Jenkins's `sed` substitution fills in at runtime; the committed files have no real credentials in them.

We replaced the two real values with `<REDACTED_staging_access_key>` / `<REDACTED_staging_secret_key>`. If the actual values are ever needed, they live in the operator's scratch files outside this repo.

## Runtime context the scripts assume

The scripts expect a Jenkins build environment with:

- `$WORKSPACE` — Jenkins job's workspace root (contains `lingvodoc/`, `lingvodoc-react/`, `frontend/` checkouts).
- `$host` — target hostname used for backend prefix + `PORTAL_SERVER_URL`.
- `$dockerhub_login`, `$dockerhub_password` — Docker Hub creds injected from Jenkins credentials store.
- `$github_api_key` — GitHub API token for release-polling.
- `$usr`, `$grp` — Linux user/group for `chown` on the workspace.

None of these are set from our dev container. The scripts are not directly runnable outside Jenkins without adaptation.

## Patterns worth studying

- **`postgres:ready` image bake** (`test_run.sh` lines ~40, ~130–140): first-run populates the DB from dump, then `docker commit postgres postgres:ready` snapshots the container filesystem. Subsequent runs skip the dump entirely. Cache invalidated by `cmp -s $WORKSPACE/latest_dbdump.txt $static_path/latest_dbdump.txt`. Same pattern as a Postgres **template database** (`CREATE DATABASE x TEMPLATE y`) which is the natural non-Docker equivalent for setups already running Postgres directly.
- **Shared-state flushing between runs** (`test_run.sh`): `docker volume prune -f` (prebuild), `docker exec docker_redis_1 redis-cli flushall`, `docker restart ngx`. Each test run starts with fresh volumes + empty Redis + fresh nginx state. Containers other than nginx + redis are fully torn down by prebuild.
- **`gunicorn` vs `pserve`**: the Jenkins stack runs backend via gunicorn (via `docker-compose up -d api`); the wait loop is `pgrep gunicorn | wc -l != 0`, timeout 2400s. Our dev-mode stack runs waitress via `pserve`. Known deliberate divergence; see `plans/2026_04_22_test_suite_iterative/rationale.md` for when gunicorn might matter.
- **Test invocation**: `nosetests3 --nocapture --nologcapture --with-xunit --xunit-file=results_chrome.xml`. Our local runs use `nosetests` (same tool; binary name differs because our tests-venv is Python-3-only, so no disambiguation needed).
- **Result post-processing** (`test_run.sh`): `sed 's/<testcase classname="/\0chrome./g'` prefixes each xunit `classname` with `chrome.` — preserves browser info when merging chrome + firefox xunits (the config predates the single-browser simplification).

## Related plans

- [`plans/2026_04_14_keto_permissions/rationale.md`](../../plans/2026_04_14_keto_permissions/rationale.md) — references the `postgres:ready` pattern in the stable-stack isolation discussion.
- [`plans/2026_04_22_test_suite_iterative/rationale.md`](../../plans/2026_04_22_test_suite_iterative/rationale.md) — cites Jenkins's gunicorn choice in the waitress-vs-gunicorn deferral.

Finished plans that discuss Jenkins but are not updated with pointers here (all chunks `✅`; reference intentionally one-way): `2026_04_20_test_suite_revival/`, `2026_04_21_test_stability/`.
