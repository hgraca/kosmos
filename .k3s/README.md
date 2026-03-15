# k3s Migration Assets

This folder is the canonical location for k3s/OpenTofu migration artifacts.

## Runtime authority during migration

- Non-migrated services continue to run from compose.
- Migrated services run from `.k3s/apps/<app>/`.
- Shared primitives for multiple apps live under `.k3s/platform/`.

## Required layout

```text
.k3s/
├── apps/
│   └── <app>/
│       ├── README.md
│       ├── tofu/
│       ├── k8s/
│       └── migration/
└── platform/
    ├── README.md
    ├── tofu/
    └── k8s/
```

## Delivery workflow

1. Add or update shared assets in `.k3s/platform/` only when needed by more than one app.
2. Keep each app self-contained under `.k3s/apps/<app>/`.
3. Use Makefile entrypoints for OpenTofu and k8s operations.
4. Keep compose artifacts for that app until migration checkpoints pass and rollback window is closed.
