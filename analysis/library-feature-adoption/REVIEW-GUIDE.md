# Review guide: what changed since 27 December 2026, and where to look

> Written 30 December 2026, 16:58 UTC, for the owner, from `main` of every repository in
> /Users/msollecito/coding/workspace, the plan ([README.md](README.md)) and the change list ([CHANGES.md](CHANGES.md)).
> Where the plan and the code disagree, this guide follows the code and says so. CHANGES.md has the code examples
> (before and after); this guide doesn’t repeat them and links to its sections instead.

Every repository’s `main` now carries the library switches the owner asked for: Liquibase became Flyway; R2DBC, Spring
and Reactor became JDBC with HikariCP on virtual threads; the Pulsar client moved from v4 to v5 on native scalable
topics; Guava, semver4j and git-version left our own code and builds; the hand-written SBOM script became the
CycloneDX Gradle plugin, with Bouncy Castle kept. Around them, the code moved onto the current libraries’ patterns
(strict JSON at trust boundaries, one request-body limit, the time zone from the caller, the OpenAPI validator’s own
3.1 checks, JDK 25 images), every broad catch moved onto one failure policy with a build check that keeps it so
(J1–J10), and a set of security and robustness fixes landed (typed `problem+json` refusals, a halt on fatal failures
while serving, caps on recursive readers, YAML in its own module, a JWT clock, a seven-day release age). Final
versions: gradle-plugins 1.0.72, swissknife 1.0.112, pillar 1.0.75, acme-schema-catalogue 1.0.23 and lattice 1.0.46;
modulith-example, element-service-example and examples build on swissknife 1.0.112 and pillar 1.0.75; lattice and
tools stay on swissknife 1.0.105 (nothing after it touches them) and use gradle-plugins 1.0.72.

## Review first

Ranked by what a mistake would cost: concurrency and message loss first, then failure handling, SQL transactions,
build logic that changes what the images hold, and licence policy.

1. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/PulsarStreamMessageConsumer.kt
   1. What: new. The ordered consumer over one v5 Stream consumer per topic: a pump per topic, decoding on the
      receiving side, one in-flight message that survives a cancelled `receive()`, held skips, exact-repeat dedup,
      and closing itself (so `receive()` throws) when any of its coroutines fails.
   2. Why first: every event every service consumes passes through it, it runs on Pulsar’s threads and the caller’s at
      once, and a mistake here acknowledges a message that was never handled.
2. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/TopicAcknowledgements.kt
   1. What: new. Builds each acknowledgement vector from what the consumer handed over, instead of using v5’s own
      vector, and holds a skip until acknowledging it can’t cover a message still being handled.
   2. Why: this is the line between “cumulative acknowledgement” and silent message loss (v5’s vector can name a
      message of another segment that is still queued).
3. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodeFailure.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/DecodeRow.kt
   1. What: new. The table of exact exception classes that decide skip (acknowledge and log) or retry in place.
   2. Why: a wrong row turns a transient failure into a dropped message. It matches Pulsar’s and Avro’s exception
      shapes, Guava’s included, so it has to be re-read on every Pulsar or Avro upgrade.
4. /Users/msollecito/coding/workspace/pillar/modules/messaging/implementation/src/main/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessor.kt
   1. What: a missing or unsupported event type now retries in place instead of halting; each attempt runs under the
      failure policy, so a fatal failure halts; the last resort halts even during a stop (J5); retries are reported
      to the message’s source.
   2. Why: it decides, for every message of every service, between retrying for ever and halting the process.
5. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/internals/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/internals/ConsumerInternals.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/internals/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/internals/AssignmentInternals.kt
   1. What: new. The one module that reaches v5 internals by reflection: the receive queue’s size, the acknowledgement
      vector, message positions and the assignment listener (installed as a proxy). Each call returns
      `Reached.Applied` or `Reached.Refused`; everything but the broker-entry index fails closed.
   2. Why: a Pulsar patch release can move any of it; the no-broker contract test in each starter is what catches it.
6. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/PartitionAssignments.kt
   1. What: new. The partition-assignment-aware consumer’s bookkeeping: assigned and unassigned events per segment,
      under one lock shared with `stop()`.
   2. Why: the most intricate locking in the change. No caller outside swissknife uses it today, so it ranks below
      the ordered consumer.
7. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarMessageProducer.kt,
   /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/SizeLimitedSchema.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPublishingFailures.kt
   1. What: chunking off (it was on), a value over the message size limit refused before sending, a full memory
      limit failing at once, and failures typed as `Refused` or `Unavailable`.
   2. Why: a value above the limit (5 MiB by default) is now refused where v4 chunked it, and element’s notifier now
      reports only an unavailable Pulsar as a downstream outage.
8. /Users/msollecito/coding/workspace/pillar/modules/messaging/pulsar/avro/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/AvroPulsarClientUtils.kt
   and /Users/msollecito/coding/workspace/pillar/modules/messaging/pulsar/json/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/json/JsonPulsarClientUtils.kt
   1. What: pillar’s factories, called without a customiser, now apply swissknife’s customisations instead of
      Pulsar’s own (pillar `513124d`).
   2. Why: a behaviour change for any caller relying on the old default: a new subscription now starts from the
      earliest message, not the latest, and producers stop batching and compress with ZLIB.
9. /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/main/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/CatchingFailures.kt,
   /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/main/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/FatalFailures.kt,
   /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/main/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/RethrowingAfter.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/main/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/CatchingEverything.kt
   1. What: new module. `catchingFailures`, `suspendCatchingFailures`, `suspendCatchingEverything`, `rethrowingAfter`,
      `suspendRethrowingAfter` (J10), and what counts as fatal, including inside JDK transport wrappers.
   2. Why: every broad catch in the workspace now goes through these; a mistake in what counts as fatal or as the
      caller’s cancellation either swallows a fatal error or turns a cancellation into a failure everywhere.
10. /Users/msollecito/coding/workspace/swissknife/modules/core/domain/src/main/kotlin/sollecitom/libs/swissknife/core/domain/lifecycle/ProcessHalter.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/core/domain/src/main/kotlin/sollecitom/libs/swissknife/core/domain/lifecycle/HaltingState.kt
    1. What: one halter per process; the first halt wins; a deadline thread forces the stop whatever fails (logging
       included).
    2. Why: K6, the processor and the starters all rely on a halt that can’t block.
11. /Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/main/kotlin/sollecitom/libs/swissknife/web/api/utils/api/FatalFailureHaltingHandler.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/main/kotlin/sollecitom/libs/swissknife/web/api/utils/api/ProblemJsonErrorHandler.kt
    1. What: new. The outermost Jetty handler hands any fatal failure to the halter; Jetty’s own error page is
       replaced by the fixed `http.server-failed` problem body.
    2. Why: before, a `StackOverflowError` or `NoClassDefFoundError` left a process serving some requests and failing
       others while reporting ready; now it halts, so every recursive reader of request input had to be capped first.
12. /Users/msollecito/coding/workspace/element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt
    and /Users/msollecito/coding/workspace/element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Starter.kt
    (modulith’s twins: /Users/msollecito/coding/workspace/modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Service.kt
    and /Users/msollecito/coding/workspace/modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Starter.kt)
    1. What: start-up order (driven adapters ready, modules started, then each module’s readiness checks, then HTTP),
       the process’s one halter passed everywhere, a failed start halts, `main` returns `Unit`.
    2. Why: this is the shape every service copies; the landing found `main` returning a `Result`, which stopped the
       image from starting.
13. /Users/msollecito/coding/workspace/swissknife/modules/readiness/domain/src/main/kotlin/sollecitom/libs/swissknife/readiness/domain/ReadinessProbes.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/service/domain/src/main/kotlin/sollecitom/libs/swissknife/service/domain/ServiceModule.kt
    1. What: readiness checks run under the failure policy; `ServiceModule.readinessChecks` lets a module offer its
       consumers; a consumer fails readiness only for what no retry fixes.
    2. Why: decides when an instance is taken out of service, and why a consumer stuck on a busy segment stays ready.
14. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/PooledSqlClient.kt
    1. What: new. The coroutine SQL client over HikariCP: one-hop calls owning their connection, the pool warm-up,
       nested transactions joining the outer one, rollback through `suspendRethrowingAfter` (J10).
    2. Why: every repository’s reads and writes go through it; the ownership hand-off between a cancelled caller and
       its task decides whether connections leak.
15. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/CancellableStep.kt,
    /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/HeldConnection.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/TransactionScope.kt
    1. What: new. How a cancelled coroutine reaches the running statement (statement cancel, or the session’s while a
       cursor fetch runs), one driver call at a time per held connection, and when a transaction is doomed.
    2. Why: R2DBC never stopped a running query on cancellation; this does, and a cancel reaching the wrong statement
       would abort someone else’s work.
16. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/connection/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/connection/ConnectionResolving.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/connection/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/connection/RefusedUrlOptions.kt
    1. What: new. Every pgjdbc URL option classified once (honoured with a value check, or refused by name); URL
       options read as the driver reads them, so a `#` can’t hide a refused one; `service` refused.
    2. Why: security-relevant parsing of configuration that can carry passwords and TLS settings.
17. /Users/msollecito/coding/workspace/swissknife/modules/sql/migrator/flyway/src/main/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabaseMigrator.kt
    and /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/migrations/src/main/resources/database/migrations/V1__create_schema.sql
    1. What: Flyway replaces Liquibase; concurrent migrators take turns on Flyway’s Postgres lock (5 minutes);
       placeholders off; the database’s Flyway settings can’t override ours. V1 is the schema, minus the unused
       questionnaire tables and two redundant indexes (L2).
    2. Why: the schema is what every repository depends on, and our own lock service was deleted in favour of
       Flyway’s.
18. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/jib/JibDockerBuildConvention.kt
    1. What: images run with `--enable-native-access=ALL-UNNAMED`; every non-jar runtime file (BookKeeper’s
       `circe-checksum` `.nar`) goes on the image’s classpath; an entry no image can hold fails the build (1.0.70).
    2. Why: without it every publish from a container failed; it changes what every service image runs.
19. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/KotlinLibraryConventions.kt
    and /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/platform/VersionLineAlignmentRule.kt
    1. What: Netty’s 4.x modules aligned on one version (1.0.71); the `io.netty` floor raised to 4.2.20.Final and
       `netty-tcnative` given its own floor (2.0.87.Final); the coroutines opt-in decided from the resolved graph.
    2. Why: decides which Netty every consumer resolves; the floors carry CVE reviews.
20. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersionRule.kt,
    /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/version/CheckMinimumDependencyVersionsTask.kt
    and /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/platform/PlatformAlignmentConventions.kt
    1. What: vulnerable-version floors as Gradle component metadata rules (semver4j gone), a check after resolution
       that nothing resolves below its floor, and a check that a BOM’s family resolves to the BOM’s version (K3).
    2. Why: G1’s review found a `strictly` or enforced-platform version below a floor silently won; these are the fix.
21. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyRule.kt
    and /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyConventions.kt
    1. What: new (J9). `verifyFailurePolicy` refuses code that bypasses the failure policy in every Kotlin source set,
       and a dropped result is a compile error.
    2. Why: it fails every repository’s build; review what it refuses and what it lets through (the empty-handler gap
       is parked).
22. /Users/msollecito/coding/workspace/policy/license-policy.yml
    1. What: Liquibase’s FSL approval recorded (our own migrations only), then a note that no FSL dependency remains
       once Flyway replaced it, with the FSL rule stated as one owner decision per dependency; `jaxb-api`’s override
       dropped; DataSketches (Apache-2.0) and RE2/J (BSD-3-Clause) added, which Pulsar v5’s unshaded client brings.
    2. Why: the audit’s verdicts follow it.
23. /Users/msollecito/coding/workspace/scripts/cyclonedx-init.gradle
    1. What: the CycloneDX plugin, applied twice: `cyclonedxBom` for what ships, `licenseAuditBom` for what the audit
       checks; unresolved dependencies fail.
    2. Why: the licence audit and the SBOM both read from it; G1’s review found the first version changed the SBOM’s
       meaning and let the audit fail open.
24. /Users/msollecito/coding/workspace/scripts/workspace.sh
    1. What: the update flow adopts a library, Gradle or base-image release only once published for seven days, pins
       the base image’s digest without ever moving it back, lists what it held back, installs daemon JDKs from
       Homebrew.
    2. Why: decides what every update pass adopts.
25. /Users/msollecito/coding/workspace/swissknife/modules/json/parsing/src/main/kotlin/sollecitom/libs/swissknife/json/parsing/JsonParsing.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/main/kotlin/sollecitom/libs/swissknife/web/api/utils/filters/RequestBodySizeLimit.kt
    1. What: a Jackson streaming pass refuses non-RFC 8259 JSON (and lone surrogates, deep nesting) before org.json
       builds it; one request-body limit (`1MiB` default), answered 413 before any filter reads the body.
    2. Why: the trust boundary for every request body and header.
26. /Users/msollecito/coding/workspace/pillar/modules/web/api/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/utils/filters/GunZipWithinLimit.kt
    1. What: new. A gzipped body is accepted only as one well-formed member and decompressed within the body limit,
       with an `Inflater` instead of `GZIPInputStream`.
    2. Why: it decodes bytes from outside the process.
27. /Users/msollecito/coding/workspace/swissknife/modules/web/client-info/analyzer/src/main/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/YauaaClientInfoAnalyzer.kt
    1. What: User-Agents capped (256 characters, 48 punctuation, nesting 8) before Yauaa runs (K11); one beyond a
       cap gets an unknown client. K11’s analysis gate (one analysis per two processors at once) was removed on the
       owner’s decision of 30 December 2026, so every User-Agent within the caps is analysed inline, as before K11.
    2. Why: under concurrency and in a process’s first seconds, the gate gave some requests an unknown client where
       before they got their client info; the owner removed it (“Keep it unchecked … we can do this at gateway level
       at some point”). A User-Agent beyond the caps still gets an unknown client.
28. /Users/msollecito/coding/workspace/swissknife/modules/jwt/jose4j/processor/src/main/kotlin/sollecitom/libs/swissknife/jwt/jose4j/processor/JoseJwtProcessor.kt
    and /Users/msollecito/coding/workspace/pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayTokenVerifier.kt
    1. What: `readAndVerify` takes the time to judge expiry against, so the gateway verifies on its injected clock;
       one jose4j builder per verification; a refused token is logged by jose4j’s error codes, never its message
       (which repeats the claims). The plan listed this as parked K3 until 30 December 2026, 17:08 GMT; it landed (section 13).
    2. Why: a published API change on the authentication path.
29. /Users/msollecito/coding/workspace/swissknife/modules/web/api/domain/src/main/kotlin/sollecitom/libs/swissknife/web/api/domain/failure/HttpFailure.kt
    1. What: new (K-b). Every 4xx and 5xx body is an RFC 9457 problem with a stable reason name; unknown bodies read
       as `Unrecognised`.
    2. Why: it changes what every client sees on every refusal; the catalogue’s schemas
       (/Users/msollecito/coding/workspace/acme-schema-catalogue) and both services’ `api.yaml` follow it.

## Tests to review

These are the tests that pin what a caller, client, operator or consumer now sees differently from before this work,
grouped by change. Each entry gives the file and test names, the contract (“before: …; now: …”), and whether the tests
are new or changed. For a changed test, it gives what the old assertion said, from git history. The before-states come
from the old tests, the commit messages or the designs, as noted. “Weak” means the test checks that something
happened, not what came of it. Tests that pin only internal mechanics are in the short list at the end.

### HTTP: what clients see

1. **Request bodies over the limit get 413, and a stalled body gets 408**
   1. /Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HttpApiTests.kt:
      `declaring a body over the maximum size`, `sending a chunked body over the maximum size`,
      `sending a body that stops arriving`.
   2. /Users/msollecito/coding/workspace/pillar/modules/web/api/test/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/test/utils/ErrorsEndpointHttpTestSpecification.kt
      (runs in every service endpoint’s contract tests): `attempting to send a request body over the size limit`,
      `… without declaring its length`, `attempting to send a gzipped request body that decompresses to more than the size limit`.
   3. Before: http4k capped only gzipped bodies (at 10 MB); a plain body of any size reached the handler. Now: 413
      over `request.body.max.size` (`1MiB` by default) before any filter reads the body, also for chunked and
      decompressed bodies; 408 when a body stops arriving.
   4. New: swissknife `390269fc` and `ab4703e3`. The pillar three are new in `a416a5c`, where they asserted status 413
      only; `189df93` (K-b) changed them to assert the problem body
      `HttpFailure.Refused.requestBodyTooLarge(maximumSizeInBytes = …)`.
2. **A gzipped body must be one well-formed gzip member**
   1. /Users/msollecito/coding/workspace/pillar/modules/web/api/utils/src/test/kotlin/sollecitom/libs/pillar/web/api/utils/filters/StandardHttpFilterTests.kt:
      `a gzipped body of many empty members is refused with 400 before the handler reads it`,
      `a gzipped body with content after its member is refused with 400`,
      `a gzipped body whose checksum doesn't match its content is refused with 400`,
      `a gzipped body that decompresses to more than the maximum request body size is refused with 413 …`.
   2. Before: decompressed with `GZIPInputStream`, which reads concatenated members. Now: exactly one member,
      checked whole, within the body limit.
   3. New (file created in `ebf39e1`; one-member cases `edca4c3`).
3. **Malformed JSON is refused, and refusals never quote the text**
   1. /Users/msollecito/coding/workspace/swissknife/modules/json/parsing/src/test/kotlin/sollecitom/libs/swissknife/json/parsing/JsonParsingTests.kt:
      `attempting to parse text that isn't standard JSON`, `attempting to parse an object that repeats a name`,
      `attempting to parse a malformed text whose refusal could repeat part of it`, `attempting to parse bytes that aren't UTF-8`.
   2. /Users/msollecito/coding/workspace/pillar/modules/web/api/utils/src/test/kotlin/sollecitom/libs/pillar/web/api/utils/filters/correlation/GatewayInfoContextParsingFilterTests.kt:
      `an invocation context header whose JSON has content after it is rejected`,
      `an invocation context header whose bytes aren't UTF-8 is rejected`.
   3. Before: org.json, even in strict mode, accepted trailing garbage, unquoted keys and trailing commas, and its
      messages quoted the text. Now: anything RFC 8259 doesn’t allow, plus lone surrogates, is refused before parsing.
      The refusal names the kind and position, never the text. The header gets 400 with a typed refusal.
   4. New: swissknife `5df31855` (moved to `json-parsing` in `6f3516d9`; repeated names in `d539f005`); pillar
      `0ad648e`.
4. **Numbers written as text, and numbers that would narrow, are refused**
   1. /Users/msollecito/coding/workspace/swissknife/modules/json/utils/src/test/kotlin/sollecitom/libs/swissknife/json/utils/JsonExtensionsTests.kt:
      `an int written as text is refused, since only a JSON number is a number`, `a long written as text is refused, …`,
      `an int array item written as text is refused, naming the item and the field`.
   2. /Users/msollecito/coding/workspace/pillar/modules/json/serialization/core/src/test/kotlin/sollecitom/libs/pillar/json/serialization/core/time/MonthAndYearJsonSerializationTests.kt:
      `a year beyond the range of an Int is refused, not wrapped into range`; and
      /Users/msollecito/coding/workspace/pillar/modules/json/serialization/correlation/core/src/test/kotlin/sollecitom/libs/pillar/json/serialization/correlation/core/toggles/ToggleValueNumberJsonSerializationTests.kt
      (an integer toggle value beyond range or with a fraction).
   3. /Users/msollecito/coding/workspace/element-service-example/content/modules/http-event-bridge/adapters/driving/http/serialization/json/src/test/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driving/http/serialization/json/requirement/IndexJsonSerdeTests.kt:
      `an index beyond the range of an Int is refused, not wrapped into range`,
      `an index with a fraction is refused, not truncated` (the same pair sits in each of element’s three
      `IndexJsonSerdeTests.kt`).
   4. Before: `getIntOrNull`, `getLongOrNull` and `getIntArrayOrNull` parsed a number written as text, and the serdes
      wrapped or truncated silently (commit messages). Now: refused by name.
   5. New: swissknife `05681c95` (K5); pillar `f4e6ba4`; element `72a4cf6`, `df91540`.
5. **Every refusal is an `application/problem+json` body**
   1. /Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/HttpFailureResponsesTests.kt:
      `a failure is answered with its status, as problem JSON, with the body the serializer writes`,
      `a failure body that isn't problem JSON is read for no code or effect`.
   2. ErrorsEndpointHttpTestSpecification.kt (path in item 1): `attempting to perform the invocation with invalid access`,
      `attempting to use an invalid content type`, `attempting to send malformed JSON in the request body`.
   3. Before: refusals were `ApiError` JSON, plain text or empty bodies (http4k’s 415 had none). Now: an RFC 9457 problem
      with a stable reason name.
   4. Changed in `189df93`. Old assertions: `isApiErrorWithCode(code = ErrorCode.AuthenticatedAccessRequired)`;
      `response.status == UNSUPPORTED_MEDIA_TYPE`; `response.status == BAD_REQUEST`. New assertions:
      `isFailure(HttpFailure.Refused.authenticatedAccessRequired)`, `isFailure(HttpFailure.Refused.unsupportedMediaType)`,
      and an `InvalidRequest` whose failures are all located in the body. `HttpFailureResponsesTests` is new
      (`14a5980a`).
6. **Jetty’s own error page is gone**
   1. HttpApiTests.kt (path in item 1): `a fatal failure that gets past the filters is answered with the fixed server failure, …`,
      `a request Jetty refuses itself is answered with its status alone, echoing nothing and naming no server`.
   2. Before: Jetty’s page showed the failure’s class and message and Jetty’s version. Now: the fixed
      `http.server-failed` body, or the status alone, with no `Server` header.
   3. New (`6f58ed0c`, K5).
7. **A fatal failure while serving halts the process**
   1. /Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HttpApiFatalFailureTests.kt:
      `a fatal failure in an endpoint halts, naming the request's method and path but not its query`,
      `an exception in an endpoint doesn't halt`, `a fatal failure in a filter before routing halts`,
      `a fatal failure while a response's body is copied halts`, `two fatal failures at once give one halt`.
   2. /Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HealthHttpDrivingAdapterTests.kt:
      `a fatal failure a readiness check's future carries halts, …`.
   3. Before: Jetty caught every `Throwable` and kept serving while reporting ready. Now: the process’s halter halts
      it, naming the method and path.
   4. New (`6cd331e8`, K6; the health case in `b153c45f`).
   5. Weak: the endpoint case asserts status 500 and the halt, not the body.
8. **OpenAPI: Swagger 2 refused, and a response without `Content-Type` is a contract failure**
   1. /Users/msollecito/coding/workspace/swissknife/modules/openapi/parser/src/test/kotlin/sollecitom/libs/swissknife/openapi/parser/OpenApiParserTest.kt:
      `a Swagger 2 specification is refused, since only OpenAPI 3 is supported`. Before: converted and accepted (no test
      either way). Now: `ParseException`. New (`1126be67`).
   2. /Users/msollecito/coding/workspace/swissknife/modules/openapi/validation/http4k/validator/src/test/kotlin/sollecitom/libs/swissknife/openapi/validation/http4k/validator/Http4kResponseBodyOpenApiValidationTests.kt:
      1. `are rejected as invalid when a body matching the schema of the accepted type is sent without a content type`:
         changed in `78cf20cc`, which renamed it from `are confirmed valid when a body sent without a content type matches the schema of the accepted type`.
         The old assertion was `hasNoErrors()`; it now asserts `containsOnly(MissingContentType)`.
      2. `are rejected as invalid when a body sent without a content type does not match the schema of the accepted type`:
         the old assertion was `containsOnly(Body.MissingRequiredField)`; it now adds `MissingContentType`.
      3. `are rejected as invalid when a body sent without a content type is not valid JSON of the accepted type`: the old
         assertion was `hasExactlyOneErrorWithKey(InvalidJson)`; it now adds `MissingContentType`.
      4. Before: a body without `Content-Type` was checked against the accepted type and passed. Now: it’s reported as
         `validation.response.contentType.missing` (K2).
9. **IPv6 clients are accepted; ambiguous IPv4 forms stay refused**
   1. /Users/msollecito/coding/workspace/swissknife/modules/core/domain/src/test/kotlin/sollecitom/libs/swissknife/core/domain/networking/IpAddressTests.kt:
      `attempting to create an IP address from an IPv6 literal` (bracketed ones included),
      `attempting to create an IP address from an IPv4 literal in an ambiguous form`.
   2. /Users/msollecito/coding/workspace/pillar/modules/web/api/gateway/src/test/kotlin/GatewayInvocationContextFilterTests.kt:
      `receiving a request from an IPv6 client, whose address Jetty writes in brackets`.
   3. Before: a bracketed IPv6 literal made `Request.ipAddress` throw, so the gateway answered 400. Now: accepted.
   4. New: swissknife `bde2150f`; pillar `0f99e7f`.
10. **JWTs are judged on the caller’s clock**
    1. /Users/msollecito/coding/workspace/swissknife/modules/jwt/jose4j/examples/src/test/kotlin/sollecitom/libs/swissknife/jwt/jose4j/examples/JwtExampleTests.kt:
       `verifying a token at a time before it expires, though the system clock has passed its expiry`,
       `verifying a token at a time after it expires, though the system clock has not reached its expiry`, and the
       audience-specific variant.
    2. /Users/msollecito/coding/workspace/pillar/modules/web/api/gateway/src/test/kotlin/GatewayTokenVerifierTests.kt:
       `a cached signature does not authorise another domain audience or signing key`.
    3. Before: jose4j judged expiry on the system clock, and the gateway’s own check refused a token expired at its
       time. Now: jose4j judges on the time the caller passes (K3).
    4. The three swissknife cases are new (`8c2f4997`); the file’s other refusal cases changed from
       `readAndVerify(issuedJwt)` to `readAndVerify(issuedJwt, time = now())`. The pillar case changed in `9478dd0`: the
       expired-at-caller’s-time assertion went from `assertThrows<IllegalArgumentException>` to
       `assertThrows<InvalidJwtException>`.
11. **User-Agent and request-nesting caps (K6, K11)**
    1. /Users/msollecito/coding/workspace/swissknife/modules/web/client-info/analyzer/src/test/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/NestedUserAgentTests.kt:
       `a user agent longer than the cap isn't analysed, so its client is unknown`,
       `a user agent with more punctuation than the cap isn't analysed, …`.
    2. /Users/msollecito/coding/workspace/swissknife/modules/web/client-info/analyzer/src/test/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/ConcurrentAnalysesTests.kt:
       `an analysis finding no permit free within its wait returns an unknown client, and is counted`.
    3. /Users/msollecito/coding/workspace/swissknife/modules/json/utils/src/test/kotlin/sollecitom/libs/swissknife/json/utils/JsonSchemaNestingTests.kt:
       `attempting to validate an object nested deeper than validation allows` (and the array case).
    4. /Users/msollecito/coding/workspace/swissknife/modules/json/utils/src/test/kotlin/sollecitom/libs/swissknife/json/utils/checker/BoundedSchemaNestingRuleTests.kt:
       `a schema referring to itself is refused`, `a schema nesting values one level deeper than the maximum is refused`.
       This one is a contract for whoever writes an API schema.
    5. Before: every User-Agent was analysed, JSON of any depth was validated, and any schema was accepted. Now:
       User-Agents over 256 characters or 48 punctuation characters, or arriving while every analysis permit is taken,
       get an unknown client. JSON deeper than 32 is refused before validation, and schemas with `$ref` cycles or
       nesting beyond the cap are refused.
    6. New (files created in `6cd331e8`, `21f628c4`, `9032c427`).
    7. Weak: `ConcurrentAnalysesTests`’ “ordinary traffic … gets its clients analysed” runs on this machine’s processor
       count, and nothing tests a process’s first seconds, where K13 measured the client-info losses this gate causes.

### Messaging: what producers, consumers and operators see

12. **A value over the size limit is refused instead of chunked**
    1. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarProducerTests.kt:
       `a value of exactly the message size limit is published`,
       `a value one byte over the message size limit is refused as too large, not published`,
       `a value under the client's limit but over the broker's is refused as too large, not published`,
       `the limit applies before compression`, `a full memory limit fails the send at once rather than blocking it`,
       `producing to a topic that doesn't exist is refused as a missing topic, not published`.
    2. /Users/msollecito/coding/workspace/pillar/modules/messaging/pulsar/avro/src/test/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/PulsarFactoryDefaultsTests.kt:
       `a producer made without a customizer doesn't chunk, so a value the broker can't take as one entry is refused`.
    3. Before: the v4 producer chunked large values (`enableChunking(true)`), and failures were Pulsar’s own untyped
       exceptions. Now: a value over the limit is refused before sending, as `Refused.TooLarge`; failures are typed,
       with whether they may have been published.
    4. New (the v4 adapter’s tests, `PulsarMessagingTests`, covered none of this).
    5. Weak:
       1. “not published” is read from the failure’s own `effect` field, never by reading the topic.
       2. Pillar’s no-chunk case asserts only `attempt.isFailure`, not that the failure is `TooLarge`.
13. **Only `topic://` topics exist**
    1. /Users/msollecito/coding/workspace/swissknife/modules/messaging/domain/src/test/kotlin/sollecitom/libs/swissknife/messaging/domain/topic/TopicTests.kt:
       `a protocol of Pulsar's earlier topics is refused`, `parsing a scalable topic`,
       `no part of a topic's name may contain a sequence the message ID format reserves`.
    2. Before: `persistent://` and `non-persistent://` parsed. Now: both refused, and a name can’t contain `-:TOPIC:` or
       `-:ID:`.
    3. Changed: `parsing a persistent topic with namespace`, `creating a non-persistent topic` and the other persistent
       cases were removed. The refusal case is new in `aee3f65e`; the scalable cases in `b1b49d6d`; the reserved
       sequences in `3c9bb9e4`.
14. **An undecodable message is skipped instead of halting the service**
    1. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarStreamConsumerTests.kt:
       `an undecodable message is skipped, and the next one is handed over`,
       `a message whose writer schema was deleted is skipped (row 1)`,
       `a message not acknowledged before a corrupt one is redelivered after a restart`,
       `two messages received without acknowledging, then a corrupt one, are both redelivered after a restart`.
    2. Before: a decode failure halted pillar’s processor, and the service crash-looped (the old processor tests in
       item 15). Now: the consumer acknowledges and logs the message and hands over the next. A skip never acknowledges a
       message handed over before it.
    3. New (step 7, `aee3f65e`).
    4. Weak: the first case asserts only the next value, not that the skip was acknowledged. The moved-segment case’s
       `backlog == 0` check (item 17) is what covers the acknowledgement.
15. **A message of an unknown or unsupported type retries in place instead of halting; a fatal failure halts**
    1. /Users/msollecito/coding/workspace/pillar/modules/messaging/implementation/src/test/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessorTests.kt.
    2. Changed:
       1. `a message without an event type is retried in place without halting or acknowledging it` was
          `a message without an event type halts the processor without acknowledging it`. The old test asserted the
          halt’s failure `isInstanceOf<UndecodableMessageException>()`.
       2. `a message with an unparseable event type is retried in place without halting or acknowledging it` was
          `… halts the processor …`. The old test asserted `UndecodableMessageException::eventType == "not an event type"`.
       3. `an unknown version of a handled event type is retried in place without halting or acknowledging it` was
          `an unknown version of a handled event type is not acknowledged`. The old test asserted
          `halted.await()` is `UndecodableMessageException`.
       4. `a message of a handled type whose value can't be read yet is retried in place until it can` replaced
          `an undecodable message of a handled type halts the processor without acknowledging it`.
       5. `waiting for all messages to be acknowledged fails when one of them has no event type` was removed.
    3. New: `a fatal failure out of a handler halts the processor with it instead of retrying`,
       `a fatal failure reading a message's value halts the processor instead of retrying`,
       `a fatal failure out of a handler while the processor is being stopped still halts it`.
    4. Before: a missing, unreadable or unsupported type halted the processor, and a fatal failure from a handler was
       retried for ever. Now: the first retries in place until a fix is deployed; the second halts (owner decision I,
       J5).
    5. Changed in `a6e55b4` and `fae889e` (Pulsar step 9), J5 cases in `4ad71fa` and `70f6e6f`.
    6. Weak: the four “retried in place without halting or acknowledging it” cases assert not halted, not acknowledged
       and the next message not processed. They don’t count retries, and they don’t show the message going through once
       it becomes readable; only the value-readable-later case does.
16. **A writer schema that can’t be fetched retries instead of halting**
    1. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarSchemaFetchRetryTests.kt:
       `a message whose writer schema couldn't be fetched decodes once the broker is back`.
    2. /Users/msollecito/coding/workspace/pillar/modules/messaging/pulsar/avro/src/test/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/PulsarEventProcessorDecodeRetryTests.kt:
       `a broker paused during the first schema fetch delays the event until it's back, without halting the processor`,
       and the dropped-connection case.
    3. Before: halted, like every decode failure. Now: retried in place, and shown as retrying.
    4. New (step 7; pillar step 9, `a6e55b4`).
17. **Order holds when a segment changes owner**
    1. PulsarStreamConsumerTests.kt (path in item 14):
       `with more consumers than segments, one stopping with messages unacknowledged hands the segment over, and the next owner resumes at the first of them in order`,
       `a split mid-stream drains the parent before its children, and each child comes in full order`,
       `a skip as the last message of a segment that moves lets the release complete, and the new owner continues with nothing redelivered but the skip`.
    2. Before: v4’s Failover switched at once, so two consumers could process the same messages concurrently (no test).
       Now: v5 hands a segment over only once its old owner acknowledged what it was given, so order holds, at the cost
       of a pause.
    3. New.
    4. Weak: there is no merge case for the ordered consumer, and no case forces a hand-over under load (parked, F2).
18. **Consumers join readiness, and a missing topic stops the start-up after the modules start**
    1. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/ConsumerHealthTests.kt:
       `a subscribe refused as busy for hours still never fails readiness`, `a stopped consumer isn't ready, as it consumes nothing any more`,
       `the readiness wait ends once every topic's first subscribe attempt has an outcome`.
    2. PulsarStreamConsumerTests.kt: `a consumer of a topic that doesn't exist fails its first readiness check after start, naming the topic`.
    3. /Users/msollecito/coding/workspace/element-service-example/content/service/test/in-process/src/test/kotlin/sollecitom/services/example/service/test/in_process/InProcessServiceTests.kt:
       `a service whose consumed topic doesn't exist refuses to start, naming the topic`.
    4. Before: v4’s `start()` failed when a subscribe failed. Now: `start()` retries; readiness fails only for what no
       retry fixes; services check their modules’ consumers after starting them.
    5. New (swissknife step 7 and `2c533cc6`; element `de36fb7`).
    6. Weak: the element case builds a `RecordingProcessHalter` and never checks it (parked).
    7. Untested: “a failed start halts the process” lives in each starter’s `main`, and no test pins it. The services’
       containerized tests run a started image, never a failed start.
19. **Pillar’s factories default to swissknife’s customisations**
    1. PulsarFactoryDefaultsTests.kt (path in item 12): `a consumer made without a customizer starts a new subscription from the earliest message`.
    2. Before: Pulsar’s own defaults (a new subscription from the latest message, batching on, no compression). Now:
       from the earliest message, no batching or chunking, ZLIB.
    3. New (`513124d`).
20. **Element reports only an unavailable Pulsar as a downstream outage**
    1. /Users/msollecito/coding/workspace/element-service-example/content/modules/http-event-bridge/adapters/driven/email-notifier/src/test/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driven/email_notifier/pulsar/PulsarCompliancePlanLifecycleNotifierTests.kt:
       `Pulsar being unavailable is reported as a downstream outage`, `a refused message passes through unchanged`.
    2. Before: every `PulsarClientException` became a `DownstreamServiceUnavailableException`. Now: only
       `Problem.Unavailable` does; a refusal passes through as itself.
    3. New (`8a38fdd`).

### SQL and migrations: what callers and operators see

21. **A read states its row cap, and more rows fail**
    1. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlClientTests.kt:
       `reading at most one row past the cap`, `writing more rows than the cap reads`.
    2. Before: R2DBC reads had no cap, and some of element’s reads returned the first of several rows (element
       `c837aa9` lists them). Now: `RowLimitExceeded`, having read at most one row past the cap.
    3. New (`091ba21b`).
    4. Untested at the service level: no element test pins “a second row fails” for its own repositories.
22. **A cancelled caller stops the running statement**
    1. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlCancellationTests.kt:
       `cancelling long statements in a bounded read, a stream, an update and a batch`, `cancelling thousands of calls after random delays`.
    2. Before: cancelling a coroutine didn’t stop its query (jdbc-spike.md). Now: the statement is cancelled on the
       server, and no session or connection leaks.
    3. New.
23. **Connection URL options are classified, and refused by name**
    1. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/connection/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/connection/UrlOptionsTests.kt:
       `attempting to connect with each refused option, and the host, port and database however spelt`,
       `attempting to connect with a refused option after a '#'`, `attempting to connect with credentials in the URL's user information`.
    2. Before: none of our code refused an option (a search of the old main sources finds no refusal). Now: each pgjdbc
       option is honoured with a value check or refused by name at start-up.
    3. New (`2ab86dde`, `a47541bd`).
24. **Flyway migrations**
    1. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/migrator/flyway/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/migrator/flyway/PostgresFlywayMigratorTests.kt:
       `applying a migration whose file name doesn't follow the naming convention`, `applying migrations from a location that doesn't exist`,
       `applying a migration holding text that looks like a placeholder`, `two migrators applying the same migrations at once`,
       `a migrator dying while it holds the lock`.
    2. /Users/msollecito/coding/workspace/swissknife/modules/sql/migrator/flyway/src/test/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabaseMigratorTests.kt:
       `waiting for the migrations lock longer than the migrator's wait`, `cancelling a migrator waiting for the migrations lock`.
    3. /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/test/containerized/src/containerBasedServiceTest/kotlin/sollecitom/services/example/database/postgres/migrator/test/containerized/MigratorImageTests.kt:
       `running the migrator again changes nothing` (asserts Flyway’s history holds exactly version 1),
       `the migrator reads POSTGRES_CONNECTION_TIMEOUT as its connection timeout, …`.
    4. Before: Liquibase changelogs, with our own advisory lock. Now: `V1__name.sql` files under Flyway’s lock. A
       misnamed file or missing location fails the run, where Flyway alone would only warn; placeholders stay text;
       the lock wait is bounded (5 minutes) and cancellable.
    5. New. They replace `LiquibaseDatabaseMigratorTests` and `PostgresAdvisoryLockServiceTests` (deleted). The three
       Liquibase cases (applying more than once, stopping without connecting, a created user reading and writing) carry
       over as `applying migrations more than once`, `stopping a migrator that never ran` and
       `using the schema as a user created to read and write data`, so those contracts are kept.

### Configuration

25. **YAML: colliding keys are refused, and empty documents hold no settings**
    1. /Users/msollecito/coding/workspace/swissknife/modules/configuration/yaml/src/test/kotlin/sollecitom/libs/swissknife/configuration/yaml/YamlConfigurationTests.kt:
       `attempting to read two keys that name the same setting`, `attempting to read one key written twice, once nested and once with dots`,
       `an empty, a comment-only, a tilde and a null document hold no settings`,
       `attempting to read YAML with a mapping value where none is allowed names its line and column`.
       `a key given twice in one map is read as its later value, as before` pins a kept behaviour.
    2. Before (from the K9 design): colliding keys were folded in `Hashtable` order, so the hash decided which won; an
       empty or comment-only file threw Jackson’s `MismatchedInputException`; a `null` document threw a
       `NullPointerException`. Now: `SetTwiceInSource` names the source and both keys; empty documents hold no
       settings; parse failures name the line and column.
    3. New (`acd8d25c`, `bf873776`); no YAML test existed before.

### Results the failure-policy sweep changed (J)

26. **A check that throws an `Error` fails only that check**
    1. /Users/msollecito/coding/workspace/swissknife/modules/readiness/domain/src/test/kotlin/sollecitom/libs/swissknife/readiness/domain/ReadinessProbesTests.kt:
       `a check that isn't implemented yet beside one that passes`, `a check that fails with an error`.
    2. Before: the probes caught only `Exception`, so a `NotImplementedError` failed the whole readiness report. Now: that
       one check fails and the others still report. An `OutOfMemoryError` still propagates.
    3. New (`ca19802e`, J1).
27. **`…OrNull` answers stop hiding real failures**
    1. /Users/msollecito/coding/workspace/lattice/modules/framework/core/src/test/kotlin/sollecitom/lattice/core/PositionTests.kt:
       `an implementation failing to measure the distance between related positions`.
       Before: `distanceToOrNull` returned null on any failure. Now: an implementation’s own failure surfaces.
       New (`96b7a5e`).
    2. /Users/msollecito/coding/workspace/swissknife/modules/avro/schema/repository/domain/src/test/kotlin/sollecitom/libs/swissknife/avro/schema/repository/domain/LocalResourcesAvroSchemaRepositoryTests.kt:
       `a schema on the classpath that can't be read is found, and reading it fails with its own error`.
       Before: a schema that couldn’t be read was reported as absent. Now: it’s found, and reading it fails with its own
       error. New (`5cf3ad6d`).
28. **`…OrFailure` outcomes kept**
    1. /Users/msollecito/coding/workspace/swissknife/modules/correlation/core/test/utils/src/test/kotlin/sollecitom/libs/swissknife/correlation/core/test/utils/access/OrFailureTests.kt:
       `an authenticated access asked for as one`, `an unauthenticated access asked for as an authenticated one`, and three
       more.
    2. Before and now: the same `IllegalStateException` the `…OrThrow()` form throws. The only change is that a
       cancellation or fatal failure can no longer come back as a `Result`.
    3. New (`df52068f`). These pin that the contract did not change.

### Builds and images: what users of gradle-plugins see

29. **Builds refuse bypassing the failure policy, and a split BOM family**
    1. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyConventionsTests.kt:
       `code that catches everything fails the check, naming the file and line`, `a dropped result of the standard library fails the compile`.
    2. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/dependency/platform/PlatformAlignmentTests.kt:
       `checking a family one of whose members another dependency moves to a higher version`.
    3. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersionTests.kt:
       `the check fails when a strict version keeps a module below its minimum`, `the check fails when an enforced platform keeps a module below its minimum`.
    4. Before: a broad catch, a dropped result and a split BOM family all built; with semver4j’s floors, a `strictly`
       or enforced-platform version below a floor silently won (G1’s review). Now: each fails the build.
    5. New (`52b5847`, `720aa1b`, `69252e7`).
    6. Weak: an empty failure handler (`getOrElse {}`) still passes `verifyFailurePolicy` (parked).
30. **Images: the whole runtime classpath, and native access**
    1. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/jib/JibDockerBuildConventionTests.kt:
       `an image's classpath holds a runtime classpath file that isn't a jar, such as a nar`,
       `building an image refuses a runtime classpath entry the image can't hold`,
       `an image's JVM gets the main JVM arguments before the service's own flags`.
    2. Before: Jib put only `.jar` files on the image’s classpath, and the image JVM ran without
       `--enable-native-access`. Now: non-jar files go on the classpath, an unplaceable entry fails the build, and the
       JVM gets native access first.
    3. New (`149d439`, `165c886`, `9571e37`).
    4. Weak: these assert the image’s file list and classpath, not that a class in the `.nar` loads. The services’
       containerized tests, which publish from the image, prove that.

### Internal, lower priority

These pin mechanics with no contract change, behind the contracts above:

1. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/TopicAcknowledgementsTests.kt:
   the acknowledgement vectors and held skips behind item 14.
2. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodeFailureTests.kt,
   /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodingBrokerTests.kt
   and the two `…DecodeFuzzingTests.kt` beside them: the skip-or-retry table behind item 14.
3. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPartitionAssignmentAwareConsumerTests.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/PartitionAssignmentsTests.kt:
   the assignment-aware consumer, which no caller outside swissknife uses.
4. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/test/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/test/utils/PulsarClientInternalsSpecification.kt:
   that v5’s internals are still reachable.
5. /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/SuspendRethrowingAfterTests.kt,
   `FatalFailuresTests.kt` and `RethrowingAfterTests.kt` beside it. The last one’s “a cleanup that fails fatally” pins
   the behaviour backlog-parked.md calls a defect.
6. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlTransactionTests.kt:
   transaction joining and streams. Two cases assert only `isFailure()` beside the rows left.
7. /Users/msollecito/coding/workspace/swissknife/modules/core/domain/src/test/kotlin/sollecitom/libs/swissknife/core/domain/lifecycle/ProcessHalterTests.kt:
   how the halt behind items 7 and 15 is forced.
8. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/AlignedVersionLinesTests.kt:
   Netty modules resolving to one version.

## By change

Commits are short hashes per repository, the main ones first; “and fixes” means review rounds on the same change.

### 1. Pulsar client v4 to v5, native scalable topics (change F, owner decision I)

1. **What:** swissknife’s Pulsar modules rebuilt on `pulsar-client-v5`; every topic is `topic://…`; ordered consumers
   are one v5 Stream consumer per topic, shared consumers a Queue consumer; the partition-assignment-aware consumer
   kept through v5’s internal listener; consumers are `ReadinessAware` and services add them to readiness; the
   receive queue stays 1,000 per segment (owner); the message size limit is a setting (5 MiB default); chunking off.
2. **Why:** the owner adopted v5 on 28 December 2026; the blocker (writer-schema decoding) was solved with
   `Schema.autoConsume()` and our own resolution. Design: [../pulsar-v5-migration-design.md](../pulsar-v5-migration-design.md); CHANGES.md section 1.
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
4. **Changed, not strictly better (decided, review them):**
   1. A value over the limit is refused before sending (`Refused.TooLarge`); v4 chunked it. Chunking can lose a value
      when its segment moves mid-value (apache/pulsar#29939).
   2. A hand-over pauses the segment for up to about the queue size times the handler’s time (measured 1.6 s at a
      queue of 100 and 12.7 s at 1,000 with a 10 ms handler, upper bounds).
   3. A crashed consumer holds its segments for up to 60 s (v5’s grace period).
   4. Pillar’s factories default to swissknife’s customisations: a new subscription starts from the earliest message.
   5. Pulsar v5’s client is unshaded, so its own dependencies are back in the service images: the element and
      modulith images built at the J landing hold `guava-33.7.2-jre`, `bcpkix-jdk18on` and `bcutil-jdk18on` 1.86,
      `jackson-databind` 2.23 and `snakeyaml` 2.7 (read from their Jib layers). Our own code and builds no longer
      bring them; CHANGES.md sections 4 and 15 say so.
5. **Commits:**
   1. swissknife: steps 1–4 `a43f1517`, `b1b49d6d`, `3c9bb9e4`, `d21182c8` (merged `b4b29987`); step 5 `001ea2d2`;
      step 6 `1d507508`; step 7 `2cf57424` (client), `f849e6d2` (producer), `aee3f65e` (consumer); step 8 `72d1bea5`;
      readiness `52274242`, `2c533cc6`, `73381465`; receive queue `7b337113`; README `daada2a5`; 1.0.110 `5cf24882`;
      follow-ups (1.0.111) `3e8c2b7c`, `d06dbd84`; each with fix rounds.
   2. pillar: step 9 `a6e55b4`, `fae889e`, `a40d94a`; factory defaults `513124d`; 1.0.74 `3403f4b`.
   3. modulith-example: step 10 `11c0d44`, `2bfe99a`; element-service-example: step 11 `6453dc1`, `de36fb7`,
      `42520db` (`main` returns `Unit`); examples: step 12 `c566692`.
   4. gradle-plugins: `47870b4`, `ff725df` (`netty-tcnative` floor, 1.0.67), `149d439`, `165c886` (Jib, 1.0.70).
   5. workspace: `4179b7f` (licence policy).
6. **Other files touched:**
   1. /Users/msollecito/coding/workspace/swissknife/modules/pulsar (all of it), /Users/msollecito/coding/workspace/swissknife/modules/messaging/domain (`Topic`, `MessagePublishingFailed`, `LogEntry`, `OutsideText`), and /Users/msollecito/coding/workspace/swissknife/README.md (operator requirements, memory sizing).
   2. /Users/msollecito/coding/workspace/pillar/modules/messaging (processor, conventions, Avro and JSON factories).
   3. Each service’s modules’ Pulsar adapters, `build.gradle.kts` (direct memory capped at 512 MiB) and README.

### 2. R2DBC to JDBC with HikariCP on virtual threads (change M)

1. **What:** two swissknife modules, `sql-postgres-connection` (how to connect, shared with the migrator) and
   `sql-postgres-access` (the client), replace `sql-reactive-utils` and `sql-postgres-utils`; R2DBC, Reactor and
   Spring left the catalogs and the service images; element’s repositories call the new client.
2. **Why:** owner-approved spike: R2DBC hung in a streamed-read load test and didn’t stop a running query on
   cancellation; JDBC loaded 2,860 classes instead of 5,099. Designs: [../jdbc-switch-design.md](../jdbc-switch-design.md), [../jdbc-spike.md](../jdbc-spike.md); CHANGES.md section 2.
3. **Strictly better:**
   1. A cancelled caller cancels the statement it is running; before, the query ran on.
   2. A standalone read states its row cap, and a read expecting one row fails on a second; before, some of element’s
      R2DBC reads returned the first of several rows (element `c837aa9` names which).
   3. Every statement runs under a statement timeout; every URL option is honoured or refused by name at start-up.
   4. A refused dispatcher task fails its caller instead of hanging it (`jdbc-refused-dispatch`, 1.0.106).
   5. A fatal rollback failure is thrown instead of hidden (J10, `5ebeca50`).
4. **Changed:** server errors surface as pgjdbc’s `PSQLException` instead of Spring’s `DataAccessException` (nothing
   caught either).
5. **Commits:**
   1. swissknife: `f14a56be` (R2DBC behaviour pinned first), `2ab86dde`, `1fa42da2`, `7f3c921c`, `a47541bd`
      (connection), `091ba21b` (client), `d0ef21b2` (R2DBC deleted), merged `fefa1ab6`; refused dispatch `83a9c8e5`
      to `1fb447fd`, merged `d37cf760`; earlier `6e15ff5e` (`spring-r2dbc` instead of Spring Data), `358692b8`
      (Reactor BOM, before deletion).
   2. element-service-example: `f955a2e`, `c1b8e0d`, `22ec295`, `43ed748`, `c837aa9`, migrator `0022e2f`.
   3. modulith-example: `cf2b8b7` (unused SQL utilities dropped). gradle-plugins: `467b353` (HikariCP counts as SQL in
      `verifyArchitecture`, 1.0.65).
6. **Other files touched:** /Users/msollecito/coding/workspace/swissknife/modules/sql (domain, connection, access,
   container, pagination), /Users/msollecito/coding/workspace/swissknife/modules/test (network doubles moved to
   test-utils), element’s `…/adapters/driven/repository/postgres` modules.

### 3. Liquibase to Flyway (changes L, L2, N)

1. **What:** migrations are `V1__create_schema.sql`; Flyway’s session-level Postgres lock replaces
   `PostgresAdvisoryLockService`; a misnamed file or missing location fails the run; placeholders off; the migrator
   logs the database location, never the URL (which can carry `password` or `sslpassword`).
2. **Why:** Liquibase 5 moved to FSL-1.1-ALv2; Flyway does the job with plain SQL (owner: “as long as it works
   well”). Schema proven identical, 8 jars fewer, the migrator twice as fast (plan, row L). CHANGES.md section 3.
3. **Strictly better:** the URL no longer reaches the log (N, on main since the first commit); the service image
   carries no migrator code, and `verifyImageExcludesMigrator` keeps it so (L2).
4. **Commits:**
   1. swissknife: `62ad62bc`, `86820a3a`, `dcc33637`, `e64d11e5`, `c6135793`, `6ec8f7b2`, 1.0.99 `b7faae4d`; later
      `8b71e6df`, `b5db7988`; N `68df5297`, `cdcd831d`.
   2. element-service-example: `d7aca48`, `ae9a9a3`, `93f65a8`, `edfef00`; L2 `61068e3`, `9a8d131`.
   3. lattice: `ace82cd`. workspace: `ba48b27`, `f118d7c`, `e5c7994`, `1139718` (licence policy).
5. **Other files touched:** /Users/msollecito/coding/workspace/swissknife/modules/sql/migrator,
   /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/migrator, element’s
   /Users/msollecito/coding/workspace/element-service-example/content/migrator and
   `shared-repository-postgres-serialization`.

### 4. Guava, semver4j and git-version out (change G)

1. **What:**
   1. Guava: IP literals parse with the JDK (keeping Guava’s strict IPv4 forms), resources load from the context class
      loader, the gateway’s token cache is Caffeine on the injected clock; the OpenAPI validator’s Swagger 2 converter
      (which brought Guava and swagger-core 1.6) removed in 1.0.104.
   2. semver4j: floors are Gradle component metadata rules, checked after resolution.
   3. git-version: dropped from the seven repos that never read it; the two services tag images from a lazy
      `git rev-parse HEAD`.
   4. `bcpkix` and `bcutil` dropped from swissknife (only `bcprov` is used); Bouncy Castle itself kept.
2. **Why:** alternatives.md: removals with no loss; semver4j’s last release is 2019. CHANGES.md sections 4 to 6.
3. **Strictly better:** an IPv6 client no longer gets 400 from the gateway; IP literals over 64 characters or with an
   IPv6 group over four digits are refused; the token cache expires on the gateway’s clock.
4. **Changed:** a Swagger 2 specification is refused (all 14 workspace specifications were 3.1).
5. **Back in the images through Pulsar:** Pulsar v5 brings Guava, `bcpkix` and `bcutil` back into the service images
   (section 1, item 4.5); swissknife’s catalog still declares `guava` 33.8.0-jre with no build using it.
6. **Commits:**
   1. swissknife: `bde2150f`, `6beb7b39`, `a005b348`, `67d4aae6`, `1126be67`; git-version `f2a95aef`.
   2. pillar: `f2dd807`, `ca7f945`, `4a6b353`. gradle-plugins: `c488ade`, `69252e7`.
   3. element-service-example `a850a87`, modulith-example `f08b39e`; git-version also dropped in lattice `ed53f91`,
      tools `a4996c2`, acme-schema-catalogue `dcdbc2b`, examples `3cba19a`.

### 5. CycloneDX instead of the SBOM script (G1)

1. **What:** /Users/msollecito/coding/workspace/scripts/cyclonedx-init.gradle (about 400 lines replaced) applies the
   CycloneDX plugin 3.6.1 twice; the licence audit in tools reads the repo’s CycloneDX SBOM.
2. **Why:** a maintained plugin with configuration-cache support; same coordinates (1,548 in the comparison; every
   SBOM matched the old snapshot, 1,447 audit and 1,218 shipped).
3. **Commits:** workspace `6e38e64`, `ca158c6`, `91fab34`; tools `4014fb3`, `197ab6b`; modulith-example `3a74213`.
4. **Other files touched:** /Users/msollecito/coding/workspace/scripts/run-generate-sbom.sh, and
   /Users/msollecito/coding/workspace/scripts/run-generate-license-snapshot.sh (deleted).

### 6. Netty alignment and floors

1. **What:** the Kotlin library convention aligns every `io.netty` 4.x module on one version (1.0.71); the
   `io.netty` floor is 4.2.20.Final (GHSA-6xv6-9mgg-mfvc, netty-handler mTLS bypass); `netty-tcnative` has its own
   2.0.87.Final floor on its 2.0.x line, covering the family by name prefix.
2. **Why:** Pulsar v5’s `async-http-client` kept `netty-codec-http2` at 4.2.21.Final beside 4.2.22.Final; the old
   group floor would have forced `netty-tcnative` onto a 4.x version that doesn’t exist. The element image now holds
   every Netty module at 4.2.22.Final.
3. **Commits:** gradle-plugins `7dd5830`, `47870b4`, `ff725df`, `94536bb`, `87231cc`, `b783385` (1.0.67),
   `ea66ad1` (1.0.69), `4a9c58b`, `52566f4`, `e3154ac` (1.0.71).

### 7. Jib: the whole runtime classpath in the image (gradle-plugins 1.0.70)

1. **What:** Jib’s layers already held every runtime file but its classpath only the `.jar`s; the convention now adds
   each non-jar file to the image’s extra classpath, and an entry no image can hold fails the build.
2. **Why:** Pulsar v5’s BookKeeper `circe-checksum` is published only as a `.nar`; without it every publish from a
   container failed. Found by the Pulsar landing’s image checks.
3. **Commits:** gradle-plugins `149d439` (first version, staging copies), `165c886` (as landed), 1.0.70 `ab23685`.

### 8. JDK 25 images, daemon JVM, opt-ins (B)

1. **What:** service images on Temurin 25 (they followed 27, not an LTS) pinned by digest, with native access
   enabled; the Gradle daemon’s JVM pinned to Temurin 25 in every repo; `org.gradle.tooling.parallel` explicit;
   the experimental-coroutines opt-in moved to the convention, the obsolete `Uuid` opt-in dropped; `kotlin-reflect`
   resolves to the Kotlin version.
2. **Why:** images ran on a JDK we neither compile nor test on; Netty’s restricted-method warnings were silenced only
   in tests. CHANGES.md section 11.
3. **Commits:** gradle-plugins `9571e37`, `b14f177`, `ae33d27`, `a895895`, `a0f45bf`, `def61be`; element-service-example
   `8a243c7`, modulith-example `336b22d`; the same daemon-JVM and `tooling.parallel` commits in every repo.

### 9. Newer library patterns in swissknife and its users (changes A, C, D)

1. **What:** strict JSON at trust boundaries; one request-body limit (413, and 400 or 408 for a body that can’t be
   read whole); the time zone from the caller (kotlinx-datetime 0.9); response bodies validated by the Atlassian
   validator’s own OpenAPI 3.1 checks, our json-sKema substitute deleted; `kotlinx-coroutines-debug` and
   `-jdk8` no longer shipped; `newJKSJwtProcessor` deleted; Kotlin 2.5’s return-value checker satisfied; Avro’s
   `addTypes(Iterable)`; the validator’s renamed coordinate; the NATS test image pinned; pillar and the services
   parse strictly, refuse numbers that would narrow, decompress gzip within the limit, and answer lens failures with a
   body instead of a reason phrase.
2. **Why:** the adoption report’s ranked items 1 to 14 (README.md), approved by the owner. Designs:
   [change-a-designs.md](change-a-designs.md); CHANGES.md sections 8 to 11.
3. **Strictly better:** malformed JSON (trailing garbage, unquoted keys, trailing commas, lone surrogates) is refused
   before the schema check; a refusal names the kind and position, never the text; silent number narrowing is
   refused by name; inline `const` is validated again (the substitute dropped it); a lens failure text with a line
   break no longer turns a 400 into a 500.
4. **Changed:** a plain body over `1MiB` now gets 413 where it used to be accepted (owner approved item 4).
5. **Also landed alongside:** Jackson 3.1.10 for three CVEs (1.0.101, `71e459a4`); the plain log format escapes line
   breaks and control characters so a request can’t forge log lines (1.0.103, `a28612ef`, `fa8d96d3`).
6. **Commits:**
   1. swissknife (1.0.100): `fa973752`, `24e53952`, `9d01e80f`, `6e15ff5e`, `6d4f0ea5`, `be85f6c4`, `67f84160`,
      `ea3e7006`, `91afd4ed`, `84ded80f`, `651036d2`, `5df31855`, `6f3516d9`, `3a03043b`, `390269fc`, `ab4703e3`,
      `2b570626`, `e8b128de`.
   2. pillar (1.0.68): `0ad648e`, `f4e6ba4`, `ebf39e1`, `67387c3`, `88be97f`, `edca4c3`, `22393a1`.
   3. element-service-example: `52ed032`, `72a4cf6`, `ca0e157`, `10466e3`, `a63b7af`; modulith-example: `aebcc7f`,
      `badf0b7`, `7d1eb7c`, `8fe84c5`.

### 10. The failure policy everywhere (J1–J10)

1. **What:** the `kotlin-failure-policy` module; 47 broad catches in main code moved onto it; the `…OrFailure`
   functions built without a catch; both log formats read failures through helpers that never throw; the processor’s
   last resort on `suspendCatchingEverything` (J5); tests capture failures through the policy (J8);
   `verifyFailurePolicy` in every build (J9); the Pulsar and SQL sites and `suspendRethrowingAfter` (J10).
2. **Why:** hand-written catch-alls lost fatal failures and cancellation (pillar’s processor retried an
   `OutOfMemoryError` for ever; `runCatching` swallowed interruptions). Design:
   [../failure-policy-sweep-design.md](../failure-policy-sweep-design.md), section 9 lists every behaviour change;
   CHANGES.md section 16.
3. **Strictly better (from the design’s section 9):** fatal failures pass on everywhere; interruptions are kept;
   cleanup rolls back on an `Error` too and a failing rollback no longer replaces the original failure; one throwing
   readiness check fails only itself; `Throwable.causes` ends on an unreadable cause instead of throwing.
4. **Commits:**
   1. swissknife: J1 `ca19802e` (and `67710519`, `70c73470` from change A); J1b `8d24161f`; J1c `89f71222`;
      J2/J3 `bbd220ed`, `458ba410`; J4 `5cf3ad6d`; J8 `ff156343`, `0e603da3` (merged `aead9385`); J10 `02b5db42`,
      `538439a5`, `2072a84c`, `c2e13d07`, `62436375`, `b0777ac1`, `bddc3ae3`, `5ebeca50`, `89893600`, 1.0.112
      `617cb713`.
   2. pillar: J6 `3673ff8`, `12f12de`; J8 `850f731`; J5 `4ad71fa`, `70f6e6f`, `4e6b273`.
   3. gradle-plugins: J9 `52b5847`, `8a14144`, `3a47229`, `f5ecf90`, 1.0.72 `07e7e2a`.
   4. J7: lattice `96b7a5e`, modulith-example `ad427d3`, element-service-example (merged `0b1477c`), tools `9a0549e`,
      `a386e20`; workspace J5w `181520c`.
5. **Other files touched:** test sources in every repo (J8, about 190 sites), and
   /Users/msollecito/coding/workspace/gradle-plugins/ARCHITECTURE.md (“What fails the build”).

### 11. Typed refusals, halting on fatal failures, and caps on recursive readers (K-b, K5, K6, K11)

1. **What:**
   1. K-b: every 4xx and 5xx body is `application/problem+json` with a stable reason; `ApiError`, `ErrorCode` and
      `Error.withMessage` gone; every API spec declares the catalogue’s schema per reason.
   2. K5: Jetty’s error page replaced by the fixed problem body (it showed the exception and Jetty’s version);
      numbers written as text bounded before parsing.
   3. K6: a fatal failure while serving halts the process through its one halter; JSON Schema validation refuses
      nesting deeper than 32, JWT claims deeper than 512.
   4. K11: schemas checked free of `$ref` cycles and within validation’s depth; a pattern may use one variable-width
      quantifier; User-Agent analysis capped and gated (the gate since removed on the owner’s decision of
      30 December 2026).
2. **Why:** K6 halts on a `StackOverflowError`, so every recursive reader of request input had to be bounded first;
   K-b is api-and-sdk-design rule 14. Designs: [../backlog-k-design.md](../backlog-k-design.md),
   [../k6-fatal-errors-in-requests-design.md](../k6-fatal-errors-in-requests-design.md); CHANGES.md sections 12 to 14.
3. **Changed:** every client sees a new error body format; a content type no lens accepts gets 415 with a body (it got
   an empty one); a User-Agent beyond K11’s caps gets an unknown client (Review first, item 27; K11’s analysis gate
   was removed on the owner’s decision of 30 December 2026).
4. **Commits:**
   1. swissknife: K-b `14a5980a`, `c2e0f00c`, `94a47fe8`; K5 `6f58ed0c`, `05681c95`, `cd299304`, `f9f28a03`,
      `7e095f74`; K6 `6cd331e8`, `9032c427`, `02bf88a1`, `b153c45f`, `1693ae67`, `fa5477f5`; K11 `cafb6800`,
      `1dbd5f81`, `21f628c4`, `10933d90`, `2700a90e`, `45869008` (merged `5ae9f152`).
   2. pillar: K-b `189df93`, `be4648c`, `b37c3de`, `3bd5564`; K6 `14fe1af`, `91a9243`; K11 `8e0b5be`.
   3. acme-schema-catalogue: `8baacee`, `906004d` (`HttpFailure.json` replaces `ApiError.json`).
   4. element-service-example: `bbe08ff`, `949fddb`, `0e333a0`, K6 `9cfbd14`, `0a59a87`, `d36022f`;
      modulith-example: `33a3fc7`, `58cbe9b`, `2993238`, K6 `3a4e067`, `b9feb13`, `434e366`.
5. **Other files touched:** /Users/msollecito/coding/workspace/swissknife/modules/web,
   /Users/msollecito/coding/workspace/swissknife/modules/json/utils (schema rules),
   /Users/msollecito/coding/workspace/pillar/modules/web, and both services’ `api.yaml` (examples now write client
   versions and currency units as text, as the catalogue requires: element `29b6e95`, modulith `760bfda`, `93016ec`).

### 12. YAML configuration in its own module (K9)

1. **What:** YAML reading moved from `configuration-http4k` to `configuration-yaml`; `StandardEnvironment` takes
   sources as environments; a build check keeps Jackson, YAML and kotlin-reflect off `configuration-http4k`.
2. **Why:** no starter reads YAML, but every starter carried Jackson 2, SnakeYAML and kotlin-reflect (about 7.5 MB).
   Design: [../k9-yaml-configuration-design.md](../k9-yaml-configuration-design.md); CHANGES.md section 15.
3. **Strictly better:** an unreadable YAML source is refused naming source, line and column; two keys naming one
   setting are refused.
4. **Back in the images through Pulsar:** the migrator images lose those jars; the service images carry Jackson 2 and SnakeYAML
   again through Pulsar v5 (section 1, item 4.5).
5. **Commits:** swissknife `acd8d25c`, `bf873776`, `7c5a1ac5`, `7d56c986`; problem types back to data classes
   `2b5216fc` (1.0.111).

### 13. JWT clock, BOM alignment, content type, type parameters (K2, K3), landed though the plan said parked

1. **What:**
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
4. **Commits:** swissknife `8c2f4997`, `d9780438`, `78cf20cc`, `33abf998`, `377c9b02` (merged `05f20723`,
   `bc9fd2e8`, in 1.0.105); pillar `5dbc257`, `9478dd0`, `12f12de`, `f21983f` (merged `0fee10c`); gradle-plugins
   `720aa1b`, `6877e81`, `65af3fb` (merged `88eae28`); workspace `bdf7d22`, `8aa0cc6` (CONTEXT.md).

### 14. Supply chain and update flow (H, K4)

1. **What:** catalog, Gradle-wrapper, container-image and base-image updates adopt a release only after seven days,
   with expiring overrides in /Users/msollecito/coding/workspace/policy/release-age-overrides.txt; the base image
   never moves back to an older digest; test images (Postgres, Pulsar, Keycloak, NATS) pinned by digest; daemon JDKs
   installed from Homebrew casks instead of an unchecked download; the update summary lists what was held back;
   gradle-plugins’ publication gate fixed after G1 refused every publish (1.0.64).
2. **Why:** updates adopted a release the moment it appeared (alternatives.md, supply-chain gap).
3. **Commits:** gradle-plugins `2dde354`, `a55b32b`, `4261b95`, `febc00c`, `7f4847a`, `cb8a417`; swissknife
   `8a191f98`, `c23128cf`, `1c4da619`, `1c413ed8`; workspace `d16b833`, `9a8e42e`, `888c6e6`, `724e954`,
   `28553ac`; element and modulith record their base-image digests (`bbb9f79`, `1be673b`).

### 15. Decision records and workspace rules

1. Change E: stay on Gradle 9 until Jib stops calling `Task.getProject()` at execution time, decision 14 in
   /Users/msollecito/coding/workspace/modulith-example/docs/gradle-configuration-speed-plan.md (modulith `924bf8d`,
   `dce8d0e`).
2. New workspace rules in /Users/msollecito/coding/workspace/CONTEXT.md: the repos are templates with no deployed
   systems or data (`e308909`); tests capture failures through the failure policy (`d8d4869`); a change touching
   publishing runs a real publish in its final check (`1a9792f`); a library’s flaws get a safe default and one line of
   docs (`7ef8e36`); an API with no caller isn’t dead code in our libraries (`67c083c`).

### 16. Before the library mandate (27 December 15:26 to 28 December 04:47)

The window the owner asked about opens with a separate pass, from modulith-example’s
/Users/msollecito/coding/workspace/modulith-example/docs/service-shape-refactoring-plan.md (its D-numbered decisions) and
/Users/msollecito/coding/workspace/modulith-example/docs/gradle-configuration-speed-plan.md:

1. **Service shape (swissknife 1.0.86 to 1.0.96, pillar 1.0.63 to 1.0.65):** `Generators` replaces
   `CoreDataGenerator`; `ModuleHost` and a managed shutdown that throws once at the end; clients created as
   `newClient(environment).withReadinessCheck()`; readiness probes bounded, one check in flight per component;
   typed settings with declared defaults, unknown keys under a configured root refused; the process halter’s grace
   period from the environment; `LocalWebService` and `web-service-utils` removed. Both services adopted each release.
2. **Gradle speed:** daemon on, file-system watching off, configuration-cache problems fail, idle daemons exit after
   30 minutes, every Jib task without the configuration cache, companion extensions enabled (gradle-plugins 1.0.61).
3. Each repo also carries two commits titled “WIP” (28 December, 09:13 and 17:47) holding dependency version bumps
   from update passes (for example Pulsar 5.0.2 and kotlinx-datetime 0.9.1 in swissknife `a50710b8`).

### Version list (the “Record the … publication” commits)

1. gradle-plugins: 1.0.63 (G1, B, H), 1.0.64 (publication gate), 1.0.65 (HikariCP as SQL), 1.0.66
   (K3’s BOM alignment check, K4), 1.0.67 (Netty floors), 1.0.68 (API records step 1, later removed), 1.0.69, 1.0.70 (Jib, API records
   removed), 1.0.71 (Netty alignment), 1.0.72 (J9).
2. swissknife: 1.0.99 (Flyway), 1.0.100 (A), 1.0.101 (Jackson CVEs, N), 1.0.102 (G2), 1.0.103 (log escaping),
   1.0.104 (Swagger 2 out), 1.0.105 (JDBC, J1–J4, J8, Pulsar steps 1–4, K2–K4), 1.0.106 (K-b, refused dispatch),
   1.0.107 (K5), 1.0.108 (K6, K9), 1.0.109 (K11), 1.0.110 (Pulsar v5), 1.0.111 (follow-ups), 1.0.112 (J10).
3. pillar: 1.0.68 (C), 1.0.69 (G2), 1.0.70 (K3, J6, J8, Pulsar step 1), 1.0.71 (K-b), 1.0.72 (K6), 1.0.73 (K11),
   1.0.74 (Pulsar v5), 1.0.75 (J5, J10).
4. acme-schema-catalogue 1.0.22 and 1.0.23 (K-b); lattice 1.0.46.

## Not changed on purpose

1. Parked by the owner as outside the goal, each with what we’d do and why: K-a, K7, K8, K10, K12 and F2, the J5 and
   J10 reviewers’ findings already on main, and the J9 empty-handler gap: [../backlog-parked.md](../backlog-parked.md).
   Its K2 and K3 entries now sit under “Landed after all” (section 13).
2. API records (AR): scrapped by the owner; step 1 shipped in gradle-plugins 1.0.68 and was removed in 1.0.70:
   [../api-records-design.md](../api-records-design.md).
3. K5’s data-class sweep: dropped (the data-class rule belongs to another project); plan kept in
   [../k5-data-class-sweep-plan.md](../k5-data-class-sweep-plan.md).
4. K13 and K14 (warming the User-Agent analyser, a pool for analyses): dropped; K11’s gate was later removed on
   the owner’s decision of 30 December 2026; the K13 design is on workspace branch `k13-design`.
5. OpenTelemetry: kept as it is (owner, 28 December 2026).
6. Gradle 10: not adopted (change E).
7. facts: G1 stays on its branch `library-adoption-g1`; facts is unwired from the workspace flows and its `main` has
   no commit in this window.
8. The stub NATS adapter is still in the modulith image (`jnats` and swissknife’s `nats-client`), though row G lists
   keeping it out; no commit in the history addresses it.
