#!/usr/bin/env bash
set -euo pipefail

# End-to-end test for .github/workflows/lib-release.yml:
# Extracts and executes the ACTUAL "Compute next SemVer", "Bump POMs (multi-module)...",
# and "Deploy immutable artifact ... (manual v* tags)" step scripts against real Maven
# projects, a local bare git remote, and a file:// Maven deploy repository.
#
# Optional env var:
#   MVN_SETTINGS=/path/to/settings.xml  (forwarded only inside this test's wrapper, never committed)

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REAL_MVNW="${REPO_ROOT}/mvnw"
WF_FILE="${REPO_ROOT}/.github/workflows/lib-release.yml"

PARENT_VER="$(python3 - "${REPO_ROOT}/lse-parent/pom.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
def local(tag): return tag.split("}", 1)[-1] if isinstance(tag, str) else ""
root = ET.parse(sys.argv[1]).getroot()
print(next(c.text.strip() for c in root if local(c.tag) == "version"))
PY
)"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

python3 - "$WF_FILE" "$TMP" <<'PY'
import json, pathlib, subprocess, sys
wf_path, out_dir = sys.argv[1], pathlib.Path(sys.argv[2])
wf = json.loads(subprocess.check_output(
    ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))", wf_path],
    text=True,
))
steps = wf["jobs"]["verify-and-release"]["steps"]
(out_dir / "semver.sh").write_text(next(s for s in steps if s["name"].startswith("Compute next SemVer"))["run"])
(out_dir / "release.sh").write_text(next(s for s in steps if s["name"].startswith("Bump POMs (multi-module)"))["run"])
(out_dir / "manual.sh").write_text(next(s for s in steps if "manual v* tags" in s["name"])["run"])
PY

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = "api" ] && [[ "\${2:-}" == repos/Rakshi-72/lse-plat-core/contents/scripts/ci/bump-version.py* ]]; then
  cat "${REPO_ROOT}/scripts/ci/bump-version.py"
  exit 0
fi
echo "\$*" >> "\$GH_CALL_LOG"
SH
chmod +x "$TMP/bin/gh"

write_caller_wf() {
  local dest="$1"
  mkdir -p "$dest/.github/workflows"
  cat > "$dest/.github/workflows/ci.yml" <<'YAML'
jobs:
  ci:
    uses: Rakshi-72/lse-plat-core/.github/workflows/lib-release.yml@v0.1.10
YAML
}

write_mvnw_wrapper() {
  local dest="$1" deploy_dir="$2" log_file="${3:-}"
  cat > "$dest/mvnw" <<SH
#!/usr/bin/env bash
set -euo pipefail
if [ -n "${log_file}" ]; then
  echo "\$*" >> "${log_file}"
fi
args=()
if [ -n "\${MVN_SETTINGS:-}" ]; then
  args+=(-s "\${MVN_SETTINGS}")
fi
for a in "\$@"; do
  if [ "\$a" = "deploy" ]; then
    args+=("-DaltDeploymentRepository=e2e::file://${deploy_dir}")
  fi
done
exec "${REAL_MVNW}" "\${args[@]}" "\$@"
SH
  chmod +x "$dest/mvnw"
}

git_init_and_push_base() {
  local bare="$1" work="$2"
  write_caller_wf "$work"
  git init -q --bare -b main "$bare"
  git -C "$work" init -q -b main
  git -C "$work" config user.name "LSE Test"
  git -C "$work" config user.email "test@lse.local"
  git -C "$work" remote add origin "$bare"
  git -C "$work" add .
  git -C "$work" commit -q -m "chore: initial 0.1.0"
  git -C "$work" tag -a v0.1.0 -m "Release v0.1.0"
  git -C "$work" push -q origin main refs/tags/v0.1.0
}

run_semver() {
  local work="$1" out_file="$2"
  : > "$out_file"
  (
    cd "$work"
    PATH="$TMP/bin:$PATH" \
      PLATFORM_REF_INPUT="" \
      PLAT_CORE_READ_TOKEN="dummy-token" \
      GITHUB_OUTPUT="$out_file" \
      bash "$TMP/semver.sh"
  )
}

read_out() {
  grep -E "^${2}=" "$1" | tail -n1 | cut -d= -f2-
}

run_release() {
  local work="$1" next_ver="$2" tag="$3" extra_props="$4" push_main="$5" gh_log="$6"
  (
    cd "$work"
    PATH="$TMP/bin:$PATH" \
      GH_CALL_LOG="$gh_log" \
      NEXT_VERSION="$next_ver" \
      RELEASE_TAG="$tag" \
      EXTRA_VERSION_PROPS="$extra_props" \
      PUSH_TO_MAIN="$push_main" \
      GITHUB_ACTOR="test-bot" \
      GITHUB_TOKEN="dummy-token" \
      GH_TOKEN="dummy-token" \
      bash "$TMP/release.sh"
  )
}

pom_xml_val() {
  python3 - "$1" "$2" <<'PY'
import sys, xml.etree.ElementTree as ET
def local(t): return t.split("}", 1)[-1] if isinstance(t, str) else ""
cur = ET.parse(sys.argv[1]).getroot()
for part in sys.argv[2].split("/"):
    cur = next((c for c in cur if local(c.tag) == part), None)
    if cur is None:
        print("")
        raise SystemExit(0)
print((cur.text or "").strip())
PY
}

echo "=== E2E Scenario A: Pattern 1 push-to-main multi-module (v0.1.0 -> v0.1.1 -> v0.1.2) ==="
MM_BARE="$TMP/mm-origin.git"
MM_WORK="$TMP/mm-work"
MM_DEPLOY="$TMP/mm-deploy"
MM_GH="$TMP/mm-gh.log"
MM_OUT="$TMP/mm.out"
mkdir -p "$MM_WORK/mod-a/src/main/java/com/lse/e2e" \
         "$MM_WORK/mod-b/src/main/java/com/lse/e2e" \
         "$MM_WORK/mod-opt/src/main/java/com/lse/e2e" \
         "$MM_DEPLOY"
: > "$MM_GH"

# Intentionally place <properties> BEFORE <version> to prove ElementTree SemVer parser is order-independent.
# Shadow <lib.version> in an inactive profile to prove -DautoLinkItems=false targets only root <properties>.
cat > "$MM_WORK/pom.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent>
    <groupId>com.lse</groupId>
    <artifactId>lse-service-parent</artifactId>
    <version>${PARENT_VER}</version>
    <relativePath/>
  </parent>
  <artifactId>lse-e2e-root</artifactId>
  <packaging>pom</packaging>
  <properties>
    <lib.version>0.1.0</lib.version>
    <same.version>0.1.1</same.version>
    <unrelated.version>9.9.9</unrelated.version>
  </properties>
  <version>0.1.0</version>
  <modules>
    <module>mod-a</module>
    <module>mod-b</module>
  </modules>
  <dependencyManagement>
    <dependencies>
      <dependency>
        <groupId>com.lse</groupId>
        <artifactId>lse-e2e-mod-a</artifactId>
        <version>\${lib.version}</version>
      </dependency>
    </dependencies>
  </dependencyManagement>
  <profiles>
    <profile>
      <id>inactive-shadow</id>
      <properties>
        <lib.version>0.1.0</lib.version>
      </properties>
    </profile>
    <profile>
      <id>optional-mod</id>
      <modules>
        <module>mod-opt</module>
      </modules>
    </profile>
  </profiles>
</project>
EOF

cat > "$MM_WORK/mod-a/pom.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent>
    <groupId>com.lse</groupId>
    <artifactId>lse-e2e-root</artifactId>
    <version>0.1.0</version>
  </parent>
  <artifactId>lse-e2e-mod-a</artifactId>
</project>
EOF
cat > "$MM_WORK/mod-a/src/main/java/com/lse/e2e/Greeting.java" <<'JAVA'
package com.lse.e2e;

/** Minimal fixture record. */
public record Greeting(String value) {}
JAVA

cat > "$MM_WORK/mod-b/pom.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent>
    <groupId>com.lse</groupId>
    <artifactId>lse-e2e-root</artifactId>
    <version>0.1.0</version>
  </parent>
  <artifactId>lse-e2e-mod-b</artifactId>
  <dependencies>
    <dependency>
      <groupId>com.lse</groupId>
      <artifactId>lse-e2e-mod-a</artifactId>
    </dependency>
  </dependencies>
</project>
EOF
cat > "$MM_WORK/mod-b/src/main/java/com/lse/e2e/Printer.java" <<'JAVA'
package com.lse.e2e;

/** Minimal fixture consumer. */
public final class Printer {
  private Printer() {}

  public static String format(Greeting greeting) {
    return greeting.value();
  }
}
JAVA

cat > "$MM_WORK/mod-opt/pom.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent>
    <groupId>com.lse</groupId>
    <artifactId>lse-e2e-root</artifactId>
    <version>0.1.0</version>
  </parent>
  <artifactId>lse-e2e-mod-opt</artifactId>
</project>
EOF
cat > "$MM_WORK/mod-opt/src/main/java/com/lse/e2e/OptionalMarker.java" <<'JAVA'
package com.lse.e2e;

/** Minimal optional profile fixture. */
public record OptionalMarker(String id) {}
JAVA

write_mvnw_wrapper "$MM_WORK" "$MM_DEPLOY"
git_init_and_push_base "$MM_BARE" "$MM_WORK"

# Commit B on main -> Pattern 1 releases v0.1.1 and advances origin/main atomically
echo "change B" > "$MM_WORK/README.md"
git -C "$MM_WORK" add README.md
git -C "$MM_WORK" commit -q -m "fix: add readme note"
git -C "$MM_WORK" push -q origin main

run_semver "$MM_WORK" "$MM_OUT"
test "$(read_out "$MM_OUT" next_version)" = "0.1.1"
test "$(read_out "$MM_OUT" tag)" = "v0.1.1"
test "$(read_out "$MM_OUT" bump)" = "patch"

MULTILINE_PROPS=$'lib.version,\n  same.version, lib.version,'
run_release "$MM_WORK" "0.1.1" "v0.1.1" "$MULTILINE_PROPS" "true" "$MM_GH"

TAG1_COMMIT="$(git -C "$MM_BARE" rev-parse 'refs/tags/v0.1.1^{commit}')"
MAIN1_COMMIT="$(git -C "$MM_BARE" rev-parse refs/heads/main)"
test "$MAIN1_COMMIT" = "$TAG1_COMMIT"
test "$(pom_xml_val "$MM_WORK/pom.xml" "version")" = "0.1.1"
test "$(pom_xml_val "$MM_WORK/pom.xml" "properties/lib.version")" = "0.1.1"
test "$(pom_xml_val "$MM_WORK/pom.xml" "properties/same.version")" = "0.1.1"
test "$(pom_xml_val "$MM_WORK/pom.xml" "properties/unrelated.version")" = "9.9.9"
test "$(pom_xml_val "$MM_WORK/pom.xml" "profiles/profile/properties/lib.version")" = "0.1.0"
test "$(pom_xml_val "$MM_WORK/mod-a/pom.xml" "parent/version")" = "0.1.1"
test "$(pom_xml_val "$MM_WORK/mod-b/pom.xml" "parent/version")" = "0.1.1"
test "$(pom_xml_val "$MM_WORK/mod-opt/pom.xml" "parent/version")" = "0.1.1"
test -f "$MM_DEPLOY/com/lse/lse-e2e-root/0.1.1/lse-e2e-root-0.1.1.pom"
test -f "$MM_DEPLOY/com/lse/lse-e2e-mod-a/0.1.1/lse-e2e-mod-a-0.1.1.jar"
test -f "$MM_DEPLOY/com/lse/lse-e2e-mod-b/0.1.1/lse-e2e-mod-b-0.1.1.jar"
test "$(pom_xml_val "$MM_DEPLOY/com/lse/lse-e2e-root/0.1.1/lse-e2e-root-0.1.1.pom" "properties/lib.version")" = "0.1.1"
test "$(pom_xml_val "$MM_DEPLOY/com/lse/lse-e2e-mod-b/0.1.1/lse-e2e-mod-b-0.1.1.pom" "parent/version")" = "0.1.1"
grep -Fxq "release create v0.1.1 --generate-notes --title v0.1.1" "$MM_GH"

# Consecutive commit D on top of origin/main (0.1.1) -> must compute and push v0.1.2
echo "change D" >> "$MM_WORK/README.md"
git -C "$MM_WORK" add README.md
git -C "$MM_WORK" commit -q -m "feat: second change"
git -C "$MM_WORK" push -q origin main
test "$(git -C "$MM_WORK" log v0.1.1..HEAD --format=%s)" = "feat: second change"

run_semver "$MM_WORK" "$MM_OUT"
test "$(read_out "$MM_OUT" next_version)" = "0.1.2"
run_release "$MM_WORK" "0.1.2" "v0.1.2" "$MULTILINE_PROPS" "true" "$MM_GH"

TAG2_COMMIT="$(git -C "$MM_BARE" rev-parse 'refs/tags/v0.1.2^{commit}')"
test "$(git -C "$MM_BARE" rev-parse refs/heads/main)" = "$TAG2_COMMIT"
test -f "$MM_DEPLOY/com/lse/lse-e2e-mod-b/0.1.2/lse-e2e-mod-b-0.1.2.jar"
test "$(pom_xml_val "$MM_DEPLOY/com/lse/lse-e2e-root/0.1.2/lse-e2e-root-0.1.2.pom" "properties/same.version")" = "0.1.2"
grep -Fxq "release create v0.1.2 --generate-notes --title v0.1.2" "$MM_GH"
echo "  PASS: Pattern 1 push-to-main v0.1.0 -> v0.1.1 -> v0.1.2 synced POMs, tags, and deployed jars."

echo "=== E2E Scenario B: Fail-before-deploy guards (invalid prop & moved main) ==="
BAD_DEPLOY="$TMP/bad-deploy"
BAD_GH="$TMP/bad-gh.log"
mkdir -p "$BAD_DEPLOY"
: > "$BAD_GH"
BAD_WORK="$TMP/bad-work"
cp -R "$MM_WORK" "$BAD_WORK"
write_mvnw_wrapper "$BAD_WORK" "$BAD_DEPLOY"

if run_release "$BAD_WORK" "0.1.3" "v0.1.3" "typo.version" "true" "$BAD_GH" >/dev/null 2>&1; then
  echo "  FAIL: expected invalid version-properties to abort before deploy!" >&2
  exit 1
fi
test -z "$(ls -A "$BAD_DEPLOY")"
test ! -s "$BAD_GH"

# Simulate origin/main moving ahead before deploy
MOVED_WORK="$TMP/moved-work"
cp -R "$MM_WORK" "$MOVED_WORK"
git -C "$MOVED_WORK" commit -q --allow-empty -m "fix: concurrent merge"
git -C "$MOVED_WORK" push -q origin main
MOVED_MAIN="$(git -C "$MM_BARE" rev-parse refs/heads/main)"
write_mvnw_wrapper "$BAD_WORK" "$BAD_DEPLOY"
if run_release "$BAD_WORK" "0.1.3" "v0.1.3" "$MULTILINE_PROPS" "true" "$BAD_GH" >/dev/null 2>&1; then
  echo "  FAIL: expected moved origin/main to abort before deploy!" >&2
  exit 1
fi
test -z "$(ls -A "$BAD_DEPLOY")"
test ! -s "$BAD_GH"
test "$(git -C "$MM_BARE" rev-parse refs/heads/main)" = "$MOVED_MAIN"
if git -C "$MM_BARE" rev-parse --verify -q refs/tags/v0.1.3 >/dev/null; then
  echo "  FAIL: tag v0.1.3 must not exist after pre-deploy abort!" >&2
  exit 1
fi
echo "  PASS: invalid version-properties and moved origin/main aborted before deploy or tag."

echo "=== E2E Scenario C: Tag-only single-module (push-to-main=false) ==="
SM_BARE="$TMP/sm-origin.git"
SM_WORK="$TMP/sm-work"
SM_DEPLOY="$TMP/sm-deploy"
SM_GH="$TMP/sm-gh.log"
SM_OUT="$TMP/sm.out"
mkdir -p "$SM_WORK/src/main/java/com/lse/e2e" "$SM_DEPLOY"
: > "$SM_GH"

cat > "$SM_WORK/pom.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent>
    <groupId>com.lse</groupId>
    <artifactId>lse-service-parent</artifactId>
    <version>${PARENT_VER}</version>
    <relativePath/>
  </parent>
  <artifactId>lse-e2e-single</artifactId>
  <version>0.1.0</version>
</project>
EOF
cat > "$SM_WORK/src/main/java/com/lse/e2e/Single.java" <<'JAVA'
package com.lse.e2e;

/** Minimal single-module fixture. */
public record Single(String name) {}
JAVA
write_mvnw_wrapper "$SM_WORK" "$SM_DEPLOY"
git_init_and_push_base "$SM_BARE" "$SM_WORK"

echo "sm change" > "$SM_WORK/README.md"
git -C "$SM_WORK" add README.md
git -C "$SM_WORK" commit -q -m "fix: single-module update"
SM_B="$(git -C "$SM_WORK" rev-parse HEAD)"
git -C "$SM_WORK" push -q origin main

run_semver "$SM_WORK" "$SM_OUT"
test "$(read_out "$SM_OUT" next_version)" = "0.1.1"
run_release "$SM_WORK" "0.1.1" "v0.1.1" "" "false" "$SM_GH"

test "$(git -C "$SM_BARE" rev-parse refs/heads/main)" = "$SM_B"
test -f "$SM_DEPLOY/com/lse/lse-e2e-single/0.1.1/lse-e2e-single-0.1.1.jar"
test "$(pom_xml_val "$SM_DEPLOY/com/lse/lse-e2e-single/0.1.1/lse-e2e-single-0.1.1.pom" "version")" = "0.1.1"
grep -Fxq "release create v0.1.1 --generate-notes --title v0.1.1" "$SM_GH"
echo "  PASS: tag-only single-module release v0.1.1 kept main at B and published tag."

echo "=== E2E Scenario D: Manual v* tag checks (mismatch blocks deploy; \${revision} resolves) ==="
MAN_DEPLOY="$TMP/man-deploy"
MAN_MVN_LOG="$TMP/man-mvn.log"
MAN_ERR="$TMP/man-err.log"
mkdir -p "$MAN_DEPLOY"
: > "$MAN_MVN_LOG"
write_mvnw_wrapper "$SM_WORK" "$MAN_DEPLOY" "$MAN_MVN_LOG"
if (cd "$SM_WORK" && GITHUB_REF_NAME="v0.9.9" bash "$TMP/manual.sh") >"$MAN_ERR" 2>&1; then
  echo "  FAIL: expected manual tag v0.9.9 mismatch against pom.xml 0.1.1 to fail!" >&2
  exit 1
fi
grep -Fq "Tag v0.9.9 expects pom.xml version 0.9.9, found 0.1.1" "$MAN_ERR"
if grep -Fq "deploy" "$MAN_MVN_LOG"; then
  echo "  FAIL: manual tag mismatch invoked Maven deploy!" >&2
  cat "$MAN_MVN_LOG" >&2
  exit 1
fi
test -z "$(ls -A "$MAN_DEPLOY")"

# Matching property-based version (<version>${revision}</version>) must deploy cleanly
REV_WORK="$TMP/rev-work"
REV_DEPLOY="$TMP/rev-deploy"
mkdir -p "$REV_WORK/src/main/java/com/lse/e2e" "$REV_DEPLOY"
cat > "$REV_WORK/pom.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent>
    <groupId>com.lse</groupId>
    <artifactId>lse-service-parent</artifactId>
    <version>${PARENT_VER}</version>
    <relativePath/>
  </parent>
  <artifactId>lse-e2e-rev</artifactId>
  <version>\${revision}</version>
  <properties>
    <revision>0.2.0</revision>
  </properties>
</project>
EOF
cat > "$REV_WORK/src/main/java/com/lse/e2e/Rev.java" <<'JAVA'
package com.lse.e2e;

/** Minimal property-version fixture. */
public record Rev(String value) {}
JAVA
write_mvnw_wrapper "$REV_WORK" "$REV_DEPLOY"
(cd "$REV_WORK" && GITHUB_REF_NAME="v0.2.0" bash "$TMP/manual.sh")
test -f "$REV_DEPLOY/com/lse/lse-e2e-rev/0.2.0/lse-e2e-rev-0.2.0.jar"
echo "  PASS: mismatched tag blocked before deploy; \${revision} tag v0.2.0 deployed."

echo "=== E2E Scenario E: Atomic push rejected post-deploy records tag & still fails ==="
REC_BARE="$TMP/rec-origin.git"
REC_WORK="$TMP/rec-work"
REC_DEPLOY="$TMP/rec-deploy"
REC_GH="$TMP/rec-gh.log"
mkdir -p "$REC_WORK" "$REC_DEPLOY"
: > "$REC_GH"
cp "$SM_WORK/pom.xml" "$REC_WORK/pom.xml"
mkdir -p "$REC_WORK/src/main/java/com/lse/e2e"
cp "$SM_WORK/src/main/java/com/lse/e2e/Single.java" "$REC_WORK/src/main/java/com/lse/e2e/Single.java"
python3 - "$REC_WORK/pom.xml" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
p.write_text(p.read_text().replace("<version>0.1.1</version>", "<version>0.1.0</version>"))
PY
write_mvnw_wrapper "$REC_WORK" "$REC_DEPLOY"
git_init_and_push_base "$REC_BARE" "$REC_WORK"
cat > "$REC_BARE/hooks/update" <<'HOOK'
#!/usr/bin/env bash
if [ "$1" = "refs/heads/main" ]; then
  echo "rejecting main push to simulate race after pre-deploy check" >&2
  exit 1
fi
HOOK
chmod +x "$REC_BARE/hooks/update"

REC_MAIN_BEFORE="$(git -C "$REC_BARE" rev-parse refs/heads/main)"
REC_ERR="$TMP/rec-err.log"
if run_release "$REC_WORK" "0.1.1" "v0.1.1" "" "true" "$REC_GH" >"$REC_ERR" 2>&1; then
  echo "  FAIL: expected post-deploy atomic push failure to exit non-zero!" >&2
  exit 1
fi
grep -Fq "Atomic push to main+tag failed after deploy" "$REC_ERR"
test "$(git -C "$REC_BARE" rev-parse refs/heads/main)" = "$REC_MAIN_BEFORE"
git -C "$REC_BARE" rev-parse --verify -q refs/tags/v0.1.1 >/dev/null
grep -Fxq "release create v0.1.1 --generate-notes --title v0.1.1" "$REC_GH"
echo "  PASS: post-deploy atomic push failure tagged v0.1.1, created release, and exited non-zero."

echo "ALL LIB-RELEASE END-TO-END TESTS PASSED."
