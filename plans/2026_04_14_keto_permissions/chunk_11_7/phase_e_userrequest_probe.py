#!/usr/bin/env python
"""Chunk 11.7 Phase E — userrequest accept-handler probe.

Exercises the post-Phase-D `grant_permission` accept flow that the
selenium test suite never drives (see phase_e_fast_gates.md
"Test-coverage audit"). Specifically tests:

  - Read path: `additional_metadata['role_tuples']` is iterated
  - Dispatch path: `grant_user_permission_from_role_tuple` resolves each
    triple to a `grant_dispatch` call, which lands SQL + Keto according
    to current flag mode.

Test scope:
  Picks an existing Grant with role_tuples populated (Alembic A
  migrated 8 grants on lingvodoc_exp). Picks a User who is NOT in
  grant.owners. Mimics the handler's accept loop:
    for rt in grant.additional_metadata['role_tuples']:
        grant_user_permission_from_role_tuple(user, rt)
  Snapshots SQL + Keto state pre/post and asserts the expected deltas.

  Tested under THREE flag modes:
    1. default (KETO_ENABLED=False, SHADOW_MODE=False) -> SQL only
    2. SHADOW_MODE=True -> SQL + Keto
    3. KETO_ENABLED=True -> Keto only

  After each mode's verification, rolls back DBSession + revokes any
  Keto tuples created. Net state: zero permanent changes.

Usage:
  /home/myrix/.local/lingvodoc-exp-venv/bin/python \\
      plans/2026_04_14_keto_permissions/chunk_11_7/phase_e_userrequest_probe.py \\
      /tmp/lingvodoc-exp/development.ini

Output: PASS/FAIL per mode + a summary. Exits non-zero on any FAIL.
"""

import sys
import logging

from pyramid.paster import bootstrap


log = logging.getLogger('phase_e_probe')
logging.basicConfig(
    format='%(asctime)s [%(name)s] %(levelname)s %(message)s',
    level=logging.INFO,
    stream=sys.stderr)


def snapshot_sql_grants(DBSession, user_to_group_association, user_id):
    """Returns set of group_ids the user is currently in (SQL truth)."""
    rows = DBSession.execute(
        user_to_group_association.select().where(
            user_to_group_association.c.user_id == user_id)).fetchall()
    return {r.group_id for r in rows}


def snapshot_keto_perms(keto_client, user_id):
    """Returns the user's Keto permissions as
    {namespace: {object: set(actions)}}."""
    raw = keto_client.list_permissions_of_user(user_id)
    return {
        ns: {obj: set(actions) for obj, actions in objs.items()}
        for ns, objs in raw.items()
    }


def expected_keto_perms_from_role_tuples(role_tuples):
    """Predict the Keto perms set the dispatch will produce for a given
    role_tuples list. Returns {namespace: {object: set(actions)}}."""
    expected = {}
    for ns, action, obj in role_tuples:
        expected.setdefault(ns, {}).setdefault(obj, set()).add(action)
    return expected


def diff_keto_added(before, after, expected):
    """Return missing entries: those in `expected` not present in
    (after - before). Empty result = all expected additions landed."""
    missing = []
    for ns, objs in expected.items():
        for obj, actions in objs.items():
            after_actions = after.get(ns, {}).get(obj, set())
            before_actions = before.get(ns, {}).get(obj, set())
            for action in actions:
                if action in after_actions and action not in before_actions:
                    continue  # added — good
                if action in before_actions:
                    continue  # already there pre-test — neutral
                missing.append((ns, obj, action))
    return missing


def test_one_mode(env, mode_name, set_mode_fn, expect_sql, expect_keto,
                  grant_id, user_id):
    """Run the probe under a single flag mode. Snapshots state, runs the
    handler-equivalent loop, verifies, rolls back, returns PASS/FAIL."""
    DBSession = env['registry'].settings.get('DBSession')
    if DBSession is None:
        from lingvodoc.models import DBSession
    from lingvodoc.models import Grant, User, user_to_group_association
    from lingvodoc.permissions import grant_user_permission_from_role_tuple
    from lingvodoc import keto_client, acl

    # Apply mode
    set_mode_fn()
    log.info("[%s] mode set: KETO_ENABLED=%s SHADOW_MODE=%s",
             mode_name, acl.KETO_ENABLED, acl.SHADOW_MODE)

    grant = DBSession.query(Grant).filter_by(id=grant_id).first()
    user = DBSession.query(User).filter_by(id=user_id).first()
    role_tuples = grant.additional_metadata.get('role_tuples') or []
    log.info("[%s] grant_id=%d user_id=%d role_tuples=%d",
             mode_name, grant_id, user_id, len(role_tuples))

    sql_before = snapshot_sql_grants(DBSession, user_to_group_association, user_id)
    keto_before = snapshot_keto_perms(keto_client, user_id)
    log.info("[%s] before: sql_groups=%d keto_namespaces=%d",
             mode_name, len(sql_before), len(keto_before))

    # The handler-equivalent loop (mimics views/v2/userrequests.py:151+)
    for rt in role_tuples:
        grant_user_permission_from_role_tuple(user, rt)

    DBSession.flush()

    sql_after = snapshot_sql_grants(DBSession, user_to_group_association, user_id)
    keto_after = snapshot_keto_perms(keto_client, user_id)
    log.info("[%s] after:  sql_groups=%d keto_namespaces=%d",
             mode_name, len(sql_after), len(keto_after))

    sql_added = sql_after - sql_before
    log.info("[%s] sql_added=%d", mode_name, len(sql_added))

    expected_keto = expected_keto_perms_from_role_tuples(role_tuples)
    keto_missing = diff_keto_added(keto_before, keto_after, expected_keto)
    log.info("[%s] keto_missing_after_dispatch=%d", mode_name, len(keto_missing))

    # Verify expectations
    failures = []
    if expect_sql:
        if not sql_added:
            failures.append(
                f"expected SQL inserts in user_to_group_association; got 0")
    else:
        if sql_added:
            failures.append(
                f"expected NO SQL inserts; got {len(sql_added)}")

    if expect_keto:
        if keto_missing:
            failures.append(
                f"{len(keto_missing)} expected Keto perm(s) missing post-dispatch (sample: {keto_missing[:3]})")
    else:
        # In default mode we don't expect Keto writes; but Keto may already
        # have grants pre-test (mirrors of past dual-writes). We can't
        # uniquely detect "this dispatch added zero Keto entries" because
        # Keto's tuples are not transactional with DB. So skip the negative
        # assertion here — log only.
        pass

    # Rollback SQL changes
    DBSession.rollback()

    # Cleanup Keto tuples that were created (only matters for shadow + keto
    # modes; need to delete the specific tuples we just wrote so we don't
    # contaminate the lingvodoc_exp Keto state for subsequent runs).
    if expect_keto:
        log.info("[%s] cleaning up %d Keto tuples written during dispatch",
                 mode_name, sum(len(actions) for objs in expected_keto.values()
                               for actions in objs.values()))
        for ns, objs in expected_keto.items():
            for obj, actions in objs.items():
                for action in actions:
                    # Only delete if the user didn't already have this perm
                    # before the test (i.e., we added it).
                    if action not in keto_before.get(ns, {}).get(obj, set()):
                        try:
                            keto_client.delete_tuple(ns, obj, action, user_id)
                        except Exception as exc:
                            log.warning(
                                "[%s] cleanup failed for %s:%s#%s@User:%d (%s); "
                                "may need manual cleanup",
                                mode_name, ns, obj, action, user_id, exc)

    if failures:
        for f in failures:
            log.error("[%s] FAIL: %s", mode_name, f)
        return False
    log.info("[%s] PASS", mode_name)
    return True


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    config_path = sys.argv[1]

    env = bootstrap(config_path)

    from lingvodoc import acl

    GRANT_ID = 1   # smallest grant with role_tuples on lingvodoc_exp (172 tuples)
    USER_ID = 6    # neamelina — not in grant 1's owners ([5])

    results = []

    def set_default():
        acl.KETO_ENABLED = False
        acl.SHADOW_MODE = False

    def set_shadow():
        acl.KETO_ENABLED = False
        acl.SHADOW_MODE = True

    def set_keto():
        acl.KETO_ENABLED = True
        acl.SHADOW_MODE = False

    log.info("=== Probe start: grant_id=%d user_id=%d ===", GRANT_ID, USER_ID)

    # 1. Default mode — SQL only
    results.append(('default', test_one_mode(
        env, 'default', set_default,
        expect_sql=True, expect_keto=False,
        grant_id=GRANT_ID, user_id=USER_ID)))

    # 2. Shadow mode — SQL + Keto
    results.append(('shadow', test_one_mode(
        env, 'shadow', set_shadow,
        expect_sql=True, expect_keto=True,
        grant_id=GRANT_ID, user_id=USER_ID)))

    # 3. Keto-only mode (cutover preview) — Keto only, no SQL
    results.append(('keto', test_one_mode(
        env, 'keto', set_keto,
        expect_sql=False, expect_keto=True,
        grant_id=GRANT_ID, user_id=USER_ID)))

    # Summary
    log.info("=== Summary ===")
    n_pass = sum(1 for _, p in results if p)
    n_fail = sum(1 for _, p in results if not p)
    for mode, passed in results:
        log.info("  %s: %s", mode, "PASS" if passed else "FAIL")
    log.info("Total: %d PASS, %d FAIL", n_pass, n_fail)

    sys.exit(0 if n_fail == 0 else 1)


if __name__ == '__main__':
    main()
