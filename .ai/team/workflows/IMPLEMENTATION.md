# Implementation Workflow

Starts only after the human stakeholder approves the plan from the planning stage.
Temporary collaboration artifacts go in the epic description folder.

## Phases

### 1. Task Handoff (PO -> Developer)

@po provides @developer with: acceptance criteria, dependencies, priority.
@developer acknowledges and estimates effort.

### 2. Development

@developer:
- Implements the feature following the architect's plan
- Writes tests
- Uses atomic commits (one logical change per commit)
- Creates a commit each time a task is completed and validated
- Commits to a feature branch with task reference (e.g. `FEAT-123: Add user auth`)
- Notifies @tester and @reviewer when ready

### 3. Testing

@tester runs tests, reports bugs (severity, steps, expected/actual).
@developer fixes confirmed bugs, notifies @tester for re-test.

### 4. Code Review

@reviewer reviews against plan and conventions, approves or requests changes.
@developer addresses feedback or justifies deviations, requests re-review if changed.

### 5. Final Approval (PO)

@po reviews tester report and reviewer approval, then approves or rejects.
- **Approve:** Merge to main.
- **Reject:** Provide reasons and restart.

## Termination Criteria

Loop ends when: all tests pass, reviewer approves, PO approves.

PO may terminate early if requirements change or task is deprioritized.

## Post-Implementation

Document lessons learned in `.ai/team/IMPLEMENTATION_REVIEW.no-vcs.md`.
