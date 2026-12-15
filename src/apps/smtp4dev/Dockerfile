# The dev inbox with the platform's look. smtp4dev ships no theme hook, so the
# derived image adds the generated token sheet, the Element Plus mapping and the
# shared cookie reader to its static UI, and links them from index.html.
FROM rnwood/smtp4dev:3.16.1@sha256:211a60c1a4f51ff7ace4a35de055797348994b0e84ab36734991235f90f9ac75

COPY app/kosmos-theme.css /app/wwwroot/
COPY build/kosmos-tokens.css build/kosmos-theme.js /app/wwwroot/

RUN grep -q '</head>' /app/wwwroot/index.html || { echo 'index.html has no </head>' >&2; exit 1; }; \
    sed -i 's|</head>|<link rel="stylesheet" href="./kosmos-tokens.css">\n    <link rel="stylesheet" href="./kosmos-theme.css">\n    <script src="./kosmos-theme.js"></script>\n</head>|' /app/wwwroot/index.html
