# LetsScheduleEventz (`lse`) — Platform Core (`lse-plat-core`)

Central platform engineering repository for **LetsScheduleEventz** (`lse`), per `ADR-002` and `ADR-006`.

## Modules (`v0.1.0`)

| Artifact | Purpose |
|---|---|
| `com.lse:lse-bom:0.1.0` | Imports `io.quarkus.platform:quarkus-bom:3.40.2.1` LTS and pins shared optional/test deps (`ArchUnit 1.5.1`, `MapStruct 1.7.0`, `WireMock 3.13.1`). |
| `com.lse:lse-service-parent:0.1.0` | Standalone parent POM enforcing Java `25`, Maven `3.9+`, **zero Lombok** (Enforcer `bannedDependencies`), `dependencyConvergence`, `Spotless` (`google-java-format 2.0.0`), `JaCoCo 0.8.15` (`>= 90%` branch coverage on `**/domain/**`), central Quarkus **Jib** container config (zero duplicated Dockerfiles), and `CycloneDX` SBOM (`target/bom.json`). |

> Note: `pom.xml` (`com.lse:lse-plat-parent`) is strictly a local reactor aggregator; consumers depend on `lse-bom` or inherit `lse-service-parent` directly.

## Upcoming modules in this repo

- `.github/workflows/` & `renovate/` — reusable CI workflows and Renovate preset (`LSE-19`)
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
