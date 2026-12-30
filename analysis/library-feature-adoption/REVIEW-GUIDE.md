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

Ranked the same way: the tests that carry the most behaviour come first, the Pulsar ones at the top. For each test:
what it proves, and what to check as you read it. “Weak” means the test checks that something happened, not what
came of it.

1. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarStreamConsumerTests.kt
   1. Proves, against a real broker: a split drains the parent before its children, each in order; with more
      consumers than segments, one consumer holds a segment, and on a stop the next one resumes at the first
      unacknowledged message, in order; a skip held as a segment’s last message holds back the children and the move
      until it’s acknowledged; dedup loses no message when 65 segments are held; the receive queue reaches the broker as
      permits; a `receive()` that timed out while retrying a decode hands that message over next and doesn’t
      acknowledge it; a corrupt message never acknowledges messages handed over before it.
   2. Check: the hand-over and moved-segment cases wait for `backlog(...) == 0` before asserting, which is what proves
      acknowledgements (skips included) reached the broker. The receive-queue case reads `grantedPermits` from the
      broker; the case above it reads the queue back through the same internals that set it, so only the broker read is
      independent.
   3. Weak:
      1. “an undecodable message is skipped, and the next one is handed over” asserts only the next value. It doesn’t
         show the skip was acknowledged; the moved-segment case’s backlog check is what covers that.
      2. The ordered consumer has a split case but no merge case; merges are tested only through the
         assignment-aware consumer’s events (item 6).
      3. No case forces the ordered hand-over deterministically under load; this is parked in F2.
      4. The `collectAcknowledging` helper drops any non-fatal failure, a failing `acknowledge()` included. Cases
         without a backlog check would miss a failing acknowledgement (parked, J10 follow-ups).
2. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/TopicAcknowledgementsTests.kt
   1. Proves: a vector never names a position not yet consumed; a skip after an unacknowledged message is held until
      that message is acknowledged; an acknowledgement that failed to send is planned again and releases nothing; a
      segment leaves the vectors once its latest position is acknowledged.
   2. Check: each case asserts the exact vectors planned, not only that a plan exists. This is the unit proof of
      “a skip never acknowledges past a message still being handled”.
3. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarProducerTests.kt
   1. Proves: a value of exactly the size limit is published, one byte over is refused as too large and not
      published, the limit applies before compression, a value under ours but over the broker’s limit is refused, a full
      memory limit fails at once, and a closed producer and a missing topic are typed refusals.
   2. Check: each refusal case asserts the refusal’s type and its `effect`, `NotPublished`.
   3. Weak: “not published” is read from the failure’s own declared `effect`, not by reading the topic, so a value
      refused but still written would pass. A consumer read after each refusal would prove it.
4. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodeFailureTests.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodingBrokerTests.kt
   1. Proves: every row of the decode table has a case; corrupt bytes skip, while failures that more resources or a
      fix could decode retry; a failure with a Pulsar client exception in its chain, or without stack frames, is never
      skipped. The broker file produces each row’s real bytes (truncated, bad varint, union index out of range, missing
      writer schema) through Pulsar.
   2. Check: the unit file builds its failures by hand with invented stack frames (`thrownAt`). It proves the
      classifier, not that Pulsar or Avro throw those shapes; the broker file and the fuzz tests tie the table to real
      shapes. Read which rows have a broker case and which only have a hand-built one.
5. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/AvroDecodeFuzzingTests.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/JsonDecodeFuzzingTests.kt
   1. Proves: no decode outcome over random inputs falls outside the table, and an input skipped in one reader mode
      is skipped in the other and on a larger stack.
   2. Check: the seed is reported on failure.
   3. Weak by design: these prove consistency (no unmatched outcome, the same verdict everywhere), not that any skip
      is right. They don’t replace item 4.
6. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPartitionAssignmentAwareConsumerTests.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPartitionAssignmentAwareSharedSegmentTests.kt
   1. Proves, against a broker: each partition is assigned before its first message; a moved segment is unassigned
      only once its last message is acknowledged; a split unassigns the parent and assigns each child before its first
      message, and a merge does the same for both parents; a stopped consumer unassigns what it held; a consumer given
      only a share of a segment closes and fails readiness.
   2. Check: the assertions are on the order of events against messages (assigned before the first message,
      unassigned after the last acknowledgement), not only on the set of events.
7. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/PartitionAssignmentsTests.kt
   1. Proves the locking: once stopped, a message is refused rather than handed over after its partition was
      unassigned; events are emitted outside the lock, in the order the steps ran.
   2. Check: the “outside the lock” case needs a second thread that would deadlock if the lock were held; confirm it
      would.
8. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/ConsumerHealthTests.kt
   and /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/ConsumerFatalFailureTests.kt
   1. Proves: a subscribe refused as busy, for hours, never fails readiness; a stopped consumer isn’t ready; a retried
      message shows in the detail, escaped, with readiness staying green; a fatal failure while subscribing closes the
      consumer, so `receive()` throws it.
   2. Check: “stays ready” cases assert readiness itself, not just the absence of an exception.
9. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarSchemaFetchRetryTests.kt
   1. Proves: a message whose writer schema couldn’t be fetched decodes once the broker is back (retried, not
      skipped).
   2. Check: it asserts the message’s value arrives after recovery, which is the outcome that separates a retry from a
      skip.
10. /Users/msollecito/coding/workspace/swissknife/modules/pulsar/test/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/test/utils/PulsarClientInternalsSpecification.kt
    1. Proves without a broker that every internal the internals module reaches still exists in this Pulsar version.
       It runs in swissknife, pillar and each service’s starter.
    2. Check: it covers each reach the internals module makes (receive queue, acknowledgement vector, positions,
       assignment listener); a reach missing here fails only in production.
11. /Users/msollecito/coding/workspace/pillar/modules/messaging/implementation/src/test/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessorTests.kt
    1. Proves: a failing handler is retried in place, with doubling delays, before the next message; a fatal failure
       from reading a value, from a handler, from the source, or carried in a JDK wrapper during a stop halts the
       processor with that failure; an unhandled type is acknowledged without reading its value; a logged type header
       can’t forge a line.
    2. Check: the handler-retry case asserts the exact attempts and the virtual time (strong). The halt cases assert
       the failure the halter got is the original, not a wrapper.
    3. Weak:
       1. The four “… is retried in place without halting or acknowledging it” cases (no event type, unparseable type,
          unknown version, mismatched type) assert not halted, not acknowledged and the next message not processed.
          They don’t count retries, and they don’t show that the message goes through once it becomes readable, so a
          processor that stalled after one attempt would pass. The value-readable-later case shows recovery for
          values only.
       2. “processing events by reacting / ignoring them” assert only that messages were acknowledged, not what the
          handler received (the dispatch case covers routing).
12. /Users/msollecito/coding/workspace/pillar/modules/messaging/pulsar/avro/src/test/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/PulsarEventProcessorDecodeRetryTests.kt
    and /Users/msollecito/coding/workspace/pillar/modules/messaging/pulsar/avro/src/test/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/PulsarFactoryDefaultsTests.kt
    1. Proves, with a broker paused or its connection dropped during the first schema fetch: the event is delayed,
       not skipped, and the processor doesn’t halt. Also proves pillar’s new defaults: a new subscription starts from
       the earliest message, and a producer doesn’t chunk.
    2. Check: the defaults file is the one place the earliest-message behaviour change is pinned; read it as the
       contract for callers.
13. /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/SuspendRethrowingAfterTests.kt
    1. Proves `suspendRethrowingAfter` (J10, the transaction rollback’s form): a fatal cleanup failure is thrown,
       unwrapped, with the block’s failure suppressed onto it; a caller’s cancellation is left untouched by a failing
       cleanup, a shared parent’s included; an interruption from a cleanup leaves the thread’s flag alone.
    2. Check: the cancellation cases assert the exact exception instance that propagates (`isSameInstanceAs`), not
       only its type.
14. /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/FatalFailuresTests.kt
    1. Proves `isFatal` and its JDK transport wrappers: a wrapper of a wrapper carrying a fatal failure is fatal; a
       library’s own wrapper isn’t; a looping chain and an unreadable cause end the walk; many callers unwrapping at
       once suppress only one wrapper.
    2. Check: which wrappers count as transport wrappers is the policy’s biggest judgement call; the parameterised
       list is where it’s stated.
15. /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/SuspendCatchingFailuresTests.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/RethrowingAfterTests.kt
    1. Proves: a timeout inside the block is a failure while the caller’s own cancellation propagates; out of memory
       and a class that can’t link are rethrown; an interruption is kept.
    2. Pins a known gap: `RethrowingAfterTests`’ “a cleanup that fails fatally” asserts that an `OutOfMemoryError` from
       the cleanup is suppressed onto a non-fatal failure, which is the behaviour backlog-parked.md calls a defect (J10
       section). If that item is picked up, this test changes with it.
16. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlTransactionTests.kt
    1. Proves: a nested call joins the outer transaction, and joining with a stricter definition is refused; a
       rollback over a broken connection; a stream lives only inside its transaction; writing while collecting a
       stream; a held connection refuses calls after its scope ended.
    2. Check: each case asserts the rows left in the table, which is the real outcome.
    3. Weak: “writing through a second client inside the first client’s transaction, which rolls back” and “using a
       transaction from a coroutine outside its context” assert the attempt only `isFailure()`. A rollback failure
       replacing the action’s own failure would still pass (listed in backlog-parked.md, J10 follow-ups).
17. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlCancellationTests.kt
    1. Proves: 2,000 calls cancelled at random delays leave no server session and a full pool; long statements in a
       bounded read, a stream, an update and a batch are cancelled on the server; a refused dispatcher task fails its
       caller; commit and rollback after the executor shut down.
    2. Check: the stress case asserts `sessionsOf(name) == 0` and that all 8 connections can be held afterwards. That
       is the leak proof, so confirm it runs after every cancellation has settled.
18. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/connection/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/connection/UrlOptionsTests.kt
    1. Proves: each refused URL option is refused, however spelt, and after a `#`; credentials in the URL’s user
       information are refused; options the driver reads are honoured.
    2. Check: the refused list matches `RefusedUrlOptions.kt`, and the refusal text never echoes a value.
19. /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/migrator/flyway/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/migrator/flyway/PostgresFlywayMigratorTests.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/sql/migrator/flyway/src/test/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabaseMigratorTests.kt
    1. Proves: two migrators at once run the migrations once (`migrationRuns() == 1`); a migrator dying while holding
       the lock lets the next one run; a misnamed file or a missing location fails; placeholders stay text; the lock
       wait is bounded and cancellable; a database’s Flyway settings can’t switch our checks off.
    2. Check: the concurrency cases use gates to force the interleaving instead of sleeping, so they’re deterministic.
20. /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/test/containerized/src/containerBasedServiceTest/kotlin/sollecitom/services/example/database/postgres/migrator/test/containerized/MigratorImageTests.kt
    1. Proves, on the built migrator image: it migrates, a second run changes nothing, and a bad
       `POSTGRES_CONNECTION_TIMEOUT` is refused before migrating.
    2. Check: “changes nothing” asserts both exit codes and that Flyway’s history holds exactly version 1, so it
       checks the history, not only the exit code.
21. /Users/msollecito/coding/workspace/swissknife/modules/core/domain/src/test/kotlin/sollecitom/libs/swissknife/core/domain/lifecycle/ProcessHalterTests.kt
    1. Proves: the halt exits non-zero from another thread; the deadline forces termination after the grace period
       and starts before logging; logging that fails or blocks for good, an interrupted deadline, or a deadline thread
       that can’t start still ends in a halt; concurrent fatal failures give one halt.
    2. Check: the “blocks for good” cases really block the logger (not just delay it).
22. /Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HttpApiFatalFailureTests.kt
    1. Proves (K6): a fatal failure in an endpoint, a filter or while a body is copied halts, naming the method and
       path without the query; an ordinary exception doesn’t halt; two at once give one halt; the halting handler is
       outermost; bodies nested to the parsing and validation limits are read on a request thread without overflow.
    2. Check: the endpoint case asserts status 500 and the halt; whether the body is the fixed `http.server-failed`
       problem isn’t asserted here.
23. /Users/msollecito/coding/workspace/swissknife/modules/json/utils/src/test/kotlin/sollecitom/libs/swissknife/json/utils/checker/BoundedSchemaNestingRuleTests.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/json/utils/src/test/kotlin/sollecitom/libs/swissknife/json/utils/checker/BoundedRecursivePatternRuleTests.kt
    1. Proves (K11): self-referring and dynamic-reference schemas are refused; depth adds up through references,
       combinators and arrays, with the boundary at exactly the maximum; the path caps; a schema shaped like the
       workspace’s deepest is accepted; the pattern allow-list.
    2. Check: each cap has an at-the-limit case and a one-over case.
24. /Users/msollecito/coding/workspace/swissknife/modules/web/client-info/analyzer/src/test/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/ConcurrentAnalysesTests.kt
    and /Users/msollecito/coding/workspace/swissknife/modules/web/client-info/analyzer/src/test/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/NestedUserAgentTests.kt
    1. Proves (K11’s caps): 50 distinct real User-Agents analysed all at once each get their client; nested,
       over-long and over-punctuated User-Agents are refused before Yauaa runs, quickly and without overflowing a
       512 KiB stack. K11’s analysis gate and its tests were removed on the owner’s decision of 30 December 2026.
    2. Check: the concurrency test releases every analysis together on virtual threads and asserts none gets an
       unknown client; it pins that a burst is analysed, not how many analyses run at once, which nothing bounds
       (the owner’s choice).
25. /Users/msollecito/coding/workspace/swissknife/modules/json/parsing/src/test/kotlin/sollecitom/libs/swissknife/json/parsing/JsonParsingTests.kt
    1. Proves: everything RFC 8259 refuses is refused, valid JSON parses, bytes that aren’t UTF-8 are refused, a
       refusal never repeats the text, a repeated name is refused, org.json’s stack overflow is thrown as itself, and
       nesting at the limit works on the smallest stack a service runs with.
    2. Check: the refused and accepted lists are parameterised; read them as the definition of “strict”.
26. /Users/msollecito/coding/workspace/element-service-example/content/service/test/in-process/src/test/kotlin/sollecitom/services/example/service/test/in_process/InProcessServiceTests.kt
    1. Proves: a service whose consumed topic doesn’t exist refuses to start, naming the topic (the start-up order).
    2. Weak: it builds a `RecordingProcessHalter` and never checks it, so a halt during the failed start would go
       unnoticed (parked, J10).
27. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/jib/JibDockerBuildConventionTests.kt
    1. Proves: a `.nar` on the runtime classpath is in the image and on its classpath, after the service’s own entries;
       an entry no image can hold fails the build; the image JVM gets the main arguments first.
    2. Check: it asserts the image’s file list and classpath, not that a class in the `.nar` loads. The services’
       containerized tests, which publish from the image, are what prove that.
28. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/AlignedVersionLinesTests.kt
    1. Proves: a Netty module asked for at an older patch, directly or brought by a library, resolves to the rest of
       Netty’s version; `netty-tcnative`, on its own line, is left alone.
    2. Check: the transitive case reproduces the real one (`async-http-client` bringing `netty-codec-http2`).
29. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyRuleTests.kt
    and /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyConventionsTests.kt
    1. Proves (J9): catching a root type, directly, through import aliases or chains of typealiases, as a later catch
       clause, or through Flow’s `catch`, is refused; comments, strings and look-alike declarations aren’t; a dropped
       standard-library result fails the compile; only the module holding the policy may catch everything, in main code
       only.
    2. Check: what the rule lets through. Empty failure handlers (`getOrElse {}`) aren’t refused (parked, J9
       follow-up).
30. /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/dependency/platform/PlatformAlignmentTests.kt
    and /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersionTests.kt
    1. Proves: a family member moved above its BOM’s version fails `check` (a test dependency included), unless a
       floor raised it; floors resolve upward and are checked after resolution.
    2. Check: the case G1’s review found (a `strictly` or enforced-platform version below a floor) is covered by name.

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
