---
name: linear-first-engineering
description: Use for repository engineering tasks that require Linear tracking. Search for an existing story before coding, create one if missing, implement and verify the work, then update Linear with evidence and links.
---

# Linear-first engineering

Use this workflow for repository changes, bug fixes, refactors, dependency updates, CI/CD changes, and automation work.

## Required sequence

1. **Understand the request**
   - Identify the affected repositories, components, expected behavior, and verification criteria.
   - State material assumptions; ask one focused question if an essential detail is missing.

2. **Check Linear before implementation**
   - Search Linear using the repository name, feature area, and core behavior.
   - Read likely matching issues to confirm scope, acceptance criteria, status, and whether the requested work is already covered.
   - Reuse and update an existing relevant issue when it accurately represents the work.
   - If no suitable story exists, create one before changing code. Include a user story, repository, scope, and testable acceptance criteria.
   - Link related issues and place the story in the appropriate team/project when known.
   - Move the story to In Progress when implementation begins.

3. **Inspect before editing**
   - Read the relevant source/configuration, tests, workflow files, and repository conventions.
   - Identify the smallest change that addresses the request.
   - Avoid speculative refactors and unrelated edits.

4. **Implement and verify**
   - Make changes on a dedicated branch unless the user explicitly requests otherwise.
   - Add or update focused tests for the behavior changed.
   - Run the narrowest relevant checks, then broader checks when practical.
   - Inspect the final diff and report any checks that could not be run.
   - Do not claim success without observed verification.

5. **Update Linear after implementation**
   - Add a concise implementation summary.
   - Record tests/checks and their actual outcomes.
   - Add links to commits, pull requests, releases, and relevant CI runs.
   - Update acceptance criteria and issue status to reflect the actual state; do not mark complete while required review or validation remains outstanding.

6. **Close the loop**
   - Summarize what changed, why, and what remains.
   - Distinguish verified results from assumptions or pending automation.
   - Never manually perform an automated downstream update when doing so would mask a broken automation path; validate the automation instead.

## Done means

- A relevant Linear story existed before implementation (or was created first).
- Code/config changes are scoped and reviewed.
- Relevant checks were run and outcomes recorded.
- Linear reflects the final implementation and includes traceable links.
