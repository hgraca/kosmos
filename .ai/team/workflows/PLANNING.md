# Planning Workflow

All planning artifacts go in the epic description folder.

## Process

1. **PO Initiation** — PO provides brief to @architect (goals, constraints, success criteria)
2. **UI/UX Gate (When UI Work Is Needed)** — PO determines whether the epic includes user-facing UI changes
3. **UX Discovery (If Needed)** — PO and @ux_designer define user goals, key journeys, interaction requirements, and UX acceptance criteria
4. **UI Direction (If Needed)** — PO and @ui_designer define visual direction, component/state expectations, and visual acceptance criteria
5. **Design Handoff to Architect (If Needed)** — PO shares UX/UI constraints and acceptance criteria with @architect as planning inputs
6. **Architect Draft** — @architect creates technical plan (architecture, service boundaries, data flow, security, scalability) and includes UX/UI requirements when provided; shares with PO and @critic
7. **Critic Feedback** — @critic reviews using Strengths / Weaknesses / Suggestions / Blockers format
8. **Architect Iteration** — @architect updates plan based on feedback; justifies any unaddressed items; shares updated plan
9. **Termination** — Loop ends when: architect declares "final", critic confirms no Blockers, PO approves

PO may terminate early if goals/constraints change or process stalls.

## Feedback Template (Critic)

- **Strengths:** What works well
- **Weaknesses:** Specific issues
- **Suggestions:** Actionable recommendations
- **Blockers:** Showstoppers that must be resolved

## Response Template (Architect)

- **Changes Made:** List of updates
- **Unaddressed Feedback:** Justification for each omission

## Post-Planning

Document lessons learned in `.ai/team/PLANNING_REVIEW.no-vcs.md`.
