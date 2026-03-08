# Planning Workflow

The primary goal is to create a plan, composed by
    - tasks backlog in `backlog.md`, with clear, small, prioritized tasks, each task with clear requirements and
      acceptance criteria
    - If necessary an architecture details specification for the developer
    - If necessary a UI details specification for the developer

All planning artifacts go in the epic description folder, and are not to be commited to git.

## Process

- PO creates the `backlog.md`
- PO asks the Architect (@architect) to review the backlog and add any architecture guidelines deemed necessary,
  no architecture comprehensive details, just guidelines. Details should be added to an architecture
  details specification, IF NECESSARY
- IF UI work is needed, ask the UI designer (@ui_designer) and/or UX designer (@ux_designer) to review the 
  backlog and add any UI guidelines deemed necessary, no comprehensive details, just guidelines.
  Details should be added to an UI details specification, IF NECESSARY
- Ask the Critic (@critic) for feedback on the plan (the documents produced):
    - address any issues deemed necessary to address
    - justify the issues that will not be addressed
    - keep iterating until there are no more issues to address
    - Terminate the loop if progress stalls or goals shift, and ask the human stakeholder for direction
- Ask the human stakeholder for the final approval
- When given a final approval, move the project to the implementation stage, following the `.ai/team/workflows/IMPLEMENTATION.md` workflow

## Post-Planning

Document lessons learned in `.ai/team/PLANNING_REVIEW.no-vcs.md`.
