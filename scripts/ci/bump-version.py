#!/usr/bin/env python3
"""Conventional-Commit SemVer bumper for Option B auto-release on merge to main.

Computes the next X.Y.Z version from git commits since the latest vX.Y.Z tag:
  - Pre-production (0.x.y, major == 0):
      - BREAKING CHANGE / BREAKING-CHANGE / <type>! -> minor (e.g. 0.1.0 -> 0.2.0)
      - feat / fix / chore / any non-release merge  -> patch (e.g. 0.1.0 -> 0.1.1)
  - Production (>= 1.0.0, major >= 1):
      - BREAKING CHANGE / BREAKING-CHANGE / <type>! -> major (e.g. 1.x.y -> 2.0.0)
      - feat: / feat(...):                          -> minor (e.g. 1.0.0 -> 1.1.0)
      - any other non-release merge                 -> patch (e.g. 1.0.0 -> 1.0.1)

Zero external dependencies (Python 3 stdlib only).
"""

from __future__ import annotations

import argparse
import os
import pathlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

SEMVER_RE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")
TAG_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
BREAKING_RE = re.compile(r"(^[a-z]+(\([^)]+\))?!:|BREAKING[ -]CHANGE:)", re.M)
FEAT_RE = re.compile(r"^feat(\([^)]+\))?:", re.M)
RELEASE_SUBJ_RE = re.compile(r"^chore\(release\):", re.I)


def _local_name(tag: str) -> str:
    return tag.split("}", 1)[-1] if isinstance(tag, str) else ""


def run_git(*args: str) -> str:
    return subprocess.check_output(["git", *args], text=True).strip()


def parse_semver(text: str) -> tuple[int, int, int]:
    m = SEMVER_RE.fullmatch(text.strip())
    if not m:
        raise ValueError(f"Expected X.Y.Z SemVer, got: {text!r}")
    return int(m.group(1)), int(m.group(2)), int(m.group(3))


def format_semver(v: tuple[int, int, int]) -> str:
    return f"{v[0]}.{v[1]}.{v[2]}"


def read_project_version(xml_text: str) -> str:
    root = ET.fromstring(xml_text)
    ver_el = next((c for c in root if _local_name(c.tag) == "version"), None)
    if ver_el is None:
        parent_el = next((c for c in root if _local_name(c.tag) == "parent"), None)
        ver_el = (
            next((c for c in parent_el if _local_name(c.tag) == "version"), None)
            if parent_el is not None
            else None
        )
    if ver_el is None or not ver_el.text or not ver_el.text.strip():
        raise ValueError("Could not find project <version> or <parent><version> in pom.xml")
    return ver_el.text.strip()


def replace_project_version(xml_text: str, new_version: str) -> str:
    # Preserve <parent>...</parent> verbatim while replacing the first <version> after it.
    parent_match = re.search(r"<parent\b.*?</parent>", xml_text, flags=re.S)
    prefix_end = parent_match.end() if parent_match else 0
    # Stop before <properties>/<dependencies>/<dependencyManagement>/<build>/<modules>
    section_match = re.search(
        r"<(properties|dependencies|dependencyManagement|build|modules)\b",
        xml_text[prefix_end:],
    )
    window_end = prefix_end + section_match.start() if section_match else len(xml_text)
    window = xml_text[prefix_end:window_end]
    updated, count = re.subn(
        r"(<version>\s*)[^<\s]+(\s*</version>)",
        rf"\g<1>{new_version}\g<2>",
        window,
        count=1,
    )
    if count != 1:
        raise ValueError("Failed to locate project <version> outside <parent>")
    return xml_text[:prefix_end] + updated + xml_text[window_end:]


def replace_parent_version(xml_text: str, new_version: str) -> str:
    parent_match = re.search(r"<parent\b.*?</parent>", xml_text, flags=re.S)
    if not parent_match:
        raise ValueError("No <parent> block found")
    parent_block = parent_match.group(0)
    updated, count = re.subn(
        r"(<version>\s*)[^<\s]+(\s*</version>)",
        rf"\g<1>{new_version}\g<2>",
        parent_block,
        count=1,
    )
    if count != 1:
        raise ValueError("No <version> found inside <parent> block")
    return xml_text[: parent_match.start()] + updated + xml_text[parent_match.end() :]


def replace_property(xml_text: str, prop_name: str, new_version: str) -> str:
    tag = re.escape(prop_name)
    updated, count = re.subn(
        rf"(<{tag}>\s*)[^<\s]+(\s*</{tag}>)",
        rf"\g<1>{new_version}\g<2>",
        xml_text,
        count=1,
    )
    if count != 1:
        raise ValueError(f"Property <{prop_name}> not found")
    return updated


def existing_semver_tags() -> set[tuple[int, int, int]]:
    raw = run_git("tag", "--list", "v*")
    tags: set[tuple[int, int, int]] = set()
    for line in raw.splitlines():
        m = TAG_RE.fullmatch(line.strip())
        if m:
            tags.add((int(m.group(1)), int(m.group(2)), int(m.group(3))))
    return tags


def compute_next(pom_path: pathlib.Path) -> tuple[str, str]:
    pom_ver = parse_semver(read_project_version(pom_path.read_text()))
    tags = existing_semver_tags()
    latest_tag_ver = max(tags) if tags else None
    base = max(pom_ver, latest_tag_ver) if latest_tag_ver else pom_ver

    if latest_tag_ver:
        range_spec = f"v{format_semver(latest_tag_ver)}..HEAD"
        raw_log = run_git("log", range_spec, "--format=%s%n%b%n---LSE_COMMIT_END---")
    else:
        raw_log = run_git("log", "--format=%s%n%b%n---LSE_COMMIT_END---")

    commits = [c.strip() for c in raw_log.split("---LSE_COMMIT_END---") if c.strip()]
    has_breaking = False
    has_feat = False
    non_release_found = False
    for msg in commits:
        subject = msg.splitlines()[0].strip()
        if RELEASE_SUBJ_RE.match(subject) or "[skip release]" in msg.lower():
            continue
        non_release_found = True
        if BREAKING_RE.search(msg):
            has_breaking = True
            break
        if FEAT_RE.search(subject):
            has_feat = True

    if not non_release_found:
        return format_semver(base), "none"

    maj, mino, pat = base
    if maj == 0:
        # Pre-production (0.x): keep major at 0 until explicit production release tag (e.g. v1.0.0 / v2.0.0).
        if has_breaking:
            bump = "minor"
            nxt = (0, mino + 1, 0)
        else:
            bump = "patch"
            nxt = (0, mino, pat + 1)
    else:
        # Post-production (>= 1.0.0): standard SemVer.
        if has_breaking:
            bump = "major"
            nxt = (maj + 1, 0, 0)
        elif has_feat:
            bump = "minor"
            nxt = (maj, mino + 1, 0)
        else:
            bump = "patch"
            nxt = (maj, mino, pat + 1)

    while nxt in tags:
        nxt = (nxt[0], nxt[1], nxt[2] + 1)

    return format_semver(nxt), bump


def write_github_output(values: dict[str, str]) -> None:
    out_path = os.environ.get("GITHUB_OUTPUT")
    if not out_path:
        return
    with open(out_path, "a", encoding="utf-8") as fh:
        for k, v in values.items():
            fh.write(f"{k}={v}\n")


def main() -> None:
    parser = argparse.ArgumentParser(description="Compute and apply Option B SemVer bump")
    parser.add_argument("--pom", default="pom.xml", help="Primary POM used to read current version")
    parser.add_argument("--compute-only", action="store_true", help="Only print/output next version")
    parser.add_argument("--apply", metavar="VERSION", help="Apply VERSION to configured POM files")
    parser.add_argument("--pom-file", action="append", default=[], help="POM whose project <version> should be updated")
    parser.add_argument("--parent-pom-file", action="append", default=[], help="POM whose <parent><version> should be updated")
    parser.add_argument("--prop-file", action="append", default=[], help="path:propertyName to update")
    args = parser.parse_args()

    if args.apply:
        ver = format_semver(parse_semver(args.apply))
        for p in args.pom_file:
            path = pathlib.Path(p)
            path.write_text(replace_project_version(path.read_text(), ver))
            print(f"Updated project version -> {ver} in {p}")
        for p in args.parent_pom_file:
            path = pathlib.Path(p)
            path.write_text(replace_parent_version(path.read_text(), ver))
            print(f"Updated parent version  -> {ver} in {p}")
        for spec in args.prop_file:
            p, prop = spec.split(":", 1)
            path = pathlib.Path(p)
            path.write_text(replace_property(path.read_text(), prop, ver))
            print(f"Updated <{prop}> -> {ver} in {p}")
        return

    next_ver, bump = compute_next(pathlib.Path(args.pom))
    print(f"next_version={next_ver} bump={bump}")
    write_github_output(
        {
            "next_version": next_ver,
            "tag": f"v{next_ver}",
            "bump": bump,
        }
    )
    if bump == "none":
        sys.exit(0)


if __name__ == "__main__":
    main()
