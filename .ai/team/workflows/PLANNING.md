# Planning Workflow

The primary goal is to create a plan, composed by
    - tasks backlog in `backlog.md`, with clear, small, prioritized tasks, each task with clear requirements and
      acceptance criteria
    - If necessary an architecture details specification for the developer
    - If necessary a UI details specification for the developer

All planning artifacts go in the epic description folder, and are not to be commited to git.

## Process

- Known bugs discovered during planning must have a product-level cost/benefit evaluation before being marked out of scope. The PO must justify why incorrect output is acceptable, or the bug must be included in the backlog.
- When a task requires sorting a collection, the PO must specify the sort key and justify why that key matches the algorithm's invariant (e.g., "sort by experience because the lookup iterates comparing experience values").
- When a use case returns data to the presentation layer, the backlog must specify an application-layer DTO. The acceptance criteria must name the DTO class and its fields. Domain entities must not cross the application→presentation boundary.
- For refactoring tasks (behavior-preserving transformations), the backlog must include an acceptance criterion verifying output equivalence with the original: "The refactored code must produce byte-identical output to the original for the same input."
- When a task involves building URLs from user-supplied or external input, the backlog must include an acceptance criterion requiring URL encoding (e.g., `rawurlencode()`) on interpolated segments.
- When the project has a `composer.json`, the backlog must include a Task 0 acceptance criterion verifying the package name follows `vendor/package-name` format with lowercase and hyphens only.

1. PO creates the `<task-folder>/backlog.md`
2. PO asks the Architect (@architect) to review the backlog and add any architecture guidelines deemed necessary,
   no architecture comprehensive details, just guidelines. Details should be added to an architecture
   details specification, IF NECESSARY.
   The Architect must produce a concrete directory tree mapping `.ai/context/ARCHITECTURE.md` structure to the project. Every source file must have an assigned path in this tree.
   The Architect saves the report to `<task-folder>/ARCH-YYYY-MM-DD-NNN.md`, notifies the PO with "FINISHED!",
   followed by the report
3. IF UI work is needed, PO asks the UI designer (@ui_designer) and/or UX designer (@ux_designer) to review the
   backlog and add any UI guidelines deemed necessary, no comprehensive details, just guidelines.
   Details should be added to a UI details specification, IF NECESSARY
   The UI Designer saves the report to `<task-folder>/UI-YYYY-MM-DD-NNN.md`, notifies the PO with "FINISHED!",
   followed by the report
   The UX Designer saves the report to `<task-folder>/UX-YYYY-MM-DD-NNN.md`, notifies the PO with "FINISHED!",
   followed by the report
4. PO asks the Critic (@critic) for feedback on the plan (any documents produced so far) saving it to `<task-folder>/CRITIC-YYYY-MM-DD-NNN.md`, and then the PO:
    - addresses any issues deemed necessary to address
    - justifies the issues that will not be addressed
    - Terminate the loop if progress stalls or goals shift, and ask the human stakeholder for direction
    - keeps iterating from step 3, until there are no more issues to address
5. PO asks the human stakeholder for the final approval
6. When given a final approval, move the project to the implementation stage, following the `.ai/team/workflows/IMPLEMENTATION.md` workflow

## Post-Planning

Document lessons learned in `.ai/context/MEMORY.md`:
    - Any questions and answers in interactions with the Architect, that can be reused in other tasks
    - Any questions and answers in interactions with the Critic, that can be reused in other tasks
    - Any questions and answers in interactions with the human stakeholder, that can be reused in other tasks
