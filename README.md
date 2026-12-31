# Workspace

A way to manage multiple projects in a centralised way.

## Requirements

Bootstrap requirements:

1. [Homebrew](https://brew.sh/)
2. [Just](https://github.com/casey/just) command runner

Workspace-managed requirements, installed or upgraded by `just install-workspace` and `just update-workspace` (every other workspace flow only checks that they are present):

1. `jq`
2. Temurin JDK via Homebrew, and the Temurin cask of each JDK a repo's Gradle daemon asks for in `gradle/gradle-daemon-jvm.properties`
3. `git`
4. `curl`
5. Docker with `buildx`

Notes:

- Workspace install/update uses targeted Homebrew operations only. It does not run a general Homebrew upgrade.
- `just`, `jq` and the `temurin` cask are installed if missing, and upgraded if already present, with `HOMEBREW_NO_AUTO_UPDATE=1`.
- Daily flows (`build-workspace`, `pull-workspace`, standalone `license-audit`) never upgrade machine software.
- Gradle never downloads a JDK itself: it checks no checksum when it does, so every repo sets `org.gradle.java.installations.auto-download=false`, and the daemons' JDKs come from Homebrew casks, whose downloads Homebrew checks against each cask's SHA-256. A flow on a machine missing one stops at the requirements check, naming the cask.
- To skip a Homebrew version for a while (for example, a new JDK major that breaks the build), add a hold to `policy/version-holds.txt`: `brew temurin 27 2026-11-15 Gradle 9.8 fails on JDK 27`. The version is a prefix (`27` matches `27.0.1` and `27,35`). Until the date, upgrades to a matching version are skipped with a message. After it, the upgrade runs and the expired hold is reported so it can be removed. Malformed lines fail the run.
- `just` is still a bootstrap prerequisite because you need it to run the workspace commands in the first place.

## Commands

### Build Everything

`just build-workspace`

The inner loop. Builds every repo in dependency order and publishes producers whose artifacts changed:

- updates internal dependency versions from `mavenLocal()`
- builds every repo
- publishes changed producers and repairs missing or mismatched Maven Local files at the tracked version

The runner checks each local justfile and its required recipes before the first step. Consumers synchronise internal versions before both build modes. A shared version only advances when each referenced artifact is available locally.

### Service images

The service recipes call `scripts/verify-service-images.sh`. Docker fetches the pinned Temurin image by digest when necessary. Jib builds from that local image. Gradle passes Jib’s manifest digest to container tests and its configuration ID to the scanner. A direct Gradle invocation outside these recipes may use Jib’s registry client.

Each verification runs Trivy on a read-only export and checks the returned image ID. Maintenance removes an accepted CVE only when every service and migrator scan project has a report for the current run and agrees the CVE is absent. Run `bash scripts/test-remove-stale-accepted-vulnerabilities.sh` and `bash scripts/test-workspace-guards.sh` to exercise these checks in temporary directories.

### Pull And Build Everything

`just pull-workspace`

Everything `build-workspace` does, plus:

- commits local repo changes as `WIP` before `pull` when needed
- pulls every repo in dependency order
- runs each repo's cleanup policy at the end

### Update Everything

`just update-workspace`

The maintenance pass. Everything `build-workspace` does, plus:

- updates external dependency versions, container images, and Gradle wrappers, adopting a new release only once its registry has published it for at least seven days (each update prints the releases it holds back and until when)
- to pin a Java base image digest before it is seven days old (an urgent base-OS fix, say), add a line to `policy/release-age-overrides.txt`: `image eclipse-temurin:25-jre-ubi10-minimal sha256:… 2027-01-15 reason`. It applies until the date; afterwards it is reported and ignored. Malformed lines fail the run.
- runs compact license audits for each repo
- runs each repo's cleanup policy at the end

The update summary groups each project’s own version and its `sollecitom-*` or `sollecitom.*` dependencies under **Internal projects**. **Other updates** includes third-party dependencies, Gradle, container images and scan notes. **Held back** lists every release the minimum release age kept out, each with when it becomes adoptable; every update step reports one in a line starting with “Holding back”. Each section preserves workspace order and lists only the repositories with matching entries. Repositories without changes appear once under **Unchanged**.

Every flow that builds or updates ends with a **Warnings** summary: the warnings the run's Gradle invocations reported in their problems reports, each once, grouped by kind (**Kotlin**, **Java**, **Gradle deprecations**, **Other**) with a total per kind. Compiler warnings are listed per repository with their file and line (the first 20 per repository, the rest counted by diagnostic); a deprecation or other build warning appears once, with the repositories and tasks that reported it. Up-to-date tasks report nothing, so it shows only what the run executed; `--no-cache` shows them all. The license audit's own tool build and the summary steps are not counted.

### Forcing A Clean Rebuild

All three accept `--no-cache`, which swaps the normal `build` for a `rebuild`
(`clean --rerun-tasks --refresh-dependencies`), bypassing Gradle's caches:

`just build-workspace --no-cache`

Use it for a clean-room verification pass, not for the daily loop: it discards every
up-to-date check, so it rebuilds and re-tests everything regardless of what changed.

### Install Everything

`just install-workspace`

Clones every missing repo, then runs `just build-workspace`.

### Reinstall Everything

`just reinstall-workspace`

Deletes every repo, reclones them all, then runs `just install-workspace`.

### Pull/Push Everything

`just execute pull` (or use repo-local `just pull`)

For workspace-git-only push of the root repo metadata:

`just push`

### Compose A Flow

`just execute <step>...`

Examples:

- `just execute pull update build publish cleanup`
- `just execute update-internal build publish`
- `just execute pull update rebuild publish cleanup`

Allowed steps:

- `pull`
- `update`
- `update-internal`
- `build`
- `rebuild`
- `publish`
- `push`
- `license-audit`
- `license-audit-compact`
- `cleanup`

Rules:

- steps run sequentially in the order you provide
- each repo completes its full requested mini-pipeline before the next repo starts
- duplicate steps are rejected
- invalid step order is rejected
- use either `build` or `rebuild`, not both

Named workspace commands such as `build-workspace` and `update-workspace` are thin wrappers around `execute`.

### License Audit

Workspace-level commands:

- `just license-audit`
- `just license-audit-compact`

Repo-local commands, from inside any repo that exposes them:

- `just license-audit`
- `just license-audit-compact`

Behavior:

- `license-audit` is the extended report, including grouped findings and explanatory notes
- `license-audit-compact` prints only the compact finding set intended for workspace flows
- both commands fail on `DENY`
- both commands also fail on `UNKNOWN`
- `update-workspace` automatically runs `license-audit-compact`
- `build-workspace` and `pull-workspace` do not run license audit

How the dependency list is produced, and when it is regenerated:

- `scripts/cyclonedx-init.gradle` applies the CycloneDX Gradle plugin to each repo's build, for two questions. `cyclonedxBom` (`just generate-sbom`) answers what ships: per-project `cyclonedxDirectBom` tasks read the runtime and compile classpaths and write `build/reports/sbom/direct-cyclonedx.json`, merged at the root into `build/reports/sbom/cyclonedx.json`. `licenseAuditBom` answers what the audit checks: per-project `licenseAuditDirectBom` tasks read the classpaths listed below and are merged into `build/reports/license-audit/cyclonedx/bom.json`, which the audit reads. The audit checks every component except the repo's own projects (a `project_path` qualifier) and components that are only a POM (platforms, multiplatform roots), decoding each purl's percent-encoding.
- There are two layers of caching:
  1. The audit tool (`tools/modules/license-audit`) hashes every `build.gradle(.kts)`, `settings.gradle(.kts)`, `gradle.properties`, `libs.versions.toml` and `container-versions.properties` in the repo, and only invokes Gradle when that hash changes.
  2. Gradle then reuses its configuration cache, and the plugin's tasks stay up to date while the resolved dependency graphs they declare as inputs are unchanged, so a change in a project's dependencies reruns every project that resolves it.
- `FORCE_LICENSE_AUDIT=1 just license-audit` reruns the SBOM tasks and parses available POMs again. It can reuse downloaded POM files. The resolver retains parsed decisions only for the duration of the current audit.
- The audit's SBOM covers standard compile and runtime classpaths for main, test, container service tests and security scans. Missing or malformed component lists fail the audit.

### Check Requirements

`just check-workspace-requirements`

Verifies the required local CLI tools are available.

### Ensure Requirements

`just ensure-workspace-requirements`

Installs or upgrades the workspace-managed machine prerequisites.

### Update Machine JDK

`just update-java-workspace`

Runs the targeted Temurin JDK update for the machine without triggering a general Homebrew auto-update.

## Cleanup

Cleanup is repo-local, but the workspace flows run it automatically.

Current behavior:

- `build-workspace` does not clean, to keep the inner loop short
- `pull-workspace` cleans
- `update-workspace` cleans

A full workspace cleanup takes about 20 seconds.

Each repo decides its own retention policy for:

- Maven-local artifacts under `~/.m2/repository`
- local Docker images, where applicable

Current retention policy:

- library-style repos keep the current version, the newest `5` version directories, and only delete older Maven-local versions once they are also older than `30` days
- service/consumer repos keep the current version, the newest `2` version directories, and only delete older Maven-local versions once they are also older than `14` days
- Docker images use a count-only policy and keep the newest `2` image ids by tag time for each configured image repository

In other words, Maven-local cleanup currently uses a mixed count-and-age rule, while Docker cleanup uses count only.
