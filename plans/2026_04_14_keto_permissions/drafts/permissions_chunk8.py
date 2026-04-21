"""
DRAFT: lingvodoc/permissions.py — Chunk 8 helpers (SQL-only, no Keto yet).

Drafted 2026-04-21 during the pre-Keto baseline run. NOT yet committed
to lingvodoc/. Move to lingvodoc/lingvodoc/permissions.py when Chunk 8
executes.

Goal of Chunk 8: consolidate ~50 scattered grant-write call sites
(see plans/2026_04_14_keto_permissions/rationale.md "Findings" section)
into 5 helpers below. Pure SQL, behaviour-preserving — Chunk 9 adds the
Keto write-through inside each helper body.

The Group lookup-or-create pattern below mirrors what scattered code
already does in many sites (see e.g. utils/creation.py:343-348 inside
the existing dictionary-permission flow). Centralising it removes the
risk of one site getting the lookup wrong.

Idempotent semantics on the user-side: adding a user that's already
in the group is a no-op (matches existing add_user_to_group semantics
in utils/creation.py:74-76). Removing a user that isn't in the group
is also a no-op (matches existing org-remove patterns).
"""

from sqlalchemy import and_

from lingvodoc.models import (
    DBSession,
    Group,
    user_to_group_association,
)


def _lookup_or_create_group(basegroup, subject_id, subject_override):
    """
    Resolve the Group row for a (basegroup, subject) pair.

    A Group represents the (BaseGroup × specific resource) intersection.
    `subject_override=True` means the wildcard "all objects of this kind"
    Group; subject_id is then ignored. Otherwise subject_id is a
    (client_id, object_id) tuple identifying the specific resource.

    Creates the Group if it doesn't exist yet (matches the create-on-grant
    behaviour scattered through current code).
    """
    if subject_override:
        group = (
            DBSession.query(Group)
            .filter_by(base_group_id=basegroup.id, subject_override=True)
            .first()
        )
        if group is None:
            group = Group(parent=basegroup, subject_override=True)
            DBSession.add(group)
            DBSession.flush()
        return group

    sc, so = subject_id
    group = (
        DBSession.query(Group)
        .filter_by(
            base_group_id=basegroup.id,
            subject_client_id=sc,
            subject_object_id=so,
        )
        .first()
    )
    if group is None:
        group = Group(
            parent=basegroup,
            subject_client_id=sc,
            subject_object_id=so,
        )
        DBSession.add(group)
        DBSession.flush()
    return group


def grant_user_permission(user, basegroup, subject_id=None, subject_override=False):
    """
    Grant `user` the permission identified by `basegroup` on the resource
    identified by `subject_id` (or wildcard if `subject_override=True`).

    Creates the Group row if it doesn't exist. Idempotent on the
    user-membership side (no duplicate row if user already in group).

    Replaces direct `group.users.append(user)` patterns and
    `add_user_to_group(user, group)` calls (which now delegate here via
    a thin wrapper).
    """
    group = _lookup_or_create_group(basegroup, subject_id, subject_override)
    if user not in group.users:
        group.users.append(user)


def grant_user_permissions_bulk(entries):
    """
    Bulk version for the one Chunk-6-surveyed caller in views/v2/sync.py.

    `entries` is an iterable of (user_id, group_id) pairs matching the
    current raw-SQL insert's shape — the bulk caller already has Group.id
    in hand (sync replays the source server's row IDs verbatim).

    Preserves bulk efficiency by issuing a single multi-row INSERT after
    a dedup pre-filter (matches the current loop's `if not exists` check).
    """
    entries = list(entries)
    if not entries:
        return

    # Dedup against existing rows in one query rather than per-entry.
    existing = set(
        DBSession.query(
            user_to_group_association.c.user_id,
            user_to_group_association.c.group_id,
        )
        .filter(
            and_(
                user_to_group_association.c.user_id.in_({u for u, _ in entries}),
                user_to_group_association.c.group_id.in_({g for _, g in entries}),
            )
        )
        .all()
    )

    new = [
        {"user_id": uid, "group_id": gid}
        for uid, gid in entries
        if (uid, gid) not in existing
    ]
    if new:
        DBSession.execute(user_to_group_association.insert(), new)


def revoke_user_permission(user, basegroup, subject_id=None, subject_override=False):
    """
    Inverse of grant_user_permission. No-op if the grant doesn't exist
    (idempotent — matches the existing `if user in group.users` check
    pattern at e.g. views/v2/organization.py:177).

    Does NOT delete the Group itself — only removes user-membership.
    Group rows persist after the last user is revoked (matches current
    behaviour; the Group row is cheap and re-grants are common).
    """
    group = _lookup_or_create_group(basegroup, subject_id, subject_override)
    if user in group.users:
        group.users.remove(user)


def add_user_to_organization(user, organization):
    """
    Add `user` to `organization` (idempotent on the membership side).

    Replaces direct `organization.users.append(user)` patterns at
    views/v2/organization.py:87,160; schema/gql_organization.py:234;
    schema/gql_userrequest.py:260.
    """
    if user not in organization.users:
        organization.users.append(user)


def remove_user_from_organization(user, organization):
    """
    Remove `user` from `organization`. No-op if not a member.

    Replaces direct `organization.users.remove(user)` at
    views/v2/organization.py:172 and schema/gql_organization.py:247.
    """
    if user in organization.users:
        organization.users.remove(user)
