# Implementation Workflow

The primary goal is to implement a human stakeholder request.

It might start after the planning stage, approved by the human stakeholder, 
or directly after a human stakeholder request.

If there is no epic/task folder, the PO creates one in `.ai/epics/<task-slug>`, and adds a `description.md` ,
describing the initial request of the user.

Temporary collaboration artifacts go in the epic description folder, and are not to be commited to git.

If at any point of the development process, the developer needs:
- specifications clarification: ask the PO
- technical guidance: first ask the architect and if that is inconclusive, ask the human stakeholder

## Process

Mandatory enforcement:

- This workflow is mandatory.
- The PO must never implement code directly.
- If required delegation cannot be executed in the current runtime, STOP and report BLOCKED.

Compliance checklist before proceeding:

- PO has not edited production code.
- Tester, Developer, and Reviewer are delegated in separate steps.
- No role step is skipped.

### Steps

1. PO provides the plan (`description.md`, `backlog.md` and any architecture and/or UI specifications if they exist)
   to the Developer (@developer)
2. PO must not merge the Tester, Developer, and Reviewer steps into a single delegation.
   Each role must be invoked as a separate subagent.
3. PO must limit each developer delegation to at most 3 tasks. Larger batches increase the probability of session stalls.
4. When delegating tasks, the PO must include concrete class signatures, constructor parameters, file paths,
   and dependency details from the existing codebase. Ambiguous specifications are the primary cause of developer session stalls.
5. All code changes — including trivial review fixes (imports, style,  etc.) — must be delegated to the Developer.
   The PO must never apply code changes directly, regardless of size.
6. For each task:
   1. PO asks the Tester (@tester) to:
      1. Create a test for each acceptance criteria
      2. Create any additional automated tests deemed necessary
      3. Tester creates a session report (use the tester report template) in the task folder
      4. Tester notifies the PO with "FINISHED!", followed by the test session report (tester report template)
   2. When the Tester is finished, PO asks the Developer (@developer) to implement the task following the plan
      - Developer must ensure the tests pass before considering the task complete
      - When finished, Developer notifies the PO with "FINISHED!"
   3. When the Developer is finished, PO asks the Reviewer (@reviewer) for a review
      - The Reviewer creates a Review Report (use the Reviewer template) in the task folder
      - The Reviewer finishes by notifies the PO with "FINISHED!"
   4. When the Reviewer is finished, PO asks the Developer to address the issues found,
      and keeps iterating from step 6.3 until no more issues are deemed necessary to address
    5. Developer creates a commit for this task (one commit per task, before starting the next task)
       - Before committing, the Developer must run `make test` and verify all tests pass without errors. A commit must not be created if any test fails.
       - Use `git add <specific-files>` — never `git add -A` or `git add .` from the repository root when other unrelated directories exist
       - Verify `git diff --staged --stat` before committing to ensure only intended files are included
       - The commit must happen before moving to the next task. Do not accumulate multiple tasks into one commit.
   6. PO marks the task as done by setting its title in _strikethrough_ format in the `backlog.md`
   7. PO appends reusable patterns to `.ai/context/MEMORY.md`.
      Do not defer all documentation to the end of the session.
   8. PO moves on to the next task, from step 6.1
7. When all tasks are done, the PO:
   1. Verifies test coverage has not regressed from the prior iteration. If it has, creates a follow-up task to close the gap before approval.
   2. approves or rejects
   3. creates or updates `.ai/context/MEMORY.md` with lessons learned from the implementation session
      (what worked, what didn't, edge cases discovered, patterns to reuse or avoid)
   4. notifies the human stakeholder with a completion report and recommended next actions
   5. proceeds with non-destructive closure actions immediately (for example final handoff notes)
      without asking permission first

### How to handle unexpected situations

- If a developer session stalls or produces no usable output, the PO must:
   1. Inspect the working directory for partial progress
   2. Re-delegate only the incomplete work to a fresh session with explicit specifications
      (include concrete class signatures, constructor parameters, and test file locations from the existing codebase to reduce ambiguity)
   3. Never re-delegate already-completed work

- PO may terminate early if requirements change or task is deprioritized.
