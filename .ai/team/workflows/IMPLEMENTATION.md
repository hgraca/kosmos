# Implementation Workflow

Starts only after the human stakeholder approves the plan from the planning stage.

- The primary goal is to implement the plan

Temporary collaboration artifacts go in the epic description folder.

## Process

1. PO provides the plan (`backlog.md` and any architecture and/or UI specifications if they exist) 
  to the Developer (@developer)
2. Developer, for each task:
   1. Implements the task following the plan 
   2. Writes tests that validate each task
   3. When a task is completed and has its automated tests, start the testing phase:
      1. ask the Tester (@tester) to mimic manual testing if applicable and create any additional automated tests deemed necessary 
      2. fix any issues found 
   4. when the testing phase is finished, start the review phase:
      1. ask the Reviewer (@reviewer) for a review
      2. keep iterating from stage 2.1 until no more issues are deemed necessary to address
   5. Creates a commit for the task implementation and its tests
   6. Marks the task as done by setting its title in _strikethrough_ format in the `backlog.md`
   7. Moves on to the next task
3. When all tasks are done, the PO:
   1. approves or rejects
   2. notifies the human stakeholder with a completion report and recommended next actions
   3. proceeds with non-destructive closure actions immediately (for example final handoff notes) without asking permission first

PO may terminate early if requirements change or task is deprioritized.

## Post-Implementation

Document lessons learned in `.ai/team/IMPLEMENTATION_REVIEW.no-vcs.md`.
