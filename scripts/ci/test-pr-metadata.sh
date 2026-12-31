#!/usr/bin/env bash
set -euo pipefail

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

VALIDATOR="scripts/ci/validate-pr-metadata.rb"

expect_pass() {
  local label="$1"; shift
  local file="$1"; shift
  if ! ruby "$VALIDATOR" --file "$file" "$@" >"$TMP/out" 2>&1; then
    echo "FAIL [$label]: expected PASS, got failure:" >&2
    cat "$TMP/out" >&2
    exit 1
  fi
  echo "  PASS: $label"
}

expect_fail() {
  local label="$1"
  local pattern="$2"
  local file="$3"
  shift 3
  if ruby "$VALIDATOR" --file "$file" "$@" >"$TMP/out" 2>&1; then
    echo "FAIL [$label]: expected FAILURE matching '$pattern', but passed!" >&2
    exit 1
  fi
  if ! grep -qE "$pattern" "$TMP/out"; then
    echo "FAIL [$label]: failed, but output did not match '$pattern':" >&2
    cat "$TMP/out" >&2
    exit 1
  fi
  echo "  PASS (rejected as expected): $label"
}

echo "=== 1. Template & .gitmessage parity check ==="
diff -u templates/pull_request_template.md .github/pull_request_template.md
diff -u templates/gitmessage .gitmessage
echo "  PASS: template and .gitmessage copies match canonical sources."

echo "=== 2. Positive cases ==="
cat >"$TMP/valid-low.md" <<'EOF'
<!-- lse-change-manifest:start -->
```yaml
schema_version: "1.0"
change_category: docs
executive_summary: "Add ADR-008 defining runtime config and feature flags"
work_items:
  - LSE-22
motivation: "Define a GitOps-managed config and feature flag map before building lse-plat-deploy."
implementation_notes: "Documented runtime-manifest.yaml contract and lse-plat-deploy per-env overlays."
behavioral_impact:
  summary: "Documentation only; zero runtime behavior changes."
  breaking_changes: false
  schema_migration: false
  affected_components:
    - docs
    - platform
risk_profile:
  level: low
verification:
  status: not_applicable
  evidence: "Docs-only ADR change; verified relative markdown links locally."
```
<!-- lse-change-manifest:end -->
EOF
expect_pass "valid low-risk docs PR" "$TMP/valid-low.md"

cat >"$TMP/valid-high-flags.md" <<'EOF'
<!-- lse-change-manifest:start -->
```yaml
schema_version: "1.0"
change_category: feature
executive_summary: "Gate split-hold allocation v2 behind a deploy-controlled feature flag"
work_items:
  - LSE-32
  - LSE-22
motivation: "Enable safe dark-launching and instant rollback of the new split-hold algorithm."
implementation_notes: "Added SplitHoldV2 guarded by lse.commerce.split-hold-v2 defaulting to false."
behavioral_impact:
  summary: "Zero behavior change while flag remains false; alters hold writes when enabled."
  breaking_changes: false
  schema_migration: true
  affected_components:
    - commerce
risk_profile:
  level: high
  mitigation: "Dark-launched behind false default flag with shadow comparison metrics."
  rollback_strategy: "Revert single-line flag flip PR in lse-plat-deploy to disable immediately."
tradeoff_justification: "High risk accepted because dark-launch plus instant GitOps revert bounds blast radius."
verification:
  status: passed
  evidence: "Testcontainers concurrency suite passed (run 52999999999); verified flag off/on paths."
  reviewer: "@Rakshi-72"
runtime_config:
  - key: lse.commerce.hold-ttl-seconds
    action: added
    default_value: "300"
    scope: staging
    deploy_ref: lse-plat-deploy/apps/lse/commerce/lse-ms-edsoa-core-inventory-service/config/staging.yaml
feature_flags:
  - key: lse.commerce.split-hold-v2
    type: release
    action: added
    default_state: false
    owner: "@Rakshi-72"
    expires_on: 2027-03-31
    deploy_path: lse-plat-deploy/apps/lse/commerce/lse-ms-edsoa-core-inventory-service/flags/staging.yaml
```
<!-- lse-change-manifest:end -->
EOF
expect_pass "valid high-risk PR with config + feature flag + unquoted YAML date" "$TMP/valid-high-flags.md"

cat >"$TMP/valid-draft.md" <<'EOF'
<!-- lse-change-manifest:start -->
```yaml
schema_version: "1.0"
change_category: chore
executive_summary: "Work in progress validator check"
work_items:
  - LSE-16
motivation: "Testing draft PR pending verification handling."
implementation_notes: "Draft placeholder with real narrative description."
behavioral_impact:
  summary: "No runtime behavior impact during draft check."
  breaking_changes: false
  schema_migration: false
risk_profile:
  level: low
verification:
  status: pending
```
<!-- lse-change-manifest:end -->
EOF
expect_pass "draft PR with verification.status=pending (deploy mode)" "$TMP/valid-draft.md" --draft --require-qa-signoff
expect_pass "non-draft Java PR with verification.status=pending (default optional)" "$TMP/valid-draft.md"

sed '/^verification:/,/^  status:/d' "$TMP/valid-draft.md" >"$TMP/no-verif.md"
expect_pass "non-draft Java PR omitting verification block (default optional)" "$TMP/no-verif.md"

echo "=== 3. Negative cases ==="
expect_fail "raw unfilled PR template rejected" "placeholder" templates/pull_request_template.md
expect_fail "deploy PR with pending verification rejected" "only allowed on draft PRs" "$TMP/valid-draft.md" --require-qa-signoff
expect_fail "deploy PR omitting verification block rejected" "required mapping" "$TMP/no-verif.md" --require-qa-signoff
sed 's/status: pending/status: passed/' "$TMP/valid-draft.md" >"$TMP/passed-incomplete.md"
expect_fail "deploy PR with passed missing evidence/reviewer rejected" "verification.evidence" "$TMP/passed-incomplete.md" --require-qa-signoff
expect_fail "Java PR claiming passed without evidence/reviewer still rejected" "verification.evidence" "$TMP/passed-incomplete.md"

echo "No manifest here" >"$TMP/missing.md"
expect_fail "missing manifest markers rejected" "Missing <!-- lse-change-manifest:start -->" "$TMP/missing.md"

sed 's/LSE-22/AGI-99/' "$TMP/valid-low.md" >"$TMP/bad-ticket.md"
expect_fail "non-LSE ticket rejected" "must match LSE-" "$TMP/bad-ticket.md"

sed 's/level: low/level: high/' "$TMP/valid-low.md" >"$TMP/high-missing-plan.md"
expect_fail "high-risk PR missing mitigation/rollback/justification rejected" "tradeoff_justification" "$TMP/high-missing-plan.md"

sed 's/lse.commerce.hold-ttl-seconds/lse.commerce.db_password/' "$TMP/valid-high-flags.md" >"$TMP/secret-key.md"
expect_fail "secret key in runtime_config rejected" "secret-like key" "$TMP/secret-key.md"

sed 's/default_value: "300"/default_value: "ghp_1234567890abcdef"/' "$TMP/valid-high-flags.md" >"$TMP/secret-val.md"
expect_fail "secret token value in runtime_config rejected" "looks like a secret" "$TMP/secret-val.md"

sed 's/expires_on: 2027-03-31/expires_on: ""/' "$TMP/valid-high-flags.md" >"$TMP/missing-expiry.md"
expect_fail "release feature flag missing expires_on rejected" "expires_on" "$TMP/missing-expiry.md"

sed 's/executive_summary:/highlight:/' "$TMP/valid-low.md" >"$TMP/unknown-key.md"
expect_fail "unknown casual field name rejected" "unknown field" "$TMP/unknown-key.md"

echo "=== 4. Workflow YAML syntax check ==="
ruby -ryaml -e 'YAML.safe_load(File.read(ARGV[0]))' .github/workflows/pr-metadata-check.yml
ruby -ryaml -e 'YAML.safe_load(File.read(ARGV[0]))' .github/workflows/platform-ci.yml
echo "  PASS: workflow YAML syntax valid."

echo "ALL PR METADATA VALIDATOR TESTS PASSED."
