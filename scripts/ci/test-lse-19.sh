#!/usr/bin/env bash
set -euo pipefail

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "=== 1. Validate YAML, JSON syntax & setup-java auth inputs ==="
for wf in .github/workflows/*.yml examples/caller-quarkus-service.yml; do
  ruby -ryaml -e 'YAML.safe_load(File.read(ARGV[0]))' "$wf"
  echo "  YAML ok: $wf"
done

python3 - <<'PY'
import json, pathlib, re, sys

for wf in sorted(pathlib.Path(".github/workflows").glob("*.yml")):
    txt = wf.read_text()
    for key in ("server-username", "server-password"):
        for match in re.finditer(rf"^\s*{key}:\s*(.+)$", txt, re.M):
            val = match.group(1).strip()
            if "${{" in val:
                sys.exit(f"::error file={wf}::{key} must be an env var NAME (e.g. GITHUB_ACTOR/GITHUB_TOKEN), not an expression: {val}")
print("  setup-java auth input lint ok.")

caller = pathlib.Path("examples/caller-quarkus-service.yml")
lines = caller.read_text().splitlines()
assert len(lines) <= 15, f"Caller workflow exceeds 15 lines ({len(lines)})"
print(f"  Caller ok: {caller} ({len(lines)} lines <= 15)")

preset = json.loads(pathlib.Path("renovate/default.json").read_text())
assert preset.get("customManagers"), "Missing customManagers regex updater"
assert any("org.projectlombok:lombok" in r.get("matchPackageNames", []) and r.get("enabled") is False for r in preset["packageRules"]), "Missing Lombok block in Renovate preset"
print("  Renovate preset JSON ok.")
PY

check_tag_pin() {
  local wf="$1"
  local fail=0
  while IFS= read -r line; do
    local ref="${line##*@}"
    ref="$(echo "$ref" | tr -d '[:space:]"'"'"'')"
    if [[ "$line" != *"@"* ]] || [[ ! "$ref" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      fail=1
    fi
  done < <(grep -E 'uses:[[:space:]]*Rakshi-72/lse-plat-core/\.github/workflows/' "$wf" || true)
  return "$fail"
}

echo "=== 2. Tag-pin lint (positive @v0.1.4 & negative @main) ==="
check_tag_pin examples/caller-quarkus-service.yml
echo "  PASS: @v0.1.4 caller accepted."

sed 's/@v0.1.4/@main/' examples/caller-quarkus-service.yml > "$TMP/bad-caller.yml"
if check_tag_pin "$TMP/bad-caller.yml"; then
  echo "  FAIL: @main caller should have been rejected!" >&2
  exit 1
fi
echo "  PASS: @main caller rejected as expected."

echo "=== 3. ADR-001 slug & catalog-info.yaml negative check ==="
python3 - <<'PY'
import re, sys
def validate(name, comp, layer, arch, catalog_txt):
    if not re.fullmatch(r"lse-ms-(soa|eda|edsoa)-(core|system)-[a-z0-9-]+", name):
        return False
    if f"-{arch}-{layer}-" not in name:
        return False
    if layer == "system" and comp != "edge":
        return False
    if not re.search(rf"^\s*name:\s*{re.escape(name)}\s*$", catalog_txt, re.M):
        return False
    if layer == "system" and not re.search(r"^\s*lse\.io/database:\s*none\s*$", catalog_txt, re.M):
        return False
    return True

good_sys = "metadata:\n  name: lse-ms-soa-system-consumer-api\n  annotations:\n    lse.io/database: none\n"
bad_sys  = "metadata:\n  name: lse-ms-soa-system-consumer-api\n  annotations:\n    lse.io/database: consumer_db\n"
assert validate("lse-ms-soa-system-consumer-api", "edge", "system", "soa", good_sys)
assert not validate("lse-ms-soa-system-consumer-api", "edge", "system", "soa", bad_sys)
assert not validate("lse.lse-ms-soa-core-bad", "commerce", "core", "soa", good_sys)
print("  PASS: catalog & system database:none checks verified.")
PY

echo "=== 4. OpenAPI breaking-change check (dropped response field) ==="
python3 - <<'PY'
import json
base = {"paths": {"/v1/holds": {"post": {"responses": {"201": {"content": {"application/json": {"schema": {"type": "object", "properties": {"holdId": {}, "expiresAt": {}}}}}}}}}}}
head = {"paths": {"/v1/holds": {"post": {"responses": {"201": {"content": {"application/json": {"schema": {"type": "object", "properties": {"holdId": {}}}}}}}}}}}
def response_fields(spec):
    out = {}
    for p, methods in spec.get("paths", {}).items():
        for m, op in methods.items():
            for code, resp in op.get("responses", {}).items():
                props = resp.get("content", {}).get("application/json", {}).get("schema", {}).get("properties", {})
                out[(p, m, code)] = set(props.keys())
    return out
bf, hf = response_fields(base), response_fields(head)
removed = {k: bf[k] - hf.get(k, set()) for k in bf if bf[k] - hf.get(k, set())}
assert removed == {("/v1/holds", "post", "201"): {"expiresAt"}}, f"Unexpected: {removed}"
print(f"  PASS: Detected breaking removal -> {removed}")
PY

echo "=== 5. Stale Mermaid *.mmd drift detection (git diff --exit-code) ==="
mkdir -p "$TMP/repo/docs/state-machines"
(
  cd "$TMP/repo"
  git init -q
  git config user.email "ci@lse.local"
  git config user.name "LSE CI"
  printf "stateDiagram-v2\n  HELD --> CONFIRMED\n" > docs/state-machines/hold.mmd
  git add . && git commit -q -m init
  git diff --exit-code -- docs/state-machines
  printf "stateDiagram-v2\n  HELD --> EXPIRED\n" > docs/state-machines/hold.mmd
  if git diff --exit-code -- docs/state-machines >/dev/null 2>&1; then
    echo "  FAIL: Stale *.mmd was not detected!" >&2
    exit 1
  fi
  echo "  PASS: Stale *.mmd drift detected by git diff --exit-code."
)

echo "=== 6. lib-release.yml multi-module tag-only release & git log range ==="
python3 - <<'PY'
import json, os, pathlib, re, subprocess, tempfile, textwrap

wf = json.loads(subprocess.check_output(
    ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))", ".github/workflows/lib-release.yml"],
    text=True,
))
step = next(s for s in wf["jobs"]["verify-and-release"]["steps"] if "Bump POMs (multi-module)" in s["name"])
assert "git push origin HEAD:main" not in step["run"], "lib-release.yml must not push directly to protected main"
assert 'git push origin "refs/tags/${RELEASE_TAG}"' in step["run"], "Missing tag push"
m = re.search(r"python3 - <<'PY'\n(.*?)\nPY", step["run"], re.S)
assert m, "Could not extract Python bump script from lib-release.yml"
bump_code = textwrap.dedent(m.group(1))

with tempfile.TemporaryDirectory() as td:
    root = pathlib.Path(td)
    (root / "pom.xml").write_text(
        '<project xmlns="http://maven.apache.org/POM/4.0.0">\n'
        "  <parent><groupId>com.lse</groupId><artifactId>lse-service-parent</artifactId><version>0.1.6</version><relativePath/></parent>\n"
        "  <artifactId>lse-lib-core-platform-base</artifactId>\n"
        "  <version>0.1.0</version>\n"
        "  <packaging>pom</packaging>\n"
        "  <modules>\n"
        "    <module>mod-parent</module>\n"
        "    <module>mod-lib</module>\n"
        "    <module>mod-ext-parent</module>\n"
        "    <module>mod-mid</module>\n"
        "    <!-- <module>retired</module> -->\n"
        "  </modules>\n"
        "  <properties>\n"
        "    <lse.platform.base.version>0.1.0</lse.platform.base.version>\n"
        "    <already.target.version>0.1.1</already.target.version>\n"
        "    <external.version>0.1.0</external.version>\n"
        "    <lse.assertj.version>3.27.7</lse.assertj.version>\n"
        "  </properties>\n"
        "  <profiles><profile><id>opt</id><properties><profile.only.version>0.1.0</profile.only.version></properties></profile></profiles>\n"
        "  <dependencyManagement><dependencies>\n"
        "    <dependency><groupId>com.lse</groupId><artifactId>mod-lib</artifactId><version>${lse.platform.base.version}</version></dependency>\n"
        "    <dependency><groupId>org.unrelated</groupId><artifactId>mod-lib</artifactId><version>${external.version}</version></dependency>\n"
        "    <dependency><groupId>com.lse</groupId><artifactId>mod-mid</artifactId><version>${profile.only.version}</version></dependency>\n"
        "    <dependency><groupId>org.assertj</groupId><artifactId>assertj-core</artifactId><version>${lse.assertj.version}</version></dependency>\n"
        "  </dependencies></dependencyManagement>\n"
        "</project>\n"
    )
    # Sibling parent + sibling lib inheriting sibling parent (#7)
    (root / "mod-parent").mkdir()
    (root / "mod-parent" / "pom.xml").write_text(
        "<project>\n"
        "  <parent><groupId>com.lse</groupId><artifactId>lse-lib-core-platform-base</artifactId><version>0.1.0</version></parent>\n"
        "  <artifactId>mod-parent</artifactId>\n"
        "</project>\n"
    )
    (root / "mod-lib").mkdir()
    (root / "mod-lib" / "pom.xml").write_text(
        "<project>\n"
        "  <parent><groupId>com.lse</groupId><artifactId>mod-parent</artifactId><version>0.1.0</version></parent>\n"
        "  <artifactId>mod-lib</artifactId>\n"
        "</project>\n"
    )
    # External parent sharing root's artifactId (#1)
    (root / "mod-ext-parent").mkdir()
    (root / "mod-ext-parent" / "pom.xml").write_text(
        "<project>\n"
        "  <parent><groupId>org.external</groupId><artifactId>lse-lib-core-platform-base</artifactId><version>8.0.0</version></parent>\n"
        "  <groupId>com.lse</groupId>\n"
        "  <artifactId>mod-ext-parent</artifactId>\n"
        "  <version>0.1.0</version>\n"
        "</project>\n"
    )
    # Independent nested module version (#2)
    (root / "mod-mid" / "mod-mid-child").mkdir(parents=True)
    (root / "mod-mid" / "pom.xml").write_text(
        "<project>\n"
        "  <parent><groupId>com.lse</groupId><artifactId>lse-lib-core-platform-base</artifactId><version>0.1.0</version></parent>\n"
        "  <artifactId>mod-mid</artifactId>\n"
        "  <version>2.0.0</version>\n"
        "  <packaging>pom</packaging>\n"
        "  <modules><module>mod-mid-child</module></modules>\n"
        "</project>\n"
    )
    (root / "mod-mid" / "mod-mid-child" / "pom.xml").write_text(
        "<project>\n"
        "  <parent><groupId>com.lse</groupId><artifactId>mod-mid</artifactId><version>2.0.0</version></parent>\n"
        "  <artifactId>mod-mid-child</artifactId>\n"
        "</project>\n"
    )
    env = dict(os.environ, NEXT_VERSION="0.1.1", EXTRA_VERSION_PROPS="already.target.version")
    subprocess.run(["python3", "-c", bump_code], cwd=root, env=env, check=True)
    r_txt = (root / "pom.xml").read_text()
    assert "<version>0.1.6</version>" in r_txt, "External parent version must stay untouched!"
    assert "<version>0.1.1</version>" in r_txt, "Root project version not bumped!"
    assert "<lse.platform.base.version>0.1.1</lse.platform.base.version>" in r_txt, "Module prop not bumped!"
    assert "<already.target.version>0.1.1</already.target.version>" in r_txt, "Explicit already-target prop failed!"
    assert "<external.version>0.1.0</external.version>" in r_txt, "Unrelated org.unrelated:mod-lib prop modified!"
    assert "<profile.only.version>0.1.0</profile.only.version>" in r_txt, "Profile property should not be modified!"
    assert "<lse.assertj.version>3.27.7</lse.assertj.version>" in r_txt, "Unrelated dep prop modified!"
    assert "<!-- <module>retired</module> -->" in r_txt, "XML comment must be preserved!"
    assert "<version>0.1.1</version>" in (root / "mod-parent" / "pom.xml").read_text()
    assert "<version>0.1.1</version>" in (root / "mod-lib" / "pom.xml").read_text(), "Sibling parent ref not bumped!"
    ext_txt = (root / "mod-ext-parent" / "pom.xml").read_text()
    assert "<version>8.0.0</version>" in ext_txt, "External parent groupId version corrupted!"
    assert "<version>0.1.1</version>" in ext_txt, "mod-ext-parent own version not bumped!"
    mid_txt = (root / "mod-mid" / "pom.xml").read_text()
    assert "<version>0.1.1</version>" in mid_txt, "mod-mid parent ref not bumped!"
    assert "<version>2.0.0</version>" in mid_txt, "mod-mid independent version corrupted!"
    assert "<version>2.0.0</version>" in (root / "mod-mid" / "mod-mid-child" / "pom.xml").read_text(), "mod-mid-child parent version corrupted!"

    # Verify detached release tag graph: next commit D on main yields only D in v0.1.1..main
    g = lambda *a: subprocess.check_output(["git", *a], cwd=root, text=True).strip()
    g("init", "-q", "-b", "main")
    g("config", "user.email", "ci@lse.local")
    g("config", "user.name", "LSE CI")
    g("add", ".")
    g("commit", "-q", "-m", "chore: base")
    g("tag", "v0.1.0")
    (root / "README.md").write_text("merge B\n")
    g("add", "README.md")
    g("commit", "-q", "-m", "fix: change B")
    main_b = g("rev-parse", "HEAD")
    (root / "pom.xml").write_text(r_txt + "\n")
    g("add", "pom.xml")
    g("commit", "-q", "-m", "chore(release): v0.1.1 [skip release]")
    g("tag", "v0.1.1")
    g("checkout", "-q", "-B", "main", main_b)
    (root / "README.md").write_text("merge D\n")
    g("add", "README.md")
    g("commit", "-q", "-m", "fix: change D")
    log = g("log", "v0.1.1..HEAD", "--format=%s")
    assert log == "fix: change D", f"Expected only D in v0.1.1..HEAD, got: {log!r}"
print("  PASS: multi-module POM bump (incl. all edge cases) + detached tag git log verified.")
PY

echo "ALL LSE-19 LOCAL VERIFICATION CHECKS PASSED."
