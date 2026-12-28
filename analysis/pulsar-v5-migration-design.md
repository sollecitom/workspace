# Moving our Pulsar usage onto the v5 client and native scalable topics

> Last updated 28 December 2026, 22:48 GMT. A design for approval; no repository has been changed. The repositories are personal templates: nothing is deployed and no data exists, so there is no migration, no old data and no deprecation cycle. Published APIs change, and every user in the workspace is updated in the same batch. “Probed” means run against `apachepulsar/pulsar:5.0.2` with the 5.0.2 v5 client. “Source” means read in Pulsar 5.0.2’s sources jars.

## The proposal on one page

**What we’d do.**

1. Swissknife’s Pulsar modules are rebuilt on `pulsar-client-v5`, and every topic is a native scalable topic (`topic://…`). The v4 client API leaves production code entirely: the dependency split makes the compiler enforce that.
2. Ordered processing uses the **Stream consumer**. Avro values are decoded with **the writer’s own schema** (`Schema.autoConsume()`) and resolved to our reader schema by our own code. That split separates corrupt data, which is skipped, from bugs in our code, which retry until fixed.
3. Pillar, both services and the examples repository follow in one workspace batch.

**What the probes showed** (section 1):

1. Ordered consumption, schema evolution and skipping exactly the undecodable messages all work on 5.0.2:
   1. truncated bytes, a bad varint, a union index out of range and a missing writer schema are each recognised;
   2. a transient schema-fetch failure, from a paused or a killed broker, is told apart from all of them, and the message decodes once the broker is back.
2. Two v5 behaviours change what we promise:
   1. **Order is per key, not per subscription**, because a segment is shared by key once consumers outnumber segments.
   2. **Acknowledgement is cumulative, in receive order, and unconfirmed.**
3. Pulsar’s own reader-schema route, `Schema.generic`, silently misreads a message whose writer schema is gone, so we don’t use it.

**How behaviour changes for callers** (for the release notes):

1. A message that can’t be deserialised is skipped (acknowledged and logged), where today it halts the processor and the service crash-loops.
2. Every other failure retries in place, including a handled event type in an unsupported version, which halts today.
3. Order is promised per key.
4. `acknowledge()` is cumulative.
5. Consumers start from the earliest message by default.
6. A crashed consumer holds its segments for up to 60 seconds.
7. Message IDs no longer sort.
8. A value whose encoding exceeds 4 MB is refused, and chunking is off.

**What it costs.** Ten changes:

1. Five single swissknife changes.
2. One workspace batch: swissknife’s client swap, pillar and both services, built and verified together and published together.
3. One change for the examples and docs.

Breaking changes land in swissknife’s Pulsar modules and in `messaging-domain` (`Topic`, `Message.Id`, the producer failure, deletions). Every user is updated.

**Decisions I’d ask of the owner** (section 4):

1. Accept per-key order and allow keyless messages, documenting them as unordered. I recommend this over refusing them.
2. Post the drafted upstream issue (section 9). I recommend yes.

---

## 1. Probe results

The probes were throwaway Gradle projects using Testcontainers and our test utilities’ image, run with `--no-daemon`, and the scratch areas are deleted. The snippets in section 10 keep what matters.

| # | Question | Result |
|---|---|---|
| 1 | Does schema evolution work on `topic://`? | **Yes, probed.** v1 read as v2 has the default filled in. Producing v2 through our own v5 `Schema` passes `BACKWARD_TRANSITIVE` with auto-update off and validation enforced. |
| 2 | Does `autoConsume()` return the writer’s record? | **Yes, probed.** `nativeObject()` is an `org.apache.avro.generic.GenericData$Record` in the writer’s schema. Our `GenericDatumReader(writer, reader)` over `message.data()` resolves it correctly. |
| 3 | What happens when the writer schema is missing? | **Probed.** After `deleteSchema`, `Schema.generic({b,a})` silently misread `{a=1,b=2}` as `{b=1,a=2}`, with a warning only, cached for 30 minutes (source). `autoConsume()` returned type **`BYTES`** for the same message. Source: the broker answers `TopicNotFound` only when the registry has no such version (`ServerCnx.java:4126-4128`), the client maps only that to “empty” (`ClientCnx.java:1589-1590`), and `AutoConsumeSchema.fetchSchemaIfNeeded` treats empty as schemaless. A storage or other broker error comes back as `UnknownError`, an exception (`ServerCnx.java:4135-4136`). |
| 4 | Undecodable bytes on `autoConsume()` | **Probed.** Each throws Pulsar’s `SchemaSerializationException`, wrapping an Avro or I/O cause. Truncated bytes: ← `java.io.EOFException`. A bad varint: ← `org.apache.avro.InvalidNumberEncodingException`. A union index out of range: ← `org.apache.avro.AvroTypeException`. |
| 5 | A transient schema-fetch failure on `autoConsume()` | **Probed** by pausing the broker during the first fetch. After about 10 seconds: `SchemaSerializationException` ← `PulsarClientException$TimeoutException`. Once resumed, the same message decoded. Pulsar’s client exception is itself an `IOException`, which is why the skip rule checks the whole chain. |
| 6 | Corrupt bytes that are valid Avro | **Probed.** Five `0x7f` bytes decoded as `{a=-64, b=-64}` with no error. Avro has no checksum, so that limit stays. |
| 7 | More Stream consumers than segments | **Probed.** With three consumers on one segment, all were active, each key went to one consumer, and per-key order held. Source: `SubscriptionCoordinator.computeAssignment` fans a segment out by entry bucket (Key_Shared STICKY) once consumers outnumber segments. |
| 8 | A missing `topic://` | **Probed.** With automatic creation off, producers and Stream consumers get `NotFoundException: Scalable topic not found`. With it on, both silently create the topic. |
| 9 | `scalableTopicsEnabled` | Defaults to `true`, in standalone mode too. When it’s `false`, every v5 call gets a plain `PulsarClientException`, “Broker does not support scalable topics” (probed). There is no type for it (source). |
| 10 | The client readiness signal | **Probed.** A producer on a missing tenant gets `NotFoundException` within 5 ms; a broker that’s down gives a connection error. |
| 11 | Message IDs | **Probed.** A Stream consumer’s ID serialises to 84 bytes on 3 segments. Its first two sections are the segment and Pulsar’s `MessageIdData` protobuf (source: `MessageIdV5.toByteArray`). |
| 12 | Regular `persistent://` topics | A Stream consumer can’t subscribe to one on 5.0.2 (probed). Irrelevant here: the design uses native topics only. |
| 13 | Classpath | `pulsar-client-v5`’s pom puts the v5 API on the compile classpath and the v4 implementation on the runtime classpath only. The shaded artifact relocates Avro, so it can’t be used (source). |
| 14 | A connection dropped during the first schema fetch on `autoConsume()` | **Probed** by killing the broker (connection refused). After 9 ms: `SchemaSerializationException` ← `PulsarClientException` ← `CompletionException` ← netty `AnnotatedConnectException` ← `java.net.ConnectException`. A client exception is in the chain, so it retries. Source shows another path with no client exception: a `ClosedChannelException` or an `SSLException` raised mid-handshake (`ClientCnx.completeConnect` and `completeAuthChallenge`) passes unchanged through `ConnectionPool` and `BinaryProtoLookupService.getSchema`. That’s why the skip rule allows only the decoder’s own exceptions, by exact class (section 3.3). |
| 15 | What makes a Stream consumer’s subscribe fail with `ConsumerBusy` or `ConsumerAssignException`? | **Source plus probe.** Source: each segment a Stream consumer holds is an Exclusive subscription on the segment topic, or a Key_Shared STICKY range on a shared segment. A previous owner refuses a newcomer with `ConsumerBusy` while it holds the segment, and with `ConsumerAssignException` while its ranges overlap. `ScalableStreamConsumer.subscribeInitialWithRetry` and `reconcile` retry both until the operation timeout. A connected owner releases a segment only once its application has acknowledged everything it was handed (`ScalableStreamConsumer.drainAndClose`: “Deliberately unbounded … a stalled application stalls the release”), so a busy refusal lasts as long as the owner holds a message, however long that is. Also source: the coordinator treats a known name as a reconnect and moves the session to the newcomer (`SubscriptionCoordinator.registerConsumer`, `ConsumerSession.attach`). Probe: a second live consumer with the **same name** failed after 6,414 ms with `ConsumerBusyException`, “Exclusive consumer is already connected”, and the first went on receiving every message. The probe shows only that the second stays busy; the session move is read in source. |
| 16 | What Avro 1.12.2 throws for malformed data, fast reader on and off | **Probed** against the Avro 1.12.2 jar with Pulsar’s input stream. Both modes throw the same classes: `EOFException` (truncated input, a length or count past the end), `InvalidNumberEncodingException` (overlong varints), `AvroTypeException` (union and enum index out of range, rethrown by `GenericDatumReader:301` on the classic path), plain `AvroRuntimeException` (negative lengths, invalid block counts), `SystemLimitException` (10⁸ `null` items on a 512 MB heap, over its cap of 16,777,216), a raw `UnsupportedOperationException` from `SystemLimitException` (lengths and counts of 2³¹ or more), and a raw `StackOverflowError` (a recursive schema 2,000,000 levels deep). Invalid UTF-8 decodes with replacement characters. **No input produced an `IndexOutOfBoundsException` in either mode.** |

## 2. Where we use Pulsar today, and what each use becomes

Nothing in the workspace uses Pulsar transactions, readers, seeks, negative acknowledgements, TableView or a dead letter topic. `lattice`, `tools` and `facts` don’t use Pulsar at all. Below, `S` stands for /Users/msollecito/coding/workspace/swissknife/modules, `P` for /Users/msollecito/coding/workspace/pillar/modules, `M` for /Users/msollecito/coding/workspace/modulith-example/content and `E` for /Users/msollecito/coding/workspace/element-service-example/content.

| Use | Where | Becomes |
|---|---|---|
| Client from settings: `loadConf` and typed timeouts | S/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/PulsarClientConfigurationExtensions.kt:15-23 | The v5 builder (section 3.8). |
| Settings names and keys | S/pulsar/domain/src/main/kotlin/sollecitom/libs/swissknife/pulsar/domain/PulsarClientSettings.kt:17-26, S/pulsar/domain/src/main/kotlin/sollecitom/libs/swissknife/pulsar/domain/PulsarClientConfiguration.kt:37 and :40 | `lookup.timeout` and `configuration.*` are removed (section 3.8). |
| Readiness through `getPartitionsForTopic` | S/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/readiness/PulsarReadinessCheck.kt:37 and :46 | A client check plus a check per consumer (section 3.9). |
| Pairing with readiness, shutdown | S/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/PulsarClientAndCheck.kt:10 and :18 | Same shape on the v5 client. |
| v4 helpers | S/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/PulsarClientExtensions.kt:12-30 | Deleted. |
| Admin helpers and schema registration | S/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/PulsarAdminClientExtensions.kt:15-125, S/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/PulsarMessagingAdminClientExtensions.kt:9-25, S/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/PulsarIncompatibleSchemaChangeException.kt:6, S/pulsar/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/utils/PublisherErrorCodes.kt:3-4 | Moved to the test-only `pulsar-test-utils`, on `pulsar-client-admin-original` (section 3.7). `createTopic(partitions)` becomes `createScalableTopic(initialSegments)`. |
| Producer adapter and defaults | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarMessageProducer.kt:17-39, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/configuration/DefaultPulsarProducerCustomization.kt:7-14, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarProducerExtensions.kt:10-16 | A v5 producer with its settings built in (batching and chunking off, ZLIB, Murmur3) and no options. It throws `MessagePublishingFailed` (section 3.10). |
| Consumer adapter, Failover defaults, `startPaused`, ack receipts | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarMessageConsumer.kt:15-40, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/configuration/DefaultPulsarConsumerCustomization.kt:8-16, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarClientExtensions.kt:7-11 | A Stream consumer per topic (section 3.2). |
| Received message | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/PulsarReceivedMessage.kt:13-34 | The topic is the one subscribed to; acknowledgement is cumulative (section 3.1). |
| Partition-assignment-aware consumer | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPartitionChangeAwareMessageConsumer.kt:15-56 | Deleted, with its domain types (section 3.11). |
| ID codec, `PulsarMessageId`, context properties | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/MessageIdStringSerde.kt:13-21, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/PulsarMessageId.kt:7-23, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/MessageContextPropertiesSerde.kt:7-24 | Our own versioned codec (section 3.5). |
| Avro schema decoding by writer version | S/pulsar/avro/serialization/src/main/kotlin/sollecitom/libs/swissknife/pulsar/avro/serialization/PulsarSchemas.kt:19-73 | A producer `Schema`, plus `autoConsume()` with our own resolution (section 3.4). |
| JSON schema as `STRING` | S/pulsar/json/serialization/src/main/kotlin/sollecitom/libs/swissknife/pulsar/json/serialization/PulsarSchemas.kt:9-24 | A producer `Schema`; consumers read `Schema.string()` and parse it themselves. |
| Avro and JSON factories | S/pulsar/avro/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/avro/utils/AvroPulsarClientUtils.kt:19-25, S/pulsar/json/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/json/utils/JsonPulsarClientUtils.kt:19-25 | The v5 client, with `PulsarStreamConsumerOptions` in place of builder customisers. |
| Test utilities | S/pulsar/test/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/test/utils/PulsarContainerExtensions.kt:16-46, S/pulsar/messaging/test/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaing/test/utils/ (four files) | `client()` returns the v5 client. `admin()` and the admin helpers are exposed as `api`. The `messaing` package typo is fixed. |
| `Topic`, `TenantAgnosticTopic`, their test factories | S/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/topic/Topic.kt:6-104, S/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/topic/TenantAgnosticTopic.kt:7-64, S/messaging/test/utils/src/main/kotlin/sollecitom/libs/swissknife/messaging/test/utils/topic/TopicTestFactory.kt:10-13, S/messaging/test/utils/src/main/kotlin/sollecitom/libs/swissknife/messaging/test/utils/message/MessagingTestSpecification.kt:55 | A topic kind replaces `persistent: Boolean` (section 3.6). |
| `Message.Id` (topic, partition, `Comparable`); `ReceivedMessage` (`Comparable`, `producerName`) | S/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/message/Message.kt:17-24, S/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/message/ReceivedMessage.kt:23-32 | Section 3.11. |
| pillar’s factories | P/messaging/pulsar/avro/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/AvroPulsarClientUtils.kt:14 and :16, P/messaging/pulsar/json/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/json/JsonPulsarClientUtils.kt:14 and :16 | The v5 client and options. Their `customize = { this }` default, which gave Pulsar’s Latest and Exclusive, goes. |
| pillar’s processor | P/messaging/implementation/src/main/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessor.kt:42-63 and :67-86, P/messaging/implementation/src/main/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/UndecodableMessageException.kt:5 | It loses its halting decode path; everything that reaches it retries in place (section 3.3). |
| Services | The client at M/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Service.kt:53 and E/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt:58; module factories (modulith: account-event-processor :22/:51, deposit-event-endpoint :21/:46, payment-command-endpoint :31/:75; element: compliance-plan-outputs-manager :36/:100, compliance-plans-viewer :33/:93, http-event-bridge :29/:65); connectors and publishers in M/shared/account/messaging/adapters and E/shared/compliance/plan/messaging/adapters; topic constants at M/shared/account/messaging/converter/src/main/kotlin/sollecitom/services/modulith_example/shared/account/messaing/converter/AccountEventTopicAndSerde.kt:11, E/shared/compliance/plan/messaging/converter/src/main/kotlin/sollecitom/services/example/shared/compliance_plan/messaging/converter/CompliancePlanTopicAndSerde.kt:11 and E/modules/http-event-bridge/adapters/driven/email-notifier/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driven/email_notifier/pulsar/messaging/CompliancePlanTopicAndSerde.kt:10; test specifications at M/service/test/specification/src/main/kotlin/sollecitom/services/modulith_example/service/test/specification/ServiceTestSpecification.kt:23 and :36-39 and E/service/test/specification/src/main/kotlin/sollecitom/services/example/service/test/specification/ServiceTestSpecification.kt:51-60 | The v5 `PulsarClient` type; `topic://`; customiser parameters gone; consumers added to each service’s readiness set; initial segments in place of partitions. |
| Catches the v4 `PulsarClientException` | E/modules/http-event-bridge/adapters/driven/email-notifier/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driven/email_notifier/pulsar/PulsarCompliancePlanLifecycleNotifier.kt:9 and :28 | Catches `MessagePublishingFailed`. |
| A hand-rolled “is Pulsar up” check | E/service/test/in-process/src/test/kotlin/sollecitom/services/example/service/test/in_process/LocalExampleServiceStarter.kt:28 and :72-78 | swissknife’s readiness check. |
| Examples | /Users/msollecito/coding/workspace/examples/modules/pulsar/messaging/src/test/kotlin/sollecitom/examples/pulsar/messaging/PulsarMessagingTests.kt:46-47, :65-68 and :166 | Follow the swissknife API. |

## 3. The design

### 3.1 Consumer types and what we promise

1. **Each use and its consumer type.**
   1. pillar’s processor and every service consumer use a **Stream** consumer.
   2. Queue (unordered work-sharing) and Checkpoint (replay with externally kept positions) have no user, and the adapter offers them only when one appears.
2. **Order is per key.**
   1. Segments go to consumers whole while consumers don’t outnumber segments. Beyond that, a segment is shared by entry bucket and every consumer is active (row 7).
   2. Keyless messages spread across segments and buckets, so they have no order. Today’s partitioned topics already sent them round-robin across partitions, and every service keys its events today.
   3. `MessageConsumer`’s and pillar’s docs say “ordered per key, at least once”. Decision 1 settles keyless messages.
3. **Acknowledgement is in receive order.** `ReceivedMessage.acknowledge()` covers this message and everything this topic’s consumer delivered before it, across segments.
   1. That’s v5’s position vector: each message carries the latest delivered position of every segment (source: `ScalableStreamConsumer.acknowledgeCumulative`).
   2. So a caller acknowledges a message only once it’s done with every earlier one from that topic. pillar’s processor already works this way: handle, acknowledge, receive. The adapter’s own skips never depend on how callers behave (section 3.2, item 2).
   3. It returns once the acknowledgement is queued, flushed at once (`acknowledgmentGroupTime(ZERO)`), with no receipt.
   4. The docs of `ReceivedMessage` and `MessageConsumer` state all of this (api-and-sdk-design rule 4).
4. **Specification cases** in the consumer specification every adapter runs:
   1. More consumers than segments: each key on one consumer, in order.
   2. Acknowledge the third of five, reopen: the fourth comes next.
   3. Message n’s handler fails, n+1 is corrupt, restart: n is redelivered (section 3.2).
   4. Three consumers on one segment, one leaves mid-stream: nothing lost and nothing doubled (section 3.2).
   5. Interleaved topics, close, reopen: nothing skipped.
   6. Receive two messages without acknowledging them, the third is corrupt, restart: both earlier messages are redelivered (section 3.2, item 2).

### 3.2 How the consumer adapter works

1. **One pump per topic, and the pump never acknowledges.**
   1. Each topic gets one Stream consumer and one coroutine that receives in a loop and sends the raw v5 message into a single rendezvous channel.
   2. There is no `select` over `receiveAsync()` futures and no cancelling of a pending receive: a cancelled future can still complete with a message nobody processes, and the next acknowledgement would cover it.
   3. The pump doesn’t decode, skip or acknowledge.
2. **Decoding and skipping happen inside `receive()`, on the consumer’s side of the channel.**
   1. `receive()` takes the next raw message, drops it if it’s a duplicate (item 3), and decodes it (section 3.3). It re-attempts a decode that must be retried itself, under the options’ decode retry, and hands over only decoded messages (section 3.3, item 1), so no decode failure escapes `receive()`.
   2. An undecodable message is logged there, and `receive()` moves on to the next one. Its acknowledgement would cover every earlier message too, so its timing doesn’t trust the caller:
      1. Each topic’s consumer tracks the messages it has handed over and that haven’t been acknowledged yet, in receive order.
      2. If none are outstanding, the skip is acknowledged at once.
      3. Otherwise the skip is held, and acknowledged when `acknowledge()` runs for the last message handed over before it. If the caller acknowledges a later message first, that cumulative acknowledgement already covers the skip, which is dropped from the held list.
      4. If the process stops first, the skip is redelivered and skipped again, which is harmless.
   3. A pump that skipped would acknowledge past a message the processor is still handling or retrying, and on a shared segment past every earlier tracked ID: data loss. That’s why the pump never acknowledges anything.
3. **Duplicates: only exact repeats are dropped.**
   1. When a segment’s underlying consumer reconnects, v5 doesn’t purge its receive queue, and the broker redelivers from the cursor. So a message this session already handed over can come again.
   2. The adapter keeps, per segment, a bounded set of the IDs it has handed over this session (the last 2,000, at least twice the 1,000-message receive queue). It drops a delivery only if its exact ID is in the set.
   3. A watermark (“drop anything at or before the last position handed over”) would lose data, in two ways:
      1. On a shared segment, a leaving consumer’s unacknowledged entries move to another consumer at positions older than what that consumer has handed over. A watermark would drop them, and the next acknowledgement would cover them (`ackSegmentUpTo` acknowledges tracked IDs at or before its position).
      2. A cursor rewind would be swallowed the same way.
   4. An exact repeat older than the set’s window is handed over again. That’s at-least-once, as today.
   5. The number of segments tracked is bounded too, because splits keep adding segments over a consumer’s life. The adapter keeps at most 64 segments’ sets and evicts the one that delivered least recently, which caps a topic consumer at 128,000 IDs, a few megabytes. An evicted segment’s repeats are handed over again, which is still at-least-once. A consumer holding more than 64 active segments loses dedup, never data. A specification case delivers from 65 segments and checks that the bound holds.
4. **`receiverQueueSize` can’t be set.** `StreamConsumerBuilder` has no such setting in 5.0.2; only `QueueConsumerBuilder` does (`QueueConsumerBuilderV5.java:188`). The Stream consumer always uses the default of 1,000 (`ConsumerConfigurationData.java:134`). The options don’t offer a setting that would do nothing, and the dedup set is sized from that default.
5. **Subscribing keeps retrying.**
   1. A failed or timed-out Stream subscribe fails for good in v5 (source: `ScalableConsumerClient.start`).
   2. The adapter retries it with capped exponential backoff until stopped, and `start()` doesn’t fail the service. A fix can then roll out while a message is stuck.
   3. After a split, child segments wait until every parent is drained (source: `computeAssignment`), so a stuck message blocks its key range until the fix ships. That’s the intended trade: order kept, nothing lost.
6. **Names and sessions.**
   1. `MessageConsumer.name` and `subscriptionName` come from the options and the instance information, not from the live consumer, so they’re available before subscribing.
   2. The consumer name is `group.consumer.node`, with the group carrying the module, and the broker keys sessions by it.
   3. A graceful stop frees segments at once. A crash holds them for `scalableTopicConsumerSessionGracePeriodSeconds` (60 by default), unless the same name comes back.
   4. Node names are therefore unique among running instances. Tests use random ones, and the test container shortens the grace period.
   5. Two live instances sharing a name are a misconfiguration that never resolves on its own: the second’s subscribe is refused as busy for as long as the first runs (row 15). Services build names from pod names, so it can’t happen there; past the hand-over limit the consumer warns (section 3.9).

### 3.3 Failing messages

| Failure | Today | New |
|---|---|---|
| Bytes don’t decode against their writer schema | Halts the processor (MessagingEventProcessor.kt:42-49, :67-71): a crash loop | **Skipped**: acknowledged, and logged with ID, key, event type and reason |
| The writer schema doesn’t exist (`BYTES`) | Halts | **Skipped** |
| The writer schema can’t be fetched now (timeout, connection, broker error) | Halts | Retried in place |
| The record doesn’t resolve to our reader schema (an incompatible newer writer) | Halts | Retried in place, until a consumer that understands it is deployed |
| Our serde fails to map the decoded record | Halts | Retried in place: it’s a bug |
| The type header is missing, or the event type is in an unsupported version | Halts | Retried in place: it’s code not yet deployed |
| The handler fails | Retried in place | Unchanged |

1. **The types keep the outcomes apart, and `receive()` owns every decode outcome.**
   1. Inside the adapter, the internal `PulsarDecoding.decode(message)` calls Pulsar’s `value()` and returns a sealed result (code-style rule 43: expected outcomes are sealed results, never exceptions): `Decoded(raw)` (the writer’s Avro record, or the JSON parsed into a `JSONObject`), `Undecodable(row, reason)`, `Retry(row, failure)` or `Unmatched(failure)`, the last three from the classifier in item 4.
   2. `receive()` skips an `Undecodable` message under the held-skip rule (section 3.2, item 2).
   3. On `Retry` or `Unmatched`, `receive()` re-attempts the decode itself, waiting between attempts by the decode retry in the consumer options (section 3.10). pillar passes its own policy, so there is still one policy definition. Each failed attempt is logged, and the consumer’s health detail shows the message, its row and how long it has been retrying. A re-attempt can end in any outcome: `Decoded` is handed over, and `Undecodable` is skipped under the held-skip rule.
   4. So `receive()` only ever hands over a `Decoded` message, and nothing escapes it: a schema-fetch timeout can’t reach pillar’s `onFatalFailure`. A stuck fetch blocks inside `receive()`, which is the same as retrying in place.
   5. Mapping to the domain type runs when `value` is read, and failures there are the internal `MessageMappingFailed`, which pillar retries in place as today. Writer-to-reader resolution is part of mapping. `value` never throws for decoding.
   6. The only new published type is `DecodeRetry`, the small policy value in the consumer options (section 3.10).
2. **The rule everything follows.** A message is skipped only when no environment could ever decode it, because its bytes are corrupt or its writer schema doesn’t exist. Anything that more resources, a configuration change or a code fix could decode retries, or waits for that fix. That’s the owner’s rule: skip only what’s impossible to deserialise. When a failure’s cause is unclear, it retries.
3. **Every outcome of decoding a message, and its class under the rule.** These are read in Avro 1.12.2’s sources, for both the classic `GenericDatumReader` path and the fast reader (`FastReaderBuilder`, on by default since 1.12.1), and in Pulsar 5.0.2’s `ConsumerImpl`, `MessageImpl`, `AutoConsumeSchema`, `AbstractStructSchema`, `AbstractMultiVersionReader`, `MultiVersionGenericAvroReader` and `GenericAvroReader`.

   **The writer-as-reader premise.** The path is `MessageV5.value()` → `MessageImpl.decode` → `AutoConsumeSchema.decode` (fetches the writer schema) → `AbstractMultiVersionReader.read` → `GenericAvroReader.read`. Pulsar decodes with the writer’s schema as the reader too (`MultiVersionGenericAvroReader:48`, `useProvidedSchemaAsReaderSchema` false under `autoConsume()`), so no schema resolution happens at this stage. That’s what makes rows 5 and 6 safe: with one schema on both sides, the only way to reach them is corrupt bytes. A test pins the premise: the reader Pulsar builds for a version reports the writer’s schema as its own.

   “Wrapped” means `GenericAvroReader:91`/`:109` rethrows it as Pulsar’s `SchemaSerializationException` with it as the direct cause; that catch covers `IOException`, `IndexOutOfBoundsException` and the whole `AvroRuntimeException` family. Rows 3 to 7, 9 and 10 were also produced in a probe against the Avro 1.12.2 jar, in both reader modes.

   **Outcomes that reach `value()`:**

   | # | What reaches `value()` | Thrown at | Arrives | Class | Why |
   |---|---|---|---|---|---|
   | 1 | No exception: a value of type `BYTES` | `AutoConsumeSchema.fetchSchemaIfNeeded`, when the registry has no such version (`ServerCnx:4126-4128`, `ClientCnx:1589-1590`); or, for a message with no schema version, `AutoConsumeSchema:70`, which pre-seeds the empty version with `Schema.BYTES` | as a value | **Skip** | No writer schema: missing or deleted. |
   | 2 | No exception: `null` | `MessageImpl:517-518`, for a message flagged `isNullValue()` | as a value | **Skip**, logged | No non-null domain value can come from no value. |
   | 3 | `java.io.EOFException`, direct cause’s top frame in `org.apache.avro.` | `BinaryDecoder:147`, `:181`, `:231`, `:276`, `:291`, `:570`, `:589`, `:887`, `:894`, `:1042`, `:1067`; `BinaryDecoder$InputStreamByteSource:938`; `GenericDatumReader:455` and `:561` (a count larger than the bytes left could hold) | wrapped | **Skip** | The bytes end before the schema does. `:589` guards every string and bytes length, because Pulsar passes Avro’s own `ByteBufferInputStream`, whose remaining size is known, so no corrupt length allocates memory first. The frame guard means a transport `EOFException` can never be skipped. |
   | 4 | `org.apache.avro.InvalidNumberEncodingException`, top frame in `org.apache.avro.` | `BinaryDecoder:173` and `:258` | wrapped | **Skip** | A varint longer than its type allows. |
   | 5 | `org.apache.avro.AvroTypeException`, top frame in `org.apache.avro.` | Fast: `FastReaderBuilder:424` (union index) and `:555` (enum index). Classic: `Symbol.Alternative.getSymbol` and `ResolvingDecoder.readEnum`, rethrown by `GenericDatumReader:301` | wrapped | **Skip** | A union branch or enum index out of range. Its other sites need two different schemas, which the premise rules out: `FastReaderBuilder:205` (a reader default with no matching array type), `:303` (a resolution error), `:560`, and `ResolvingDecoder:280`, `:308`, `:319`, `:343`. `ResolvingDecoder:327` (“Unknown action”) needs a grammar bug. **`:205` would be misclassified if it became reachable:** Pulsar parses writer schemas with `setValidateDefaults(false)` (`SchemaUtil:57`), so a bad default is a schema problem raised as this class. |
   | 6 | `org.apache.avro.AvroRuntimeException`, that class exactly, top frame in `org.apache.avro.` | `BinaryDecoder:379`, `:417`, `:424`, `:456`, `:460`; `SystemLimitException:240`, `:273`, `:276`, `:433` | wrapped | **Skip** | “Malformed data”: a negative length, a negative block size, an invalid block count. The class’s other sites on this path (`GenericDatumReader:246`, an unknown schema type) can’t happen with a parsed schema, and its reflective ones (`:738`, `:746`) are unreachable, because the generic reader only ever picks `String` or `CharSequence` (`findStringClass`). |
   | 7 | `org.apache.avro.SystemLimitException` | `SystemLimitException:347`: more zero-byte collection items (`array<null>` and the like) than `max(1, maxMemory / 4 / 8)`. `:247`, `:283`, `:311`, `:439` only with limit properties set, which we don’t set | wrapped | **Retry** (decided) | The limit follows heap size: a valid large collection on a small heap trips it, and more heap or `org.apache.avro.limits.collectionItems.maxAllocation` decodes it. |
   | 8 | Any other `AvroRuntimeException` subclass: `SchemaParseException`, `AvroMissingFieldException`, `UnresolvedUnionException`, `MissingSchemaException`, `BadHeaderException`, `SchemaBuilderException`, `TracingAvroTypeException` | Not on this decode path: schema parsing, builders, the single-object format, writing | wrapped | **Retry** | Schema- or code-dependent. A subclass a later Avro adds is unmatched (item 4) until the table names it. |
   | 9 | Raw `UnsupportedOperationException`, top frame in `org.apache.avro.SystemLimitException` | `SystemLimitException:243`, `:279`, `:307`, `:436`: a length or count above `Integer.MAX_VALUE - 8` | raw (not in `GenericAvroReader`’s catch) | **Skip** (decided) | No JVM can hold it; Pulsar caps a message at 5 MB by default. The frame check keeps any other unsupported operation out, such as `FastReaderBuilder:593` (`setSchema` on a field reader, never called while decoding). |
   | 10 | Raw `StackOverflowError` | `GenericDatumReader:215` or `BinaryDecoder:565`: a recursive writer schema nested deeper than the thread’s stack | raw | **Retry** | A bigger stack decodes it. Possible only with a recursive schema: none of the workspace’s 128 `.avsc` files refers to itself (checked by script, within each file). |
   | 11 | Any other `Error`, such as `OutOfMemoryError` | anywhere | raw | **Retry** | More resources could decode it. |
   | 12 | Raw `IllegalStateException` | `FastReaderBuilder:287`, `:306`, `:339` (building the fast reader), `:373` (a type promotion, which needs two schemas) | raw | **Retry** | A schema the fast reader can’t handle: a code fix or turning the fast reader off decodes it. |
   | 13 | `SchemaSerializationException` ← a Pulsar client exception (timeout, connection, lookup, broker error) | `AutoConsumeSchema:356`, the writer-schema fetch | wrapped by Pulsar | **Retry** | Transient (rows 5 and 14 of section 1). |
   | 14 | `SchemaSerializationException` ← a raw `ClosedChannelException` or `SSLException` | `AutoConsumeSchema:356`, from `ClientCnx.completeConnect`/`completeAuthChallenge` through `ConnectionPool` and `BinaryProtoLookupService.getSchema` | wrapped by Pulsar | **Retry** | Transient. No skip row matches it. |
   | 15 | `SchemaSerializationException` with no cause | `AutoConsumeSchema:341` (provider not set), `:356` after an interrupt, and `MessageImpl:541`, which replaces a raw `ArrayIndexOutOfBoundsException` from the schema with a cause-less one | thrown by Pulsar | **Retry** | Unclear cause. `GenericAvroReader` already wraps index errors from decoding, so `MessageImpl:541` sees only ones from elsewhere. |
   | 16 | Raw `SchemaParseException` | `AutoConsumeSchema:205` (`SchemaUtil.parseAvroSchema`), outside any try | raw | **Retry** | The writer schema can’t be parsed: a schema or code problem. |
   | 17 | Raw Guava `UncheckedExecutionException` (or `ExecutionError`) ← `SerializationException` ← a fetch failure, or ← `SchemaParseException` | `AbstractMultiVersionReader.readerCache` loading `MultiVersionGenericAvroReader.loadReader`, when its 30-minute cache entry has expired | raw | **Retry** | Transient, or a schema problem. `AbstractMultiVersionReader:79`, the `RuntimeException` for a checked failure, is unreachable: the loader throws none. |
   | 18 | No exception: a value | invalid UTF-8 decodes with replacement characters; valid-but-wrong bytes decode (row 6 of section 1) | as a value | Decoded | Avro has no checksum: the known limit. |

   Anything else, including a wrapped `IndexOutOfBoundsException` (no 1.12.2 site throws one, and the probe produced none), is **unmatched** (item 4) and retries.

   **Outcomes that never reach `value()`.** `ConsumerImpl` handles these before a message is delivered, so our classifier never sees them:

   | # | What happens | Where | Outcome | Under the rule |
   |---|---|---|---|---|
   | 19 | Checksum mismatch | `ConsumerImpl:1699`, `:1709` | Discarded: Pulsar acknowledges it individually with a validation error (`discardCorruptedMessage`) and logs “Discarding corrupted message” | Matches skip (corrupt), but **bypasses our skip log** |
   | 20 | A batch that can’t be read | `ConsumerImpl:1666`, `:2247` | Discarded, the same way | Matches skip, and bypasses our skip log. Our producers don’t batch |
   | 21 | A payload larger than the broker’s `maxMessageSize` | `ConsumerImpl:2617` | Discarded, the same way | Matches skip only while the broker’s `maxMessageSize` stays the same: the payload is corrupt, **or was written under a larger broker limit** that has since been lowered, in which case a valid message is discarded. Bypasses our skip log either way. The broker’s limit is never lowered for a topic in use |
   | 22 | A compressed payload that won’t decompress | `ConsumerImpl:2620-2645` | Not delivered, not acknowledged, permits returned. On a segment this consumer holds whole, our next cumulative acknowledgement covers it. On a shared segment v5 acknowledges only the IDs it tracked, so it stays unacknowledged and comes back on reconnect | Matches skip (corrupt), and bypasses our skip log |
   | 23 | A compressed payload whose uncompressed size exceeds the consumer’s `maxMessageUncompressedSize` | `ConsumerImpl:2620-2645` | As row 22 | An environment problem, so it must not be passed over silently. **Closed by construction** for our producers: see the size bound below |

   **The size bound that closes row 23.** One internal constant, L = 4 MB (4,194,304 bytes), bounds a value both ways:
   1. Our clients set `maxMessageUncompressedSize` to L (`PulsarClientBuilder.maxMessageUncompressedSize`), a fixed value independent of the JVM’s memory. Pulsar raises it to the broker’s `maxMessageSize` when that’s larger, so the consumer’s limit is never below L.
   2. Our producer’s `Schema.encode` refuses an encoded value larger than L, which the producer reports as `MessagePublishingFailed` with `NotPublished` (section 3.10).
   3. So every message our producers send fits every consumer’s limit, whatever its memory, and row 23 can’t arise from them.
   4. **What L is:** a new limit on the **uncompressed** value, stricter than the broker’s, which limits only the compressed size. A highly compressible 20 MB value would pass the broker and is refused by L. That’s accepted, because nothing in the workspace sends large messages (README principle 7).
   5. **Why 4 MB:** ZLIB makes data that doesn’t compress slightly larger, so a value just under the broker’s default `maxMessageSize` of 5 MB could exceed it once compressed and be refused by Pulsar’s own check (`ProducerImpl:617`). A megabyte of margin makes that path unreachable for our producers. Holding one 4 MB payload decompressed fits any service’s direct memory, which the default limit (the lower of 256 MB and half the direct memory) only guarantees when direct memory is large.
   6. **Proved by behaviour,** because v5’s configuration can’t be read back (section 3.8). Using bytes that don’t compress, a test checks that a consumer receives a message of exactly L and that the producer refuses L plus one byte. It also records whether Pulsar’s own size check counts the message’s metadata; from source, the client’s check compares the compressed payload alone (`ProducerImpl:617`).

4. **The classifier is one function over that table.** `PulsarDecodeFailure.classify(failure)` walks rows 1 to 18 in order and returns `Undecodable(row, reason)`, `Retry(row)` or `Unmatched(failure)`. Each row is data: the class matched by name and exactly, as the direct cause of a `SchemaSerializationException` or as the raw exception; the extra condition where there is one (rows 3 to 6 and 9 check the top stack frame); and its class. Every row also requires that no Pulsar client exception appears anywhere in the chain, because Pulsar’s client exception is itself an `IOException` (row 5 of section 1). Pulsar’s exception classes aren’t on the compile classpath, so they’re matched by name.
   1. **`Unmatched` is loud.** It retries like `Retry`, but it’s logged as an error and shown in the consumer’s health detail as “unclassified decode failure: `<class>`”, so a gap in the table is seen, not just retried.
5. **A miss fails the build.**
   1. A unit test of the classifier has one case per row, each over a built exception chain, and fails if a row has none. That includes rows 7 (`SystemLimitException`), 8 (`SchemaParseException` among others) and 15 as retried, a transport `EOFException` (top frame outside Avro) as unmatched, and a wrapped `IndexOutOfBoundsException` as unmatched.
   2. A fuzz test runs random and mutated bytes through Pulsar’s real decode stack, `GenericAvroSchema` and `GenericAvroReader` over a stub `SchemaInfoProvider`, for each of the workspace’s real `.avsc` schemas, with the fast reader on and off. Any `Unmatched` outcome fails the test. The fast-reader-off run is isolated (`@Isolated`, or its own test JVM) and restores the setting in a `finally`, because `GenericData.get()` is shared and tests run in parallel.
   3. A test pins the Avro (1.12.2) and Pulsar (5.0.2) versions the table was read against, so bumping either fails the build until the table is re-checked.
   4. A test pins that the fast reader is on (`GenericData.get().isFastReaderEnabled()`, which Pulsar’s reader uses), so turning it off is a visible choice, and a test pins the writer-as-reader premise (item 3).
   5. Each skip row has a real-broker case: a deleted writer schema and a message with no schema version (1), a null value (2), truncated bytes (3), a bad varint (4), a union index and an enum index out of range (5), a negative string length (6), and a string length of 2³² (9).
   6. Retry rows with a real-broker case, both run **through pillar’s processor**, not the raw consumer, and asserting that nothing reaches `onFatalFailure` and that the message is processed once the broker is back: a broker paused during the first fetch (13), and a connection dropped, not paused, during the first fetch through a Toxiproxy `reset_peer` toxic (13 or 14).
   7. Row 23’s actual behaviour is pinned: in a test JVM whose direct memory is small enough to lower the limit, an oversized compressed message is followed by a normal one; the normal one is acknowledged and the consumer reopened, and the test records whether the oversized one comes back. Row 22’s outcome is the same path.
   8. Valid-but-wrong bytes are pinned as decoding (row 18).
6. **pillar** loses its halting decode path: `UndecodableMessageException` and the `decoding { }` wrapper go, and type and version mismatches retry in place. `onFatalFailure` stays for failures of the consumer itself, such as it being closed.

### 3.4 Schemas

1. **Producing** uses our own v5 `Schema` over the serde, with `SchemaInfo(fullName, AVRO, schemaJson)` and empty properties. JSON stays `STRING`-typed.
2. **Consuming Avro** uses `Schema.autoConsume()`.
   1. Pulsar decodes with the writer’s schema.
   2. The adapter takes that schema from the record, then decodes `message.data()` from byte 0 with `GenericDatumReader(writer, ourReader)`, cached per writer schema, and the serde maps the result.
   3. Decoding from byte 0 is right only because our producers never set Avro’s read-offset property (`GenericAvroSchema.OFFSET_PROP`). A test pins that our `SchemaInfo` carries no properties.
3. **Consuming JSON** uses `Schema.string()`: we parse the text, then the serde maps the result.
4. **Not used:** `Schema.generic`, which silently misreads (row 3), and `V5Interop`, which is `@InterfaceAudience.Private`.
5. **What we give up.** With `autoConsume()`, the broker no longer checks a consumer’s schema at subscribe. Producers are still checked under `BACKWARD_TRANSITIVE`, and our resolution step is the consumer’s check.
6. **The schema specification:** v1 written and v2 read with its default, v2 produced and read, and every case in section 3.3, item 5.

### 3.5 Message IDs: our own versioned codec

1. **Domain values.**
   1. `Message.Id` becomes an opaque identity: equality and `stringRepresentation`, with no topic, partition or ordering. The topic belongs to the message: `ReceivedMessage.topic` becomes its own property.
   2. The Pulsar adapter has two cases:
      1. `PulsarMessageId(topic, segment, ledger, entry, batchIndex)`, with equality by value.
      2. `UnrecognisedMessageId(text)`, with equality by text.
   3. A received message also keeps the live v5 ID privately, for acknowledging.
2. **On the wire.**
   1. Properties carry `-:TOPIC:<topic>-:ID:segment-position.1:<hex>`. The marker names the format, “segment-position”, version 1, not a client version.
   2. The bytes are ours: segment (int64), ledger (int64), entry (int64) and batch index (int32), big-endian, 28 bytes.
   3. A value with an unknown marker, an unknown version or bytes that don’t fit reads as `UnrecognisedMessageId` keeping the text, rather than throwing inside a handler (compatibility-and-wire-formats rule 2). A message whose parent ID is unrecognised can still be processed and forked, and its context is written back unchanged.
   4. The text kept is the whole original property value, `-:TOPIC:` part included, and writing an unrecognised ID emits that text verbatim, never wrapped in a new `-:TOPIC:…-:ID:` envelope.
3. **Pulsar’s layout is touched only when writing.**
   1. When a message is received, the adapter reads the first two sections of `MessageIdV5.toByteArray()`: the segment, then the length-prefixed `MessageIdData` protobuf.
   2. The protobuf parser reads **top-level fields only**: ledger (1), entry (2) and batch index (4), as varints. It skips every length-delimited field, such as field 7 `first_chunk_message_id` and the packed `ack_set`, and refuses a truncated or overlong varint.
   3. Missing and oversized fields:
      1. A missing batch index (field 4) reads as −1, Pulsar’s value for a message that isn’t batched.
      2. A missing ledger or entry makes the whole ID unrecognised.
      3. A varint longer than 10 bytes, the most a 64-bit value takes, is refused, and so is one cut short.
   4. A real-broker test pins the extraction for a plain and a batched message, so a change to Pulsar’s layout fails our build. Our producers don’t chunk, but the parser stays robust to a chunked ID: it skips field 7 like any length-delimited field, and the fuzz target covers it.
   5. Reading a stored ID never touches Pulsar.
4. **The message codec specification** (compatibility-and-wire-formats rule 5):
   1. Every ID reads back as written.
   2. The bytes are pinned, case by case.
   3. An unknown marker, a wrong length and foreign bytes read as unrecognised, keeping the text.
   4. An unrecognised value round-trips exactly: the whole original property value, `-:TOPIC:` included, is written back byte for byte, not re-wrapped.
   5. The protobuf parser’s rules: a missing field 4 reads as −1, a missing ledger or entry is unrecognised, an 11-byte varint and a truncated one are refused, and a length-delimited field before or after the varints is skipped.
   6. A fuzz target decodes arbitrary input, expecting an unrecognised ID or one that re-encodes to the same text, for the codec and for the protobuf parser alike.
5. **Hostile input.** The codec and the protobuf parser decode bytes from outside the process, so they get a review against hostile input.

### 3.6 Topics

A topic kind replaces `persistent: Boolean`, which carried meaning (configuration rule 2):

```kotlin
/** A topic: what kind it is, the namespace it lives in, and its name. Equal when all three are. */
class Topic(val kind: Kind, val namespace: Namespace, val name: Name) {
    val fullName: Name = Name("${kind.protocol.value}://${namespace.tenant.value}/${namespace.name.value}/${name.value}")

    /** What kind of topic this is; each kind names its protocol. */
    sealed interface Kind {
        val protocol: Name

        /** A topic that splits and merges segments with load, keeping per-key order. */
        data object Scalable : Kind { override val protocol = Name("topic") }
    }

    companion object {
        fun scalable(name: Name, namespace: Namespace = Namespace.default) = Topic(Kind.Scalable, namespace, name)
        fun parse(rawTopic: String): Topic // accepts each kind's protocol; refuses anything else, naming the accepted forms
    }
}
```

1. **The type.** `Topic` is a plain class with equality written by hand (compatibility rule 7). It has one kind today; adding one later adds a case without changing a signature.
2. **What goes.** `Topic.of(persistent: Boolean)`, `Topic.persistent` and `Topic.nonPersistent` go. So does the `persistent` parameter of `Topic.create`, `TenantAgnosticTopic.create` and `MessagingTestSpecification.newTopic`, replaced by `kind: Topic.Kind = Topic.Kind.Scalable`. `TenantAgnosticTopic` takes the same kind.
3. **Callers.** Every `persistent://…` literal becomes `topic://…`.

### 3.7 Dependencies and modules

1. **Production modules depend on `pulsar-client-v5` only.** The v4 API is then on the runtime classpath only, so a v4 import fails to compile in production code (build-and-checks rules 1 and 3).
2. **Admin lives in test support.** `pulsar-test-utils` depends on `pulsar-client-admin-original` and exposes it as `api`, because its admin helpers take and return admin types. Test and specification modules that use it therefore see the v4 API too.
3. **How the backstop check treats that.** The architecture check banning `org.apache.pulsar.client.api.` imports without `.v5.` applies to main source sets of production modules. It exempts test source sets and modules on the test-support convention (`sollecitom.kotlin-test-support-conventions`), where the admin API belongs. A production module can’t depend on a test-support module: the existing role boundaries already refuse that.
4. **Avro.** Our modules keep declaring `org.apache.avro:avro` (1.12.2), and Pulsar’s unshaded client uses the same classes (probed).

### 3.8 Client configuration

1. **The settings** are `<root>.broker.url`, `<root>.connection.timeout`, `<root>.operation.timeout` and `<root>.consumer.hand.over.limit`.
   1. The hand-over limit is a duration with units, `2m` by default: how long a consumer’s subscribe may be refused as busy before it warns (section 3.9). It belongs to the client’s settings, not to each consumer’s options, because its right value follows the broker’s consumer session grace period, which the client can’t read, and because tests shorten it through the environment like any other setting.
   1. A broker URL with another scheme is a named problem that lists the accepted values: “accepts `pulsar://` or `pulsar+ssl://`”, as `OutOfRange` does. It never surfaces as an exception from the builder at start-up (configuration rule 9).
   2. Lookups use the operation timeout, as v5 does.
2. **What happens to removed keys.** `lookup.timeout` and `configuration.*` are simply removed. A stale key falls under the root’s `UnknownKeys` policy: reported by default for this root, refused with `UnknownKeys.Refuse`. There is no compatibility shim; CONTEXT.md rules them out.
3. **Each setting reaches the client** (configuration rule 5). The tests that prove it are rewritten for the v5 builder, which has no readable configuration, so they test behaviour instead:
   1. **The connection timeout** reaches only `ConnectionPool`’s Netty `CONNECT_TIMEOUT_MILLIS`, which bounds the TCP connect. So it’s proved against a local endpoint that never completes the TCP handshake. No single mechanism does that on both platforms (probed with raw sockets):
      1. on Linux, a listening socket that’s never accepted, with its backlog already full: the kernel drops further SYNs, and a connect hangs until its own timeout. On macOS the same setup is refused at once with a reset;
      2. on macOS, an unassigned loopback address such as `127.0.0.2`: `lo0` drops the SYN and the connect hangs. On Linux the whole of `127/8` is local, so it’s refused at once.

      A small test fixture picks the mechanism by operating system and checks it first with a raw socket: if that connect completes or is refused within a second, the fixture fails, so the test can’t pass for the wrong reason. The test then asserts the client fails after the configured timeout, not before, and within a bound. Neither Toxiproxy, which accepts at once, nor a public unroutable address, which depends on the host’s network, can do this;
   2. **the operation timeout**, through a Toxiproxy `timeout` toxic added once the client is connected, so the TCP connect and the protocol handshake are done and only the request stalls. Producer creation then fails after the operation timeout, not before.
4. **TLS and authentication** go through `newClient(environment, customize)`, which customises the v5 `PulsarClientBuilder`, until a deployment needs typed settings.
   1. Why the client keeps a raw hook: it’s built once at the composition root from deployment-specific objects (an `Authentication`, a `TlsPolicy`), and v5’s typed builder is already job-shaped. Duplicating it in our settings before anyone needs it would be speculative.
   2. Why producers and consumers lose theirs: their settings carry promises the adapter keeps (order, receive-order acknowledgement, dedup, message size), which a customiser could break silently.

### 3.9 Readiness and missing topics

1. **The client check** creates a producer on a missing tenant:
   1. `NotFoundException` means passed.
   2. “Broker does not support scalable topics” fails, naming `scalableTopicsEnabled=false`.
   3. A connection failure fails, naming the broker URL.

   If a producer is unexpectedly created (someone made that tenant), the check closes it. The disabled-feature message is matched as text, because v5 has no type for it, and a test against a broker with the setting off pins it.
2. **Each consumer adapter is `ReadinessAware`**, and services add their consumers to the driven adapters their readiness derives from.
   1. It **fails** readiness, naming the cause, only for a refusal no retry can fix: a missing topic, scalable topics disabled, or an authorisation failure.
   2. It **stays ready** for anything it retries, and says so in its health detail: timeouts, connection failures, `ConsumerBusy` and `ConsumerAssignException`. Failing on those would bring back the rollout deadlock.
   3. **It never fails on `ConsumerBusy` or `ConsumerAssignException`, however long they last.** A connected owner releases a segment only once its application has acknowledged everything it was handed, with no bound (row 15). So an old instance retrying a stuck message keeps the new instance busy for as long as the message is stuck. Failing readiness after a limit would stop the new instance, which carries the fix, from ever rolling out.
   4. Past the client’s hand-over limit (section 3.8), it logs a warning and shows it in its health detail: “busy for N minutes: another consumer holds the segment, or two live instances share the name `…`”. Duplicate names are prevented by how names are built: pod names in services, random names in tests (section 3.2, item 6).
   5. Specification cases:
      1. two consumers with the same name: the second warns past the limit and stays ready;
      2. an old consumer is stuck on a message and a new one joins: the new one stays ready until the old one stops, then takes over and consumes.
3. **Automatic topic creation stays off.** `configureNamespace` defaults to off, and swissknife’s README will state it as a requirement for any namespace our services use; it doesn’t yet. With creation on, a typo creates a topic (row 8).
4. **A missing topic is named.** Producer and consumer creation turn `NotFoundException` into “topic `topic://…` does not exist; scalable topics must be created before use”.

### 3.10 Producer and options

1. **Consumer options.** `PulsarStreamConsumerOptions(initialPosition = InitialPosition.Earliest, decodeRetry = DecodeRetry())` is a plain class (compatibility rule 7), with a sealed type for the position.
   1. Earliest becomes every consumer’s default: a behaviour change for anyone relying on pillar’s `{ this }` default (Pulsar’s Latest), noted in the release notes.
   2. `DecodeRetry(initialDelay = 1.seconds, maximumDelay = 1.minutes)` is how long `receive()` waits before re-attempting a decode that must be retried (section 3.3, item 1): the initial delay first, then doubling up to the maximum. It’s a small plain value, comparable and with a defined shape, where a delay sequence could be once-only and escape `receive()` when exhausted. pillar’s `EventProcessingRetry(initialDelay, maximumDelay)` is exactly that policy and maps onto it, so the policy is configured once, in pillar.
2. **The producer takes no options.** Its settings are built in: batching off, chunking off, ZLIB, Murmur3.
   1. **Chunking goes.** It exists to send messages beyond the broker’s `maxMessageSize`, and nothing in the workspace sends large messages (README principle 7). With it off, `maxMessageSize` bounds every message’s compressed size, and the encoder bounds its uncompressed size at L (section 3.3, the size bound that closes row 23).
3. **`MessagePublishingFailed(topic, effect, cause)`** is a published `messaging-domain` exception that `MessageProducer` documents (api-and-sdk-design rule 13). Its effect is either:
   1. `NotPublished`, when creating the producer was refused (a missing topic or an incompatible schema), or when the client refused the message before transmitting it. Each such refusal is matched by class and pinned by a test:
      1. an oversized message: our encoder’s refusal above L (section 3.3), and Pulsar’s refusal of a compressed size above the broker’s `maxMessageSize` (`ProducerImpl:617`). The v5 API has no type for the latter: v4 throws `InvalidMessageException`, which `V5ExceptionMappings.toV5Exception` doesn’t list, so it reaches us as a plain v5 `PulsarClientException` caused by it, matched by the v4 class’s name in the cause chain. With L at 4 MB our producers can’t reach it, but it’s mapped anyway, and a test pins the matching by sending incompressible bytes above `maxMessageSize` through a producer without our encoder;
      2. an encode failure: our `Schema.encode` failing, found in the cause chain whatever Pulsar wraps it in;
      3. a closed producer: v5’s `PulsarClientException.AlreadyClosedException`, which `V5ExceptionMappings` maps from v4’s; or
   2. `MayHaveBeenPublished`, for any other failure after the send started.

### 3.11 Domain changes and deletions

1. **Deleted:**
   1. `PartitionAssignmentChangesAwareMessageConsumer`, `PartitionedAwareMessageConsumer`, `PartitionAssignmentChangesAware`, `PartitionAssignmentChange`, `PartitionAssigned`, `PartitionUnassigned`, `TopicPartition`, `Topic.Partition`, and `newPartitionAssignmentAwareMessageConsumer`.
   2. `Message.Id.partition`, `Message.Id.topic`, and `Comparable` on `Message.Id` and `ReceivedMessage`. Sorting a multi-segment topic’s messages would throw, and nothing sorts them (README principle 7).
   3. The v4 helpers in `pulsar-utils`.
   4. The `partition` parameters of `ReceivedMessageSpy` and `Message.Id.ulid`, and `UlidMessageId.compareTo`.
2. **Changed:** `ReceivedMessage.topic` becomes its own property, and `ReceivedMessage.producerName` becomes `Name?`, because v5’s is optional.

### 3.12 Broker and test container

1. **No broker setting is required.**
2. **The test container sets two values** through `withBrokerEnv`:
   1. a short `scalableTopicConsumerSessionGracePeriodSeconds`;
   2. `scalableTopicAutoScaleEnabled=false`, so segment counts stay what each test created.

   A dedicated test switches autoscaling on to cover split and merge.
3. **Toxiproxy** comes in as a test dependency of `pulsar-test-utils` (Testcontainers’ Toxiproxy module), for the operation-timeout test and the dropped-connection case. It lets a test cut or stall an established connection on its own schedule, which pausing or killing the container can’t do precisely. The connection-timeout test uses the local black-hole fixture instead (section 3.8).

## 4. Decisions for the owner

1.\* **Keyless messages.**
   1. **Option A (recommended): accept per-key order only.** Keyless messages are allowed and documented as unordered. That’s the guarantee partitioned topics already gave, and every producer here keys its events.
   2. **Option B: refuse keyless messages** in the producer, as `MessagePublishingFailed` with `NotPublished`. Order can then never be lost silently, but the key becomes required in practice.
2.\* **Post the upstream issue** in section 9. I recommend yes. Its fix would remove our double decode and the class-name matching and the stack-frame check in section 3.3.

Decided within the design, unless you object:

3. `autoConsume()` with our own resolution.
4. The skip rule in section 3.3: one principle, one table of every decoding exception, one classifier driven by it.
5. Exact-ID dedup, bounded to 64 segments.
6. Skipping inside `receive()`, with a skip’s acknowledgement held while earlier messages are outstanding.
7. Options for consumers only.
8. The `segment-position.1` codec, with unrecognised IDs kept as text.
9. The `Topic` kind.
10. The deletions in section 3.11.
11. Per-consumer readiness that never fails on a busy segment, with the hand-over limit as a client setting.
12. `acknowledgmentGroupTime` zero.
13. The two test-container settings, Toxiproxy for the operation-timeout and dropped-connection tests, and a local black hole per operating system for the connection timeout.
14. `receive()` owning decode retries, under the consumer options’ `DecodeRetry`, which pillar’s policy maps onto.
15. Chunking off, and the 4 MB bound L on encoded values and on consumers’ uncompressed limit.

## 5. Rollout

Steps 1 to 5 are single changes, each leaving every main branch building and green, and each released on its own. Steps 1, 2 and 3 change published contracts or a wire format, so they get two reviewers. Step 3 also gets the hostile-input review.

1. **swissknife `messaging-domain`, deletions and changes.**
   1. The section 3.11 list except `Message.Id.topic`, plus `MessagePublishingFailed` with its effect (thrown by the v4 producer for now).
   2. The acknowledgement docs say acknowledging a message “may also acknowledge earlier messages”. That’s true of the v4 adapter now and of the v5 one later, so callers learn the rule before it bites.
   3. Users updated: pillar’s `UndecodableMessageSpy` keeps compiling (it overrides `producerName` with a non-null `Name`, which Kotlin allows, and passes no partition); the test utilities lose their partition parameters.
   4. **`Message.Id.topic` stays until step 6**, and `ReceivedMessage.topic` keeps its default getter. Removing them here would break pillar: its spy (/Users/msollecito/coding/workspace/pillar/modules/messaging/test/utils/src/main/kotlin/sollecitom/libs/pillar/messaging/test/utils/message/EventMessageSpies.kt:25) doesn’t override `topic`, and line 48 calls `Message.Id.ulid(topic = …)`. Step 1 would then need a pillar change and a pillar release of its own, for a spy that step 7 replaces anyway. Moving the removal into the batch costs nothing and keeps step 1 swissknife-only.
2. **swissknife `messaging-domain`, topics.** `Topic.Kind`, holding the two v4 kinds and `Scalable` for now, with the boolean gone; the v4 adapter refuses `Scalable` by name.
3. **swissknife, ID codec.** `segment-position.1`, `UnrecognisedMessageId`, the protobuf parser, the codec specification and the fuzz targets. Pure, and not yet used.
4. **swissknife, schemas.** The v5 producer schemas and the `autoConsume()` decoding with its skip rule, beside the v4 schemas. The v5 API is already on the compile classpath through `pulsar-client-admin`’s pom, and the broker-backed cases in section 3.3 use `pulsar-client-v5` in tests only.
5. **swissknife, admin.** The admin helpers move to `pulsar-test-utils`, still on the shaded admin.

**Steps 6 to 9 are one workspace batch.**

1. They’re built locally: swissknife into `mavenLocal()` as a snapshot, pillar against it, and both services’ branches against both.
2. They’re verified once at the end: every repository’s full build, both services’ container tests and image scans, and the licence audit. Netty 4.2 meets r2dbc’s reactor-netty here.
3. They’re published together: step 6 only once steps 7 to 9 are ready.
4. No workspace update flow runs in between, because `update-internal-catalog-versions.sh` would move pillar onto a swissknife it doesn’t compile against.
5. Step 6 gets two reviewers and the hostile-input review of the parser in use.

6. **swissknife, the swap.**
   1. `pulsar-utils`, the messaging adapter, the Avro and JSON factories and the test utilities move to v5: client, settings, both readiness checks, the producer writing new IDs, and the Stream consumer with its pumps, receive-side decoding and skipping, exact-ID dedup and subscribe retry.
   2. The v4 dependency, the v4 schemas and `Topic`’s v4 kinds go, and `pulsar-client-admin-original` comes in as `api` of `pulsar-test-utils`, with Toxiproxy beside it.
   3. `Message.Id.topic` goes, and `ReceivedMessage.topic` becomes abstract, deferred from step 1. pillar’s spy goes in step 7, in the same batch.
   4. The behavioural timeout tests are rewritten, the “auto-created topics are partitioned” test is replaced by the missing-topic refusal, and the `toByteArray()` and double-decode benchmark is added.
   5. It’s three reviewable commits: client, producer, consumer.

   It can’t be released in parts without a build running both clients and both ID forms: the client type runs through about a dozen published signatures, and received IDs feed produced properties.
7. **pillar.** The Pulsar modules’ signatures. The processor loses its halting decode path. `UndecodableMessageException`, `UndecodableMessageSpy` and the processor tests asserting the exception are replaced by tests that type and version mismatches retry. Its consumers get a `DecodeRetry` mapped from its `EventProcessingRetry`, and the paused-broker and dropped-connection cases run through its processor (section 3.3, item 5.6). Docs: per-key order, receive-order acknowledgement.
8. **modulith-example.** `topic://`, module factory types, consumers in the readiness set, test specifications (initial segments, automatic creation off, test-container settings). The lookup-timeout and pass-through text in /Users/msollecito/coding/workspace/modulith-example/docs/service-shape-refactoring-plan.md (row D16) and the README’s settings are updated.
9. **element-service-example.** The same, plus the notifier’s catch, the local starter’s readiness, and the README’s settings.

10. **examples and docs.**
    1. The examples repository.
    2. swissknife’s README: settings, and the automatic-creation-off requirement.
    3. The release notes: skip instead of crash loop, per-key order, receive-order acknowledgement, Earliest, the 60-second hold, IDs no longer sorting, chunking off and the 4 MB value limit.
    4. A decision record.
    5. The Pulsar section of /Users/msollecito/coding/workspace/analysis/library-feature-adoption/messaging-data-identity.md, pointing here.

**A follow-up for a defect already on main:** a topic name may contain either separator.

1. `-:TOPIC:` in a name is lost: the serde strips it wherever it occurs, with `replace("-:TOPIC:", "")` on the whole value (S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/MessageIdStringSerde.kt:18).
2. `-:ID:` in a name survives today, because the serde splits at its last occurrence (:17-18) and hex never contains it. It still leaves the format ambiguous for any other reader.

I propose that `Topic` refuse both `-:TOPIC:` and `-:ID:` in names, as its own small change before step 3, so no parser of the format has to guess.

## 6. What we lose and what we gain

| We lose | Weight |
|---|---|
| Order for keyless messages. | Low: never guaranteed on partitioned topics, and no producer sends them. |
| Acknowledgement receipts. | Low: delivery is at-least-once anyway. |
| Immediate failover on a crash: up to 60 seconds by default. | Medium for latency; brokers can tune it. |
| One decode per message: there are now two, plus `toByteArray()`. | Measured in step 6. |
| The broker checking a consumer’s schema at subscribe. | Low: our resolution is the consumer’s check. |
| Sortable message IDs. | None: nothing sorts them. |
| `loadConf` and a separate lookup timeout. | Low: no service sets them. |
| Values whose encoding exceeds 4 MB, now that chunking is off, even when they’d compress below the broker’s limit. | Low: nothing in the workspace sends large messages. |
| The shaded classpath. | Medium: more to align, now visible to pins and scans. |

| We gain | Weight |
|---|---|
| Topics that split and merge with load, keeping per-key order, and consumers that scale past the segment count. | The capability the owner chose v5 for; no service needs it yet. |
| A poison message no longer crash-loops a service, and a bug stops its key range without losing data. | High, for reliability. |
| Corrupt data and our own bugs kept apart by types. | High, for maintainability. |
| A smaller published surface. | Moderate. |

## 7. Risks, ranked

1. **The skip rule depends on Pulsar’s exception shapes** and on `BYTES` meaning “no such version”. An upstream change could turn a transient failure into a skip. Contained by the rule retrying whatever no row of the table matches, by matching exact classes, by checking the whole chain for client exceptions, by the classifier’s unit test with a case per row, and by the broker-backed tests in section 3.3, including a dropped connection. An Avro or Pulsar upgrade that changes what decoding throws fails those tests, and the table is re-read on every upgrade. The remaining gap: a transient failure that surfaces as one of the skip rows with no client exception around it. None is known in source: every fetch failure arrives either as a client exception or as a raw network exception that no skip row matches. The upstream fix would remove the dependency.
2. **A young client.** v5 went GA in October 2026, and consumer fixes are still landing. Contained by pinning, tracking 5.0.x, and the reconnect, leave, crash and split cases in the consumer specification.
3. **The workspace batch is large.** Contained by building and verifying it as one, publishing it as one, and reviewing step 6 in three commits.
4. **Netty 4.2 and the unshaded libraries in the service images.** Contained by the batch’s verification.
5. **Our ID extraction depends on `MessageIdV5`’s layout.** Contained by the real-broker test and the hostile-input review.
6. **A redelivery older than the dedup window is handed over twice**, and so is one from a segment evicted past the 64-segment bound. That’s at-least-once, as today.
7. **Up to a minute without consumption** of a crashed consumer’s segments.
8. **A busy segment never fails readiness**, so two live instances sharing a name would go unnoticed except for the warning. Contained by how names are built (pod names, random names in tests), the warning in the log and the health detail past the hand-over limit, and the specification case. A limit set below the broker’s grace period only warns early.
9. **A held skip lasts as long as the caller holds the earlier message.** A caller that never acknowledges keeps it held, and a restart skips it again. Correct, and only a log line repeats.
10. **Valid-but-wrong Avro bytes decode without error.** Pinned as a known limit.
11. **The double decode’s cost** is unmeasured until step 6.
12. **A stuck message blocks its key range,** and its children after a split, and the instance holding it keeps its segments until it stops. That’s intended; the subscribe retry and readiness that stays ready on a busy segment keep a fix deployable.
13. **Skipping an oversized length rests on a stack-frame check**: a raw `UnsupportedOperationException` is skipped only when its top frame is in `org.apache.avro.SystemLimitException`. If Avro moves that check to another class, such messages go back to retrying forever, and if another failure were ever raised from that class, it would be skipped. Contained by the real-broker case (section 3.3, item 5, row 9), which fails if the check moves, and by the upstream issue, whose distinct exception types would remove the check.
14. **A corrupt count on a collection of zero-byte items retries until someone intervenes** (section 3.3, row 7). Between the heap-derived cap, `max(1, maxMemory / 4 / 8)` items, and `Integer.MAX_VALUE - 8`, Avro raises `SystemLimitException`, which retries because a valid large collection on a small heap raises it too. Such a message blocks its key until someone raises the heap or `org.apache.avro.limits.collectionItems.maxAllocation`, or removes it. No data is lost. Only schemas with an array of zero-byte items are exposed; none of the workspace’s 128 `.avsc` files has an array of `null` or of zero-size `fixed` (checked by script, without following references between files).
15. **Corrupt messages Pulsar drops itself bypass our skip log** (section 3.3, rows 19 to 22). They match the rule’s outcome, and Pulsar logs each one, but our skip log and its fields (key, event type) don’t see them. A payload that won’t decompress on a shared segment may also linger unacknowledged, holding the cursor back, until someone removes it.

## 8. What I couldn’t verify

1. The reconnect duplicates and the hand-over of a leaving consumer’s entries. They come from source and the reviews; the step-6 specification cases will show them.
2. The cost of the double decode and of `toByteArray()`, and v5’s throughput against v4.
3. Per-key order across an automatic split or merge with our processor.
4. A multi-broker cluster with ZooKeeper or Oxia. The probes ran in standalone mode.
5. A broker-side storage error during a schema fetch. Read in source (`UnknownError`, an exception), not probed.
6. The real image conflicts, licence audit and Trivy results.
7. Whether the upstream schema gap is already reported. A search found nothing.
8. That Gradle’s module metadata keeps the v4 implementation runtime-only, as `pulsar-client-v5`’s pom does. Step 6’s compile proves it either way.
9. The raw `ClosedChannelException` or `SSLException` path into the schema fetch (row 14). It comes from source and a review; killing the broker produced the wrapped form instead. The rule retries both, and the Toxiproxy case pins the outcome either way.
10. That a busy refusal lasts as long as the previous owner holds an unacknowledged message, and that `ConsumerAssignException` behaves like `ConsumerBusy` on a shared segment. Both come from source (`drainAndClose`, `subscribeInitialWithRetry`, `reconcile`); the probe covered only the same-name case, and the step-6 specification case of a stuck old consumer will show it.
11. The local black holes on other kernels. Probed with raw sockets on macOS (Darwin 27) and in a Linux container; the fixture’s self-check fails the test anywhere they don’t hold.
12. The review’s `IndexOutOfBoundsException` from the classic decoder. Neither the source reading nor the probe reproduced it; the row is dropped, and one would now be unmatched and retry, loudly.
13. That a message left undecompressed on a shared segment stays unacknowledged and returns on reconnect (section 3.3, row 22). It comes from source; the row-23 test records what actually happens.

## 9. Draft upstream issue (not posted)

**Title:** [Bug][client-v5] Schemas implemented against the v5 `Schema` interface never receive the writer’s schema version, and v5 messages don’t expose it

**Version:** 5.0.2 (client `pulsar-client-v5`, broker `apachepulsar/pulsar:5.0.2`, standalone).

**What happens.**

1. An application implements `org.apache.pulsar.client.api.v5.schema.Schema<T>` and overrides `decode(byte[] bytes, byte[] schemaVersion)` to resolve the writer’s schema against its own, as v4 schemas can through `SchemaInfoProvider`. A message written with an earlier version is decoded with `schemaVersion == null`. For Avro, a v1 record read with a v2 reader schema throws `EOFException`.
2. The application can’t check the version itself: the v5 `Message` has no `schemaVersion()`.
3. `Schema.generic(readerInfo)` resolves writer versions, but when a version is unknown it logs a warning and reads with the reader schema. Same-typed fields in a different order then come back swapped, with no error (`MultiVersionGenericAvroReader.loadReader`, cached for 30 minutes by `AbstractMultiVersionReader`).
4. Distinguishing corrupt payloads from transient schema-fetch failures means matching exception chains: both arrive as `SchemaSerializationException`.

**Why.** `SchemaAdapter.toV4` wraps any schema that isn’t a wrapped v4 schema in `SchemaAdapter.V4SchemaWrapper`, which:

1. returns `supportSchemaVersioning() == false`, so `MessageImpl.getValue()` passes `null` (around line 525);
2. doesn’t forward `setSchemaInfoProvider`, so `PulsarClientImpl.preProcessSchemaBeforeSubscribe` (lines 2150-2193) installs nothing;
3. returns `this` from `clone()`, so a provider couldn’t be held per topic even if it were forwarded.

**Reproduction** (Java, Testcontainers):

```java
OwnAvroSchema v1 = new OwnAvroSchema(V1), v2 = new OwnAvroSchema(V2);   // implement v5 Schema; v2 records the version it gets
admin.scalableTopics().createScalableTopic("topic://public/default/t", 1);
admin.schemas().createSchema("topic://public/default/t", info(V1));
try (var p = client.newProducer(v1).topic("topic://public/default/t").create()) { p.newMessage().value(record(V1, "first")).send(); }
admin.schemas().createSchema("topic://public/default/t", info(V2));   // V2 adds {"name":"colour","type":"string","default":"unknown"}
try (var c = client.newStreamConsumer(v2).topic("topic://public/default/t").subscriptionName("s")
        .subscriptionInitialPosition(SubscriptionInitialPosition.EARLIEST).subscribe()) {
    c.receive(Duration.ofSeconds(30)).value();   // EOFException; v2 saw schemaVersion == null
}
```

For the silent fallback: register `{a:int, b:int}`, produce `{a=1, b=2}`, `deleteSchema`, register `{b:int, a:int}`, and consume with `Schema.generic`. The result is `{"b": 1, "a": 2}`, with only a warning in the log.

**Proposed fix:**

1. Add a versioning hook to the v5 `Schema`, immutable so that cloning per topic is natural, and off by default:
   ```java
   default boolean supportsSchemaVersioning() { return false; }
   default Schema<T> withSchemaHistory(SchemaHistory history) { return this; }
   interface SchemaHistory { CompletableFuture<SchemaInfo> schemaByVersion(byte[] version); CompletableFuture<SchemaInfo> latest(); }
   ```
   `V4SchemaWrapper` would forward `supportSchemaVersioning()` to it, turn `setSchemaInfoProvider(p)` into `v5Schema.withSchemaHistory(adapt(p))`, and return a new wrapper from `clone()`.
2. Add `Optional<byte[]> schemaVersion()` to the v5 `Message`.
3. Make an unknown writer version fail the decode in the generic reader, or let it be configured to.
4. Give payload decoding failures and schema-fetch failures distinct exception types.

## 10. Appendix: the probes’ key checks

```kotlin
// Writer's own schema, then our resolution to the reader's.
val message = consumer.receive(timeout)                                   // newStreamConsumer(Schema.autoConsume())
val decoded = message.value()
when {
    decoded.schemaType() == SchemaType.BYTES -> skip(message, "writer schema not found")   // seen after deleteSchema
    else -> {
        val writer = (decoded.nativeObject() as GenericRecord).schema
        val record = GenericDatumReader<GenericRecord>(writer, reader).read(null, DecoderFactory.get().binaryDecoder(message.data(), null))
    }
}
// Truncated:      SchemaSerializationException <- EOFException
// Bad varint:     SchemaSerializationException <- InvalidNumberEncodingException
// Union index:    SchemaSerializationException <- AvroTypeException
// Broker paused:  SchemaSerializationException <- PulsarClientException$TimeoutException; decodes once resumed
// Broker killed:  SchemaSerializationException <- PulsarClientException <- CompletionException <- AnnotatedConnectException <- ConnectException
// Same consumer name, second live instance: ConsumerBusyException "Exclusive consumer is already connected" after 6,414 ms; the first keeps receiving.
// Schema.generic on a deleted-schema message: {"b": 1, "a": 2}, no error.
// 3 consumers on 1 segment: all active, each key on one consumer, per-key order held.
// Missing topic:// with auto creation off: NotFoundException "Scalable topic not found".
```

## 11. Sources

1. Pulsar 5.0.2 sources jars from Maven Central:
   1. `pulsar-client-api-v5`;
   2. `pulsar-client-v5`: `SchemaAdapter`, `MessageIdV5`, `ScalableStreamConsumer`, `ScalableConsumerClient`, `StreamConsumerBuilderV5`, `QueueConsumerBuilderV5`, `V5ReceiveQueue`, `PulsarClientBuilderV5`, `PulsarClientProviderV5`;
   3. `pulsar-client-original`: `MessageImpl`, `PulsarClientImpl`, `ClientCnx`, `ConnectionPool`, `BinaryProtoLookupService`, `AutoConsumeSchema`, `MultiVersionGenericAvroReader`, `AbstractMultiVersionReader`, `MultiVersionSchemaInfoProvider`, `ConsumerConfigurationData`;
   4. `pulsar-broker`: `SubscriptionCoordinator`, `ConsumerSession`, `ScalableTopicController`, `ScalableTopicService`, `DagWatchSession`, `ServerCnx`;
   5. `pulsar-broker-common`: `ServiceConfiguration`;
   6. `org.apache.avro:avro` 1.12.2: `BinaryDecoder`, `ResolvingDecoder`, `FastReaderBuilder`, `GenericDatumReader`, `GenericData`, `SystemLimitException`, `io.parsing.Symbol`, `util.ByteBufferInputStream`; and Pulsar’s `MessageV5`, `MessageImpl`, `AutoConsumeSchema`, `AbstractStructSchema`, `GenericAvroSchema`, `AbstractMultiVersionReader`, `MultiVersionGenericAvroReader` and `GenericAvroReader`.
2. The `apachepulsar/pulsar:5.0.2` image: `/pulsar/conf/standalone.conf:469`, `/pulsar/conf/broker.conf:906`.
3. The v5 client docs and migration guide: https://pulsar.apache.org/docs/client-libraries/java-v5/ and https://pulsar.apache.org/docs/client-libraries/java-migrate-to-v5/
