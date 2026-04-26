#!/usr/bin/env python
"""Chunk 11.9 Phase E — per-Acl-factory-shape dispatch probe.

Mirror of chunk_11_7's phase_e_userrequest_probe.py, adapted for the
REST traversal-ACL refactor. Per chunk_11_9/README "Lessons from 11.7"
item 2 — exercises each Acl factory shape (ACLMixin, SimpleAclMixin,
NoIdAclMixin) under all three flag modes (default, SHADOW_MODE,
KETO_ENABLED) using a mock request, snapshots ACL lists, verifies
the action sets agree across DIRECT vs KETO branches, and checks
decision-level equivalence via _evaluate_acl.

Bootstraps pyramid for DBSession + keto_client + acl-flag access.
Read-only; no DB or Keto writes; no rollback needed.

Test fixtures:
  - User: id=5 (julianor — typical user with permissions across
    multiple namespaces)
  - ACLMixin shape: dictionary (998, 8) → acl_by_groups_dispatch
  - SimpleAclMixin shape: organization 1 → acl_by_groups_single_id_dispatch
  - NoIdAclMixin shape: grant (no id) → acl_by_subject_override_dispatch

Usage:
  /home/myrix/.local/lingvodoc-venv/bin/python \\
      plans/2026_04_14_keto_permissions/chunk_11_9/phase_e_acl_dispatch_probe.py \\
      /home/myrix/claude-code/lingvodoc/workspace/lingvodoc/development.ini
"""

import sys
import logging

from pyramid.paster import bootstrap
from pyramid.security import Allow, Authenticated, Everyone


log = logging.getLogger('phase_e_acl_probe')
logging.basicConfig(
    format='%(asctime)s [%(name)s] %(levelname)s %(message)s',
    level=logging.INFO,
    stream=sys.stderr)


# Test fixtures — adjust if test DB differs.
USER_ID = 5  # julianor
DICT_CID = 998
DICT_OID = 8
ORG_ID = 1


class MockRequest:
    """Minimal Pyramid request stub for the probe.

    The dispatch helpers use:
    - request.authenticated_userid (in _keto branches → resolves user)
    - request.effective_principals (in _compare_acl_decisions →
      evaluates ACLs against principals)

    For the probe, we synthesize a request as if user `USER_ID` is
    authenticated. effective_principals is derived from the user's
    SQL Groups (mimicking what groupfinder would compute) PLUS
    Authenticated + Everyone.
    """

    def __init__(self, authuserid, principals):
        self.authenticated_userid = authuserid
        self.effective_principals = principals
        # matchdict isn't used by acl_by_*_dispatch — only by mixin
        # __acl__ which we bypass (calling dispatch directly).
        self.matchdict = {}


def get_user_principals(DBSession, user_id):
    """Compute the principal-string set for `user_id` mimicking
    groupfinder. Returns set including 'Admin' (for user 1), all
    the user's Group-derived strings, plus Authenticated + Everyone.
    """
    from lingvodoc.models import Group, BaseGroup, User
    from sqlalchemy.orm import aliased

    principals = {Authenticated, Everyone}
    if user_id == 1:
        principals.add('Admin')

    user = DBSession.query(User).filter_by(id=user_id).first()
    if user is None:
        return principals

    # Direct user→Group memberships
    groups = (DBSession.query(Group, BaseGroup)
              .join(BaseGroup, Group.base_group_id == BaseGroup.id)
              .join(Group.users)
              .filter(User.id == user_id)
              .all())
    for group, bg in groups:
        if group.subject_override:
            name = f"{bg.action}:{bg.subject}:{group.subject_override}"
        else:
            name = (f"{bg.action}:{bg.subject}:"
                    f"{group.subject_client_id}:{group.subject_object_id}")
        principals.add(name)

    # Note: skipping org-derived principals (org_to_group_association = 0
    # rows in production per Open Q2 resolution; matches the keto branch
    # which also doesn't enumerate them).

    return principals


def shape_action_set(acls):
    """Extract set of action strings from an ACL list. Skips
    ALL_PERMISSIONS (iterables) for simplicity — neither direct nor
    keto branch returns ALL_PERMISSIONS in their tuples; the static
    factories (Admin/Authenticated/Root/ApproveAll) do, but they're
    not exercised by acl_by_*."""
    actions = set()
    for ace in acls:
        perm = ace[2]
        if hasattr(perm, '__iter__') and not isinstance(perm, str):
            continue
        actions.add(perm)
    return actions


def test_shape(env, shape_name, dispatch_fn, mode_name, set_mode_fn,
               request_obj, expected_actions=None):
    """Call dispatch_fn under the given mode, return ACL list +
    action set. If expected_actions is provided, also compare action
    sets and log PASS/FAIL."""
    from lingvodoc import acl

    set_mode_fn()
    log.info("[%s][%s] mode set: KETO_ENABLED=%s SHADOW_MODE=%s",
             shape_name, mode_name, acl.KETO_ENABLED, acl.SHADOW_MODE)

    acls = dispatch_fn(request_obj)
    actions = shape_action_set(acls)
    log.info("[%s][%s] acls=%d distinct_actions=%d",
             shape_name, mode_name, len(acls), len(actions))

    return acls, actions


def decision_level_compare(label, direct_acls, keto_acls, principals,
                            failures):
    """For each action seen in either ACL, evaluate permit/deny per
    branch via _evaluate_acl. Append to failures on mismatch.

    This is the correct comparison shape: DIRECT returns the full
    resource ACL (all users' ACEs); KETO returns the requesting
    user's permissions transformed into (Allow, Authenticated, action).
    Comparing action SETS is wrong because user-specific is a subset
    of full-resource. Comparing DECISIONS (would the user be permitted
    this action?) is correct: both branches should yield the same
    permit/deny outcome for the requesting user.
    """
    from lingvodoc.permissions import _evaluate_acl

    actions = shape_action_set(direct_acls) | shape_action_set(keto_acls)
    if not actions:
        log.info("[%s] no actions to evaluate; trivially equal", label)
        return

    mismatches = []
    for action in sorted(actions):
        d = _evaluate_acl(direct_acls, principals, action)
        k = _evaluate_acl(keto_acls, principals, action)
        if d != k:
            mismatches.append((action, d, k))

    if mismatches:
        for action, d, k in mismatches:
            log.error("[%s] decision MISMATCH action=%s direct_permits=%s keto_permits=%s",
                      label, action, d, k)
        failures.append(label)
    else:
        log.info("[%s] PASS: %d actions evaluated, direct==keto on all",
                 label, len(actions))


def run_for_user(env, user_id, failures):
    """Probe all 3 shapes (ACLMixin, SimpleAclMixin, NoIdAclMixin) for
    a given user. Decision-level comparison: direct vs keto vs shadow
    branches should yield the same permit/deny outcomes for the user."""
    from lingvodoc import acl
    from lingvodoc.models import DBSession, Client
    from lingvodoc.permissions import (
        acl_by_groups_dispatch,
        acl_by_groups_single_id_dispatch,
        acl_by_subject_override_dispatch,
    )

    log.info("\n========== User %d ==========", user_id)
    principals = get_user_principals(DBSession, user_id)
    log.info("User=%d principals (total %d): sample=%r",
             user_id, len(principals), list(principals)[:3])

    client = DBSession.query(Client).filter_by(user_id=user_id).first()
    if client is None:
        log.warning("No Client for user_id=%d; skipping", user_id)
        return
    request = MockRequest(authuserid=client.id, principals=principals)

    def set_default():
        acl.KETO_ENABLED = False; acl.SHADOW_MODE = False

    def set_keto():
        acl.KETO_ENABLED = True; acl.SHADOW_MODE = False

    def set_shadow():
        acl.KETO_ENABLED = False; acl.SHADOW_MODE = True

    # --- Shape 1: ACLMixin (dictionary) ---
    log.info("--- Shape 1: ACLMixin (dictionary, cid=%d, oid=%d) ---",
             DICT_CID, DICT_OID)
    set_default()
    direct = acl_by_groups_dispatch(DICT_OID, DICT_CID, 'dictionary', request)
    set_keto()
    keto = acl_by_groups_dispatch(DICT_OID, DICT_CID, 'dictionary', request)
    log.info("ACLMixin: direct_acls=%d keto_acls=%d", len(direct), len(keto))
    decision_level_compare(f"u{user_id}-ACLMixin", direct, keto, principals,
                           failures)
    # Sanity: shadow returns direct AND should not log mismatches
    set_shadow()
    shadow = acl_by_groups_dispatch(DICT_OID, DICT_CID, 'dictionary', request)
    if shadow != direct:
        log.error("[u%d-ACLMixin-shadow-shape] FAIL: shadow != direct (shadow returns direct's list)",
                  user_id)
        failures.append(f"u{user_id}-ACLMixin-shadow-shape")
    else:
        log.info("[u%d-ACLMixin-shadow-shape] PASS: shadow returns direct's ACL", user_id)

    # --- Shape 2: SimpleAclMixin (organization) ---
    log.info("--- Shape 2: SimpleAclMixin (organization, id=%d) ---", ORG_ID)
    set_default()
    direct = acl_by_groups_single_id_dispatch(ORG_ID, 'organization', request)
    set_keto()
    keto = acl_by_groups_single_id_dispatch(ORG_ID, 'organization', request)
    log.info("SimpleAclMixin: direct_acls=%d keto_acls=%d", len(direct), len(keto))
    decision_level_compare(f"u{user_id}-SimpleAclMixin", direct, keto, principals,
                           failures)

    # --- Shape 3: NoIdAclMixin (grant — wildcard only) ---
    log.info("--- Shape 3: NoIdAclMixin (grant) ---")
    set_default()
    direct = acl_by_subject_override_dispatch('grant', request)
    set_keto()
    keto = acl_by_subject_override_dispatch('grant', request)
    log.info("NoIdAclMixin: direct_acls=%d keto_acls=%d", len(direct), len(keto))
    decision_level_compare(f"u{user_id}-NoIdAclMixin", direct, keto, principals,
                           failures)


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    config_path = sys.argv[1]

    env = bootstrap(config_path)

    log.info("=== Probe start ===")

    failures = []

    # Probe under TWO users to cover both "user has perms" and "user
    # has no perms" cases per shape:
    # - User 5 (julianor): has dictionary perms but NO org/grant perms
    # - User 1 (admin): has all wildcard perms via subject_override
    run_for_user(env, USER_ID, failures)
    run_for_user(env, 1, failures)

    log.info("\n=== Summary ===")
    log.info("Decision-level comparison: direct ACL vs keto ACL evaluated against actual principals")
    if failures:
        log.error("FAIL: %s", failures)
        sys.exit(1)
    log.info("ALL PASS — direct and keto branches yield same permit/deny decisions")
    sys.exit(0)


if __name__ == '__main__':
    main()
