# Implementation Workflow

The primary goal is to implement the plan

Starts only after the human stakeholder approves the plan from the planning stage.

Temporary collaboration artifacts go in the epic description folder, and are not to be commited to git.

## Process

1. PO provides the plan (`backlog.md` and any architecture and/or UI specifications if they exist) 
  to the Developer (@developer)
2. Developer, for each task:
   1. Follow the development workflow (`.ai/team/workflows/DEVELOPMENT.md`) until the task is done
   2. Marks the task as done by setting its title in _strikethrough_ format in the `backlog.md`
   3. Moves on to the next task
3. When all tasks are done, the PO:
   1. approves or rejects
   2. notifies the human stakeholder with a completion report and recommended next actions
   3. proceeds with non-destructive closure actions immediately (for example final handoff notes) without asking permission first

PO may terminate early if requirements change or task is deprioritized.

## Post-Implementation

Document lessons learned in `.ai/context/MEMORY.md`.
