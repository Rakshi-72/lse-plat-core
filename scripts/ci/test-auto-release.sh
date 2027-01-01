#!/usr/bin/env bash
set -euo pipefail

ROOT="$(pwd)"
SCRIPT="$ROOT/scripts/ci/bump-version.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

init_repo() {
  local dir="$1"
  mkdir -p "$dir/lse-bom" "$dir/lse-parent" "$dir/tests/lombok-ban-fixture" "$dir/tests/jacoco-domain-negative-fixture"
  cp "$ROOT/pom.xml" "$dir/pom.xml"
  cp "$ROOT/lse-bom/pom.xml" "$dir/lse-bom/pom.xml"
  cp "$ROOT/lse-parent/pom.xml" "$dir/lse-parent/pom.xml"
  cp "$ROOT/tests/lombok-ban-fixture/pom.xml" "$dir/tests/lombok-ban-fixture/pom.xml"
  cp "$ROOT/tests/jacoco-domain-negative-fixture/pom.xml" "$dir/tests/jacoco-domain-negative-fixture/pom.xml"
  # Normalize copied POMs to 0.1.0 so tests stay valid after Option B bumps live repo versions.
  (
    cd "$dir"
    python3 "$SCRIPT" --apply 0.1.0 \
      --pom-file pom.xml \
      --pom-file lse-bom/pom.xml \
      --pom-file lse-parent/pom.xml \
      --prop-file lse-parent/pom.xml:lse.bom.version \
      --parent-pom-file tests/lombok-ban-fixture/pom.xml \
      --parent-pom-file tests/jacoco-domain-negative-fixture/pom.xml >/dev/null
  )
  git -C "$dir" init -q
  git -C "$dir" config user.email "ci@lse.local"
  git -C "$dir" config user.name "LSE CI"
  git -C "$dir" add .
  git -C "$dir" commit -q -m "chore: initial 0.1.0"
  git -C "$dir" tag v0.1.0
}

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [ "$expected" != "$actual" ]; then
    echo "FAIL [$label]: expected '$expected', got '$actual'" >&2
    exit 1
  fi
  echo "  PASS: $label -> $actual"
}

echo "=== 1. Conventional Commit bump matrix ==="
init_repo "$TMP/patch"
echo "// fix" >> "$TMP/patch/README.md"
git -C "$TMP/patch" add . && git -C "$TMP/patch" commit -q -m "fix(ci): tweak deploy auth"
out="$(cd "$TMP/patch" && python3 "$SCRIPT" --compute-only)"
assert_eq "fix commit bumps patch" "next_version=0.1.1 bump=patch" "$out"

init_repo "$TMP/renovate"
echo "// dep" >> "$TMP/renovate/README.md"
git -C "$TMP/renovate" add . && git -C "$TMP/renovate" commit -q -m "chore(deps): update quarkus to 3.40.2.2"
out="$(cd "$TMP/renovate" && python3 "$SCRIPT" --compute-only)"
assert_eq "Renovate chore(deps) bumps patch" "next_version=0.1.1 bump=patch" "$out"

init_repo "$TMP/minor"
echo "// feat" >> "$TMP/minor/README.md"
git -C "$TMP/minor" add . && git -C "$TMP/minor" commit -q -m "feat(ci): add pr manifest validator"
out="$(cd "$TMP/minor" && python3 "$SCRIPT" --compute-only)"
assert_eq "0.x feat commit bumps patch (0.1.0 -> 0.1.1)" "next_version=0.1.1 bump=patch" "$out"

init_repo "$TMP/major"
echo "// break" >> "$TMP/major/README.md"
git -C "$TMP/major" add . && git -C "$TMP/major" commit -q -m "feat!: drop legacy config key"
out="$(cd "$TMP/major" && python3 "$SCRIPT" --compute-only)"
assert_eq "0.x breaking commit bumps minor (0.1.0 -> 0.2.0)" "next_version=0.2.0 bump=minor" "$out"

init_repo "$TMP/post-prod-minor"
git -C "$TMP/post-prod-minor" tag v1.0.0
echo "// feat" >> "$TMP/post-prod-minor/README.md"
git -C "$TMP/post-prod-minor" add . && git -C "$TMP/post-prod-minor" commit -q -m "feat(api): add cursor filter"
out="$(cd "$TMP/post-prod-minor" && python3 "$SCRIPT" --compute-only)"
assert_eq "post-prod 1.0.0 feat bumps minor (1.1.0)" "next_version=1.1.0 bump=minor" "$out"

init_repo "$TMP/post-prod-major"
git -C "$TMP/post-prod-major" tag v1.0.0
echo "// break" >> "$TMP/post-prod-major/README.md"
git -C "$TMP/post-prod-major" add . && git -C "$TMP/post-prod-major" commit -q -m "feat!: break v1 response contract"
out="$(cd "$TMP/post-prod-major" && python3 "$SCRIPT" --compute-only)"
assert_eq "post-prod 1.0.0 breaking bumps major (2.0.0)" "next_version=2.0.0 bump=major" "$out"

init_repo "$TMP/release-only"
echo "// rel" >> "$TMP/release-only/README.md"
git -C "$TMP/release-only" add . && git -C "$TMP/release-only" commit -q -m "chore(release): v0.1.0 [skip release]"
out="$(cd "$TMP/release-only" && python3 "$SCRIPT" --compute-only)"
assert_eq "chore(release) only produces bump=none" "next_version=0.1.0 bump=none" "$out"

echo "=== 2. Existing tag collision guard ==="
init_repo "$TMP/collision"
git -C "$TMP/collision" tag v0.1.1
echo "// fix2" >> "$TMP/collision/README.md"
git -C "$TMP/collision" add . && git -C "$TMP/collision" commit -q -m "fix: second patch"
out="$(cd "$TMP/collision" && python3 "$SCRIPT" --compute-only)"
assert_eq "skips existing v0.1.1 tag to 0.1.2" "next_version=0.1.2 bump=patch" "$out"

echo "=== 3. POM apply leaves dependency versions untouched ==="
(
  cd "$TMP/patch"
  python3 "$SCRIPT" --apply 0.2.3 \
    --pom-file pom.xml \
    --pom-file lse-bom/pom.xml \
    --pom-file lse-parent/pom.xml \
    --prop-file lse-parent/pom.xml:lse.bom.version \
    --parent-pom-file tests/lombok-ban-fixture/pom.xml \
    --parent-pom-file tests/jacoco-domain-negative-fixture/pom.xml
  grep -q "<version>0.2.3</version>" pom.xml
  grep -q "<version>0.2.3</version>" lse-bom/pom.xml
  grep -q "<version>0.2.3</version>" lse-parent/pom.xml
  grep -q "<lse.bom.version>0.2.3</lse.bom.version>" lse-parent/pom.xml
  grep -q "<version>0.2.3</version>" tests/lombok-ban-fixture/pom.xml
  grep -q "<version>0.2.3</version>" tests/jacoco-domain-negative-fixture/pom.xml
  # Verify dependency versions were NOT touched
  grep -q "<quarkus.platform.version>3.40.2.1</quarkus.platform.version>" lse-bom/pom.xml
  grep -q "<lse.archunit.version>1.5.1</lse.archunit.version>" lse-bom/pom.xml
  grep -q "<version>1.18.38</version>" tests/lombok-ban-fixture/pom.xml
)
echo "  PASS: all 4 POMs + lse.bom.version updated; dependency versions untouched."

echo "=== 4. ElementTree read_project_version edge cases ==="
python3 - "$SCRIPT" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("bump_version", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
ordered = (
    '<project xmlns="http://maven.apache.org/POM/4.0.0">'
    '  <parent><version>1.2.3</version></parent>'
    '  <properties><version>9.9.9</version></properties>'
    '  <!-- <version>8.8.8</version> -->'
    '  <version>0.4.5</version>'
    '</project>'
)
assert mod.read_project_version(ordered) == "0.4.5"
inherited = (
    '<project xmlns="http://maven.apache.org/POM/4.0.0">'
    '  <parent><version>0.7.8</version></parent>'
    '  <properties><version>9.9.9</version></properties>'
    '</project>'
)
assert mod.read_project_version(inherited) == "0.7.8"
print("  PASS: ElementTree parser handles properties-before-version, comments, namespaces, and parent fallback.")
PY

echo "ALL AUTO-RELEASE TESTS PASSED."
