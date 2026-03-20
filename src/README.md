# k3s Migration Assets

This folder is the canonical location for k3s/OpenTofu migration artifacts.

## Runtime authority during migration

- Non-migrated services continue to run from compose.
- Migrated services run from `src/apps/<app>/`.
- Shared primitives for multiple apps live under `src/platform/`.

## Required layout

```text
src/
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

1. Add or update shared assets in `src/platform/` only when needed by more than one app.
2. Keep each app self-contained under `src/apps/<app>/`.
3. Use Makefile entrypoints for OpenTofu and k8s operations.
4. Keep compose artifacts for that app until migration checkpoints pass and rollback window is closed.
