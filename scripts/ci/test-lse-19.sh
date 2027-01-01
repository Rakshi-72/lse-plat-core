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
assert not preset.get("customManagers"), "Reusable workflow refs must not be managed by both custom.regex and github-actions"
assert any("github-actions" in r.get("matchManagers", []) for r in preset["packageRules"]), "Missing github-actions update policy"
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

echo "=== 2. Tag-pin lint (positive @vX.Y.Z & negative @main) ==="
check_tag_pin examples/caller-quarkus-service.yml
echo "  PASS: pinned caller accepted."

sed -E 's/@v[0-9]+\.[0-9]+\.[0-9]+/@main/' examples/caller-quarkus-service.yml > "$TMP/bad-caller.yml"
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
job = wf["jobs"]["verify-and-release"]
assert job["concurrency"]["cancel-in-progress"] is False, "Expected concurrency cancel-in-progress: false"
on_cfg = wf.get("on") or wf.get("true")
assert on_cfg["workflow_call"]["inputs"]["push-to-main"]["default"] is False, "push-to-main should default to false"
step = next(s for s in job["steps"] if "Bump POMs (multi-module)" in s["name"])
run = step["run"]
assert "org.codehaus.mojo:versions-maven-plugin:2.26.0:set" in run, "Expected pinned versions-maven-plugin:set"
assert "-DprocessAllModules=true" in run, "Expected -DprocessAllModules=true"
assert "org.codehaus.mojo:versions-maven-plugin:2.26.0:set-property" in run, "Expected pinned set-property for EXTRA_VERSION_PROPS"
assert "-DautoLinkItems=false" in run, "Expected -DautoLinkItems=false so active profile properties cannot hijack root updates"
assert "git push origin HEAD:main" not in run, "Must use --atomic push behind PUSH_TO_MAIN guard"
assert 'git push --atomic origin HEAD:refs/heads/main "refs/tags/${RELEASE_TAG}"' in run, "Missing atomic push-to-main"
assert 'git push origin "refs/tags/${RELEASE_TAG}"' in run, "Missing tag-only push"
assert run.index("git ls-remote origin refs/heads/main") < run.index("./mvnw -B -DskipTests deploy"), "Moved-main check must run BEFORE deploy"
assert run.index("git diff --quiet -- ':(glob)**/pom.xml'") < run.index("./mvnw -B -DskipTests deploy"), "Changed-POM guard must run BEFORE deploy"

m_add = re.search(r"^(git add -u -- .+)$", run, re.M)
assert m_add and m_add.group(1).strip() == "git add -u -- ':(glob)**/pom.xml'", f"Unexpected git add command: {m_add.group(1) if m_add else None!r}"
git_add_cmd = m_add.group(1).strip()

m_val = re.search(r"python3 - <<'PY'\n(.*?)\n\s*PY", run, re.S)
assert m_val, "Expected root version-properties validator script before versions:set"
validator_code = textwrap.dedent(m_val.group(1))
assert run.index("python3 - <<'PY'") < run.index("versions-maven-plugin:2.26.0:set"), "Property validation must run before versions:set and deploy"

assert "while IFS= read -r prop; do" in run and 'done <<< "${VALIDATED_PROPS}"' in run, "Expected loop to iterate validated newline-delimited list"

# Test root version-properties validator + multiline/duplicate handling (declared/already-at-target ok; missing or profile/plugin-only rejected)
with tempfile.TemporaryDirectory() as td:
    root = pathlib.Path(td)
    (root / "pom.xml").write_text(
        '<project xmlns="http://maven.apache.org/POM/4.0.0">\n'
        "  <build><plugins><plugin><configuration><properties><plugin.only.version>0.1.0</plugin.only.version></properties></configuration></plugin></plugins></build>\n"
        "  <properties><lib.version>0.1.0</lib.version><same.version>0.1.1</same.version><!-- comment --></properties>\n"
        "  <profiles><profile><id>opt</id><activation><activeByDefault>true</activeByDefault></activation>"
        "<properties><profile.only.version>0.1.0</profile.only.version></properties></profile></profiles>\n"
        "</project>\n"
    )
    ok = subprocess.run(["python3", "-c", validator_code], cwd=root, env=dict(os.environ, EXTRA_VERSION_PROPS="lib.version,\n same.version, lib.version,"), capture_output=True, text=True)
    assert ok.returncode == 0, f"Valid declared props rejected: {ok.stderr}"
    assert ok.stdout.splitlines() == ["lib.version", "same.version"], f"Unexpected validated list: {ok.stdout!r}"
    for bad in ("typo.version", "profile.only.version", "plugin.only.version"):
        res = subprocess.run(["python3", "-c", validator_code], cwd=root, env=dict(os.environ, EXTRA_VERSION_PROPS=f"lib.version,\n {bad}"), capture_output=True, text=True)
        assert res.returncode != 0 and bad in res.stderr, f"Expected failure for {bad}, got rc={res.returncode} stderr={res.stderr!r}"

# Test actual git add command on both single-module and multi-module repos
for label, files, expected in (
    ("single-module", ["pom.xml"], ["pom.xml"]),
    ("multi-module", ["pom.xml", "mod/pom.xml", "mod/deep/pom.xml"], ["mod/deep/pom.xml", "mod/pom.xml", "pom.xml"]),
):
    with tempfile.TemporaryDirectory() as td:
        root = pathlib.Path(td)
        g = lambda *a: subprocess.check_output(["git", *a], cwd=root, text=True).strip()
        g("init", "-q", "-b", "main")
        g("config", "user.email", "ci@lse.local")
        g("config", "user.name", "LSE CI")
        for rel in files + ["other.txt"]:
            p = root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text("v0\n")
        g("add", ".")
        g("commit", "-q", "-m", "init")
        for rel in files + ["other.txt"]:
            (root / rel).write_text("v1\n")
        subprocess.run(["bash", "-c", git_add_cmd], cwd=root, check=True)
        staged = sorted(g("diff", "--cached", "--name-only").splitlines())
        assert staged == sorted(expected), f"{label}: expected {expected}, got {staged}"

# Verify detached release tag graph: next commit D on main yields only D in v0.1.1..HEAD
with tempfile.TemporaryDirectory() as td:
    root = pathlib.Path(td)
    g = lambda *a: subprocess.check_output(["git", *a], cwd=root, text=True).strip()
    g("init", "-q", "-b", "main")
    g("config", "user.email", "ci@lse.local")
    g("config", "user.name", "LSE CI")
    (root / "pom.xml").write_text("<project><version>0.1.0</version></project>\n")
    g("add", ".")
    g("commit", "-q", "-m", "chore: base")
    g("tag", "v0.1.0")
    (root / "README.md").write_text("merge B\n")
    g("add", "README.md")
    g("commit", "-q", "-m", "fix: change B")
    main_b = g("rev-parse", "HEAD")
    (root / "pom.xml").write_text("<project><version>0.1.1</version></project>\n")
    g("add", "pom.xml")
    g("commit", "-q", "-m", "chore(release): v0.1.1 [skip release]")
    g("tag", "v0.1.1")
    g("checkout", "-q", "-B", "main", main_b)
    (root / "README.md").write_text("merge D\n")
    g("add", "README.md")
    g("commit", "-q", "-m", "fix: change D")
    log = g("log", "v0.1.1..HEAD", "--format=%s")
    assert log == "fix: change D", f"Expected only D in v0.1.1..HEAD, got: {log!r}"
print("  PASS: property validation, -DautoLinkItems=false, single+multi-module git add, & detached tag verified.")
PY

echo "=== 7. Real Maven multi-module release integration ==="
bash scripts/ci/test-multimodule-release.sh

echo "=== 8. SonarQube Cloud + JaCoCo PR coverage step contract (LSE-60) ==="
python3 - <<'PY'
import json, re, subprocess

def eval_gha_expr(raw, ctx):
    expr = raw.strip()
    assert expr.startswith("${{") and expr.endswith("}}"), f"Expected GHA expression, got: {expr!r}"
    expr = expr[3:-2].strip()
    expr = re.sub(r"\s+", " ", expr)
    expr = expr.replace("&&", " and ").replace("||", " or ")
    expr = re.sub(r"!(?!=)", " not ", expr)
    expr = re.sub(r"\binputs\.sonar-enabled\b", "sonar_enabled", expr)
    expr = re.sub(r"\bgithub\.event_name\b", "event_name", expr)
    expr = re.sub(r"\bgithub\.ref\b", "ref", expr)
    expr = re.sub(r"\bgithub\.event\.head_commit\.message\b", "head_msg", expr)
    expr = re.sub(r"\bgithub\.event\.pull_request\.head\.repo\.full_name\b", "pr_head_repo", expr)
    expr = re.sub(r"\bgithub\.repository\b", "repo", expr)
    env = dict(
        ctx,
        contains=lambda s, sub: sub in s,
        startsWith=lambda s, pre: s.startswith(pre),
    )
    return bool(eval(expr, {"__builtins__": {}}, env))

truth_table = [
    ("disabled main push", dict(sonar_enabled=False, event_name="push", ref="refs/heads/main", head_msg="feat: x", pr_head_repo="", repo="o/r"), False),
    ("disabled same-repo PR", dict(sonar_enabled=False, event_name="pull_request", ref="refs/pull/1/merge", head_msg="", pr_head_repo="o/r", repo="o/r"), False),
    ("enabled fork PR", dict(sonar_enabled=True, event_name="pull_request", ref="refs/pull/1/merge", head_msg="", pr_head_repo="fork/r", repo="o/r"), False),
    ("enabled tag push", dict(sonar_enabled=True, event_name="push", ref="refs/tags/v0.1.0", head_msg="feat: x", pr_head_repo="", repo="o/r"), False),
    ("enabled chore(release) push", dict(sonar_enabled=True, event_name="push", ref="refs/heads/main", head_msg="chore(release): v0.1.1", pr_head_repo="", repo="o/r"), False),
    ("enabled [skip release] push", dict(sonar_enabled=True, event_name="push", ref="refs/heads/main", head_msg="fix: y [skip release]", pr_head_repo="", repo="o/r"), False),
    ("enabled eligible main push", dict(sonar_enabled=True, event_name="push", ref="refs/heads/main", head_msg="feat: x", pr_head_repo="", repo="o/r"), True),
    ("enabled same-repo PR", dict(sonar_enabled=True, event_name="pull_request", ref="refs/pull/1/merge", head_msg="", pr_head_repo="o/r", repo="o/r"), True),
]

for path in (
    ".github/workflows/lib-release.yml",
    ".github/workflows/quarkus-service.yml",
):
    wf = json.loads(subprocess.check_output(
        ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))", path],
        text=True,
    ))
    on_cfg = wf.get("on") or wf.get("true")
    inputs = on_cfg["workflow_call"]["inputs"]
    secrets = on_cfg["workflow_call"]["secrets"]
    assert inputs["sonar-enabled"]["default"] is False, f"{path}: sonar-enabled must default to false"
    assert secrets["SONAR_TOKEN"]["required"] is False, f"{path}: SONAR_TOKEN must be optional"
    steps = next(iter(wf["jobs"].values()))["steps"]
    verify_steps = [s for s in steps if "SonarQube Cloud analysis" in s["name"]]
    assert len(verify_steps) == 1, f"{path}: expected verify & Sonar combined in a single step"
    step = verify_steps[0]
    assert step["env"]["SONAR_TOKEN"] == "${{ secrets.SONAR_TOKEN }}", f"{path}: SONAR_TOKEN must be passed via env"
    cond = step["env"]["SONAR_ELIGIBLE"]
    for label, ctx, expected in truth_table:
        got = eval_gha_expr(cond, ctx)
        assert got is expected, f"{path}: SONAR_ELIGIBLE case '{label}' expected {expected}, got {got}"
    run = step["run"]
    assert "secrets.SONAR_TOKEN" not in run, f"{path}: never interpolate secrets directly into run script"
    assert re.search(r"-B -ntp verify\s+org\.sonarsource\.scanner\.maven:sonar-maven-plugin:5\.9\.0\.7382:sonar", run), (
        f"{path}: sonar:sonar must execute in the SAME Maven session as verify"
    )
    assert "-Dsonar.coverage.jacoco.xmlReportPaths=target/site/jacoco/jacoco.xml" in run, f"{path}: missing JaCoCo XML report path"
    for flag in ("-Dsonar.pullrequest.key=", "-Dsonar.pullrequest.branch=", "-Dsonar.pullrequest.base="):
        assert flag in run, f"{path}: missing PR coverage flag {flag}"
    subprocess.run(["bash", "-n"], input=run, text=True, check=True)
    print(f"  PASS: {path} same-session SonarQube Cloud + JaCoCo PR step & gating truth table verified.")
PY

echo "=== 9. LSE-80 deduplication, versions:set, PR-edit skip, pins & actionlint ==="
python3 - <<'PY'
import json, pathlib, re, subprocess

def load_wf(path):
    return json.loads(subprocess.check_output(
        ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))", path],
        text=True,
    ))

# 9a. Single SemVer script (no duplicated inline Python SemVer logic in workflows)
for path, step_match in (
    (".github/workflows/lib-release.yml", "Compute next SemVer"),
    (".github/workflows/quarkus-service.yml", "Stage 7d"),
):
    raw = pathlib.Path(path).read_text()
    assert "BREAKING[ -]CHANGE:" not in raw and "def pv(" not in raw, f"{path}: duplicated inline SemVer script found"
    wf = load_wf(path)
    steps = next(iter(wf["jobs"].values()))["steps"]
    step = next(s for s in steps if step_match in s["name"])
    run = step["run"]
    assert "scripts/ci/bump-version.py" in run and "--compute-only" in run, f"{path}: must invoke bump-version.py --compute-only"
    assert "secrets.PLAT_CORE_READ_TOKEN" not in run, f"{path}: never interpolate secrets directly into run script"
    assert step["env"]["PLAT_CORE_READ_TOKEN"] == "${{ secrets.PLAT_CORE_READ_TOKEN }}", f"{path}: pass PLAT_CORE_READ_TOKEN via env"
    subprocess.run(["bash", "-n"], input=run, text=True, check=True)

# 9b. Stage 7e POM bump plus LSE-73 release serialization, guards, and publish order
qs = load_wf(".github/workflows/quarkus-service.yml")
qs_steps = qs["jobs"]["ci"]["steps"]
s7e = next(s for s in qs_steps if "Stage 7e" in s["name"])["run"]
assert "org.codehaus.mojo:versions-maven-plugin:2.26.0:set" in s7e, "Stage 7e must use pinned versions-maven-plugin:set"
assert "-DprocessAllModules=true" in s7e, "Stage 7e must pass -DprocessAllModules=true"
assert "git diff --quiet -- ':(glob)**/pom.xml'" in s7e, "Stage 7e must verify POM changed"
assert "re.subn" not in s7e, "Stage 7e must not rewrite POMs with regex"

concurrency = qs["jobs"]["ci"]["concurrency"]
assert concurrency["cancel-in-progress"] is False, "Service release concurrency must never cancel an active release"
assert concurrency["queue"] == "max", "Service releases must preserve all pending runs"
assert "github.ref == 'refs/heads/main'" in concurrency["group"], "Main releases must use the serialized release group"
assert "startsWith(github.ref, 'refs/tags/v')" in concurrency["group"], "v* tags must share the serialized release group"

manual = next(s for s in qs_steps if "Validate manual release tag against Maven project version" in s["name"])
assert manual["if"] == "startsWith(github.ref, 'refs/tags/v')", "Manual release tag guard must run for every v* tag"
assert "help:evaluate" in manual["run"] and "-Dexpression=project.version" in manual["run"], "Tag guard must read Maven's resolved project version"
assert '[[ "${RELEASE_TAG}" != "v${POM_VERSION}" ]]' in manual["run"], "Tag guard must reject tag/POM mismatches"

release_step = next(s for s in qs_steps if s.get("id") == "push-release-refs")
release = release_step["run"]
assert "git add -u -- ':(glob)**/pom.xml'" in release, "Release step must stage all changed POMs"
assert "git fetch --no-tags origin main" in release and 'if [[ "${remote_main_sha}" != "${base_sha}" ]]' in release, "Release step must reject moved main"
assert "do not re-run this workflow" in release and "newer releasable commit on main" in release and "another releasable push to main is needed" in release, "Stale-main error must explain the actual recovery path"
assert 'git push --atomic origin HEAD:refs/heads/main "refs/tags/${RELEASE_TAG}:refs/tags/${RELEASE_TAG}"' in release, "Release refs must be pushed atomically"
assert release.index("git fetch --no-tags origin main") < release.index("git commit -m") < release.index("git push --atomic origin"), "Main check and atomic ref push must occur in order"
subprocess.run(["bash", "-n"], input=manual["run"], text=True, check=True)
subprocess.run(["bash", "-n"], input=release, text=True, check=True)
image = next(s for s in qs_steps if "Stage 9 — Build & push immutable OCI image" in s["name"])
assert qs_steps.index(release_step) < qs_steps.index(image), "Release refs must be pushed before image publication"
assert not any("Note GitOps digest-bump hook" in s["name"] for s in qs_steps), "Unimplemented Stage 9 GitOps placeholder must be removed"

# 9c. PR title/body edits never trigger or skip Maven verify; only metadata validation reruns
def pr_types(path):
    wf = load_wf(path)
    return (wf.get("on") or wf.get("true"))["pull_request"]["types"]

assert "edited" not in pr_types(".github/workflows/platform-ci.yml"), "platform-ci must not run on PR edits"
assert "edited" in pr_types(".github/workflows/platform-pr-metadata.yml"), "PR metadata must revalidate on edits"
for path, job_id in (
    (".github/workflows/platform-ci.yml", "verify"),
    (".github/workflows/lib-release.yml", "verify-and-release"),
    (".github/workflows/quarkus-service.yml", "ci"),
):
    assert "if" not in load_wf(path)["jobs"][job_id], f"{path}:{job_id} must not be skippable (skipped passes required checks)"

rt = load_wf(".github/workflows/platform-retarget.yml")
assert pr_types(".github/workflows/platform-retarget.yml") == ["edited"], "retarget workflow runs on edits only"
assert list(rt["jobs"]) == ["verify-retarget"], "retarget job must not be named verify"
assert rt["jobs"]["verify-retarget"]["if"] == "github.event.changes.base != null", "retarget job runs on base changes only"
shared = "./.github/actions/platform-verify"
for path, job_id in ((".github/workflows/platform-ci.yml", "verify"), (".github/workflows/platform-retarget.yml", "verify-retarget")):
    assert any(s.get("uses") == shared for s in load_wf(path)["jobs"][job_id]["steps"]), f"{path}: must use {shared}"
for s in load_wf(".github/actions/platform-verify/action.yml")["runs"]["steps"]:
    if "run" in s:
        assert s["shell"] == "bash", f"composite step needs shell: {s['name']}"
        subprocess.run(["bash", "-n"], input=s["run"], text=True, check=True)

# 9c2. platform-ref auto-detection: caller pin wins, conflicting pins are rejected
import os, tempfile
use = "uses: Rakshi-72/lse-plat-core/.github/workflows/lib-release.yml@"
for path, step_match in (
    (".github/workflows/lib-release.yml", "Compute next SemVer"),
    (".github/workflows/quarkus-service.yml", "Stage 7d"),
):
    run = next(s for s in next(iter(load_wf(path)["jobs"].values()))["steps"] if step_match in s["name"])["run"]
    snippet = "set -euo pipefail\n" + run[run.index('PLAT_REF="${PLATFORM_REF_INPUT}"'):run.index("BUMP_SCRIPT=")] + 'echo "REF=${PLAT_REF}"\n'
    for label, files, caller, expected in (
        ("caller pin wins", {"a.yml": "v0.1.4", "z.yml": "v0.1.10"}, "z.yml", "v0.1.10"),
        ("single pin via scan", {"a.yml": "v0.1.10"}, "missing.yml", "v0.1.10"),
        ("conflicting pins", {"a.yml": "v0.1.4", "z.yml": "v0.1.10"}, "missing.yml", None),
    ):
        with tempfile.TemporaryDirectory() as d:
            wfd = pathlib.Path(d, ".github/workflows")
            wfd.mkdir(parents=True)
            for name, ref in files.items():
                (wfd / name).write_text(f"    {use}{ref}\n")
            env = dict(os.environ, PLATFORM_REF_INPUT="", GITHUB_REPOSITORY="o/r",
                       GITHUB_WORKFLOW_REF=f"o/r/.github/workflows/{caller}@refs/heads/main")
            res = subprocess.run(["bash", "-c", snippet], cwd=d, env=env, text=True, capture_output=True)
            if expected is None:
                assert res.returncode != 0 and "Conflicting" in res.stdout, f"{path}: {label}: {res.stdout}{res.stderr}"
            else:
                assert res.stdout.strip() == f"REF={expected}", f"{path}: {label}: {res.stdout}{res.stderr}"

# 9d. pr-metadata-check.yml validator-ref default must be a real vX.Y.Z git tag
pm = load_wf(".github/workflows/pr-metadata-check.yml")
on_cfg = pm.get("on") or pm.get("true")
vref = on_cfg["workflow_call"]["inputs"]["validator-ref"]["default"]
assert re.fullmatch(r"v\d+\.\d+\.\d+", vref), f"validator-ref default must be vX.Y.Z, got {vref!r}"
tags = set(subprocess.check_output(["git", "tag", "--list", "v*"], text=True).splitlines())
assert vref in tags, f"validator-ref default {vref!r} does not exist as a git tag"

# 9e. platform-ci.yml runs pinned checksum-verified actionlint v1.7.12
pc = load_wf(".github/workflows/platform-ci.yml")
al_step = next(s for s in pc["jobs"]["verify"]["steps"] if "actionlint" in s["name"])["run"]
assert 'al_ver="1.7.12"' in al_step and "sha256sum -c" in al_step, "actionlint step must be version-pinned and SHA256-verified"
assert 'unexpected key "queue" for "concurrency" section' in al_step, "actionlint must narrowly ignore its outdated concurrency.queue schema"
subprocess.run(["bash", "-n"], input=al_step, text=True, check=True)
print("  PASS: LSE-80 single bump-version.py, versions:set Stage 7e, PR-edit skip, validator-ref tag, & actionlint verified.")
PY

echo "ALL LSE-19 LOCAL VERIFICATION CHECKS PASSED."
