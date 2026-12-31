<!--
  Copy this template to .github/pull_request_template.md in every LSE repository.
  CI validates the YAML block between lse-change-manifest markers on every PR edit.
  See lse-app-core/docs/adr/ADR-008-runtime-config-and-feature-flags.md for config/flag rules.
  Delete optional entries you do not use (or keep runtime_config: [] and feature_flags: []).
-->

<!-- lse-change-manifest:start -->
```yaml
schema_version: "1.0"

# Mandatory: category aligned with Conventional Commits
# Allowed: feature | bugfix | refactor | chore | docs | infra | security | hotfix
change_category: feature

# Mandatory: crisp 1-line outcome (10-240 chars)
executive_summary: "<concise summary of the change and outcome>"

# Mandatory: Linear LSE ticket key(s) — e.g. ["LSE-20"] (never bare #N)
work_items:
  - LSE-000

# Mandatory: why this change is needed (problem statement / driver)
motivation: "<problem, requirement, or incident motivating this change>"

# Mandatory: how the change is implemented (high-level technical approach)
implementation_notes: "<key design choices, modules touched, and approach>"

# Mandatory: side effects, compatibility, and blast radius
behavioral_impact:
  summary: "<observable behavior changes, side effects, or 'No runtime behavior change'>"
  breaking_changes: false
  schema_migration: false
  # Optional list: platform | identity | catalog | commerce | fulfillment | discovery | edge | app-web | docs
  affected_components:
    - platform

# Mandatory: risk assessment (mitigation & rollback_strategy are required for medium/high/critical)
risk_profile:
  # Allowed: low | medium | high | critical
  level: low
  mitigation: ""
  rollback_strategy: ""

# Conditional: mandatory when risk_profile.level is high/critical,
# breaking_changes is true, or verification.status is waived
tradeoff_justification: ""

# Optional for Java/service/library repos; MANDATORY for deployment repo (lse-plat-deploy)
# Allowed status: pending (drafts; non-draft only when optional) | passed | waived | not_applicable
verification:
  status: pending
  evidence: ""        # Required for passed/not_applicable (e.g. CI run URL or test command)
  reviewer: ""        # Required for passed/waived (e.g. @Rakshi-72)
  waiver_reason: ""   # Required when status is waived

# Optional: non-secret runtime configuration changes (NEVER include passwords, tokens, or keys)
# Example entry:
#   - key: lse.commerce.hold-ttl-seconds
#     action: added          # added | modified | removed | none
#     default_value: "300"
#     scope: staging         # local | dev | staging | prod | all
#     deploy_ref: lse-plat-deploy/apps/lse/commerce/lse-ms-edsoa-core-inventory-service/config/staging.yaml
runtime_config: []

# Optional: feature flag lifecycle changes (toggled per environment via lse-plat-deploy)
# Example entry:
#   - key: lse.commerce.split-hold-v2
#     type: release          # release | ops | experiment | permission
#     action: added          # added | enabled | disabled | modified | removed
#     default_state: false   # safe default false for new release flags
#     owner: "@Rakshi-72"
#     expires_on: "2027-03-31"  # required YYYY-MM-DD for release/experiment flags
#     deploy_path: lse-plat-deploy/apps/lse/commerce/lse-ms-edsoa-core-inventory-service/flags/staging.yaml
feature_flags: []
```
<!-- lse-change-manifest:end -->

## Detailed Notes *(optional — logs, SQL, diagrams, screenshots)*

- **Testing output:**
- **Rollout / operator notes:**
- **Follow-ups:**
