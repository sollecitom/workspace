# Combined workspace review — build, update and code health

> **Scope.** This file combines two independent reviews of the same workspace on 11 December 2026: the investigation at [/Users/msollecito/coding/workspace/analysis/WORKSPACE_INVESTIGATION.md](/Users/msollecito/coding/workspace/analysis/WORKSPACE_INVESTIGATION.md) and the build-and-update audit at [/Users/msollecito/coding/workspace/analysis/WORKSPACE_BUILD_UPDATE_AUDIT.md](/Users/msollecito/coding/workspace/analysis/WORKSPACE_BUILD_UPDATE_AUDIT.md). No code was changed for either review. The combined file keeps the investigation’s shape — findings by project, then by severity, each with a brief explanation, its cost and a fix idea — and folds in the audit’s deeper evidence, reproduced fixtures and wider project coverage. Where the two disagree, the audit’s reproduced behaviour wins over a source-only reading, and the finding says so.

## How this combined report is organised

1. Findings come by project, then by severity inside the project — High, then Medium, then Low. Each project opens with a short snapshot so the architecture is stated once.
2. Every finding has three parts. The opening sentences say what the issue is. “Cost” says what you pay if you leave it. “Fix idea” gives the smallest credible direction.
3. The audit tags findings with short codes — `W` for workspace, `S` for scanning and Swissknife, `P` for product and runtime, `G` through `X` for the investigation’s own codes. Both sets are kept where they add information, so you can cross-reference either source.
4. “Evidence” matters. “Reproduced” means the behaviour was observed in a fixture, a dry-run or a focused execution. “Traced” means it was followed through the current source. High means data loss, false verification or a broken contract on a normal path. Medium is a conditional correctness or operational risk. Low is a local wart with a small blast radius.
5. All file links are absolute paths. Counts exclude `build/` and `.gradle/`. Prior reports consulted are [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md), [/Users/msollecito/coding/workspace/CONTEXT.md](/Users/msollecito/coding/workspace/CONTEXT.md) and [/Users/msollecito/coding/workspace/ENGINEERING_PRINCIPLES.md](/Users/msollecito/coding/workspace/ENGINEERING_PRINCIPLES.md).

## At a glance

| Project | High | Medium | Low | One-line health |
|---|---|---|---|---|
| Workspace orchestration | 4 | 6 | 2 | Clear flows, unsafe defaults |
| gradle-plugins | 3 | 4 | 2 | Central and tiny, barely tested |
| swissknife | 1 | 4 | 3 | Broad and disciplined, scan parsing risk |
| pillar | 3 | 4 | 3 | Strong tests, identity and retry risk |
| modulith-example | 0 | 2 | 2 | Honest template, partly simulated |
| element-service-example | 4 | 3 | 2 | Full-featured, delivery semantics at risk |
| Tools and license audit | 0 | 3 | 0 | Useful, permissive inputs |
| acme-schema-catalogue | 0 | 1 | 0 | Clean syntax, no compatibility gate |
| lattice | 2 | 1 | 0 | Core ordering defects |
| Examples and quality-scorer | 0 | 1 | 1 | Small, artifact not exercised by build |
| Cross-project | 1 | 4 | 3 | Coherent platform, tracing missing |

1. The workspace is disciplined and, by codebase standards, unusually well documented where decisions were hard. Nothing blocks daily work today.
2. The danger is concentrated in verification that can look green while proving less than it claims. That pattern appears in the orchestrator, the scan, the license audit and the service delivery paths, and it is worth treating as one problem rather than five.
3. The fix order at the end reflects blast radius, not finding order. The convention layer and the orchestration defaults come first because everything else inherits them.

## System architecture in brief

1. The root repo at [/Users/msollecito/coding/workspace/justfile](/Users/msollecito/coding/workspace/justfile) owns orchestration, policy and documentation. Each nested project is its own Git checkout, ignored through [/Users/msollecito/coding/workspace/.gitignore](/Users/msollecito/coding/workspace/.gitignore). Order is an execution policy over independent Gradle builds, joined by version catalogs, Maven Local and `publication-state.properties`. Each repo finishes its requested steps before the next begins.
2. The chain is “gradle-plugins → acme-schema-catalogue → swissknife → pillar → lattice → tools, examples, both services, quality-scorer”, with the service examples consuming Pillar, Swissknife and the catalogue at fixed pins — currently Gradle Plugins “1.0.58”, Swissknife “1.0.81”, Pillar “1.0.57”. Fix a shared contract at its owner, then verify both services resolve the new artifacts.
3. Both services compose modules in one `Service` class, check driven-adapter readiness, start modules in name order, serve health and metrics on a separate port, and close in reverse with failures reported rather than swallowed. They build with the configuration cache, then run Jib, container tests and Trivy with `--no-configuration-cache` because Jib 3.5.x serialises `Project`.

---

## 1. Workspace orchestration — Justfile, `workspace.sh` and scripts

### Snapshot

1. The root [/Users/msollecito/coding/workspace/justfile](/Users/msollecito/coding/workspace/justfile) names the flows. `build-workspace` is “build publish”, `pull-workspace` adds pull and cleanup, `update-workspace` adds update and a compact license audit, and `--no-cache` swaps `build` for `rebuild`. `just execute <step>...` in [/Users/msollecito/coding/workspace/scripts/workspace.sh](/Users/msollecito/coding/workspace/scripts/workspace.sh) at 1,037 lines is the single composition point. It validates step ranks — pull 10, update 20, build 30, publish 40, audit 45, cleanup 50 — and rejects duplicates, unknown steps and `build` with `rebuild`. That is a well-judged guardrail.
2. The good ideas are real. [/Users/msollecito/coding/workspace/scripts/publish-if-changed.sh](/Users/msollecito/coding/workspace/scripts/publish-if-changed.sh) hashes jars, POMs and module metadata so a dependency-only change still republishes. Base images resolve to digest-pinned Temurin references. Stale `.trivyignore` entries are reaped only when no image reports them. Every run ends with a summary of updates, times and test counts. The audit also verified all six flow combinations expand as documented and that unknown flags, duplicates and reversed order fail.

### High

1. **W01 / W-H1 — Bare `just` mutates Git.** In the root and five nested projects, bare `just` selects `push`, which stages everything, commits as “WIP”, rebases and pushes. In five others it selects `reset-all`, which discards tracked edits and deletes untracked files. Both service worktrees held local edits during the audit. *Evidence:* Reproduced by dry-run in all 11 Justfiles.
   1. *Cost:* A discovery command can publish unreviewed work or destroy it. This is the single most dangerous default in the workspace.
   2. *Fix idea:* Give every Justfile an explicit read-only default that lists its commands. Assert that bare `just --dry-run` selects it at the root and in every enrolled checkout.

2. **W02 / W-H2 — A checkout without a Justfile can pass.** An existing child directory with no Justfile inherits the root `build` no-op through Just’s parent search. The dispatcher reported the child “built successfully” and exited zero. Other implicit recipe calls share the lookup, the optional `publish` probe hides parse diagnostics, and install detects `.git` only, which excludes linked worktrees.
   1. *Cost:* A green workspace build can skip a whole project. Partial or linked checkouts then fail in ways that hide the cause.
   2. *Fix idea:* Preflight each checkout’s Git root and local Justfile before any mutation. Pin Justfile and working directory in dispatch, require the declared recipes, and surface lookup failures. Cover missing and malformed Justfiles, partial checkouts, linked worktrees and the root’s intentional no-ops with fixtures.

3. **W03 — The license audit runs before its runner can be built.** The first compact audit targets Gradle Plugins. It installs the Tools application before Swissknife publishes or Tools syncs its own catalog. With an empty Maven Local, offline Gradle failed on the convention marker “1.0.58”; with conventions seeded it failed on `sollecitom.swissknife:logger-slf4j-adapter:1.0.81`; with both, the executable installed. The warm check verifies only that the binary still exists.
   1. *Cost:* A fresh checkout can stop before reaching the producer that makes the runner installable, so maintenance depends on warm state. A warm run can silently use an older runner.
   2. *Fix idea:* Make the runner independent of workspace publications, or place it in the dependency order after its producers and before the audit. Install from the intended Tools revision, and test maintenance from an empty isolated Maven Local plus a changed Tools dependency.

4. **W04 / W-M1 — A failed image update can leave an unverified pin.** The updater writes candidate `dockerBaseImageParam` before resolving the fallback or running `update-all`. A missing fallback or failed update kept the candidate; two failed builds kept the unverified fallback; a pinned-major failure restored the whole `gradle.properties`, erasing an unrelated good edit; the `EXIT` handler discards the backup; an update-only flow stores a pin with no verification. The temp-file rewrite also changed mode “0644” to “0600” in a fixture.
   1. *Cost:* The next build inherits a digest that never passed, and an attempted rollback can delete a valid unrelated change.
   2. *Fix idea:* Resolve candidate and fallback first, pass the choice to Gradle as an explicit override, and persist only the verified digest. If writing in place, restore only the owned key, preserve permissions, and skip unchanged bytes. Define update-only as a proposal or label it unverified. Test discovery failure, failed dependency update, both success paths, failure of both builds, interruption and unrelated edits.

### Medium

5. **W05 — `rebuild` can test stale internal versions.** Nine projects refresh internal pins in `build` and omit that step in `rebuild`. Yet `build-workspace --no-cache` still publishes upstream artifacts. Acme omits `clean`; the service rebuild’s second invocation adds `--rerun-tasks` without `--refresh-dependencies`. The clean-room promise in [/Users/msollecito/coding/workspace/README.md](/Users/msollecito/coding/workspace/README.md) is broader than the implementation.
   1. *Cost:* A rebuild can pass against a previous producer version while claiming to verify the new one.
   2. *Fix idea:* Resolve internal pins in both profiles and write down what each refreshes or may reuse. Publish a throwaway artifact version and confirm both paths resolve it while its predecessor stays installed. Isolate the store for a true cold profile if that is what `--no-cache` should mean.

6. **W06 — Version sync accepts partial publication evidence.** [/Users/msollecito/coding/workspace/scripts/update-internal-catalog-versions.sh](/Users/msollecito/coding/workspace/scripts/update-internal-catalog-versions.sh) drops unresolved coordinates from a shared version ref. With evidence for one of two coordinates, a fixture advanced both from “1.0.0” to “2.0.0”. A tracked version or a metadata entry counts even when the artifact files are absent, and plugin marker lookup trusts the Gradle Plugins version without confirming marker membership.
   1. *Cost:* Catalogs can advance to versions that resolve on a well-populated machine and fail on a clean one. This is W-M2 from the investigation, with a reproduced fixture behind it.
   2. *Fix idea:* Require every coordinate in a ref at the same candidate version, in the store Gradle will actually use, and name the missing coordinate in the result. Use a TOML-aware parser or enforce a declared grammar with tests. Cover partially published groups, missing markers and POMs, metadata-only versions and formatting variants.

7. **W08 — Toolchain upgrades precede any compatibility check.** Maintenance can change Just, `jq` and the Temurin cask before compiling anything. Holds apply to installed packages, `check` demands Homebrew and Buildx even for steps that never use them, and there is no Java or daemon-readiness check. All eleven wrapper scripts are byte-identical, each fetches version and checksum, and an exact match still invokes Gradle.
   1. *Cost:* A toolchain upgrade can break a working checkout before verification starts, unchanged wrapper checks pay for a Gradle run, and unrelated commands block on prerequisites they do not need.
   2. *Fix idea:* Make machine upgrades independently selectable and define compatible toolchain versions. Validate metadata with bounded timeouts, resolve once per run, return before Gradle on an exact match, and share one updater. Exercise held, fresh, matching, incompatible and invalid-metadata cases.

8. **W09 — Cleanup and updates share mutable state.** Maven cleanup keeps the current version plus a count and age window, while a later consumer’s catalog may still pin an older one, and cleanup runs per producer before later consumers build. Docker cleanup ranks IDs then deletes tags from an earlier listing. Concurrent runs share repo properties, Maven Local, a fixed event path and a fixed `.trivyignore.tmp` name.
   1. *Cost:* Pruning can remove what a later project needs or delete a moved tag. Two runs can overwrite each other’s inputs and logs.
   2. *Fix idea:* Prune after verification, protect versions from actual consumer catalogs, and recheck image IDs before deleting tags. Give mutating runs a single-writer boundary and unique event paths. Add a preview and fixtures for old pins, moved tags and interrupted cleanup.

9. **W10 / W-L2 — Summaries can misstate the result.** The build total looks only under root `build/test-results`; a child with a five-test subproject report printed “no tests”. The script labels a difference between console counts and XML totals “up to date” without evidence for cached, stale or missing reports. A child whose `updateSummary` returned 17 still produced “No dependencies were updated”, because the task compares unstaged changes with `HEAD` and the root collects before build, fallback and publish settle.
   1. *Cost:* Missing evidence reads as an empty suite and a real update reads as no change, so regressions and partial updates hide in the summary meant to reveal them.
   2. *Fix idea:* Record structured task outcomes and report files per repo, project and task. Distinguish executed, up-to-date, cached, skipped and missing. Capture owned changes against a before-and-after baseline and report final accepted versions after publish. Test subprojects, retries, cache hits, staged and pre-existing edits, fallback and failed collection.

10. **W11 — Failure output disappears when it is most needed.** Live logging keeps only the latest recipe file. The `EXIT` path removes logs and summaries, and the boxed summaries print only after the whole loop completes — by which point a failed update may already have changed dependencies, Homebrew tools or local artifacts. Lock recovery greps one console string, retries the whole recipe, and runs `gradlew --stop` plus a broad `pkill -f GradleDaemon`.
   1. *Cost:* The logs that diagnose a partial change are deleted, and broad daemon termination can interrupt someone else’s build.
   2. *Fix idea:* Retain bounded failure logs and emit a run receipt on every exit — repo, revision, stage, duration, status, retries, state changes. Scope retries to the actual build or Gradle user home and preserve the original exit code. Keep live progress and add machine-readable output from the same events.

### Low

11. **W12 / W-L1 — The runner’s interfaces rest on shell conventions.** One 1,037-line script holds dispatch, Git, retries, registry calls, image state and summaries. Stage names are duplicated between ranking and dispatch; checkout names are duplicated between the Justfile and the license CLI; `execute` expands variadic text into the shell before Bash validates it; Swissknife sources a properties file as shell; several edits assume BSD `sed` and the BSD `script` interface.
   1. *Cost:* Adding a project, a stage or an automation caller needs coordinated edits in several places, and behaviour is harder to predict and to test.
   2. *Fix idea:* Define one manifest for repo identity, stages and required recipes. Pass steps as arguments and properties as parsed data. Move image selection and summary formatting into testable functions with explicit inputs. Keep the CLI while simplifying inside it, and promise Linux only after a compatibility test passes there.

12. **S10 — Base-image discovery makes unbounded, repeated registry calls.** The updater uses one authenticated list request with a large page size, no pagination contract and no timeout, and it can query the same repository again per project and per candidate or fallback.
   1. *Cost:* Maintenance delays grow with registry size, and a missed tag can undermine the candidate choice.
   2. *Fix idea:* Bounded, paginated lookups with explicit no-match, throttling and malformed-data outcomes. Reuse results per repository within a run and test recorded responses for large registries and transient failures.

---

## 2. gradle-plugins — the convention layer

### Snapshot

1. Two published components in [/Users/msollecito/coding/workspace/gradle-plugins/settings.gradle.kts](/Users/msollecito/coding/workspace/gradle-plugins/settings.gradle.kts): `components/base` with 21 main files and roughly 1,820 lines, and `components/kotlin-jvm` with one 30-line file, plus a one-file `buildSrc` that registers `writePublicationState`. Ten tracked tests passed under standalone JUnit in the audit, against about 104 test lines. Consumers use stable plugin IDs at “1.0.58” and never import implementations. The composite is [/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/KotlinLibraryConventions.kt](/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/KotlinLibraryConventions.kt); [/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGate.kt](/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGate.kt) is the largest file and the best tested.
2. Style is modern Gradle Kotlin: abstract `Plugin<Project>` classes, abstract `Property` extensions, `configureEach`, `providers.provider`, and `@DisableCachingByDefault` with a reason. No `!!`, `lateinit` or `GlobalScope` in main code. The vulnerability floor list in `KotlinLibraryConventions` is the best-commented code in the workspace. The audit’s timed Gradle runs reached bounds during compilation, which it records honestly rather than reading as failure.

### High

1. **S01 — Scan freshness and exception removal are under-specified.** The services request `securityScan`, a Gradle test task whose inputs cover the image fingerprint, classpath, scanner configuration and the optional ignore file. Advisory database version and age are not inputs. Automatic `.trivyignore` removal intersects whatever report files happen to exist; a missing file shrinks the image set and a stale file can swing the intersection.
   1. *Cost:* A passing scan can outlive the vulnerability data it was checked against, and an exception can be removed before every image carrying it has been checked.
   2. *Fix idea:* Define a daily cache policy and a freshness requirement for maintenance. Tie each report to an explicit expected image set, image IDs, scanner and database versions and scan time. Remove an exception only when all applicable reports are current. Add structured ownership and expiry, and test new advisory data on a known image, a missing report, an obsolete report and opposite findings from two images.

2. **S08 — Build, container test and scan can verify different images.** Starters derive image references from configurable `dockerRemoteRepository`. Scanner projects use fixed GHCR references. Test containers build a reference from their own configuration. The convention depends on Jib and the fingerprint but never passes the resolved reference to the tests. Element’s migrator has the same split.
   1. *Cost:* With an override, tests and scans can pass against an older image under another reference — or fail because that reference does not exist, for reasons unrelated to the image just built.
   2. *Fix idea:* Have the build declare one resolved image reference and immutable local ID or digest. Pass that output into the container and scan tasks and record what was verified. Treat verifying a separately deployed image as an explicit target. Prove with a functional test that changing the repository or tag updates every related input.

3. **G-H1 — The conventions that configure hundreds of modules have almost no tests.** Two test classes cover the publish gate and the minimum-version rule; `JibDockerBuildConvention`, `SecurityScanConvention`, `ContainerBasedServiceTestConvention`, `TestTaskConventions` and `RepositoryConfiguration` have none. This repeats S01 and S08’s root cause from another direction: shared verification seams are exactly where task wiring, cache semantics and identity need proving once.
   1. *Cost:* A convention can compile, publish and silently misconfigure every consumer, discovered only by building everything else — which conflates a plugin fault with a consumer fault.
   2. *Fix idea:* Add Gradle TestKit and functional fixtures under the same wrapper consumers use, covering plugin IDs, task and source-set creation, publication and cache behaviour. `PublicationHashGate` proves the team writes this style well; extend it sideways first.

### Medium

4. **W07 — Publication state and Maven Local can disagree.** The gate compares current outputs with tracked hashes and checks expected local files for existence only. In a fixture, a missing installed artifact returned `LOCAL_PUBLISH_REQUIRED`, while correct bytes and different bytes under the same coordinate both returned `UNCHANGED`. The shell inventory works from discovered JARs and nearby POM and module files. Marker POMs that plugin resolution needs are not treated as first-class, and a failed publish can restore the version property while leaving partial files behind. *Evidence:* Reproduced.
   1. *Cost:* A producer can skip a repair and leave consumers on wrong bytes or unable to resolve a plugin marker. Later runs depend on the history of one machine’s store.
   2. *Fix idea:* Generate one inventory from the real Gradle publications, including markers, target version, hashes and repository. Verify the installed inventory before skipping or advancing consumers. Stage and promote where supported, or detect and repair a partial publish. Cover missing markers, changed bytes, a custom Maven Local, interruption, metadata-only changes and stable no-change runs.

5. **W13 / G-M1 — Dependency floors rewrite a request in rule order.** The convention applies every matching rule to the original version and calls `useVersion` each time. With a group floor of “2.0.0” followed by a specific floor of “1.1.0”, resolution landed on “1.1.0”; reversed, it landed on “2.0.0”. A request for `[1.5,2.0)` with a floor of “1.1.0” resolved below its own range, and a normal Java publication kept the declared selector in the generated POM, so consumers cannot see the effective policy. The checked-in defaults have no overlapping pair, so this is a latent defect the fixture exposes. *Evidence:* Reproduced through Gradle resolution.
   1. *Cost:* The resolved version can fall below a configured floor or outside a consumer’s range, silently. Nothing in build output records that a version was forced, so “why is Netty at this version” means reading convention source.
   2. *Fix idea:* Compute the effective floor once per coordinate. Apply a constraint that preserves a compatible declared range and reports an actionable conflict when no overlap exists. If the guarantee must reach consumers, publish it as a constraint or explicit version mapping and verify the generated metadata. Log each forced upgrade at `lifecycle`. Add fixtures for both rule orders, ranges, transitive conflicts and consumption without the convention applied.

6. **S09 — Builds can resolve from an unrestricted Maven Local.** Many consumer settings check an unfiltered Maven Local before upstream repositories for plugins and dependencies. The shared project-level convention narrows Maven Local to internal groups, but it does not govern the settings-level path. No verification metadata or lockfiles were found in the ten tracked repos. Wrapper hashes and base-image digests protect only those inputs.
   1. *Cost:* Resolution varies with one developer’s local store even when catalogs and pins match. Provenance weakens and failures stop reproducing across machines.
   2. *Fix idea:* Route internal groups exclusively to the intended repository and isolate the artifact store for automated builds. Decide which dependencies need checksums or graph locks, then verify origin and hashes for external libraries and internal plugin markers in an isolated build.

7. **P09 — Jib fingerprinting and cache normalisation disagree.** The fingerprint task declares a normalised classpath input, then writes absolute paths into its output and reads whole file contents into memory. Equivalent inputs in different checkout paths can yield different fingerprints while Gradle reuses the normalised cache entry. The target platform comes from the host and is not among the fingerprint fields; the helper picks `arm64` on Apple Silicon and `amd64` otherwise, a branch that needs a test before Linux on `arm64` is ever targeted.
   1. *Cost:* Cache hits and fingerprints disagree across checkouts and platforms, and hashing whole files adds avoidable peak memory.
   2. *Fix idea:* Hash the ordered logical classpath with bounded reads. Declare platform and every meaningful image input, or use the built image’s own identity as the verification input. Test relocated checkouts, architecture selection, content changes and cache reuse.

### Low

8. **G-L1 — One 30-line file earns its own published artifact.** `components/kotlin-jvm` exists for `KotlinTaskConventions` alone, which sets the JVM 25 target, `progressiveMode` and `-Xjsr305=strict`.
   1. *Cost:* A version, a state entry and a consumer coordinate, forever, for no isolation benefit.
   2. *Fix idea:* Fold it into `components/base` at the next major version, or write one sentence justifying the split.

9. **G-L2 — Update-summary logic lives twice.** The root [/Users/msollecito/coding/workspace/gradle-plugins/build.gradle.kts](/Users/msollecito/coding/workspace/gradle-plugins/build.gradle.kts) and the `base` component each register an `UpdateSummaryTask` that diffs the tree against `HEAD`.
   1. *Cost:* Two implementations to drift, in the project whose job is removing duplication for everyone else. W10 covers the downstream summary damage when the two disagree with reality.
   2. *Fix idea:* Keep one implementation and call it from the other.

---

## 3. swissknife — general-purpose libraries

### Snapshot

1. General-purpose Kotlin libraries at [/Users/msollecito/coding/workspace/swissknife](/Users/msollecito/coding/workspace/swissknife), “1.0.81”, 26,266 lines, 775 files and 102 subprojects — 101 in the audit’s count, the difference being how the root is tallied. The rule that nothing company-specific belongs here holds in the catalog: no `sollecitom-pillar` references. Tracked test sources sit in 55 modules.
2. The shape is a vocabulary plus adapters: `core/domain` and `ddd/domain` define `Id`, `Name`, `Event`, `Command`, `Query` and hexagonal ports; `correlation/core/domain` defines `InvocationContext`; messaging, serialization, OpenAPI, SQL, JWT, cryptography, logging and OpenTelemetry each layer `domain`, `utils` or `adapter`, then `test/utils` and `test/specification`. The compliance engine — one `ComplianceRule`, `ComplianceRuleSet` and `ComplianceChecker` for JSON, Avro and OpenAPI — is the standout abstraction. Style is consistent: specification tests, `assertk`, 259 `api(` against 97 `implementation(`, and no `GlobalScope` anywhere.

### High

1. **S02 — A malformed scanner report can look clean.** Trivy parsing rejects unreadable text, yet report recognition accepts JSON with merely a recognised top-level field. Structural type mismatches fall back to an empty array or skip result elements. The gate defaults to “HIGH” and “CRITICAL” and does surface accepted-but-present entries.
   1. *Cost:* An incomplete report produces the same pass as a clean image. The scan overstates what it verified, which is worse than not scanning.
   2. *Fix idea:* Validate the report shape before mapping findings. Support legitimate clean output explicitly and fail the scan on wrong types, missing required fields or unsupported schemas. Extend the parser suite to separate missing clean sections from structurally invalid input and partial records.

### Medium

2. **S03 — The scanner trusts a mutable tag and the Docker daemon.** The Trivy container resolves by version tag and can reach the Docker socket through a read-only bind. The bind governs writes to the mounted file; daemon API permissions are a separate boundary entirely.
   1. *Cost:* A changed tag swaps in a differently privileged component, and a scanner with daemon access can affect workloads beyond the image under inspection.
   2. *Fix idea:* Pin the scanner by digest and scan an image archive where supported. Otherwise use an isolated daemon with separately restricted permissions.

3. **S04 — Container version lookup fails brittlely.** [/Users/msollecito/coding/workspace/swissknife/scripts/update-container-versions.sh](/Users/msollecito/coding/workspace/swissknife/scripts/update-container-versions.sh) fetches the newest 100 Docker Hub records by update time, parses them with text patterns, and makes an unbounded call that ignores HTTP status. A no-match response can fail an assignment before the intended diagnostic runs, and the script edits the properties file and Kotlin defaults as separate writes.
   1. *Cost:* Updates stall, miss releases, or die on an empty result, and a partial edit can leave properties and Kotlin defaults out of sync.
   2. *Fix idea:* A paginated registry client with a timeout and explicit no-match, throttling and malformed-data outcomes. Stage the whole update and generate or check the Kotlin defaults from one authoritative list. Test recorded responses and failed writes.

4. **S07 — Configured severities never reach the shared assertion.** The Gradle convention declares `severities`, forwards it as `securityScan.severities`, and all three image specs inherit the shared specification — which reads the image name and invokes the assertion with its default set anyway. The shared scan specification also sets a 20-minute timeout that overrides the ordinary default.
   1. *Cost:* A caller can request a stricter policy and receive the default check with no error. Today’s services use the default, so the cost lands on the first future override.
   2. *Fix idea:* One explicit severity contract shared by the task and the assertion, rejecting unknown names. Test the handoff through a Gradle fixture with a non-default set and a deterministic scanner result, and make the report state which severities were evaluated and which can fail the run.

5. **P16 — Advertised Pulsar settings cannot load in the services.** Both starters pass the configuration output straight to Pulsar `loadConf`. Swissknife enumerates fields by reflection but emits a flattened string map. Against Pulsar “5.0.1” with no broker, string values for `tlsProtocols` and `lookupProperties` raised Jackson type errors, while real sets and maps loaded and a scalar timeout loaded as a string. Field-name tests pass throughout. *Evidence:* Reproduced at the client builder.
   1. *Cost:* A valid-looking collection setting can stop either service from starting, and the existing tests cannot catch it because they verify names, not conversion.
   2. *Fix idea:* Define supported keys with explicit types at the Swissknife boundary. Keep scalar overrides, parse structured YAML as collections before applying settings, and return property-specific startup errors. Test the real builder with valid and invalid overrides — no broker needed.

6. **P17 — One Element event can be Avro-decoded five times.** On the handled path, Pillar reads `value` to validate, again to fork the invocation context, and again to select a handler. The composite-event helper reads it twice more. Each access delegates to the Pulsar message, Pulsar “5.0.1” decodes per access, and the Avro schema allocates and deserialises a fresh record each time.
   1. *Cost:* Five decodes of CPU and allocation per handled delivery, before any retry. Throughput impact is unmeasured, so the cost is stated as work, not as a benchmark.
   2. *Fix idea:* Decode lazily once per delivery in the adapter, or carry the validated typed value through the pipeline. Keep metadata filtering ahead of decoding so irrelevant events stay cheap. Add an instrumented test that counts decodes on a handled delivery, then measure representative sizes before optimising further.

7. **S-M1 — The riskiest adapters have the thinnest tests.** The 0.68 test-to-main ratio averages well-covered pure domains with sparsely covered Pulsar and Postgres adapters — the modules whose failures need real infrastructure to reproduce.
   1. *Cost:* Coverage is inverted against diagnostic difficulty. The failures you most need caught are the least likely to be caught.
   2. *Fix idea:* Set a floor that every `adapter` and `container` module carries its specification tests, inherited from a fixture. The pattern already exists; enforce it in the build rather than relying on habit.

### Low

8. **S-L1 — A validation `TODO` can pass invalid input.** OpenAPI request validation notes that a path removes `const` from a schema. Other projects build validation on this library.
   1. *Cost:* A quiet correctness risk in a security-adjacent library, tracked only as a comment.
   2. *Fix idea:* Pin today’s behaviour with a test before fixing it, and promote the `TODO` to a tracked issue.

9. **P10 — A full Flow batch can wait for one more element.** The size-only chunk path checks fullness only before appending the next element. A per-collection accumulator handles repeated collection separately.
   1. *Cost:* A size-based consumer on a sparse or long-lived stream waits past a ready batch. Latency, not correctness, in most uses.
   2. *Fix idea:* State when a full chunk must become visible, test a completed chunk while the upstream stays open, and emit at the threshold.

10. **S-L2 — Breadth turns small changes into workspace events.** A breaking change in `core/domain` means a publish, catalog updates in three consumers and three rebuilds. The publish gate softens the unchanged case; it cannot soften coordination.
    1. *Cost:* A steady tax on low-level work, growing with module count — and 102 modules is already a lot to navigate with a three-line README at [/Users/msollecito/coding/workspace/swissknife/README.md](/Users/msollecito/coding/workspace/swissknife/README.md) as the only consumer-facing guide.
    2. *Fix idea:* Publish a BOM so consumers align all `swissknife` modules in one declaration, and generate a one-line-per-module index from [/Users/msollecito/coding/workspace/swissknife/settings.gradle.kts](/Users/msollecito/coding/workspace/swissknife/settings.gradle.kts), checked in and refreshed by `update-workspace`.

---

## 4. pillar — company-specific libraries

### Snapshot

1. The Acme layer over Swissknife at [/Users/msollecito/coding/workspace/pillar](/Users/msollecito/coding/workspace/pillar), “1.0.57”, 39 subprojects — 38 modules plus root by the audit’s count — and 12,042 lines with a 0.80 test-to-main ratio, the best in the workspace. The catalog confirms one-way dependence: 52 references to `sollecitom-swissknife`, none returned. Tracked tests sit in 22 modules. One smell survives the discipline: the Acme business domain exports HTTP and messaging facilities as `api`, coupling business-type consumers to adapters.
2. Identity is the centre — `AcmeJwtScheme`, and `GatewayInvocationContextFilter` building an `InvocationContext` from a bearer token behind a Guava cache of 500 entries at 30 minutes. `GatewayHttpFilter` verifies at the edge; `StandardHttpFilter` trusts a gateway header behind it. Conventions bundle into `CompanyConventions`, implemented by `Example`, and context receivers make capabilities compile-time requirements. JSON and Avro serialization stacks deliberately duplicate each other under company naming rules, held honest by shared specification bases. Topics pair with serdes as single values.

### High

1. **P05 — Service identity assumes a trusted gateway.** The standard service filter parses forwarded invocation context as identity. The unfinished gateway combines token authentication with forwarded context, and its cache omits the authority-specific validation context used on a miss. Element defaults to a `ClusterIP` service and the chart establishes no gateway-only network boundary. Entitlement checks downstream trust whatever identity they receive.
   1. *Cost:* Reach a service without the trusted boundary and it acts on context whose origin was never established. A cached token can also be reused under a different authority policy. Severity is High before any external exposure; today the exposure is conditional.
   2. *Fix idea:* Strip external context headers at ingress, verify the provenance of internal context, and scope token caching to effective issuer, audience and policy. Prove it through the public service entry point before external exposure.

2. **P13 — An unsupported event version can stall a subscription while readiness stays green.** Handlers dispatch by event name and version. An unsupported version of a known event enters a serial retry loop with no attempt limit, and a test explicitly asserts repeated retries with no acknowledgement. Other failure kinds take a fatal path by default. Element reports database and broker readiness, which says nothing about processor progress, and each module derives a durable failover subscription that replicas share.
   1. *Cost:* One incompatible event during a rollout can hold every later event on its subscription indefinitely, behind a green health check.
   2. *Fix idea:* Treat mixed producer and consumer versions as a rollout contract. Support the required version window; for incompatible input, stop the partition visibly or park it durably with alerting and replay. Expose per-subscription lag, current event version, last success and retry reason. Design the retry boundary with P04 in the element section so recovery cannot repeat completed external effects.

3. **P-M4 — The JWT cache outlives revocation.** Verified tokens are cached by token string alone, with expiry checked on read. The authority is used on a miss and absent from the key, and revocation waits for token expiry or the 30-minute cache expiry. This is the mechanism underneath P05’s second half, kept separate here because it also bites in a correctly gatewayed deployment.
   1. *Cost:* Up to 30 minutes of revoked access, plus a shared entry if two domains ever accept one token through a shared issuer.
   2. *Fix idea:* Key by token and authority, and write the revocation window down as an accepted risk with its duration.

### Medium

4. **P-M1 — The tenant is hardcoded.** `actor()` assigns `Example.tenant` to every `UserAccount`, and that type says “TODO remove”.
   1. *Cost:* A multi-tenant service attributes every request to one tenant, silently. On a data-isolation boundary that is a security defect in waiting.
   2. *Fix idea:* Derive the tenant from the token or configuration as a required filter input, and promote the `TODO` to a tracked defect.

5. **P-M2 — Customer test status is invented.** `customerWithId()` returns `isTest = false` for everyone, pending lookup.
   1. *Cost:* Anything that treats test customers differently — relaxed validation, suppressed billing, verbose logging — treats real test traffic as production, invisibly.
   2. *Fix idea:* Inject the lookup with no default, so a service cannot start without deciding where customer truth lives.

6. **P-M3 — The gateway cannot build actors the type system advertises.** Swissknife defines service accounts and impersonation. Pillar builds only a direct `UserAccount`. Exhaustive matches compile and fail at runtime instead.
   1. *Cost:* A production surprise on the authentication path where a startup error was available.
   2. *Fix idea:* Return an explicit unsupported-actor error at the filter.

### Low

7. **P-L1 — Access scope is always empty.** `accessScope()` returns an empty container pending JWT custom attributes, so scope checks read a structurally empty value.
   1. *Cost:* Authorisation that looks enforced and is not.
   2. *Fix idea:* Return a distinct “unsupported” result or log once at startup that scope checks are inactive.

8. **P-L2 — An empty rule set reports compliance.** `AcmeTracingHeadersOpenApiRules` contains “put some rules here” and still participates in a compliance check, which an empty set cannot fail.
   1. *Cost:* A green result for headers nobody checked.
   2. *Fix idea:* Populate the rules or unwire the set. An absent check should look absent.

9. **P-L3 — Context receivers are an unwritten bet.** They make handlers read cleanly and the same code opaque without knowing which receiver supplies what. The Kotlin feature is still evolving.
   1. *Cost:* A steeper learning curve and a possible syntax migration across every handler in two projects.
   2. *Fix idea:* Keep the bet and record it as a decision with its exit cost. No decision records exist in any focus project; start with this one.

---

## 5. modulith-example — the banking template

### Snapshot

1. A modular monolith template at [/Users/msollecito/coding/workspace/modulith-example](/Users/msollecito/coding/workspace/modulith-example) — 2,913 lines, 87 files, 46 subprojects, test ratio 0.37. Holders send payments, deposits arrive as events, and ownership, identity and balance rules reject invalid payments. The taxonomy is the product: command endpoints publish and await a result over NATS, event endpoints publish unrejectable facts, event processors publish successors. Three modules exist — payment command endpoint, deposit event endpoint, account event processor — each sliced into domain, application, HTTP adapters split three ways, Pulsar or NATS adapters, wiring and a test specification. The audit’s dry-run selected 200 tasks for image verification and timed out on a cold ordinary build, which it reports as a bound rather than a result.

### Medium

1. **P06 / M-GAP — The successful request is partly simulated, and the docs say otherwise.** The starter composes deposit and payment modules. The account processor is registered in Gradle and unwired in the starter, its business handlers are `TODO`s, and the payment module waits for a simulated success after publishing. HTTP and container tests therefore exercise adapters and composition. The README marks account processing as done while the improvement notes describe the stub, and the settings file repeats some starter and test declarations.
   1. *Cost:* Passing adapter tests can be mistaken for evidence of posting, replay safety or genuine refusal. Duplicate includes cloud the Gradle graph a template reader is meant to learn from.
   2. *Fix idea:* Label simulation at the entry point and in test names. For a complete reference, wire the processor, use stable command identities and real downstream outcomes, and cover success, refusal, duplicates and replay in the shared service specs. Remove the duplicate declarations after proving the project graph is unchanged.

2. **M-M1 / M-M2 — Composition is copied, and its timeouts are invisible.** The `Service` class duplicates the element service’s almost line for line — readiness, lifecycle order, HTTP adapters and a Pulsar client built with `.connectionTimeout(30, SECONDS).operationTimeout(30, SECONDS)` inline. Thirty seconds decides how long a payment command waits before its HTTP caller gives up, with no constant and no configuration key.
   1. *Cost:* Lifecycle fixes must be made twice and will drift, discovered during an incident. The latency value can be neither tuned nor found without reading client construction.
   2. *Fix idea:* Extract a composition helper into Swissknife’s service or web-service domain, parameterised by module set and clients. Promote both timeouts to `ServiceProperties` with 30 seconds as the stated default. One convention repairs both services.

### Low

3. **M-L1 — A stale property contradicts the catalog.** `gradle.properties` carries `sollecitomGradlePluginsVersion=1.0.0` while the catalog pins “1.0.58”. The property is unused today.
   1. *Cost:* Trivial here, copied into every future service this template spawns.
   2. *Fix idea:* Delete it, or fail the build on disagreement. In a template, deletion teaches better.

4. **M-L2 — The query side is specified and unbuilt.** A transaction-history query endpoint is described and marked “To Do”. Commands and processing are proven; projections are not.
   1. *Cost:* A reader may assume query endpoints are as proven as command endpoints.
   2. *Fix idea:* Build the smallest query endpoint with its projection, or state at the top of the module list that the query side is an unproven sketch.

---

## 6. element-service-example — the element service

### Snapshot

1. A full modular monolith at [/Users/msollecito/coding/workspace/element-service-example](/Users/msollecito/coding/workspace/element-service-example) — 18,380 lines, 508 files, 62 subprojects, test ratio 0.31. Postgres through R2DBC, Liquibase migrations in a separate migrator image, Pulsar in Avro and JSON, and three modules: `compliance-plans-viewer` projecting events into Postgres, `compliance-plan-outputs-manager` with explicit ports in both directions, and `http-event-bridge` forwarding HTTP events to Pulsar with email notification. Repository specifications of 596 and 289 lines run against real Postgres. One `ServiceTestSpecification` drives process-based and container-based runs — 17 container tests and two scans in the last recorded run, all passing — so an in-process pass with a container failure means packaging or environment by construction. That is the finest testing idea in either service, and the audit’s dry-run confirms 303 image-verification tasks including both Jib images and both scans, with no Helm task among them.

### High

1. **P04 — Handlers can repeat side effects or apply older state.** The shared processor retries handler and broker acknowledgement as one action, so an acknowledgement failure can repeat a completed handler. Element writes its database, then publishes or notifies through separate resources. The viewer projection updates rows with no monotonic event or version check at that boundary. A persistent failure also stalls the serial collector.
   1. *Cost:* Redelivery duplicates notifications, a crash desynchronises the database from outbound events, and an older event regresses a projection. Trace propagation improved correlation and left every one of these semantics in place.
   2. *Fix idea:* Deduplicate by stable event identity and apply version predicates to projection writes. Persist pending publication with the state change and dispatch through an outbox or equivalent durable protocol. Bound retries and handle terminal failure explicitly. Add black-box tests for replay, out-of-order delivery, acknowledgement failure after side effects, and a crash between persistence and publication.

2. **P14 — A concurrent applicability decision can be overwritten.** The asynchronous refresh selects previous decisions without locking, deletes every requirement for the plan, and reinserts from its snapshot. The HTTP path updates one requirement row. Either ordering lets an HTTP update commit between the refresh’s read and delete, and the refresh’s own atomicity cannot help because the two paths share no ordering boundary.
   1. *Cost:* A user receives a successful response and later loses the saved decision, decided by timing.
   2. *Fix idea:* Hold decisions in their own relation keyed by customer, plan and stable requirement identity, or give both paths one locking or version rule. Prove survival with a two-connection Postgres test, and decide what happens when a requirement disappears and returns.

3. **P15 — Fresh-database tests cannot establish upgrade continuity.** The changelog drops the viewer’s projection table and recreates it empty. The service fixture applies the schema directly and seeds no prior projection. The migrator image is scanned, yet the shared service test applies Liquibase from test code instead of starting the image the way Helm does. *Condition:* High for any install that has not yet applied migration “1.4”.
   1. *Cost:* An upgrade can go live with missing plans while every fresh-install check passes.
   2. *Fix idea:* Test an upgrade from a populated pre-1.4 schema with real message offsets and verify rows or replay after restart. For already-shipped changes, write the forward recovery from retained events. Add a deployment test that starts the migrator artifact and checks what the service sees.

4. **P18 — The event relay assumes a restricted publisher route.** The relay preserves the full payload and producer metadata, requires authenticated context, and checks no dedicated publisher role or matching tenant at its boundary. Bridge “INFO” logs carry whole request or event data. *Condition:* High where general authenticated callers can reach the relay.
   1. *Cost:* Downstream components can receive producer and tenant metadata the caller was never authorised to assert, and whole-payload logs widen what the deployment retains.
   2. *Fix idea:* Enforce a verified publisher route. Where general callers can reach it, authorise publisher identity and tenant scope before preserving upstream metadata. Log IDs, types and outcomes, and verify log output with a representative request.

### Medium

5. **P12 — Helm and the smoke test describe a different service.** The chart declares a migrator pull policy its template never uses, defaults to a mutable image tag, and automounts the service-account token. The workspace recipe verifies local images; Helm sits outside it. The smoke hook requests the service root while the starter registers module routes and `/api`.
   1. *Cost:* A healthy deployment can fail its own smoke test, and deployment policy can diverge from the rendered settings and the verified image.
   2. *Fix idea:* Render and lint the chart with supported dependencies. Point the hook at a registered route with an expected response. Wire the pull policy, deploy immutable references, and disable unused credentials.

6. **E-M2 — “Build” carries four gates under one name.** Compile and test, Jib image, container tests and Trivy scan all run as `just build`. The checks belong in the pipeline; the name prevents asking for a fast inner loop. The audit adds that the ordinary `build` still depends on Docker for infrastructure, and Element’s explicit image dry-run shows the full 303-task graph the recipe implies.
   1. *Cost:* A slow loop trains people to skip the command, and then to skip the checks inside it. E-M1 compounds this: at 0.31, the most production-shaped code has the thinnest relative coverage.
   2. *Fix idea:* Name the full gate `just verify` and keep `build` fast, documenting each recipe’s weight. Add module specifications for the compliance modules by lifting the repository specification pattern before adding features.

7. **P20 — CSV exports hold the whole report in memory.** Retrieval pages the database row by row, then materialises the full report as a collection, a string and a byte array.
   1. *Cost:* Paging bounds each query and nothing else. Peak memory grows with the export, concurrent reports multiply it, and the client waits for all of it before the first byte.
   2. *Fix idea:* Stream rows to the response or enforce a measured bound. Check memory and client cancellation against production-sized synthetic reports.

### Low

8. **E-M3 — No JVM tuning and no budget to copy.** Virtual threads, pooled R2DBC and cursor pagination are sound defaults. No `jvmFlags` reach the image, so heap behaviour is host-dependent, and no latency or pool-size target exists anywhere.
   1. *Cost:* Production behaviour varies by host, and a template with no numbers teaches that numbers are optional.
   2. *Fix idea:* Set `MaxRAMPercentage` through the Jib convention, expose pool sizing with defaults, and write one budget with one measurement beside it.

9. **E-L2 — Timeouts cannot separate a hang from a slow start.** The shared specification allows 30 seconds overall, so a cold broker on a loaded machine and a stuck test fail identically. Package names past 100 characters add a smaller, permanent tax on every stack trace.
   1. *Cost:* The first failure costs a re-run to interpret. The name tax is paid on every log line in exchange for navigation paid once per module.
   2. *Fix idea:* Split readiness waiting from the per-test timeout so the failure names the expired budget. Keep directory naming mechanical and shorten packages, which people read at speed.

---

## 7. Tools, schema catalogue, lattice, examples and quality-scorer

This combined report keeps the audit’s wider coverage in one place. The investigation read these projects only where the five focus projects depend on them; the findings below are the audit’s, restated in the same three-part shape.

### Tools and the license audit

1. **Snapshot.** A license-audit application and a package migrator, with policy, resolution, persistence and output in one 1,377-line CLI file at `tools/modules/license-audit/app`. Audit tests cover classification, cache and waivers; migration tests use filesystem fixtures. All 18 Tools tests passed in the audit, both standalone and under offline Gradle.
2. **S05 — Medium — The audit checks a defined subset of the graph.** Snapshots cover resolved JVM compile and runtime plus conventional test classpaths. Custom service-test and scanner configurations, plugin-only dependencies and container OS packages sit outside. The SBOM lists components with cached POM licenses and no dependency edges. Two cache layers key on build-file names and per-project inputs, and neither observes every change in effective artifacts, repository content or custom configuration.
   1. *Cost:* Dependencies outside the selection escape the audit, stale results can survive a resolution change, and the SBOM cannot say how components relate.
   2. *Fix idea:* Name the covered configuration families in the result. Expand deliberately where obligations differ, key caches on effective resolution plus tool and policy versions, and make force mode force snapshot regeneration. Test a custom-configuration-only dependency and changed cross-project inputs.
3. **S06 — Medium — Several input paths fail permissively.** “DENY” and “UNKNOWN” fail the CLI and waivers carry expiry, owner and reason, which is right. Yet the snapshot loader treats a missing or non-array `components` field as an empty audit and skips non-object entries, package overrides substitute declared licenses ahead of POM resolution under broad prefixes, the direct CLI defaults carry inactive entries and omit Quality Scorer, and workspace-root discovery looks for a directory literally named `workspace`.
   1. *Cost:* Invalid input can look like a valid empty audit, broad overrides can hide real licenses, and a renamed checkout breaks the entry point.
   2. *Fix idea:* Validate the snapshot schema and separate a verified empty graph from missing data. Scope overrides narrowly with a review date, pass the workspace root and manifest explicitly, and test a missing field, a valid empty snapshot, an expired waiver, override precedence and a renamed checkout.
4. **P07 — Medium — Package migration can stop halfway through a rename.** Content is rewritten before two filesystem moves, every candidate file is opened as text, moves run without preflighting destinations, and each directory query materialises a full walk before exclusions.
   1. *Cost:* A read or move failure leaves a project half-renamed, and eager traversal inflates memory and work in large trees.
   2. *Fix idea:* Build and validate the whole plan before changing a file. Prune exclusions during enumeration, check collisions and permissions, offer a dry-run summary, and define recovery. Test collision, invalid encoding, repeat application and an interrupted move.

### acme-schema-catalogue

5. **Snapshot.** Four resource libraries — common Avro, common JSON Schema and the two service families. The audit parsed all 119 Avro and 58 JSON files as JSON. No tracked catalogue test suite exists; consumers exercise selected contracts.
6. **P08 — Medium — Valid syntax can still be an incompatible contract.** The modules build and publish resources. Parsing proves syntax only: Avro names and references go unresolved, JSON Schema dialects go unvalidated, and nothing checks compatibility across versions.
   1. *Cost:* An incompatible schema publishes cleanly and fails where a consumer loads it — later, and further from the cause.
   2. *Fix idea:* Validate with the configured dialect and registry rules, resolve references, and check compatibility against the last published contract where compatibility is required. Add fixtures for a bad reference and an incompatible change, and keep consumer round-trips for what the catalogue cannot prove.

### lattice

7. **Snapshot.** Commands, events, receipts, positions and freshness in a core with an in-memory implementation, company domain and SDK modules, and usage tests against that SDK. One test deliberately pauses a projection to verify a freshness-sensitive query. Durable adapters remain design work. The README still describes the earlier stub-only shape and points at an obsolete recipe. On its own the investigation deferred lattice; the audit’s reproduced findings promote it, and they outrank several focus-project Mediums.
8. **P01 — High — Queued commands can be decided against old state.** The aggregate loop appends an accepted event to the partition tail and completes the receipt, but advances its own state only when it later reads the event back from the stream. A second queued command can be decided before the first effect lands. *Evidence:* Reproduced — two increments both reported “1”.
   1. *Cost:* Successful commands record results that violate their per-key order.
   2. *Fix idea:* Apply the aggregate’s own committed event before deciding its next command, under one ownership rule that prevents double application on replay. Add a public spec that queues both commands before the first decision finishes, and verify rejection, completion order and replay.
9. **P02 — High — History and isolation break at partition boundaries.** `history(key)` picks a partition and filters by position alone, so other keys in that partition can appear. Every registered aggregate consumes every domain event in its partition through unchecked casts. Existing tests cover position bounds for one account.
   1. *Cost:* History can leak another key’s records, and an unrelated event can reach a worker with the wrong type. Both appear only when a partition holds more than one key or type — exactly the production shape.
   2. *Fix idea:* Store the routing key and owner with the event and route by explicit type. Align the partition index API with the stream API and use a non-negative partition function, including the minimum-integer edge. Test two keys per partition, disjoint aggregates and history bounds.
10. **P03 — Medium — Receipts have no bounded lifecycle.** `pending` keys by command ID and inserts with replacement, so a repeat leaves the first receipt unresolved. `stop()` cancels workers without completing outstanding deferreds, and worker failure does the same under the supervisor. The in-memory log duplicates entries in a list and an unlimited `SharedFlow` replay, and snapshots take a monitor while writers take a coroutine mutex.
    1. *Cost:* Callers can wait forever after a duplicate ID, a failure or a shutdown, while replay grows without bound and readers hold a weaker guarantee than writers.
    2. *Fix idea:* Define duplicate semantics and a stopped-or-failed outcome for outstanding receipts. Use one synchronisation contract for reads and appends, pick one replay source, and state retention limits. Cover duplicates, failed and cancelled workers, shutdown while awaiting, and concurrent appends with history.

### Examples and quality-scorer

11. **Snapshot.** Two test-only example modules prove Pulsar messaging with Avro, protected fields and a real Testcontainers broker. Quality Scorer separates types, model, lexical analysis, rules and CLI across five modules; all 33 tests passed, and a clean fixture returned reward “1.0”.
12. **P11 — Medium — The scorer’s build never exercises its deliverable.** A `build` dry-run selects `:app:jar`, `:app:test` and `:app:build` but not `:app:fatJar`, which passes when requested explicitly. Adjacent-token argument parsing silently ignores unknown or trailing flags; a run with a valueless trailing option returned “0” with reward JSON. Signed coverage counters add in an `Int`, and a negative count reached validation as an uncaught exception returning “1”. The analyzer reads whole files and recounts each declaration’s prefix.
    1. *Cost:* A green build proves nothing about the runnable JAR. Bad input can masquerade as success, crash without handling, or yield a plausible wrong score — and users act on scores.
    2. *Fix idea:* Add an artifact verification task that runs the packaged JAR without build-time dependencies. Parse options explicitly and reject incomplete, unknown or repeated flags with a usage result. Validate non-negative counters and total in a wider type, precompute line offsets if profiling confirms the prefix cost, and test exit codes and coverage boundaries at the public entry point.
13. **P19 — Low — Examples omit the checks that make them safe to copy.** The round-trip example compares received messages without asserting the complete ordered sequence. A framework exercise guards appends and leaves concurrent stream and partition creation unguarded.
    1. *Cost:* The round-trip can pass after receiving fewer messages than sent, and the exercise can teach concurrency assumptions its code does not hold.
    2. *Fix idea:* Assert the full ordered sequence. Document single-client use, or synchronise and test concurrent creation if concurrency is the lesson.

---

## 8. Cross-project findings

### Snapshot

1. The platform is coherent: JVM 25 on Adoptium, Kotlin “2.5.0”, catalogs everywhere, reproducible archives, internal groups routed to Maven Local only, three-layer vulnerability management, and a license policy that allows permissive licenses, reviews copyleft, denies “GPL”, “AGPL”, “SSPL” and “Commons Clause” without local override. Gateway defaults use “RS256”, “RS384”, “RS512” and “RSA-OAEP-256”, EdDSA opt-in, RSA keys of at least 3,072 bits, ML-DSA registered, and the `Authorization` header stripped after verification. No credentials sit in source and the Postgres password is a `Password` type.
2. Observability is mostly built in: a Swissknife logging subsystem with a schema-checked JSON format, `InvocationContext` carried through HTTP headers and Pulsar properties into logs — 710 references in Pillar, 333 in the element service — Prometheus metrics exposed and tested by construction, and readiness served separately from the real adapters. The audit adds a caution both reviews share: test counts and file counts measure inventory, not whether failure and retry conditions reach an assertion at the right boundary.

### High

1. **X-H1 — Tracing is mandatory in configuration and absent in code.** Both services require `opentelemetry.endpoint.url`. Both comment out the `openTelemetry` property in `Service` and the Grafana LGTM container in their specifications. Nothing emits a trace, and omitting the key fails startup.
   1. *Cost:* A startup failure guards a disabled feature, and no trace follows a payment from HTTP through Pulsar to the processor — the one path a trace would illuminate.
   2. *Fix idea:* Decide once. Enable tracing behind a toggle that defaults to off and drop the required key, or delete the commented code and the key until tracing is scheduled.

### Medium

2. **X-M1 — Service verification starts its own brokers every time.** Roughly seven Pulsar starts per workspace build at about 5 seconds each, plus Postgres for Element, all discarded. The daemon question belongs here too: daemon off and Kotlin in-process cost about 55 seconds on a no-change run, justified by daemon accumulation and by a sandboxed daemon later reused by a build that cannot reach Docker. The audit treats the October timings as leads rather than current fact, and notes the November OpenAPI slowdown turned out to be spec dereferencing — so there is no present measurement supporting serialising Trivy against container tests.
   1. *Cost:* Around 35 seconds of waiting per workspace build, longer feedback on the most valuable tests, and a permanent speed tax whose justification is a property of one machine.
   2. *Fix idea:* Implement the shared-container build service already designed in [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md) — one container per repo build, closed with the build, unique topics and isolated schemas as the price — and add a dated revisit line for the daemon decision. Until then, permit Testcontainers reuse locally and never in the verifying build. Re-baseline wall time, CPU, peak memory and isolation before carrying any old estimate forward.

3. **X-M2 / S09 — Maven Local is the trust boundary and the variance source.** Consumers resolve internal artifacts from `~/.m2/repository` with no signature checks, publication hashes that consumers never verify, unfiltered settings-level access ahead of upstreams, and no lockfiles. Producers publish unsigned.
   1. *Cost:* Any writer to that directory can substitute a library every service builds against, and two machines with identical catalogs can resolve differently. Acceptable on one workstation, unsafe on a shared builder, and invisible in the README today.
   2. *Fix idea:* State the boundary in [/Users/msollecito/coding/workspace/README.md](/Users/msollecito/coding/workspace/README.md), verify publication hashes in the version updater, route internal groups exclusively to the intended repository, and decide on checksums or graph locks. Verify origin and hashes in an isolated build. Revisit signing before a second machine exists.

4. **X-M3 — Orchestration and conventions lack a black-box test layer.** The audit is explicit that the missing layer is a small orchestration suite over temporary checkouts with deterministic stand-ins, keeping network and Docker in a smaller integration lane, plus Gradle functional tests under consumer wrappers. Today `workspace.sh` validates order only at runtime, one stale-acceptance fixture exists, and the Perl program that rewrites every consumer’s internal versions has no fixture test at all.
   1. *Cost:* The most widely executed code in the workspace carries the least regression protection, and W10, W11 and S05 each show a place where the gap already produced a wrong report.
   2. *Fix idea:* Build that suite incrementally — start with the version updater against a fixture catalog and fake store, including the inconsistent-versions failure. It is pure text transformation and the easiest valuable test in the system.

5. **X-M4 — Workspace parallelism must wait for a real graph.** The fixed repo order aids reproducibility. Producers spend time evaluating publication even when unchanged, wrapper updates invoke Gradle on an exact match, services start a second Gradle invocation, and updates add registry queries and audit work. Any parallel batches need an actual dependency graph and isolated or serialised shared writes to Maven Local, properties files and summaries.
   1. *Cost:* Chasing concurrency now would race the shared state catalogued in W09 and W11, trading a known wait for an intermittent wrong result.
   2. *Fix idea:* Record repo, stage, configuration time, execution time, task outcomes and cache activity first. Optimise the warm path from those measurements, in the order the evidence ranks them.

### Low

6. **X-L1 — Accepted CVEs expire in prose.** Each `.trivyignore` line carries a dated comment. The reaper handles “no image reports it”; “the fix should exist by now” depends on a person reading.
   1. *Cost:* An acceptance can become permanent unnoticed. S01 sharpens this: removing an entry without current reports for every image is the same failure at workflow scale.
   2. *Fix idea:* A machine-checked expiry in the ignore format, warned on by `securityScan`.

7. **X-L2 — Documentation drifts where nothing regenerates it.** The `IMPROVEMENTS.md` scorecards cite Kotlin “2.4.20” and 24 `gradle-plugins` files against “2.5.0” and 27 in the code. Lattice’s README describes a superseded design. The audit generalises it: older reports and nested READMEs drift whenever commands and projects grow, unless the authoritative doc changes beside the behaviour.
   1. *Cost:* Confident wrong numbers in the documents a reader trusts first, and guidance toward obsolete recipes.
   2. *Fix idea:* Regenerate counts during `update-workspace`, delete scorecards that will not actually regenerate, and update the owning README in the same change as any behavioural fix. Let `CONTEXT.md` carry state that is maintained by hand.

8. **X-L3 — No architecture decision records exist.** Daemon off, configuration cache on warn, Maven Local as the internal repository, context receivers and the specification testing pattern are all real decisions with real reasons. They live in dated comments, [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md) and [/Users/msollecito/coding/workspace/CONTEXT.md](/Users/msollecito/coding/workspace/CONTEXT.md), where they cannot be enumerated or superseded as a set. Boundaries that the compiler and build can enforce — typed settings, Gradle providers, `api` against `implementation`, explicit API — remain stronger controls than naming alone, and the codebase already favours them.
   1. *Cost:* Decisions outlive their conditions invisibly and get re-argued from scratch. X-M1’s undated daemon trade is the standing example.
   2. *Fix idea:* Write the five or six load-bearing decisions as short records with a date and a revisit trigger. Cheapest first: the context-receiver bet and the Maven Local boundary, because other people will build on both.

---

## If you fix ten things

1. Make bare `just` read-only everywhere — W01. A discovery command must never commit, push or delete work.
2. Preflight every checkout before mutating anything — W02 and W03 together. No missing Justfile passes, and no audit runs before its runner can be built from an empty store.
3. Persist image and publication state only after verification — W04, W06 and W07. A pin, a version and a skip must each mean “checked”, and a partial publish must be detectable before consumers move.
4. Test the shared verification seams once, properly — G-H1 with S01, S02 and S08. Scanner shape, image identity and convention wiring are proved in fixtures or they are proved nowhere.
5. Compute floors and image identity as single explicit values — W13 and P09. Order-dependent resolution and path-dependent fingerprints are quiet corruptors.
6. Give Element durable delivery semantics — P04, P13 and P14 as one design. Deduplication, version predicates, an outbox and a bounded incompatible-version policy belong together, and readiness or alerting must reflect processor progress rather than connectivity.
7. Close the gateway trust gap before external exposure — P05 with P-M1 and P-M2. Provenance checked at ingress, tenant derived, customer truth injected. P18 applies the same discipline to the relay.
8. Prove upgrades and contracts at the producer — P15 and P08. A populated pre-1.4 database and a catalogue compatibility gate each cost one fixture and retire a class of deploy-time surprise.
9. Fix lattice ordering while it is still small — P01 and P02. Apply own events before deciding, and route history and aggregates by key and type.
10. Decide OpenTelemetry and record the platform bets — X-H1 with X-L3. Tracing on behind a toggle or removed outright, and short decision records for Maven Local, context receivers and the daemon, each with a revisit date.

## What is already sound

1. Dependency direction is acyclic at every step: lattice and the services over Pillar, Pillar over Swissknife, Swissknife over nothing internal, conventions under everything.
2. The specification pattern plus real Postgres, Pulsar and Keycloak in tests, with no mock frameworks in any catalog. Existing suites the audit ran were green: 18 Tools tests, 33 Quality Scorer tests, 10 convention tests standalone, and the last recorded service runs at 12 and 17 container tests with two scans and no failures.
3. Publish-if-changed hashes metadata as well as jars. Archives reproduce, Jib runs as `nobody` on digest-pinned bases with epoch timestamps, and the `.trivyignore` reaper only removes a CVE every scan agrees is gone.
4. No `GlobalScope`, `printStackTrace` or `System.out` in main code. No credentials in source. The `Authorization` header is stripped after the gateway, and entitlement checks sit at the application boundary.
5. Refused ideas are written down with numbers. [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md) keeps the reverted image-skip optimisation and its 3.5-second measurement, which is what stops the next person retrying it blind.

## Verification record and limits

1. From the investigation: the root Justfile and all of `scripts/`, the settings, root build, `gradle.properties` and catalog of each focus project, the convention sources, both services’ `Service`, `Starter` and specifications, the pillar gateway filter, and the workspace’s context and improvement notes were read in full. Counts were computed excluding `build/` and `.gradle/`. Nothing was built or run against Docker for that pass.
2. From the audit: all six named-flow combinations were dry-run, with unknown flags, duplicates and reversed order failing as documented. Bare `just --dry-run` ran for all 11 Justfiles. All 12 root scripts and 11 wrapper updaters were parsed; wrapper hashes compared; the stale-acceptance fixture passed. Disposable fixtures reproduced parent-Justfile inheritance, the missing subproject test count, suppressed summary failure, candidate and fallback persistence, partial version advancement, changed-install-bytes blindness, overlapping floor resolution in both orders, offline audit bootstrap at three seeding levels, the Pulsar builder type failures, two lattice increments reporting “1”, and the scorer’s JAR and input failures. Gradle dry-runs selected 200 Modulith and 303 Element image-verification tasks. One hundred and seventy-seven catalogue schemas parsed as JSON. Observed revisions run from workspace `ed09abcf1510` through element-service-example `0c27938f26ed`, with pre-existing service worktree edits included and named in the audit.
3. Neither review ran the full workspace Gradle suites, cold-store maintenance end-to-end, Helm rendering, live security or license gates against real registries, or Linux execution. Fresh performance numbers do not exist; historical figures are leads. Automation outside these checkouts, and any tracked CI — none was found — sits outside the evidence available to both.
4. Where the sources diverged, reproduced behaviour governed. The investigation’s severity for the gateway and relay findings assumed correct deployment topology; the audit conditions them explicitly, and this combined file follows the audit. The investigation’s “no show-stopper” verdict stands for local single-developer use, and the audit’s High findings mark precisely the boundaries where that stops being true.
5. Source files for both reviews are [/Users/msollecito/coding/workspace/analysis/WORKSPACE_INVESTIGATION.md](/Users/msollecito/coding/workspace/analysis/WORKSPACE_INVESTIGATION.md) and [/Users/msollecito/coding/workspace/analysis/WORKSPACE_BUILD_UPDATE_AUDIT.md](/Users/msollecito/coding/workspace/analysis/WORKSPACE_BUILD_UPDATE_AUDIT.md). No source code was modified by either. This combined file is at [/Users/msollecito/coding/workspace/analysis/WORKSPACE_COMBINED_crisp-pulsar_2026-12-11.md](/Users/msollecito/coding/workspace/analysis/WORKSPACE_COMBINED_crisp-pulsar_2026-12-11.md).


