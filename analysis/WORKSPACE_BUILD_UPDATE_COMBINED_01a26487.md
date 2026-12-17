# Combined workspace build and update investigation

**Reviewed 11 December 2026.** This synthesis covers the workspace orchestration and all ten projects on the active build and update path. Gradle Plugins, Swissknife, Pillar, Modulith Example and Element Service Example appear first. Shared issues sit with the project that owns the main fix. The source reports give the detailed review and verification history. [Build and update audit](WORKSPACE_BUILD_UPDATE_AUDIT.md) · [Workspace investigation](WORKSPACE_INVESTIGATION.md)

| Start here | Why it matters |
| --- | --- |
| Gradle Plugins and Swissknife · G01, S01, S02, S08 | Verify the convention and scanner contracts together so a passing check refers to the image and policy actually requested. |
| Pillar and Element · P04, P05, P13–P15 | Set the identity and event-delivery boundaries before using either service as a production template. Protect user decisions and upgrade continuity in Postgres. |
| Workspace · W01–W06, W14 | Prevent accidental Git changes, reject invalid checkouts, and verify that maintenance works without inherited local state. |

High severity covers data loss, false verification and broken core contracts. Medium covers conditional correctness, operational risk and meaningful coverage gaps. Low covers localized issues and optimization candidates. Reproductions came from the build audit. The investigation contributed source observations and design notes. This synthesis checked disputed behavior and new source references. The verification record distinguishes executed checks from source evidence.

## Findings by project

[Gradle Plugins](#gradle-plugins) · [Swissknife](#swissknife) · [Pillar](#pillar) · [Modulith Example](#modulith-example) · [Element Service Example](#element-service-example) · [Workspace](#workspace) · [Tools](#tools) · [Acme Schema Catalogue](#acme-schema-catalogue) · [Lattice](#lattice) · [Examples](#examples) · [Quality Scorer](#quality-scorer)

### Gradle Plugins

The Base and Kotlin JVM convention modules centralize the toolchain, dependency floors, test behavior, Jib, scanning and publication. The project bootstraps these capabilities in its own build. Two tracked test source files cover dependency floor behavior and version selection. The difficult seams are Gradle task wiring, cache semantics and local publications. [Settings](../gradle-plugins/settings.gradle.kts#L21) · [Convention IDs](../gradle-plugins/components/base/build.gradle.kts#L18)

Provider-backed convention configuration and reproducible archives are useful foundations. The two published convention components share a release version. Both services consume the same plugin coordinates, so the checks with the largest reach belong in small consumer fixtures. [Library convention][kotlin-library] · [Publication inputs][publish-inputs]

#### High severity

##### S01. Scan freshness and exception removal are under-specified

*Traced in source.*

- **Problem**\
  The services explicitly request `securityScan`, a Gradle test task whose inputs include the image fingerprint, classpath, scanner configuration and optional ignore file. Advisory database version and age are outside the task inputs. Automatic `.trivyignore` removal intersects whatever result files happen to exist under the repo. A missing scan file leaves the search with an incomplete image set and a stale file can affect the intersection. Current scan output lists unique CVEs per file, so normal report generation alone does not cause duplicate votes. [Gradle scan task][scan-convention] · [Runner cleanup](../scripts/workspace.sh#L401) · [Scanner report producer][scan-assertions]
- **Cost**\
  A prior passing scan can outlive a change to vulnerability data. An incomplete set of reports can also cause an exception to be removed before every affected image has been checked.
- **Potential solution**\
  Define a daily cache policy and a maintenance freshness requirement. Tie reports to an explicit expected image set, image IDs, scanner/DB versions and scan time. Only remove an exception once all applicable image reports are current. Record an exception owner and machine-readable review date if reports are used for release decisions. Test new advisory data on the same image, a missing image report, an obsolete report and opposite findings from two images.

##### S08. Build, container test and scan can refer to different images

*Traced in source. High severity when overriding image selection.*

- **Problem**\
  The starter projects derive their image references from the configurable `dockerRemoteRepository`. The scanner projects use fixed GHCR references, and the service test containers build a reference from their own configuration. The test convention depends on Jib and the fingerprint but does not pass the resolved image reference to the tests. Element's migrator has the same builder/scanner naming split. [Modulith image build](../modulith-example/content/service/starter/build.gradle.kts#L31) · [Modulith scan](../modulith-example/content/service/test/security-scan/build.gradle.kts#L9) · [Modulith container test][modulith-container] · [Element image build](../element-service-example/content/service/starter/build.gradle.kts#L31) · [Element scan](../element-service-example/content/service/test/security-scan/build.gradle.kts#L9) · [Element container test][element-container] · [Migrator build](../element-service-example/content/migrator/postgres/starter/build.gradle.kts#L19) · [Migrator scan](../element-service-example/content/migrator/postgres/security-scan/build.gradle.kts#L9) · [Container test convention][container-test-convention]
- **Cost**\
  An overridden build can pass tests or scans against an older image under a different reference. If that reference is absent, verification fails for a reason unrelated to the image just built.
- **Potential solution**\
  Have the build declare its resolved image reference and immutable local image ID or digest. Pass that output to the container and scan tasks, then record the verified identity. Model verification of a separately supplied deployed image as an explicit target. A functional test should prove that changing the repository or tag updates all related task inputs and that each consumer requires the expected image ID.

##### G01. Convention behavior lacks focused Gradle integration tests

*Traced in source.*

- **Problem**\
  The tracked test classes cover publication and dependency-version decisions. The listed tests do not apply the Jib, scanner, service-test, test-reporting or repository conventions to an isolated consumer build. The prior audit’s disposable resolution fixture covers part of this gap. [Publication test][publication-gate-tests] · [Version floor tests][minimum-version-tests] · [Plugin declarations](../gradle-plugins/components/base/build.gradle.kts#L18)
- **Cost**\
  A convention can compile and publish successfully while miswiring every consumer. A full workspace run has much slower feedback and makes the source of failure harder to isolate.
- **Potential solution**\
  Use small Gradle TestKit consumers to check task wiring, supported configuration, cache behavior and plugin-marker resolution. Keep the existing pure tests for policy decisions.

#### Medium severity

##### W07. Publication state and Maven Local can disagree

*Artifact verdict reproduced.*

- **Problem**\
  The publication gate compares current outputs with tracked hashes and then checks expected local files for existence. In a standalone Kotlin fixture using the checked-in gate, a missing installed artifact returned `LOCAL_PUBLISH_REQUIRED`. The correct installed bytes and different installed bytes under the same coordinate both returned `UNCHANGED`. The shell uses a separate inventory based on discovered JARs and nearby POM/module files. Both default to fixed Maven Local paths. The Gradle Plugins tracked inventory includes component artifacts while plugin resolution also needs marker POMs. A failed publish can restore the tracked version property but leave partial files in the store. [Publication gate][publish-gate] · [Artifact registration][publish-inputs] · [Shell state writer](../scripts/publish-if-changed.sh#L31) · [Publication trap](../scripts/publish-if-changed.sh#L100) · [Plugin artifact inventory](../gradle-plugins/publication-state.properties#L1)
- **Cost**\
  A producer can skip a needed repair and leave consumers using incorrect bytes or unable to resolve a plugin marker. Partial publication makes subsequent runs depend on the history of the local store.
- **Potential solution**\
  Generate one inventory from the actual Gradle publications, including markers, target version, file hashes and repository. Verify the installed inventory before skipping or advancing consumers. Stage and promote artifacts where supported, or detect and repair a partial publish before success. Cover a missing marker, changed installed bytes, custom Maven Local, interrupted publication, metadata-only changes and stable no-change runs. Report incomplete publication with the producer and coordinates so an operator can repair the correct repo.

##### W13. Gradle's dependency floors rewrite requests in rule order

*Reproduced through Gradle resolution.*

- **Problem**\
  The convention applies every matching rule to the original requested version and calls `useVersion` for each violation. With disposable modules and a group-wide floor of 2.0.0 followed by a specific floor of 1.1.0, the resolved version was 1.1.0. Reversing the rules selected 2.0.0. A request for `[1.5,2.0)` with a floor of 1.1.0 resolved below its requested range. The fixture's ordinary Java publication also kept the declared selector in its generated POM. The checked-in defaults do not have the fixture's overlapping pair. The replacement call records no policy reason for why it selected that version. [Minimum-version application][version-floor] · [Selector comparison][minimum-version] · [Default floors][kotlin-library] · [Maven publication][maven-publication]
- **Cost**\
  The resolved version can fall below a configured floor or outside a consumer's allowed range. A downstream build can miss the effective policy because the publication still advertises the declared selector.
- **Potential solution**\
  Calculate the effective floor once per coordinate. Apply a Gradle constraint that preserves compatible declared ranges and reports an actionable conflict when there is no valid overlap. If the guarantee applies to consumers of an artifact, publish it as a constraint or through an explicit version mapping policy and verify the generated metadata. Add Gradle fixtures for overlapping rules in both orders, ranges, transitive conflicts, and consumption without the convention already applied. Expose the selector, effective floor and policy reason in dependency diagnostics.

##### S09. Builds can resolve artifacts from unrestricted Maven Local

*Traced in source.*

- **Problem**\
  Many consumer settings check an unfiltered Maven Local before upstream repositories for plugins and dependencies. The shared project-level repository convention narrows Maven Local to internal groups and does not govern the settings-level path. No dependency verification metadata or dependency lockfiles were found among the ten repos' tracked files. Wrapper distribution hashes and the service base-image digest pins protect those particular inputs. [Example settings](../tools/settings.gradle.kts#L3) · [Repository rules][repo-config] · [Service base pin](../element-service-example/gradle.properties#L15)
- **Cost**\
  Resolution can vary with the contents of a developer's local repository, even when catalogs and wrapper pins match. That weakens artifact provenance and makes failures harder to reproduce.
- **Potential solution**\
  Route internal groups exclusively to the intended repository and isolate the artifact store for automated builds. Decide which dependencies need checksums or graph locks, then verify the origin and hashes of external libraries and internal plugin markers in an isolated build. Document who may write the artifact store. For a shared builder, decide whether immutable verified artifacts need signing or another provenance mechanism.

##### P09. Jib fingerprinting and cache normalization disagree

*Traced in source.*

- **Problem**\
  The fingerprint task declares a normalized classpath input, then includes absolute paths in its output and reads complete file contents into memory. Equivalent inputs can produce different fingerprints in different checkout paths, while Gradle may reuse the normalized cache entry. Jib chooses the target platform from the host and the selected platform is outside the fingerprint fields. The platform helper explicitly selects arm64 on Apple Silicon and otherwise selects amd64. The latter deserves a test if Linux arm64 becomes supported. [Fingerprint task][image-fingerprint] · [Platform selection][image-platform]
- **Cost**\
  Cache hits and fingerprints can disagree across checkouts or target platforms. Reading whole classpath files also adds avoidable peak memory use.
- **Potential solution**\
  Hash the ordered logical classpath and relevant bytes with bounded reads. Declare platform and all meaningful image inputs explicitly, or use the actual built image identity as verification input where available. Test relocatable checkouts, architecture selection, dependency content changes and cache reuse.

##### G02. Configuration-cache problems can leave a build green

*Traced in source.*

- **Problem**\
  The conventions repo and the reviewed library and service builds commonly use `org.gradle.configuration-cache.problems=warn`. The service recipes already isolate Jib in a separate invocation with configuration cache disabled. [Plugin cache settings](../gradle-plugins/gradle.properties#L9) · [Service verification recipe](../element-service-example/justfile#L14)
- **Cost**\
  Cache incompatibilities can accumulate without a failing verification step. A green run with warnings provides weaker evidence of safe cache reuse.
- **Potential solution**\
  Add a strict configuration-cache lane for supported task graphs, starting with a small plugin fixture. Keep the deliberate Jib exception and expand the lane once storing and reusing the configuration both pass.

#### Low severity

##### G03. The dormant GitHub Packages integration uses a placeholder endpoint

*Traced in source.*

- **Problem**\
  `RepositoryConfiguration.GithubPackages` hardcodes an organization URL pattern beside a TODO. Its two internal call sites are commented out. [Repository configuration][github-repository]
- **Cost**\
  The current build is unaffected. Re-enabling the integration can introduce a repository the caller never explicitly selected.
- **Potential solution**\
  Keep the integration disabled until a destination is required. Remove the unused path or require an explicit endpoint and test its repository scoping before enabling it.

##### G04. A small Kotlin convention has its own published component

*Traced in source.*

- **Problem**\
  The `kotlin-jvm` component publishes the Kotlin task option convention separately from `base`. Both components use the root’s version. [Component declarations](../gradle-plugins/settings.gradle.kts#L20) · [Kotlin plugin declaration](../gradle-plugins/components/kotlin-jvm/build.gradle.kts#L5) · [Shared version](../gradle-plugins/build.gradle.kts#L19)
- **Cost**\
  The split adds an artifact and plugin marker to publish and resolve. Moving it can break external consumers of its plugin ID, so consolidation has its own cost.
- **Potential solution**\
  Record which consumers use it independently and what boundary the separate artifact serves. Consolidate at a compatible transition only if that boundary has no practical use.

##### G05. Two update-summary tasks implement similar Git diffs

*Traced in source.*

- **Problem**\
  The bootstrap build and the published convention each implement the same style of working-tree scan and key/value comparison. The bootstrap version also recognizes toolchain source changes. [Bootstrap summary](../gradle-plugins/build.gradle.kts#L64) · [Published summary][update-summary]
- **Cost**\
  Updates to the diff or display rules can change one report and leave the other producing different diagnostics.
- **Potential solution**\
  Share the comparison logic and keep the bootstrap-specific file handlers explicit. Use one fixture to verify common cases and preserve the additional toolchain output.

##### G06. Repeated infrastructure startup is a test-cost candidate

*Historical measurements. Current impact unmeasured.*

- **Problem**\
  The October 2026 build notes count about seven Pulsar starts in a full workspace build and record about five seconds per start. They propose a per-repo Gradle build service and estimate savings of about 20–30 seconds. The synthesis did not repeat those measurements. [Dated build notes](../BUILD_IMPROVEMENTS.md#L16)
- **Cost**\
  Setup spends time starting disposable brokers. Sharing state can reduce setup cost and introduce cross-test interference.
- **Potential solution**\
  Rebaseline startup by suite. If the measured benefit justifies it, pilot a build-scoped broker with unique topics, isolated schemas, deterministic cleanup and parallel repeatability checks.

### Swissknife

Shared domain, serialization, infrastructure, logging and test libraries. Domain and adapter splits let downstream modules choose implementations. Reusable serde and broker specs put behavior near boundaries. The Gradle layout declares 101 modules, with tracked test sources in 55. The scanner and version updater cross the workspace and security boundaries. [Settings](../swissknife/settings.gradle.kts#L47) · [Workspace history](../BUILD_IMPROVEMENTS.md#L16)

Swissknife defines the common vocabulary for identity, events, invocation context and service ports. The same compliance-rule abstraction serves JSON Schema, Avro and OpenAPI checks. Consumer catalogs already align many Swissknife modules through a shared version reference. The adapter boundary still deserves focused contracts for broker shutdown, acknowledgment, subscription identity and Postgres migration. Existing tests should be extended where concrete gaps are known. [Compliance rules][compliance-rules] · [Pulsar adapter tests][pulsar-adapter-tests] · [Consumer version alignment](../pillar/gradle/libs.versions.toml#L26)

#### High severity

##### S02. A malformed scanner report can look clean

*Traced in source.*

- **Problem**\
  Trivy parsing rejects unreadable text, but report recognition accepts JSON that merely has a recognized top-level field. Structural type mismatches can fall back to an empty array or skip result elements. The scanner is configured to gate HIGH and CRITICAL by default and does expose accepted-but-present entries in output. [Output recognition and parsing][scanner-parse] · [Assertion contract][scan-assertions]
- **Cost**\
  A report with incomplete results can produce the same passing result as a clean image. The scan then overstates what it verified.
- **Potential solution**\
  Validate the report shape before mapping findings. Support legitimate clean output explicitly and return a scan failure for wrong types, missing required fields or unsupported schemas. Extend the existing parser test suite to distinguish missing clean sections from structurally invalid input and partial records.

#### Medium severity

##### S03. The scanner trusts a mutable tag and the Docker daemon

*Traced in source.*

- **Problem**\
  The Trivy container uses a version tag and can reach the Docker socket through a read-only bind. The bind controls writes to the mounted file. Daemon API permissions are a separate boundary. [Scanner container][scanner-docker]
- **Cost**\
  A scanner image with access to the daemon API can affect workloads beyond the image being inspected. An unexpected change to the tag therefore changes a privileged component.
- **Potential solution**\
  Use a digest-pinned scanner and scan an image archive where supported. An isolated daemon with separately restricted permissions is another option.

##### S04. Swissknife’s container tag lookup has brittle failure handling

*Traced in source.*

- **Problem**\
  Swissknife’s updater fetches only the newest 100 Docker Hub records by update time, parses them with text patterns, and uses an unbounded, status-insensitive HTTP call. A no-match response can fail an assignment before the intended diagnostic. The script separately edits the properties and Kotlin defaults. [Tag lookup and writes](../swissknife/scripts/update-container-versions.sh#L8)
- **Cost**\
  Updates can stall, miss relevant releases, or terminate on an empty result. A partial edit can leave the container properties and Kotlin defaults out of sync.
- **Potential solution**\
  Use a paginated registry client with a timeout and explicit outcomes for no match, throttling and malformed data. Stage the complete update and generate or check Kotlin defaults against one authoritative version list. Test recorded registry responses and failed writes.

##### S07. The configured scan severities do not reach the shared assertion

*Traced in source.*

- **Problem**\
  The Gradle convention declares `severities` as an input and forwards it as `securityScan.severities`. All three current image specs inherit Swissknife's shared specification, which reads the image name and invokes the assertion with its default HIGH/CRITICAL set. [Gradle scan configuration][scan-convention] · [Argument provider][scan-arguments] · [Swissknife shared scan spec][scan-spec] · [Assertion defaults][scan-assertions]
- **Cost**\
  A caller can request a stricter or narrower policy and receive the default check without an error. The current service scans use the default, so this affects a future override.
- **Potential solution**\
  Give the task and the assertion one explicit severity contract and reject unknown names. Test the handoff through a Gradle fixture with a nondefault severity set and a deterministic scanner result. The assertion and report should agree about which severities were evaluated and which can fail the run.

##### P16. Some advertised Pulsar settings cannot be loaded from service configuration

*Reproduced at the client builder.*

- **Problem**\
  Both service starters pass Swissknife's configuration output directly to Pulsar `loadConf`. Swissknife enumerates available fields through reflection but emits a string map and flattens structured configuration. In a broker-free probe of the installed Pulsar client 5.0.1, string values for `tlsProtocols` and `lookupProperties` produced Jackson type errors. The corresponding set and map succeeded, as did a string-valued scalar timeout. Existing reflection tests establish the field names. The 30-second connection and operation values are Pulsar defaults set before `loadConf`. They do not govern the payment endpoint’s separate 10-second processing timeout. [Pulsar settings][pulsar-settings] · [Environment parsing][environment-values] · [Modulith startup configuration][modulith-pulsar] · [Element startup configuration][element-pulsar] · [Payment processing timeout][payment-timeout]
- **Cost**\
  A valid advertised collection setting can prevent either sample service from starting. Existing field-name tests would not catch the failed conversion.
- **Potential solution**\
  Define supported keys with explicit types at the Swissknife configuration boundary. Keep scalar overrides and parse structured YAML as collections before applying Pulsar settings. Test the actual client builder with valid and invalid overrides and return property-specific startup errors. That test needs no broker. Document the typed client defaults and effective overrides separately from HTTP or payment deadlines.

##### P17. Element can decode an Avro event several times per handled delivery

*Source and dependency bytecode.*

- **Problem**\
  On the normal handled path, Pillar reads `value` to validate decoding, reads it again when forking the invocation context, and reads it for handler selection. Swissknife's composite-event helper reads it twice more. Each access through the current Pulsar wrapper delegates to the underlying message. The inspected Pulsar 5.0.1 implementation calls schema decode on each access, and Swissknife's Avro schema allocates and deserializes a record each time. [Pillar processor][event-retry] · [Context fork][pillar-context-fork] · [Handler selection][event-handler] · [Composite event helper][composite-event] · [Pulsar value accessor][pulsar-value] · [Avro decode][avro-decode]
- **Cost**\
  A handled Element event can pay for five Avro decodes before any retry, adding CPU work and allocation. The audit did not measure a throughput effect.
- **Potential solution**\
  Use one lazily decoded value per delivery in the adapter or carry a validated typed value through the handler pipeline. Preserve filtering by metadata before decoding irrelevant events. Add an instrumented adapter test that counts decodes on a handled delivery and a repeated access, then measure allocations and throughput on representative event sizes.

#### Low severity

##### P10. A full Flow batch can wait for one more element

*Traced in source.*

- **Problem**\
  The size-only Flow chunk path checks fullness before appending the next element. The current per-collection accumulator already handles repeated collection separately. [Flow batching][flow-chunk]
- **Cost**\
  A size-based consumer can wait for an extra input even though a full batch is ready, adding latency to a sparse or long-lived stream.
- **Potential solution**\
  Define when a full chunk must become visible. Test a full chunk while the upstream remains open, and emit at the declared threshold.

##### S11. A large library offers little guidance for selecting a module

*Traced in source.*

- **Problem**\
  The root README is a short description. The settings file and individual module READMEs expose the inventory, while ownership of representations such as OpenAPI is spread across parser, provider, checker and validators. [Swissknife README](../swissknife/README.md#L1) · [Module definitions](../swissknife/settings.gradle.kts#L47)
- **Cost**\
  A consumer can miss a suitable existing module. A contributor can also change the wrong OpenAPI layer or repeat an implementation.
- **Potential solution**\
  Maintain a searchable index with purpose and ownership. Start with API-facing modules and the OpenAPI representation path. Use it to identify boundaries that actually change together before restructuring.

##### S12. OpenAPI conversion has a documented `const` gap

*Documented source caveat. Current behavior untested.*

- **Problem**\
  Source comments at the Swagger-to-JSON conversion in the example checker and response validator report that `const` is lost. The investigation describes a request-validation problem, but the concrete references reviewed are these two paths. The current runtime behavior was not reproduced. [Example schema checker][example-schema-const] · [Response validator][response-schema-const]
- **Cost**\
  If the documented behavior persists, those checks can lose a constraint and credit an example or response they did not fully validate.
- **Potential solution**\
  Confirm whether the current schema library preserves the constraint in those paths. Keep an explicit compatibility test for supported schema features and report unsupported constraints clearly.

### Pillar

Company-specific conventions and schema rules extend Swissknife and the catalogue. It owns shared messaging, HTTP/identity and gateway adapters. The Gradle layout declares 38 modules, with tracked test sources in 22. Its Acme business domain exports HTTP and messaging facilities as API, coupling consumers of business types to adapters. [Settings](../pillar/settings.gradle.kts#L46) · [Business domain dependencies](../pillar/modules/acme/business/domain/build.gradle.kts#L6)

Alongside the shared event processor and HTTP filters, Pillar supplies company-specific conventions and JSON/Avro contracts. A typed topic/serde pair is a useful defense against inconsistent adapter wiring. Verify both round trips and rule enforcement when a shared event or identity schema changes. [Pillar module definitions](../pillar/settings.gradle.kts#L46) · [Topic and serde][topic-serde]

#### High severity

##### P05. Service identity assumes a trusted gateway

*Traced in source and the documented design. High severity before external exposure.*

- **Problem**\
  Pillar’s standard service filter parses forwarded invocation context as identity. The unfinished gateway combines token authentication and forwarded context, and its token cache lacks the authority-specific validation context used on misses. Element defaults to a ClusterIP service. The checked-in chart does not establish a gateway-only network boundary. Existing domain-level entitlement checks depend on the authenticated identity they receive. The token cache defaults to 30 minutes and checks token time validity on a hit. Immediate revocation behavior depends on the identity design and is not established by the expiry check. [Gateway gaps](../pillar/modules/web/api/gateway/GATEWAY.md#L58) · [Gateway cache][gateway-cache] · [Standard service filter][standard-filter] · [Chart service](../element-service-example/content/chart/values.yaml#L57)
- **Cost**\
  If a service is reachable without the trusted boundary, it can use context whose origin has not been established. A cached token can also be reused without checking a different effective authority policy.
- **Potential solution**\
  Strip external context headers at ingress, verify the provenance of internal context and scope token caching to the effective issuer, audience and validation policy. Verify these controls through the public service entry point before external exposure. Define and verify the expected revocation window if the service supports revocation.

##### P13. Unsupported event versions can stall a subscription while readiness remains healthy

*Source and existing test. High severity during rolling deployment.*

- **Problem**\
  Pillar selects events of interest by name and dispatches handlers by name and version. An unsupported version of a known event enters the action retry loop, which runs serially and has no attempt limit. A test explicitly asserts repeated retries and no acknowledgment. Separate type, decode and source failures take a fatal path by default. Element uses the default processor handling and reports database and broker readiness, which does not establish processor progress. Element derives a durable failover subscription from each module identity, so the stalled subscription can stop independently of other slices. Replicas of the same module share that cursor. [Pillar message processor][event-retry] · [Exact handler selection][event-handler] · [Existing unsupported-version test][event-version-test] · [Subscription naming][consumer-subscription] · [Consumer defaults][consumer-defaults] · [Element readiness][element-service]
- **Cost**\
  An incompatible event can indefinitely delay later events on its subscription during a rollout, while SQL and broker connectivity keep Element's readiness check green.
- **Potential solution**\
  Treat mixed producer/consumer versions as a rollout contract. Support the required version window, and choose a policy for incompatible input. Stop the affected partition visibly or park the input durably with alerting and replay. Expose per-subscription lag, current event version, last successful processing and retry reason. Design the acknowledgment/retry boundary with P04 so recovery does not repeat completed external effects. Verify the next event's progress and readiness or alert outcome for each policy branch.

#### Medium severity

##### P21. The example gateway supplies placeholder identity data

*Traced in source.*

- **Problem**\
  The gateway constructs a direct user account with `Example.tenant`, defaults resolved customer records to `isTest = false`, and creates an empty access scope. Its gateway design explicitly lists incomplete identity and entitlement handling. [Gateway identity construction][gateway-identity] · [Gateway gaps](../pillar/modules/web/api/gateway/GATEWAY.md#L58)
- **Cost**\
  A production caller can assume these values are authoritative. Tenant attribution, test-customer behavior and scope-based policy can then rely on demo data.
- **Potential solution**\
  Supply tenant, customer and scope from verified sources, and make unsupported actor modes or scope data explicit. Prove the intended identity variants before deployment.

#### Low severity

##### P22. The OpenAPI tracing-header rule set is empty

*Traced in source.*

- **Problem**\
  `AcmeTracingHeadersOpenApiRules` contributes an empty set to the composite. The composite can still check its other rules. [Tracing rules][tracing-rules] · [Composite OpenAPI rules][acme-api-rules]
- **Cost**\
  The named rule set can give reviewers the impression that tracing headers were checked.
- **Potential solution**\
  Implement the supported header checks with contract tests or remove the empty registration. Report explicitly which rules ran.

##### P23. Context parameters make dependency origins easy to miss

*Traced in source.*

- **Problem**\
  Gateway and event-handler functions use Kotlin context parameters for identity, timing and other services. This reduces repeated arguments and requires readers to find where the context is supplied. [Gateway context][gateway-context] · [Event handler][event-handler]
- **Cost**\
  Onboarding and debugging take longer when similarly named functions can be supplied by several contexts. A future language or convention change will touch multiple layers.
- **Potential solution**\
  Document the common context providers with one request-to-handler example. Use named contexts where the origin affects security or correctness and record the trade-off in the architecture notes.

### Modulith Example

Deposit and payment slices have domain, application and driving/driven adapters. Separate HTTP contract tests and reusable service checks exercise the in-process and container entry points. Accounts are present in the Gradle graph and the payment processing path has scaffolding. [Module declarations](../modulith-example/settings.gradle.kts#L52) · [Composition][modulith-service] · [Payment module][modulith-payment]

Shared findings S08, P05, P16, E01, E04 and E05 apply here. The template demonstrates HTTP and broker composition today. P06 describes the boundary of its banking behavior and tests.

#### Medium severity

##### P06. Modulith's successful request is partly simulated

*Source, intentional scaffolding.*

- **Problem**\
  The starter composes deposit and payment modules. The account processor is registered in Gradle but unwired in the starter, and its business handlers are TODOs. The payment module waits for a simulated success after publishing. The current HTTP and container tests exercise adapters and composition. The README marks account processing as done, while the improvements notes describe the stub. The settings file also repeats some starter/test declarations. The balance and transaction-history query endpoints are listed separately as pending in the README. [Starter][modulith-service] · [Account handlers][modulith-account] · [Payment response wiring][modulith-payment] · [README module status](../modulith-example/README.md#L57) · [Repeated module declarations](../modulith-example/settings.gradle.kts#L88) · [Pending query endpoints](../modulith-example/README.md#L75)
- **Cost**\
  Passing adapter or container tests can be mistaken for evidence of posting, replay safety or genuine downstream refusal. Duplicate includes also make the Gradle graph harder to read.
- **Potential solution**\
  Label simulation at the entry point and in test names. For a complete reference, wire the account processor and use stable command identities and real downstream outcomes. Cover successful posting, refusal, duplicates and replay in shared service specs. Remove duplicate Gradle declarations after verifying the project graph is identical. Label query features as sketches unless the template provides the corresponding projection contract.

##### M01. The services repeat their startup and shutdown sequence

*Traced in source.*

- **Problem**\
  Both starters check dependencies, start modules in order, construct main and health HTTP adapters, and close in reverse order with error reporting. Element also manages a SQL client. The common sequence lives in two composition classes. [Modulith lifecycle][modulith-lifecycle] · [Element lifecycle][element-lifecycle]
- **Cost**\
  Fixes to startup rollback, shutdown ordering or dependency diagnostics can land in one template and miss the other.
- **Potential solution**\
  Share a small lifecycle coordinator only for the common sequence. Keep dependency and module selection in each service, and test partial startup and multiple shutdown failures.

#### Low severity

##### M02. The template’s unused plugin version disagrees with the catalog

*Traced in source.*

- **Problem**\
  Both templates contain `sollecitomGradlePluginsVersion=1.0.0` in their Gradle properties. The service catalogs actually pin the convention plugins to 1.0.58. [Modulith property](../modulith-example/gradle.properties#L3) · [Modulith catalog](../modulith-example/gradle/libs.versions.toml#L5) · [Element property](../element-service-example/gradle.properties#L3)
- **Cost**\
  A developer can edit the visible property and expect plugin resolution to change. New services can copy the same ambiguity.
- **Potential solution**\
  Remove the unused setting after checking consumers and identify the version catalog as the source of the pin.

##### M03. The image entry point carries an undocumented lifecycle constraint

*Documented source caveat. Current behavior untested.*

- **Problem**\
  Both starters use `runBlocking` with virtual threads and a comment warning against a different coroutine shape in Docker. Both have service container tests. The review did not exercise the warned-about refactor. [Modulith entry point][modulith-entry] · [Element entry point][element-entry] · [Service container lane](../modulith-example/content/service/test/containerized/build.gradle.kts#L1)
- **Cost**\
  The reason for the constraint is hard to recover in a future refactor and ordinary JVM tests may not exercise packaged startup.
- **Potential solution**\
  Describe the startup contract in the comment or architecture notes and point to the container test that starts the packaged entry point and observes readiness.

### Element Service Example

Composes compliance viewer, outputs manager and HTTP bridge with HTTP, Postgres and Pulsar adapters. Scoped entitlement checks live at the application boundary. Reuses service checks with process-based and two-replica container suites. The process-based suite still uses Docker for DB and broker. The service spec checks health, metrics and OpenAPI. [Module declarations](../element-service-example/settings.gradle.kts#L46) · [Composition][element-service] · [Service checks][element-spec] · [Process tests][element-process]

Shared findings S08, P05, P13, P16–P17 and M01–M03 affect the service. The repository and module specs already exist. Extend them for the failure modes in P04, P14 and P15, and carry one service smoke test across the packaged migrator and application.

#### High severity

##### P04. Element's event handlers can repeat side effects or apply older state

*Traced in source.*

- **Problem**\
  The shared Pillar event processor retries the handler and broker acknowledgment as one action. An acknowledgment failure can repeat a previously completed handler. Element writes the database and then publishes or notifies through separate resources. The viewer projection updates rows without a monotonic event/version check at that boundary. The current trace propagation changes improve correlation and leave these delivery semantics in place. Persistent handler failure can also stall the serial collector. [Retry and ack boundary][event-retry] · [Outputs manager][element-output] · [Viewer handler][element-viewer] · [Bridge handler][element-bridge] · [Viewer upsert][element-upsert]
- **Cost**\
  Redelivery can duplicate notifications or messages, a crash can leave the database and outbound events out of sync, and an older event can regress a projection.
- **Potential solution**\
  Deduplicate by stable event identity and apply version predicates to projection updates. Persist pending publication with the state change and dispatch it with an outbox or an equivalent durable protocol. Bound retry behavior and handle terminal failures explicitly. Add black-box tests for replay, out-of-order events, an acknowledgment failure after side effects, and a crash between persistence and publication.

##### P14. Element can overwrite a concurrent applicability decision

*Traced in source.*

- **Problem**\
  The asynchronous requirements refresh selects the previous decisions without locking those rows, deletes all requirements for the plan and reinserts them using the selected snapshot. The HTTP decision path updates only the requirement row. The order of the refresh read and delete permits an HTTP update to commit between them. The refresh transaction makes its own writes atomic, while the two paths still lack a common ordering boundary. [Requirements decision and refresh][requirements-ops] · [Refresh transaction][requirements-refresh]
- **Cost**\
  A user can receive a successful HTTP response and later lose the saved decision. Whether it survives depends on the timing of the refresh.
- **Potential solution**\
  Keep user decisions in a separate relation keyed by customer, plan and stable requirement identity, or give both write paths the same explicit locking/version rule. Add a two-connection Postgres test that coordinates the two operations and proves an acknowledged applicability decision survives refresh. Check what happens to a decision when the requirement is removed and later reintroduced.

##### P15. Element's fresh-database tests do not establish upgrade continuity

*Traced in source. High severity for deployments that have yet to apply migration 1.4.*

- **Problem**\
  The active changelog includes a migration that drops the viewer's compliance plan projection and recreates it empty. The fresh database service fixture applies the schema directly and seeds no previous projection to preserve. The existing changelog path does not orchestrate such a rebuild. Element's migrator image gets scanned, while the usual shared service test applies Liquibase from test code rather than starting that image as Helm does. [Changelog](../element-service-example/content/migrator/postgres/domain/src/main/resources/database/migrations/changelog.yaml#L20) · [Projection migration](../element-service-example/content/migrator/postgres/domain/src/main/resources/database/migrations/changelog/1_4_modify_compliance_plan_table/1_4_0_create_compliance_plan_table.sql#L1) · [Service fixture][element-spec] · [Helm init container](../element-service-example/content/chart/templates/deployment.yaml#L33)
- **Cost**\
  An installation that has yet to apply migration 1.4 can lose its existing projection. Ordinary fresh-install verification can still pass while an upgrade goes live with missing plans.
- **Potential solution**\
  Test an upgrade from a populated pre-1.4 schema with existing message offsets and verify rows or replay outcomes after restart. For schema changes already shipped, use a forward recovery plan appropriate to the retained events and version history. Add a small deployment test that launches the migrator artifact and checks what the main service sees afterward.

##### P18. The event relay assumes a restricted publisher route

*Traced in source and the documented design. High severity if general authenticated callers can reach the relay.*

- **Problem**\
  The Element relay preserves the full event payload and producer metadata. It requires authenticated context and has no dedicated publisher-role or matching tenant check at that boundary. This contract assumes a restricted trusted-producer route. Bridge INFO logs also include whole request or event data. [Relay ingress and logging][element-event-log] · [Relay publication][element-bridge]
- **Cost**\
  If the relay is reachable by general authenticated callers, downstream components can receive producer and tenant metadata that was not authorized for the caller. Whole-payload logging also expands what the deployment retains.
- **Potential solution**\
  Enforce a verified publisher route. Where general authenticated callers can reach it, authorize publisher identity and tenant scope before preserving upstream metadata. Log IDs, types and outcomes, and verify the log output with a representative request.

#### Medium severity

##### P12. The Helm deployment and smoke-test contracts drift

*Traced in source.*

- **Problem**\
  The chart declares a migrator pull policy its template never uses, defaults its image to a mutable tag, and enables service account token automount. The workspace recipe builds and checks local images. Helm rendering and deployment policy sit outside it. The Helm smoke hook requests the main service root, while the starter composes module routes and `/api`. [Helm values](../element-service-example/content/chart/values.yaml#L17) · [Deployment template](../element-service-example/content/chart/templates/deployment.yaml#L25) · [Service verification recipe](../element-service-example/justfile#L14) · [Helm smoke hook](../element-service-example/content/chart/templates/tests/test-connection.yaml#L8) · [Registered endpoints][element-endpoints] · [OpenAPI route][open-api-route]
- **Cost**\
  A healthy deployment can fail the chart smoke test. Deployment policy can also differ from the rendered settings or the image that was actually verified.
- **Potential solution**\
  Render and lint the chart with supported dependencies. Point the smoke hook at a registered service route and verify the expected response. Wire the pull policy, use immutable deployable image references and disable unused credentials.

##### P20. CSV exports hold the whole report in memory

*Traced in source.*

- **Problem**\
  CSV retrieval pages through rows and then materializes the whole report as a collection, string and byte array. [Report generation][element-report] · [CSV serialization][element-csv]
- **Cost**\
  Paging the database bounds each query but still leaves peak service memory growing with the entire export. Concurrent large reports can compound the allocation and delay the first bytes.
- **Potential solution**\
  Stream rows to the response or enforce a measured upper bound. Check memory behavior and client cancellation with production-sized synthetic reports.

##### E01. The default service build bundles fast feedback and container verification

*Traced in source.*

- **Problem**\
  The Element and Modulith `just build` recipes run ordinary Gradle checks followed by Jib, the container-based suite and Trivy. Even ordinary `build` can require Docker for process or repository fixtures, as the Element task graph and test setup show. [Element recipe](../element-service-example/justfile#L14) · [Modulith recipe](../modulith-example/justfile#L14) · [Element process test][element-process]
- **Cost**\
  A small edit can require infrastructure startup and packaged verification. Developers without the daemon have difficulty discovering a supported, fast feedback path.
- **Potential solution**\
  Keep the full verification gate and document a separate narrow target for supported compile, unit or contract checks. Make the prerequisites and limitations of each stage explicit.

##### E05. OpenTelemetry span export is unwired in the sample starters

*Traced in source.*

- **Problem**\
  Both starters comment out exporter initialization. Each still declares an endpoint lens with `.required`, but the active startup paths reviewed never invoke it. Service health, Prometheus metrics and correlation logging are separate facilities. [Element starter][element-tracing] · [Modulith starter][modulith-tracing] · [Element endpoint definition][element-tracing-config] · [Modulith endpoint definition][modulith-tracing-config]
- **Cost**\
  An operator can supply an exporter URL and expect distributed spans, then find only logs and metrics when following work across HTTP and Pulsar. The observed gap is missing exporter wiring.
- **Potential solution**\
  Make span export an explicitly configured option with a startup contract, or remove the dormant setting until support lands. Verify an end-to-end trace where it is enabled and ordinary startup where it is disabled.

#### Low severity

##### E02. Image tuning is explicit but performance expectations are hard to find

*Traced in source.*

- **Problem**\
  The service Jib build supplies `MaxRAMPercentage`, GC and JVM diagnostic flags. The startup code constructs a pooled R2DBC client. The reviewed entry points do not state an example latency or memory budget for this workload. [Jib parameters](../element-service-example/content/service/starter/build.gradle.kts#L38) · [SQL client][element-sql]
- **Cost**\
  A template user sees the knobs but has little context to decide when an observed latency, memory or pool change is a regression.
- **Potential solution**\
  Record a reproducible baseline for representative queries, events and exports. Tie any tuning experiment to deployment limits and measured latency, allocation and pool behavior.

##### E03. Deep package paths can make logs and stack traces harder to scan

*Traced in source.*

- **Problem**\
  The template mirrors its architectural slice paths in module and package names. That improves source navigation and produces long fully qualified frames. [Module definitions](../element-service-example/settings.gradle.kts#L46) · [Requirements adapter][requirements-ops]
- **Cost**\
  Long names increase reading time in incident output, especially where logger names and stack frames are densely repeated.
- **Potential solution**\
  Start by abbreviating logger names in the human view. Keep full names available for search and shorten package paths only where recurring diagnostic friction justifies migration.

##### E04. Timeout diagnostics can miss which startup or test phase stalled

*Traced in source.*

- **Problem**\
  The services use a shared 30-second scenario timeout and a separate 20-second HTTP response timeout in the container suite. Element starts the broker and database in a separate before-all stage. Scenario timeouts and the HTTP response timeout still cover different work, and they need phase-specific diagnostics. [Element service spec][element-spec] · [Element container timeouts][element-container-timeouts] · [Modulith container timeouts][modulith-container-timeouts]
- **Cost**\
  A failure on a loaded machine can require a second run to distinguish late infrastructure readiness from a stalled handler or HTTP call.
- **Potential solution**\
  Measure readiness and scenario execution separately. Include the timed-out phase and relevant dependency state in the failure output.

### Workspace

The root Justfile and scripts own checkout orchestration, machine prerequisites, registry discovery and the run summaries. [Root Justfile](../justfile#L5) · [Workspace runner](../scripts/workspace.sh#L924)

#### High severity

##### W01. Bare `just` runs Git mutations

*Reproduced by dry-run.*

- **Problem**\
  In the root and five nested projects, bare `just` selects `push`, which stages all changes and can commit and push. In Gradle Plugins, Acme Schema Catalogue, Tools, Modulith Example and Element Service Example, it selects `reset-all`, which can discard tracked edits and delete untracked files. Both service worktrees already had local edits at the time of review. [Root default](../justfile#L12) · [Sample reset default](../element-service-example/justfile#L5) · [Sample push default](../swissknife/justfile#L5)
- **Cost**\
  A discovery command can discard uncommitted work or publish changes to the remote before they have been reviewed.
- **Potential solution**\
  Set an explicit read-only default in every Justfile, such as a recipe that lists commands. Assert that bare `just --dry-run` selects it at the root and in all enrolled checkouts.

##### W14. The explicit pull workflow commits dirty trees before pulling

*Traced in source.*

- **Problem**\
  `pull-workspace` enters each checkout, runs `git add -A` and commits a dirty tree as WIP before delegating to its pull recipe. The pull flow itself leaves remote publication to a separate push operation. The documented flow has no resume cursor. The README documents this WIP behavior. [Pull recipe](../justfile#L63) · [Resume policy](../justfile#L49) · [WIP commit](../scripts/workspace.sh#L546) · [Pull dispatch](../scripts/workspace.sh#L607) · [README](../README.md#L42)
- **Cost**\
  A routine pull can capture unrelated local edits in Git history. A conflict can leave earlier repos updated while later repos remain untouched, making manual resumption harder.
- **Potential solution**\
  Preflight all target worktrees and make automatic WIP capture opt-in. Report the last completed repo and step on failure so operators can resume deliberately.

##### W02. A child without a Justfile can pass

*Reproduced.*

- **Problem**\
  An existing child directory without a Justfile inherited the root `build` no-op through Just's parent search. The dispatcher reported that the child built successfully and exited zero. Other implicit recipe calls share this lookup behavior. The optional `publish` probe also hides Justfile parse diagnostics. Separate from dispatch, install detects `.git` directories only, which excludes linked worktrees. [Directory selection](../scripts/workspace.sh#L52) · [Recipe execution](../scripts/workspace.sh#L172) · [Recipe discovery](../scripts/workspace.sh#L602) · [Install](../scripts/workspace.sh#L994)
- **Cost**\
  A green workspace build can skip an entire project, and partial or linked checkouts can fail in ways that conceal the real cause.
- **Potential solution**\
  Preflight each checkout's Git root and local Justfile before machine or repo mutations. Pin both Justfile and working directory in dispatch. Require the declared producer recipes and surface lookup failures. Cover missing and malformed Justfiles, partial checkouts, linked worktrees, and the root's intentional no-ops with fixtures.

##### W03. License audit runs before its own dependencies are ready

*Runner prerequisite reproduced.*

- **Problem**\
  The first compact audit is for Gradle Plugins. It installs the Tools application before Swissknife publishes or Tools syncs its own catalog. In three disposable Tools checkouts, offline Gradle failed to resolve convention plugin 1.0.58 from an empty Maven Local. Seeding the convention artifacts got as far as `startScripts`, which failed to resolve `sollecitom.swissknife:logger-slf4j-adapter:1.0.81`. Seeding the pinned Swissknife runtime artifacts as well produced the executable. These controls exercised the runner installation task directly, with scheduling traced from the dispatcher. The warm-path readiness check verifies only that the executable still exists. [Runner bootstrap](../scripts/workspace.sh#L724) · [Repo order](../scripts/workspace.sh#L955) · [Runner dependencies](../tools/modules/license-audit/app/build.gradle.kts#L6) · [Tools catalog](../tools/gradle/libs.versions.toml#L4)
- **Cost**\
  Maintenance depends on pre-existing artifacts. A new checkout can stop before it reaches the producer that would make the runner installable. A warm run can use an older runner distribution.
- **Potential solution**\
  Make the runner independent of workspace publications, or give it a place in the dependency graph after its producers and before the audit phase. Install from the intended Tools revision before auditing. Test maintenance with an empty isolated Maven Local, then change a Tools dependency and verify the audit uses the rebuilt distribution.

##### W04. A failed image update can leave an unverified pin

*Reproduced.*

- **Problem**\
  The updater writes the candidate `dockerBaseImageParam` before resolving a fallback or running `update-all`. A missing fallback or failed update retained the candidate. Two failed builds retained the unverified fallback. A pinned-major failure restored all of the original `gradle.properties`, erasing an unrelated successful edit in the fixture. The EXIT handler discards the backup. An explicit update-only flow also stores a pin without verification. Rewriting through a temp file changed mode `0644` to `0600` in the fixture. A successful repo can also retain its own new pin if a later project fails. That is a workspace transaction scope decision, separate from cases where an individual pin never passed verification. [Property writer](../scripts/workspace.sh#L205) · [Candidate and fallback](../scripts/workspace.sh#L309) · [Build failure paths](../scripts/workspace.sh#L616) · [EXIT cleanup](../scripts/workspace.sh#L30)
- **Cost**\
  The next build can inherit an image digest that never passed verification. An attempted rollback can also erase a valid, unrelated configuration change.
- **Potential solution**\
  Resolve both references first. Pass the candidate or fallback to Gradle as an explicit override, then persist the verified digest. If using in-place writes, restore only the owned key, preserve permissions and skip unchanged bytes. Define update-only as a proposal or make its unverified state explicit. Test discovery failures, failed dependency update, both success paths, failure of both builds, interruption and unrelated edits.

##### W05. Rebuild can test stale internal versions

*Source plus recipe dry-runs.*

- **Problem**\
  Nine projects refresh internal pins in `build` and omit that step in `rebuild`. `build-workspace --no-cache` and `pull-workspace --no-cache` still publish upstream artifacts. `update-workspace --no-cache` normally syncs via `update-all` first. Acme omits `clean`. The service rebuild's second invocation adds `--rerun-tasks` but omits `--refresh-dependencies`. These commands share Maven Local and the Gradle user home. The documented clean-room guarantee is broader than the implementation. [Swissknife recipes](../swissknife/justfile#L11) · [Acme rebuild](../acme-schema-catalogue/justfile#L32) · [Service rebuild](../element-service-example/justfile#L34) · [README](../README.md#L62)
- **Cost**\
  A rebuild can report success against a previous producer version. The result then gives no evidence about the newly published dependency, even though the user asked for a clean verification pass.
- **Potential solution**\
  Resolve internal pins in both build profiles. Define what each profile refreshes or may reuse, then document those semantics. Use an isolated store for a true cold verification profile if needed. Publish a new test artifact and confirm both paths resolve it while the predecessor remains installed.

##### W06. Internal version sync accepts partial publication evidence

*Reproduced for a missing coordinate.*

- **Problem**\
  The catalog updater drops unresolved coordinates from a shared version ref. With two coordinates and publication evidence for only one, the fixture advanced both from `1.0.0` to `2.0.0`. A tracked version or Maven metadata entry is sufficient for candidate selection even when the artifact files are absent. Plugin marker lookups use the Gradle Plugins repo's version without confirming marker membership or presence. The updater also recognizes only a narrow TOML layout and field order. [Version group selection](../scripts/update-internal-catalog-versions.sh#L30) · [Tracked and local metadata lookup](../scripts/update-internal-catalog-versions.sh#L119)
- **Cost**\
  Consumers can advance a version ref for artifacts that are absent. That leaves catalogs in a state that resolves on well-populated developer machines and fails on others.
- **Potential solution**\
  Require every coordinate in a ref at the same candidate version in the store Gradle will use. Identify the missing coordinate and its source in the result. Use a TOML-aware parser, or enforce a declared grammar with tests. Cover partially published ref groups, missing marker and POM files, metadata-only versions, and supported formatting variants. Keep the sample-catalog and isolated Maven Local fixture as a tracked test, including the inconsistent-versions case and diagnostics that identify the producer.

#### Medium severity

##### W08. Tool and wrapper updates precede compatibility checks

*Wrapper no-op reproduced, other behavior traced.*

- **Problem**\
  The maintenance path can change Just, jq and the Temurin cask before checking runtime requirements or compiling anything. Holds apply to upgrades of installed packages. `check` requires Homebrew and Docker Buildx even when selected steps do not use the latter, with no check for Java or Docker daemon readiness. All ten active wrapper scripts plus `facts` have identical bytes. Each fetches the current version and checksum and calls the wrapper task before testing equality. An exact URL/digest match still invoked Gradle in a fixture. [Homebrew and holds](../scripts/ensure-workspace-requirements.sh#L39) · [Prerequisites](../scripts/ensure-workspace-requirements.sh#L102) · [Wrapper updater](../gradle-plugins/scripts/update-gradle.sh#L4)
- **Cost**\
  A toolchain upgrade can break an otherwise working checkout before project verification starts. Unchanged wrapper checks also pay for a Gradle invocation, and early prerequisite checks can block unrelated commands.
- **Potential solution**\
  Make machine upgrades independently selectable and define supported toolchain compatibility. Validate metadata and checksum responses with bounded timeouts, resolve them once per run, and return before Gradle on an exact match. Share the updater implementation and check generated launcher and wrapper files on changes. Exercise held, fresh-install, matching, incompatible and invalid metadata cases.

##### W09. Cleanup and updates share mutable state

*Traced in source.*

- **Problem**\
  Maven cleanup protects the current version plus versions within a count or age limit, while downstream catalogs may still need older versions. Cleanup occurs for each producer before later consumers build. Docker cleanup ranks IDs and later removes tags by name from the earlier listing. Concurrent maintenance also shares repo properties, Maven Local, the fixed update event path and the fixed `.trivyignore.tmp` name. [Maven retention](../scripts/cleanup-maven-local.sh#L88) · [Docker pruning](../scripts/cleanup-docker-images.sh#L65) · [Pipeline cleanup stage](../scripts/workspace.sh#L902) · [Event path](../scripts/workspace.sh#L315)
- **Cost**\
  Pruning can remove an artifact a later project still needs or delete a newly moved image reference. Simultaneous runs can overwrite each other's inputs and logs.
- **Potential solution**\
  Run pruning after verification, protect pins from the actual catalogs and recheck image IDs before deleting tags. Give mutating runs an explicit single-writer boundary and unique event paths. Add a cleanup preview and fixtures for old pinned versions, concurrent tag moves and interrupted cleanup.

##### W10. Build and update summaries can misstate the result

*Reproduced.*

- **Problem**\
  The build total only looks under root `build/test-results`. A child with a five-test subproject XML report printed `no tests`. The script subtracts console-parsed status counts from saved XML totals and labels the difference “up to date.” It lacks evidence for that label when reports are missing, cached, stale or from a suite outside the selected task graph. A child whose `updateSummary` returned 17 still produced “No dependencies were updated.” The Gradle task selects unstaged file changes then compares with HEAD, so staged-only changes can be missed and pre-existing edits can reappear. The root collects the summary before build, fallback and publication settle. [Update capture](../scripts/workspace.sh#L435) · [Test summary](../scripts/workspace.sh#L443) · [Recorded totals](../scripts/workspace.sh#L501) · [Gradle summary task][update-summary]
- **Cost**\
  Developers can mistake missing test evidence for an empty suite or a failed summary for a no-change update. That makes regressions and partial updates harder to detect.
- **Potential solution**\
  Record structured task outcomes and report files by repo, project and task. Distinguish executed, up-to-date, from-cache, skipped and missing evidence. Capture a before/after baseline for run-owned changes and report final accepted versions after publish. Test subprojects, retries, cache hits, staged and pre-existing edits, fallback and failed summary collection.

##### W11. Failure output disappears when it is most needed

*Traced in source.*

- **Problem**\
  Live logging keeps only the latest recipe file. EXIT removes logs and summaries, and the summary boxes print only after the entire loop completes. A failed update may already have modified dependency files, Homebrew tools or local artifacts. Gradle lock recovery detects one string in the console, retries the whole recipe and calls both `gradlew --stop` and a broad `pkill -f GradleDaemon`. [EXIT cleanup](../scripts/workspace.sh#L30) · [Daemon stop](../scripts/workspace.sh#L112) · [Logger and retry](../scripts/workspace.sh#L148) · [Completion boxes](../scripts/workspace.sh#L965)
- **Cost**\
  The logs needed to diagnose partial changes disappear on failure. Broad daemon termination can also interrupt another build.
- **Potential solution**\
  Retain bounded failure logs and emit a run receipt on every exit. Include repo, revision, stage, duration, exit status, retries and state changes. Scope retries to the actual build or Gradle user home and preserve the original exit code. Keep the live progress and add machine-readable output from the same events.

##### W12. The runner's interfaces rely on shell conventions

*Traced in source.*

- **Problem**\
  Root orchestration combines dispatch, Git, retries, registry calls, image state and summaries in a 1,037-line script. Stage names are duplicated between ranking and dispatch. Checkout names are duplicated in the Justfile and the license CLI. `execute` expands variadic recipe text into the shell before Bash validates it, and Swissknife sources a properties file as shell code. Several edits assume BSD `sed`. Live logging assumes the BSD `script` interface when that command exists. [Recipe arguments](../justfile#L72) · [Runner state](../scripts/workspace.sh#L4) · [Stage ranking](../scripts/workspace.sh#L784) · [BSD logging](../scripts/workspace.sh#L148) · [BSD file edits](../tools/scripts/update-gradle.sh#L22) · [Properties loading](../swissknife/scripts/update-container-versions.sh#L51)
- **Cost**\
  Adding a project, stage or automation caller requires coordinated edits in several places. Shell parsing and platform-specific tools make behavior harder to predict and test.
- **Potential solution**\
  Define one manifest for repo identity, stages and required recipes. Pass step tokens as arguments and properties as parsed data. Move image candidate selection and summary formatting into testable functions with explicit inputs. Keep the existing CLI and repo recipes while simplifying internals. Support macOS explicitly, or add a Linux shell compatibility test before promising that host. Add a checked-in orchestration fixture suite alongside the existing shell test, including failure midway through a sequenced run.

##### S10. Base-image discovery has unbounded and repeated registry calls

*Traced in source.*

- **Problem**\
  The base-image updater uses an authenticated registry list request with a large page size and no pagination contract or timeout. It can query the same repository repeatedly across projects and candidate/fallback selection. [Base-image lookup](../scripts/workspace.sh#L239)
- **Cost**\
  Repeated unbounded requests can delay maintenance across several repositories. A tag missed by the lookup can undermine the candidate or fallback choice.
- **Potential solution**\
  Use bounded, paginated lookups with explicit outcomes for no match, throttling and malformed data. Reuse results for the same repository within a run and test recorded responses for large registries and transient failures.

#### Low severity

##### W15. Repository scorecards can describe old tool versions

*Traced in source.*

- **Problem**\
  The Gradle Plugins improvement note still lists Gradle 9.8.0 and Kotlin 2.4.20, while the reviewed wrapper pins 9.9.3 and the catalog specifies Kotlin 2.5.0. [Scorecard](../gradle-plugins/IMPROVEMENTS.md#L7) · [Wrapper](../gradle-plugins/gradle/wrapper/gradle-wrapper.properties#L3) · [Catalog](../gradle-plugins/gradle/libs.versions.toml#L7)
- **Cost**\
  People can make compatibility and prioritization decisions from a scorecard that looks current but describes an earlier snapshot.
- **Potential solution**\
  Date manually authored scorecards. Derive volatile versions directly from source or link to the authoritative files instead of maintaining a parallel inventory.

##### W16. The daemon trade-off needs a new measured baseline

*Historical measurements. Current impact unmeasured.*

- **Problem**\
  The October notes compare a roughly 80-second no-change build with a roughly 25-second run using reusable Gradle daemons. They also record a sandboxed daemon that could not reach Docker when later reused. Kotlin compilation runs in-process in the documented setup. [Dated performance notes](../BUILD_IMPROVEMENTS.md#L3)
- **Cost**\
  The historical numbers can become an assumed savings or justification even after the environment and task graph change.
- **Potential solution**\
  Record when to revisit the choice and remeasure on supported hosts with Docker/cache isolation. Compare wall time, memory and failure recovery before changing daemon policy.

### Tools

The license-audit application and package-migrator domain/app occupy separate modules. The audit tests cover classification and cache/waiver behavior. The migration tests use filesystem fixtures. The license CLI puts policy, resolution, persistence and output in one 1,377-line source file, complicating independent contract tests. [Settings](../tools/settings.gradle.kts#L46) · [License CLI][license-cli]

The bootstrap ordering issue is W03 in Workspace. Within Tools, splitting the audit policy, metadata resolution, cache and CLI would make contract tests easier to isolate.

#### Medium severity

##### S05. The license audit checks a defined subset of the graph

*Traced in source.*

- **Problem**\
  The audit snapshots resolved JVM compile/runtime and conventional test classpaths. Custom service-test and scanner configurations, build-plugin-only dependencies and container OS packages are outside that selection. The SBOM path covers compile/runtime artifacts and emits a component inventory with cached POM license lookup. It does not emit dependency edges. The outer cache hashes build-file names and selected tool inputs, then Gradle uses per-project input files and aggregate child outputs. Neither layer observes all changes in effective artifacts, repository content, lock inputs or custom configuration. The documented stale cross-project input can preserve extra previous versions in the union. The present aggregate already declares the child snapshots as inputs and depends on their tasks. That wiring addresses the historical aggregate invalidation bug. [Snapshot selection](../scripts/cyclonedx-init.gradle#L114) · [SBOM selection](../scripts/cyclonedx-init.gradle#L265) · [Aggregate inputs](../scripts/cyclonedx-init.gradle#L307) · [Tool cache and input selection][license-cache] · [Known input gap](../README.md#L146)
- **Cost**\
  The audit can miss dependencies outside the selected configurations or retain stale results after resolution changes. The SBOM inventory cannot answer how dependency components are related.
- **Potential solution**\
  Define covered configuration families and report them with the result. Expand coverage deliberately where build, test tooling and runtime obligations differ. Base cache keys on the effective resolution and tool/policy versions, and make force mode force the necessary Gradle snapshot generation. Test a dependency added exclusively to a custom configuration, changed inputs from another project, and the same catalog with different effective artifacts. Retain a regression test that changes a subproject dependency and observes the updated aggregate.

##### S06. License auditing has several permissive input paths

*Traced in source.*

- **Problem**\
  DENY and UNKNOWN findings fail the CLI, review items remain visible, and waivers carry expiry, owner and reason. The snapshot loader accepts a missing or non-array components field as empty and skips non-object entries. Package overrides substitute declared licensing before normal POM resolution and include broad prefixes. The direct CLI defaults contain inactive entries and omit Quality Scorer. Named root audits pass explicit project names. The CLI discovers workspace root using the directory name `workspace`, which makes otherwise valid renamed checkouts fail that entry point. [CLI and exit policy][license-cli] · [Snapshot loader][license-snapshot] · [Classifier and overrides][license-classifier] · [Policy overrides](../policy/license-policy.yml#L100)
- **Cost**\
  Invalid input can look like a valid empty audit, broad overrides can hide licensing differences, and the direct CLI can misidentify or miss projects.
- **Potential solution**\
  Validate the snapshot schema and distinguish a verified empty graph from missing or inconsistent data. Give policy overrides narrowly evidenced scope and a review date. Pass workspace root and its project manifest explicitly to the runner. Test a missing components field, a valid empty snapshot, an expired waiver, override precedence and a renamed workspace checkout.

##### P07. Package migration can stop after changing sources

*Traced in source.*

- **Problem**\
  The migration rewrites content before doing its two filesystem moves. It opens every candidate file as text and performs moves without preflighting all destinations. Each query of `Directory.content` also materializes a full walk before exclusions. [Migration sequence and writes][package-migration] · [Directory walk][package-directory]
- **Cost**\
  A read or move failure can leave a project half-renamed. Repeated, eager traversal also increases memory use and work in large trees.
- **Potential solution**\
  Build and validate a migration plan before changing files. Prune excluded trees during enumeration, identify readable source formats, and check all collisions and permissions. Add a dry-run summary and define rollback or recovery for partial execution. Test collision, invalid encoding, repeated application and an interrupted move.

### Acme Schema Catalogue

Four resource libraries separate common Avro, common JSON Schema and the two service schema families. Parsed all 119 Avro and 58 JSON files as JSON. No tracked catalogue test suite was found. Consumer tests exercise selected contracts. [Settings](../acme-schema-catalogue/settings.gradle.kts#L47)

#### Medium severity

##### P08. The schema catalogue lacks a producer compatibility gate

*Source plus JSON syntax verification.*

- **Problem**\
  The four schema modules build and publish resources. The syntax pass established that the tracked files parse as JSON. It did not resolve Avro names and references, validate JSON Schema dialects, or check compatibility across versions. [Resource modules](../acme-schema-catalogue/settings.gradle.kts#L47) · [Catalogue build and publication](../acme-schema-catalogue/justfile#L32)
- **Cost**\
  A syntactically valid but incompatible schema can be published and fail only when a consumer loads or uses it.
- **Potential solution**\
  Validate each schema with the actual configured dialect and registry rules, resolve references, and check compatibility against the last published contract where compatibility is required. Add representative fixtures for a bad reference and an incompatible change. Keep consumer round-trip tests for behavior the catalogue cannot prove.

### Lattice

The core models commands, events, receipts, positions and freshness. An in-memory implementation sits behind the core, company modules own domain and SDK, and the usage tests exercise that SDK. One test intentionally pauses a projection and verifies a freshness-sensitive query. Durable adapters are design work. The README still describes the earlier stub-only shape and points to an obsolete workspace recipe. [Settings](../lattice/settings.gradle.kts#L46) · [Freshness test][lattice-freshness] · [README](../lattice/README.md#L5)

#### High severity

##### P01. Lattice can decide queued commands against old state

*Reproduced in a focused Kotlin run.*

- **Problem**\
  The aggregate loop appends an accepted event at the tail of the partition log and completes the receipt. It advances aggregate state only when it later reads that event from the stream. A second command already in the queue can be decided before the first effect is applied. [Decision loop][lattice-loop]
- **Cost**\
  Two successful commands can record results that do not reflect their per-key order. In the fixture, both increments reported 1 when the expected results were 1 and 2.
- **Potential solution**\
  Apply the aggregate's own committed event before deciding its next command, with a single ownership rule that prevents double application when replaying the log. Add a public SDK spec that queues both commands before the first decision finishes. Verify rejection, completion order and replay alongside the happy path.

##### P02. Lattice history and aggregate isolation break at partition boundaries

*Traced in source.*

- **Problem**\
  `history(key)` chooses a partition and filters only by position, so records for other keys in that partition can appear. Each registered aggregate consumes every domain event in its partition and uses unchecked event casts. The core supports multiple registrations, while different event classes can reach an unrelated aggregate worker. Current history tests cover position bounds for a single account. [History and storage][lattice-log] · [Registration][lattice-registration] · [Existing history tests][lattice-boundaries]
- **Cost**\
  History can include another key's records, and an unrelated event can reach an aggregate worker with the wrong type. The effect emerges when a partition contains more than one key or event type.
- **Potential solution**\
  Store routing key and ownership with the event and apply explicit event-type routing. Match the partition index API to the stream API and use a nonnegative partition function, including the minimum integer edge case. Test two keys on one partition, two aggregates with disjoint event types, and history bounds and empty results.

#### Medium severity

##### P03. Lattice receipt lifecycle and retention have no bounded contract

*Traced in source.*

- **Problem**\
  `pending` is keyed by command ID and inserts with replacement. A repeated ID can leave the first receipt unresolved. Worker cancellation in `stop()` does not complete independent pending deferreds. A worker failure has similar implications under the supervisor. The in-memory log stores entries both in a list and in unlimited SharedFlow replay. History snapshots that list under a monitor while writers use a coroutine mutex. [Receipt lifecycle][lattice-submit] · [Partition storage][lattice-log]
- **Cost**\
  Callers can wait indefinitely for a verdict after a duplicate ID, worker failure or shutdown. Growing replay retains duplicate in-memory history, and readers lack the same synchronization guarantee as writers.
- **Potential solution**\
  Define duplicate semantics and a stopped/failed outcome for outstanding receipts. Use one synchronization contract for snapshots and appends. Choose one replay source and add explicit lifecycle and retention constraints if the prototype will handle long-lived streams. Cover duplicate IDs, failed and cancelled workers, shutdown while awaiting, and concurrent appends/history.

### Examples

Two test-only modules demonstrate event/framework exercises and Pulsar messaging with Avro, protected fields and a real Testcontainers broker. The repo depends on Docker in the ordinary test task. It can prove integration behavior while keeping sample code out of a published API. [Settings](../examples/settings.gradle.kts#L46) · [Pulsar tests][examples-pulsar]

#### Low severity

##### P19. Messaging examples omit delivery and concurrency checks

*Traced in source.*

- **Problem**\
  The first Pulsar round-trip example compares only the received messages. A separate framework exercise synchronizes append but leaves concurrent stream and partition creation unguarded. [Pulsar receipt assertions][examples-pulsar] · [Exercise maps][example-streams]
- **Cost**\
  The round-trip check can pass after receiving fewer messages than expected. The framework example can also teach misleading assumptions about concurrent stream or partition creation.
- **Potential solution**\
  Assert the complete ordered message sequence. Document single-client use for the framework exercise, or synchronize and test concurrent creation if the example is meant to teach concurrency.

### Quality Scorer

Five modules separate scoring types, Kotlin model, lexical analysis, rules and CLI. Rules have explicit weights and scores. Integration fixtures cover grading and JSON. The offline harness consumes a custom runnable JAR. [Settings](../quality-scorer/settings.gradle.kts#L40) · [Artifact wiring](../quality-scorer/content/app/build.gradle.kts#L16)

#### Medium severity

##### P11. Quality Scorer's build does not exercise its delivery artifact

*Reproduced.*

- **Problem**\
  A Gradle dry-run of ordinary `build` selected `:app:jar`, `:app:test` and `:app:build` but omitted `:app:fatJar`. Explicit `test :app:fatJar` passed and produced a runnable JAR. Its clean fixture returned reward 1.0. CLI argument parsing pairs adjacent tokens and can silently ignore unknown or trailing flags. Coverage parsing accepts signed integer counters and adds them in an `Int`. Invalid totals can reach score validation or produce a plausible but wrong ratio. The lexical analyzer reads files in full and repeatedly counts each declaration's source prefix. Its proxy rules should carry that evidentiary limit when users act on a score. A focused run returned 0 with reward JSON after a trailing option without a value. A negative coverage count returned 1 with an uncaught validation exception. [Fat JAR](../quality-scorer/content/app/build.gradle.kts#L16) · [Build recipe](../quality-scorer/justfile#L11) · [CLI][scorer-main] · [Coverage counters][scorer-coverage] · [Analyzer][scorer-analysis]
- **Cost**\
  An ordinary green build does not exercise the distributable JAR. Bad input can look successful, surface as an uncaught exception, or produce an unreliable score.
- **Potential solution**\
  Add an artifact verification task that runs the packaged JAR without build-time dependencies. Parse options explicitly and reject incomplete, unknown or repeated options with a usage result. Validate nonnegative counters and calculate checked totals in a wider type. Precompute line offsets if profiling confirms the prefix cost. Test exit codes, coverage boundary values, and known lexical ambiguities at the public entry point.

## System architecture and entry points

The root repository owns orchestration, policy and documentation. Each project is a separate Git checkout, ignored by the root. Checkout order is an execution policy over independent Gradle builds. Version catalogs, Maven Local and `publication-state.properties` connect the builds. Each repo runs its complete requested sequence before the next repo starts. [Root Justfile](../justfile#L5) · [Root ignore rules](../.gitignore#L1) · [Pipeline loop](../scripts/workspace.sh#L924)

```mermaid
flowchart LR
    J["Root Justfile"] --> W["workspace.sh"]
    W --> R["One Justfile per checkout, in declared order"]
    R --> G["Gradle wrapper and build conventions"]
    G --> M["Producer publish → Maven Local + recorded hashes"]
    M --> C["Next checkout reads producer state and syncs catalog"]
    C --> R
    G --> I["Service image → container tests / Trivy"]
    W --> A["Tools license-audit distribution"]
    A --> L["Dependency snapshot + POMs + license policy"]
```

| Entry point | Steps per checkout and effects |
| --- | --- |
| `just build-workspace` | `build publish`. Nine project builds sync internal catalog pins before Gradle. Publication can change version/state files and write Maven Local. |
| `just pull-workspace` | `pull build publish cleanup`. Can commit existing edits as WIP before pulling. Prunes per-repo Maven Local versions and named Docker repositories. |
| `just update-workspace` | `update build publish license-audit-compact cleanup`. First ensures or upgrades machine tools. The repo update resolves image policy where configured, then updates internal pins, external catalog versions and the wrapper. Swissknife also updates test-tool images. |
| `--no-cache` on any named flow | Substitutes `rebuild` for `build`. W05 gives the recipe and cache differences. |
| `just execute …` | Validates supported names, duplicate stages and precedence. `build` and `rebuild` are mutually exclusive. |
| `just license-audit[-compact]` | Audits the listed projects. The root checkout is skipped. The first audit installs the runner in Tools. |
| `just install-workspace` / `reinstall-workspace` | Ensures prerequisites, clones missing repositories and builds. Reinstall removes the nested checkout directories first. |

[Recipe definitions](../justfile#L18) · [Pipeline validation](../scripts/workspace.sh#L784) · [Install and reinstall](../scripts/workspace.sh#L994)

The order is `workspace → gradle-plugins → acme-schema-catalogue → swissknife → pillar → lattice → tools → examples → modulith-example → element-service-example → quality-scorer`. The build dependencies are sparser. The catalogue and Swissknife consume the Gradle conventions. Pillar uses both libraries and the conventions. Lattice uses Swissknife and the conventions. Examples uses Pillar and Swissknife. The service examples use Pillar, Swissknife and the catalogue. Tools and Quality Scorer pin Swissknife. Tools also supplies a runner used before its own position. All five declared producers expose the exact `publish` recipe. Pillar also exposes the legacy `publish-libraries` alias. Dispatch probes for a recipe permissively, so the declared producer list does not enforce publication. [Declared order](../justfile#L5) · [Pillar catalog](../pillar/gradle/libs.versions.toml#L8) · [Lattice catalog](../lattice/gradle/libs.versions.toml#L1) · [Element catalog](../element-service-example/gradle/libs.versions.toml#L1) · [Pillar recipes](../pillar/justfile#L32) · [Publish dispatch](../scripts/workspace.sh#L696)

The current wrappers all pin Gradle `9.9.3-all` and the same distribution SHA-256. Gradle Plugins bootstraps its own conventions and uses separate publishing code under `buildSrc`. Reproducible archives and comparisons of JARs, POMs and Gradle module metadata support publication when a dependency changes with unchanged bytecode. Both services keep Jib, container verification and scanning in a separate Gradle invocation because Jib is configuration-cache incompatible in this setup. [Wrapper pin](../gradle-plugins/gradle/wrapper/gradle-wrapper.properties#L1) · [Bootstrap build](../gradle-plugins/build.gradle.kts#L8) · [Publication inputs][publish-inputs] · [Element build recipe](../element-service-example/justfile#L14)

Both services pin Gradle Plugins 1.0.58, Swissknife 1.0.81 and Pillar 1.0.57 at the reviewed revisions. Gradle Plugins defines the build and verification policy they run. Swissknife supplies generic infrastructure and verification libraries. Pillar adds the application-specific messaging, HTTP and identity policy. Fix a shared contract at its owner, then verify that both services resolve and use the new artifacts. [Modulith catalog](../modulith-example/gradle/libs.versions.toml#L5) · [Element catalog](../element-service-example/gradle/libs.versions.toml#L7)

The service build recipes run the ordinary Gradle build and then a separate image verification invocation. The ordinary build includes repository and process/in-process tests, so it can still depend on Docker for infrastructure. The separate invocation builds runnable images and requests the custom container and security source sets. Modulith has one service image scan. Element has both a service and a migrator image scan. The custom verification tasks are shared verification seams across the repos, which makes their actual output identity and cache semantics worth proving once through a fixture. [Modulith build recipe](../modulith-example/justfile#L14) · [Element build recipe](../element-service-example/justfile#L14) · [Element migrator scan](../element-service-example/content/migrator/postgres/security-scan/build.gradle.kts#L9)

## Shared verification strategy

The convention relocates XML for tests it configures into the repo root's report tree. W10 affects reports emitted outside that convention and the use of saved XML irrespective of location. Contract/specification modules are useful where multiple implementations run the same behavior tests. The project graph often separates domain, ports and adapters, but a module count alone says little about what the compiler enforces. Verify `api` versus `implementation` and keep cross-cutting models and test fixtures outside hot paths where they do not belong. [Test convention][test-convention] · [Architecture principles](../ENGINEERING_PRINCIPLES.md#L78)

For the workspace, the missing test layer is a small black-box orchestration suite using temporary checkouts and deterministic stand-ins for system commands. Keep network and Docker in a smaller integration lane. For Gradle, use functional tests to cover plugin IDs, publication and task/cache behavior under the same wrappers consumers use. At project level, continue layering fast domain and adapter specs under a few service journeys against real infrastructure. Test counts and source file counts measure inventory. Meaningful coverage is whether these failure and retry conditions reach assertions at the correct boundary.

## Performance and maintainability

- **Optimize the warm path from measurements.** The five producers can spend time evaluating publication even with unchanged outputs. Wrapper updates start Gradle even on an exact match. Service verification starts another Gradle invocation, and update adds registry queries and audit work. Record repo, stage, Gradle configuration time, execution time, task outcomes, and network/cache activity before changing concurrency. A fixed repo order helps reproducibility. Any future parallel batches need an actual dependency graph and isolated or serialized shared writes. [Publication entry point](../scripts/publish-if-changed.sh#L100) · [Wrapper updater](../gradle-plugins/scripts/update-gradle.sh#L8) · [Pipeline loop](../scripts/workspace.sh#L955)
- **Keep independently useful caches keyed on the right inputs.** Configuration cache is available in ordinary task graphs. Tasks that depend on live machine or Git state should say what state was checked. License audit limits Gradle workers and avoids repeated POM fetches, while the scanner shares a persistent DB cache. W07, S01 and S05 describe where cache identity is insufficient. Add cold, warm, and one-file-change measurements before adjusting long-lived daemons, worker ceilings or the store layout. [License snapshot flags](../scripts/run-generate-license-snapshot.sh#L10) · [Scanner cache][scanner-docker] · [Example Gradle settings](../swissknife/gradle.properties#L4)
- **Treat historical timings as leads.** The October 2026 notes report a warm build near 80 s dropping to around 25 s with a reusable daemon, plus a sandboxed-daemon/Docker reachability problem. The note also estimates savings from sharing brokers and records why an image-skip optimization was reverted. The November OpenAPI slowdown was traced to spec dereferencing, so there is no current measurement that calls for serializing Trivy and container tests. Establish a new baseline and compare wall time, CPU, peak memory and test isolation before carrying forward those estimates. [Build performance notes](../BUILD_IMPROVEMENTS.md#L3) · [Rejected optimization](../BUILD_IMPROVEMENTS.md#L42)
- **Keep boundaries explicit through the compiler and the build.** The producer/consumer arrangement creates a real dependency boundary. Within projects, typed settings, Gradle providers, internal implementations, explicit API surfaces and shared specs are stronger controls than naming conventions alone. Centralize the wrapper helper and workspace manifest first. Retain local composition where settings have different meaning. Older reports and nested READMEs can drift when commands and projects grow. Update the authoritative docs beside each behavioral fix. [Engineering principles](../ENGINEERING_PRINCIPLES.md#L78) · [Workspace context](../CONTEXT.md#L14) · [Prior library review](SWISSKNIFE_AND_PILLAR_REPORT.md)

## Verification record and source coverage

| Check | Result |
| --- | --- |
| Environment | macOS arm64, Just 1.59.0, Bash 5.3.20 on PATH, Temurin 27, 25 and 17 installed. |
| Just | All six default/flag combinations for the three named workspace flows expanded as documented. An unknown flag, duplicate step and reversed order failed. Exercised bare `just --dry-run` for all 11 Justfiles, and confirmed exact `publish` in each producer's recipe summary. |
| Shell | Parsed all 12 root shell scripts and 11 wrapper updaters. Compared wrapper updater hashes. Existing stale-acceptance fixture returned PASS. BSD `script` propagated an intentional child exit status. |
| Workspace fixtures | Reproduced parent Justfile inheritance, a missing subproject XML count, suppressed update-summary failure, and the candidate/fallback/property-mode paths described in W04. Test tools, Git, Docker and network actions were isolated or stubbed. |
| Helper fixtures | Reproduced partial version-ref advancement and the unchanged wrapper invoking Gradle. The compiled publication gate distinguished missing artifacts and did not distinguish changed installed bytes. |
| License-audit bootstrap | Offline Gradle 9.9.3 with isolated Maven Local failed on the convention marker with an empty store, failed on the Swissknife adapter with a conventions-only store, and installed the runner with both present. Cached external and Gradle compilation inputs were available in the seeded controls. |
| Priority-project contract fixtures | The minimum-version convention was compiled from source and applied in disposable Gradle 9.9.3 builds against fabricated Maven modules. Resolution and generated POM checks reproduced W13. The Pulsar 5.0.1 builder probe reproduced P16 without a broker. |
| Kotlin/schema | The small Lattice core/in-memory fixture compiled and ran from a temporary directory using cached Kotlin compiler/coroutines and JDK 27 targeting Java 25. Two same-key queued commands both produced state 1. Independently compiled and exercised Quality Scorer's Kotlin CLI, including the P11 failures. Parsed 177 tracked catalogue schemas as JSON. |
| Project tests | All 33 existing Quality Scorer tests and all 18 Tools tests passed using Kotlin 2.5.0 targeting Java 25 and standalone JUnit 6.1.3 in disposable directories outside Gradle. Tools also passed all 18 tests under offline Gradle 9.9.3 in a disposable checkout, with caches and daemon disabled and four workers. A subsequent offline Gradle 9.9.3 run of Quality Scorer passed all 33 tests and built `fatJar` when explicitly requested. It took 154 s and the JAR passed the clean-fixture CLI smoke check. All 10 checked-in Gradle Plugins tests passed via standalone JUnit 6.1.3 after compiling their source with Kotlin 2.4.21 targeting Java 25. The full Gradle Plugins `test validatePlugins` invocation compiled both plugin modules but reached its 260 s bound during base test compilation. |
| Current service task graph | Modulith’s offline image-verification dry-run selected the service Jib build, `containerBasedServiceTest` and `securityScan` in 200 tasks. Its separate cold ordinary `build --dry-run` reached the 210 s bound. Element’s ordinary dry-run, including the existing worktree edits, selected the process-based suite and omitted the custom container, scan and Helm tasks. Its explicit image-verification dry-run selected both Jib images, the service container suite, and a separate scan for each image, with 303 tasks and no Helm task. Gradle dry-runs establish task selection only. |
| Earlier service reports | The 9 December XML in the workspace recorded 12 container tests and one scan for Modulith, and 17 container tests and two scans for Element. All reported zero failures or skips. These files lack run/revision linkage to the reviewed working trees. |
| Coverage limits | Full workspace Gradle suites, end-to-end cold-store maintenance, Helm rendering, live security and license gates, Linux execution and fresh performance measurements are unverified. Source findings state the conditions they require. The review samples code within the projects and does not exhaustively inspect every library module. |

| Checkout | Revision observed | Worktree at review |
| --- | --- | --- |
| workspace | `ed09abcf1510` | Clean before the audit file |
| gradle-plugins | `bc51ce617a34` | Clean |
| acme-schema-catalogue | `7eee750d54c8` | Clean |
| swissknife | `375fa28ca9bd` | Clean |
| pillar | `426041c4e442` | Clean |
| lattice | `f5c8007cb96e` | Clean |
| tools | `29ed631190cb` | Clean |
| examples | `141abe9f7220` | Clean |
| modulith-example | `ba8b2bf2223d` | Existing payment module spec edit |
| element-service-example | `0c27938f26ed` | Existing outputs manager and HTTP bridge changes, settings/doc edits and untracked bridge tests |
| quality-scorer | `fc00a699c872` | Clean |

Implementation and executable checks took precedence over design notes. The sources include the declared recipes, scripts, catalogs, Gradle convention and subproject definitions, policies, application and adapter code, and representative tests. Prior workspace reports and the update plan supplied historical context. Some describe obsolete module structures, cache behavior or proposed work. No tracked CI workflow, artifact lockfile or verification metadata was found in the reviewed repositories. Automation defined outside these checkouts was outside the evidence collected. [Update plan](../UPDATE_WORKSPACE_PLAN.md) · [Earlier Gradle report](GRADLE_AND_KOTLIN_REPORT.md) · [Engineering principles](../ENGINEERING_PRINCIPLES.md)

## Where the reports disagreed

| Claim to reconcile | What the current source or fixture establishes |
| --- | --- |
| Pull publishes unfinished work | `pull-workspace` creates local WIP commits and delegates to `pull`. Remote publication is a separate push operation. Separately, bare `just` can default to `push` or `reset-all`. See W01 and W14. |
| A successful image build always leaves a fully verified workspace pin | W04 covers images persisted before their own verification and failure paths that leave the candidate or fallback behind. A later failure in another repo leaves earlier successful repo updates committed to disk. Whether to require one workspace-wide transaction is a separate design decision. |
| License aggregation still omits child task outputs | The current aggregate explicitly depends on the child snapshots and declares their files as inputs. S05 retains the documented history and addresses current scope and cache coverage. |
| All images must agree before an exception is removed | The current reaper compares the reports it finds. It does not establish that every expected report exists and is fresh. See S01. |
| A missing OpenTelemetry URL prevents startup | The declaration uses `.required`, but the active starters reviewed do not read that lens. Span export remains unwired. See E05 and P22. |
| Element lacks container JVM tuning | Both service starters set `MaxRAMPercentage`, GC and diagnostic flags. E02 addresses a reproducible performance budget. |
| Pulsar’s 30-second timeouts govern payment processing | The Pulsar values are client defaults followed by configuration loading. The payment endpoint has a separate 10-second processing timeout in the reviewed constructor. See P06 and P16. |
| Modulith demonstrates completed account posting and query behavior | It wires payment and deposit endpoints. The account processor is unwired, the payment response is partly simulated, and transaction-history and balance queries remain pending. See P06. |
| A BOM would provide the first shared Swissknife version declaration | The consumer catalogs already use a shared version reference for many Swissknife aliases. A BOM could publish alignment metadata, but it would not remove the need to publish and verify changed producers. |
| Swissknife and Element coverage can be ranked by test-to-source ratios | Both have tracked adapter or module specifications, as well as broad service fixtures. The useful gaps are the behaviors those checks do not establish, such as retry after side effects, concurrent writes and upgrades. The synthesis keeps those gaps instead of drawing severity from line ratios. |
| Daemon and shared-container savings are current measurements | The daemon comparison is historical. Shared-container savings are estimates in the dated notes. See G06 and W16. |

## Investigation finding crosswalk

The combined report keeps the build audit’s 43 finding IDs. The rows below show where each numbered finding from the investigation is represented.

| Investigation IDs | Combined findings |
| --- | --- |
| W-H1, W-H2, W-M1–W-M3, W-L1–W-L2 | W01/W14, W02, W04, W06/W07, S05, W12, W10 |
| G-H1, G-M1–G-M3, G-L1–G-L2 | G01, W13, G02, G03, G04, G05 |
| S-M1–S-M2, S-L1–S-L3 | Swissknife test strategy, S11, S12, version alignment in Swissknife context, S11 |
| P-M1–P-M4, P-L1–P-L3 | P21 for tenant, customer and actor support, P05 for cache policy, then P21, P22 and P23 |
| M-M1–M-M2, M-L1–M-L3 | M01, P16, M02, P06, M03 |
| E-M1–E-M3, E-L1–E-L2 | P04/P14/P15 for specific coverage, E01, E02, E03, E04 |
| X-H1, X-M1–X-M4, X-L1–X-L3 | E05, G06, W06/W07/S09, W06/W12/G01, W16, S01, S09, W15 |

[publish-inputs]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationStateRegistration.kt#L8
[publish-gate]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGate.kt#L67
[update-summary]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/update/UpdateSummaryTask.kt#L23
[scan-convention]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/security/scan/SecurityScanConvention.kt#L37
[scan-assertions]: ../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/DockerImageSecurityAssertions.kt#L39
[scanner-parse]: ../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/TrivyImageScanner.kt#L143
[scanner-docker]: ../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/TrivyImageScanner.kt#L101
[repo-config]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/RepositoryConfiguration.kt#L71
[license-cache]: ../tools/modules/license-audit/app/src/main/kotlin/sollecitom/tools/license_audit/app/LicenseAudit.kt#L115
[license-cli]: ../tools/modules/license-audit/app/src/main/kotlin/sollecitom/tools/license_audit/app/LicenseAudit.kt#L40
[license-snapshot]: ../tools/modules/license-audit/app/src/main/kotlin/sollecitom/tools/license_audit/app/LicenseAudit.kt#L224
[license-classifier]: ../tools/modules/license-audit/app/src/main/kotlin/sollecitom/tools/license_audit/app/LicenseAudit.kt#L308
[lattice-freshness]: ../lattice/modules/usage-example/src/test/kotlin/sollecitom/lattice/usage/ClientRoundTripTests.kt#L68
[test-convention]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/test/TestTaskConventions.kt#L18
[examples-pulsar]: ../examples/modules/pulsar/messaging/src/test/kotlin/sollecitom/examples/pulsar/messaging/PulsarMessagingTests.kt#L63
[modulith-service]: ../modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Service.kt#L49
[modulith-payment]: ../modulith-example/content/modules/payment-command-endpoint/module/implementation/src/main/kotlin/sollecitom/services/modulith_example/modules/payment_command_endpoint/module/implementation/PaymentCommandEndpointModule.kt#L28
[element-service]: ../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt#L55
[element-spec]: ../element-service-example/content/service/test/specification/src/main/kotlin/sollecitom/services/example/service/test/specification/ServiceTestSpecification.kt#L27
[element-process]: ../element-service-example/content/service/test/process-based/src/test/kotlin/sollecitom/services/example/service/test/process/ProcessBasedServiceTests.kt#L39
[lattice-loop]: ../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L173
[lattice-log]: ../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L215
[lattice-registration]: ../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L28
[lattice-boundaries]: ../lattice/modules/usage-example/src/test/kotlin/sollecitom/lattice/usage/BoundaryConditionTests.kt#L34
[lattice-submit]: ../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L132
[event-retry]: ../pillar/modules/messaging/domain/src/main/kotlin/sollecitom/libs/pillar/messaging/domain/event/processing/MessagingEventProcessor.kt#L42
[element-output]: ../element-service-example/content/modules/compliance-plan-outputs-manager/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/application/model/ApplicationImplementation.kt#L118
[element-viewer]: ../element-service-example/content/modules/compliance-plans-viewer/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/application/model/ApplicationImplementation.kt#L42
[element-bridge]: ../element-service-example/content/modules/http-event-bridge/application/model/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/application/model/ApplicationImplementation.kt#L29
[element-upsert]: ../element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/PostgresCompliancePlansRepository.kt#L95
[gateway-cache]: ../pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayInvocationContextFilter.kt#L74
[standard-filter]: ../pillar/modules/web/api/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/utils/filters/StandardHttpFilter.kt#L25
[element-event-log]: ../element-service-example/content/modules/http-event-bridge/adapters/driving/http/endpoint/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driving/http/endpoint/compliance_plan/CompliancePlanEventEndpoint.kt#L23
[modulith-account]: ../modulith-example/content/modules/account-event-processor/application/model/src/main/kotlin/sollecitom/services/modulith_example/modules/account_event_processor/application/model/Application.kt#L22
[package-migration]: ../tools/modules/package-migrator/domain/src/main/kotlin/sollecitom/tools/package_migrator/domain/StaticPackageMigration.kt#L18
[package-directory]: ../tools/modules/package-migrator/domain/src/main/kotlin/sollecitom/tools/package_migrator/domain/Directory.kt#L17
[image-fingerprint]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/jib/WriteJibImageFingerprintTask.kt#L17
[image-platform]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/jib/JibDockerBuildConvention.kt#L170
[flow-chunk]: ../swissknife/modules/kotlin/extensions/src/main/kotlin/sollecitom/libs/swissknife/kotlin/extensions/flows/FlowChunkingExtensions.kt#L13
[example-streams]: ../examples/modules/exercises/event-framework/src/test/kotlin/sollecitom/examples/exercises/event_framework/EventFrameworkExampleTests.kt#L75
[scorer-main]: ../quality-scorer/content/app/src/main/kotlin/sollecitom/quality/scorer/app/Main.kt#L12
[scorer-coverage]: ../quality-scorer/content/kotlin/analysis/src/main/kotlin/sollecitom/quality/scorer/analysis/KoverCoverageParser.kt#L18
[scorer-analysis]: ../quality-scorer/content/kotlin/analysis/src/main/kotlin/sollecitom/quality/scorer/analysis/HeuristicKotlinAnalyzer.kt#L15
[element-report]: ../element-service-example/content/modules/compliance-plan-outputs-manager/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/application/model/ApplicationImplementation.kt#L109
[element-csv]: ../element-service-example/content/modules/compliance-plan-outputs-manager/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/application/model/report/csv/CSVFormat.kt#L7
[scan-arguments]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/security/scan/SecurityScanConvention.kt#L119
[scan-spec]: ../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/ImageSecurityScanTestSpecification.kt#L9
[modulith-container]: ../modulith-example/content/service/test/containerized/src/containerBasedServiceTest/kotlin/sollecitom/services/modulith_example/service/test/containerized/ModulithExampleServiceContainer.kt#L44
[element-container]: ../element-service-example/content/service/test/container-based/src/containerBasedServiceTest/kotlin/sollecitom/services/example/service/test/container/ElementExampleContainer.kt#L46
[container-test-convention]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/container/test/ContainerBasedServiceTestConvention.kt#L24
[event-handler]: ../pillar/modules/messaging/domain/src/main/kotlin/sollecitom/libs/pillar/messaging/domain/event/processing/EventHandler.kt#L20
[event-version-test]: ../pillar/modules/messaging/domain/src/test/kotlin/sollecitom/libs/pillar/messaging/domain/event/processing/MessagingEventProcessorTests.kt#L295
[requirements-ops]: ../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/operations/RequirementsOperations.kt#L69
[requirements-refresh]: ../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/operations/RequirementsOperations.kt#L84
[pulsar-settings]: ../swissknife/modules/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/PulsarClientSettings.kt#L6
[environment-values]: ../swissknife/modules/configuration/utils/src/main/kotlin/sollecitom/libs/swissknife/configuration/utils/EnvironmentExtensions.kt#L28
[modulith-pulsar]: ../modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Service.kt#L99
[element-pulsar]: ../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt#L115
[kotlin-library]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/KotlinLibraryConventions.kt#L21
[consumer-subscription]: ../swissknife/modules/pulsar/avro/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/avro/utils/AvroPulsarClientUtils.kt#L19
[consumer-defaults]: ../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/configuration/DefaultPulsarConsumerCustomization.kt#L8
[element-endpoints]: ../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt#L98
[open-api-route]: ../swissknife/modules/web/openapi/utils/src/main/kotlin/sollecitom/libs/swissknife/web/openapi/utils/OpenApiEndpoint.kt#L19
[pillar-context-fork]: ../pillar/modules/messaging/domain/src/main/kotlin/sollecitom/libs/pillar/messaging/domain/message/ReceivedMessage.kt#L30
[composite-event]: ../swissknife/modules/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/event/processing/CompositeEventProcessingUtils.kt#L8
[pulsar-value]: ../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/PulsarReceivedMessage.kt#L13
[avro-decode]: ../swissknife/modules/pulsar/avro/serialization/src/main/kotlin/sollecitom/libs/swissknife/pulsar/avro/serialization/PulsarSchemas.kt#L38
[version-floor]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersionConventions.kt#L14
[minimum-version]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersion.kt#L8
[maven-publication]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/MavenPublishConvention.kt#L36
[github-repository]: ../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/RepositoryConfiguration.kt#L26
[example-schema-const]: ../swissknife/modules/openapi/checking/checker/src/main/kotlin/sollecitom/libs/swissknife/openapi/checking/checker/rules/ExamplesSchemaComplianceRule.kt#L133
[response-schema-const]: ../swissknife/modules/openapi/validation/http4k/validator/src/main/kotlin/sollecitom/libs/swissknife/openapi/validation/http4k/validator/validators/ResponseJsonBodyValidator.kt#L53
[gateway-identity]: ../pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayInvocationContextFilter.kt#L138
[gateway-context]: ../pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayInvocationContextFilter.kt#L65
[tracing-rules]: ../pillar/modules/open-api/rules/src/main/kotlin/sollecitom/libs/pillar/openapi/rules/AcmeTracingHeadersOpenApiRules.kt#L7
[acme-api-rules]: ../pillar/modules/open-api/rules/src/main/kotlin/sollecitom/libs/pillar/openapi/rules/AcmeOpenApiRules.kt#L74
[modulith-lifecycle]: ../modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Service.kt#L61
[element-lifecycle]: ../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt#L67
[modulith-entry]: ../modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Starter.kt#L10
[element-entry]: ../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Starter.kt#L10
[element-sql]: ../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt#L107
[element-container-timeouts]: ../element-service-example/content/service/test/container-based/src/containerBasedServiceTest/kotlin/sollecitom/services/example/service/test/container/ContainerBasedServiceTests.kt#L36
[modulith-container-timeouts]: ../modulith-example/content/service/test/containerized/src/containerBasedServiceTest/kotlin/sollecitom/services/modulith_example/service/test/containerized/ContainerizedServiceTests.kt#L34
[element-tracing]: ../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt#L55
[modulith-tracing]: ../modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Service.kt#L49
[element-tracing-config]: ../element-service-example/content/configuration/src/main/kotlin/sollecitom/services/example/configuration/ServiceProperties.kt#L29
[modulith-tracing-config]: ../modulith-example/content/configuration/src/main/kotlin/sollecitom/services/modulith_example/configuration/ServiceProperties.kt#L20
[payment-timeout]: ../modulith-example/content/modules/payment-command-endpoint/adapters/driving/http/endpoint/src/main/kotlin/sollecitom/services/modulith_example/modules/payment_command_endpoint/adapters/driving/http/endpoint/SendPaymentCommandEndpoint.kt#L22
[compliance-rules]: ../swissknife/modules/compliance-checker/domain/src/main/kotlin/sollecitom/libs/swissknife/compliance/checker/domain/ComplianceRuleSet.kt#L1
[pulsar-adapter-tests]: ../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarMessagingTests.kt#L48
[topic-serde]: ../pillar/modules/messaging/avro/src/main/kotlin/sollecitom/libs/pillar/messaging/avro/TopicAndSerde.kt#L1
[publication-gate-tests]: ../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGateTests.kt#L1
[minimum-version-tests]: ../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersionTests.kt#L1
