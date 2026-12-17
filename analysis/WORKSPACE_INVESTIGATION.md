# Workspace investigation — findings by project and severity

> **Scope.** Investigation only — no code was changed. The report covers the workspace orchestration in [/Users/msollecito/coding/workspace/justfile](/Users/msollecito/coding/workspace/justfile) and [/Users/msollecito/coding/workspace/scripts/workspace.sh](/Users/msollecito/coding/workspace/scripts/workspace.sh), with depth on [/Users/msollecito/coding/workspace/gradle-plugins](/Users/msollecito/coding/workspace/gradle-plugins), [/Users/msollecito/coding/workspace/swissknife](/Users/msollecito/coding/workspace/swissknife), [/Users/msollecito/coding/workspace/pillar](/Users/msollecito/coding/workspace/pillar), [/Users/msollecito/coding/workspace/modulith-example](/Users/msollecito/coding/workspace/modulith-example) and the element service at [/Users/msollecito/coding/workspace/element-service-example](/Users/msollecito/coding/workspace/element-service-example). Supporting context is [/Users/msollecito/coding/workspace/CONTEXT.md](/Users/msollecito/coding/workspace/CONTEXT.md), [/Users/msollecito/coding/workspace/README.md](/Users/msollecito/coding/workspace/README.md), [/Users/msollecito/coding/workspace/ENGINEERING_PRINCIPLES.md](/Users/msollecito/coding/workspace/ENGINEERING_PRINCIPLES.md) and [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md). Code as read on 11 December 2026 wins over older notes.

## How this report is organised

1. Findings come first by project, then by severity inside each project — High, then Medium, then Low. You can read one project end to end, or scan every High in order.
2. Every finding uses the same three lines. The first line says what the issue is. “Cost” says what you pay if you leave it. “Fix idea” says the smallest credible direction, not a full design.
3. Each project opens with a short snapshot — what the project is, how it is built, and where it is strong — so the findings have context without repeating architecture in every item.
4. Severity means one thing throughout. High is data loss, false verification, or a broken contract on a normal path. Medium is a conditional correctness or operational risk. Low is a local wart with a small blast radius.
5. File links are absolute paths so they open directly. Counts exclude `build/` and `.gradle/`.

## At a glance

| Project | High | Medium | Low | One-line health |
|---|---|---|---|---|
| Workspace orchestration | 2 | 3 | 2 | Clear flows, unsafe defaults |
| gradle-plugins | 1 | 3 | 2 | Small, central, barely tested |
| swissknife | 0 | 2 | 3 | Broad and disciplined, thin docs |
| pillar | 0 | 4 | 3 | Best test ratio, identity gaps |
| modulith-example | 0 | 2 | 3 | Clean template, copied wiring |
| element-service-example | 0 | 3 | 2 | Full-featured, heaviest build |
| Cross-project | 1 | 4 | 3 | Strong patterns, tracing missing |

1. The workspace is in good shape. Nothing here blocks daily work, and the architecture is more disciplined than most codebases this size.
2. Risk concentrates in two places. The orchestration layer mutates state as a side effect of “build”, and `gradle-plugins` decides every build’s correctness with almost no tests of its own.
3. The services are the strongest part of the system. They compose real modules through ports and adapters and test against real Pulsar and Postgres. Their cost is weight — a service “build” is now a compile, an image build, container tests and a vulnerability scan.
4. Observability is designed in. Structured logging, correlation and Prometheus metrics are first-class. Tracing is the exception: the code exists, the configuration demands it, and the wiring is commented out.

---

## 1. Workspace orchestration — Justfile and `workspace.sh`

### Snapshot

1. The root [/Users/msollecito/coding/workspace/justfile](/Users/msollecito/coding/workspace/justfile) declares the execution order. Publishable repos come first — “gradle-plugins acme-schema-catalogue swissknife pillar lattice” — then the non-publishable ones. Each project stays its own Git repo, ignored by the root through [/Users/msollecito/coding/workspace/.gitignore](/Users/msollecito/coding/workspace/.gitignore). The root repo is a conductor, not a monorepo, and that separation is right.
2. One entry point composes every flow: `just execute <step>...` in [/Users/msollecito/coding/workspace/scripts/workspace.sh](/Users/msollecito/coding/workspace/scripts/workspace.sh) at 1,037 lines. `build-workspace` is “build publish”, `pull-workspace` adds pull and cleanup, and `update-workspace` adds update and a license audit. `--no-cache` swaps `build` for `rebuild`. Step order is validated by rank — pull 10, update 20, build 30, publish 40, audit 45, cleanup 50 — and duplicates and `build` plus `rebuild` together are rejected. That small state machine prevents a real class of operator error.
3. The inner loop earns its keep. [/Users/msollecito/coding/workspace/scripts/publish-if-changed.sh](/Users/msollecito/coding/workspace/scripts/publish-if-changed.sh) hashes jars, POMs and Gradle module metadata against `publication-state.properties` and skips Maven Local when nothing changed. Hashing the metadata as well as the jars is the detail that makes it correct, because a dependency-only upgrade leaves bytecode untouched and must still republish.
4. The maintenance loop is thoughtful where it counts. Base images resolve to a digest-pinned Temurin reference, prerequisites fail closed when `curl`, `jq`, Docker or `buildx` is missing, stale `.trivyignore` entries are reaped only when no image still reports them, and every run ends with a boxed summary of updates, build times and test counts.

### High

1. **W-H1 — “Pull” and “push” create commits the operator never asked for.** Running `just pull-workspace` or `just push` stages everything with `git add -A`, commits a dirty tree as “WIP”, rebases and pushes. A command that reads as “get the latest” therefore writes history in every repo it touches, and a rebase conflict halfway leaves earlier repos pulled and later repos untouched with no recorded position.
   1. *Cost:* You can publish half-finished work by accident, and recovery from a mid-sequence conflict is manual because the workspace keeps no resume state by design.
   2. *Fix idea:* Make `pull` refuse on a dirty tree by default, and put the WIP commit behind an explicit named step the operator opts into. Record the current repo and step to a small state file so an interrupted run can say exactly where it stopped.

2. **W-H2 — A missing Justfile can report success for work that never ran.** The root Justfile defines empty `build`, `rebuild`, `update-all`, `update-internal-dependencies` and `cleanup` recipes whose body is `@:`. They exist so `just execute` can call the same name everywhere. If a repo is cloned incompletely or its Justfile is renamed, the workspace call still succeeds and the summary still claims success.
   1. *Cost:* False verification on a normal path. The worst failure in a build system is a green run that did nothing.
   2. *Fix idea:* Before the pipeline starts, have `workspace.sh` assert that each repo’s Justfile exists and that `just --summary` lists the recipes the requested steps need. Fail once, up front, with the repo name.

### Medium

3. **W-M1 — An unverified base-image pin can survive a failed pipeline.** `prepare_base_image_policy` rewrites `dockerBaseImageParam` in `gradle.properties` before the build. The fallback restores the previous major only when the build step itself fails and a fallback tag resolves. If the build passes but publish or a later repo’s container test fails, the new pin stays, so the next `build-workspace` builds on an image that was never fully verified.
   1. *Cost:* A bad Temurin upgrade can become the new baseline silently, and the symptom appears in a later, unrelated build.
   2. *Fix idea:* Stage the candidate pin in the workspace event file and write it to `gradle.properties` only after that repo’s full requested pipeline succeeds. Restore from the backup in the `EXIT` trap whenever the pipeline does not complete, and delete the backup only on success.

4. **W-M2 — Publishing to Maven Local is not atomic across a producer.** [/Users/msollecito/coding/workspace/scripts/publish-if-changed.sh](/Users/msollecito/coding/workspace/scripts/publish-if-changed.sh) publishes module by module. If it fails halfway, `mavenLocal()` holds a mix of old and new modules, and [/Users/msollecito/coding/workspace/scripts/update-internal-catalog-versions.sh](/Users/msollecito/coding/workspace/scripts/update-internal-catalog-versions.sh) — a 214-line Perl program that resolves each internal version from `publication-state.properties` or `maven-metadata-local.xml` — then fails every consumer with “Inconsistent published versions”, pointing at the consumer for a producer’s problem.
   1. *Cost:* One interrupted publish wedges every downstream build until someone republishes the producer cleanly, and the error message sends them to the wrong repo.
   2. *Fix idea:* Publish into a staging directory and swap it into `mavenLocal()` per producer, or write a “publish complete” marker that the version updater checks before trusting a version. Either makes the half-published state unrepresentable.

5. **W-M3 — The license audit can pass on stale inputs.** The audit merges per-project `licenseDependencySnapshot` tasks through `scripts/cyclonedx-init.gradle`. [/Users/msollecito/coding/workspace/CONTEXT.md](/Users/msollecito/coding/workspace/CONTEXT.md) records that the aggregate once stayed up-to-date after a subproject dependency change and silently skipped the new dependency, because a task read another task’s output without declaring it as an input. The fix today is a remembered invariant.
   1. *Cost:* A new dependency can enter the workspace without a license check, which is exactly the failure the audit exists to prevent.
   2. *Fix idea:* Add a verification step that fails when the aggregate’s declared inputs do not cover every subproject’s build files. Check the invariant in the build instead of relying on memory.

### Low

6. **W-L1 — `workspace.sh` carries five jobs in one 1,037-line file.** Step validation, base-image policy, stale-vulnerability reaping, test-summary parsing and pipeline execution all live together. It reads well line by line, but any change needs the whole file in your head to be safe.
   1. *Cost:* Slower, riskier edits to the one script every flow depends on.
   2. *Fix idea:* Extract the base-image policy and the summary rendering into sibling scripts with the same shape as the existing `run-*.sh` helpers. Keep `workspace.sh` as the sequencer.

7. **W-L2 — Test counts in the build summary come from two sources that can disagree.** `build_test_counts` parses the live Gradle log while `recorded_test_counts` parses JUnit XML on disk, and `record_module_build_summary` reconciles them arithmetically. On a fully up-to-date module the log holds no test output, so the summary can describe tests as up-to-date that were never recorded.
   1. *Cost:* An advisory number that occasionally misleads. Low harm, but it undermines trust in the summary that W-H2 already puts under pressure.
   2. *Fix idea:* Take counts from the JUnit XML alone and derive “run now” from the task outcome. One source, one meaning.

---

## 2. gradle-plugins — the convention layer

### Snapshot

1. Two published components in [/Users/msollecito/coding/workspace/gradle-plugins/settings.gradle.kts](/Users/msollecito/coding/workspace/gradle-plugins/settings.gradle.kts): `components/base` with 21 main files and about 1,820 lines, and `components/kotlin-jvm` with a single 30-line file. A one-file `buildSrc` registers the `writePublicationState` task that the publish gate depends on. Consumers use stable plugin IDs at `sollecitom-gradle-plugins = “1.0.58”` and never import implementation classes, which is the correct Gradle idiom.
2. The composite most modules apply is `KotlinLibraryConventions` at [/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/KotlinLibraryConventions.kt](/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/KotlinLibraryConventions.kt). It wires the Kotlin and Java plugins, test conventions, repository routing and a curated list of minimum-version floors for known-vulnerable dependencies. That floor list is the best-commented code in the workspace — each entry names the CVE family, explains why the pin is by artifact name rather than by group, and says what a wider pin would break.
3. Style is modern and consistent. Convention classes are `abstract class … : Plugin<Project>` with abstract `Property` members, tasks use `configureEach` and `providers.provider`, and `@DisableCachingByDefault` appears with a stated reason where caching would be wrong. There are no `!!` operators, no `lateinit` and no `GlobalScope` in main code. [/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGate.kt](/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGate.kt) at 248 lines is the largest and most consequential file: pure, deterministic logic that decides whether a producer republishes and at what version, and the one place with thorough tests to match.

### High

1. **G-H1 — The conventions that configure 300 modules have almost no tests.** Two test classes cover `PublicationHashGate` and `MinimumDependencyVersion` — 104 test lines against 1,820 main lines, a ratio of 0.06. `JibDockerBuildConvention`, `SecurityScanConvention`, `ContainerBasedServiceTestConvention`, `TestTaskConventions` and `RepositoryConfiguration` have none. A convention can compile, publish, and silently misconfigure every consumer at once.
   1. *Cost:* The highest blast radius in the workspace paired with the slowest feedback. Today you learn a convention is wrong by running the full workspace build, which conflates “the plugin is wrong” with “a consumer is wrong”.
   2. *Fix idea:* Add Gradle TestKit tests that apply each convention to a small fixture project and assert the tasks, source sets and extensions it creates. `PublicationHashGate` already proves the team can write this kind of test well — extend the pattern sideways.

### Medium

2. **G-M1 — Forced dependency upgrades are silent.** `MinimumDependencyVersionConventions` calls `useVersion(...)` whenever a request falls below a floor, including the curated floors seeded by `KotlinLibraryConventions`. If a consumer adds its own floors and two overlap, the last rule wins and the build says nothing about it.
   1. *Cost:* “Why is Netty at this version?” is answerable only by reading a comment in the convention source. That slows every future vulnerability response.
   2. *Fix idea:* Log each forced upgrade at `lifecycle` level with the requested and forced versions. A security pin should be discoverable from the build it affects.

3. **G-M2 — The configuration cache warns instead of failing.** Every repo sets `org.gradle.configuration-cache.problems=warn`. Jib legitimately opts out through `notCompatibleWithConfigurationCache` and the services already isolate it in a `--no-configuration-cache` invocation, so the remaining warnings are probably benign. Probably is the problem: a new task that captures `Project` at execution time will be cached and reused without complaint.
   1. *Cost:* Stale configuration reused silently, surfacing as a build that ignores a change you just made.
   2. *Fix idea:* Move `gradle-plugins` to `problems=fail` first, where the surface is smallest, fix what surfaces, then do the library repos. Leave the services on `warn` only for the isolated Jib invocation.

4. **G-M3 — A published repository object points at the wrong host, and it is dead code.** In [/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/RepositoryConfiguration.kt](/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/RepositoryConfiguration.kt), `GithubPackages` builds `https://maven.pkg.github.com/acme/*` beside the comment “TODO fix to be GitLab, etc.”. Both call sites are commented out with “no GitHub build today”, so the object ships in the artifact and does nothing — until someone uncomments it and resolves against another organisation’s host.
   1. *Cost:* A latent wrong-host resolution waiting for the first person who needs it, plus dead code in a published API.
   2. *Fix idea:* Delete the object until it is needed. When it returns, make the URL a required extension property so no host is baked into a convention.

### Low

5. **G-L1 — One file earns its own published artifact.** `components/kotlin-jvm` publishes separately for `KotlinTaskConventions` alone — 30 lines that set `JvmTarget.JVM_25`, `progressiveMode` and `-Xjsr305=strict`. The split adds a version, a state entry and a consumer coordinate for no isolation benefit.
   1. *Cost:* Small, permanent coordination overhead on every release.
   2. *Fix idea:* Fold it into `components/base` at the next major version, or write one sentence saying why it stands alone.

6. **G-L2 — The update-summary logic is implemented twice.** The root [/Users/msollecito/coding/workspace/gradle-plugins/build.gradle.kts](/Users/msollecito/coding/workspace/gradle-plugins/build.gradle.kts) and the `base` component each register an `UpdateSummaryTask` that diffs the working tree against `HEAD` and summarises key-value file changes.
   1. *Cost:* Two implementations that will drift, in the project whose whole job is removing duplication for everyone else.
   2. *Fix idea:* Keep one implementation and have the other call it.

---

## 3. swissknife — general-purpose libraries

### Snapshot

1. A collection of modular, general-purpose Kotlin libraries at [/Users/msollecito/coding/workspace/swissknife](/Users/msollecito/coding/workspace/swissknife), publishing as `sollecitom.swissknife` at “1.0.81”. The governing rule from [/Users/msollecito/coding/workspace/swissknife/CONTEXT.md](/Users/msollecito/coding/workspace/swissknife/CONTEXT.md) is that nothing company-specific belongs here, and the catalog honours it — zero references to `sollecitom-pillar`. At 26,266 lines across 775 files and 102 subprojects registered in [/Users/msollecito/coding/workspace/swissknife/settings.gradle.kts](/Users/msollecito/coding/workspace/swissknife/settings.gradle.kts), it is the largest project in the workspace.
2. The shape is a vocabulary plus adapters. `core/domain` and `ddd/domain` define the types the whole workspace speaks — `Id`, `Name`, `Event`, `Command`, `Query`, hexagonal `DrivenAdapter` and `DrivingAdapter` markers. `correlation/core/domain` defines `InvocationContext`, carrying access, trace, toggles, locale and target tenant and customer. It is the real request context of the system, not an optional extra. Messaging, serialization, JSON, Avro, OpenAPI, SQL, JWT, cryptography, logging and OpenTelemetry each follow the same layering: `domain` for ports, `utils` or `adapter` for an implementation, `test/utils` and `test/specification` for reusable contracts.
3. The compliance engine is the standout abstraction. One `ComplianceRule`, `ComplianceRuleSet` and `ComplianceChecker` mechanism checks JSON schemas, Avro schemas and OpenAPI specifications, varying only the rules. Test discipline is equally consistent: `@TestInstance(PER_CLASS)`, backtick-quoted test names, `assertk`, the specification pattern throughout, and a healthy 0.68 test-to-main line ratio with 259 `api(` dependencies against 97 `implementation(` — domain types are exposed deliberately, wrapped libraries are not.

### Medium

1. **S-M1 — The riskiest modules have the thinnest tests.** The 0.68 ratio is an average, and it hides the distribution. Pure domain modules are well covered while the Pulsar messaging adapters and Postgres SQL adapters — the modules that talk to real infrastructure, whose failures you cannot reproduce at a desk — have the least.
   1. *Cost:* Coverage is inverted against diagnostic difficulty. The failures you most need a test to catch are the ones least likely to be caught.
   2. *Fix idea:* Use the specification pattern where it already pays. A new adapter should inherit a contract suite from a fixture alone. Set a floor — every `adapter` and `container` module carries at least its specification tests — and enforce it in the build.

2. **S-M2 — A consumer cannot discover what exists.** The README at [/Users/msollecito/coding/workspace/swissknife/README.md](/Users/msollecito/coding/workspace/swissknife/README.md) is three lines. The real guidance lives in `CONTEXT.md`, written as a briefing for an agent or a returning author rather than as a reference for someone choosing a module. With 102 modules, the settings file is the only catalogue.
   1. *Cost:* People reimplement what already exists, or read source to answer “is there a module for this”. The breadth that makes the library valuable also makes it invisible.
   2. *Fix idea:* Generate a module index from `settings.gradle.kts` with one line of purpose per module, check it in, and regenerate it during `update-workspace`. One line each is enough to make the catalogue searchable.

### Low

3. **S-L1 — A validation `TODO` describes behaviour that can pass invalid input.** The OpenAPI request-validation code notes that a path removes `const` from a schema. In a library other projects build validation on, unpinned behaviour there can make an invalid request look valid.
   1. *Cost:* A quiet correctness risk in a security-adjacent library, currently tracked only as a comment.
   2. *Fix idea:* Pin the current behaviour with a test today, even before fixing it, and promote the `TODO` to a tracked issue. A test that documents wrong behaviour is the first step to changing it safely.

4. **S-L2 — Breadth turns small changes into workspace events.** `pillar` and both services consume dozens of modules by explicit version. A breaking change in `core/domain` means a publish, a catalog update in three consumers and a rebuild of each. The publish-if-changed gate softens this when nothing else changed, but the coordination cost grows with every new module.
   1. *Cost:* A steady tax on low-level changes, paid in build time and attention.
   2. *Fix idea:* Publish a BOM so consumers align every `swissknife` module with one version declaration instead of one per module. The catalog shrinks and a release becomes a one-line consumer change.

5. **S-L3 — OpenAPI is seven modules for one format.** Parser, builder, provider, checking and validation are each coherent alone, but a change to how a specification is represented can touch three of them.
   1. *Cost:* Navigation and change cost concentrated in the most complex concern.
   2. *Fix idea:* No restructure is urgent. First record where the representation type lives and which modules may change it. Consolidate only if that record shows the same files changing together repeatedly.

---

## 4. pillar — company-specific libraries

### Snapshot

1. The Acme-specific counterpart to `swissknife` at [/Users/msollecito/coding/workspace/pillar](/Users/msollecito/coding/workspace/pillar), publishing as `sollecitom.pillar` at “1.0.57” across 39 subprojects in [/Users/msollecito/coding/workspace/pillar/settings.gradle.kts](/Users/msollecito/coding/workspace/pillar/settings.gradle.kts). The mirror rule holds in the catalog: 52 references to `sollecitom-swissknife`, none back. It also consumes `acme-schema-catalogue` for shared schemas. At 12,042 lines with a 0.80 test-to-main ratio, it has the strongest test surface in the workspace and almost no `!!` operators or broad catches in main code.
2. Identity is the centre. `jwt/domain` defines `AcmeJwtScheme` over Keycloak tokens, and `web/api/gateway` builds an `InvocationContext` from a bearer token in `GatewayInvocationContextFilter`, caching verified tokens in a Guava cache of 500 entries at 30 minutes. `GatewayHttpFilter` verifies at the edge while `StandardHttpFilter` trusts a gateway header behind it, and routing helpers run handlers inside the context through Kotlin context receivers. `CompanyConventions` bundles the monitoring, logging, messaging, locale and HTTP conventions into one composite that the `Example` object implements, so functions such as `prometheusMeterRegistry()` can require the right convention at compile time.
3. Serialization is deliberately doubled. A JSON stack and an Avro stack each cover core types, DDD events, correlation, pagination and web errors, each with sibling rules enforcing company naming — lowercase-kebab for JSON, lowercase-underscore for Avro. Shared specification bases combine round-trip and compliance testing, which keeps the two stacks honest against each other. Messaging pairs each topic with its serde as one `TopicAndSerde` value, removing a whole category of wrong-schema mistakes.

### Medium

1. **P-M1 — The tenant is hardcoded on the identity path.** `GatewayInvocationContextFilter.actor()` sets every `UserAccount` tenant to `Example.tenant`, and that type carries “TODO remove”. Any service that serves more than one tenant attributes every request to the same one, silently.
   1. *Cost:* Tenancy is a security and data-isolation boundary. A wrong tenant is not a cosmetic bug — it can expose one customer’s data under another’s name.
   2. *Fix idea:* Derive the tenant from the token or from configuration and make it a required input to the filter. Promote this from a `TODO` to a tracked defect.

2. **P-M2 — Customer test status is invented.** `customerWithId()` returns `Customer(id = id, isTest = false)` for everyone, with a `TODO` to look the value up. Any code that treats test customers differently — relaxed validation, suppressed billing, verbose logging — will treat real test traffic as production traffic.
   1. *Cost:* Test traffic contaminates production behaviour invisibly, and the first person to rely on `isTest` inherits a lie.
   2. *Fix idea:* Make the lookup a constructor parameter with no default, so a service cannot start without deciding where customer data comes from.

3. **P-M3 — The type system promises actors the gateway cannot build.** `swissknife` defines service accounts, impersonation and other actor kinds. `pillar` supports only a direct `UserAccount`, with a `TODO` for the rest. Exhaustive matches over `Actor` compile cleanly and then meet an unsupported kind at runtime.
   1. *Cost:* A failure that arrives as a production surprise instead of a startup error, on the authentication path.
   2. *Fix idea:* Return an explicit unsupported-actor error from the filter. Fail at the gateway, where the cause is visible, rather than constructing a partial actor.

4. **P-M4 — The JWT cache outlives revocation and ignores the authority.** Verified tokens are cached by token string alone. `forTokenAndDomain` receives the request authority and uses it on a cache miss, but the key does not include it, and a revoked token stays accepted until its own expiry or the 30-minute cache expiry.
   1. *Cost:* A revocation window of up to 30 minutes, and a shared cache entry if two domains ever accept the same token through a shared issuer. The window is the real cost; the key collision is the unlikely one.
   2. *Fix idea:* Include the authority in the cache key, and write the revocation window down as an accepted risk with its duration. An accepted risk that is written down is a decision; one that is not is a surprise.

### Low

5. **P-L1 — Access scope is always empty.** `accessScope()` returns an empty container pending future JWT custom attributes. Scope-based authorisation therefore reads a value that is structurally always empty, which is easy to mistake for “checked and found nothing”.
   1. *Cost:* Authorisation code that looks like it enforces scope and does not.
   2. *Fix idea:* Name the emptiness. Return a distinct “scope unsupported” result, or log once at startup that scope checks are inactive, so no reader mistakes the value for a check.

6. **P-L2 — An empty rule set reports compliance success.** `AcmeTracingHeadersOpenApiRules` holds no rules and the note “put some rules here”, yet it participates in a compliance check. An empty set cannot fail.
   1. *Cost:* A green compliance result for tracing headers that were never checked.
   2. *Fix idea:* Populate the rules or remove the wiring. An absent check should look absent.

7. **P-L3 — Context receivers are a bet that is not written down.** They make handlers read beautifully and make the same code opaque to a reader who does not know which receiver provides which function. The feature is still evolving in Kotlin, so the workspace carries a possible syntax migration.
   1. *Cost:* A higher bar for new contributors and a future migration across every handler in two projects.
   2. *Fix idea:* Keep the bet — it pays here — and record it as a short architecture decision with its reason and its exit cost. No decision records exist in any focus project today, and this is the one most worth writing first.

---

## 5. modulith-example — the banking template

### Snapshot

1. A modular monolith template for Kotlin services at [/Users/msollecito/coding/workspace/modulith-example](/Users/msollecito/coding/workspace/modulith-example) — 2,913 lines, 87 files, 46 subprojects, test ratio 0.37. The scenario is banking: holders send payments, deposits arrive as external events, and balances are read back. Ownership and balance rules reject a payment when the sender does not own the source account, when source and target match, or when funds would not cover it.
2. The module taxonomy is the template’s real product, and the README states it plainly. A command endpoint takes a command over HTTP, publishes it, and awaits the result — here over NATS — before answering. An event endpoint publishes facts that cannot be rejected. An event processor applies logic and publishes successor events. Three modules are built: a payment command endpoint, a deposit event endpoint and an account event processor. Every module slices the same way — `domain/model`, `application/model`, HTTP driving adapters split into contract tests, serialization and endpoint, Pulsar or NATS driven adapters, a `module/implementation` and a `module/test/specification`. A new feature is a copy of the shape with new domain code inside it.
3. Composition is one `Service` class. It checks Pulsar readiness, starts modules in name order, starts the main and health HTTP servers, and on shutdown reverses the order through `stopReportingFailure` and `closeReportingFailure` so one failing close cannot hide the others. Configuration is typed and required through `org.http4k.config.Environment`. The build compiles with the configuration cache, then runs Jib, container tests and the Trivy scan with `--no-configuration-cache`, because Jib 3.5.x serialises `Project`. The Justfile comment says exactly that, which will save the next reader an afternoon.

### Medium

1. **M-M1 — The composition class is a near-copy of the element service’s.** The two `Service` files differ in their module sets, in whether a SQL client exists, and in the service name. Readiness checks, lifecycle order, HTTP adapter construction and Pulsar client construction are duplicated verbatim.
   1. *Cost:* Every lifecycle improvement must be made twice, and the copies will drift. The drift will be found during an incident, when shutdown order matters.
   2. *Fix idea:* Extract a composition helper into `swissknife` — in `service/domain` or `web/service/domain` — that takes a module set and its clients. Keep each service’s `Service` as a short list of its own modules.

2. **M-M2 — Pulsar timeouts are magic numbers.** The client is built with `.connectionTimeout(30, SECONDS).operationTimeout(30, SECONDS)` inline. There is no named constant and no configuration key, yet 30 seconds governs how long a payment command waits for its NATS reply before the HTTP caller gives up.
   1. *Cost:* A latency-defining value that no operator can tune and no reader can find without reading client construction code. It also breaks the workspace’s own rule against magic values in configuration.
   2. *Fix idea:* Promote both timeouts to `ServiceProperties` with the current 30 seconds as the stated default. The element service shares the pattern, so one convention fixes both.

### Low

3. **M-L1 — A stale version property contradicts the catalog.** `gradle.properties` declares `sollecitomGradlePluginsVersion=1.0.0` while the catalog pins `sollecitom-gradle-plugins = “1.0.58”`. The property is unused today because plugins resolve from the catalog.
   1. *Cost:* Small now, copied forever. A template’s stale value becomes every future service’s stale value.
   2. *Fix idea:* Delete the property, or fail the build when it disagrees with the catalog. In a template, deleting is the better lesson.

4. **M-L2 — The query side of the template is specified and unbuilt.** A transaction-history query endpoint is described in the README and marked “To Do”. Commands and event processing are proven; projections are not.
   1. *Cost:* Anyone copying the template may assume query endpoints are as battle-tested as command endpoints. They are not, and the gap is only visible in the README.
   2. *Fix idea:* Either build the smallest query endpoint with its projection, or state at the top of the module list that query endpoints are an unproven sketch. The second is honest and cheap.

5. **M-L3 — Container startup behaviour hangs on one fragile line.** `Starter.kt` runs `runBlocking(context = Dispatchers.VirtualThreads)` with the note “no suspend coroutineScope {} or it won’t work with Docker”. The constraint is real, and a tidy-up of that line breaks startup only inside a container.
   1. *Cost:* A one-line refactor with a failure mode that local tests cannot see.
   2. *Fix idea:* Point the comment at the container-based test that would catch the break. Both services already have that test — naming it in the comment turns a warning into a safety net.

---

## 6. element-service-example — the element service

### Snapshot

1. A full modular monolith for the Example product at [/Users/msollecito/coding/workspace/element-service-example](/Users/msollecito/coding/workspace/element-service-example) — 18,380 lines, 508 files, 62 subprojects, test ratio 0.31. It is six times the modulith example and exercises proportionally more of the platform: Postgres through R2DBC with Liquibase migrations in a separate migrator image, Pulsar with Avro and JSON topics, and three business modules. Package names encode the full slice path, so a project name alone tells you the directory — at the price of names that routinely exceed 100 characters.
2. The modules are `compliance-plans-viewer`, which projects plan events into Postgres and serves them over HTTP; `compliance-plan-outputs-manager`, which manages outputs through explicit domain ports with a Postgres repository and Pulsar adapters in both directions; and `http-event-bridge`, which takes events over HTTP, forwards them to Pulsar and notifies by email. Each follows the modulith slicing exactly, with test specifications at module and repository level. The repository specifications are the largest test files in the service — 596 and 289 lines — and they run against a real Postgres, so SQL, migrations and data bindings are all exercised.
3. Service testing is the best idea in either service. One `ServiceTestSpecification` drives a process-based run and a container-based run against the Jib image, plus a separate Trivy `security-scan` source set. A behaviour that passes in-process and fails in the container is therefore, by construction, a packaging or environment difference. Lifecycle and readiness mirror the modulith example: check driven adapters, start modules in order, serve health and metrics on a separate port, and close everything in reverse with failures reported rather than swallowed.

### Medium

1. **E-M1 — The newest logic has the thinnest relative coverage.** At 0.31, the test ratio is the lowest of the four Kotlin projects after `gradle-plugins`, in the project with the most production-shaped code. The repository specifications are excellent; the application and module layers around them are thinner.
   1. *Cost:* The service most likely to be copied into a real deployment is the one where a regression has the most room to hide.
   2. *Fix idea:* Add module specifications for the two compliance modules before adding features. The pattern already exists one level down in the repository specifications — lift it, do not invent a new one.

2. **E-M2 — “Build” means four things, and only one of them is building.** `just build` compiles and tests, builds a Docker image, runs container-based service tests and runs a Trivy scan. Those checks belong in the pipeline. Under the name `build`, an operator cannot ask for a fast compile-and-unit-test pass without also asking for Docker.
   1. *Cost:* A slow inner loop that trains people to skip the command, which then trains them to skip the checks it carries.
   2. *Fix idea:* Keep the full gate, and name it for what it is. Add `just verify` for image, container tests and scan, and document the weight of each recipe in the README where the commands are listed. The modulith example has the same shape and should change with it.

3. **E-M3 — No stated performance budget and no container JVM tuning.** The service uses virtual threads, a pooled R2DBC client and cursor-based pagination — sound defaults. It sets no `jvmFlags` through Jib, so heap behaviour is whatever the host runtime decides, and there is no target latency or pool size written down anywhere.
   1. *Cost:* Behaviour that varies by host in production, and nothing to measure a change against in a template others will copy.
   2. *Fix idea:* Set an explicit `MaxRAMPercentage` through the Jib convention, expose pool sizing in `ServiceProperties` with defaults, and write one example budget with one measured number. A template teaches by what it writes down.

### Low

4. **E-L1 — Long names tax every stack trace.** Deriving the directory and package from the full slice path is systematic and genuinely helpful for navigation. It also produces imports and stack frames that are hard to scan at a glance.
   1. *Cost:* Readability paid on every log line and test failure, forever, in exchange for navigability paid once per module.
   2. *Fix idea:* Keep the directory convention and shorten the package convention. Directories are navigated by tools; stack traces are read by people at speed.

5. **E-L2 — Test timeouts cannot tell a hang from a slow start.** The service specification allows 30 seconds overall. A cold Pulsar or Postgres start on a loaded machine and a genuinely stuck test fail the same way.
   1. *Cost:* The first failure on a busy machine is uninterpretable, which costs a re-run to learn what a better message would have said.
   2. *Fix idea:* Split the startup-readiness wait from the per-test timeout so the failure names which one expired. The modulith specification shares the 30-second shape and benefits from the same change.

---

## 7. Cross-project findings

These belong to no single project. They describe the platform the five projects share, grouped by severity in the same way.

### Snapshot

1. The shared platform is coherent. Every project targets JVM 25 on the Adoptium toolchain with Kotlin “2.5.0”, centralises versions in `gradle/libs.versions.toml`, builds reproducibly, and routes internal groups to Maven Local only — never to Maven Central, which also blocks a typosquatted internal coordinate. Vulnerability management runs in three layers: minimum-version floors at resolution time, Trivy image scans failing on “CRITICAL” and “HIGH” with dated reasons in `.trivyignore`, and a reaper that removes an accepted CVE only when no image reports it. The license policy in [/Users/msollecito/coding/workspace/policy/license-policy.yml](/Users/msollecito/coding/workspace/policy/license-policy.yml) allows permissive licenses, reviews copyleft, denies “GPL”, “AGPL”, “SSPL” and “Commons Clause”, and forbids a repo from overriding a denial locally. Authentication defaults are equally considered: “RS256”, “RS384” and “RS512” with “RSA-OAEP-256” by default, EdDSA opt-in, RSA keys of at least 3,072 bits, ML-DSA registered for post-quantum readiness, and the `Authorization` header stripped after the gateway.
2. Observability is mostly designed in. `swissknife` supplies a logging subsystem with a JSON formatter checked against a schema, `LOGGING_FORMAT`, `LOGGING_LEVEL_DEFAULT` and `LOGGING_LEVELS` to control it, and `InvocationContext` propagation through HTTP headers and Pulsar properties into the logging context — 710 references in `pillar` and 333 in the element service say it is used, not merely available. Every service exposes Prometheus metrics by construction and is tested for them, and readiness is a separate HTTP server built from the real driven adapters.
3. Build performance is measured rather than guessed. [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md) records that a Gradle daemon would cut a no-change build from 80 to 25 seconds, that a Kotlin daemon would save about 4 seconds per `swissknife` compile, and that one shared container per repo build would save 20 to 30 seconds per workspace build. It also records a rejected optimisation with its measurement. Keeping the rejected experiment written down is what stops it being retried every six months.

### High

1. **X-H1 — Tracing is required by configuration and absent in code.** Both services declare `opentelemetry.endpoint.url` as a required environment key. Both contain a commented-out `openTelemetry` property in `Service` and commented-out Grafana LGTM container lines in their test specifications. Nothing emits a trace, yet a deployment that omits the key fails to start.
   1. *Cost:* The worst of both worlds — a startup failure guarding a disabled feature, and no trace to follow a payment from HTTP through Pulsar to the processor, which is exactly the path a trace would illuminate.
   2. *Fix idea:* Decide once. Either enable tracing behind a toggle that defaults to off and drop the required status of the key, or delete the commented code and the key until tracing is scheduled. Do not leave commented code referencing a mandatory variable.

### Medium

2. **X-M1 — Every service test run pays for its own brokers.** About seven Pulsar starts per workspace build at roughly 5 seconds each, plus Postgres in the element service, all discarded afterwards. Tests that share a broker must also share its state, which is why this has not already been done casually.
   1. *Cost:* Around 35 seconds of every workspace build spent waiting for containers, and longer feedback on exactly the tests that matter most.
   2. *Fix idea:* Implement the design already written in [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md): one container per repo build owned by a Gradle shared build service that closes with the build, with unique topic names and isolated schemas as the stated price. Until then, allow Testcontainers reuse for local iteration only, never for the verifying build.

3. **X-M2 — Maven Local is an unguarded trust boundary.** Consumers resolve internal artifacts from `~/.m2/repository` with no signature checks. The publication-state hashes live in the producer repo and consumers never verify them.
   1. *Cost:* Any process that can write to that directory can substitute a library that every service then builds against. Fine on one developer’s workstation; unsafe the day the workspace moves to a shared build host.
   2. *Fix idea:* State the boundary in [/Users/msollecito/coding/workspace/README.md](/Users/msollecito/coding/workspace/README.md) in one sentence, and verify the publication-state hashes in `update-internal-catalog-versions.sh` before trusting a version. Revisit signing before any shared builder exists.

4. **X-M3 — The shell and Perl that move every version are verified only by use.** [/Users/msollecito/coding/workspace/scripts/workspace.sh](/Users/msollecito/coding/workspace/scripts/workspace.sh) validates step order at runtime, and [/Users/msollecito/coding/workspace/scripts/test-remove-stale-accepted-vulnerabilities.sh](/Users/msollecito/coding/workspace/scripts/test-remove-stale-accepted-vulnerabilities.sh) proves shell logic here can be tested in isolation. But no fixture test pins `update-internal-catalog-versions.sh`, the program that rewrites every consumer’s internal versions.
   1. *Cost:* The most widely executed code in the workspace has the least regression protection after `gradle-plugins`.
   2. *Fix idea:* Add fixture tests for the Perl updater against a sample catalog and a fake Maven Local, covering the inconsistent-versions failure. It is pure text transformation — the easiest useful test in the system.

5. **X-M4 — The daemon trade-off is right today and undated tomorrow.** Daemon off and Kotlin in-process cost roughly 55 seconds on a no-change workspace build. The reasons — daemon accumulation across sequential builds, and a sandboxed daemon later reused by a build that cannot reach Docker — are real and both are properties of this machine.
   1. *Cost:* A permanent speed tax that outlives the conditions that justified it, because nothing records when to revisit it.
   2. *Fix idea:* Add a dated revisit line to [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md). The note already dates its measurements; give the decision the same treatment.

### Low

6. **X-L1 — Accepted vulnerabilities expire in prose, not in data.** Each `.trivyignore` line carries a dated justification comment. The reaper handles “no image reports it”; the “the fix should exist by now” case depends on a person reading the comment.
   1. *Cost:* An accepted CVE can quietly become permanent.
   2. *Fix idea:* Add a machine-checked expiry to the ignore format and have `securityScan` warn past it.

7. **X-L2 — Internal producers publish unsigned.** No `signing` configuration exists anywhere. Combined with X-M2, integrity rests on filesystem permissions alone.
   1. *Cost:* Proportionate today. It becomes a finding only when the workspace gains a second machine or a second person.
   2. *Fix idea:* Record it as a decision beside X-M2 rather than fixing it now. One sentence in the README converts an omission into a choice.

8. **X-L3 — Project scorecards describe older code.** The `IMPROVEMENTS.md` files report, for example, Kotlin “2.4.20” and 24 files in `gradle-plugins` where the code now uses “2.5.0” across 27. A stale scorecard still gets cited.
   1. *Cost:* Confident, wrong numbers in exactly the documents a reader trusts first.
   2. *Fix idea:* Regenerate them during `update-workspace` from the same counts this report used, or delete them and let `CONTEXT.md` carry the state. Choose deletion if regeneration will not actually run.

---

## If you fix five things

1. Test the conventions in `gradle-plugins` with TestKit — G-H1. Every other build’s correctness rests on code that today is verified only by building everything else.
2. Stop the orchestration from writing history and pins before it has verified them — W-H1, W-H2, W-M1. A green run must mean the work ran, on a baseline that was checked.
3. Fix the two invented identity values in `pillar` — P-M1 and P-M2. A hardcoded tenant and a fabricated `isTest` sit on the path where a wrong value is a security event.
4. Decide OpenTelemetry — X-H1. Enable it behind a toggle or remove the required key and the commented code. Leave neither half in place.
5. Build the shared-container build service — X-M1. It is already designed and measured, and it returns 20 to 30 seconds on every workspace build from now on.

## What is already sound

1. Dependency direction is acyclic and matches the stated layering at every step: `pillar` on `swissknife`, both services on both, `swissknife` on nothing internal.
2. No `GlobalScope`, no `printStackTrace` and no `System.out` in main code across all five projects. No hardcoded credentials anywhere; Postgres passwords are typed as `Password`.
3. The publish-if-changed gate hashes metadata as well as jars, archives are reproducible, Jib runs as `nobody` with epoch timestamps, and base images are digest-pinned.
4. The specification testing pattern — state the contract once, inherit it per implementation — plus real Postgres, Pulsar and Keycloak in tests and no mock frameworks in any catalog.
5. The stale-vulnerability reaper removes an accepted CVE only when every image scan in the repo agrees it is gone. Conservative in the right direction.

## Method and limits

1. This report read the root Justfile and everything in `scripts/`, plus the settings, root build, `gradle.properties` and version catalog of each focus project, the convention sources in `gradle-plugins`, the `Service`, `Starter` and service specification classes in both services, the gateway filter in `pillar`, and the workspace’s context and improvement notes. Counts were computed programmatically, excluding `build/` and `.gradle/`.
2. Nothing was built, published or run against Docker. Behavioural claims describe what the code as written will do, established by reading. Where a claim needs runtime behaviour — startup timing, scan results, cache reuse — it is stated as a property of the configuration, except where [/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md](/Users/msollecito/coding/workspace/BUILD_IMPROVEMENTS.md) already records a dated measurement.
3. The remaining projects — `acme-schema-catalogue`, `lattice`, `tools`, `examples`, `quality-scorer` and `facts` — were read only where the focus projects depend on them. `lattice` deserves an investigation of this depth in its own right. A wider earlier audit sits at [/Users/msollecito/coding/workspace/analysis/WORKSPACE_BUILD_UPDATE_AUDIT.md](/Users/msollecito/coding/workspace/analysis/WORKSPACE_BUILD_UPDATE_AUDIT.md).
4. No source file was modified. This report is the only file written, at [/Users/msollecito/coding/workspace/analysis/WORKSPACE_INVESTIGATION.md](/Users/msollecito/coding/workspace/analysis/WORKSPACE_INVESTIGATION.md).


