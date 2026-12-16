# The instance the chart runs: the upstream release image plus the apps and the
# theme the release does not ship. Every app-store app (see the Extensions
# section of README.md) and the theme arrive pinned inside the image; installing
# one at run time would reach apps.nextcloud.com from a sovereignty-first
# platform — the same objection that rejects Decap's unpkg bundle.
FROM nextcloud:35-apache

# The apps the release does not ship and the platform needs: the OIDC backend,
# the calendar and contacts the drive is meant to come with, the mail client
# whose inbox is the dev server, the connector for the office suite, and the
# extensions (see the Extensions section of README.md), and the square corners
# the interface is styled with. Every tarball is checked against the sha256
# digest of its pin.
# `passwords` package path is 2026.11.0; its appinfo reports 2026.11.20.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends curl ca-certificates procps; \
    for app in user_oidc-v8.13.0 calendar-v6.6.7 contacts-v8.10.1 eurooffice-v11.0.7 mail-v5.13.7 \
        external-v10.0.1 announcementcenter-v7.5.2 notes-v6.1.2 deck-v1.19.0 forms-v5.5.0 \
        polls-v9.3.0 tables-v2.5.0 groupfolders-v23.0.3 files_accesscontrol-v6.0.2 \
        previewgenerator-v5.15.0 maps-v1.8.0; do \
    name="${app%-v*}"; \
    case "$name" in \
    user_oidc) sha=6f13fa0477144a6812d8648626c64cee91807d1d0b60ca41424543086b9e2775 ;; \
    calendar) sha=eaafbb9044a65eeece86a3109fda4b191c5a1d3c2560dccf61057ebeb770c4b4 ;; \
    contacts) sha=50f693902411ca8aa4484b5a9abd33b636da0e1cb6784c4faa37a6b5fb065fc2 ;; \
    eurooffice) sha=309e8cd1f0b6040a87a7957ea972757cc67ba6d4f92f16e8f6d7919c56fb336d ;; \
    mail) sha=8d00702cc3de11adbf7bb52df674cb3f19d68f95d16fb2b6a6e22c480d948e34 ;; \
    external) sha=bb5649210cc0782e7b43ef38665dd68f83dc8103fcef3d133ddd78457e7cd313 ;; \
    announcementcenter) sha=fe46f39eab5a41b7d3d0e7c7a819369286a16e835c9f8034e534f38f5d85808d ;; \
    notes) sha=f5ecc32c73f2f2ec9fff9e6246aea23a1b426dbd6436d22955d38e849a40ba59 ;; \
    deck) sha=4946ae3e0f7939d8cdd6c3a72f35ccc92703d2c5a694586d65ce02d724d3eaa8 ;; \
    forms) sha=ef65ed97e1af419991bab946641843e3f5a74222fa010f043d6eec24daa03f66 ;; \
    polls) sha=e61ba33ed5f239a07b977fd45aae00da5661c58096b36fed1006f6194c9854a6 ;; \
    tables) sha=5144d6b74f4ea4e907d9942539aade55d9bf3f2e5d0e58468cd2ce5a679a23c4 ;; \
    groupfolders) sha=51311ad40b97d7c12495b865a5e2da7c83d690ecb1cceaa0cd0633be43c076e3 ;; \
    files_accesscontrol) sha=ba775d4fbfc05809abb98e0999b00bd999c51bf5273d75e7bcf503245ad91fa3 ;; \
    previewgenerator) sha=e90a57c6cd02a5c6cc36163f37c94297a2ffd2443ccbf0164881e8fd7b324fd9 ;; \
    maps) sha=4e44ea40268d2f942967b847840e18c37318a0d1ca1c1572e7f635ce3ac32c04 ;; \
    esac; \
    curl -fsSL --retry 3 --retry-delay 2 -o "/tmp/${app}.tar.gz" \
    "https://github.com/nextcloud-releases/${name}/releases/download/v${app##*-v}/${app}.tar.gz"; \
    printf '%s  %s\n' "$sha" "/tmp/${app}.tar.gz" | sha256sum -c -; \
    tar -xzf "/tmp/${app}.tar.gz" -C /usr/src/nextcloud/apps/; \
    rm -f "/tmp/${app}.tar.gz"; \
    done; \
    for app in tasks-v0.18.1 collectives-v4.8.0 cospend-v4.6.1 appointments-v2.9.0 \
        passwords-v2026.11.0 music-v3.3.1 news-v29.0.0 unroundedcorners-v1.1.6 \
        drawio-v4.3.11; do \
    name="${app%-v*}"; \
    version="${app##*-v}"; \
    case "$name" in \
    tasks) url="https://github.com/nextcloud/tasks/releases/download/v${version}/tasks.tar.gz"; sha=0c988d50531c9bfa246e6c31f3f95369adde1629ba70d15194915ab56e24687b ;; \
    collectives) url="https://github.com/nextcloud/collectives/releases/download/v${version}/collectives-${version}.tar.gz"; sha=4670873ea11739918581daf32fa588897b4ff15057b40a4b0432c1d6a6d7ddce ;; \
    cospend) url="https://github.com/julien-nc/cospend-nc/releases/download/v${version}/cospend-${version}.tar.gz"; sha=3e27836263fc30d3dc4fc488453afd5e6ebaf7c6e476fd13d1b6fd7a81d9c6ff ;; \
    appointments) url="https://raw.githubusercontent.com/SergeyMosin/Appointments/refs/tags/v${version}/build/artifacts/appstore/appointments.tar.gz"; sha=4abdb0c6c3b1fbd400d792319f903e06c5951675bd5cf3bd6f162096009162be ;; \
    passwords) url="https://git.mdns.eu/api/v4/projects/45/packages/generic/passwords/${version}/passwords.tar.gz"; sha=a9ec1a639b89d69c82be23fdbd1c078a54e463df8673490456bd35a968be0820 ;; \
    music) url="https://github.com/nc-music/music/releases/download/v${version}/nc-music-${version}.tar.gz"; sha=d8d1a5e12bdeb4630c82071c863babe3baec041698edbb75b445b53e3ef755ea ;; \
    news) url="https://github.com/nextcloud/news/releases/download/${version}/news.tar.gz"; sha=e51d400e5712b5dc65d3499ab2752e89f03c50f7cfca25cede0e81db92c4b89a ;; \
    unroundedcorners) url="https://github.com/OliverParoczai/nextcloud-unroundedcorners/releases/download/v${version}/unroundedcorners-v${version}.tar.gz"; sha=4429d77e7976749d0da5c349fb4fa3712b29fe1e211de98f8377e48e41681a5d ;; \
    drawio) url="https://github.com/arnowelzel/drawio-nextcloud/releases/download/v${version}/drawio-v${version}.tar.gz"; sha=459618aa1dc2e7f19677540cfbe868f4415b024669bcf018cf81752f969d9709 ;; \
    *) echo "no release URL for ${app}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 --retry-delay 2 -o "/tmp/${app}.tar.gz" "$url"; \
    printf '%s  %s\n' "$sha" "/tmp/${app}.tar.gz" | sha256sum -c -; \
    tar -xzf "/tmp/${app}.tar.gz" -C /usr/src/nextcloud/apps/; \
    rm -f "/tmp/${app}.tar.gz"; \
    done; \
    apt-get purge -y --auto-remove curl; \
    rm -rf /var/lib/apt/lists/*

# The token sheet beside it is generated by scripts/build-image.sh from
# src/design-system before this build starts; it is not committed.
COPY app/kosmos_theme /usr/src/nextcloud/custom_apps/kosmos_theme

# What a new account finds in its drive. `skeletondirectory` points here; it is
# read once, when the instance initialises a person's files.
COPY app/skeleton /usr/share/kosmos/skeleton

# The platform's own CA, copied in by scripts/build-image.sh from the mkcert
# root. `user_oidc` reaches the issuer over TLS through Traefik, and that
# certificate is signed by this CA, not by a public one.
COPY build/kosmos-rootCA.crt /usr/local/share/ca-certificates/kosmos-rootCA.crt
RUN update-ca-certificates
