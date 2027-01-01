# AI-Assisted Engineering and PR Standards

These standards apply to every change produced with or assisted by Copilot, Gemini, Claude, ChatGPT, or another AI tool. The tool used does not lower the engineering bar. The human author remains responsible for correctness, scope, security, tests, and the final PR.

## 1. Start with repository context

Before editing:

- Read `AGENTS.md`, relevant nested `AGENTS.md` files, the applicable ADRs, and the existing implementation.
- Inspect the target workflow/module plus its callers, consumers, scripts, fixtures, release automation, and tests.
- Check the corresponding Linear issue. Confirm that it exists and matches the requested scope; create or correct the issue before implementation if needed.
- Identify current behavior, expected behavior, compatibility constraints, and failure modes.
- Prefer the repository's existing patterns and dependencies. Do not introduce a new abstraction, dependency, workflow, or framework unless the change genuinely requires it.

Do not assume that a file is isolated just because the ticket names it. Trace the lifecycle and integration points.

## 2. Keep the change small and explainable

- Make the smallest complete change that solves the stated problem.
- Avoid unrelated cleanup, opportunistic refactors, duplicate sources of truth, speculative configurability, and broad rewrites.
- Reuse existing scripts, fixtures, workflow actions, and conventions where practical.
- Keep configuration and version values centrally managed where the repository already has a source of truth.
- Make failure messages actionable and avoid swallowing errors or accepting arbitrary failures as expected outcomes.
- Do not claim a change is backward-compatible without checking actual callers and supported usage.

A reviewer should be able to explain why every changed file is necessary.

## 3. Trace cross-file and lifecycle effects

For CI, build, release, dependency, and automation changes, explicitly inspect:

- Every caller of a changed reusable workflow/action/script.
- Version pins, Maven parent/BOM relationships, module POMs, and fixture POMs.
- Release/version bump scripts and the files they update or stage.
- PR triggers, required status checks, concurrency groups, permissions, secrets, and fork behavior.
- Downstream repositories and operator steps affected by a new release.
- Failure and retry behavior, especially after partial publication or irreversible actions.

If a new fixture or test project depends on a versioned parent, ensure release automation updates it or derive the version from a maintained source of truth. Add a regression test for that lifecycle behavior.

Do not invent recovery procedures for immutable artifacts, tags, or published releases. If recovery is out of scope, state the limitation and link it to a real follow-up issue.

## 4. Test behavior, including negative and boundary cases

Tests must prove the behavior, not merely that configuration text exists.

- Add or update tests for the changed behavior and important edge cases.
- For policy gates, include both a passing case and a deliberately failing case; assert the expected diagnostic so an unrelated failure cannot pass the test.
- Test exclusions and exceptions as well as inclusion/matching rules.
- For versioning, test normal, breaking, duplicate, stale, missing, and multi-module cases where relevant.
- For workflow changes, test trigger conditions, caller inputs, defaults, permissions, and the relevant shell/script behavior.
- Prefer deterministic tests with isolated fixtures. Avoid depending on live services when a local contract test can prove the behavior.
- Run the repository's required checks and relevant targeted tests. Report commands and actual outcomes accurately.

A test that only greps for a YAML line is not sufficient when behavior can be exercised. Static contract tests are useful as a supplement, not a replacement for behavioral tests.

## 5. Verify the exact final commit

Before requesting review:

- Run formatting, lint, unit/integration tests, and repository-required verification.
- Run `git diff --check` and inspect the complete final diff for accidental changes, generated files, secrets, and unrelated edits.
- Confirm the tests ran against the final commit, not an earlier local state.
- Check CI results for the latest PR head SHA. Do not report an old successful run as proof for a newer commit.
- For expected-failure tests, verify both the non-zero exit and the specific expected diagnostic.
- Never state a check passed unless it actually completed successfully.

If a check cannot be run, state why, what remains unverified, and the risk. Do not silently convert an unverified check into a pass.

## 6. PR description and manifest quality

Use the repository PR template and keep the manifest truthful and synchronized with the detailed notes.

- Use a concise outcome-focused title following the repository's Conventional Commit convention.
- Link existing Linear issue keys; do not invent ticket IDs.
- Explain the problem, root cause, chosen approach, observable impact, compatibility, and risk.
- List the actual tests and CI evidence, including the commit SHA or run URL where possible.
- Set `verification.status` to `passed` only when the required evidence exists and the final commit has been checked. Use `pending` while work or verification is incomplete.
- Do not leave `pending` or empty evidence in a completed PR that claims all checks passed. Do not fill reviewer fields with a name unless that review actually occurred.
- Document rollout, release pin updates, migration/operator actions, known limitations, and follow-up issues.
- Keep the manifest summary consistent with the PR body; avoid duplicate or contradictory claims.

## 7. Review findings and follow-through

- Read every review comment and thread, including automated reviewer findings.
- Validate each finding against the actual code and repository behavior; do not blindly accept or dismiss AI-generated feedback.
- Fix valid findings and add regression coverage where appropriate.
- If a finding is out of scope, explain the boundary and ensure the follow-up exists in Linear with a clear owner/scope.
- Resolve a thread only after the underlying issue is fixed or the reviewer accepts the explanation. Do not treat a reply alone as resolution.
- Re-run relevant checks after fixes and request a fresh review on the latest commit.

## 8. Linear and release hygiene

- Before starting, verify that the work item exists and is in the right scope/status. Create a missing issue before coding.
- Keep Linear updated with implementation summary, PR link, review findings, verification evidence, and remaining follow-ups.
- After merge, update the issue to reflect the merged commit and actual completion state.
- For reusable workflow or library changes, identify consumer repositories and explicitly record required version-pin/rollout work.
- Do not claim that Renovate or another bot will update a dependency until the package/tag and configuration conditions for that update have been verified.

## 9. Required PR self-review checklist

Before marking a PR ready, answer all of these:

- [ ] I read repository instructions, relevant ADRs, and existing implementation.
- [ ] The corresponding Linear issue exists and matches the scope.
- [ ] I checked callers, consumers, release automation, fixtures, and integration points.
- [ ] The diff contains only necessary changes.
- [ ] Tests exercise behavior, negative paths, exclusions, and relevant boundaries.
- [ ] All required checks passed on the latest commit, or limitations are explicitly documented.
- [ ] PR manifest and description accurately reflect implementation and verification.
- [ ] Every review finding is fixed, justified, or tracked as a follow-up.
- [ ] Version pins, rollout steps, and downstream impacts are documented.
- [ ] Linear is updated with the PR and verification evidence.

## 10. AI-specific expectations

AI tools must not:

- Guess repository behavior, API semantics, versions, workflow behavior, issue IDs, or test results.
- Treat a green CI run as proof that untested integration paths are correct.
- expand scope to make a patch look more comprehensive.
- create duplicate helpers or abstractions when a small edit to an existing implementation is sufficient.
- claim review findings are resolved without checking the resulting code and thread state.
- mark a PR ready merely because code generation is complete.

AI tools should surface assumptions, identify what they could not verify, challenge their own proposed changes, and leave the repository in a state another engineer can maintain without needing the original AI conversation.
