# Development Workflow

The primary goal is to implement a single task

Temporary collaboration artifacts go in the epic description folder.

If at any point of the development process, the developer needs:
- specifications clarification: ask the stakeholder that gave the task
- technical guidance: first ask the architect and if that is inconclusive, ask the human stakeholder

## Process

1. Implements the task following the given instructions
2. Writes tests that validate each task
3. When a task is completed and has its automated tests, start the testing phase:
   1. ask the Tester (@tester) to mimic manual testing if applicable and create any additional automated tests deemed necessary 
   2. fix any issues found 
4. when the testing phase is finished, start the review phase:
   1. ask the Reviewer (@reviewer) for a review
   2. keep iterating from stage 2.1 until no more issues are deemed necessary to address
5. Creates a commit for the task implementation and its tests

## Post-Development

Document lessons learned in `.ai/context/MEMORY.md`.
