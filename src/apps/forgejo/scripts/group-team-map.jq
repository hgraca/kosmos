# The realm's `<org>-admins` groups as Forgejo's static group-to-team map: one
# entry per group, aimed at that group's own organisation. Enumerated, never
# patterned, so a group can only ever match its own entry.
[.[] | .name | select(endswith("-admins"))] | sort
| map({key: ., value: {(sub("-admins$"; "")): ["Owners"]}})
| from_entries
