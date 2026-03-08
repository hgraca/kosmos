# Development Workflow

The primary goal is to implement a single task

Temporary collaboration artifacts go in the epic description folder, and are not to be commited to git.

If at any point of the development process, the developer needs:
- specifications clarification: ask the stakeholder that gave the task
- technical guidance: first ask the architect and if that is inconclusive, ask the human stakeholder

## Process

1. Developer asks the Tester (@tester) to:
   1. Create a test for each acceptance criteria
   2. create any additional automated tests deemed necessary
2. When the Tester is finished, the Developer (@developer) implements the task following the given instructions
3. When the Developer is finished:
   1. Developer asks the Reviewer (@reviewer) for a review
   2. Developer keeps iterating from step 1 until no more issues are deemed necessary to address
4. Creates a commit for the task implementation and its tests

## Post-Development

Document lessons learned in `.ai/context/MEMORY.md`.
