# What the library adoption work changed

> Written 30 December 2026, 08:22 GMT, from the plan ([README.md](README.md)), the designs it links, and `main` of each
> repository; brought up to the J landing on 30 December 2026, 17:08 GMT. It lists what has landed: swissknife up to
> 1.0.112, pillar up to 1.0.75, gradle-plugins up to 1.0.72, acme-schema-catalogue 1.0.23, and modulith-example,
> element-service-example and examples on those versions (lattice and tools on swissknife 1.0.105). Where the plan and
> the code disagree, the code wins; the differences are listed in the last section. A review guide, with the files to
> read first: [REVIEW-GUIDE.md](REVIEW-GUIDE.md).

The owner’s mandate was to switch the libraries in groups 1 and 2, and to use the up-to-date patterns of the libraries
we keep, with every behaviour kept or made strictly better. The Pulsar move is the largest change and gets the most
space.

## What changed, in one screen

### Library switches

1. **Pulsar client v4 to v5, on scalable topics:** topics are `topic://…`; consumers keep per-partition order (a
   partition is now a segment); an undecodable message is skipped instead of crash-looping the service; everything else
   retries in place; sends say whether retrying can help.
2. **R2DBC to JDBC with HikariCP on virtual threads:** repositories call a small coroutine SQL client; Spring, Reactor
   and R2DBC leave the service images; a standalone read states its row cap.
3. **Liquibase to Flyway:** migrations are plain `V1__name.sql` files; Flyway’s own lock replaces ours; 8 jars fewer.
4. **Guava out:** the JDK parses IP literals, Caffeine holds the gateway’s token cache; IPv6 clients no longer get a 400.
5. **semver4j out:** minimum dependency versions are Gradle constraints.
6. **git-version out:** image tags come from a lazy `git rev-parse HEAD`.
7. **The hand-written SBOM script to the CycloneDX Gradle plugin:** the same coordinates, with the configuration cache.

### Newer patterns of the libraries we keep

1. **Strict JSON at trust boundaries:** malformed JSON in request bodies, headers and Pulsar messages is refused.
2. **One request-body limit,** `1MiB` by default, answered with 413 before any filter reads the body.
3. **The time zone comes from the caller** (kotlinx-datetime 0.9): nothing reads the machine’s zone.
4. **OpenAPI 3.1 response validation by the validator itself** (Atlassian 3.0.0); Swagger 2 specifications are
   refused.
5. **Images run on JDK 25, the LTS we build on,** with native access enabled; the Gradle daemon’s JVM is pinned.
6. **Smaller adoptions:** unused coroutine debug jars out, an unsafe JWT factory deleted, Kotlin 2.5’s unused-return
   checker satisfied, Avro’s non-deprecated `addTypes`, the validator’s renamed coordinate, a pinned NATS test image.

### Other changes made along the way

1. **Typed refusals (K-b):** every 4xx and 5xx body is `application/problem+json` with a stable reason name and facts.
2. **Fatal failures on requests halt the process (K6):** one halter per process, given to every server and processor.
3. **Caps on recursive readers (K5, K6, K11):** deep JSON, deep JWT claims, schema nesting and long User-Agents are
   bounded before they can overflow a request thread.
4. **YAML configuration in its own module (K9):** our configuration code no longer brings Jackson 2, SnakeYAML and
   kotlin-reflect to starters that read no YAML (Pulsar v5’s client brings Jackson 2 and SnakeYAML back into the
   service images, section 15).
5. **The failure policy everywhere (J1 to J10):** broad catches go through `catchingFailures` and
   `suspendCatchingFailures`, so fatal failures and cancellation are never swallowed, and `verifyFailurePolicy` keeps
   new code on them.
6. **Build logic (G1, H, K4):** releases are adopted only after seven days; test images are pinned by digest.
7. **JDBC follow-ups and Flyway follow-ups (L2):** a refused task fails its caller; the element service image carries no
   migrator code.

---

## 1. Pulsar: v4 to v5 and native scalable topics

Swissknife’s Pulsar modules are rebuilt on `pulsar-client-v5`, and every topic is a native scalable topic. The v4 API
left production code: only `pulsar-messaging-internals` has it on its compile classpath, so a v4 import fails to compile
anywhere else. Pillar’s messaging modules, both services and the examples repository moved in the same batch. Nothing
is deployed and no data exists, so there is no migration or compatibility layer.

Design: [../pulsar-v5-migration-design.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/pulsar-v5-migration-design.md). Upstream issues it reports:
apache/pulsar#29836 and #29939.

### 1.1 Creating the client, and its settings

The call site is unchanged; what `newClient` builds is the v5 client. Two settings are new and two are retired.

Before (swissknife, v4):

```kotlin
private fun PulsarClientSettings.clientBuilder(): ClientBuilder = PulsarClient.builder()
    .loadConf(otherSettings)
    .brokerURI(brokerUrl)
    .connectionTimeout(connectionTimeout.inWholePulsarMilliseconds, MILLISECONDS)
    .operationTimeout(operationTimeout.inWholePulsarMilliseconds, MILLISECONDS)
    .lookupTimeout(lookupTimeout.inWholePulsarMilliseconds, MILLISECONDS)
```

After (swissknife, `pulsar-utils`):

```kotlin
fun PulsarClientConfiguration.newClient(environment: Environment, customize: PulsarClientBuilder.() -> Unit = {}): PulsarClient {
    val settings = settings(environment)
    return settings.clientBuilder().apply(customize).maxMessageUncompressedSize(MemorySize.ofBytes(settings.messageSizeLimit)).build()
}
```

A service still writes `ServiceProperties.pulsar.newClient(environment).withReadinessCheck()`. What changes for callers:

1. **New:** `<root>.message.size.limit` (L, `5MiB` by default, Pulsar’s default broker limit), applied after the
   customiser so nothing can undo it, and `<root>.consumer.hand.over.limit` (`2m`), how long a consumer’s subscribe may
   be refused as busy before it warns.
2. **Retired:** `<root>.lookup.timeout` and `<root>.configuration.*`. v5 has nowhere to put them: lookups use the
   operation timeout and there is no `loadConf`. A stale key is reported at start-up, not refused, so no service stops
   starting.
3. **TLS and authentication** go through the `customize` lambda, now over v5’s `PulsarClientBuilder`. The v5 client
   verifies TLS hostnames by default.

### 1.2 Topics: `Topic.Kind` and scalable topics

`Topic` was a sealed class with a `persistent: Boolean`. It is now a plain class with a `Kind`, of which there is one
today, `Scalable` (protocol `topic`). No part of a name may contain the message ID format’s separators (`-:TOPIC:`,
`-:ID:`).

Before and after (element-service-example):

```kotlin
private val compliancePlanEventTopic = Topic.parse("persistent://example-shared/common/compliance-plan-events")
```

```kotlin
private val compliancePlanEventTopic = Topic.parse("topic://example-shared/common/compliance-plan-events")
```

The type (swissknife `messaging-domain`, trimmed):

```kotlin
class Topic private constructor(val kind: Kind, val namespace: Namespace, val name: Name) {
    sealed interface Kind {
        val protocol: Name
        data object Scalable : Kind { override val protocol = Name("topic") }
        class Unrecognised private constructor(override val protocol: Name) : Kind // only for reading lineage
    }
    companion object {
        fun scalable(name: Name, namespace: Namespace = Namespace.default): Topic = of(Kind.Scalable, namespace, name)
    }
}
```

What changes for callers:

1. Every `persistent://` literal becomes `topic://`. `Topic.Persistent`, `Topic.NonPersistent` and the `persistent`
   parameters are gone.
2. A topic must exist before use: automatic creation stays off, and a missing topic is named in the refusal.
3. **Per-segment order needs two broker settings,** `scalableTopicEntryBucketBudget=1` and
   `scalableTopicEntryBucketMaxPerSegment=1`, set before any topic is created. Without them order falls back to per
   key. Swissknife’s README lists these and the other operator requirements; the test container sets them.
4. Tests create topics with segments, not partitions: `createScalableTopic(topic, numberOfSegments)` in
   `pulsar-test-utils`. The services’ tests use 10 segments, as the v4 topics had 10 partitions.

### 1.3 Publishing: a size limit, chunking off, and typed failures

The producer API is unchanged. Its defaults moved to v5’s policy types, and chunking went from on to off: Pulsar can
lose a chunked value when its segment changes hands mid-value (probed, reported as apache/pulsar#29939).

Before and after (swissknife `defaultProducerCustomization`):

```kotlin
return enableBatching(false)
    .enableChunking(true)
    .autoUpdatePartitions(true)
    .compressionType(CompressionType.ZLIB)
    .hashingScheme(HashingScheme.Murmur3_32Hash)
```

```kotlin
return batchingPolicy(BatchingPolicy.ofDisabled())
    .chunkingPolicy(ChunkingPolicy.ofDisabled())
    .compressionPolicy(CompressionPolicy.of(CompressionType.ZLIB))
```

Every producer’s schema refuses a value that encodes to more than L, before compression and whatever the customiser
sets, so nothing our producers write is something our consumers can’t read:

```kotlin
override fun encode(message: VALUE): ByteArray = delegate.encode(message).also { if (it.size > limit) throw ValueTooLarge(size = it.size, limit = limit) }
```

A failed send is now `MessagePublishingFailed`, whose `problem` says whether retrying can help (`Refused`: `TooLarge`,
`NotEncodable`, `MissingTopic`, `IncompatibleSchema`, `ProducerClosed`; or `Unavailable`: `MemoryLimitFull`, `Timeout`,
`Connection`, `ClosedWhileSending`, `Other`) and whose `effect` says whether it may have been published. Element’s
notifier now reports only an unavailable Pulsar as a downstream outage:

```kotlin
} catch (failure: MessagePublishingFailed) {
    if (failure.problem !is MessagePublishingFailed.Problem.Unavailable) throw failure
    throw DownstreamServiceUnavailableException(cause = failure, message = "Failed to publish JSON compliance plan event to Pulsar")
}
```

What changes for callers:

1. A value above L is refused before it is sent, as `Refused.TooLarge`. To send larger values, raise L together with
   every broker’s `maxMessageSize`, brokers first.
2. A customiser may turn chunking back on, accepting the loss risk.
3. A full client memory limit fails the send at once (`blockIfQueueFull(false)`), as v4 did; v5’s default would block.
4. Pillar’s factories now default to swissknife’s customisations, where they used to leave Pulsar’s own (batching on,
   no compression, consumers from the latest message).

### 1.4 Consuming

#### Stream and shared consumers

Ordered consumers use one v5 **Stream** consumer per topic; v4’s Failover subscription is what a Stream consumer does
on a broker with one entry bucket per segment. A caller that wants unordered work sharing (v4’s `Shared`) uses a
**shared** consumer over v5’s Queue consumer, from its own factory.

Before (swissknife Avro utils, v4):

```kotlin
fun <VALUE : Any> PulsarClient.newMessageConsumer(serde: AvroSerde<VALUE>, topics: Set<Topic>, instanceInfo: InstanceInfo, customize: ConsumerBuilder<VALUE>.() -> ConsumerBuilder<VALUE> = { defaultConsumerCustomization() }): MessageConsumer<VALUE>
```

After:

```kotlin
fun <VALUE : Any> PulsarClient.newMessageConsumer(serde: AvroSerde<VALUE>, topics: Set<Topic>, instanceInfo: InstanceInfo, options: PulsarStreamConsumerOptions = PulsarStreamConsumerOptions(), customize: StreamConsumerBuilder<GenericRecord>.() -> StreamConsumerBuilder<GenericRecord> = { defaultConsumerCustomization() }): ReadinessAwareMessageConsumer<VALUE>

fun <VALUE : Any> PulsarClient.newSharedMessageConsumer(serde: AvroSerde<VALUE>, topics: Set<Topic>, instanceInfo: InstanceInfo, options: PulsarStreamConsumerOptions = PulsarStreamConsumerOptions(), customize: QueueConsumerBuilder<GenericRecord>.() -> QueueConsumerBuilder<GenericRecord> = { defaultConsumerCustomization() }): ReadinessAwareMessageConsumer<VALUE>
```

What changes for callers:

1. **Consumers return `ReadinessAwareMessageConsumer`,** which a service adds to its readiness (section 1.6).
2. **Avro values are decoded with the writer’s own schema** (`Schema.autoConsume()`) and resolved to the serde’s schema
   by swissknife’s code (`serde.valueResolution()`). That is what lets the adapter tell corrupt bytes from bugs.
3. **`acknowledge()` is cumulative:** it covers this message and every message the topic’s consumer handed over before
   it. Pillar’s processor already works this way (handle, acknowledge, receive). The adapter builds the acknowledgement
   itself, because v5’s own can cover a message of another segment that is still queued.
4. **`name` and `subscriptionName` are available before `start()`;** they used to throw.
5. **`start()` no longer fails when a subscribe fails.** The adapter retries with backoff until stopped, so a fix can
   roll out while an old instance holds a stuck message. Readiness fails only for what no retry fixes.
6. **A crashed consumer holds its segments for up to 60 seconds** (v5’s session grace period); a graceful stop frees
   them at once.
7. A received message’s ID names its segment as its partition, and carries `logEntry` (the broker-entry index and
   append time) when the broker stamps entries.

#### Options and the receive queue

```kotlin
class PulsarStreamConsumerOptions(val decodeRetry: DecodeRetry = DecodeRetry(), val consumerHandOverLimit: Duration = PulsarClientConfiguration.defaultConsumerHandOverLimit, val receiveQueueSize: Int = DEFAULT_RECEIVE_QUEUE_SIZE)
```

1. `receiveQueueSize` is how many messages each segment prefetches: 1,000 by default, as the v4 adapter’s partitions
   did, so throughput and memory exposure match (the owner kept 1,000 on 30 December 2026). v5’s Stream builder has no
   such setting, so it is applied through the internals module and read back; if it can’t be, `start()` fails with
   `PulsarClientUnsupported` rather than running unbounded.
2. `decodeRetry` is how `receive()` waits before re-attempting a decode that may succeed later: 1 s, doubling to 1 min,
   never giving up.
3. Services build the options from their settings with pillar’s `eventConsumerOptions(environment)`, which takes the
   decode retry from the event processor’s own retry settings, so the policy is configured once.
4. The memory a consumer can hold is bounded by the queue, the segments it holds and the largest message it accepts
   (the larger of L and the broker’s `maxMessageSize`). Swissknife’s README gives the formula and how to size for it.

#### Ordered hand-over

When a segment moves to another consumer, or splits or merges, v5 releases it only once its old owner has acknowledged
everything v5 delivered from it. So order holds across the move, where v4’s Failover switched at once and could let two
consumers process the same messages concurrently. The cost is a pause: up to about the queue size times the handler’s
time when the old owner is behind. Measured on 30 December 2026 with a 10 ms handler: 1.6 s at a queue of 100, 12.7 s
at 1,000 (upper bounds). A service with a slow handler lowers its queue and raises its hand-over limit above that wait.
Stopping or crashing a consumer doesn’t wait: closing doesn’t drain, and the next owner gets the unacknowledged messages
again.

#### What happens to a message that fails

| Failure | Before | Now |
|---|---|---|
| Bytes don’t decode against their writer schema, or the writer schema is gone | Halted the processor: the service crash-looped | **Skipped:** acknowledged and logged |
| A null value | Halted | **Skipped** |
| The writer schema can’t be fetched now | Halted | Retried in place |
| The record doesn’t resolve to our schema, or our serde can’t map it | Halted | Retried in place: a fix must be deployed |
| A missing event type, or a version this service doesn’t handle yet | Halted | Retried in place |
| The handler fails | Retried in place | Unchanged |
| A fatal JVM failure (out of memory, a class that can’t link) | Retried in place for ever | Halts the process |

The skip rule is a table of exact exception classes (`DecodeRow`, 20 rows, from truncated bytes to JSON that isn’t an
object), so a transient failure is never mistaken for corrupt data. A skip is acknowledged only once every message
handed over before it is acknowledged, so a skip never acknowledges past a message still being handled. No dead letter
topic was added (owner, 28 December 2026).

#### The partition-assignment-aware consumer

The owner kept it: callers use it to drop and reload caches kept per partition. v5 has no public assignment listener,
so the consumer reaches v5’s internal one through the internals module, which installs a proxy over it after
subscribing.

Before (v4, a Failover listener on Pulsar’s threads):

```kotlin
override fun becameActive(consumer: Consumer<*>, partitionId: Int) = emit(change = PartitionAssigned(partitionId.let(::Index), consumer.topic, consumer.consumerName))
override fun becameInactive(consumer: Consumer<*>, partitionId: Int) = emit(change = PartitionUnassigned(partitionId.let(::Index), consumer.topic, consumer.consumerName))
```

After (from swissknife’s tests):

```kotlin
val consumer = client.newPartitionAssignmentAwareMessageConsumer(setOf(topic), consumerName = Name(name), subscriptionName = Name(subscription), schema = Schema.string())
collectors.launch(start = CoroutineStart.UNDISPATCHED) {
    consumer.partitionAssignmentChanges.collect { change ->
        log += when (change) {
            is PartitionAssigned -> "A${change.topicPartition.partition.id}"
            is PartitionUnassigned -> "U${change.topicPartition.partition.id}"
        }
    }
}
```

What changes for callers:

1. **It is opt-in, in three ways.** A caller asks for it with its own factory; it needs the broker’s two order settings,
   and closes and fails readiness if it is given only part of a segment; and implementing the internals’
   `AssignmentWatch` anywhere else needs `@OptIn(ImplementsPulsarInternals::class)`, an error-level opt-in meant only
   for test doubles.
2. **It promises more than v4 did:** for each partition, events alternate starting with `PartitionAssigned`;
   `PartitionAssigned` comes before any message of the partition that follows it; `PartitionUnassigned` comes only
   once every message of it handed over is acknowledged, with none after it; `stop()` unassigns what is still held.
3. **It fails closed:** if the listener or the release check can’t be resolved, `start()` fails with
   `PulsarClientUnsupported`; if the proxy fails once running, the consumer closes and fails readiness.
4. `Topic.Partition` names a segment’s id (a `Long`, never reused), and `TopicPartition` takes a `Topic`.
5. Nothing outside swissknife uses this consumer today.

#### The internals module

`pulsar-messaging-internals` is the one module that reaches what v5 doesn’t expose: the receive queue, the
acknowledgement vector, message positions, the assignment listener and the broker-entry index. Each call returns
`Reached.Applied` or `Reached.Refused(cause)`, never an exception. Everything but the broker-entry index fails closed.
A no-broker contract test, `PulsarClientInternalsSpecification`, runs in swissknife, pillar and each service’s starter,
so a Pulsar version that moved something fails that build rather than a consumer in production.

### 1.5 Pillar’s processor: retry in place, skip only the undecodable, halt on fatal

The consumer now hands over only messages it decoded and skips only what no deployment could decode. So the processor
no longer treats a decode failure as fatal: a missing or unsupported event type is code not yet deployed, and retries
like a failing handler.

Before (pillar `MessagingEventProcessor`):

```kotlin
private suspend fun ReceivedMessage<EVENT>.consume() {
    val declared = decoding { with(propertyNames) { eventType() } }
    if (declared.name in handledNames) {
        // A version mismatch cannot recover by retrying the same bytes in this process.
        decoding {
            check(declared in handler.handledTypes) { "Unsupported event type ${declared.stringValue}" }
            check(value.type == declared) { "Event type does not match its message header" }
        }
        retryingInPlace { processWithForkedContext { handler(it) } }
    }
    retryingInPlace { acknowledge() }
}
// decoding { } threw UndecodableMessageException, which halted the processor.
```

After:

```kotlin
private suspend fun ReceivedMessage<EVENT>.consume() {
    retryingInPlace(Step.Processing) { process() }
    retryingInPlace(Step.Acknowledgement) { acknowledge() }
}

// inside retryingInPlace: each attempt runs under the failure policy, so a fatal failure reaches onFatalFailure
val failure = suspendCatchingFailures { action() }.exceptionOrNull() ?: return
logger.error(error = failure) { "Failed to ${step.verb} message with ID ${id.stringRepresentation}, key $loggedKey, and event type $loggedEventType. Retrying it in $retryDelay" }
when (step) {
    Step.Processing -> processingFailed(failure, failures, retryDelay)
    Step.Acknowledgement -> acknowledgementFailed(failure, failures, retryDelay)
}
```

What changes for callers:

1. A message whose type is missing, unreadable or in an unsupported version retries in place until a fix is deployed,
   where it used to halt the service.
2. A fatal failure from mapping the value, the handler or the acknowledgement reaches `onFatalFailure` (the process’s
   halter) instead of retrying for ever.
3. Each retry is reported to the message’s source, so it shows in the Pulsar consumer’s health detail while it lasts.
4. The key and the event type are escaped and capped before they are logged, since they come from the producer.

### 1.6 Readiness: consumers join the service’s checks

A consumer’s subscribe can now be refused as busy for a long time without anything being wrong (section 1.4), so it
can’t be decided at `start()` as v4 did. Instead each consumer is `ReadinessAware`, and services gather their modules’
consumers through a new member of `ServiceModule`:

```kotlin
interface ServiceModule : Startable, Stoppable {
    val name: Name

    /** The components of this module the service's readiness derives from, beside its driven adapters, such as a message consumer; none unless the module says so. */
    val readinessChecks: Set<ReadinessAware> get() = emptySet()
}
```

What changes for callers:

1. A consumer **fails** readiness only for what no retry fixes: a missing topic, scalable topics disabled on the
   broker, an authorisation failure, a Pulsar client that can’t give it what it needs, or the consumer having stopped.
2. It **stays ready** for everything it retries (a busy segment, a timeout, a decode being retried) and says so in
   `healthDetail`. Failing on a busy segment would stop the instance carrying a fix from ever rolling out.
3. **The start-up check runs after the modules start.** A consumer’s check first waits for each topic’s first subscribe
   attempt, so a missing topic stops the start-up, as v4’s `start()` did. Each of the two start-up waits has the whole
   `STARTUP_READINESS_TIMEOUT`, which should stay above the operation timeout.
4. **A failed start halts the process,** so no module it started runs on without the service.

### 1.7 What a service’s wiring looks like now

From element-service-example’s `Service.kt` (modulith-example’s has the same shape, but its account event processor
isn’t wired yet):

```kotlin
private val pulsarClient = ServiceProperties.pulsar.newClient(environment).withReadinessCheck()
private val consumerOptions = ServiceProperties.pulsar.eventConsumerOptions(environment)

override val modules = setOf(
    compliancePlansViewer(sqlClient.value, pulsarClient.value, consumerOptions, environment, halter),
    compliancePlanOutputsManager(sqlClient.value, pulsarClient.value, consumerOptions, environment, halter),
    httpEventBridge(pulsarClient.value, consumerOptions, environment, halter),
)
private val drivenAdapters = setOf(sqlClient, pulsarClient)
private val moduleReadinessChecks = modules.flatMap { it.readinessChecks }.toSet()

override suspend fun start() {
    ensureReady(drivenAdapters)
    modules.start()
    // Once started, each module's checks, such as a consumer's, which waits for its first subscribe: a missing topic stops the start-up, as v4's consumer start did.
    ensureReady(moduleReadinessChecks)
    mainHttpDrivingAdapter.start()
    healthHttpDrivingAdapter.start()
}
```

Each consuming module offers its consumer:

```kotlin
private val compliancePlanEvents = MessageSource.compliancePlanEvents(pulsarClient, instanceInfo, consumerOptions)
override val readinessChecks = setOf(compliancePlanEvents)
```

And the starter halts on a failed start (modulith-example’s; element’s reads the same):

```kotlin
val halter = ProcessHalter.fromEnvironment(environment) // the process's one halter, passed to everything that can halt
val service = WebService.modulithExample(environment, halter).stopOnJvmShutdown()
suspendCatchingEverything { service.start() }.onFailure { failure -> halter.halt(failure, circumstances = "starting the service") }
```

The service images also cap direct memory at 512 MiB (`-XX:MaxDirectMemorySize`); above it, Pulsar’s buffers fall back
to the heap. Each service’s settings for Pulsar are listed in its README: `PULSAR_BROKER_URL`,
`PULSAR_CONNECTION_TIMEOUT`, `PULSAR_OPERATION_TIMEOUT`, `PULSAR_CONSUMER_HAND_OVER_LIMIT` and
`PULSAR_MESSAGE_SIZE_LIMIT`.

---

## 2. R2DBC to JDBC with HikariCP on virtual threads

The R2DBC stack (Spring’s `DatabaseClient`, Reactor, Netty and r2dbc-postgresql) is replaced by pgjdbc and HikariCP,
called from coroutines on virtual threads. In the spike, the R2DBC stack hung in a streamed-read load test (one round
in six) and made callers wait twice the acquire timeout; the JDBC client did neither, and loaded 2,860 classes
instead of 5,099. Two swissknife modules replace `sql-reactive-utils` and `sql-postgres-utils`:
`sql-postgres-connection` (how to connect, shared with the migrator) and `sql-postgres-access` (the client).

Before and after (element-service-example, `CompliancePlansOperations`):

```kotlin
val plan = """
    SELECT * FROM Compliance_Plan_Views
    |WHERE CUSTOMER_ID = :CUSTOMER_ID AND COMPLIANCE_PLAN_ID = :COMPLIANCE_PLAN_ID
""".execute(
    "CUSTOMER_ID" to customerId.stringValue,
    "COMPLIANCE_PLAN_ID" to id.stringValue
).map { it ->
    val value = it.getValue<Json>("compliance_plan").asString()
    CompliancePlan.jsonSerde.deserialize(JSONObject.parse(value))
}.awaitSingleOrNull()
```

```kotlin
// A second row fails rather than reading as none.
val plan = sqlClient.query(
    "SELECT * FROM Compliance_Plan_Views WHERE CUSTOMER_ID = :CUSTOMER_ID AND COMPLIANCE_PLAN_ID = :COMPLIANCE_PLAN_ID",
    listOf("CUSTOMER_ID" to customerId.stringValue, "COMPLIANCE_PLAN_ID" to id.stringValue),
    RowLimit.of(1),
) { row -> CompliancePlan.jsonSerde.deserialize(JSONObject.parse(row.getValue<String>("compliance_plan"))) }.singleOrNull()
```

And the client’s creation in the service:

```kotlin
private val sqlClient = ServiceProperties.postgres.newClient(environment).withReadinessCheck()
```

```kotlin
private val sqlClient = SqlAccessConfiguration(root = ServiceProperties.postgresConfigurationRoot).newClient(environment, applicationName = name).withReadinessCheck()
```

What changes for callers:

1. **A standalone read states its cap,** `RowLimit.of(n)`, and runs in one round trip; more rows fail with
   `RowLimitExceeded`. A streamed read comes from a server-side cursor and exists only inside `inTransaction { … }`,
   via `stream(…)`.
2. **Transactions keep their definitions:** `inTransaction(TransactionDefinition.snapshotRead) { … }`, and a nested
   call joins the outer transaction, as it did through the Reactor context.
3. **JSON binds as `SqlJson`;** typed nulls stay typed; positional parameters bind as `"$1"`.
4. **Every statement runs under a configured statement timeout;** the pool’s settings (`pool.acquire.timeout`,
   `pool.minimum.idle`, `pool.idle.timeout`, `fetch.size` and others) are typed and declared under the client’s root.
   Every pgjdbc URL option is classified once: honoured, or refused by name at start-up.
5. **Server errors surface as pgjdbc’s `PSQLException`** instead of Spring’s `DataAccessException`; nothing in the
   workspace caught either.
6. **The image is lighter:** in the spike, 43 jars (15.9 MiB) left the element image and 2 came in (measured 29 December
   2026).
7. **Follow-up (landed with swissknife 1.0.106):** a call’s last steps still run when the client’s dispatcher refuses
   them, and a refused task fails its caller instead of hanging it.

Designs: [../jdbc-switch-design.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/jdbc-switch-design.md), and the spike that measured it,
[../jdbc-spike.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/jdbc-spike.md).

## 3. Liquibase to Flyway

Liquibase 5 moved to a source-available licence; Flyway does the same job with plain SQL files and its own lock on
Postgres. The migrator’s schema came out identical, our own lock service was deleted, 8 jars left, and the migrator ran
twice as fast (plan, change L).

Before and after (element-service-example’s migrator):

```kotlin
SqlDatabaseMigrator.applyLiquibaseMigrations(connectionOptions = connectionOptions)
```

```kotlin
val connection = PostgresConnectionConfiguration(root = ServiceProperties.postgresConfigurationRoot).resolve(environment, applicationName = MIGRATOR_NAME, defaultSslMode = PostgresSslMode.Prefer)
SqlDatabaseMigrator.applyFlywayMigrations(database = FlywayDatabase.postgres(connection))
```

What changes for callers:

1. **Migrations are versioned SQL files,** `V1__create_schema.sql`, under `classpath:database/migrations`. A misnamed
   file or a missing location fails the run, where Flyway would only warn.
2. **Concurrent migrators take turns** through Flyway’s Postgres lock, waiting up to 5 minutes; cancelling interrupts
   the wait. `PostgresAdvisoryLockService` is gone.
3. **Placeholders are off,** and Flyway’s settings from the database come first, so the migrator’s own always win.
4. **Follow-up L2 (element):** the service image carries no migrator module or migration, and a build check keeps it
   that way; a container test runs the migrator image (migrates, a second run changes nothing, a bad timeout is
   refused). The migrator’s log no longer prints the JDBC URL, which can carry a password (change N, swissknife 1.0.101).

Design: [alternatives.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/alternatives.md) (section “Migrations”); the owner’s licence decision is recorded in
/Users/msollecito/coding/workspace/policy/license-policy.yml.

## 4. Guava out

Guava was used for two things in our code: parsing IP literals and loading classpath resources, plus the gateway’s
token cache in pillar. The JDK and Caffeine cover them.

Before and after (swissknife `IpAddress`):

```kotlin
fun create(rawIpAddress: String): IpAddress = when (val ipAddress = InetAddresses.forString(rawIpAddress)) {
```

```kotlin
fun create(rawIpAddress: String): IpAddress = when (val ipAddress = rawIpAddress.toInetAddress()) {
// toInetAddress refuses every IPv4 form but four dotted decimals, as Guava did, then calls InetAddress.ofLiteral(this)
```

What changes for callers:

1. **IPv6 clients are accepted:** a bracketed IPv6 literal, which is how Jetty reports an IPv6 client, used to make
   `Request.ipAddress` throw, so the gateway answered 400.
2. **Ambiguous IPv4 forms stay refused** (`127.1`, `2130706433`, `0177.0.0.1`), which `InetAddress.ofLiteral` alone
   would accept.
3. **The gateway’s token cache expires entries on the clock the gateway is given,** not on `System.nanoTime`.
4. **Guava left our own code and builds,** and the OpenAPI validator’s classpath too once the Swagger 2 converter went
   (section 9); `bcpkix` and `bcutil` left swissknife, which uses only `bcprov`. **But Pulsar v5’s unshaded client
   brings them back into the service images as its own dependencies:** `pulsar-client-original` and `pulsar-common`
   5.0.2 declare Guava, and `pulsar-client-original` and `pulsar-client-messagecrypto-bc` declare `bcpkix-jdk18on`
   (which brings `bcutil`). The element and modulith images built at the J landing hold `guava-33.7.2-jre`,
   `bcpkix-jdk18on` and `bcutil-jdk18on` 1.86 (read from their Jib layers). swissknife’s catalog still declares `guava`, with no build
   using it.

Design: [alternatives.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/alternatives.md) (section “Guava 33.8.0 and Caffeine”).

## 5. semver4j out

The minimum dependency versions (the floors that keep vulnerable versions out) were computed with semver4j, last
released in 2019. Each floor is now a Gradle component metadata rule, so Gradle’s own conflict resolution picks the
floor or anything higher, for direct and transitive dependencies alike.

```kotlin
override fun execute(context: ComponentMetadataContext) {
    val component = context.details.id
    if (component.group != minimum.group || (!minimum.coversWholeGroup && component.name != minimum.name)) return
    context.details.allVariants {
        withDependencyConstraints {
            add("${component.group}:${component.name}") {
                version { require(minimum.minimumVersion) }
                because(explanation)
            }
        }
    }
}
```

What changes for callers: nothing in their builds; a check after resolution fails when a module still resolves below its
floor, and dependency reports name the reason beside the chosen version. Design: [alternatives.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/alternatives.md)
(section “semver4j 3.1.0”).

## 6. git-version out

Seven repos applied the git-version plugin without reading it, and dropped it. The services read only the commit hash
for image tags, now from one lazy `providers.exec`.

Before and after (modulith-example’s root build):

```kotlin
@Suppress("UNCHECKED_CAST")
val versionDetails = extra["versionDetails"] as Closure<VersionDetails>
extra["gitVersion"] = versionDetails()
```

```kotlin
val gitCommit = providers.exec {
    commandLine("git", "rev-parse", "HEAD")
    isIgnoreExitValue = true
}
extra["gitCommitHash"] = gitCommit.result.zip(gitCommit.standardOutput.asText) { result, output -> output.trim().takeIf { result.exitValue == 0 } }
```

What changes for callers: image tags are the same full hash; git runs only when an image task reads it, never while
configuring. Design: [alternatives.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/alternatives.md) (section “Build plugins”).

## 7. The SBOM script to the CycloneDX plugin

The workspace’s hand-written init script, about 400 lines, is replaced by the CycloneDX Gradle plugin (3.6.1), applied twice by
/Users/msollecito/coding/workspace/scripts/cyclonedx-init.gradle: `cyclonedxBom` for what ships (runtime and compile
classpaths, at `build/reports/sbom`) and `licenseAuditBom` for everything the licence audit checks (adding the test,
container test and security scan classpaths).

```groovy
tasks.named("cyclonedxDirectBom", org.cyclonedx.gradle.CyclonedxDirectTask) {
    includeConfigs.set(shippedConfigurations)
    failOnUnresolvedDependencies.set(true)
}
```

What changes for callers: the SBOM keeps its location and meaning, with identical jar coordinates (1,548 in the
comparison); it works with the configuration cache and fails when a dependency doesn’t resolve, as the script did.
Design: [alternatives.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/alternatives.md) (section “Build plugins”).

---

## 8. Strict JSON at trust boundaries

org.json, even in strict mode, accepts trailing garbage, unquoted keys and trailing commas, and the schema check ran
after it. A Jackson streaming pass now refuses anything RFC 8259 doesn’t allow, plus lone surrogates, before org.json
builds the value. The factories live in a small module, `json-parsing`, written as Kotlin 2.5 companion extensions:

```kotlin
companion fun JSONObject.parse(text: String): JSONObject = JSONObject(text.standardJsonValue(wholeText = true), strictly)
```

What changes for callers:

1. Request bodies, the invocation-context header, Pulsar JSON messages and pillar’s and element’s JSON readers parse
   strictly; a client sending malformed JSON gets a 400.
2. A refusal names the kind of problem and its position, never the text, so it is safe to log and return.
3. Code asking whether text is JSON gets a sealed `JsonParsing` result instead of catching an exception.
4. Numbers that would narrow silently (element’s `IndexJsonSerde`, pillar’s month and toggle serdes) are refused by name.

Design: [change-a-designs.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/change-a-designs.md), section 1.

## 9. One request-body limit, and OpenAPI 3.1 validation

1. **Body limit.** http4k capped only gzipped bodies. Every server built from endpoints now answers 413 to a body over
   `request.body.max.size` (`1MiB` unless configured) before any filter reads it, 400 for a body that can’t be read
   whole, and 408 when it stopped arriving. Pillar’s gzip filter decompresses within the same limit, accepting exactly
   one gzip member. Design: [change-a-designs.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/change-a-designs.md), section 2.
2. **Response validation.** The Atlassian validator 3.0.0 checks OpenAPI 3.1 bodies itself, so our json-sKema
   substitute, which dropped `const` from inline schemas, and the JVM-wide `BIND_TYPE_AND_TYPES` property are gone.
   Unset `additionalProperties` stays open, as JSON Schema says. In swissknife 1.0.104 the Swagger 2 converter left the
   classpath, taking swagger-core 1.6 and Guava with it: a Swagger 2 specification is now refused. All 14 workspace
   specifications were already 3.1.

## 10. The time zone comes from the caller

kotlinx-datetime 0.9 deprecated reading the system zone. The zone-defaulting helpers (`Clock.localDate`,
`Clock.localDateTime`, `Clock.localTime`, `Clock.monthAndYear`, `TimeGenerator.monthAndYear`) are deleted in favour of
the library’s own calls, which take the zone, such as `clock.todayIn(TimeZone.UTC).yearMonth`. The Java clock adapter
runs in UTC. No production code called the deleted helpers; tests now pick their zone, so they no longer depend on the
machine. Design: [change-a-designs.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/change-a-designs.md), section 3.

## 11. JDK 25 images, and smaller adoptions

1. **Service images run on JDK 25,** the LTS we compile and test on (they had followed the newest Temurin, 27), with
   `--enable-native-access=ALL-UNNAMED` from the Jib convention, so Netty’s restricted-method warnings are gone. The
   Gradle daemon’s JVM is pinned to Temurin 25, and `kotlin-reflect` resolves to the Kotlin version.

   ```kotlin
   val mainArgs: List<String> = listOf(
       // Netty loads its native transport through restricted methods, which a future JDK blocks unless they're enabled.
       "--enable-native-access=ALL-UNNAMED",
   )
   ```

2. **`kotlinx-coroutines-debug` and the empty `kotlinx-coroutines-jdk8` stopped shipping:** nothing called them, and the
   debug jar brought ByteBuddy, its agent and JNA 5.9.0 into every image.
3. **`newJKSJwtProcessor` deleted:** unused, and the only JWT factory with no algorithm constraints and no expiry
   requirement.
4. **Kotlin 2.5’s unused-return-value checker:** the four flagged sites use or explicitly discard their results.
5. **Avro’s `addTypes(Iterable)`** replaces the deprecated `addTypes(Map)`, and its stale suppression goes.
6. **The validator’s renamed coordinate,** `openapi-request-validator-core`, instead of the relocation stub.
7. **The NATS test image is pinned** to server 2.15.4.
8. **Opt-ins and Gradle properties:** the obsolete `ExperimentalUuidApi` opt-in is gone; `ExperimentalCoroutinesApi`
   is opted into by the conventions; `org.gradle.tooling.parallel` is set explicitly.
9. **Jackson 3.1.10** for three CVEs (swissknife 1.0.101), and the plain log format escapes line breaks in what it
   prints (1.0.103), so a request can’t forge log lines.

Sources: [language-build-test.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/language-build-test.md), [http-security-observability-other.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/http-security-observability-other.md),
[messaging-data-identity.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/messaging-data-identity.md).

---

## 12. Typed refusals as `application/problem+json` (K-b)

Refusals were English sentences in plain text, with ULIDs. Every 4xx and 5xx body is now an RFC 9457 problem: a `type`
a client can switch on (`refused`, `missing`, `unavailable`, `failed`), a stable `reason` name in its declarer’s
namespace (`http.` for swissknife, `acme.` for pillar), an `effect` saying whether anything changed, and the reason’s
facts in kebab-case.

```json
{ "type": "/problems/refused", "reason": "http.request-body-too-large", "status": 413, "effect": "not-applied", "maximum-size-in-bytes": 1048576 }
```

Before and after (pillar’s gateway filter):

```kotlin
return Response.plainTextRefusal(Status.BAD_REQUEST, "Invalid invocation context")
```

```kotlin
return Response.acmeFailure(HttpFailure.Refused.invalidInvocationContext)
```

What changes for callers:

1. Clients read a failure as a typed `HttpFailure`; a body they don’t recognise reads as an `Unrecognised` case keeping
   what it was sent, never as an error.
2. A content type no lens accepts gets 415 with a body, where http4k’s `CatchLensFailure` sent an empty one.
3. `ApiError`, `ErrorCode` and `Error.withMessage` are gone; every API spec declares the catalogue’s schema for each
   reason, with examples the build checks.

Design: [../backlog-k-design.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/backlog-k-design.md) (section “K-b”, and “As built” for what landed).

## 13. A fatal failure on a request halts the process (K6)

Jetty catches every `Throwable` a handler throws and keeps serving, so a `NoClassDefFoundError` or a stack overflow
left a process answering some requests and failing others while reporting ready. An outermost Jetty handler now hands
any fatal failure to the process’s one `ProcessHalter`, naming the request’s method and path, and Jetty still answers
with the fixed `http.server-failed` body.

```kotlin
fun WebService.Companion.modulithExample(environment: Environment, halter: ProcessHalter, generators: Generators = Generators.from(environment)): WebService
```

What changes for callers:

1. `HttpApi`, `mainHttpApi`, `healthHttpApi`, `HealthHttpDrivingAdapter.create` and the service factories take a
   required halter. The starter builds one per process; in-process tests pass `RecordingProcessHalter`, so no test can
   exit the JVM.
2. The first halt wins, process-wide; later ones are logged and counted.
3. A fatal failure inside one of the JDK’s transport wrappers (a reflective call, a future) counts as fatal everywhere.

Design: [../k6-fatal-errors-in-requests-design.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/k6-fatal-errors-in-requests-design.md).

## 14. Caps on recursive readers (K5, K6’s precondition, K11)

K6 halts on a `StackOverflowError`, so every reader that recurses over request input had to be bounded first.

1. **K5 (swissknife 1.0.107):** Jetty’s own error page, which showed the failure’s class and message and Jetty’s
   version, is replaced by the fixed problem body; numbers written as text are bounded before parsing, whose cost grows
   with the square of their length.
2. **K6’s precondition (1.0.108):** JSON Schema validation refuses JSON nested deeper than 32 before validating
   (`JsonSchema.MAX_VALIDATED_NESTING_DEPTH`, measured without recursion). It is one cap: swissknife `9032c427` set it
   at 64, and `348d4580` lowered the same constant to 32, since at 64 validation used about 60% of a 512 KiB stack and
   the deepest a workspace schema allows is 12. Separately, strict JSON parsing refuses nesting deeper than 512
   (`JsonParsing.MAX_NESTING_DEPTH`) for every body it reads, validated or not. JWT claims nested deeper than 512 are
   refused, measured without recursion.
3. **K11 (1.0.109, pillar 1.0.73):** schemas are checked free of `$ref` cycles and within validation’s depth (32 value
   levels, 64 steps, 10,000 paths, 16 paths to the same values); a schema pattern may use one variable-width quantifier,
   so matching stays linear; User-Agent analysis is capped at 256 characters and 48 punctuation characters, and at most
   one analysis per two processors runs at once, the rest getting an unknown client. The analysis gate was removed
   on the owner’s decision of 30 December 2026; the caps stay.

Designs: [../k6-fatal-errors-in-requests-design.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/k6-fatal-errors-in-requests-design.md) (precondition and
appendix A); K5’s items are in the plan’s K5 row.

## 15. YAML configuration in its own module (K9)

`configuration-http4k`, which every starter uses, brought Jackson 2, SnakeYAML and kotlin-reflect (about 7.5 MB) though
no starter reads YAML. YAML reading moved to `configuration-yaml`, and `StandardEnvironment` takes its extra sources as
environments, the earlier winning:

```kotlin
operator fun invoke(sources: List<Environment> = emptyList(), defaultConfiguration: Environment = Environment.EMPTY): Environment
// in configuration-yaml:
fun StandardEnvironment.fromYamlFile(path: Path): Environment
```

What changes for callers:

1. The four starters change nothing. Our configuration code no longer brings the YAML jars, and the migrator images
   lose all 7.5 MB. The service images don’t: Pulsar v5’s unshaded client brings Jackson 2 (`pulsar-common` declares
   `jackson-databind`) and SnakeYAML (through `jackson-dataformat-yaml`) back as its own dependencies; the element and
   modulith images built at the J landing hold `jackson-databind` 2.23 and `snakeyaml` 2.7 (read from their Jib layers).
   K9’s problem types are data classes again since swissknife 1.0.111 (`2b5216fc`).
2. A caller that reads YAML adds `configuration-yaml` and turns each file into a source.
3. A YAML source that can’t be read is refused as a `ConfigurationRefused` naming the source, line and column; an empty
   document holds no settings; two keys naming one setting are refused (`SetTwiceInSource`).
4. A build check keeps Jackson, YAML and kotlin-reflect off `configuration-http4k`’s runtime classpath.

Design: [../k9-yaml-configuration-design.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/k9-yaml-configuration-design.md).

## 16. The failure policy everywhere (J1 to J10)

A hand-written catch-all is where fatal failures and cancellation get lost: pillar’s processor retried an
`OutOfMemoryError` for ever, and `runCatching` swallowed interruptions. A new module, `kotlin-failure-policy`, holds the
forms every broad catch now goes through: `catchingFailures` (blocking), `suspendCatchingFailures` (coroutines),
`suspendCatchingEverything` (the top of a long-running coroutine, which must halt), `rethrowingAfter`, `exceptionsOnly`,
and `description()` and `stackTraceText()`, which never throw.

Before and after (swissknife `ReadinessProbes`):

```kotlin
private suspend fun checkCatchingFailures(): ReadinessCheckResult = try {
    coroutineScope { component.readinessCheck(this) }.also { lastThrown = null }
} catch (error: Exception) {
    currentCoroutineContext().ensureActive()
    log(error)
    ReadinessCheckResult.Failed("readiness check of '$name' threw ${error::class.simpleName}")
}
```

```kotlin
private suspend fun checkCatchingFailures(): ReadinessCheckResult = suspendCatchingFailures { coroutineScope { component.readinessCheck(this) } }.onSuccess { lastThrown = null }.getOrElse { error -> threw(error) }
```

What changes for callers:

1. A fatal failure always propagates, and the caller’s cancellation always wins; a check that throws a
   `NotImplementedError` now fails that one check instead of the whole readiness report.
2. The `…OrFailure` functions keep their outcomes without a catch-all; the log formats read failures through the
   helpers.
3. Tests capture failures through the policy (J8); a claim that something escapes every catch uses `assertFailure`.
4. **J5 (pillar 1.0.75):** the event processor’s last resort goes through `suspendCatchingEverything`, so a fatal
   failure halts it even while it’s being stopped, and the halt reads the failure through `description()` (pillar
   `4ad71fa`, `70f6e6f`).
5. **J9 (gradle-plugins 1.0.72):** `verifyFailurePolicy` refuses code that bypasses the failure policy in every Kotlin
   source set, and a dropped result is a compile error (gradle-plugins `52b5847`, `f5ecf90`).
6. **J10 (swissknife 1.0.112):** `suspendRethrowingAfter`, the coroutine form of `rethrowingAfter`, and the sites the
   Pulsar and JDBC work added: a transaction rolls back through it, so a fatal rollback failure is thrown instead of
   hidden (`5ebeca50`); the producer’s failure translation, the Postgres readiness check and a cursor’s close go
   through the policy (`c2e13d07`, `b0777ac1`, `62436375`); `Message.keyOrFailure()` builds its result without a catch
   (`bddc3ae3`).

Design: [../failure-policy-sweep-design.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/failure-policy-sweep-design.md).

## 17. Build logic (G1, H, K4)

1. **G1:** semver4j, git-version and the SBOM script replaced (sections 5 to 7); JDK 25 images with native access, the
   daemon JVM pinned, kotlin-reflect aligned (section 11). Every SBOM matched the old snapshot (1,447 audit and 1,218
   shipped coordinates), and a fix in gradle-plugins 1.0.64 restored publishing after G1’s publication gate refused
   every publish.
2. **H:** the update scripts adopt an image, library or Gradle release only once it has been published for seven days;
   base images pin the newest digest at least seven days old, with an expiring override for urgent fixes.
3. **K4:** the Postgres, Pulsar, Keycloak and NATS test images are pinned by digest; daemon JDKs come from Homebrew
   instead of an unchecked download; the update summary lists held-back releases.
4. **For Pulsar v5:** gradle-plugins 1.0.67 to 1.0.69 give `netty-tcnative` a floor of its own (2.0.87.Final, with its
   CVE review), since the `io.netty` floor no longer covers it; the `io.netty` floor itself rose to 4.2.20.Final
   (GHSA-6xv6-9mgg-mfvc, 1.0.67).
5. **Netty alignment (gradle-plugins 1.0.71):** the Kotlin library convention aligns every `io.netty` 4.x module on
   one version, the highest the graph asks for, since Pulsar v5’s `async-http-client` kept `netty-codec-http2` at
   4.2.21.Final beside 4.2.22.Final (`4a9c58b`).
6. **K3 and K2 (landed 29 December 2026, though the plan listed them as parked until 30 December 2026, 17:08 GMT):**
   `check` fails when a module a platform in the graph manages resolves to another version (gradle-plugins 1.0.66);
   `JwtProcessor.readAndVerify` takes the time to judge a token against, so the gateway verifies on its injected clock
   (swissknife 1.0.105, pillar 1.0.70); a response body without `Content-Type` is a contract failure (swissknife
   1.0.105). Commits: the plan’s K2 and K3 rows.

Sources: [alternatives.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/alternatives.md), [language-build-test.md](https://github.com/sollecitom/workspace/blob/5387af2/analysis/library-feature-adoption/language-build-test.md), and the plan’s rows G, H
and K4.

---

## Parked, dropped, scrapped, and still to come

1. **Parked by the owner (30 December 2026):** K-a (memory held by requests in flight), K7, K8, K10, K12 and F2
   (Pulsar follow-ups). What I’d do with each is in [../backlog-parked.md](../backlog-parked.md). K2 and K3 were
   listed here too, but had already landed (section 17, item 6).
2. **Dropped:** K13 and K14 (warming the User-Agent analyser, a pool for analyses); the K5 data-class sweep.
3. **Scrapped:** API records. Its first step shipped in gradle-plugins 1.0.68 and was removed in 1.0.70 (`a23e6a7`),
   with the Kotlin release hold.
4. **Still to come:** nothing from the goal. J5, J9 and J10 landed (section 16), the Netty modules are aligned
   (section 17, item 5), and K9’s problem types are data classes again (section 15).

## Differences between the plan and the code

1. **Pulsar has landed;** the plan says steps 10 to 12 are in review. Swissknife 1.0.110 and pillar 1.0.74 are
   published with steps 5 to 12, and modulith-example, element-service-example and examples are on them.
2. **The partition-assignment-aware consumer was kept.** Row F still says it waits on the owner for its deletion; row P
   records the owner keeping it, and the code has it.
3. **Change J is not “not started”:** J1, J1b, J1c, J2, J3, J4, J6, J7 and J8 are on main (the plan’s own landing note
   says so). J5, J9 and J10 followed at 10:21 GMT the same day (section 16).
4. **JDBC steps 3 to 6 have landed;** row M says they are queued. The R2DBC modules are deleted, and the architecture
   check counts HikariCP as SQL (gradle-plugins 1.0.65).
5. **B, H and N have shipped;** rows B and H say running or in review, row N “ships with the next release” (it shipped in
   1.0.101).
6. **Row P’s items are on main,** not queued: the size limit, chunking off and the Swagger 2 drop.
7. **The Swagger 2 converter is gone** (swissknife 1.0.104), and so is the rest of row K3, which the plan marked parked
   until 30 December 2026, 17:08 GMT; the row now records it as landed.
8. **Pillar’s factories default to swissknife’s customisations.** The Pulsar design kept their `{ this }` default,
   which left Pulsar’s own; pillar changed it in its Pulsar step 9 follow-ups.
9. **The shared consumers’ KDoc says each topic prefetches 10 messages,** but the code passes the options’
   `receiveQueueSize`, 1,000 by default (swissknife `PulsarConsumers.kt`, `newSharedAvroMessageConsumer`).
10. **gradle-plugins 1.0.70 (landing with Pulsar):** Jib put every runtime file into an image but left non-jar files
    off its classpath, so Pulsar v5’s BookKeeper `circe-checksum` (published only as a `.nar`) was missing at run time
    and every publish in a container failed. The image convention now adds each non-jar runtime file to the image’s
    classpath, and an image whose runtime classpath can’t be fully placed fails to build. The same release removes
    API records (scrapped by the owner).
