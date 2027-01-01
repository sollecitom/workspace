# Workspace Context

## Overview

Personal multi-project Kotlin/JVM workspace. Each project is its own git repo in a subdirectory of this workspace repo (ignored by its `.gitignore`), managed together via a root `justfile`.

The repos are personal code templates: nothing they support is deployed, and there is no data anywhere (no stored messages, databases or topics in use) and no traffic (no HTTP or messaging clients outside the workspace's own tests). Design every change for the target shape directly: no migration paths, cutovers, rollbacks, compatibility shims for old stored formats, or deprecation cycles. When a published API changes, update every user in the workspace in the same batch. The same holds for HTTP and message contracts and for database schemas: a schema change edits the migrations directly (they can be rewritten or squashed, since no database holds data), and a change is done when the workspace's local tests pass. The compatibility principles still shape what the templates demonstrate, but nothing old has to stay readable.

Normal repos now consume internal libraries and conventions by explicit published version from `mavenLocal()`. Composite `includeBuild(...)` is not used.

Container image handling currently has two paths:

- shared Docker base image updates flow through repo `gradle.properties`
- repo-local container version automation is currently only present in `swissknife` via `container-versions.properties` and `scripts/update-container-versions.sh`

## Dependency Graph

```
gradle-plugins          (published build conventions)
       ↓
acme-schema-catalogue   (published Avro/JSON schemas)
       ↓
swissknife              (published general-purpose libraries)
       ↓
pillar                  (published domain-specific libraries)
lattice                 (published event-driven framework; depends on swissknife only)
       ↓
tools / examples / modulith-example / element-service-example
```

`facts` is still on disk but **unwired** from the workspace flows — an abandoned exploration, superseded
by `lattice`.

Published internal versions are discovered locally through `mavenLocal()`. Workspace flows now distinguish between:

- `just build-workspace`: build, publish
- `just pull-workspace`: pull, build, publish, cleanup
- `just update-workspace`: update, build, publish, license audit, cleanup
- all three accept `--no-cache`, which swaps `build` for `rebuild`
- `update-workspace` also accepts `--minimum-release-age=<duration>` (libraries, plugins, Gradle, container images) and `--jvm-minimum-release-age=<duration>` (JDK builds, Java base image digests), both none by default, and `--skip-release-age-for=<name>[,<name>…]`, which takes the named releases now, for that run only, and lifts nothing but the age (README.md, “Update Everything”); the recipes that install a JDK take the JVM ones; standing exceptions for JDK builds and Java images stay in `policy/release-age-overrides.txt`. workspace.sh reads the flags (`scripts/release-age.sh`) and exports them to every step as `WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS`, `WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS` and `WORKSPACE_SKIP_RELEASE_AGE_FOR`, which the justfile exports empty so a shell value never reaches a workspace flow
- `just execute ...`: explicit workspace pipelines such as `just execute pull update build publish cleanup`

Workflow invariants:

- every composed workspace flow runs through workspace.sh's one pipeline: `just execute ...` with explicit steps, `just update-workspace` with its own
- workspace flows run sequentially in dependency order across all repos
- each repo still executes its own requested steps in order
- internal-only flows use `update-internal`; full flows use `update`

## Build System

- **Gradle** with Kotlin DSL and version catalogs (`gradle/libs.versions.toml`)
- **Kotlin**, **Temurin JDK** on the machine, **JUnit 5 + AssertK**
- **Configuration cache** enabled across all projects
- **`just`** for task automation — all recipes use kebab-case
- Machine prerequisites are upgraded only by `install-workspace` / `update-workspace` (or `just ensure-workspace-requirements`); every other flow runs the `check` mode of `scripts/ensure-workspace-requirements.sh`. Homebrew versions can be skipped until a date via `policy/version-holds.txt` (format documented in the file and in README.md).
- Workspace prerequisites are managed centrally from the root workspace scripts:
  - `just`, `jq`, `gnupg`, Temurin via Homebrew for the shell, and the JDK version (the `toolchainVersion` in every listed repo's `gradle/gradle-daemon-jvm.properties`), which the workspace installs from Adoptium, verified by signature against the key pinned in `policy/jdk-signing-key.txt` (Gradle's own JDK download, which checks no checksum, is off in every repo)
  - `git`, `curl`, Docker with `buildx`

### Workspace rules

- **A change that touches publishing runs a real publish in its final check.** Publishing covers the publication
  gate, version derivation, the maven-publish conventions and the publish scripts. The check publishes for real into a
  scratch Maven repository, or into `mavenLocal()` when the lead lands it, and verifies the artifacts and the
  recorded publication state. A green build doesn't show that publishing works: G1 passed every build and still
  refused every publish (fixed in gradle-plugins 1.0.64).
- **A library's flaws get a safe default and one line of docs, not mechanisms.** When a third-party library behaves
  badly (Pulsar losing chunked values when a segment moves, a driver option we'd rather not support), pick the
  safe default, document the limit in one line, report it upstream if useful, and move on. Engineering effort goes
  into our own guarantees, never into working around a library.
- **In our libraries, an API with no caller in the workspace isn't dead code.** swissknife, pillar, lattice and
  gradle-plugins are libraries: keep a function that is useful even if nothing here calls it, fix it if it's flawed,
  and report the flaw. Delete only what is flawed beyond fixing or whose concept no longer exists.
- **Tests capture a failure with `catchingFailures { … }`** (or `suspendCatchingFailures { … }` when the act
  suspends), never `runCatching`, so a test's catch follows the same failure policy as main code. Where a test
  claims that a fatal failure or a cancellation propagates, it uses assertk's `assertFailure { … }`: the one place
  an act sits inside an assertion, because capturing it with a catch would be the very thing under test.

### Key Commands

| Command | Description |
|---------|-------------|
| `just build` | Build a single project |
| `just build-workspace` | The inner loop: build, publish |
| `just pull-workspace` | Pull, build, publish, cleanup |
| `just update-workspace` | Update external versions, build, publish, license audit, cleanup |
| `just execute ...` | Compose workspace steps explicitly, for example `just execute pull update build publish cleanup` |
| `just publish` | Publish internal producer outputs to `mavenLocal()` when changed |
| `just update-all` | Repo-local internal update + external version update + wrapper update |
| `just update-java-workspace` | Targeted machine-level Temurin update from the workspace root |

Current workspace pipeline execution:
- workspace flows run sequentially in dependency order across all repos
- within any single repo, requested steps still run sequentially

### Build performance

Ideas measured or designed but not implemented yet live in BUILD_IMPROVEMENTS.md.

## Build Troubleshooting

### Gradle Lock / Daemon Issues

When running multiple Gradle builds in sequence (for example, `just execute build publish`), stale daemons or lock files can cause failures like:
```
Timeout waiting to lock journal cache (.gradle/caches/journal-1)
```

The runner waits five seconds and retries the affected recipe once. If the lock persists, check the owner PID in the Gradle error before taking action. Other working copies may be running builds.

Every workspace repo runs the Gradle daemon, which exits after 30 idle minutes, with file-system watching off and Kotlin compiling in-process inside it (`modulith-example/docs/gradle-configuration-speed-plan.md` has the reasons).

### Sandbox / Network Restrictions

In sandboxed environments (e.g., Meta OnDemand), network access may be blocked. Symptoms:
- `Operation not permitted` on socket connections
- `validatePlugins` task fails (needs worker daemon sockets)
- Maven Central / Gradle Plugin Portal unreachable

Agents build with `--no-daemon` (`./gradlew --no-daemon …`, or `env GRADLE_OPTS=-Dorg.gradle.daemon=false just <recipe>`). Gradle picks a daemon by its start-up JVM options alone, which every repo shares, so a daemon started inside an agent's sandbox would otherwise serve the owner's later builds, and the owner's daemons would run agents' builds outside their sandbox.

**Fix**: in a shell outside any sandbox, a network failure like the ones above means the build ran in a reused daemon that a sandboxed process started. Stop that daemon by its pid (a build run with `--info` prints the pid of the daemon it used; `./gradlew --status` lists the running daemons), or run `./gradlew --stop` in a shell outside the sandbox, then build again. A build that itself runs inside a sandbox can skip network-dependent tasks (`-x validatePlugins`) or use `--offline` if all dependencies are cached.

### Jib and Configuration Cache

Jib's tasks hold `Project`, so the Jib convention declares every Jib task incompatible with the configuration cache, and Gradle runs any build that includes one without it. In modulith-example and element-service-example, `just build` splits into two Gradle invocations: `build` with the configuration cache, then `verify-service-images.sh` (`jibDockerBuild`, `containerBasedServiceTest`, `securityScan`) without it.

## gradle-plugins

Conventions are registered as proper Gradle plugins with IDs:

| Plugin ID | What it does |
|-----------|-------------|
| `sollecitom.dependency-update-conventions` | Version catalog updates via littlerobots (PREFER_STABLE), adopting only releases their repository has published for the workspace update's minimum release age, if it sets one (`ReleaseAgePolicy`), unless `--skip-release-age-for` names them; internal modules are exempt |
| `sollecitom.minimum-dependency-version-conventions` | Enforce minimum versions for vulnerable dependencies |
| `sollecitom.platform-alignment-conventions` | `check` fails when a module a platform (BOM) in a classpath manages resolves to another version, unless a required minimum raised it or another platform names that version (so where two platforms partly overlap, the losing one's family can split unreported) |
| `sollecitom.test-conventions` | JUnit 5, parallel execution, test reporting |
| `sollecitom.aggregate-test-metrics-conventions` | Aggregate test metrics across subprojects |
| `sollecitom.maven-publish-conventions` | Maven publication setup |
| `sollecitom.jib-docker-build-conventions` | Jib Docker image build |
| `sollecitom.container-based-service-test-conventions` | Container-based service tests |
| `sollecitom.security-scan-conventions` | Docker image vulnerability scanning via Trivy |
| `sollecitom.kotlin-conventions` | Kotlin compiler options (JVM target, context parameters, progressive) |
| `sollecitom.kotlin-library-conventions` | Composite: kotlin-jvm + java-library + idea + test + minimum-dependency-version + platform-alignment + repositories + Java toolchain |

Submodules choose a role-specific Kotlin convention. Each inherits the Kotlin library defaults. [Dependency boundaries](gradle-plugins/ARCHITECTURE.md) describes the role list, the automatic `verifyArchitecture` check and the optional `dependencyUsage` report.

Swissknife owns the configuration contracts in `configuration-domain`. Starters use `configuration-http4k` to read configuration and pass an `Environment` to consumers. HTTP-capable service modules use `service-http-domain`. The underlying `service-domain` only exposes lifecycle, identity and technology-independent contracts.

Pillar's service starters can delegate `Conventions` to one of the objects implementing it, each a full set of company conventions. Other modules use individual conventions. Event handlers and dispatch belong to `messaging-domain`. The processor factories, with their retry-and-halt behaviour, belong to `messaging-implementation`; the factories take the `Environment`, from which the processor reads its retry delays.

The services share one shape (modulith-example's README describes it). A service is created with a `WebService.Companion` factory taking the `Environment` (`WebService.modulithExample(environment)`), and the class behind it is private. It puts its capabilities in scope once, by delegation, and code takes each one it needs as a context parameter. Its modules come from factories extending `ModuleHost` that take the `Environment`. It declares its driven adapters as one set, from which the start-up readiness check (`checkStartupReadiness(environment)`) and the health endpoint's checks derive. It stops through one `stopAll { … }`, each component's `shutdown()` a step taking the `ShutdownScope`.

Every setting a service reads while it runs is typed, durations carry their unit, and the component that reads it declares it with its default and meaning, so any source can override it and a bad value is refused at start-up, naming the setting. Each library's README lists its settings, swissknife's those with a default; each service README lists the ones it reads.

## Security Scanning

Docker images built by Jib are scanned for vulnerabilities using Trivy (via Testcontainers). The `securityScan` task runs after `jibDockerBuild` in element-service-example and modulith-example.

- Trivy version and container image versions are managed in `swissknife/container-versions.properties`
- Update with `just update-container-versions` in swissknife, which adopts a tag only once Docker Hub has carried it for the workspace update's minimum release age, if it sets one. Every image there is pinned by digest beside its version in the module that runs it; under a minimum release age, a digest Docker Hub pushes again for the same tag is pinned once it is that old, and the current pin stays until then, so a tag pushed again more often keeps its old pin, which fails safe; with none, the new digest is pinned on the next run
- Each image verification scans a fresh read-only Docker export and checks its ID against the Jib build. The default Trivy image is digest-pinned in Swissknife. Each accepted CVE in `.trivyignore` needs a reason. Cleanup requires current reports from every scan project in the service repository.
- The service recipes use digest-pinned Temurin JRE images on UBI 10 Minimal, whose major is the repo's JDK version in `gradle/gradle-daemon-jvm.properties`: the update pins `<JDK version>-jre-ubi10-minimal`, and `verify-service-images.sh` refuses a pin on any other major. The `jre-ubi10-minimal` variant avoids the vulnerable Pebble binary in the December 2026 Ubuntu images. Each service repo's `base-image-digests.txt` records every digest seen for its tag, with when Docker Hub first carried it; the update pins the newest digest carried for the run's JVM minimum release age (none by default), or one that `--skip-release-age-for=<repository>` or an unexpired line in `policy/release-age-overrides.txt` allows, and keeps the current pin when none qualifies. The runner restores the original pin if an update or a build fails. `just update-workspace` moves the JDK version forward, repo by repo before each update step, within the cap of Gradle's own Java compatibility table, and puts back only what the move wrote if a build fails (README.md, “Update Everything”).
- Repo-local container image updates can contribute extra per-repo summary lines through the workspace event-file contract; today only `swissknife` uses that path

## License Audit

`just license-audit` (and `license-audit-compact` in `update-workspace`) checks the external dependencies in the selected configurations against `policy/license-policy.yml`. The full mechanics, including both caching layers, are in README.md under *License Audit*. The rules that matter when changing it:

- The dependency list is the repo's licence audit SBOM: `scripts/cyclonedx-init.gradle` applies the CycloneDX Gradle plugin twice, `cyclonedxBom` for what ships (runtime and compile classpaths, `build/reports/sbom/cyclonedx.json`, `just generate-sbom`) and `licenseAuditBom` for what the audit checks (`build/reports/license-audit/cyclonedx/bom.json`). The audit checks every component except the repo's own projects and POM-only ones.
- Caching is two-layered. The audit tool fingerprints the repo's build files before invoking Gradle, then Gradle's configuration cache and the plugin's up-to-date checks, which track each resolved graph, skip what is unchanged.
- Force a re-check with `FORCE_LICENSE_AUDIT=1 just license-audit`, or delete the repo's `build/reports/license-audit/` to bypass the audit's own layer.

## Architecture Patterns

- **DDD / Hexagonal Architecture** throughout
- **CQRS + Event Sourcing** in modulith-example, element-service-example, lattice
- **Apache Pulsar** for event streaming, **PostgreSQL** for persistence, **NATS** for sync request-reply
- **http4k** for HTTP

## Active Project: Lattice

An event-driven, CQRS, event-sourced framework. Restarted from scratch; the earlier SDK/framework/
connector exploration was removed.

Currently a `usage-example` and `company-stubs` pair — the design is being driven outside-in from
developer-facing tests, and the framework will be extracted once the usage has a shape. Design
decisions and open questions live in [`lattice/events-framework.md`](lattice/events-framework.md).
