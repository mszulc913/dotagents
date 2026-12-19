---
name: commit
description: Create commit, pull or merge request.
---

# Commit and PR/MR
Stage only the changes of the task, by path. Do not include unrelated changes in the working tree.

Match the title convention of the repository for commits and PRs/MRs. Leave the commit body empty. Do not mention the agent anywhere: no `Co-Authored-By` trailers.

Keep the PR/MR description short and plain, with little formatting. Say what changed at a high level and why. Give details only for a contract change, such as an API, an input/output format, or a database schema. Write it by the /update-docs rules. If the repository has a PR/MR template, fill it in with the same style.
