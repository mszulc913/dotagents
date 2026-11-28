---
name: code
description: Take a task from idea to finished code - grill the plan, implement it, review and fix the result, then clean up comments and docs. Use when the operator asks for /code.
---

# Code
Run these steps in order. Do not start a step before the previous one is done.

1. **Grill.** Run the /grill skill on the task. Do not write code until you and the operator have a shared understanding of the plan.
2. **Implement.** Implement the agreed plan, with tests for each changed behavior. Do not run the cleanup in step 4 yet.
3. **Review and fix.** Run the /review-fix skill on the changes from step 2 only.
4. **Clean up.** Run the /nuke-comments and /update-docs skills one time, on all files that changed in steps 2 and 3.

Then report to the operator: what you built, which findings you fixed and skipped, and what the cleanup changed.
