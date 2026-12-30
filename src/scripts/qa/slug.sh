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

# Hosts the shared platform already answers on: a branch may not take one, or
# its ingress would fight the platform's for the name.
QA_RESERVED="auth git s3 cloud office drawio routing garage garage-webui smtp4dev traefik traefik-fallback oauth2-proxy mail-admin www ${PLATFORM_NAME:-talos-cloud}"
qa_reserved_slug() {
    case " ${QA_RESERVED} " in
        *" ${1:-} "*) return 0 ;;
    esac
    return 1
}
