# Comparing lingvodoc SQL permission state vs Keto tuple count

When sanity-checking that a `keto` database is in sync with a `lingvodoc`
database (post-migration, post-restore, template-consistency audit, etc.),
the correct parity accounting is:

```
Keto tuple count  ==  user_to_group_association count
                     + user_to_organization_association count
```

Neither source alone equals the Keto total — both are migrated to Keto
by `lingvodoc/scripts/migrate_to_keto.py`, in different shapes.

## Why user_to_organization_association contributes

`migrate_to_keto` reads TWO SQL sources:

1. **`BaseGroup × Group × user_to_group_association`** — the main 1-to-1
   translation. Each association row produces one Keto tuple:
   `<basegroup.subject>:<encoded_object>#<basegroup.action>@User:<user_id>`
   where `encoded_object` is `"<cid>_<oid>"` / `"<oid>"` / `"__all__"` per
   plan.md Chunk 1.

2. **`user_to_organization_association`** — organization membership. Each
   row produces one Keto tuple in a dedicated shape:
   `organization:<org_id>#members@User:<user_id>`

So the Keto count is the SUM of (1) and (2), not just (1).

See `migrate_to_keto.py:148-205` for the two scan loops; the verification
pass at lines 207-228 applies the same accounting (adds org-membership
count to the expected tuple count for the `organization` namespace
specifically).

## Worked example — current template state (2026-04-23)

| Source | Count |
|---|---|
| `lingvodoc_template.user_to_group_association` | 440,390 |
| `lingvodoc_template.user_to_organization_association` | 1 |
| **Expected Keto total** | **440,391** |
| Measured: `keto_template.keto_relation_tuples` | **440,391** ✓ |

Relation-level breakdown of the template confirms only a single
`organization#members` tuple exists, matching the single SQL
organization-membership row.

## What can shift this accounting (heads-up)

- **Wildcards (`subject_override=true`)** do NOT shift the count — they
  produce one Keto tuple per `user_to_group_association` row, same as
  scoped grants. The encoded object becomes `"__all__"` instead of
  `"<cid>_<oid>"`, but it's still 1 SQL row → 1 Keto tuple.

- **Deduplicated writes via `grant_user_permission_dedup` (Chunk 9.3
  Step 4)** keep the 1:1 invariant: the helper checks Keto before
  inserting, so a script running the same grant loop multiple times
  still yields exactly one Keto tuple per unique (user, basegroup,
  object) triple.

- **Post-migration drift** (tests running against the DB, grants issued
  after template freeze) adds rows to BOTH sources, preserving the
  equality. If the SQL side and Keto side diverge under comparison,
  something is wrong — investigate before regenerating templates.

## Quick verification queries

```sql
-- In the lingvodoc DB:
SELECT (SELECT count(*) FROM user_to_group_association)
     + (SELECT count(*) FROM user_to_organization_association)
       AS expected_keto_count;

-- In the keto DB:
SELECT count(*) AS actual_keto_count FROM keto_relation_tuples;
```

Equality ⇒ parity. Inequality ⇒ drift; diagnose via the namespace
breakdown:

```sql
-- Per-relation breakdown (keto DB):
SELECT namespace, relation, count(*)
  FROM keto_relation_tuples
  GROUP BY namespace, relation
  ORDER BY namespace, relation;
```

Cross-reference against the 34-line canonical shape documented in
`plans/2026_04_14_keto_permissions/chunk_7_9/catalog.md` and the
BaseGroup rows for each (subject, action) pair.
