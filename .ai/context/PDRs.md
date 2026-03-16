# Product decision records

## PDR-001 - Public marketing entrypoint on `www.kosmos.local`

- Status: Accepted
- Date: 2026-03-03
- Context:
  - Epic 01 requires a marketing website as the first user touchpoint on `www.kosmos.local`.
  - Current product default is SSO redirect for product service UIs.
- Decision:
  - `www.kosmos.local` is a public, unauthenticated marketing entrypoint.
  - This is an explicit exception to the default product-service SSO redirect behavior.
  - Authenticated product access remains required for product service domains (for example `nextcloud.kosmos.local`).
  - WordPress administrative interfaces must stay authenticated; exact enforcement approach is defined in architecture planning.
- Consequences:
  - Routing/auth policy must support domain-specific access behavior.
  - Acceptance tests must verify public access at `www.kosmos.local` and authenticated access on product service domains.

## PDR-002 - k3s migration epic supersedes compose-first guardrails

- Status: Accepted
- Date: 2026-03-14
- Context:
  - Existing guardrails assumed a compose-first runtime.
  - The `k3s-migration` epic requires progressive migration to k3s/OpenTofu.
- Decision:
  - For the scope of the k3s migration epic, compose-first constraints are superseded.
  - Runtime may be split by service during transition: compose for non-migrated services, k3s/OpenTofu for migrated services.
  - All new k3s/OpenTofu assets must be kept under `.k3s` with modular per-application boundaries.
- Consequences:
  - Guardrails and workflow documents must reflect transition coexistence rules.
  - Migration tasks must preserve business behavior and pass full test/e2e gates before decommissioning compose-era artifacts.

## PDR-003 - k3s migration execution is k3s/OpenTofu-first with e2e step gates

- Status: Accepted
- Date: 2026-03-15
- Context:
  - During implementation, compose bootstrap and legacy compose runtime checks created blockers not relevant to migration outcome.
  - Stakeholder requested migration to proceed tool-by-tool focusing only on k3s/OpenTofu runtime viability.
- Decision:
  - For `k3s-migration`, legacy compose runtime compatibility is not a required gate.
  - Runtime target is k3s/OpenTofu for each migrated tool, in the approved migration order.
  - After each tool migration, relevant e2e tests for that tool must pass before moving to the next tool.
  - Final epic gate is full e2e suite pass across the migrated stack.
- Consequences:
  - Planning and workflow artifacts for this epic must prioritize k3s/OpenTofu execution and tool-scoped e2e validation.
  - Compose-era checks may be skipped for migration step acceptance when they do not reflect k3s/OpenTofu runtime health.

## PDR-004 - k3s-migration-2 proceeds directly to implementation without per-task approval

- Status: Accepted
- Date: 2026-03-15
- Context:
  - k3s-migration-2 epic completes the full migration from Docker Compose to k3s/OpenTofu.
  - Stakeholder approved autonomous implementation following the same pattern as k3s-migration-1.
- Decision:
  - Implementation proceeds task-by-task without requiring stakeholder approval between tasks.
  - Tool-scoped e2e gates after each task remain required.
  - Final epic gate is full e2e suite pass with Docker Compose completely removed.
- Consequences:
  - Developer proceeds autonomously through all 10 tasks.
  - PO reports completion with a summary when all tasks are done.
