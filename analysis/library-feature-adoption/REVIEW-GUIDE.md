# Review record: what the library adoption work did, and why

> **In short.** From 27 to 31 December 2026 every repository in the workspace moved off the libraries the owner asked
> to replace, and onto the current patterns of the libraries we keep, with every behaviour kept unless the change was
> strictly better. This record says, for each change, what was done and why, and what was considered and deliberately
> not done, with the reason. Read “Review first” for the code where a mistake would cost most, then “Tests to review”.
> Open items are not part of the record: they live in [backlog-parked.md](../backlog-parked.md), and weak tests in
> [backlog-weak-tests.md](../backlog-weak-tests.md).
>
> Last updated 31 December 2026, 19:13 UTC, from `main` of every repository, the plan ([README.md](README.md)) and the
> change list ([CHANGES.md](CHANGES.md), which has the code examples, before and after). Where the plan and the code
> disagree, this record follows the code and says so.

## What was done

The owner’s mandate was to switch the libraries in groups 1 and 2, and to use the up-to-date patterns of the libraries
we keep, keeping every behaviour unless the change was strictly better.

1. **Library switches.** Liquibase became Flyway. R2DBC, Spring and Reactor became JDBC with HikariCP on virtual
   threads. The Pulsar client moved from v4 to v5, on native scalable topics. Guava, semver4j and git-version left our
   own code and builds. The hand-written SBOM script became the CycloneDX Gradle plugin. Bouncy Castle stayed.
2. **Current patterns of the libraries we keep.** Strict JSON at trust boundaries, one request-body limit, the time
   zone from the caller, the OpenAPI validator’s own 3.1 checks, and JDK 25 images.
3. **One failure policy.** Every broad catch goes through it, and a build check keeps it so (J1 to J10).
4. **Security and robustness fixes.** Typed `problem+json` refusals, a halt on fatal failures while serving, caps on
   recursive readers, YAML in its own module, a JWT clock, and a seven-day minimum release age for updates.
5. **The owner’s review rounds.** Batch K made schema validation’s nesting depth a parameter (32 by default) and set
   pillar’s consumer factories back to starting a new subscription from the latest message. Batch L removed the
   User-Agent analysis gate, kept its caps, built the analyser at start-up again, and made the processor’s retry tests
   assert what the message’s source is told.
6. **Since batch L.** Every workspace build and update ends with a deduplicated warnings summary, and coroutine tests
   have one shape: plain JUnit `suspend fun` tests, with `runTest` only where virtual time matters.

Final versions: gradle-plugins 1.0.72, swissknife 1.0.115, pillar 1.0.78, acme-schema-catalogue 1.0.23 and lattice
1.0.46. modulith-example, element-service-example and examples build on swissknife 1.0.115 and pillar 1.0.78. lattice
and tools stay on swissknife 1.0.105, since nothing after it touches them; facts is on swissknife 1.0.112 (“Considered
and not done, across the work”, item 8). Every repository uses gradle-plugins 1.0.72.

## Review first

Ranked by what a mistake would cost: concurrency and message loss first, then failure handling, SQL transactions,
build logic that changes what the images hold, and licence policy.

1. swissknife: [PulsarStreamMessageConsumer.kt](../../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/PulsarStreamMessageConsumer.kt)
   1. What: new. The ordered consumer over one v5 Stream consumer per topic: a pump per topic, decoding on the
      receiving side, one in-flight message that survives a cancelled `receive()`, held skips, exact-repeat dedup,
      and closing itself (so `receive()` throws) when any of its coroutines fails.
   2. Why first: every event every service consumes passes through it, it runs on Pulsar’s threads and the caller’s at
      once, and a mistake here acknowledges a message that was never handled.
2. swissknife: [TopicAcknowledgements.kt](../../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/TopicAcknowledgements.kt)
   1. What: new. Builds each acknowledgement vector from what the consumer handed over, instead of using v5’s own
      vector, and holds a skip until acknowledging it can’t cover a message still being handled.
   2. Why: this is the line between “cumulative acknowledgement” and silent message loss (v5’s vector can name a
      message of another segment that is still queued).
3. swissknife: [PulsarDecodeFailure.kt](../../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodeFailure.kt)
   and [DecodeRow.kt](../../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/DecodeRow.kt)
   1. What: new. The table of exact exception classes that decide skip (acknowledge and log) or retry in place.
   2. Why: a wrong row turns a transient failure into a dropped message. It matches Pulsar’s and Avro’s exception
      shapes, Guava’s included, so it has to be re-read on every Pulsar or Avro upgrade.
4. pillar: [MessagingEventProcessor.kt](../../pillar/modules/messaging/implementation/src/main/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessor.kt)
   1. What: a missing or unsupported event type now retries in place instead of halting; each attempt runs under the
      failure policy, so a fatal failure halts; the last resort halts even during a stop (J5); retries are reported
      to the message’s source.
   2. Why: it decides, for every message of every service, between retrying for ever and halting the process.
5. swissknife: [ConsumerInternals.kt](../../swissknife/modules/pulsar/messaging/internals/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/internals/ConsumerInternals.kt)
   and [AssignmentInternals.kt](../../swissknife/modules/pulsar/messaging/internals/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/internals/AssignmentInternals.kt)
   1. What: new. The one module that reaches v5 internals by reflection: the receive queue’s size, the acknowledgement
      vector, message positions and the assignment listener (installed as a proxy). Each call returns
      `Reached.Applied` or `Reached.Refused`; everything but the broker-entry index fails closed.
   2. Why: a Pulsar patch release can move any of it; the no-broker contract test in each starter is what catches it.
6. swissknife: [PartitionAssignments.kt](../../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/PartitionAssignments.kt)
   1. What: new. The partition-assignment-aware consumer’s bookkeeping: assigned and unassigned events per segment,
      under one lock shared with `stop()`.
   2. Why: the most intricate locking in the change. No caller outside swissknife uses it today, so it ranks below
      the ordered consumer.
7. swissknife: [PulsarMessageProducer.kt](../../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarMessageProducer.kt),
   [SizeLimitedSchema.kt](../../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/SizeLimitedSchema.kt)
   and [PulsarPublishingFailures.kt](../../swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPublishingFailures.kt)
   1. What: chunking off (it was on), a value over the message size limit refused before sending, a full memory
      limit failing at once, and failures typed as `Refused` or `Unavailable`.
   2. Why: a value above the limit (5 MiB by default) is now refused where v4 chunked it, and element’s notifier now
      reports only an unavailable Pulsar as a downstream outage.
8. pillar: [AvroPulsarClientUtils.kt](../../pillar/modules/messaging/pulsar/avro/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/AvroPulsarClientUtils.kt)
   and [JsonPulsarClientUtils.kt](../../pillar/modules/messaging/pulsar/json/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/json/JsonPulsarClientUtils.kt),
   with [EventConsumerCustomization.kt](../../pillar/modules/messaging/pulsar/conventions/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/conventions/EventConsumerCustomization.kt)
   1. What: pillar’s factories, called without a customiser, apply swissknife’s producer customisations instead of
      Pulsar’s own (pillar `513124d`), and `eventConsumerCustomization()` to consumers: swissknife’s consumer
      customisations with a new subscription starting from the latest message (batch K, `7f200cb`). `513124d` had
      also moved consumers onto swissknife’s earliest start, which the owner hadn’t asked for; batch K set the latest
      start back, explicitly, as the owner asked.
   2. Why: a behaviour change for any caller relying on the old default: producers stop batching and compress with
      ZLIB (owner approved). A new subscription made by pillar’s factories starts from the latest message, as before
      the migration. Both services pass swissknife’s `defaultConsumerCustomization()` themselves, which starts from the
      earliest message, so their consumers do too; the owner will set their start position
      ([backlog-parked.md](../backlog-parked.md), “Where the services’ consumers start”).
9. swissknife: [CatchingFailures.kt](../../swissknife/modules/kotlin/failure-policy/src/main/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/CatchingFailures.kt),
   [FatalFailures.kt](../../swissknife/modules/kotlin/failure-policy/src/main/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/FatalFailures.kt),
   [RethrowingAfter.kt](../../swissknife/modules/kotlin/failure-policy/src/main/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/RethrowingAfter.kt)
   and [CatchingEverything.kt](../../swissknife/modules/kotlin/failure-policy/src/main/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/CatchingEverything.kt)
   1. What: new module. `catchingFailures`, `suspendCatchingFailures`, `suspendCatchingEverything`, `rethrowingAfter`,
      `suspendRethrowingAfter` (J10), and what counts as fatal, including inside JDK transport wrappers.
   2. Why: every broad catch in the workspace now goes through these; a mistake in what counts as fatal or as the
      caller’s cancellation either swallows a fatal error or turns a cancellation into a failure everywhere.
10. swissknife: [ProcessHalter.kt](../../swissknife/modules/core/domain/src/main/kotlin/sollecitom/libs/swissknife/core/domain/lifecycle/ProcessHalter.kt)
    and [HaltingState.kt](../../swissknife/modules/core/domain/src/main/kotlin/sollecitom/libs/swissknife/core/domain/lifecycle/HaltingState.kt)
    1. What: one halter per process; the first halt wins; a deadline thread forces the stop whatever fails (logging
       included).
    2. Why: K6, the processor and the starters all rely on a halt that can’t block.
11. swissknife: [FatalFailureHaltingHandler.kt](../../swissknife/modules/web/api/utils/src/main/kotlin/sollecitom/libs/swissknife/web/api/utils/api/FatalFailureHaltingHandler.kt)
    and [ProblemJsonErrorHandler.kt](../../swissknife/modules/web/api/utils/src/main/kotlin/sollecitom/libs/swissknife/web/api/utils/api/ProblemJsonErrorHandler.kt)
    1. What: new. The outermost Jetty handler hands any fatal failure to the halter; Jetty’s own error page is
       replaced by the fixed `http.server-failed` problem body.
    2. Why: before, a `StackOverflowError` or `NoClassDefFoundError` left a process serving some requests and failing
       others while reporting ready; now it halts, so every recursive reader of request input had to be capped first.
12. element-service-example: [Service.kt](../../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt)
    and [Starter.kt](../../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Starter.kt)
    (modulith-example’s twins: [Service.kt](../../modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Service.kt)
    and [Starter.kt](../../modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Starter.kt))
    1. What: start-up order (driven adapters ready, modules started, then each module’s readiness checks, then HTTP),
       the process’s one halter passed everywhere, a failed start halts, `main` returns `Unit`.
    2. Why: this is the shape every service copies; the landing found `main` returning a `Result`, which stopped the
       image from starting.
13. swissknife: [ReadinessProbes.kt](../../swissknife/modules/readiness/domain/src/main/kotlin/sollecitom/libs/swissknife/readiness/domain/ReadinessProbes.kt)
    and [ServiceModule.kt](../../swissknife/modules/service/domain/src/main/kotlin/sollecitom/libs/swissknife/service/domain/ServiceModule.kt)
    1. What: readiness checks run under the failure policy; `ServiceModule.readinessChecks` lets a module offer its
       consumers; a consumer fails readiness only for what no retry fixes.
    2. Why: decides when an instance is taken out of service, and why a consumer stuck on a busy segment stays ready.
14. swissknife: [PooledSqlClient.kt](../../swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/PooledSqlClient.kt)
    1. What: new. The coroutine SQL client over HikariCP: one-hop calls owning their connection, the pool warm-up,
       nested transactions joining the outer one, rollback through `suspendRethrowingAfter` (J10).
    2. Why: every repository’s reads and writes go through it; the ownership hand-off between a cancelled caller and
       its task decides whether connections leak.
15. swissknife: [CancellableStep.kt](../../swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/CancellableStep.kt),
    [HeldConnection.kt](../../swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/HeldConnection.kt)
    and [TransactionScope.kt](../../swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/TransactionScope.kt)
    1. What: new. How a cancelled coroutine reaches the running statement (statement cancel, or the session’s while a
       cursor fetch runs), one driver call at a time per held connection, and when a transaction is doomed.
    2. Why: R2DBC never stopped a running query on cancellation; this does, and a cancel reaching the wrong statement
       would abort someone else’s work.
16. swissknife: [ConnectionResolving.kt](../../swissknife/modules/sql/postgres/connection/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/connection/ConnectionResolving.kt)
    and [RefusedUrlOptions.kt](../../swissknife/modules/sql/postgres/connection/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/connection/RefusedUrlOptions.kt)
    1. What: new. Every pgjdbc URL option classified once (honoured with a value check, or refused by name); URL
       options read as the driver reads them, so a `#` can’t hide a refused one; `service` refused.
    2. Why: security-relevant parsing of configuration that can carry passwords and TLS settings.
17. swissknife: [FlywayDatabaseMigrator.kt](../../swissknife/modules/sql/migrator/flyway/src/main/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabaseMigrator.kt)
    and element-service-example: [V1__create_schema.sql](../../element-service-example/content/migrator/postgres/migrations/src/main/resources/database/migrations/V1__create_schema.sql)
    1. What: Flyway replaces Liquibase; concurrent migrators take turns on Flyway’s Postgres lock (5 minutes);
       placeholders off; the database’s Flyway settings can’t override ours. V1 is the schema, minus the unused
       questionnaire tables and two redundant indexes (L2).
    2. Why: the schema is what every repository depends on, and our own lock service was deleted in favour of
       Flyway’s.
18. gradle-plugins: [JibDockerBuildConvention.kt](../../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/jib/JibDockerBuildConvention.kt)
    1. What: images run with `--enable-native-access=ALL-UNNAMED`; every non-jar runtime file (BookKeeper’s
       `circe-checksum` `.nar`) goes on the image’s classpath; an entry no image can hold fails the build (1.0.70).
    2. Why: without it every publish from a container failed; it changes what every service image runs.
19. gradle-plugins: [KotlinLibraryConventions.kt](../../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/KotlinLibraryConventions.kt)
    and [VersionLineAlignmentRule.kt](../../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/platform/VersionLineAlignmentRule.kt)
    1. What: Netty’s 4.x modules aligned on one version (1.0.71); the `io.netty` floor raised to 4.2.20.Final and
       `netty-tcnative` given its own floor (2.0.87.Final); the coroutines opt-in decided from the resolved graph.
    2. Why: decides which Netty every consumer resolves; the floors carry CVE reviews.
20. gradle-plugins: [MinimumDependencyVersionRule.kt](../../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersionRule.kt),
    [CheckMinimumDependencyVersionsTask.kt](../../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/version/CheckMinimumDependencyVersionsTask.kt)
    and [PlatformAlignmentConventions.kt](../../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/platform/PlatformAlignmentConventions.kt)
    1. What: vulnerable-version floors as Gradle component metadata rules (semver4j gone, `c488ade`), a check after
       resolution that nothing resolves below its floor, and a check that a BOM’s family resolves to the BOM’s version
       (K3).
    2. Why: G1’s review found a `strictly` or enforced-platform version below a floor silently won; these are the fix.
21. gradle-plugins: [FailurePolicyRule.kt](../../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyRule.kt)
    and [FailurePolicyConventions.kt](../../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyConventions.kt)
    1. What: new (J9). `verifyFailurePolicy` refuses code that bypasses the failure policy in every Kotlin source set,
       and a dropped result is a compile error.
    2. Why: it fails every repository’s build; review what it refuses and what it lets through (empty failure
       handlers pass it, section 10).
22. workspace: [license-policy.yml](../../policy/license-policy.yml)
    1. What: Liquibase’s FSL approval recorded (our own migrations only), then a note that no FSL dependency remains
       once Flyway replaced it, with the FSL rule stated as one owner decision per dependency; `jaxb-api`’s override
       dropped; DataSketches (Apache-2.0) and RE2/J (BSD-3-Clause) added, which Pulsar v5’s unshaded client brings.
    2. Why: the audit’s verdicts follow it.
23. workspace: [cyclonedx-init.gradle](../../scripts/cyclonedx-init.gradle)
    1. What: the CycloneDX plugin, applied twice: `cyclonedxBom` for what ships, `licenseAuditBom` for what the audit
       checks; unresolved dependencies fail.
    2. Why: the licence audit and the SBOM both read from it; G1’s review found the first version changed the SBOM’s
       meaning and let the audit fail open.
24. workspace: [workspace.sh](../../scripts/workspace.sh)
    1. What: the update flow adopts a library, Gradle or base-image release only once published for seven days, pins
       the base image’s digest without ever moving it back, lists what it held back, installs daemon JDKs from
       Homebrew, and ends every build or update with the warnings summary (section 19).
    2. Why: decides what every update pass adopts.
25. swissknife: [JsonParsing.kt](../../swissknife/modules/json/parsing/src/main/kotlin/sollecitom/libs/swissknife/json/parsing/JsonParsing.kt)
    and [RequestBodySizeLimit.kt](../../swissknife/modules/web/api/utils/src/main/kotlin/sollecitom/libs/swissknife/web/api/utils/filters/RequestBodySizeLimit.kt)
    1. What: a Jackson streaming pass refuses non-RFC 8259 JSON (and lone surrogates, deep nesting) before org.json
       builds it; one request-body limit (`1MiB` default), answered 413 before any filter reads the body.
    2. Why: the trust boundary for every request body and header.
26. pillar: [GunZipWithinLimit.kt](../../pillar/modules/web/api/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/utils/filters/GunZipWithinLimit.kt)
    1. What: new. A gzipped body is accepted only as one well-formed member and decompressed within the body limit,
       with an `Inflater` instead of `GZIPInputStream`.
    2. Why: it decodes bytes from outside the process.
27. swissknife: [YauaaClientInfoAnalyzer.kt](../../swissknife/modules/web/client-info/analyzer/src/main/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/YauaaClientInfoAnalyzer.kt)
    1. What: User-Agents capped (256 characters, 48 punctuation, nesting 8) before Yauaa runs (K11); one beyond a cap
       gets an unknown client. Every User-Agent within the caps is analysed inline, with no gate (batch L, `9815f5cc`).
       The analyser is a `private object` whose Yauaa analyser is built eagerly, so Yauaa’s rules load on the first
       reference to `ClientInfoAnalyzer.instance`, which pillar’s `GatewayInvocationContextFilter` makes when a
       gateway service wires its filters at start (`937e3b13`, 1.0.114).
    2. Why: the owner removed K11’s gate (“Keep it unchecked … we can do this at gateway level at some point. Remove the
       limit”), because under concurrency and in a process’s first seconds it gave some requests an unknown client
       where before they got their client info. The owner decided the analyser is built at start, so no request waits
       for the rules (seconds and much memory) to load. No service in modulith-example, element-service-example or
       examples uses pillar’s gateway filter, so none loads Yauaa today. Yauaa 8.4.0 runs one analysis at a time (its
       matcher’s `parse` holds a lock for the whole match), so analyses never ran in parallel, with or without the gate
       ([backlog-parked.md](../backlog-parked.md), “User-Agent analyses queue behind one lock”).
28. swissknife: [JoseJwtProcessor.kt](../../swissknife/modules/jwt/jose4j/processor/src/main/kotlin/sollecitom/libs/swissknife/jwt/jose4j/processor/JoseJwtProcessor.kt)
    and pillar: [GatewayTokenVerifier.kt](../../pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayTokenVerifier.kt)
    1. What: `readAndVerify` takes the time to judge expiry against, so the gateway verifies on its injected clock;
       one jose4j builder per verification; a refused token is logged by jose4j’s error codes, never its message
       (which repeats the claims). It landed with the combined landing of 29 December 2026 (section 13).
    2. Why: a published API change on the authentication path.
29. swissknife: [HttpFailure.kt](../../swissknife/modules/web/api/domain/src/main/kotlin/sollecitom/libs/swissknife/web/api/domain/failure/HttpFailure.kt)
    1. What: new (K-b). Every 4xx and 5xx body is an RFC 9457 problem with a stable reason name; unknown bodies read
       as `Unrecognised`.
    2. Why: it changes what every client sees on every refusal; the catalogue’s schemas (acme-schema-catalogue’s
       [HttpFailure.json](../../acme-schema-catalogue/modules/json/common/src/main/resources/json/schemas/acme/common/web/api/HttpFailure.json)) and both
       services’ `api.yaml` follow it.
30. swissknife: [JsonSchema.kt](../../swissknife/modules/json/utils/src/main/kotlin/sollecitom/libs/swissknife/json/utils/JsonSchema.kt),
    [BoundedSchemaNestingRule.kt](../../swissknife/modules/json/utils/src/main/kotlin/sollecitom/libs/swissknife/json/utils/checker/rules/BoundedSchemaNestingRule.kt)
    and [BodyLensExtensions.kt](../../swissknife/modules/http4k/utils/src/main/kotlin/sollecitom/libs/swissknife/http4k/utils/lens/BodyLensExtensions.kt)
    1. What: batch K. Validation’s nesting depth is a parameter, `maxNestingDepth`, on `JsonSchema.validate`, the
       body lens’s `map`, `ExamplesSchemaComplianceRule` and the `compliesWith` assertions, defaulting to
       `DEFAULT_MAX_VALIDATED_NESTING_DEPTH` (32; it was the fixed `MAX_VALIDATED_NESTING_DEPTH`).
       `BoundedSchemaNestingRule` went from an object to a data class taking the same depth (default 32), its
       `MAXIMUM_NESTING_DEPTH` gone and `TooDeep` naming the depth it was checked against (swissknife `5b9b697e`,
       1.0.113).
    2. Why: a published API change (callers write `BoundedSchemaNestingRule()` and the constant’s new name), and a
       raised depth costs stack on the threads that validate: the KDoc leaves it to the caller to give them the stack
       (`-Xss`), and a stack overflow while reading a request halts the process (K6). Nothing in pillar or the
       services raises it; pillar’s rule set builds the rule at the default.
31. swissknife: [CorrelationTestUtils.kt](../../swissknife/modules/correlation/core/test/utils/src/main/kotlin/sollecitom/libs/swissknife/correlation/core/test/utils/CorrelationTestUtils.kt)
    and [CorrelationLoggingTestUtils.kt](../../swissknife/modules/correlation/logging/test/utils/src/main/kotlin/sollecitom/libs/swissknife/correlation/logging/test/utils/CorrelationLoggingTestUtils.kt)
    1. What: `testWithInvocationContext` and `testWithInvocationLoggingContext` are suspend functions that only put the
       invocation context in scope, with no `runBlocking`, coroutine context or timeout of their own (1.0.115).
    2. Why last: it changes no production behaviour, but most of pillar’s and the services’ tests run through it, and
       a test whose type stops being `Unit` silently stops being a test (section 20).

## Tests to review

These are the tests that pin what a caller, client, operator or consumer now sees differently from before this work,
grouped by change. Each entry gives the files and test names, the contract (before and now), and whether the tests
are new or changed. Each links to its diffs in [REVIEW-GUIDE-TEST-DIFFS.md](REVIEW-GUIDE-TEST-DIFFS.md): the old and
new test lines from git history, the main-code lines they pin, and what changed and why. Weak tests and the contract
changes no test pins point to their entries in [backlog-weak-tests.md](../backlog-weak-tests.md), which explains each
and its cost.

Since swissknife 1.0.115 and pillar 1.0.78, many of these tests are plain `suspend fun` tests instead of running in
the `test { }` helper (section 20). Their names and assertions didn’t change; the diffs show them at the commits that
introduced them.

### Contract changes no test pins

1. A failed start halts the process (each starter’s `main`): backlog-weak-tests.md, entry 2.
2. A second row fails element’s single-row reads (element’s repositories): backlog-weak-tests.md, entry 7.

### HTTP: what clients see

1. **Request bodies over the limit get 413, and a stalled body gets 408.** New, then changed by K-b.
   [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t1).
   1. swissknife: [HttpApiTests.kt](../../swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HttpApiTests.kt):
      `declaring a body over the maximum size`, `sending a chunked body over the maximum size`, `sending a body that stops arriving`.
   2. pillar: [ErrorsEndpointHttpTestSpecification.kt](../../pillar/modules/web/api/test/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/test/utils/ErrorsEndpointHttpTestSpecification.kt)
      (in every service’s contract tests): `attempting to send a request body over the size limit`, `… without declaring its length`,
      `attempting to send a gzipped request body that decompresses to more than the size limit`.
   3. Before: only gzipped bodies were capped. Now: 413 over `request.body.max.size` (`1MiB`) before any filter, and
      408 when a body stops arriving.
2. **A gzipped body must be one well-formed member.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t2).
   1. pillar: [StandardHttpFilterTests.kt](../../pillar/modules/web/api/utils/src/test/kotlin/sollecitom/libs/pillar/web/api/utils/filters/StandardHttpFilterTests.kt):
      `a gzipped body of many empty members is refused with 400 before the handler reads it`, `a gzipped body with content after its member is refused with 400`,
      `a gzipped body whose checksum doesn't match its content is refused with 400`.
   2. Before: `GZIPInputStream` read concatenated members. Now: exactly one member, checked whole.
3. **Malformed JSON is refused, and refusals never quote the text.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t3).
   1. swissknife: [JsonParsingTests.kt](../../swissknife/modules/json/parsing/src/test/kotlin/sollecitom/libs/swissknife/json/parsing/JsonParsingTests.kt):
      `attempting to parse text that isn't standard JSON`, `attempting to parse an object that repeats a name`,
      `attempting to parse a malformed text whose refusal could repeat part of it`.
   2. pillar: [GatewayInfoContextParsingFilterTests.kt](../../pillar/modules/web/api/utils/src/test/kotlin/sollecitom/libs/pillar/web/api/utils/filters/correlation/GatewayInfoContextParsingFilterTests.kt):
      `an invocation context header whose JSON has content after it is rejected`, `an invocation context header whose bytes aren't UTF-8 is rejected`.
   3. Before: org.json accepted trailing garbage, unquoted keys and trailing commas, and quoted the text in its errors.
      Now: refused before parsing, naming only the kind and position.
4. **Numbers written as text, and numbers that would narrow, are refused.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t4).
   1. swissknife: [JsonExtensionsTests.kt](../../swissknife/modules/json/utils/src/test/kotlin/sollecitom/libs/swissknife/json/utils/JsonExtensionsTests.kt):
      `an int written as text is refused, since only a JSON number is a number` and the long and int-array cases.
   2. pillar: [MonthAndYearJsonSerializationTests.kt](../../pillar/modules/json/serialization/core/src/test/kotlin/sollecitom/libs/pillar/json/serialization/core/time/MonthAndYearJsonSerializationTests.kt):
      `a year beyond the range of an Int is refused, not wrapped into range`; and the toggle cases in
      [ToggleValueNumberJsonSerializationTests.kt](../../pillar/modules/json/serialization/correlation/core/src/test/kotlin/sollecitom/libs/pillar/json/serialization/correlation/core/toggles/ToggleValueNumberJsonSerializationTests.kt).
   3. element-service-example: [IndexJsonSerdeTests.kt](../../element-service-example/content/modules/http-event-bridge/adapters/driving/http/serialization/json/src/test/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driving/http/serialization/json/requirement/IndexJsonSerdeTests.kt):
      `an index beyond the range of an Int is refused, not wrapped into range`, `an index with a fraction is refused, not truncated`.
   4. Before: `"42"` read as 42, and values wrapped or truncated silently. Now: refused by name.
5. **Every refusal is an `application/problem+json` body.** New and changed. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t5).
   1. swissknife: [HttpFailureResponsesTests.kt](../../swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/HttpFailureResponsesTests.kt):
      `a failure is answered with its status, as problem JSON, with the body the serializer writes`.
   2. ErrorsEndpointHttpTestSpecification.kt (linked in item 1): `attempting to perform the invocation with invalid access`,
      `attempting to use an invalid content type`, `attempting to send malformed JSON in the request body`.
   3. Before: `ApiError` JSON, plain text or empty bodies, with tests checking status only. Now: a typed RFC 9457 problem.
6. **Jetty’s own error page is gone.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t6).
   1. HttpApiTests.kt (linked in item 1): `a request Jetty refuses itself is answered with its status alone, echoing nothing and naming no server`,
      `a fatal failure that gets past the filters is answered with the fixed server failure, …`.
   2. Before: Jetty’s page showed the failure’s class, message and Jetty’s version. Now: the fixed body or the status
      alone, with no `Server` header.
7. **A fatal failure while serving halts the process.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t7).
   1. swissknife: [HttpApiFatalFailureTests.kt](../../swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HttpApiFatalFailureTests.kt):
      `a fatal failure in an endpoint halts, naming the request's method and path but not its query`, `an exception in an endpoint doesn't halt`,
      `a fatal failure in a filter before routing halts`, `two fatal failures at once give one halt`.
   2. swissknife: [HealthHttpDrivingAdapterTests.kt](../../swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HealthHttpDrivingAdapterTests.kt):
      `a fatal failure a readiness check's future carries halts, …`.
   3. Before: Jetty caught it and kept serving while ready. Now: the process’s halter halts it.
   4. Weak: backlog-weak-tests.md, entry 19.
8. **OpenAPI: Swagger 2 refused, and a response without `Content-Type` is a contract failure.** New and changed.
   [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t8).
   1. swissknife: [OpenApiParserTest.kt](../../swissknife/modules/openapi/parser/src/test/kotlin/sollecitom/libs/swissknife/openapi/parser/OpenApiParserTest.kt):
      `a Swagger 2 specification is refused, since only OpenAPI 3 is supported`.
   2. swissknife: [Http4kResponseBodyOpenApiValidationTests.kt](../../swissknife/modules/openapi/validation/http4k/validator/src/test/kotlin/sollecitom/libs/swissknife/openapi/validation/http4k/validator/Http4kResponseBodyOpenApiValidationTests.kt):
      `are rejected as invalid when a body matching the schema of the accepted type is sent without a content type`
      (was `are confirmed valid when …`) and two more.
   3. Before: Swagger 2 was converted and accepted, and a body without `Content-Type` passed. Now: both are refused.
9. **IPv6 clients are accepted; ambiguous IPv4 forms stay refused.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t9).
   1. swissknife: [IpAddressTests.kt](../../swissknife/modules/core/domain/src/test/kotlin/sollecitom/libs/swissknife/core/domain/networking/IpAddressTests.kt):
      `attempting to create an IP address from an IPv6 literal`, `attempting to create an IP address from an IPv4 literal in an ambiguous form`.
   2. pillar: [GatewayInvocationContextFilterTests.kt](../../pillar/modules/web/api/gateway/src/test/kotlin/GatewayInvocationContextFilterTests.kt):
      `receiving a request from an IPv6 client, whose address Jetty writes in brackets`.
   3. Before: the gateway answered 400 to an IPv6 client. Now: accepted.
10. **JWTs are judged on the caller’s clock.** New and changed. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t10).
    1. swissknife: [JwtExampleTests.kt](../../swissknife/modules/jwt/jose4j/examples/src/test/kotlin/sollecitom/libs/swissknife/jwt/jose4j/examples/JwtExampleTests.kt):
       `verifying a token at a time before it expires, though the system clock has passed its expiry` and its two siblings.
    2. pillar: [GatewayTokenVerifierTests.kt](../../pillar/modules/web/api/gateway/src/test/kotlin/GatewayTokenVerifierTests.kt):
       `a cached signature does not authorise another domain audience or signing key`.
    3. Before: jose4j read the system clock. Now: the time the caller passes.
11. **User-Agent and request-nesting caps.** New, then changed by batch L. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t11).
    1. swissknife: [NestedUserAgentTests.kt](../../swissknife/modules/web/client-info/analyzer/src/test/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/NestedUserAgentTests.kt):
       `a user agent longer than the cap isn't analysed, so its client is unknown`.
    2. swissknife: [JsonSchemaNestingTests.kt](../../swissknife/modules/json/utils/src/test/kotlin/sollecitom/libs/swissknife/json/utils/JsonSchemaNestingTests.kt):
       `attempting to validate an object nested deeper than validation allows`; and
       [BoundedSchemaNestingRuleTests.kt](../../swissknife/modules/json/utils/src/test/kotlin/sollecitom/libs/swissknife/json/utils/checker/BoundedSchemaNestingRuleTests.kt):
       `a schema referring to itself is refused`.
    3. Before: every User-Agent was analysed and JSON of any depth validated. Now: over-long or deeply nested
       User-Agents get an unknown client, and JSON deeper than validation’s depth (32 unless the caller sets
       another, entry 12) is refused before validation.
    4. The concurrency gate’s tests went with the gate in batch L (backlog-weak-tests.md, entry 20, is moot):
       [ConcurrentAnalysesTests.kt](../../swissknife/modules/web/client-info/analyzer/src/test/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/ConcurrentAnalysesTests.kt)
       holds one test, `analysing distinct real user agents all at once`, which releases 50 distinct real User-Agents
       together and checks each gets its client. Yauaa runs the analyses one at a time (Review first, item 27), so it
       shows concurrent callers each get their client, not analyses running in parallel.
12. **Validation’s nesting depth is the caller’s to set, 32 by default.** New (batch K).
    [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t12).
    1. JsonSchemaNestingTests.kt (linked in item 11): `validating an object nested as deeply as a raised depth allows`,
       `attempting to validate an object nested deeper than a raised depth allows`, and the two lowered-depth array cases.
    2. BoundedSchemaNestingRuleTests.kt (linked in item 11): `checking a schema nesting values as deep as a raised depth`,
       `checking a schema nesting values one level deeper than a raised depth`, `checking a schema nesting values one level deeper than a lowered depth`.
    3. swissknife: [BodyLensExtensionsTests.kt](../../swissknife/modules/http4k/utils/src/test/kotlin/sollecitom/libs/swissknife/http4k/utils/BodyLensExtensionsTests.kt):
       `reading a body nested as deeply as a configured depth`, `attempting to read a body nested deeper than a configured depth`.
    4. Before: 32 for every caller (`MAX_VALIDATED_NESTING_DEPTH`), and the schema rule an object checking against it.
       Now: `maxNestingDepth` on validation, the body lens and the schema rule, defaulting to
       `DEFAULT_MAX_VALIDATED_NESTING_DEPTH` (32); the existing cases moved onto the default’s name.
    5. Not pinned: the raised-depth cases run on the test thread’s stack, not on the smallest stack a service runs
       with as the default-depth cases do, so no test shows a raised depth fits a request thread; the KDoc leaves that
       to the caller.

### Messaging: what producers, consumers and operators see

13. **A value over the size limit is refused instead of chunked.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t13).
    1. swissknife: [PulsarProducerTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarProducerTests.kt):
       `a value one byte over the message size limit is refused as too large, not published`, `the limit applies before compression`,
       `producing to a topic that doesn't exist is refused as a missing topic, not published`.
    2. pillar: [PulsarFactoryDefaultsTests.kt](../../pillar/modules/messaging/pulsar/avro/src/test/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/PulsarFactoryDefaultsTests.kt):
       `a producer made without a customizer doesn't chunk, so a value the broker can't take as one entry is refused`.
    3. Before: chunked, with untyped failures. Now: refused before sending as `Refused.TooLarge`, with typed failures.
    4. Weak: backlog-weak-tests.md, entries 8 and 9.
14. **Only `topic://` topics exist.** New, with the `persistent://` cases removed. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t14).
    1. swissknife: [TopicTests.kt](../../swissknife/modules/messaging/domain/src/test/kotlin/sollecitom/libs/swissknife/messaging/domain/topic/TopicTests.kt):
       `a protocol of Pulsar's earlier topics is refused`, `no part of a topic's name may contain a sequence the message ID format reserves`.
    2. Before: `persistent://` and `non-persistent://` parsed. Now: refused.
15. **An undecodable message is skipped instead of halting the service.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t15).
    1. swissknife: [PulsarStreamConsumerTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarStreamConsumerTests.kt):
       `an undecodable message is skipped, and the next one is handed over`, `a message whose writer schema was deleted is skipped (row 1)`,
       `a message not acknowledged before a corrupt one is redelivered after a restart`.
    2. Before: the processor halted and the service crash-looped. Now: skipped, acknowledged and logged.
    3. Weak: backlog-weak-tests.md, entry 10.
16. **An unknown or unsupported type retries in place; a fatal failure halts.** Changed and new, then changed by
    batch L. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t16).
    1. pillar: [MessagingEventProcessorTests.kt](../../pillar/modules/messaging/implementation/src/test/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessorTests.kt):
       the four “… is retried in place without halting or acknowledging it” cases (each was “… halts the processor …”),
       `a message of a handled type whose value can't be read yet is retried in place until it can`, and
       `a fatal failure out of a handler halts the processor with it instead of retrying`.
    2. Before: a missing or unsupported type halted, and a fatal handler failure retried for ever. Now: the reverse.
    3. Batch L (pillar 1.0.77) made the four cases assert what the message’s source is told: a `ProcessingFailed`
       report per attempt with its number, its delay (1, 2 and 4 seconds) and when it came, then `ProcessingEnded`
       when the processor stops, over 5 seconds of virtual time instead of 10 minutes.
    4. Weak: backlog-weak-tests.md, entry 1, done in batch L; entry 15 stands. A case showing an unknown version
       processed once the handler handles it was written and dropped in review (section 18).
17. **A writer schema that can’t be fetched retries instead of halting.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t17).
    1. swissknife: [PulsarSchemaFetchRetryTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarSchemaFetchRetryTests.kt):
       `a message whose writer schema couldn't be fetched decodes once the broker is back`.
    2. pillar: [PulsarEventProcessorDecodeRetryTests.kt](../../pillar/modules/messaging/pulsar/avro/src/test/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/PulsarEventProcessorDecodeRetryTests.kt):
       `a broker paused during the first schema fetch delays the event until it's back, without halting the processor`.
    3. Before: halted. Now: retried in place, shown as retrying.
18. **Order holds when a segment changes owner.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t18).
    1. PulsarStreamConsumerTests.kt (linked in item 15):
       `with more consumers than segments, one stopping with messages unacknowledged hands the segment over, and the next owner resumes at the first of them in order`,
       `a split mid-stream drains the parent before its children, and each child comes in full order`.
    2. Before: v4’s Failover switched at once. Now: in order, after a pause.
    3. Weak: backlog-weak-tests.md, entries 3, 4, 14 and 17.
19. **Consumers join readiness, checked after the modules start.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t19).
    1. swissknife: [ConsumerHealthTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/ConsumerHealthTests.kt):
       `a subscribe refused as busy for hours still never fails readiness`, `a stopped consumer isn't ready, as it consumes nothing any more`.
    2. element-service-example: [InProcessServiceTests.kt](../../element-service-example/content/service/test/in-process/src/test/kotlin/sollecitom/services/example/service/test/in_process/InProcessServiceTests.kt):
       `a service whose consumed topic doesn't exist refuses to start, naming the topic`.
    3. Before: v4’s `start()` failed on a failed subscribe. Now: readiness fails only for what no retry fixes.
    4. Weak: backlog-weak-tests.md, entry 13; the halt on a failed start is untested (entry 2).
20. **Pillar’s consumer factories start a new subscription from the latest message; its producers take swissknife’s
    defaults.** New, then changed by batch K. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t20).
    1. PulsarFactoryDefaultsTests.kt (linked in item 13): `subscribing with a consumer made without a customizer, between two messages`
       (was `a consumer made without a customizer starts a new subscription from the earliest message`).
    2. Before this work: Pulsar’s defaults (latest message, batching on). After `513124d`: swissknife’s (earliest
       message, no batching or chunking, ZLIB). Now: the latest message, set by `eventConsumerCustomization()`;
       producers keep swissknife’s defaults.
    3. Not pinned: only the Avro factory is tested; the JSON factory’s default is the same one-line change and no test
       pins it. No test pins the producers’ batching off or ZLIB either (entry 13 pins no chunking).
21. **Element reports only an unavailable Pulsar as a downstream outage.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t21).
    1. element-service-example: [PulsarCompliancePlanLifecycleNotifierTests.kt](../../element-service-example/content/modules/http-event-bridge/adapters/driven/email-notifier/src/test/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driven/email_notifier/pulsar/PulsarCompliancePlanLifecycleNotifierTests.kt):
       `Pulsar being unavailable is reported as a downstream outage`, `a refused message passes through unchanged`.
    2. Before: every Pulsar failure was an outage. Now: only an unavailable Pulsar.

### SQL and migrations: what callers and operators see

22. **A read states its row cap, and more rows fail.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t22).
    1. swissknife: [SqlClientTests.kt](../../swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlClientTests.kt):
       `reading at most one row past the cap`, `writing more rows than the cap reads`.
    2. Before: no cap, and some reads returned the first of several rows. Now: `RowLimitExceeded`.
    3. Untested in element: backlog-weak-tests.md, entry 7.
23. **A cancelled caller stops the running statement.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t23).
    1. swissknife: [SqlCancellationTests.kt](../../swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlCancellationTests.kt):
       `cancelling long statements in a bounded read, a stream, an update and a batch`, `cancelling thousands of calls after random delays`.
    2. Before: the query ran on. Now: cancelled on the server, with no leaked session.
24. **Connection URL options are classified, and refused by name.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t24).
    1. swissknife: [UrlOptionsTests.kt](../../swissknife/modules/sql/postgres/connection/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/connection/UrlOptionsTests.kt):
       `attempting to connect with each refused option, and the host, port and database however spelt`,
       `attempting to connect with a refused option after a '#'`, `attempting to connect with credentials in the URL's user information`.
    2. Before: none of our code refused an option. Now: each is honoured with a check or refused by name at start-up.
25. **Flyway migrations.** New, replacing the Liquibase tests. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t25).
    1. swissknife: [PostgresFlywayMigratorTests.kt](../../swissknife/modules/sql/postgres/migrator/flyway/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/migrator/flyway/PostgresFlywayMigratorTests.kt):
       `applying a migration whose file name doesn't follow the naming convention`, `applying a migration holding text that looks like a placeholder`,
       `two migrators applying the same migrations at once`, `a migrator dying while it holds the lock`.
    2. swissknife: [FlywayDatabaseMigratorTests.kt](../../swissknife/modules/sql/migrator/flyway/src/test/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabaseMigratorTests.kt)
       and element-service-example: [MigratorImageTests.kt](../../element-service-example/content/migrator/postgres/test/containerized/src/containerBasedServiceTest/kotlin/sollecitom/services/example/database/postgres/migrator/test/containerized/MigratorImageTests.kt).
    3. Before: Liquibase changelogs under our own lock. Now: `V1__name.sql` under Flyway’s lock; a misnamed file or a
       missing location fails the run.

### Configuration

26. **YAML: colliding keys refused, empty documents hold no settings.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t26).
    1. swissknife: [YamlConfigurationTests.kt](../../swissknife/modules/configuration/yaml/src/test/kotlin/sollecitom/libs/swissknife/configuration/yaml/YamlConfigurationTests.kt):
       `attempting to read two keys that name the same setting`, `attempting to read one key written twice, once nested and once with dots`,
       `an empty, a comment-only, a tilde and a null document hold no settings`.
    2. Before: the hash decided which colliding key won, and an empty file threw. Now: `SetTwiceInSource`; no settings.

### Results the failure-policy sweep changed (J)

27. **A check that throws an `Error` fails only that check.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t27).
    1. swissknife: [ReadinessProbesTests.kt](../../swissknife/modules/readiness/domain/src/test/kotlin/sollecitom/libs/swissknife/readiness/domain/ReadinessProbesTests.kt):
       `a check that isn't implemented yet beside one that passes`, `a check that fails with an error`.
    2. Before: a `NotImplementedError` failed the whole report. Now: only its own check.
28. **`…OrNull` answers stop hiding real failures.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t28).
    1. lattice: [PositionTests.kt](../../lattice/modules/framework/core/src/test/kotlin/sollecitom/lattice/core/PositionTests.kt):
       `an implementation failing to measure the distance between related positions`.
    2. swissknife: [LocalResourcesAvroSchemaRepositoryTests.kt](../../swissknife/modules/avro/schema/repository/domain/src/test/kotlin/sollecitom/libs/swissknife/avro/schema/repository/domain/LocalResourcesAvroSchemaRepositoryTests.kt):
       `a schema on the classpath that can't be read is found, and reading it fails with its own error`.
    3. Before: null on any failure. Now: the failure surfaces.
29. **`…OrFailure` outcomes kept.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t29).
    1. swissknife: [OrFailureTests.kt](../../swissknife/modules/correlation/core/test/utils/src/test/kotlin/sollecitom/libs/swissknife/correlation/core/test/utils/access/OrFailureTests.kt):
       the five cases.
    2. Before and now: the same `IllegalStateException`; these pin that the contract did not change.

### Builds and images: what users of gradle-plugins see

30. **Builds refuse bypassing the failure policy, a floor kept below its minimum, and a split BOM family.** New.
    [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t30).
    1. gradle-plugins: [FailurePolicyConventionsTests.kt](../../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyConventionsTests.kt):
       `code that catches everything fails the check, naming the file and line`, `a dropped result of the standard library fails the compile`.
    2. gradle-plugins: [MinimumDependencyVersionTests.kt](../../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersionTests.kt):
       `the check fails when a strict version keeps a module below its minimum`, `the check fails when an enforced platform keeps a module below its minimum`.
    3. gradle-plugins: [PlatformAlignmentTests.kt](../../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/dependency/platform/PlatformAlignmentTests.kt):
       `checking a family one of whose members another dependency moves to a higher version`.
    4. Before: each built. Now: each fails the build.
    5. Weak: backlog-weak-tests.md, entry 5.
31. **Images: the whole runtime classpath, and native access.** New. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#t31).
    1. gradle-plugins: [JibDockerBuildConventionTests.kt](../../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/jib/JibDockerBuildConventionTests.kt):
       `an image's classpath holds a runtime classpath file that isn't a jar, such as a nar`,
       `building an image refuses a runtime classpath entry the image can't hold`, `an image's JVM gets the main JVM arguments before the service's own flags`.
    2. Before: only `.jar` files were on the image’s classpath, and the JVM ran without native access. Now: every
       runtime file is on the classpath, with native access first.
    3. Weak: backlog-weak-tests.md, entry 18.

### Internal, lower priority

These pin mechanics with no contract change, behind the contracts above:

1. swissknife: [TopicAcknowledgementsTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/TopicAcknowledgementsTests.kt):
   acknowledgement vectors and held skips. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#i1).
2. swissknife: [PulsarDecodeFailureTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodeFailureTests.kt)
   with [PulsarDecodingBrokerTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodingBrokerTests.kt),
   [AvroDecodeFuzzingTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/AvroDecodeFuzzingTests.kt)
   and [JsonDecodeFuzzingTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/JsonDecodeFuzzingTests.kt):
   the decode table. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#i2). Weak: backlog-weak-tests.md, entries 6 and 16.
3. swissknife: [PartitionAssignmentsTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/PartitionAssignmentsTests.kt)
   and [PulsarPartitionAssignmentAwareConsumerTests.kt](../../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPartitionAssignmentAwareConsumerTests.kt):
   the assignment-aware consumer. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#i3).
4. swissknife: [PulsarClientInternalsSpecification.kt](../../swissknife/modules/pulsar/test/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/test/utils/PulsarClientInternalsSpecification.kt):
   v5’s internals stay reachable. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#i4).
5. swissknife: [SuspendRethrowingAfterTests.kt](../../swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/SuspendRethrowingAfterTests.kt)
   beside [RethrowingAfterTests.kt](../../swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/RethrowingAfterTests.kt):
   the cleanup forms. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#i5). Weak: backlog-weak-tests.md, entry 12.
6. swissknife: [SqlTransactionTests.kt](../../swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlTransactionTests.kt):
   transaction rollback. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#i6). Weak: backlog-weak-tests.md, entry 11.
7. swissknife: [ProcessHalterTests.kt](../../swissknife/modules/core/domain/src/test/kotlin/sollecitom/libs/swissknife/core/domain/lifecycle/ProcessHalterTests.kt):
   how the halt is forced. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#i7).
8. gradle-plugins: [AlignedVersionLinesTests.kt](../../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/AlignedVersionLinesTests.kt):
   Netty on one version. [Diffs](REVIEW-GUIDE-TEST-DIFFS.md#i8).

## By change

Each section says what was done, why, what callers now see, and what was considered and not done, with the reason.
Commits are short hashes per repository, the main ones first; “and fixes” means review rounds on the same change.

### 1. Pulsar client v4 to v5, native scalable topics (change F, owner decision I)

1. **What was done:** swissknife’s Pulsar modules rebuilt on `pulsar-client-v5`; every topic is `topic://…`; ordered
   consumers are one v5 Stream consumer per topic, shared consumers a Queue consumer; the partition-assignment-aware
   consumer kept through v5’s internal listener; consumers are `ReadinessAware` and services add them to readiness;
   the receive queue stays 1,000 per segment; the message size limit is a setting (5 MiB default); chunking off.
2. **Why:** the owner adopted v5 on 28 December 2026. The blocker the adoption report found, decoding with the
   message’s writer schema, was solved with `Schema.autoConsume()` and our own resolution. Design:
   [pulsar-v5-migration-design.md](../pulsar-v5-migration-design.md); CHANGES.md section 1.
3. **Strictly better:**
   1. An undecodable message or a null value is skipped (acknowledged and logged); before, it halted the processor
      and the service crash-looped.
   2. A missing or unsupported event type, or a record our serde can’t map, retries in place until a fix is
      deployed; before, it halted.
   3. A fatal JVM failure halts the process; before, the processor retried it for ever.
   4. A segment changing owner keeps order; before, v4’s Failover switched at once and two consumers could process
      the same messages concurrently.
   5. `start()` no longer fails on a refused subscribe; the consumer retries until stopped, and readiness fails only
      for what no retry fixes.
4. **Changed, not strictly better (decided):**
   1. A value over the limit is refused before sending (`Refused.TooLarge`); v4 chunked it.
   2. A hand-over pauses the segment for up to about the queue size times the handler’s time (measured 1.6 s at a
      queue of 100 and 12.7 s at 1,000 with a 10 ms handler, upper bounds).
   3. A crashed consumer holds its segments for up to 60 s (v5’s grace period).
   4. Pillar’s factories default to swissknife’s producer customisations (no batching, ZLIB; owner approved); a new
      subscription starts from the latest message, as before the migration (section 17).
   5. Pulsar v5’s client is unshaded, so its own dependencies are back in the service images: the element and
      modulith images built at the J landing hold `guava-33.7.2-jre`, `bcpkix-jdk18on` and `bcutil-jdk18on` 1.86,
      `jackson-databind` 2.23 and `snakeyaml` 2.7 (read from their Jib layers). Our own code and builds no longer
      bring them; CHANGES.md sections 4 and 15 say so.
5. **Considered and not done:**
   1. A dead letter queue: not built (owner, 28 December 2026). A message is skipped only when its bytes can’t be
      decoded by any deployment; everything else retries in place or halts until fixed.
   2. Keeping chunking on, or holding acknowledgements over Pulsar’s chunks: rejected (owner, 29 December 2026). A
      chunked value is lost when its segment moves mid-value (probed, and reported as apache/pulsar#29939); the
      owner prefers Pulsar’s behaviour with a safe default and one line of docs over machinery around it.
   3. Deleting the partition-assignment-aware consumer, which no caller outside swissknife uses: rejected (owner,
      29 December 2026). It invalidates and reloads per-partition caches, and an API with no caller isn’t deleted
      for that reason.
   4. A smaller default receive queue (10, then 100): rejected (lead, 30 December 2026, within the owner’s bar that
      nobody sees worse behaviour than before). A queue of 10 kept 1% to 3% of 1,000’s throughput at 1 ms to 5 ms of
      latency, and none up to 200 reached 80%. Asked about the longer hand-over pause that 1,000 brings, the owner kept
      1,000 (30 December 2026).
   5. Migrating existing topics or stored message IDs: not needed, as the repositories hold no deployed systems or
      data.
   6. Dropping the consumers’ check that the client has a message size limit (planned in batch K): kept by the owner,
      as Pulsar’s consumer uses the limit to bound a message’s memory.
   7. The Pulsar follow-ups from steps 10 to 12’s reviews (F2: health detail in readiness responses, settings read
      once, per-service size limits, the receive queue from the environment, Pulsar’s buffers on heap): parked by the
      owner as outside the goal ([backlog-parked.md](../backlog-parked.md), “F2”).
6. **Commits:**
   1. swissknife: steps 1–4 `a43f1517`, `b1b49d6d`, `3c9bb9e4`, `d21182c8` (merged `b4b29987`); step 5 `001ea2d2`;
      step 6 `1d507508`; step 7 `2cf57424` (client), `f849e6d2` (producer), `aee3f65e` (consumer); step 8 `72d1bea5`;
      readiness `52274242`, `2c533cc6`, `73381465`; receive queue `7b337113`; README `daada2a5`; 1.0.110 `5cf24882`;
      follow-ups (1.0.111) `3e8c2b7c`, `d06dbd84`; each with fix rounds.
   2. pillar: step 9 `a6e55b4`, `fae889e`, `a40d94a`; factory defaults `513124d`; 1.0.74 `3403f4b`; the latest
      start set back in batch K `7f200cb` (1.0.76).
   3. modulith-example: step 10 `11c0d44`, `2bfe99a`; element-service-example: step 11 `6453dc1`, `de36fb7`,
      `42520db` (`main` returns `Unit`); examples: step 12 `c566692`.
   4. gradle-plugins: `47870b4`, `ff725df` (`netty-tcnative` floor, 1.0.67), `149d439`, `165c886` (Jib, 1.0.70).
   5. workspace: `4179b7f` (licence policy).
7. **Other files touched:**
   1. `swissknife/modules/pulsar` (all of it), `swissknife/modules/messaging/domain` (`Topic`,
      `MessagePublishingFailed`, `LogEntry`, `OutsideText`), and swissknife’s [README.md](../../swissknife/README.md)
      (operator requirements, memory sizing).
   2. `pillar/modules/messaging` (processor, conventions, Avro and JSON factories).
   3. Each service’s modules’ Pulsar adapters, `build.gradle.kts` (direct memory capped at 512 MiB) and README.

### 2. R2DBC to JDBC with HikariCP on virtual threads (change M)

1. **What was done:** two swissknife modules, `sql-postgres-connection` (how to connect, shared with the migrator)
   and `sql-postgres-access` (the client), replace `sql-reactive-utils` and `sql-postgres-utils`; R2DBC, Reactor and
   Spring left the catalogs and the service images; element’s repositories call the new client.
2. **Why:** an owner-approved spike found R2DBC hung in a streamed-read load test (1 round in 6) and didn’t stop a
   running query on cancellation; the JDBC client loaded 2,860 classes instead of 5,099 and the service image lost
   43 jars. Designs: [jdbc-switch-design.md](../jdbc-switch-design.md), [jdbc-spike.md](../jdbc-spike.md);
   CHANGES.md section 2.
3. **Strictly better:**
   1. A cancelled caller cancels the statement it is running; before, the query ran on.
   2. A standalone read states its row cap, and a read expecting one row fails on a second; before, some of element’s
      R2DBC reads returned the first of several rows (element `c837aa9` names which).
   3. Every statement runs under a statement timeout; every URL option is honoured or refused by name at start-up.
   4. A refused dispatcher task fails its caller instead of hanging it (`jdbc-refused-dispatch`, 1.0.106).
   5. A fatal rollback failure is thrown instead of hidden (J10, `5ebeca50`).
4. **Changed:** server errors surface as pgjdbc’s `PSQLException` instead of Spring’s `DataAccessException` (nothing
   caught either).
5. **Considered and not done:**
   1. Keeping every query on a server-side cursor: rejected (owner, on the spike’s decision 1). Outside a transaction
      a cursor costs a second round trip, and point reads ran at 0.46–0.59× R2DBC’s throughput; a bounded read with a
      cap the caller states runs in one round trip and keeps memory bounded.
   2. The Vert.x reactive Postgres client, the adoption report’s second choice: not taken, since pgjdbc was already
      shipped for migrations and one driver now serves both.
   3. Keeping R2DBC’s URL overrides for the connection timeout, pool size and acquire timeout: dropped (the spike’s
      decision 2), so the settings alone set them and every other URL option reaches the driver as written.
6. **Commits:**
   1. swissknife: `f14a56be` (R2DBC behaviour pinned first), `2ab86dde`, `1fa42da2`, `7f3c921c`, `a47541bd`
      (connection), `091ba21b` (client), `d0ef21b2` (R2DBC deleted), merged `fefa1ab6`; refused dispatch `83a9c8e5`
      to `1fb447fd`, merged `d37cf760`; earlier `6e15ff5e` (`spring-r2dbc` instead of Spring Data), `358692b8`
      (Reactor BOM, before deletion).
   2. element-service-example: `f955a2e`, `c1b8e0d`, `22ec295`, `43ed748`, `c837aa9`, migrator `0022e2f`.
   3. modulith-example: `cf2b8b7` (unused SQL utilities dropped). gradle-plugins: `467b353` (HikariCP counts as SQL in
      `verifyArchitecture`, 1.0.65).
7. **Other files touched:** `swissknife/modules/sql` (domain, connection, access, container, pagination),
   `swissknife/modules/test` (network doubles moved to test-utils), element’s
   `…/adapters/driven/repository/postgres` modules.

### 3. Liquibase to Flyway (changes L, L2, N)

1. **What was done:** migrations are `V1__create_schema.sql`; Flyway’s session-level Postgres lock replaces
   `PostgresAdvisoryLockService`; a misnamed file or missing location fails the run; placeholders off; the migrator
   logs the database location, never the URL (which can carry `password` or `sslpassword`).
2. **Why:** Liquibase 5 moved to FSL-1.1-ALv2; Flyway does the job with plain SQL (owner: “as long as it works
   well”). The schema was proven identical, with 8 jars fewer and the migrator twice as fast (plan, row L).
   CHANGES.md section 3.
3. **Strictly better:** the URL no longer reaches the log (N, on main since the first commit); the service image
   carries no migrator code, and `verifyImageExcludesMigrator` keeps it so (L2).
4. **Considered and not done:** staying on Liquibase 5 under FSL-1.1-ALv2. The owner approved it for migrating our
   own databases only (28 December 2026), then approved Flyway, which has an allowed licence and its own Postgres
   lock, so our 90-line lock service and its tests went too.
5. **Commits:**
   1. swissknife: `62ad62bc`, `86820a3a`, `dcc33637`, `e64d11e5`, `c6135793`, `6ec8f7b2`, 1.0.99 `b7faae4d`; later
      `8b71e6df`, `b5db7988`; N `68df5297`, `cdcd831d`.
   2. element-service-example: `d7aca48`, `ae9a9a3`, `93f65a8`, `edfef00`; L2 `61068e3`, `9a8d131`.
   3. lattice: `ace82cd`. workspace: `ba48b27`, `f118d7c`, `e5c7994`, `1139718` (licence policy).
6. **Other files touched:** `swissknife/modules/sql/migrator`, `swissknife/modules/sql/postgres/migrator`, element’s
   `content/migrator` and `shared-repository-postgres-serialization`.

### 4. Guava, semver4j and git-version out (change G)

1. **What was done:**
   1. Guava: IP literals parse with the JDK (keeping Guava’s strict IPv4 forms), resources load from the context class
      loader, the gateway’s token cache is Caffeine on the injected clock; the OpenAPI validator’s Swagger 2 converter
      (which brought Guava and swagger-core 1.6) removed in 1.0.104.
   2. semver4j: each minimum dependency version is a Gradle component metadata rule giving every matching component
      a constraint of at least that version, so Gradle’s own conflict resolution and version ordering apply to direct
      and transitive dependencies alike, checked after resolution; the publication gate compares our own versions
      with a small private type (gradle-plugins `c488ade`, in 1.0.63).
   3. git-version: dropped from the seven repos that never read it; the two services tag images from a lazy
      `git rev-parse HEAD`.
   4. `bcpkix` and `bcutil` dropped from swissknife (only `bcprov` is used).
2. **Why:** the alternatives report ([alternatives.md](alternatives.md)) found each removal loses nothing; semver4j’s
   last release is from 2019 and it sat on every repo’s build classpath. CHANGES.md sections 4 to 6.
3. **Strictly better:** an IPv6 client no longer gets 400 from the gateway; IP literals over 64 characters or with an
   IPv6 group over four digits are refused; the token cache expires on the gateway’s clock.
4. **Changed:** a Swagger 2 specification is refused (all 14 workspace specifications were 3.1).
5. **Back in the images through Pulsar:** Pulsar v5 brings Guava, `bcpkix` and `bcutil` back into the service images
   (section 1, item 4.5).
6. **Considered and not done:**
   1. Replacing Bouncy Castle with the JDK’s own ML-KEM, ML-DSA and AES: not done. The alternatives report suggested
      it after round-trip tests of stored key encodings, for standard APIs rather than size, since Pulsar’s client
      ships `bcprov` anyway; the plan kept Bouncy Castle because our AES, GCM and XTS-AES code uses it (row G). The
      first step, `javax.crypto.KEM`, is in [backlog-parked.md](../backlog-parked.md), “Smaller items not taken up”.
   2. Removing swissknife’s catalog entry for `guava` (33.8.0-jre), which no build uses: not done; it is listed in
      [backlog-parked.md](../backlog-parked.md), “Smaller items not taken up”.
   3. Keeping the stub NATS adapter out of the modulith image, which row G listed: not done, and no commit addresses
      it; `jnats` and swissknife’s `nats-client` are still in the image ([backlog-parked.md](../backlog-parked.md),
      “The stub NATS adapter in the modulith image”).
7. **Commits:**
   1. swissknife: `bde2150f`, `6beb7b39`, `a005b348`, `67d4aae6`, `1126be67`; git-version `f2a95aef`.
   2. pillar: `f2dd807`, `ca7f945`, `4a6b353`. gradle-plugins: `c488ade` (semver4j), `69252e7`.
   3. element-service-example `a850a87`, modulith-example `f08b39e`; git-version also dropped in lattice `ed53f91`,
      tools `a4996c2`, acme-schema-catalogue `dcdbc2b`, examples `3cba19a`, facts `d9ceea9`.

### 5. CycloneDX instead of the SBOM script (G1)

1. **What was done:** [cyclonedx-init.gradle](../../scripts/cyclonedx-init.gradle) (about 400 lines replaced) applies
   the CycloneDX plugin 3.6.1 twice; the licence audit in tools reads the repo’s CycloneDX SBOM.
2. **Why:** a maintained plugin with configuration-cache support that resolves licences through parent POMs; the
   same coordinates (1,548 in the comparison; every SBOM matched the old snapshot, 1,447 audit and 1,218 shipped).
3. **Commits:** workspace `6e38e64`, `ca158c6`, `91fab34`; tools `4014fb3`, `197ab6b`; modulith-example `3a74213`.
4. **Other files touched:** [run-generate-sbom.sh](../../scripts/run-generate-sbom.sh), and
   `scripts/run-generate-license-snapshot.sh` (deleted).

### 6. Netty alignment and floors

1. **What was done:** the Kotlin library convention aligns every `io.netty` 4.x module on one version (1.0.71); the
   `io.netty` floor is 4.2.20.Final (GHSA-6xv6-9mgg-mfvc, netty-handler mTLS bypass); `netty-tcnative` has its own
   2.0.87.Final floor on its 2.0.x line, covering the family by name prefix.
2. **Why:** Pulsar v5’s `async-http-client` kept `netty-codec-http2` at 4.2.21.Final beside 4.2.22.Final; the old
   group floor would have forced `netty-tcnative` onto a 4.x version that doesn’t exist. The element image now holds
   every Netty module at 4.2.22.Final.
3. **Commits:** gradle-plugins `7dd5830`, `47870b4`, `ff725df`, `94536bb`, `87231cc`, `b783385` (1.0.67),
   `ea66ad1` (1.0.69), `4a9c58b`, `52566f4`, `e3154ac` (1.0.71).

### 7. Jib: the whole runtime classpath in the image (gradle-plugins 1.0.70)

1. **What was done:** Jib’s layers already held every runtime file but its classpath only the `.jar`s; the
   convention now adds each non-jar file to the image’s extra classpath, and an entry no image can hold fails the
   build.
2. **Why:** Pulsar v5’s BookKeeper `circe-checksum` is published only as a `.nar`; without it every publish from a
   container failed. Found by the Pulsar landing’s image checks.
3. **Considered and not done:** our own configuration-cache-compatible image task on `jib-core`, which would unblock
   Gradle 10 on our side: not built. Jib’s upstream fix (pull request 4535) is open, and the alternatives report
   recommends building it only if that fix hasn’t landed when Gradle 10 nears.
4. **Commits:** gradle-plugins `149d439` (first version, staging copies), `165c886` (as landed), 1.0.70 `ab23685`.

### 8. JDK 25 images, daemon JVM, opt-ins (B)

1. **What was done:** service images on Temurin 25 pinned by digest, with native access enabled; the Gradle
   daemon’s JVM pinned to Temurin 25 in every repo; `org.gradle.tooling.parallel` explicit; the
   experimental-coroutines opt-in moved to the convention, the obsolete `Uuid` opt-in dropped; `kotlin-reflect`
   resolves to the Kotlin version.
2. **Why:** images followed the newest Temurin (27, not an LTS), a JDK we neither compiled nor tested on, and Netty’s
   restricted-method warnings were silenced only in tests. CHANGES.md section 11.
3. **Commits:** gradle-plugins `9571e37`, `b14f177`, `ae33d27`, `a895895`, `a0f45bf`, `def61be`;
   element-service-example `8a243c7`, modulith-example `336b22d`; the same daemon-JVM and `tooling.parallel` commits in
   every repo.

### 9. Newer library patterns in swissknife and its users (changes A, C, D)

1. **What was done:** strict JSON at trust boundaries; one request-body limit (413, and 400 or 408 for a body that
   can’t be read whole); the time zone from the caller (kotlinx-datetime 0.9); response bodies validated by the
   Atlassian validator’s own OpenAPI 3.1 checks, our json-sKema substitute deleted; `kotlinx-coroutines-debug` and
   `-jdk8` no longer shipped; `newJKSJwtProcessor` deleted; Kotlin 2.5’s return-value checker satisfied; Avro’s
   `addTypes(Iterable)`; the validator’s renamed coordinate; the NATS test image pinned; pillar and the services
   parse strictly, refuse numbers that would narrow, decompress gzip within the limit, and answer lens failures with a
   body instead of a reason phrase.
2. **Why:** the adoption report’s ranked items 1 to 14 ([README.md](README.md)), approved by the owner. Designs:
   [change-a-designs.md](change-a-designs.md); CHANGES.md sections 8 to 11.
3. **Strictly better:** malformed JSON (trailing garbage, unquoted keys, trailing commas, lone surrogates) is refused
   before the schema check; a refusal names the kind and position, never the text; silent number narrowing is
   refused by name; inline `const` is validated again (the substitute dropped it); a lens failure text with a line
   break no longer turns a 400 into a 500.
4. **Changed:** a plain body over `1MiB` now gets 413 where it used to be accepted (owner approved item 4).
5. **Also landed alongside:** Jackson 3.1.10 for three CVEs (1.0.101, `71e459a4`); the plain log format escapes line
   breaks and control characters so a request can’t forge log lines (1.0.103, `a28612ef`, `fa8d96d3`).
6. **Considered and not done:**
   1. Replacing org.json with kotlinx-serialization or Jackson’s tree: rejected. A probe showed kotlinx-serialization
      is less strict than org.json’s strict mode (it accepts `0x1F` and duplicate keys), and the switch would touch
      270 files ([alternatives.md](alternatives.md)).
   2. Replacing jose4j with Nimbus: deferred until Nimbus 11.0 ships a released ML-DSA, which our tokens use.
   3. Keeping swissknife’s time wrappers, reshaped to take the zone as a context parameter: rejected
      ([change-a-designs.md](change-a-designs.md), section 3). About 16 files would need a zone in scope, for wrappers
      over a one-line library call.
   4. OpenTelemetry, which both services ship with its only call commented out (item 15): kept as it is (owner,
      28 December 2026).
   5. The adoption report’s smaller items on Micrometer’s meter-name collisions, Yauaa’s client hints, the JDK’s
      `javax.crypto.KEM` and a schema compatibility check in acme-schema-catalogue: not taken up, with no decision
      recorded ([backlog-parked.md](../backlog-parked.md), “Smaller items not taken up”).
7. **Commits:**
   1. swissknife (1.0.100): `fa973752`, `24e53952`, `9d01e80f`, `6e15ff5e`, `6d4f0ea5`, `be85f6c4`, `67f84160`,
      `ea3e7006`, `91afd4ed`, `84ded80f`, `651036d2`, `5df31855`, `6f3516d9`, `3a03043b`, `390269fc`, `ab4703e3`,
      `2b570626`, `e8b128de`.
   2. pillar (1.0.68): `0ad648e`, `f4e6ba4`, `ebf39e1`, `67387c3`, `88be97f`, `edca4c3`, `22393a1`.
   3. element-service-example: `52ed032`, `72a4cf6`, `ca0e157`, `10466e3`, `a63b7af`; modulith-example: `aebcc7f`,
      `badf0b7`, `7d1eb7c`, `8fe84c5`.

### 10. The failure policy everywhere (J1–J10)

1. **What was done:** the `kotlin-failure-policy` module; 47 broad catches in main code moved onto it; the
   `…OrFailure` functions built without a catch; both log formats read failures through helpers that never throw; the
   processor’s last resort on `suspendCatchingEverything` (J5); tests capture failures through the policy (J8);
   `verifyFailurePolicy` in every build (J9); the Pulsar and SQL sites and `suspendRethrowingAfter` (J10).
2. **Why:** hand-written catch-alls lost fatal failures and cancellation (pillar’s processor retried an
   `OutOfMemoryError` for ever; `runCatching` swallowed interruptions). Design:
   [failure-policy-sweep-design.md](../failure-policy-sweep-design.md), whose section 9 lists every behaviour change;
   CHANGES.md section 16.
3. **Strictly better (from the design’s section 9):** fatal failures pass on everywhere; interruptions are kept;
   cleanup rolls back on an `Error` too and a failing rollback no longer replaces the original failure; one throwing
   readiness check fails only itself; `Throwable.causes` ends on an unreadable cause instead of throwing.
4. **Considered and not done:**
   1. Retrying a `StackOverflowError` or other `Error` while decoding, as the Pulsar design’s first table did:
      rejected (lead, 29 December 2026). A retry reuses the same stack and heap, so it can never succeed, while a
      consumer that halts is visible and restarts with more.
   2. Leaving test source sets outside the check: rejected (owner, 29 December 2026); `verifyFailurePolicy` covers
      every source set.
   3. A rule refusing empty failure handlers (`getOrElse {}`, `onFailure {}`): parked, as it is a gap in a check, not
      a defect found in the code ([backlog-parked.md](../backlog-parked.md), “J9 follow-up”).
   4. The J5 and J10 reviewers’ findings on code already on main before this work: parked by the owner as outside the
      goal ([backlog-parked.md](../backlog-parked.md), the J5 and J10 entries).
5. **Commits:**
   1. swissknife: J1 `ca19802e` (and `67710519`, `70c73470` from change A); J1b `8d24161f`; J1c `89f71222`;
      J2/J3 `bbd220ed`, `458ba410`; J4 `5cf3ad6d`; J8 `ff156343`, `0e603da3` (merged `aead9385`); J10 `02b5db42`,
      `538439a5`, `2072a84c`, `c2e13d07`, `62436375`, `b0777ac1`, `bddc3ae3`, `5ebeca50`, `89893600`, 1.0.112
      `617cb713`.
   2. pillar: J6 `3673ff8`, `12f12de`; J8 `850f731`; J5 `4ad71fa`, `70f6e6f`, `4e6b273`.
   3. gradle-plugins: J9 `52b5847`, `8a14144`, `3a47229`, `f5ecf90`, 1.0.72 `07e7e2a`.
   4. J7: lattice `96b7a5e`, modulith-example `ad427d3`, element-service-example (merged `0b1477c`), tools `9a0549e`,
      `a386e20`; workspace J5w `181520c`.
6. **Other files touched:** test sources in every repo (J8, about 190 sites), and gradle-plugins’
   [ARCHITECTURE.md](../../gradle-plugins/ARCHITECTURE.md) (“What fails the build”).

### 11. Typed refusals, halting on fatal failures, and caps on recursive readers (K-b, K5, K6, K11)

1. **What was done:**
   1. K-b: every 4xx and 5xx body is `application/problem+json` with a stable reason; `ApiError`, `ErrorCode` and
      `Error.withMessage` gone; every API spec declares the catalogue’s schema per reason.
   2. K5: Jetty’s error page replaced by the fixed problem body (it showed the exception and Jetty’s version);
      numbers written as text bounded before parsing.
   3. K6: a fatal failure while serving halts the process through its one halter; JSON Schema validation refuses
      nesting deeper than 32 (a parameter with that default since batch K, section 17), JWT claims deeper than 512.
   4. K11: schemas checked free of `$ref` cycles and within validation’s depth; a pattern may use one variable-width
      quantifier; User-Agent analysis capped (its gate removed in batch L, section 18).
2. **Why:** K6 halts on a `StackOverflowError`, so every recursive reader of request input had to be bounded first;
   K-b follows api-and-sdk-design rule 14. Designs: [backlog-k-design.md](../backlog-k-design.md),
   [k6-fatal-errors-in-requests-design.md](../k6-fatal-errors-in-requests-design.md); CHANGES.md sections 12 to 14.
3. **Changed:** every client sees a new error body format; a content type no lens accepts gets 415 with a body (it got
   an empty one); a User-Agent beyond K11’s caps gets an unknown client (Review first, item 27).
4. **Considered and not done:**
   1. Halting from K5’s error handler, an http4k filter or a JVM-wide uncaught-exception handler instead of the
      outermost Jetty handler: rejected ([k6-fatal-errors-in-requests-design.md](../k6-fatal-errors-in-requests-design.md),
      appendix B). Each misses failures in response bodies, and a filter can be left out of a chain.
   2. An absolute URI under a domain we own for a problem’s `type`: rejected for `/problems/<code>`, since clients
      switch on the value and never fetch it ([backlog-k-design.md](../backlog-k-design.md), “Decision records”).
   3. K-a (memory held by requests in flight), K7 (failing response bodies), K8 (org.json’s unbounded constructors),
      K10 (`$` in schema patterns) and K12 (`uniqueItems` on crafted strings): parked by the owner as outside the goal,
      as each was already there before this work or adds a rule of our own ([backlog-parked.md](../backlog-parked.md)).
   4. K5’s data-class sweep: dropped (owner: the data-class rule belongs to another project, not these Kotlin
      libraries); the plan is kept in [k5-data-class-sweep-plan.md](../k5-data-class-sweep-plan.md).
5. **Commits:**
   1. swissknife: K-b `14a5980a`, `c2e0f00c`, `94a47fe8`; K5 `6f58ed0c`, `05681c95`, `cd299304`, `f9f28a03`,
      `7e095f74`; K6 `6cd331e8`, `9032c427`, `02bf88a1`, `b153c45f`, `1693ae67`, `fa5477f5`; K11 `cafb6800`,
      `1dbd5f81`, `21f628c4`, `10933d90`, `2700a90e`, `45869008` (merged `5ae9f152`).
   2. pillar: K-b `189df93`, `be4648c`, `b37c3de`, `3bd5564`; K6 `14fe1af`, `91a9243`; K11 `8e0b5be`.
   3. acme-schema-catalogue: `8baacee`, `906004d` (`HttpFailure.json` replaces `ApiError.json`).
   4. element-service-example: `bbe08ff`, `949fddb`, `0e333a0`, K6 `9cfbd14`, `0a59a87`, `d36022f`;
      modulith-example: `33a3fc7`, `58cbe9b`, `2993238`, K6 `3a4e067`, `b9feb13`, `434e366`.
6. **Other files touched:** `swissknife/modules/web`, `swissknife/modules/json/utils` (schema rules),
   `pillar/modules/web`, and both services’ `api.yaml` (examples now write client versions and currency units as
   text, as the catalogue requires: element `29b6e95`, modulith `760bfda`, `93016ec`).

### 12. YAML configuration in its own module (K9)

1. **What was done:** YAML reading moved from `configuration-http4k` to `configuration-yaml`; `StandardEnvironment`
   takes sources as environments; a build check keeps Jackson, YAML and kotlin-reflect off `configuration-http4k`.
2. **Why:** no starter reads YAML, but every starter carried Jackson 2, SnakeYAML and kotlin-reflect (about 7.5 MB).
   Design: [k9-yaml-configuration-design.md](../k9-yaml-configuration-design.md); CHANGES.md section 15.
3. **Strictly better:** an unreadable YAML source is refused naming source, line and column; two keys naming one
   setting are refused.
4. **Back in the images through Pulsar:** the migrator images lose those jars; the service images carry Jackson 2 and
   SnakeYAML again through Pulsar v5 (section 1, item 4.5).
5. **Considered and not done** (the design’s “Options considered”):
   1. Jackson 3’s YAML module: rejected. It changes the parser, and so some values at the edges, and grows every
      service image, while keeping YAML in images that read none.
   2. Removing YAML support: rejected, as an API with no caller in the workspace isn’t dead code in our libraries.
   3. Java properties files: rejected. It changes the format, and the lenient parser hides typos.
6. **Commits:** swissknife `acd8d25c`, `bf873776`, `7c5a1ac5`, `7d56c986`; problem types back to data classes
   `2b5216fc` (1.0.111).

### 13. JWT clock, BOM alignment, content type, type parameters (K2, K3)

1. **What was done:**
   1. K3: `JwtProcessor.readAndVerify` takes the time to judge expiry, not-before and issued-at against; the gateway
      passes its injected clock; one jose4j builder per verification; the gateway logs a refused token by its error
      codes, never jose4j’s message; a `check` task fails when a module a BOM in the graph manages resolves to another
      version (gradle-plugins 1.0.66).
   2. K2: a response body without `Content-Type` is a contract failure (`validation.response.contentType.missing`);
      single-letter type parameters renamed in 15 files.
2. **Why:** jose4j read the system clock while the gateway used the injected one; a BOM family split across versions
   fails at run time; a contract test passed a response its specification didn’t describe.
3. **Strictly better:** expiry is judged on one clock; tokens’ claims no longer reach the gateway’s log through
   jose4j’s messages.
4. **Note:** both landed with the combined landing of 29 December 2026; the plan listed them as parked until
   30 December 2026, 17:08 GMT, by mistake.
5. **Commits:** swissknife `8c2f4997`, `d9780438`, `78cf20cc`, `33abf998`, `377c9b02` (merged `05f20723`,
   `bc9fd2e8`, in 1.0.105); pillar `5dbc257`, `9478dd0`, `12f12de`, `f21983f` (merged `0fee10c`); gradle-plugins
   `720aa1b`, `6877e81`, `65af3fb` (merged `88eae28`); workspace `bdf7d22`, `8aa0cc6` (CONTEXT.md).

### 14. Supply chain and update flow (H, K4)

1. **What was done:** catalog, Gradle-wrapper, container-image and base-image updates adopt a release only after
   seven days, with expiring overrides in [release-age-overrides.txt](../../policy/release-age-overrides.txt); the
   base image never moves back to an older digest; test images (Postgres, Pulsar, Keycloak, NATS) pinned by digest;
   daemon JDKs installed from Homebrew casks instead of an unchecked download; the update summary lists what was held
   back; gradle-plugins’ publication gate fixed after G1 refused every publish (1.0.64).
2. **Why:** updates adopted a release the moment it appeared; the alternatives report cites malicious Trivy releases
   published with stolen credentials in March 2026, which a digest pin doesn’t guard against.
3. **Commits:** gradle-plugins `2dde354`, `a55b32b`, `4261b95`, `febc00c`, `7f4847a`, `cb8a417`; swissknife
   `8a191f98`, `c23128cf`, `1c4da619`, `1c413ed8`; workspace `d16b833`, `9a8e42e`, `888c6e6`, `724e954`,
   `28553ac`; element and modulith record their base-image digests (`bbb9f79`, `1be673b`); facts’ own
   `scripts/update-gradle.sh` holds a Gradle release for seven days too (`258de69`, `2b0c07d`).

### 15. Decision records and workspace rules

1. Change E: stay on Gradle 9 until Jib stops calling `Task.getProject()` at execution time, decision 14 in
   modulith-example’s [gradle-configuration-speed-plan.md](../../modulith-example/docs/gradle-configuration-speed-plan.md)
   (modulith `924bf8d`, `dce8d0e`).
2. New workspace rules in [CONTEXT.md](../../CONTEXT.md): the repos are templates with no deployed systems or data
   (`e308909`); tests capture failures through the failure policy (`d8d4869`); a change touching publishing runs a
   real publish in its final check (`1a9792f`); a library’s flaws get a safe default and one line of docs
   (`7ef8e36`); an API with no caller isn’t dead code in our libraries (`67c083c`).

### 16. Before the library mandate (27 December 15:26 to 28 December 04:47)

The window opens with a separate pass, from modulith-example’s
[service-shape-refactoring-plan.md](../../modulith-example/docs/service-shape-refactoring-plan.md) (its D-numbered
decisions) and [gradle-configuration-speed-plan.md](../../modulith-example/docs/gradle-configuration-speed-plan.md):

1. **Service shape (swissknife 1.0.86 to 1.0.96, pillar 1.0.63 to 1.0.65):** `Generators` replaces
   `CoreDataGenerator`; `ModuleHost` and a managed shutdown that throws once at the end; clients created as
   `newClient(environment).withReadinessCheck()`; readiness probes bounded, one check in flight per component;
   typed settings with declared defaults, unknown keys under a configured root refused; the process halter’s grace
   period from the environment; `LocalWebService` and `web-service-utils` removed. Both services adopted each release.
2. **Gradle speed:** daemon on, file-system watching off, configuration-cache problems fail, idle daemons exit after
   30 minutes, every Jib task without the configuration cache, companion extensions enabled (gradle-plugins 1.0.61).
3. Each repo also carries two commits titled “WIP” (28 December, 09:13 and 17:47) holding dependency version bumps
   from update passes (for example Pulsar 5.0.2 and kotlinx-datetime 0.9.1 in swissknife `a50710b8`).

### 17. The owner’s review round: batch K (30 December 2026)

1. **What was done:**
   1. Schema validation’s nesting depth is a parameter, `maxNestingDepth`, defaulting to 32
      (`DEFAULT_MAX_VALIDATED_NESTING_DEPTH`, renamed from `MAX_VALIDATED_NESTING_DEPTH`), on `JsonSchema.validate`,
      the body lens’s `map`, `ExamplesSchemaComplianceRule` and the `compliesWith` assertions;
      `BoundedSchemaNestingRule` is a data class taking the same depth, so a service raising it checks its schemas
      against it (Review first, item 30). It is a code parameter, with no setting behind it.
   2. Pillar’s consumer factories, called without a customiser, apply `eventConsumerCustomization()`
      (`messaging-pulsar-conventions`): swissknife’s consumer customisations with a new subscription starting from the
      latest message. Producers keep swissknife’s defaults (no batching, ZLIB), and swissknife’s own consumer default
      stays the earliest message (Review first, item 8).
2. **Why:** the owner asked for the depth to be configurable, 32 by default, shared by the schema rule, and for
   pillar’s consumers to start from the latest message; the Pulsar migration (`513124d`) had moved them to the
   earliest without the owner asking.
3. **Considered and not done:** consumers no longer requiring the client’s message size limit, which the plan listed
   for this batch. The owner kept the check, as Pulsar’s consumer uses the limit to bound a message’s memory;
   consumers still call `requiredMessageSizeLimit()`.
4. **Commits:**
   1. swissknife: `5b9b697e`, `4569a036` (a test comment), 1.0.113 `e31d29f6`.
   2. pillar: `7f200cb` (latest start), `5092f4b` (onto swissknife 1.0.113’s depth), 1.0.76 `1cbb24d`.
   3. modulith-example `106deb0`, element-service-example `e3c3012`, examples `f524f05` (onto swissknife 1.0.113 and
      pillar 1.0.76).

### 18. The owner’s review round: batch L (31 December 2026)

1. **What was done:**
   1. The User-Agent analysis gate removed: every User-Agent within the caps is analysed inline, with no permits, no
      wait and no count or log of skipped analyses; the length, punctuation and nesting caps stay, checked before
      Yauaa runs (Review first, item 27).
   2. The analyser built at start again: `YauaaClientInfoAnalyzer` is back to a `private object` whose Yauaa analyser
      is built eagerly, so Yauaa’s rules load on the first reference to `ClientInfoAnalyzer.instance` (pillar’s
      `GatewayInvocationContextFilter`, built while a gateway service wires its filters at start), as before K11.
   3. The processor’s four “retried in place” tests assert the source’s reports: `ProcessingFailed` with the attempt,
      the delay and when it came, then `ProcessingEnded`, recorded by a `SourceReportsSpy` over a 5-second window
      (Tests to review, entry 16).
2. **Why:** the owner removed the gate (“Keep it unchecked … we can do this at gateway level at some point. Remove the
   limit”) and decided the analyser is built at start, as before K11; the retry tests are backlog-weak-tests.md’s
   entry 1, which the owner approved.
3. **Considered and not done:**
   1. K13 and K14, which warmed the analyser at start and moved analyses onto a bounded pool: dropped. They
      compensated for the gate, which is gone; the revised K13 design is kept, unreviewed, on workspace branch
      `k13-design`.
   2. A test showing an unknown version processed once the handler handles it: written (`45069d9`) and dropped in
      review (`0b32739`), as no production handler gains a type while its processor runs.
4. **Commits:**
   1. swissknife: `9815f5cc` (gate removed), `937e3b13` (analyser built at start), 1.0.114 `6036f693`.
   2. pillar: `45069d9`, `0b32739` (retry tests), 1.0.77 `6641cbf` (swissknife 1.0.114).
   3. modulith-example `2ac43ab`, element-service-example `54ede89`, examples `a8ecf8e` (onto swissknife 1.0.114 and
      pillar 1.0.77).

### 19. A warnings summary at the end of every build and update (31 December 2026)

1. **What was done:** every workspace flow that builds or updates ends with a “Warnings” summary: the warnings the
   run’s Gradle invocations reported, each once, grouped by kind (Kotlin, Java, Gradle deprecations, other) with a
   total per kind. Compiler warnings are listed per repository with their file and line (the first 20 per
   repository, the rest counted by diagnostic); a deprecation or other build warning appears once, with the
   repositories and tasks that reported it. Up-to-date tasks report nothing, so the summary shows what the run
   executed; `--no-cache` shows everything. A summary that can’t be made says the warnings are unknown, and never fails
   the run.
2. **Where:** [build-warnings.sh](../../scripts/build-warnings.sh) reads the problems report each Gradle invocation
   writes. [workspace.sh](../../scripts/workspace.sh) keeps a copy of each report around every recipe, and
   [verify-service-images.sh](../../scripts/verify-service-images.sh),
   [publish-if-changed.sh](../../scripts/publish-if-changed.sh) and each repository’s `scripts/update-gradle.sh` keep
   the report of a Gradle invocation that the next one would overwrite. The workspace’s [README.md](../../README.md)
   describes it; [test-build-warnings.sh](../../scripts/test-build-warnings.sh) tests every hook and the pipeline
   wiring.
3. **Why:** Gradle overwrites a repository’s problems report on each invocation that reports problems, so a run’s
   warnings were spread across its logs and lost from one step to the next, with no single place to read them.
4. **Considered and not done:** facts’ `scripts/update-gradle.sh` has no hook, since facts is unwired from the
   workspace flows; the licence audit’s own tool build and the summary steps are not counted.
5. **Commits:** workspace `cedcc4a`, `03659e7` (fix round: a freshness check that holds under macOS’s
   `/bin/bash` 3.2, Kotlin under Gradle’s compilation group). `scripts/update-gradle.sh`: swissknife `dd2c1a6e`,
   pillar `73a7fdd`, gradle-plugins `0a88e78`, element-service-example `ad38f13`, modulith-example `08f2745`,
   examples `1508f5b`, lattice `6e99d8f`, tools `949a495`, acme-schema-catalogue `c95e615`.

### 20. One shape for coroutine tests (swissknife 1.0.115, pillar 1.0.78)

1. **What was done:**
   1. Coroutine tests that need no virtual time are plain JUnit `suspend fun` tests, and test-utils’ `test { }`
      helper (`execution/utils/RunTest.kt`, `runBlocking` with a 20-second timeout) is deleted.
   2. A test that set its own timeout keeps it as `withTimeout`; one that used the helper’s scope runs in
      `coroutineScope`.
   3. `testWithInvocationContext` and `testWithInvocationLoggingContext` are suspend functions that only put the
      invocation context in scope, with no `runBlocking`, coroutine context or timeout of their own (Review first,
      item 31).
   4. `runTest` stays where a test relies on virtual time (8 files in swissknife).
   5. Tests delegating to a helper declare `Unit`, so a change to the helper’s type can’t silently make them stop being
      tests.
   6. element-service-example, modulith-example and examples moved onto swissknife 1.0.115 and pillar 1.0.78; lattice
      and facts moved their own helpers off `test { }` while staying on their swissknife versions.
2. **Why:** the owner asked for one shape for coroutine tests (31 December 2026). JUnit 6 runs `suspend fun` tests
   itself, and the adoption report counted three shapes in use: 19 `suspend fun` tests, about 160 on the `test { }`
   helper and 55 on `runTest` ([language-build-test.md](language-build-test.md), row 10).
3. **Changed:**
   1. A test without its own bound now ends at JUnit’s default timeout, 2 minutes as gradle-plugins’ test convention
      sets it, instead of the helper’s 20 seconds (10 for `testWithInvocationContext`).
   2. A published test-kit change: `test { }` is gone, and `testWithInvocationContext` lost its `context` and
      `timeout` parameters and is a suspend function.
4. **Considered and not done:** moving the virtual-time tests off `runTest`. They rely on its virtual clock, and as
   plain suspend tests they would wait in real time.
5. **Commits:**
   1. swissknife: `b13dee77`, `4dea5966`, `77d32fe7`, `565a9723` (review fixes), 1.0.115 `46c5c583`.
   2. pillar: `80caf7c`, `1c8aff1`, `51fc4c5`, 1.0.78 `28eb924`.
   3. element-service-example `5e7bd43`, `67df39d`, `067ee67`, `917324a`; modulith-example `63d7b4a`, `3be4732`,
      `72925e5`, `093c189`, `029191d`; examples `c738451`, `55bdeb7`, `c53ff03`, `16e4078`; lattice `457bc7d`,
      `8e31f62`; facts `819ec8c`, `725f41a`, `f388dfa`.

### Version list (the “Record the … publication” commits)

1. gradle-plugins: 1.0.63 (G1, B, H), 1.0.64 (publication gate), 1.0.65 (HikariCP as SQL), 1.0.66
   (K3’s BOM alignment check, K4), 1.0.67 (Netty floors), 1.0.68 (API records step 1, later removed), 1.0.69, 1.0.70
   (Jib, API records removed), 1.0.71 (Netty alignment), 1.0.72 (J9).
2. swissknife: 1.0.99 (Flyway), 1.0.100 (A), 1.0.101 (Jackson CVEs, N), 1.0.102 (G2), 1.0.103 (log escaping),
   1.0.104 (Swagger 2 out), 1.0.105 (JDBC, J1–J4, J8, Pulsar steps 1–4, K2–K4), 1.0.106 (K-b, refused dispatch),
   1.0.107 (K5), 1.0.108 (K6, K9), 1.0.109 (K11), 1.0.110 (Pulsar v5), 1.0.111 (follow-ups), 1.0.112 (J10),
   1.0.113 (batch K: validation depth as a parameter), 1.0.114 (batch L: the User-Agent gate removed, the analyser
   built at start), 1.0.115 (one shape for coroutine tests).
3. pillar: 1.0.68 (C), 1.0.69 (G2), 1.0.70 (K3, J6, J8, Pulsar step 1), 1.0.71 (K-b), 1.0.72 (K6), 1.0.73 (K11),
   1.0.74 (Pulsar v5), 1.0.75 (J5, J10), 1.0.76 (batch K: consumers start from the latest message), 1.0.77 (batch L:
   swissknife 1.0.114, the processor’s retry tests), 1.0.78 (swissknife 1.0.115, one shape for coroutine tests).
4. acme-schema-catalogue 1.0.22 and 1.0.23 (K-b); lattice 1.0.46.

## Considered and not done, across the work

Each section above lists what was considered and not done in its area. These belong to no one section:

1. **Parked by the owner as outside the goal** (30 December 2026). The goal is the library work, keeping every
   behaviour unless the change is strictly better; each parked item was already there before it, or adds a rule of
   our own. K-a, K7, K8, K10, K12, F2, the J5 and J10 reviewers’ findings on code already on main, and the J9
   empty-handler gap, each with what we’d do and why: [backlog-parked.md](../backlog-parked.md).
2. **API records:** scrapped by the owner (no breaking-change checks on their own libraries). Step 1 shipped in
   gradle-plugins 1.0.68 and was removed in 1.0.70: [api-records-design.md](../api-records-design.md).
3. **K5’s data-class sweep:** dropped (section 11, item 4.4).
4. **K13 and K14:** dropped with the User-Agent gate (section 18, item 3.1).
5. **OpenTelemetry:** kept as it is (owner, 28 December 2026).
6. **Gradle 10:** not adopted, as Jib 3.5.6 still calls `Task.getProject()` at execution time (section 15, item 1).
7. **assertk to Kotest assertions:** not switched. It would touch 280 files in 135 modules for a test-only gain; the
   alternatives report recommends switching only if a Kotlin release breaks assertk or a fix we need doesn’t ship.
8. **facts:** unwired from the workspace flows, so it takes no release after gradle-plugins 1.0.72 and swissknife
   1.0.112. Its `main` holds the owner’s edits (Gradle 9.9.3, named context parameters in the exercise’s test,
   `84c8db3`), committed as they were, with the G1 branch `library-adoption-g1` on top (`d9ceea9` to `55c8f19`), and
   its tests off the `test { }` helper (section 20).
9. **Still open, outside the record:** where the services’ consumers start, the stub NATS adapter in the modulith
   image, the unused `guava` catalog entry and the adoption report’s smaller items not taken up are in
   [backlog-parked.md](../backlog-parked.md).
