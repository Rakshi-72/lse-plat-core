# AGENTS.md — `lse-plat-core`

- **Namespace:** `lse` / Maven `groupId` `com.lse` | **Linear:** `LSE` (`P-LSE-3`)
- **Hard bans:** NO Lombok anywhere; NO hand-written Dockerfiles in `ms` repos; NO domain entities in platform artifacts.
- **Version discipline:** All plugins and shared deps pinned centrally here; services consume immutable SemVer tags (`@vX.Y.Z`), never `@main`.
- **Verification required before PR:** `./mvnw -B verify` AND confirm `tests/lombok-ban-fixture/pom.xml` fails `validate`.
- **Governing ADRs:** `lse-app-core/docs/adr/ADR-002`, `ADR-006`.

## AI-assisted changes

All AI-assisted work must follow [`docs/AI-ASSISTED-ENGINEERING-STANDARDS.md`](docs/AI-ASSISTED-ENGINEERING-STANDARDS.md), including repository-context checks, lifecycle impact analysis, behavioral testing, truthful PR verification, review follow-through, and Linear updates.
