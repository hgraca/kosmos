# The Inbuxa Admin console with the platform's look. The console ships no
# theme hook, so the derived image adds the generated token sheet (with the
# --tc-* aliases the mapping reads), the mapping stylesheet, the shared cookie
# reader plus the console's sync, and the brand assets to its static root, and
# links them from index.html. The upstream entrypoint copies this file to
# /tmp/inbuxa-admin/index.html and injects api-base-url at container start;
# the same entrypoint layer writes the same-origin OAuth/API nginx include
# from 50-inbuxa-admin-sso.sh, which default.conf includes after its CSP.
FROM registry.coffeylabs.org/inbuxa/inbuxa-admin:27.1-rc.32@sha256:675c604ad08439181f04861f2cc7902bcf1651dd69536a6e0890a1096d9bca7d

COPY app/talos-cloud-theme.css /usr/share/nginx/html/
COPY build/talos-cloud-tokens.css build/talos-cloud-theme.js /usr/share/nginx/html/
COPY app/entrypoint/50-inbuxa-admin-sso.sh /docker-entrypoint.d/50-inbuxa-admin-sso.sh

# Brand assets from src/design-system/assets/brand, copied into build/ by
# scripts/build-image.sh. The console's own mark image is replaced in place so
# the bundled SVG logo picks it up; the favicon and manifest tiles are
# replaced too.
COPY build/talos-cloud-favicon.svg /usr/share/nginx/html/talos-cloud-favicon.svg
COPY build/talos-cloud-apple-touch-icon.png /usr/share/nginx/html/talos-cloud-apple-touch-icon.png
COPY build/talos-cloud-icon-192.png /usr/share/nginx/html/img/icon-192.png
COPY build/talos-cloud-icon-512.png /usr/share/nginx/html/img/icon-512.png
COPY build/talos-cloud-icon-192.png /usr/share/nginx/html/img/icon-maskable.png
COPY build/talos-cloud-icon-192.png /usr/share/nginx/html/assets/inbuxa-mark-IvJ2PEhI.png
COPY build/talos-cloud-icon-192.png /usr/share/nginx/html/favicon.ico

# The upstream image runs as uid 101, which cannot rewrite its root-owned
# index.html or manifest; the edit is done as root and the runtime user is
# restored.
USER root
RUN chmod 0755 /docker-entrypoint.d/50-inbuxa-admin-sso.sh; \
    awk '/include      \/tmp\/inbuxa-admin\/csp\.conf;/ && !added { print; print "    include      /tmp/inbuxa-admin/sso.conf;"; added=1; next } { print }' \
      /etc/nginx/conf.d/default.conf > /tmp/default.conf; \
    grep -q '/tmp/inbuxa-admin/sso.conf' /tmp/default.conf || { echo 'could not add the sso.conf include' >&2; exit 1; }; \
    mv /tmp/default.conf /etc/nginx/conf.d/default.conf
RUN grep -q '</head>' /usr/share/nginx/html/index.html || { echo 'index.html has no </head>' >&2; exit 1; }; \
    sed -i \
      -e 's|<link rel="icon"[^>]*>|<link rel="icon" type="image/svg+xml" href="talos-cloud-favicon.svg">|' \
      -e 's|<link rel="apple-touch-icon"[^>]*>|<link rel="apple-touch-icon" href="talos-cloud-apple-touch-icon.png">|' \
      -e 's|<meta name="theme-color"[^>]*>|<meta name="theme-color" content="#012b93">|' \
      -e 's|</head>|<link rel="stylesheet" href="./talos-cloud-tokens.css">\n  <link rel="stylesheet" href="./talos-cloud-theme.css">\n  <script src="./talos-cloud-theme.js"></script>\n</head>|' \
      /usr/share/nginx/html/index.html; \
    sed -i \
      -e 's|"theme_color": "[^"]*"|"theme_color": "#012b93"|' \
      -e 's|"background_color": "[^"]*"|"background_color": "#fcfcfd"|' \
      /usr/share/nginx/html/manifest.json
USER 101
