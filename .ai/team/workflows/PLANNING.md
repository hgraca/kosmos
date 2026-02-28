# 1. Planning Workflow

1. **PO Initiation:**
   * PO provides a brief to the Architect.
   * Example brief:
     > **Project:** E-commerce Platform Microservices
     > 
     > **Goals:** Scalability, security, GDPR compliance.
     > 
     > **Constraints:** Budget: \$50K; Timeline: 3 months.
     > 
     > **Success Criteria:** 99.9% uptime; <2s response time.


2. **Architect’s Draft:**
   * Architect creates a technical plan and shares it with PO and Critic.
   * Plan must include:
      * Architecture diagrams.
      * Service boundaries.
      * Data flow.
      * Security measures.
      * Scalability strategy.

3. **Critic’s Feedback:**
   * Critic reviews the plan and provides feedback using the **Feedback Template** (Section 3.1).
   * Feedback must be specific, actionable, and prioritized.

4. **Architect’s Iteration:**
   * Architect updates the plan based on feedback.
   * For unaddressed feedback, Architect provides a **justification** (Section 3.2).
   * Updated plan is shared with PO and Critic.

5. **Termination:**
   * Loop ends when:
      * Architect declares the plan "final."
      * Critic confirms no Blockers remain.
      * PO approves the final plan.

---

# 2. Templates

## 2.1 Critic’s Feedback Template

>  **Strengths:**
>  * [List what works well. Example: "Modular design enables easy scaling."]
>  
>  **Weaknesses:**
>  * [List specific issues. Example: "No mention of database sharding."]
>  
>  **Suggestions:**
>  * [Actionable recommendations. Example: "Add a section on disaster recovery."]
>  
>  **Blockers:**
>  * [Showstoppers. Example: "Security section lacks GDPR compliance details."]

## 2.2 Architect’s Response Template

>  **Changes Made:**
>  * [List updates. Example: "Added database sharding strategy."]
>  
>  **Rationale for Unaddressed Feedback:**
>  * [Justify omissions. Example: "Disaster recovery is out of scope for MVP."]

# 3. Termination Criteria

The loop must terminate when:
  * Architect declares the plan "final" and provides a justification.
  * Critic confirms no Blockers remain in the plan.
  * PO explicitly approves the final plan.

PO Override: PO may terminate the loop at any time if:
  * Goals or constraints change.
  * The process stalls without progress.

# 4. Example Workflow

## 4.1 Initial Brief (PO)

>  **Project:** User Authentication Service
> 
>  **Goals:** Secure, scalable, and compliant with ISO 27001.
> 
>  **Constraints:** Use AWS; Budget: \$20K.
> 
>  **Success Criteria:** <100ms auth latency; 100% audit trail coverage.

## 4.2 Architect’s First Draft

>  **Diagram**: AWS Cognito + Lambda + DynamoDB.
> 
>  **Security**: MFA, encryption at rest/transit.
> 
>  **Scalability**: Auto-scaling for Lambda; DynamoDB on-demand.

## 4.3 Critic’s Feedback

>  **Strengths:**
>    * Clear use of AWS managed services.
>  
> **Weaknesses:**
>    * No backup strategy for DynamoDB.
>  
> **Suggestions:**
>    * Add a section on secret rotation for Lambda.
>  
> **Blockers:**
>    * ISO 27001 requires SOC2 compliance evidence.

## 4.4 Architect’s Response

>  **Changes Made:**
>    * Added DynamoDB backup strategy (Point-in-Time Recovery).
>    * Included secret rotation via AWS Secrets Manager.
> 
>  **Rationale for Unaddressed Feedback:**
>    * SOC2 evidence will be provided in Phase 2.

## 4.5 Final Approval (PO)

PO reviews updates and approves the plan.

# 5. Lessons Learned

Post-Project Review:

Document what worked (e.g., "Feedback templates improved clarity").
Document improvements (e.g., "Add a pre-mortem step to identify risks earlier").
