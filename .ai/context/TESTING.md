# MONOLITH

## Testing

### Test commands

All the following make commands are triggered from the host, but run inside the `app` container:

- `make test`: Runs all tests (including static analysis and unit tests) as in the CI environment.
- `make unit`: Runs all unit tests. This command automatically prepares the databases (MariaDB and MongoDB), migrations, and seeds the data before running tests via `paratest`.
- `make ut`: Runs unit tests **without** previous database and dependency preparation (faster for repeated runs if databases are already ready).
- `make t TEST=ClassName`: Runs a specific test class **without** previous database and dependency preparation.
- `make t TEST=ClassName::testMethod`: Runs a specific test method **without** previous database and dependency preparation.
- `make t FILE=tests/Path/To/ClassName.php`: Runs a specific test file **without** previous database and dependency preparation.

### Static Analysis and Code Quality commands

All the following make commands are triggered from the host, but run inside the `app` container:

- `make static`: Runs all static analysis tools.
- `make stan`: Runs static analysis.
- `make arch`: Checks architectural rules.
- `make lint`: Checks code language syntax.
- `make cs`: Runs coding standards fixer.
- `make rect`: Runs code updates (ie php v8.2 to 8.4).
- `make fix`: Runs `make cs` and `make rect` for automatic code fixing.

### Working with Test Databases

Test databases are prepared automatically when running `make unit`, but they can also be prepared manually:

- `APP_ENV='phpunit' make .db-mariadb`: Recreates the testing database.
- `APP_ENV='phpunit' make .migrate-mariadb-mongodb`: Runs migrations for the test database.

### Test naming


**Method name describes the scenario, not the implementation:**

- `it_emits_transfer_booked_event_when_booking_is_confirmed`
- `it_returns_404_when_booking_does_not_exist`
- `it_rejects_booking_when_pickup_is_in_the_past`


### Tests locations

- Any test that boots the framework, is an integration test, place it inside `tests/Integration`, following the namespaces conventions
- If a test doesn't boot the framework, then it is a unit test, place it inside `tests/Unit`, following the namespaces conventions

Test paths mirror source paths exactly, for example:

| Source                                                                 | Test |
|------------------------------------------------------------------------|---|
| `<src-root>/Core/Component/Invoice/Application/UseCase/CreateInvoice/` | `tests/Integration/Core/Component/Invoice/Application/UseCase/CreateInvoice/` |
| `<src-root>/Presentation/Api/Invoice/`                                 | `tests/Integration/Presentation/Api/Invoice/` |
| `<src-root>/Infrastructure/Database/Invoice/`                          | `tests/Integration/Infrastructure/Database/Invoice/` |

where `<src-root>` might be `src` or `app`.

### What to test by layer

**Domain (`tests/Unit/`)**
- Entity invariants and state transitions
- Value Object construction and equality
- Domain Service computations
- Domain Events are emitted

**Application (`tests/Integration/`)**
- Command Handler: state change, commands emitted, events emitted, side effects, edge cases — all four
- Event Listener: state change, commands emitted, side effects, edge cases — all four
- Query Handler: returns correct read model for given input

**Presentation (`tests/Integration/`)**
- Controller: HTTP status, response shape, dispatched command/query
- Validation: rejected inputs return 422 with correct error shape

**Infrastructure (`tests/Integration/`)**
- Repository: persists and retrieves correctly
- External adapters: sends correct payload, handles error responses

**End-to-end (`tests/Integration/`)**
- At least one smoke test must verify the full pipeline (entry point → application → infrastructure with canned/stubbed data → formatted output) produces expected output

### MUST
- When we need a `\GetE\MessageBus\Port\Context\Context` implementation in a test, we use a `\GetE\MessageBus\Port\Context\MessageBusContext` instance

### MUST NOT
- Set tests as skipped, either the test is necessary and it should run, or it should not exist
- Allow tests to have any type of warning, notice or deprecation notices, use `make ut-debug` to get more information about those issues and fix them
