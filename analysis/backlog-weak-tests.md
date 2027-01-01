# Backlog: weak tests and untested contracts

> Written 30 December 2026, 17:41 GMT, from the two test reviews behind
> [REVIEW-GUIDE.md](library-feature-adoption/REVIEW-GUIDE.md) (“Tests to review”). It records
> every test found weak (one that checks that something happened, not what came of it) and the two contract changes
> no test pins. Nothing here has been changed. Each entry says what the problem is, why it might not be one, and what
> it would cost if it is. Entries are ranked by cost if right times likelihood, highest first.

## Ranked entries

1. **Pillar’s processor: four “retried in place” cases**
   1. Test: [MessagingEventProcessorTests.kt](../pillar/modules/messaging/implementation/src/test/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessorTests.kt),
      `a message without an event type is retried in place without halting or acknowledging it`,
      `a message with an unparseable event type is retried in place without halting or acknowledging it`,
      `an unknown version of a handled event type is retried in place without halting or acknowledging it`,
      `a value whose type differs from its message header is retried in place without halting or acknowledging it`.
   2. Problem: `neverProcessedOrAcknowledged()` asserts `halted` is false, `handlerInvocations` is 0, and neither the
      message nor the next one was acknowledged. Nothing counts retries or shows the message going through once
      readable, so a processor that stalled after one attempt would pass.
   3. Status: done (pillar 1.0.77, 31 December 2026): the four cases assert the source's reports (attempt, delay,
      elapsed, then the end). Left over: the window is now 5 s, so a processor that gave up after a fourth attempt
      (due at 7 s) would pass; the old 10-minute window would have caught a give-up that halted or acknowledged.

2. **A failed start halts the process: no test**
   1. Test: none. The behaviour is the last line of
      [Starter.kt](../element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Starter.kt)
      (`suspendCatchingEverything { service.start() }.onFailure { failure -> halter.halt(failure, circumstances = "starting the service") }`),
      and the same in
      [Starter.kt](../modulith-example/content/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Starter.kt).
   2. Problem: the start-up order now starts the modules, consumers included, before the check that a consumed topic
      exists. If `start()` then fails and the starter doesn’t halt, whatever the modules started keeps running without
      the HTTP adapters. No test runs a starter whose start fails.
   3. Why I might be wrong: the line is short and reviewed. Element’s
      [InProcessServiceTests.kt](../element-service-example/content/service/test/in-process/src/test/kotlin/sollecitom/services/example/service/test/in_process/InProcessServiceTests.kt)
      (`a service whose consumed topic doesn't exist refuses to start, naming the topic`) proves `start()` fails, which is
      the halt’s trigger. With the health adapter never started, Kubernetes probes would also fail and restart the pod.
      I couldn’t check whether the client and pool threads left behind are non-daemon, which is what would keep the JVM
      alive.
   4. Cost if right: a refactor of `main` (the landing already caught one, `main` returning a `Result`) drops the halt
      unnoticed. An operator sees a pod that never becomes ready, or is restarted by its probes, while its consumers
      may already be processing events with no HTTP side. Consumers could acknowledge events in an instance nobody can
      reach or observe.

3. **The ordered consumer has no merge case**
   1. Test: [PulsarStreamConsumerTests.kt](../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarStreamConsumerTests.kt)
      (no case); the merge is tested only in
      [PulsarPartitionAssignmentAwareConsumerTests.kt](../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPartitionAssignmentAwareConsumerTests.kt),
      `a merge unassigns both parents after their last messages, and assigns the child, with a new id, before its first`.
   2. Problem: the split case, `a split mid-stream drains the parent before its children, and each child comes in full order`,
      asserts every value arrives once and in order per segment. The merge case asserts only the order of assignment
      events against messages: `consumer.indexOf("U$parent")` is after `consumer.lastIndexOfMessage(parent)`, and the
      child is assigned before its messages. It doesn’t assert that every message arrives, once, in order, across a merge.
   3. Why I might be wrong: both consumers run the same `PulsarStreamMessageConsumer` and its release check, so the
      merge path is exercised. v5, not our code, decides when a merged child starts. Merges are rare operator actions.
   4. Cost if right: after a segment merge, a consumer could process a child’s messages before a parent’s last ones,
      or drop or repeat a message. A handler keeping per-key state would apply updates out of order. A consumer would
      see stale or inconsistent views, with nothing logged.

4. **The ordered hand-over isn’t forced under load**
   1. Test: PulsarStreamConsumerTests.kt (path in entry 3),
      `with more consumers than segments, one stopping with messages unacknowledged hands the segment over, and the next owner resumes at the first of them in order`.
   2. Problem: the hand-over happens on a graceful `stop()` with a small backlog (30 messages). No case moves a
      segment while the old owner is still busy handling, which is where v5 must wait for its acknowledgements.
      Already noted in F2 ([backlog-parked.md](backlog-parked.md)).
   3. Why I might be wrong: `a skip as the last message of a segment that moves lets the release complete, …` moves a
      segment while a skip is held, which exercises the release check. The design measured the hand-over pause with a
      10 ms handler (1.6 s at a queue of 100, 12.7 s at 1,000), so the path ran under load once, outside the suite.
   4. Cost if right: during a rolling deploy, two instances could process the same segment’s messages concurrently or
      out of order, which is the v4 behaviour this work set out to fix. A consumer would see duplicates or reordering
      only under load, which is hard to reproduce.

5. **`verifyFailurePolicy` lets empty failure handlers through**
   1. Test: [FailurePolicyRuleTests.kt](../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/failure/policy/FailurePolicyRuleTests.kt)
      (no case for `getOrElse {}` or `onFailure {}`).
   2. Problem: the rule refuses broad catches and dropped results, but an empty handler discards a failure just as
      silently, and no test says whether it is refused (it isn’t). Already parked as the “J9 follow-up”.
   3. Why I might be wrong: J10’s deliberate discards are written as `val _ = …` with a comment, so new code follows
      that idiom by example. How many empty handlers exist today isn’t known, so the gap may be empty.
   4. Cost if right: a failure (a failed acknowledgement, a failed rollback) swallowed with no log. An operator sees
      nothing, while data quietly diverges.

6. **The decode table’s retry rows are tested with hand-built failures only**
   1. Test: [PulsarDecodeFailureTests.kt](../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodeFailureTests.kt),
      `corrupt bytes are skipped, and failures more resources or a fix could decode are retried`,
      `each row's case is classified as that row, as a skip or a retry`.
   2. Problem: the cases build failures by hand with invented stack frames (`thrownAt("org.apache.avro…")`). They prove
      the classifier, not that Pulsar or Avro throw those shapes. A Pulsar or Avro upgrade could change the shape of a
      transient failure so that it matches a skip row.
   3. Why I might be wrong: every skip row (truncated, bad varint, index out of range, malformed data, beyond any JVM,
      no writer schema, null value) has a real-bytes case through Pulsar in
      [PulsarDecodingBrokerTests.kt](../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/PulsarDecodingBrokerTests.kt).
      A failure matching no row is retried, not skipped, so a changed shape usually turns into a retry. Matching uses
      exact classes and refuses any chain holding a Pulsar client exception.
   4. Cost if right: a transient failure (a schema fetch during a broker blip) classified as corrupt, so the message is
      acknowledged and dropped. A consumer silently misses an event, with only one log line.

7. **A second row fails element’s single-row reads: no element test**
   1. Test: none at the service level. The four element files reading with `RowLimit.of(1)` are
      [CompliancePlansOperations.kt](../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/operations/CompliancePlansOperations.kt),
      [RequirementsOperations.kt](../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/operations/RequirementsOperations.kt)
      and [StandardsOperations.kt](../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/operations/StandardsOperations.kt)
      in the compliance plan outputs manager, and
      [PostgresCompliancePlansRepository.kt](../element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/PostgresCompliancePlansRepository.kt).
   2. Problem: under R2DBC some of these reads returned the first of several rows (element `c837aa9`). The new contract
      (a second row fails) is pinned only by swissknife’s generic
      [SqlClientTests.kt](../swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlClientTests.kt)
      (`reading at most one row past the cap`). A change in element back to a larger cap with `firstOrNull` would pass
      every test.
   3. Why I might be wrong: the tables these reads query have unique constraints on the keys they filter by (V1:
      `UNIQUE (customer_id, compliance_plan_id)` on `Compliance_Plan_Views`, and the reports’ unique keys), so a
      second row can’t exist today, whatever the read does.
   4. Cost if right: only if a query stops filtering by a unique key, or a constraint is dropped. Then a client asking
      for one compliance plan could get an arbitrary one of several, with no error.

8. **Pillar’s no-chunk default asserts only that the send failed**
   1. Test: [PulsarFactoryDefaultsTests.kt](../pillar/modules/messaging/pulsar/avro/src/test/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/PulsarFactoryDefaultsTests.kt),
      `a producer made without a customizer doesn't chunk, so a value the broker can't take as one entry is refused`.
   2. Problem: it asserts `attempt.isFailure` is true. Any failure passes, a timeout or a broker that is down included,
      not only `Refused.TooLarge`.
   3. Why I might be wrong: if chunking were on, the send would succeed and the test would fail, so it does catch the
      default it names. swissknife’s producer tests assert `TooLarge` with its effect.
   4. Cost if right: a flaky broker in the test would hide a changed default for one run. The default itself (no
      chunking) is still pinned, so a consumer is unlikely to see anything.

9. **The producer’s “not published” is read from the failure, not the topic**
   1. Test: [PulsarProducerTests.kt](../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarProducerTests.kt),
      `a value one byte over the message size limit is refused as too large, not published`,
      `a value under the client's limit but over the broker's is refused as too large, not published`,
      `producing after the producer stopped is refused as a closed producer, not published`,
      `producing to a topic that doesn't exist is refused as a missing topic, not published`.
   2. Problem: `isRefusedAs` asserts `failure.effect == Effect.NotPublished`, the failure’s own claim. No case reads the
      topic afterwards.
   3. Why I might be wrong: the size refusal happens in `SizeLimitedSchema.encode`, before anything is sent, so the value
      can’t reach the topic. The broker-limit case is refused by the broker itself, and a missing topic has nowhere to
      write.
   4. Cost if right: a value our code says wasn’t published was published. A caller would retry and duplicate an event,
      and a consumer would see it twice.

10. **The basic skip test doesn’t check that the skip was acknowledged**
    1. Test: PulsarStreamConsumerTests.kt (path in entry 3), `an undecodable message is skipped, and the next one is handed over`.
    2. Problem: it asserts only `received.value == 2`. A skip that is logged but never acknowledged would pass, and the
       corrupt message would come back after every restart.
    3. Why I might be wrong: `a skip as the last message of a segment that moves lets the release complete, …` waits for
       `backlog(topic, subscription) == 0L`, which includes the skips. The unit tests in
       [TopicAcknowledgementsTests.kt](../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/consumer/TopicAcknowledgementsTests.kt)
       pin when a skip is sent.
    4. Cost if right: a corrupt message redelivered and skipped on every restart, never leaving the backlog. An operator
       sees a backlog that never drains, plus a repeated log line.

11. **Two transaction tests assert only `isFailure()`**
    1. Test: [SqlTransactionTests.kt](../swissknife/modules/sql/postgres/access/src/test/kotlin/sollecitom/libs/swissknife/sql/postgres/access/SqlTransactionTests.kt),
       `writing through a second client inside the first client's transaction, which rolls back`,
       `using a transaction from a coroutine outside its context`.
    2. Problem: each asserts `assertThat(attempt).isFailure()` beside the rows left. A rollback failure replacing the
       action’s own failure would still pass. Also in backlog-parked.md (J10 follow-ups).
    3. Why I might be wrong: the rollback now goes through `suspendRethrowingAfter`, whose own tests in
       [SuspendRethrowingAfterTests.kt](../swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/SuspendRethrowingAfterTests.kt)
       pin that the block’s failure is the one thrown, with the cleanup’s suppressed onto it.
    4. Cost if right: a caller would catch a rollback error instead of its own, and translate or log the wrong cause. An
       operator debugging a failed write would read a misleading error.

12. **`RethrowingAfterTests` pins a fatal cleanup failure being hidden**
    1. Test: [RethrowingAfterTests.kt](../swissknife/modules/kotlin/failure-policy/src/test/kotlin/sollecitom/libs/swissknife/kotlin/failure/policy/RethrowingAfterTests.kt),
       `a cleanup that fails fatally`.
    2. Problem: it asserts that the block’s `IllegalStateException` is thrown, with the cleanup’s `OutOfMemoryError` in
       `suppressedExceptions`. A fatal failure thus travels hidden inside a non-fatal one, and no policy check reads the
       suppressed list. backlog-parked.md (J10 section) calls this a defect; the test makes it the contract.
    3. Why I might be wrong: the images exit on a real out-of-memory (`-XX:+ExitOnOutOfMemoryError`, per
       `ProblemJsonErrorHandler`’s KDoc), so the commonest fatal failure ends the process anyway. `suspendRethrowingAfter`,
       which transactions use, already throws a fatal cleanup failure.
    4. Cost if right: a `LinkageError` or `StackOverflowError` during a blocking cleanup (a cursor’s close) is retried or
       translated instead of halting. A process with a broken class path keeps serving, failing some requests.

13. **Element’s failed-start test never checks its halter**
    1. Test: InProcessServiceTests.kt (path in entry 2), `a service whose consumed topic doesn't exist refuses to start, naming the topic`.
    2. Problem: it passes `RecordingProcessHalter()` inline and asserts only
       `assertThat(attempt).isFailure().messageContains("compliance-plan-events")`. A halt during the failed start would
       go unnoticed. Also in backlog-parked.md.
    3. Why I might be wrong: in this test nothing but the starter would halt, and the starter isn’t involved. The
       contract specifications check their halters after each test.
    4. Cost if right: a component that halts the process during a failed start (a consumer seeing a fatal failure) would
       pass this test. An operator would see a crash where a clean refusal was expected.

14. **The stream consumer test helper drops failures**
    1. Test: PulsarStreamConsumerTests.kt (path in entry 3), the private `collectAcknowledging`.
    2. Problem: `val _ = suspendCatchingFailures { while (true) consumer.receive()… message.acknowledge() }` ends silently
       on any non-fatal failure, a failing `acknowledge()` included.
    3. Why I might be wrong: all four of its uses sit in the three hand-over and moved-segment cases, and each of those
       waits for `backlog(topic, subscription) == 0L`. A failed acknowledgement would leave a backlog and fail them.
    4. Cost if right: little; a future case without a backlog check could miss a failing acknowledgement.

15. **Pillar’s “reacting / ignoring” cases assert only acknowledgements**
    1. Test: MessagingEventProcessorTests.kt (path in entry 1), `processing events by reacting to them at application level`,
       `processing events by ignoring them at application level`.
    2. Problem: both assert `assertThat(messages).each { it.wasAcknowledgedSuccessfully() }`, not that the handler ran
       or what it received.
    3. Why I might be wrong: `events are dispatched to the handler registered for their type` and the retry cases count
       handler calls; these two cases are about the result types, both of which acknowledge.
    4. Cost if right: low; a processor acknowledging without calling the handler would fail the dispatch case.

16. **The decode fuzz tests prove consistency, not correctness**
    1. Test: [AvroDecodeFuzzingTests.kt](../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/AvroDecodeFuzzingTests.kt)
       and [JsonDecodeFuzzingTests.kt](../swissknife/modules/pulsar/messaging/adapter/src/test/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/decoding/JsonDecodeFuzzingTests.kt),
       `no decode outcome is unmatched, and every skip is a skip in both reader modes and on a larger stack`.
    2. Problem: they assert no outcome is `Unmatched` and a skip is a skip everywhere, not that any skip is right.
    3. Why I might be wrong: that is their stated purpose; correctness is entry 6’s and the broker tests’ job.
    4. Cost if right: none beyond entry 6.

17. **One receive-queue case reads the queue back through the internals that set it**
    1. Test: PulsarStreamConsumerTests.kt (path in entry 3), `the receive queue set on a Stream consumer builder reaches every segment consumer`.
    2. Problem: it reads `consumer.segmentReceiveQueues()`, through the same internals module that applied the value.
    3. Why I might be wrong: `the ordered consumer's receive queue is the one its options set` and the shared consumer’s
       case read `admin.grantedPermits(…)` from the broker, which is independent.
    4. Cost if right: none beyond what the broker-read cases already catch.

18. **The Jib test checks the classpath, not that the `.nar` loads**
    1. Test: [JibDockerBuildConventionTests.kt](../gradle-plugins/components/base/src/test/kotlin/sollecitom/plugins/conventions/task/jib/JibDockerBuildConventionTests.kt),
       `an image's classpath holds a runtime classpath file that isn't a jar, such as a nar`.
    2. Problem: it asserts `"app/libs/checksum.nar" in image.keys` and `"/app/libs/checksum.nar" in image.classpath()`,
       not that a class inside loads.
    3. Why I might be wrong: both services’ containerized tests publish from the built image, which fails without
       `circe-checksum`; that is how the landing found the bug.
    4. Cost if right: none while the services’ image tests run.

19. **The K6 endpoint halt case doesn’t assert the body**
    1. Test: [HttpApiFatalFailureTests.kt](../swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HttpApiFatalFailureTests.kt),
       `a fatal failure in an endpoint halts, naming the request's method and path but not its query`.
    2. Problem: it asserts `response.status == 500` and the halt, not the fixed `http.server-failed` body.
    3. Why I might be wrong: very likely wrong. [HttpApiTests.kt](../swissknife/modules/web/api/utils/src/test/kotlin/sollecitom/libs/swissknife/web/api/utils/api/HttpApiTests.kt),
       `a fatal failure that gets past the filters is answered with the fixed server failure, …`, asserts the problem body,
       its content type, that nothing leaks, and the halt.
    4. Cost if right: none.

20. **The User-Agent gate’s tests**
    1. Test: [ConcurrentAnalysesTests.kt](../swissknife/modules/web/client-info/analyzer/src/test/kotlin/sollecitom/libs/swissknife/web/client/info/analyzer/ConcurrentAnalysesTests.kt),
       `ordinary traffic of distinct real User-Agents gets its clients analysed`.
    2. Moot: the gate was removed (swissknife 1.0.114). The remaining concurrency test shows concurrent callers each
       get their client; Yauaa serialises analyses behind one lock, so it doesn't show analyses running in parallel.
