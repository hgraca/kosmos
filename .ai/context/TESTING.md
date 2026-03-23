# MONOLITH

## Testing

### Test commands

All the following make commands are triggered from the host, but run inside the `app` container:

- `make test`: Runs all tests.
- `make test FILE=<path>`: Runs a specific test script.
- `make integration`: Runs all integration tests.
- `make integration FILE=<path>`: Runs a specific integration test script.
- `make unit`: Runs all unit tests.
- `make unit APP=<app-name>`: Runs a specific unit test.

`make test` cluster-state validation is scoped to the `kosmos` namespace services/workloads.

### Test naming

**Method name describes the scenario, not the implementation:**

- `it_logs_in_user_to_using_SSO`
- `it_logs_out_user_to_using_SSO`


### Tests locations

- If a test doesn't boot the k8s/k3s cluster, then it is a unit test, place it inside `tests/Unit`, following the namespaces conventions
- Any test that boots the k8s/k3s cluster, is an integration test, place it inside `tests/Integration`, following the namespaces conventions

Test paths mirror source paths exactly, for example:

| Source                                        | Test                                  |
|-----------------------------------------------|---------------------------------------|
| `<src-root>/src/apps/traefik/`                | `tests/Unit/src/apps/traefik/`        |
| `<src-root>/src/apps/traefik/`                | `tests/Integration/src/apps/traefik/` |

where `<src-root>` might be `src` or `app`.

### What to test by layer

**Unit tests (`tests/Unit/`)**
- Validate configurations without needing the k8s cluster running

**End-to-end (`tests/Integration/`)**
- Validations that check the cluster inner workings, needing the cluster to be running

**End-to-end (`tests/e2e/`)**
- Validate that functionality is working in the browser, needs the k8s cluster running

### MUST NOT
- Set tests as skipped, either the test is necessary and it should run, or it should not exist
