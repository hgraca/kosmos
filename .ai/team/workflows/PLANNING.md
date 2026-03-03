# Planning Workflow

All planning artifacts go in the epic description folder.

## Process

1. **PO Initiation** — @po provides brief to @architect (goals, constraints, success criteria)
2. **Architect Draft** — @architect creates technical plan (architecture, service boundaries, data flow, security, scalability) and shares with @po and @critic
3. **Critic Feedback** — @critic reviews using Strengths / Weaknesses / Suggestions / Blockers format
4. **Architect Iteration** — @architect updates plan based on feedback; justifies any unaddressed items; shares updated plan
5. **Termination** — Loop ends when: architect declares "final", critic confirms no Blockers, PO approves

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
