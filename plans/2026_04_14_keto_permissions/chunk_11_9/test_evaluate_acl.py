#!/usr/bin/env python
"""Chunk 11.9 Phase C — unit test for _evaluate_acl helper.

Per chunk_11_9/README.md "Lessons from Chunk 11.7 execution that
inform 11.9" item 4 — `_evaluate_acl` mirrors
`pyramid.authorization.ACLAuthorizationPolicy.permits`'s iteration
logic. Any bug in `_evaluate_acl` would mask real divergences in
shadow-mode comparison. Cheap insurance: 6-10 hand-curated assertions
covering principal-in-principals, action match/mismatch,
ALL_PERMISSIONS handling, empty inputs.

Bootstraps pyramid only to import the helper (it depends on
pyramid.security symbols). No DB / Keto required.

Usage:
  /home/myrix/.local/lingvodoc-venv/bin/python \\
      plans/2026_04_14_keto_permissions/chunk_11_9/test_evaluate_acl.py \\
      /home/myrix/claude-code/lingvodoc/workspace/lingvodoc/development.ini

Output: PASS/FAIL per assertion + summary. Exits non-zero on any FAIL.
"""

import sys
import logging

from pyramid.paster import bootstrap
from pyramid.security import Allow, Deny, Authenticated, Everyone, ALL_PERMISSIONS


log = logging.getLogger('test_evaluate_acl')
logging.basicConfig(
    format='%(asctime)s [%(name)s] %(levelname)s %(message)s',
    level=logging.INFO,
    stream=sys.stderr)


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    config_path = sys.argv[1]

    bootstrap(config_path)
    from lingvodoc.permissions import _evaluate_acl

    failures = []

    def check(label, expected, actual):
        ok = expected == actual
        log.info("[%s] %s: expected=%s actual=%s",
                 "PASS" if ok else "FAIL", label, expected, actual)
        if not ok:
            failures.append((label, expected, actual))

    # Test 1: principal in principals + action match → True
    check("principal-match action-match",
          True,
          _evaluate_acl(
              [(Allow, Authenticated, 'view')],
              {Authenticated, Everyone},
              'view'))

    # Test 2: principal in principals + action mismatch → False
    check("principal-match action-mismatch",
          False,
          _evaluate_acl(
              [(Allow, Authenticated, 'view')],
              {Authenticated, Everyone},
              'edit'))

    # Test 3: principal not in principals → False
    check("principal-no-match",
          False,
          _evaluate_acl(
              [(Allow, "User:42", 'view')],
              {Authenticated, Everyone},  # no User:42
              'view'))

    # Test 4: ALL_PERMISSIONS — action in perm-iterable → True
    check("ALL_PERMISSIONS-allows-any-action",
          True,
          _evaluate_acl(
              [(Allow, 'Admin', ALL_PERMISSIONS)],
              {'Admin', Authenticated, Everyone},
              'whatever'))

    # Test 5: ALL_PERMISSIONS for a non-matching principal → False
    check("ALL_PERMISSIONS-principal-no-match",
          False,
          _evaluate_acl(
              [(Allow, 'Admin', ALL_PERMISSIONS)],
              {Authenticated, Everyone},  # no Admin
              'whatever'))

    # Test 6: empty acls → False (no Allow tuple to match)
    check("empty-acls",
          False,
          _evaluate_acl([], {Authenticated, Everyone}, 'view'))

    # Test 7: empty principals + Everyone-acl → False (Everyone not in {})
    check("empty-principals-Everyone-acl",
          False,
          _evaluate_acl(
              [(Allow, Everyone, 'view')],
              set(),
              'view'))

    # Test 8: Everyone in principals + Everyone-acl → True
    check("Everyone-match",
          True,
          _evaluate_acl(
              [(Allow, Everyone, 'view')],
              {Everyone},
              'view'))

    # Test 9: First-match wins (Pyramid semantics — Allow short-circuits)
    check("first-match-wins-Allow",
          True,
          _evaluate_acl(
              [(Allow, Authenticated, 'view'),
               (Deny, Authenticated, 'view')],  # would deny but Allow first
              {Authenticated},
              'view'))

    # Test 10: Deny-first short-circuits (negative case)
    # Pyramid: first-match per-principal-and-perm; Deny stops as well.
    check("first-match-wins-Deny",
          False,
          _evaluate_acl(
              [(Deny, Authenticated, 'view'),
               (Allow, Authenticated, 'view')],
              {Authenticated},
              'view'))

    # Test 11: multiple ACEs, the matching one is in the middle
    check("multi-ace-mixed",
          True,
          _evaluate_acl(
              [(Allow, "User:1", 'view'),
               (Allow, "User:2", 'view'),
               (Allow, Authenticated, 'view')],
              {Authenticated},
              'view'))

    # Test 12: principal matches but Allow-tuple's action doesn't, then a later tuple matches
    check("skip-action-mismatch-then-match",
          True,
          _evaluate_acl(
              [(Allow, Authenticated, 'edit'),
               (Allow, Authenticated, 'view')],
              {Authenticated},
              'view'))

    # Summary
    log.info("=== Summary ===")
    n = 12  # adjust if adding tests above
    n_fail = len(failures)
    n_pass = n - n_fail
    log.info("Total: %d PASS, %d FAIL (out of %d)", n_pass, n_fail, n)
    sys.exit(0 if n_fail == 0 else 1)


if __name__ == '__main__':
    main()
