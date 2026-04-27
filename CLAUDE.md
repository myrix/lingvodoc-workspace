# Lingvodoc Project

Three repos in this workspace:
- `lingvodoc/` — Python backend (Pyramid framework, PostgreSQL, Redis)
- `lingvodoc-react/` — React frontend
- `lingvodoc-tests/` — Test suite

## Layout
- Working copies:    ~/claude-code/lingvodoc/workspace/<repo>/
- Exchange (backup): ~/claude-code/lingvodoc/exchange/<repo>.git
- Data files (ro):   ~/claude-code/lingvodoc/data/
- Screenshots (ro):  ~/Screenshots/

## Git flow
- Host pushes commits directly into the working copies via push-to-checkout hook (incoming wins).
- Inside the container, work normally and commit. On Claude Code session end, working copies are auto-pushed to the bare exchange repos.
- To pull container work back on the host: `git fetch ~/claude-code/lingvodoc/exchange/lingvodoc.git`

## Services
- PostgreSQL: `psql -U postgres`
- Redis: `redis-cli`

## Test suite iteratives

Long-form selenium iteratives (~110 min) run on aux stacks (`stable`, `exp`) with online regression monitoring. See [`reference/online_iterative_workflow.md`](reference/online_iterative_workflow.md) for the standard `iterative-launch` + `iterative-monitor` + `/loop 4m` recipe. Investigation of regressions always runs on the **main** stack — aux stacks stay free for the iterative.

## Infra cross-mount

The Claude Code infra project is bind-mounted writable at `/home/myrix/claude-code/claude-code/workspace` (+ `exchange`). Edit infra from this container when infra needs adjustment; autonomous infra modification is disallowed by convention.
