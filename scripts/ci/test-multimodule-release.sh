#!/usr/bin/env bash
set -euo pipefail

# Exercise the exact Maven Versions Plugin command used by lib-release.yml
# against an isolated three-module reactor. No repository POMs are modified.
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/module-a" "$TMP/module-b" "$TMP/external-parent"
cat > "$TMP/pom.xml" <<'POM'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0"
         xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
         xsi:schemaLocation="http://maven.apache.org/POM/4.0.0 https://maven.apache.org/xsd/maven-4.0.0.xsd">
  <modelVersion>4.0.0</modelVersion>
  <groupId>com.example</groupId>
  <artifactId>release-fixture</artifactId>
  <version>1.2.3</version>
  <packaging>pom</packaging>
  <modules><module>module-a</module><module>module-b</module></modules>
  <properties><shared.version>7.8.9</shared.version></properties>
</project>
POM

cat > "$TMP/module-a/pom.xml" <<'POM'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent><groupId>com.example</groupId><artifactId>release-fixture</artifactId><version>1.2.3</version><relativePath>../pom.xml</relativePath></parent>
  <artifactId>module-a</artifactId>
  <dependencies>
    <dependency><groupId>org.example</groupId><artifactId>external-library</artifactId><version>4.5.6</version></dependency>
  </dependencies>
</project>
POM

cat > "$TMP/external-parent/pom.xml" <<'POM'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>org.vendor</groupId><artifactId>vendor-parent</artifactId><version>9.8.7</version>
  <packaging>pom</packaging>
</project>
POM

cat > "$TMP/module-b/pom.xml" <<'POM'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <parent><groupId>org.vendor</groupId><artifactId>vendor-parent</artifactId><version>9.8.7</version><relativePath>../external-parent/pom.xml</relativePath></parent>
  <groupId>com.example</groupId><artifactId>module-b</artifactId><version>1.2.3</version>
</project>
POM

echo "=== Run the release workflow's real Maven multi-module version update ==="
"$REPO_ROOT/mvnw" -B -f "$TMP/pom.xml" \
  org.codehaus.mojo:versions-maven-plugin:2.26.0:set \
  -DnewVersion=2.0.0 \
  -DgenerateBackupPoms=false \
  -DprocessAllModules=true

echo "=== Assert root, child, external-parent and dependency versions ==="
python3 - "$TMP" <<'PY'
import pathlib
import sys
import xml.etree.ElementTree as ET

root = pathlib.Path(sys.argv[1])
ns = {"m": "http://maven.apache.org/POM/4.0.0"}

def pom(path):
    return ET.parse(root / path).getroot()

def value(node, path):
    found = node.find(path, ns)
    return found.text.strip() if found is not None and found.text else None

checks = {
    "pom.xml": (value(pom("pom.xml"), "m:version"), "2.0.0"),
    "module-a/pom.xml project version": (value(pom("module-a/pom.xml"), "m:parent/m:version"), "2.0.0"),
    "module-b/pom.xml project version": (value(pom("module-b/pom.xml"), "m:version"), "2.0.0"),
    "module-b external parent version": (value(pom("module-b/pom.xml"), "m:parent/m:version"), "9.8.7"),
    "module-a external dependency version": (
        value(pom("module-a/pom.xml"), "m:dependencies/m:dependency/m:version"), "4.5.6"
    ),
    "root shared property": (value(pom("pom.xml"), "m:properties/m:shared.version"), "7.8.9"),
    "external parent POM version": (value(pom("external-parent/pom.xml"), "m:version"), "9.8.7"),
}
# module-b's project version is a separate direct child of <project>; verify it independently.
module_b = pom("module-b/pom.xml")
checks["module-b direct project version"] = (value(module_b, "m:version"), "2.0.0")

errors = [f"{name}: expected {expected}, got {actual}" for name, (actual, expected) in checks.items() if actual != expected]
if errors:
    raise SystemExit("\n".join(errors))
for name, (actual, _) in checks.items():
    print(f"  PASS {name}: {actual}")
PY

echo "MULTI-MODULE MAVEN RELEASE INTEGRATION TEST PASSED."
PY