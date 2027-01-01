# LetsScheduleEventz (`lse`) — Platform Core (`lse-plat-core`)

Central platform engineering repository for **LetsScheduleEventz** (`lse`), per `ADR-002` and `ADR-006`.

## Modules (`v0.1.10`)

| Artifact | Purpose |
|---|---|
| `com.lse:lse-bom:0.1.10` | Imports `io.quarkus.platform:quarkus-bom:3.40.2.1` LTS and pins shared optional/test deps (`ArchUnit 1.5.1`, `MapStruct 1.7.0`, `WireMock 3.13.1`). |
| `com.lse:lse-service-parent:0.1.10` | Standalone parent POM enforcing Java `25`, Maven `3.9+`, **zero Lombok** (Enforcer `bannedDependencies`), `dependencyConvergence`, `Spotless` (`google-java-format 2.0.0`), `JaCoCo 0.8.15` (`>= 90%` branch coverage on `**/domain/**`), central Quarkus **Jib** container config (zero duplicated Dockerfiles), and `CycloneDX` SBOM (`target/bom.json`). |

> Note: `pom.xml` (`com.lse:lse-plat-parent`) is strictly a local reactor aggregator; consumers depend on `lse-bom` or inherit `lse-service-parent` directly.

## Reusable CI & Renovate (`LSE-19`, `LSE-80`)

- [`.github/workflows/quarkus-service.yml`](.github/workflows/quarkus-service.yml) — 10-stage reusable `workflow_call` CI/CD for all `ms` repos (tag-pin lint, `ADR-001` slug & `catalog-info.yaml` check, `./mvnw -B verify` + optional CI SonarQube Cloud JaCoCo PR coverage, `oasdiff`, JSON Schema check, `git diff --exit-code` on generated OpenAPI/`*.mmd`, Gitleaks + Trivy OSS, CycloneDX SBOM, `versions:set` bump, GHCR Jib push, GitOps digest-bump hook, release assets)
- [`.github/workflows/lib-release.yml`](.github/workflows/lib-release.yml) — reusable CI & GitHub Packages release workflow for `lse-lib-*-base` & `lse-sdk-client` (multi-module `versions:set` + optional Pattern 1 atomic `push-to-main` + optional CI SonarQube Cloud JaCoCo PR coverage)
- [`.github/workflows/platform-ci.yml`](.github/workflows/platform-ci.yml) — platform CI with checksum-verified `actionlint v1.7.12` (PR title/body edits only rerun [`platform-pr-metadata.yml`](.github/workflows/platform-pr-metadata.yml), never Maven `verify`; retargeting a PR to `main` builds it via [`platform-retarget.yml`](.github/workflows/platform-retarget.yml))
- [`renovate/default.json`](renovate/default.json) — shared Renovate preset (groups `com.lse:*`, Quarkus & wrapper; auto-merges patch/minor; holds major; blocks Lombok; built-in `github-actions` updates for `@vX.Y.Z` workflow pins)
- [`examples/caller-quarkus-service.yml`](examples/caller-quarkus-service.yml) — 15-line sample caller pinned to `@v0.1.10`
- [`scripts/fleet-bump.md`](scripts/fleet-bump.md) — `multi-gitter` runbook for rare fleet-wide edits
- [`templates/pull_request_template.md`](templates/pull_request_template.md) & [`templates/gitmessage`](templates/gitmessage) — canonical structured YAML PR description & commit-message templates (validated by [`scripts/ci/validate-pr-metadata.rb`](scripts/ci/validate-pr-metadata.rb) and reusable [`.github/workflows/pr-metadata-check.yml`](.github/workflows/pr-metadata-check.yml); QA sign-off `verification` is optional on Java/service repos and mandatory on `lse-plat-deploy` via `require-qa-signoff: true`; skips `renovate[bot]`/`dependabot[bot]` PRs; see accepted `ADR-008` in `lse-app-core`)
- **Option B Auto-Release (`main` pushes):** [`scripts/ci/bump-version.py`](scripts/ci/bump-version.py) is the **single** SemVer bumper used by `platform-ci.yml`, `lib-release.yml`, and `quarkus-service.yml` (reusable callers fetch it at their pinned `@vX.Y.Z` tag). **Pre-production (`0.x`):** normal/minor changes (`feat:`, `fix:`, `chore:`, Renovate `chore(deps):`) → patch (`0.1.0 → 0.1.1`), major/breaking (`feat!:`, `BREAKING CHANGE:`) → minor (`0.1.0 → 0.2.0`); **after explicit production release tag (`v1.0.0`+):** standard SemVer (`feat:` → minor, `feat!:`/`BREAKING CHANGE:` → major e.g. `2.0.0`, other → patch).
- [`renovate.json`](renovate.json) — enables the shared preset on `lse-plat-core` itself (install the free Mend Renovate GitHub App on `Rakshi-72` to activate automated PRs).

## Upcoming modules in this repo

- `portal/` — `catalog-info.yaml` aggregator, boundary check & Portal generator (`LSE-23`)

## Verification

```bash
# 1. Install & verify BOM + parent locally (runs validate -> verify -> install)
./mvnw -B install

# 2. Prove Lombok ban fails validate (expected: non-zero exit with BannedDependency)
./mvnw -B -f tests/lombok-ban-fixture/pom.xml validate
```

## Notes

- **Container base image digest:** override `-Dlse.container.base-image=...` with an immutable `@sha256` digest in CI/release builds (`LSE-19`).
- **Release discipline:** downstream services pin released SemVer tags (`@vX.Y.Z`), never `@main`.
