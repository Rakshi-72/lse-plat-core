# Fleet-Wide Bump Runbook (`multi-gitter`)

Rarely needed — most upgrades flow automatically through `renovate/default.json`.
Use `multi-gitter` only for fleet-wide structural edits (e.g., changing caller
workflow inputs, `renovate.json` preset path, or `AGENTS.md` guardrails).

## Prerequisites

- `multi-gitter` installed locally (`brew install lindell/multi-gitter/multi-gitter` or GitHub release binary)
- GitHub token exported in `GITHUB_TOKEN` (do **not** hardcode or commit tokens)
- Always run **`--dry-run`** first and target active `lse-*` repos only via `--repo-search`

## Example: Bump reusable workflow pin across active `lse-ms-*` repos

```bash
multi-gitter run \
  --repo-search "org:Rakshi-72 topic:app-lse topic:kind-ms" \
  --branch "chore/bump-lse-plat-core-v0.2.0" \
  --commit-message "chore(ci): bump lse-plat-core workflow to v0.2.0" \
  --pr-title "chore(ci): bump lse-plat-core workflow to v0.2.0" \
  --pr-body "Fleet bump of reusable CI pin from @v0.1.0 to @v0.2.0." \
  --dry-run \
  -- /bin/bash -c 'sed -i "s/@v0\.1\.0/@v0.2.0/g" .github/workflows/ci.yml'
```

*(Note: `Rakshi-72` is a personal user account rather than an org — substitute `--repo Rakshi-72/<repo>` flags until an org exists.)*

## Safety rules

1. Test on **1 repo** first (`--max-concurrent 1` + manual review).
2. Never use `--merge-type` / auto-merge on **major** bumps (e.g., Quarkus `3.40 → 4.0`).
3. Verify CI passes on each opened PR before approving squash merges.
