# 1. Implementation Workflow

## 1.1 Task Handoff (PO → Developer)

1. @po provides the @developer with:
    * **Acceptance Criteria:** Clear, testable conditions for the task.
    * **Dependencies:** APIs, libraries, or prior tasks.
    * **Priority:** Deadline or urgency level.
2. @developer acknowledges the task and estimates effort.

## 1.2 Development Phase

1. @developer:
    * Implements the feature/code.
    * Writes unit tests.
    * Commits code to a feature branch with:
        * Task reference (e.g., `git commit -m "FEAT-123: Add user auth [PO-approved]"`).
        * Updated documentation (if applicable).
2. @developer notifies @tester and @reviewer when ready for review/testing.

## 1.3 Testing Phase (Tester)

1. @tester:
    * Runs test cases (manual/automated).
    * Reports bugs using the **Bug Report Template** (Section 3.1).
    * Marks tests as pass/fail/blocked.
2. @developer:
    * Fixes confirmed bugs.
    * Notifies @tester of fixes for re-testing.

## 1.4 Code Review Phase (Reviewer)

1. @reviewer:
    * Reviews code using the **Code Review Template** (Section 3.2).
    * Approves or requests changes.
2. @developer:
    * Addresses feedback or justifies deviations.
    * Requests re-review if changes are made.

## 1.5 Final Approval (PO)

1. PO reviews:
    * @tester final test report.
    * @reviewer approval.
    * Demo or documentation (if required).
2. PO approves/rejects the implementation:
    * **Approve:** Merge to main/deploy.
    * **Reject:** Provide reasons and restart the loop.

# 2. Templates

## 2.1 Bug Report Template (Tester)

>  **Task ID:** [e.g., FEAT-123]
> 
>  **Severity:** [Critical/High/Medium/Low]
> 
>  **Environment:** [e.g., Chrome v120; Ubuntu 22.04]
> 
>  **Steps to Reproduce:**
>    1. [Step 1]
>    2. [Step 2]
> 
>  **Expected Result:** [What should happen]
> 
>  **Actual Result:** [What happened]
> 
>  **Screenshots/Logs:** [Attach or link]

## 2.2 Code Review Template (Reviewer)

>  **Task ID:** [e.g., FEAT-123]
> 
>  **Approved:** [Yes/No]
> 
>  **Comments:**
>    * **Correctness:** [e.g., "Logic for edge case X is missing."]
>    * **Performance:** [e.g., "Query can be optimized with an index."]
>    * **Security:** [e.g., "Input validation needed for Y."]
>    * **Maintainability:** [e.g., "Extract repeated code into a function."]
> 
>  **Blockers:** [Showstoppers, e.g., "Missing error handling for Z."]

## 2.3 Developer Response Template

>  **Changes Made:**
>    * [List updates, e.g., "Added input validation for Y."]
>  
>  **Rationale for Unaddressed Feedback:**
>    * [Justify omissions, e.g., "Edge case X is handled by upstream service."]

# 3. Termination Criteria

The implementation loop terminates when:

* All tests pass (or PO accepts known limitations).
* @reviewer approves the changes.
* @po approves the implementation. 

PO Override: @po may terminate the loop if:

* Requirements or priorities change.
* The task is deprioritized or canceled.

# 4. Example Workflow

## 4.1 Task Handoff (PO)

>  **Task:** Implement OAuth2 for User API
> 
>  **Acceptance Criteria:**
>    * Users can log in via Google/GitHub.
>    * JWT tokens expire in 24h.
>    * 100% test coverage for auth flows.
> 
>  **Dependencies:** User DB schema (v2.1).
> 
>  **Priority:** High (due: 2026-03-10).

## 4.2 Developer Implementation

* Commits code:
```bash
git commit -m "FEAT-123: Add OAuth2 providers [WIP]"
```
* Notifies Tester/Reviewer:

> @tester @reviewer: OAuth2 implementation ready for review.
> 
> Branch: feat/oauth2

## 4.3 Tester Feedback

>  **Task ID:** FEAT-123
> 
>  **Severity:** High
> 
>  **Steps to Reproduce:**
>    1. Log in with GitHub.
>    2. Wait 24h.
> 
>  **Expected Result:** Token expires; user prompted to re-authenticate.
> 
>  **Actual Result:** Token remains valid.
> 
>  **Logs:** [Link to logs]

## 4.4 Developer Fix

* Updates token expiration logic.
* Commits fix:
```bash
git commit -m "FEAT-123: Fix token expiry logic"
```

* Notifies Tester:
> @tester: Token expiry fixed. Ready for re-test.

## 4.5 Code Reviewer Feedback
  > **Task ID:** FEAT-123
  > 
  > **Approved:** No
  > 
  > **Comments:**
  > * **Security:** "JWT secret should not be hardcoded."
  > * **Maintainability:** "Move token logic to `auth/utils.py`."

## 4.6 Developer Response
  > **Changes Made:**
  > * Moved JWT secret to environment variables.
  > * Refactored token logic into `auth/utils.py`.

## 4.7 Final Approval (PO)

PO reviews:

Test report: All tests pass.
Code review: Approved.

PO approves:

@dev: Merge approved. Proceed to deploy.

# 5. Lessons Learned

Post-Implementation Review:

* A review should be documented in .ai/team/IMPLEMENTATION_REVIEW.no-vcs.md
* Document successes (e.g., "Code review templates reduced feedback cycles by 30%").
* Document improvements (e.g., "Add automated security scanning to CI").
