# The one definition of a branch's slug: the name its instance, its host, its
# namespace and its published ref are all built from.
#
# Sourced by the scripts that derive it, so the two cannot disagree about which
# namespace to boot or to remove.
qa_slug() {
    printf '%s' "${1:-}" |
        tr '[:upper:]' '[:lower:]' |
        sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' |
        cut -c1-40 |
        sed -E 's/-+$//'
}
