# Moving our Pulsar usage onto the v5 client and native scalable topics

> Last updated 29 December 2026, 02:42 GMT. A design for approval; no repository has been changed. The repositories are personal templates: nothing is deployed and no data exists, so there is no migration, no old data and no deprecation cycle. Published APIs change, and every user in the workspace is updated in the same batch. “Probed” means run against `apachepulsar/pulsar:5.0.2` with the 5.0.2 v5 client. “Source” means read in Pulsar 5.0.2’s sources jars.

## The proposal on one page

**What we’d do.**

1. Swissknife’s Pulsar modules are rebuilt on `pulsar-client-v5`, and every topic is a native scalable topic (`topic://…`). The v4 client API leaves production code entirely: the dependency split makes the compiler enforce that.
2. Ordered processing uses the **Stream consumer**, which keeps **each segment in full order, as each partition is today**, on brokers that never share a segment by key (two broker settings, set before any topic is created). Extra instances stand by, unless autoscaling splits a busy segment to give a joining instance one of its own. Avro values are decoded with **the writer’s own schema** (`Schema.autoConsume()`) and resolved to our reader schema by our own code. That split separates corrupt data, which is skipped, from bugs in our code, which retry until fixed.
3. Nothing is deleted or changed unless it’s strictly better or the owner decided it (section 3.14): customisers, defaults, chunking, comparable IDs and the producer name stay as today.
4. **A chunked message is never dropped for being slow.** Pulsar drops a chunked message still incomplete a minute after its first chunk, and a consumer stalled behind a stuck message triggers that on today’s client as well (probed on both). One contained file turns that expiry off and bounds the receive queues. The same file also reads the broker-entry index (section 3.7).
5. Pillar, both services and the examples repository follow in one workspace batch.

**What the probes showed** (section 1):

1. Ordered consumption, schema evolution and skipping exactly the undecodable messages all work on 5.0.2:
   1. truncated bytes, a bad varint, a union index out of range and a missing writer schema are each recognised;
   2. a transient schema-fetch failure, from a paused or a killed broker, is told apart from all of them, and the message decodes once the broker is back.
2. **Per-segment order with standby consumers works** with `scalableTopicEntryBucketBudget=1` and `scalableTopicEntryBucketMaxPerSegment=1`: three consumers on one segment, one active, every message in order, and another takes over in order. Splits keep each segment in order. The budget alone isn’t enough once autoscaling rebuckets.
3. **Chunking works**, a chunked message’s ID is read correctly, and Queue consumers each receive whole chunked messages.
4. **The stall loss is real, and the fix holds.** A consumer stalled 150 seconds lost the chunked message cut mid-dispatch, on v5 and on today’s v4 client alike. With the expiry turned off it lost nothing, including with the receive queue at 10.
5. **The broker-entry index works per segment**, restarting at 0 after a split or merge; v5 exposes it only through a private bridge.
5. **Acknowledgement is cumulative, in receive order, and unconfirmed**, which changes what `acknowledge()` promises.
6. Pulsar’s own reader-schema route, `Schema.generic`, silently misreads a message whose writer schema is gone, so we don’t use it.

**How behaviour changes for callers** (for the release notes):

1. A message that can’t be deserialised is skipped (acknowledged and logged), where today it halts the processor and the service crash-loops (owner decided).
2. Every other failure retries in place, including a handled event type in an unsupported version, which halts today.
3. `acknowledge()` is cumulative (forced by v5’s ordered consumer).
4. A crashed consumer holds its segments for up to 60 seconds (forced by v5).
5. A value whose encoding exceeds L is refused (owner decided). I recommend L = 16 MB, down from the 64 MB discussed, so the worst case fits the services’ memory (decision 3).
6. `SubscriptionType.Shared` becomes a shared consumer over v5’s Queue consumer, and the partition-assignment-aware consumer goes (forced by v5; decision 1).
7. Received messages carry the broker-entry index and publish time when the broker stamps them.
8. A consumer stalled for more than a minute no longer loses the chunked message behind it, as it does today (strictly better).
9. Each segment prefetches 10 messages instead of 1,000, to bound memory (decision 3).

**What it costs.** Eleven changes:

1. Five single swissknife changes.
2. One workspace batch: swissknife’s client swap, pillar and both services, built and verified together and published together.
3. One change for the examples and docs.
4. Last, once decision 1 is taken, one swissknife change deleting the partition-assignment-aware consumer.

Breaking changes land in swissknife’s Pulsar modules and in `messaging-domain` (`Topic`, the producer failure, and the partition-assignment types in the last change). Every user is updated.

**Decisions I’d ask of the owner** (section 4):

1. Accept deleting the partition-assignment-aware consumer, which v5 can’t support. I recommend yes.
2. Post the drafted upstream issue (section 9). I recommend yes.
3. The memory bound: L = 16 MB, 10 messages prefetched per segment, and a 512 MB cap on direct memory in both services. I recommend yes. The 64 MB discussed has a worst case of about 2.1 GB for a topic consumer holding a single segment, most of the services’ heap.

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
| 7 | More Stream consumers than segments, on the default bucket budget (4) | **Probed.** With three consumers on one segment, all were active, each key went to one consumer, and per-key order held. Source: `SubscriptionCoordinator.computeAssignment` fans a segment out by entry bucket (Key_Shared STICKY) once consumers outnumber segments. This is the per-key fallback (section 3.1). |
| 8 | A missing `topic://` | **Probed.** With automatic creation off, producers and Stream consumers get `NotFoundException: Scalable topic not found`. With it on, both silently create the topic. |
| 9 | `scalableTopicsEnabled` | Defaults to `true`, in standalone mode too. When it’s `false`, every v5 call gets a plain `PulsarClientException`, “Broker does not support scalable topics” (probed). There is no type for it (source). |
| 10 | The client readiness signal | **Probed.** A producer on a missing tenant gets `NotFoundException` within 5 ms; a broker that’s down gives a connection error. |
| 11 | Message IDs | **Probed.** A Stream consumer’s ID serialises to 84 bytes on 3 segments. Its first two sections are the segment and Pulsar’s `MessageIdData` protobuf (source: `MessageIdV5.toByteArray`). |
| 12 | Regular `persistent://` topics | A Stream consumer can’t subscribe to one on 5.0.2 (probed). Irrelevant here: the design uses native topics only. |
| 13 | Classpath | `pulsar-client-v5`’s pom puts the v5 API on the compile classpath and the v4 implementation on the runtime classpath only. The shaded artifact relocates Avro, so it can’t be used (source). |
| 14 | A connection dropped during the first schema fetch on `autoConsume()` | **Probed** by killing the broker (connection refused). After 9 ms: `SchemaSerializationException` ← `PulsarClientException` ← `CompletionException` ← netty `AnnotatedConnectException` ← `java.net.ConnectException`. A client exception is in the chain, so it retries. Source shows another path with no client exception: a `ClosedChannelException` or an `SSLException` raised mid-handshake (`ClientCnx.completeConnect` and `completeAuthChallenge`) passes unchanged through `ConnectionPool` and `BinaryProtoLookupService.getSchema`. That’s why the skip rule allows only the decoder’s own exceptions, by exact class (section 3.3). |
| 15 | What makes a Stream consumer’s subscribe fail with `ConsumerBusy` or `ConsumerAssignException`? | **Source plus probe.** Source: each segment a Stream consumer holds is an Exclusive subscription on the segment topic, or a Key_Shared STICKY range on a shared segment. A previous owner refuses a newcomer with `ConsumerBusy` while it holds the segment, and with `ConsumerAssignException` while its ranges overlap. `ScalableStreamConsumer.subscribeInitialWithRetry` and `reconcile` retry both until the operation timeout. A connected owner releases a segment only once its application has acknowledged everything it was handed (`ScalableStreamConsumer.drainAndClose`: “Deliberately unbounded … a stalled application stalls the release”), so a busy refusal lasts as long as the owner holds a message, however long that is. Also source: the coordinator treats a known name as a reconnect and moves the session to the newcomer (`SubscriptionCoordinator.registerConsumer`, `ConsumerSession.attach`). Probe: a second live consumer with the **same name** failed after 6,414 ms with `ConsumerBusyException`, “Exclusive consumer is already connected”, and the first went on receiving every message. The probe shows only that the second stays busy; the session move is read in source. |
| 16 | One segment in full order, with consumers standing by | **Probed** with `scalableTopicEntryBucketBudget=1` and `scalableTopicEntryBucketMaxPerSegment=1`, autoscaling off: three consumers on a one-segment topic, 60 keyed and keyless messages interleaved. Exactly one consumer received all 60, in order; the others received nothing. Stopping it gracefully, another received the next 60, in order, nothing lost or doubled. With autoscaling on and the same two settings, the same: one active consumer, in order. |
| 17 | The bucket budget alone, with autoscaling on | **Probed** with the budget at 1, the per-segment maximum at its default and autoscaling on: the controller rebucketed the segment as the three consumers joined (the layout shows the segment sealed and a successor), and all three received a share, each in order but not the whole. So both settings are needed while autoscaling is on. |
| 18 | A split mid-stream, with both settings and autoscaling on | **Probed:** 30 messages, a split, 60 more, three consumers. The parent’s 30 went to one consumer, in order, before either child’s; each child went to one consumer, in order; the third consumer stayed idle; every key stayed in order. Keyless messages lost their relative order across the two children, as across partitions today. |
| 19 | Chunking, with the client’s uncompressed limit at 64 MB | **Probed** with batching off, chunking on (5 MB chunks) and ZLIB. Values of 20, 64 and 70 MB that don’t compress arrived intact, in 5, 13 and 15 chunks: the consumer’s limit is per chunk times the chunk count, so it doesn’t bound a chunked value. A 100 MB value of zeros compressed into one chunk and was left undelivered (“Failed to decompress message, skipping it and leaving it unacknowledged”); after acknowledging the next message and reopening, it didn’t come back. With batching on, chunking doesn’t apply at all (`ProducerImpl:657`): every value above 5 MB was refused. A chunked message’s ID carries the last chunk at the top and the first in field 7. |
| 20 | The broker-entry index on scalable topics | **Probed** with both PIP-70 interceptors and `exposingBrokerEntryMetadataToClientEnabled=true`, read through `V5Interop.v4Message`: segment 0 counted 0 to 5; after a split its children each counted from 0; after a merge the child counted from 0; a 3-chunk message advanced the index by 3. The broker publish time was present and differed from the producer’s. The admin route can’t check stamping instead: `examineMessage` on a `segment://` topic answers HTTP 404 in 5.0.2 (probed), so the stamping test reads through a consumer (section 3.13). |
| 21 | What Avro 1.12.2 throws for malformed data, fast reader on and off | **Probed** against the Avro 1.12.2 jar with Pulsar’s input stream. Both modes throw the same classes: `EOFException` (truncated input, a length or count past the end), `InvalidNumberEncodingException` (overlong varints), `AvroTypeException` (union and enum index out of range, rethrown by `GenericDatumReader:301` on the classic path), plain `AvroRuntimeException` (negative lengths, invalid block counts), `SystemLimitException` (10⁸ `null` items on a 512 MB heap, over its cap of 16,777,216), a raw `UnsupportedOperationException` from `SystemLimitException` (lengths and counts of 2³¹ or more), and a raw `StackOverflowError` (a recursive schema 2,000,000 levels deep). Invalid UTF-8 decodes with replacement characters. **No input produced an `IndexOutOfBoundsException` in either mode.** |
| 22 | Does a stalled consumer lose a chunked message? | **Yes, on v5 and on today’s client; not with the expiry off.** The setup was “first”, 1,600 small messages, four chunked values of 300 chunks (10 KB each), then “last”, on one segment. The consumer took “first” and stopped receiving for 150 seconds. Dispatch stopped mid-chunks with the broker’s permits for the consumer at 0. Source explains why: an intermediate chunk returns its permit locally, and permits are sent back only at half the 1,000-message queue (`ConsumerImpl:2364-2376`), which no stalled consumer reaches. The expiry check runs every minute, so a partial message goes within one to two minutes. Results: <br>1. Default expiry: everything else arrived, and value 2 of 4 was **lost**. Its received chunks were acknowledged on expiry, and the rest were dropped as orphans.<br>2. Today’s path, the v4 client with Failover, batching off and chunking on, laid out to stop at the same point: the same loss.<br>3. Expiry off (`expireTimeOfIncompleteChunkedMessageMillis=0`, set on the builder’s configuration, which every segment consumer clones, `ScalableStreamConsumer:949`): all four arrived, nothing lost.<br>4. Expiry off with the receive queue at 10: all four arrived. |
| 23 | Do a chunked message’s chunks all reach one Queue consumer? | **Yes, probed and in source.** Two Queue consumers on one subscription received 20 chunked 1 MB values (64 KB chunks) with small messages between them, and each value arrived whole on exactly one consumer, 20 of 20. Source: the broker’s Shared dispatcher keeps a map from each chunked message’s UUID to the consumer its first chunk went to (`SharedConsumerAssignor:42-46`), and drops a consumer’s mappings when it leaves (`:143-148`). |
| 24 | What happens to buffered values beyond a capped direct memory? | **Probed** in a test JVM with `-XX:MaxDirectMemorySize=64m`. A stalled consumer buffered 30 incompressible 8 MB values, 240 MB in all. Netty’s direct memory stayed at 8.6 MB, the heap held the rest (411 MB in use), and all 30 arrived intact and in order. Source: Pulsar’s client allocator falls back to heap when direct memory runs out (`PulsarByteBufAllocator:154-155`, `FallbackToHeap` by default). So the cap doesn’t fail messages: what counts is heap and direct together. Re-run with `-Dpulsar.allocator.pooled=false`: Pulsar’s direct memory stayed at 0.26 MB, and all 30 arrived intact (section 8, item 20). |
| 25 | Is a chunked message mid-reassembly lost when a segment changes hands? | **Yes on v5, which acknowledges cumulatively; no on today’s client.** Two producers wrote to one segment: one sent small messages, and the other sent a chunked value of 300 chunks in the middle, so small messages landed between its chunks. A first pass learned the layout from the IDs. Then consumer c1 acknowledged a small message lying between the chunked value’s first and last chunks and closed; c2 took the segment over and drained it.<br>1. v5 Stream consumer, `acknowledgeCumulative` on that message: c2 received every small message and **not the chunked value**. The cumulative acknowledgement covered its early chunks, and c2 dropped the rest as orphans.<br>2. Today’s path, v4 with Failover and each message acknowledged individually (`PulsarReceivedMessage.kt:24`), with 95 small messages between the chunks: c2 received the chunked value whole. |
| 26 | A producer killed mid-chunked-send, with the expiry off | **Probed**: a child JVM started a 40 MB chunked send and was killed after 5.2 MB of it was stored. Then 20 more messages followed from another producer.<br>1. Stream consumer, segment held whole: it received all 20, and its cumulative acknowledgement left a backlog of 0. After a split it received all 20 messages sent to the children.<br>2. Queue consumer: it received all 20 and acknowledged each, leaving a **backlog of 508**: the abandoned chunks, never acknowledged. A new Queue consumer received nothing and the backlog stayed 508. After a split it still received all 20 messages sent to the children: the wait for parents to drain applies to Stream consumers only (`SubscriptionCoordinator` and `SegmentDrainChecker`). |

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
| Producer adapter and defaults | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarMessageProducer.kt:17-39, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/configuration/DefaultPulsarProducerCustomization.kt:7-14, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarProducerExtensions.kt:10-16 | A v5 producer whose customiser and defaults carry over (section 3.10), refusing values above L. It throws `MessagePublishingFailed` (section 3.10). |
| Consumer adapter, Failover defaults, `startPaused`, ack receipts | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarMessageConsumer.kt:15-40, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/configuration/DefaultPulsarConsumerCustomization.kt:8-16, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarClientExtensions.kt:7-11 | A Stream consumer per topic (section 3.2), its customiser over the v5 builder (section 3.10). |
| Received message | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/PulsarReceivedMessage.kt:13-34 | The topic is the one subscribed to; acknowledgement is cumulative (section 3.1). |
| Partition-assignment-aware consumer | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPartitionChangeAwareMessageConsumer.kt:15-56 | Deleted, with its domain types: v5 can’t observe assignment changes (sections 3.11 and 3.14). |
| ID codec, `PulsarMessageId`, context properties | S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/MessageIdStringSerde.kt:13-21, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/PulsarMessageId.kt:7-23, S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/MessageContextPropertiesSerde.kt:7-24 | Our own versioned codec (section 3.5). |
| Avro schema decoding by writer version | S/pulsar/avro/serialization/src/main/kotlin/sollecitom/libs/swissknife/pulsar/avro/serialization/PulsarSchemas.kt:19-73 | A producer `Schema`, plus `autoConsume()` with our own resolution (section 3.4). |
| JSON schema as `STRING` | S/pulsar/json/serialization/src/main/kotlin/sollecitom/libs/swissknife/pulsar/json/serialization/PulsarSchemas.kt:9-24 | A producer `Schema`; consumers read `Schema.string()` and parse it themselves. |
| Avro and JSON factories | S/pulsar/avro/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/avro/utils/AvroPulsarClientUtils.kt:19-25, S/pulsar/json/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/json/utils/JsonPulsarClientUtils.kt:19-25 | The v5 client, with customisers over the v5 builders and `PulsarStreamConsumerOptions` for the decode retry. |
| Test utilities | S/pulsar/test/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/test/utils/PulsarContainerExtensions.kt:16-46, S/pulsar/messaging/test/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaing/test/utils/ (four files) | `client()` returns the v5 client. `admin()` and the admin helpers are exposed as `api`. The `messaing` package typo is fixed. |
| `Topic`, `TenantAgnosticTopic`, their test factories | S/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/topic/Topic.kt:6-104, S/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/topic/TenantAgnosticTopic.kt:7-64, S/messaging/test/utils/src/main/kotlin/sollecitom/libs/swissknife/messaging/test/utils/topic/TopicTestFactory.kt:10-13, S/messaging/test/utils/src/main/kotlin/sollecitom/libs/swissknife/messaging/test/utils/message/MessagingTestSpecification.kt:55 | A topic kind replaces `persistent: Boolean` (section 3.6). |
| `Message.Id` (topic, partition, `Comparable`); `ReceivedMessage` (`Comparable`, `producerName`) | S/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/message/Message.kt:17-24, S/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/message/ReceivedMessage.kt:23-32 | Kept (sections 3.5 and 3.11). |
| pillar’s factories | P/messaging/pulsar/avro/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/avro/AvroPulsarClientUtils.kt:14 and :16, P/messaging/pulsar/json/src/main/kotlin/sollecitom/libs/pillar/messaging/pulsar/json/JsonPulsarClientUtils.kt:14 and :16 | The v5 client, with customisers over the v5 builders; their `{ this }` default keeps Pulsar’s defaults, as today. |
| pillar’s processor | P/messaging/implementation/src/main/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessor.kt:42-63 and :67-86, P/messaging/implementation/src/main/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/UndecodableMessageException.kt:5 | It loses its halting decode path; everything that reaches it retries in place (section 3.3). |
| Services | The client at M/service/starter/src/main/kotlin/sollecitom/services/modulith_example/service/starter/Service.kt:53 and E/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt:58; module factories (modulith: account-event-processor :22/:51, deposit-event-endpoint :21/:46, payment-command-endpoint :31/:75; element: compliance-plan-outputs-manager :36/:100, compliance-plans-viewer :33/:93, http-event-bridge :29/:65); connectors and publishers in M/shared/account/messaging/adapters and E/shared/compliance/plan/messaging/adapters; topic constants at M/shared/account/messaging/converter/src/main/kotlin/sollecitom/services/modulith_example/shared/account/messaing/converter/AccountEventTopicAndSerde.kt:11, E/shared/compliance/plan/messaging/converter/src/main/kotlin/sollecitom/services/example/shared/compliance_plan/messaging/converter/CompliancePlanTopicAndSerde.kt:11 and E/modules/http-event-bridge/adapters/driven/email-notifier/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driven/email_notifier/pulsar/messaging/CompliancePlanTopicAndSerde.kt:10; test specifications at M/service/test/specification/src/main/kotlin/sollecitom/services/modulith_example/service/test/specification/ServiceTestSpecification.kt:23 and :36-39 and E/service/test/specification/src/main/kotlin/sollecitom/services/example/service/test/specification/ServiceTestSpecification.kt:51-60 | The v5 `PulsarClient` type; `topic://`; customiser parameters typed on the v5 builders; consumers added to each service’s readiness set; initial segments in place of partitions. |
| Catches the v4 `PulsarClientException` | E/modules/http-event-bridge/adapters/driven/email-notifier/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driven/email_notifier/pulsar/PulsarCompliancePlanLifecycleNotifier.kt:9 and :28 | Catches `MessagePublishingFailed`. |
| A hand-rolled “is Pulsar up” check | E/service/test/in-process/src/test/kotlin/sollecitom/services/example/service/test/in_process/LocalExampleServiceStarter.kt:28 and :72-78 | swissknife’s readiness check. |
| Examples | /Users/msollecito/coding/workspace/examples/modules/pulsar/messaging/src/test/kotlin/sollecitom/examples/pulsar/messaging/PulsarMessagingTests.kt:46-47, :65-68 and :166 | Follow the swissknife API. |

## 3. The design

### 3.1 Consumer types and what we promise

1. **Each use and its consumer type.**
   1. pillar’s processor and every service consumer use a **Stream** consumer, the ordered one.
   2. A **Queue** consumer, v5’s unordered work-sharing type, backs a shared consumer for callers that choose one, as today’s customiser lets them choose `SubscriptionType.Shared` (section 3.14). Checkpoint (replay with externally kept positions) has no user, and no capability today maps to it.
2. **Order is per segment, as it is per partition today.** Today one consumer holds each partition (Failover) and gets it in full order, with other instances standing by. On v5 the same holds per segment when the broker never fans a segment out by key:
   1. The broker’s `scalableTopicEntryBucketBudget` is 1, so a new segment has one entry bucket, and `scalableTopicEntryBucketMaxPerSegment` is 1, so the controller’s automatic rebucketing can’t add buckets later (`AutoScalePolicyEvaluator`: the target is capped at the maximum, and the decision is `Blocked("max_entry_buckets")`). A segment with one bucket gets exactly one owner, subscribed Exclusive (`SubscriptionCoordinator.computeAssignment`).
   2. **What consumers beyond the segment count do depends on autoscaling.** With it off, they stand by until the group or the layout changes. With it on, a joining consumer can split a segment instead (`AutoScalePolicyEvaluator.tryConsumerScale`, `:162-196`). That happens once consumers outnumber segments, the busiest segment takes at least `splitVsRebucketMinMsgRateInThreshold` messages a second (1,000 by default), the topic is below its segment cap (64 by default), and no split ran in the last 60 seconds. The joining consumer then gets a child segment of its own. Order still holds per segment and per key, as after any split (row 18). Below that rate, extra consumers stand by.
   3. **Both settings apply only to segments created after they’re set.** A segment’s bucket count is fixed when it’s created (`ScalableTopicController:2942-2944`), and a split gives each child half its parent’s, at least 1 (`SegmentLayout:181-182`). A topic created on the default budget keeps four buckets per segment, and its children keep two, so it stays shared by key. A manual `rebucketSegment` above the per-segment maximum is refused (`ScalableTopicController:1373-1377`), so with both settings at 1 an operator can’t share a segment by key by mistake. Raising the maximum would allow it again.
   4. **Probed** (rows 16 to 18), with autoscaling off and below that rate: three consumers on a one-segment topic, keyed and keyless messages interleaved. Exactly one consumer was active and received all 60 messages in order. Stopping it, another took over and received the next 60 in order, nothing lost or doubled.
   5. **The budget alone isn’t enough** when autoscaling is on: with the per-segment maximum at its default (1,024), the controller rebucketed the segment as consumers joined, and all three consumers received a share (row 17).
   6. **Splits and merges keep per-segment order**, so autoscaling can stay on. A split’s children wait until the parent is drained, and each child is one segment with one owner, in full order; probed with a split mid-stream (row 18). Order across children holds per key, as across partitions today, but not for keyless messages, which spread across the children as they spread across partitions today. A merge’s child waits for both parents. What autoscaling changes is the segment count, which today’s partition count kept fixed; a deployment that wants a fixed count keeps autoscaling off.
   7. **Per-key order is the fallback**, on a broker without those two settings or on a topic created before they were set: once consumers outnumber segments, a segment is shared by key bucket, and order holds only per key (row 7). The client can’t see a segment’s bucket count, so swissknife’s README states the two settings as a requirement for operators, and the test container sets them (section 3.12).
   8. `MessageConsumer`’s and pillar’s docs say “ordered per segment, at least once; per key only on a broker that shares segments by key”.
3. **Acknowledgement is in receive order.** `ReceivedMessage.acknowledge()` covers this message and everything this topic’s consumer delivered before it, across segments.
   1. That’s v5’s position vector: each message carries the latest delivered position of every segment (source: `ScalableStreamConsumer.acknowledgeCumulative`).
   2. So a caller acknowledges a message only once it’s done with every earlier one from that topic. pillar’s processor already works this way: handle, acknowledge, receive. The adapter’s own skips never depend on how callers behave (section 3.2, item 2).
   3. It returns once the acknowledgement is queued, flushed at once (`acknowledgmentGroupTime(ZERO)`), with no receipt.
   4. The docs of `ReceivedMessage` and `MessageConsumer` state all of this (api-and-sdk-design rule 4).
4. **Specification cases** in the consumer specification every adapter runs, against a broker with the two settings:
   1. More consumers than segments, with autoscaling off: one consumer per segment receives it in full order, keyed and keyless messages alike, and the others stay idle; stopping the active one, another continues in order.
   2. A split mid-stream: the parent is drained before its children, each child in full order.
   3. Acknowledge the third of five, reopen: the fourth comes next.
   4. Message n’s handler fails, n+1 is corrupt, restart: n is redelivered (section 3.2).
   5. Interleaved topics, close, reopen: nothing skipped.
   6. Receive two messages without acknowledging them, the third is corrupt, restart: both earlier messages are redelivered (section 3.2, item 2).
   7. The fallback, against a broker with the default bucket budget: three consumers on one segment, one leaves mid-stream: each key in order on one consumer, nothing lost and nothing doubled (section 3.2).
   8. A stall doesn’t lose a chunked message: a message whose handler keeps failing for more than two minutes, with chunked messages of many chunks behind it, then succeeds. Every chunked message arrives whole and in order, and none is lost (row 22 of section 1; section 3.3, row 24). It runs for the Stream consumer and for the shared consumer.
   9. A hand-over doesn’t lose a chunked message: two producers interleave on one segment, the consumer acknowledges a message lying between a chunked value’s first and last chunks, stops, and a second consumer takes over. Every message arrives, the chunked value included (row 25 of section 1; section 3.2, item 7).
   10. A producer killed mid-chunked-send, from a child process, with the abandonment window shortened. For the Stream consumer: later messages are handed over; acknowledgements stay behind the abandoned message until the window passes; then the segment’s backlog reaches 0, the health detail clears, and after a split the children are consumed. For the shared consumer it pins the consequence: later messages flow, the backlog stays at the abandoned chunk count across reconnects, the health detail names the message, and after a split the children are still consumed (row 26 of section 1).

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
   2. The adapter keeps, per segment, a bounded set of the IDs it has handed over this session (the last 2,000, many times what the receive queues can hold: 10 per segment and 10 in v5’s buffer, item 4). It drops a delivery only if its exact ID is in the set.
   3. A watermark (“drop anything at or before the last position handed over”) would lose data, in two ways:
      1. On a shared segment, a leaving consumer’s unacknowledged entries move to another consumer at positions older than what that consumer has handed over. A watermark would drop them, and the next acknowledgement would cover them (`ackSegmentUpTo` acknowledges tracked IDs at or before its position).
      2. A cursor rewind would be swallowed the same way.
   4. An exact repeat older than the set’s window is handed over again. That’s at-least-once, as today.
   5. The number of segments tracked is bounded too, because splits keep adding segments over a consumer’s life. The adapter keeps at most 64 segments’ sets and evicts the one that delivered least recently, which caps a topic consumer at 128,000 IDs, a few megabytes. An evicted segment’s repeats are handed over again, which is still at-least-once. A consumer holding more than 64 active segments loses dedup, never data. A specification case delivers from 65 segments and checks that the bound holds.
4. **Chunk expiry off and a receive queue of 10, through one contained file.** `StreamConsumerBuilder` has neither setting in 5.0.2. The adapter sets both on the builder’s configuration through the Pulsar-internals file (section 3.7, item 5). Every segment consumer clones that configuration (`ScalableStreamConsumer:949`), and v5’s own buffer is sized from it (`:250-252`).
   1. `expireTimeOfIncompleteChunkedMessageMillis = 0`, so a chunked message stalled mid-dispatch waits for its remaining chunks instead of being dropped after a minute (row 22 of section 1; section 3.3, row 24).
   2. `receiverQueueSize = 10`, down from 1,000 (`ConsumerConfigurationData:134`), so the memory a topic consumer can hold has a bound (section 3.3, the size bound; decision 3). It bounds both each segment’s queue and v5’s buffer. With the expiry off, chunks keep flowing at this size (probed, row 22). What it costs in throughput is measured in step 6.
   3. Neither is a caller option: no caller needs one, and the bound depends on both.
   4. **Both fail closed.** After setting them, the adapter reads both back from the same configuration object. If either can’t be set, or reads back different, including through a `LinkageError`, the consumer refuses to start and readiness fails, naming the cause: “the Pulsar client in use doesn’t support the settings this consumer needs to avoid losing chunked messages: `<cause>`”. Pulsar’s defaults are exactly what lost a message in row 22 and leave memory unbounded, so running on them is never a fallback. A service whose resolved Pulsar version differs from swissknife’s fails there, and the no-broker contract test catches it at build time (section 3.7, item 5.5).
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
7. **Acknowledgement never passes an incomplete chunked message.**
   1. **The loss.** A cumulative acknowledgement covers every position before it, including the early chunks of a chunked message still being reassembled. When the segment then changes hands (a rolling deploy, a restart, autoscaling), the new owner starts after the acknowledged position, receives the remaining chunks without the first, and drops them as orphans. Probed (row 26 of section 1): lost on v5, kept on today’s client, which acknowledges each message on its own. It needs two producers writing to one segment at once, which happens whenever several instances publish, and a chunked value. This design introduces it, so the design fixes it.
   2. **The rule.** On each segment held whole, the adapter never acknowledges past the first chunk of the oldest incomplete chunked message there. When `acknowledge()` runs, it acknowledges the latest message handed over before the first message, from any segment with an incomplete chunked message, that lies past that message’s first chunk. Because v5’s acknowledgement is a position vector across segments, holding back one segment holds back the others too. That costs only redelivery, never loss. Once the message completes and is handed over, or is judged abandoned (item 7.4), the next `acknowledge()` catches up. Segments shared by key need nothing: there v5 acknowledges only the IDs it handed over, so undelivered chunks stay unacknowledged and the next owner receives them.
   3. **Where the state comes from.** v5 doesn’t expose incomplete chunked messages. The internals file reads them from each segment consumer: `ScalableStreamConsumer.segmentConsumers`, then each `ConsumerImpl`’s `chunkedMessagesMap` and its entries’ received chunk IDs and progress (`ConsumerImpl:249`, `ChunkedMessageCtx`, `:3781-3787`). It reads under the consumer’s own `chunkedMessageLock`, because a context is recycled once its message completes. Entries of one segment are processed in order on one connection, so when a later message from that segment is handed over, its preceding first chunk has already been recorded. If any of this can’t be read, the consumer refuses to start (section 3.7, item 5.4).
   4. **Abandoned messages don’t hold acknowledgements forever.** A producer that dies mid-send leaves a message that can never complete. Holding acknowledgements behind it forever would replay everything after it on every restart and stop a split’s children, which wait for the parent to drain. So a message counts as abandoned once the consumer has been handed a message from that segment, positioned after the abandoned message’s newest chunk, published more than the abandonment window later than the first message handed after that chunk. The window is 10 minutes by default. The adapter uses the broker’s publish time when the broker stamps entries (section 3.13), otherwise the producer’s.
      1. **Why that’s safe.** A producer writes a message’s next chunk within its send timeout (30 seconds by default, `ProducerConfigurationData:76`), or its send fails and the caller’s retry publishes the value whole. Dispatch follows the log order, so a next chunk that exists arrives before anything published long after it. A consumer that is stalled, or that handles messages slowly, gets no false verdict: the rule compares publish times, not the consumer’s own speed.
      2. **What it requires.** Producers’ send timeouts stay well below the window, and producers’ clocks stay within minutes of each other when the broker doesn’t stamp times. swissknife’s README states both. A customiser that sets an unbounded send timeout breaks the first.
      3. **The window is a client setting**, `<root>.consumer.chunk.abandonment.window` (a duration with units, `10m` by default), for the same reasons as the hand-over limit (section 3.8): it follows the producers’ send timeouts, which the consumer can’t read, and tests shorten it.
      4. Once abandoned, the message no longer holds acknowledgements, so the next cumulative acknowledgement covers its chunks. Pulsar keeps its partial buffer until ten newer incomplete messages push it out or the consumer restarts (section 3.3, rows 24, 25 and 27).
   5. **Specification case** (section 3.1, case 9): two producers interleave on one segment, the consumer acknowledges a message between a chunked value’s chunks, and a second consumer takes over. Every message arrives, the chunked value included.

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

   **Outcomes that never reach `value()`.** `ConsumerImpl` handles these before a message is delivered, so our classifier never sees them. They’re re-checked with chunking on, as our producers send (section 3.10): a chunked message is one entry per chunk, reassembled by the consumer, then decompressed as a whole.

   | # | What happens | Where | Outcome | Under the rule |
   |---|---|---|---|---|
   | 19 | Checksum mismatch | `ConsumerImpl:1699`, `:1709` | Discarded: Pulsar acknowledges it individually with a validation error (`discardCorruptedMessage`) and logs “Discarding corrupted message”. For one chunk of a chunked message, the rest of that message then arrives out of order and is discarded too (row 26) | Matches skip (corrupt), but **bypasses our skip log** |
   | 20 | A batch that can’t be read | `ConsumerImpl:1666`, `:2247` | Discarded, the same way | Matches skip, and bypasses our skip log. Our producers don’t batch: chunking works only with batching off (`ProducerImpl:657`) |
   | 21 | An entry larger than the broker’s `maxMessageSize` | `ConsumerImpl:2617` | Discarded, the same way. With chunking on this is per chunk: each chunk is at most `maxMessageSize` | Matches skip only while the broker’s `maxMessageSize` stays the same: the payload is corrupt, **or was written under a larger broker limit** that has since been lowered, in which case a valid message is discarded. Bypasses our skip log either way. The broker’s limit is never lowered for a topic in use |
   | 22 | A compressed payload that won’t decompress | `ConsumerImpl:2620-2645`, after reassembly | Not delivered, not acknowledged, permits returned. On a segment this consumer holds whole, our next cumulative acknowledgement covers it (probed: it didn’t come back after a reopen, row 19 of section 1). On a shared segment v5 acknowledges only the IDs it tracked, so it stays unacknowledged and comes back on reconnect | Matches skip (corrupt), and bypasses our skip log |
   | 23 | A payload whose uncompressed size exceeds the consumer’s limit | `ConsumerImpl:2620-2645`. The limit is `max(maxMessageUncompressedSize, maxMessageSize)` times the number of chunks (`effectiveMaxMessageUncompressedSize`), so it binds a message in few chunks that compresses well | As row 22 | An environment problem, so it must not be passed over silently. **Closed by construction** for our producers: see the size bound below |
   | 24 | A chunked message still incomplete 60 seconds after its first chunk | `ConsumerImpl:3834-3874` (`expireTimeOfIncompleteChunkedMessageMillis`, one minute by default; v5’s builders can’t set it) | With Pulsar’s default, its received chunks are **acknowledged** and dropped (`removeChunkMessage(…, true, …)`), and its later chunks are dropped as orphans (row 26). **We turn the expiry off** (section 3.2, item 4), so it waits for its remaining chunks | Not corrupt, so the rule says don’t pass it over. With the default, a consumer stalled behind a stuck message loses a valid chunked message, on today’s client too (probed, row 22 of section 1); with the expiry off nothing is lost. The cost is a message its producer abandoned mid-send, which can never complete. Pulsar holds it, using one of the ten slots of row 25, until pushed out or the consumer restarts. **Stream consumer, segment held whole:** acknowledgements stay behind it until the abandonment window passes, then cover its chunks, so the backlog drains and a split’s children are assigned (section 3.2, item 7.4). **Queue consumer, and a Stream consumer on a segment shared by key:** its chunks are never acknowledged. They come back on every reconnect, take a slot again, and keep the backlog above zero (probed: 508 abandoned chunks stayed across a reconnect, row 26 of section 1). On a shared Stream segment that blocks a split’s children for that subscription, because they wait for the parent to drain (`SegmentDrainChecker`). Queue consumers aren’t gated that way: they went on consuming the children (probed). The health detail names any incomplete message older than the abandonment window, and the README gives the operator procedure (section 3.12, item 1.3) |
   | 25 | More than 10 chunked messages incomplete at once on one segment consumer | `ConsumerImpl:3821-3831` (`maxPendingChunkedMessage`, 10; `autoAckOldestChunkedMessageOnQueueFull`, false; neither settable through v5’s builders, and we leave both at their defaults) | The oldest is dropped and left unacknowledged, then covered by our next cumulative acknowledgement on a segment held whole | An environment problem passed over silently. It needs more than ten producers interleaving chunked messages on one segment at once, which nothing in the workspace comes near. With the expiry off, an abandoned partial message also counts towards the ten until pushed out. Raising the limit would raise the memory bound by L for each extra slot |
   | 26 | A duplicate or out-of-order chunk | `ConsumerImpl:1895-2070` (`processMessageChunk`) | A duplicate is acknowledged and dropped; an out-of-order chunk drops its message’s partial state, acknowledged if older than the expiry, otherwise left for redelivery | A duplicate is harmless. An out-of-order chunk follows a lost or corrupt one (rows 19 and 21) |
   | 27 | A first chunk declaring a huge total size | `ConsumerImpl:1995-1996` allocates a buffer of the first chunk’s `totalChunkMsgSize` at once, unchecked against any limit, up to about 2 GB | The allocation happens before any check. Past the direct-memory cap Pulsar’s allocator falls back to heap (row 24 of section 1), so a large enough claim can exhaust the heap | Only a corrupt or hostile producer declares more than it sends: our producers’ messages are at most L. With the expiry off, such a message never completes. Pulsar holds it, with its buffer, until ten newer incomplete messages push it out or the consumer restarts, and on a shared segment it comes back after each reconnect. The health detail names it once it’s older than the abandonment window. Contained by topic authorisation, and asked upstream: check the declared size against the consumer’s limit before allocating (section 9, item 8) |

   **The size bound that closes row 23: anything our producers write, our consumers can read.** One internal constant, L, bounds a value both ways. I recommend L = 16 MB (16,777,216 bytes), from the memory budget in item 5 (decision 3):
   1. Our clients set `maxMessageUncompressedSize` to L (`PulsarClientBuilder.maxMessageUncompressedSize`), a fixed value independent of the JVM’s memory. Pulsar raises it to the broker’s `maxMessageSize` when that’s larger, and multiplies it by the number of chunks, so a consumer accepts at least L for any message.
   2. Our producer’s `Schema.encode` refuses an encoded value larger than L, which the producer reports as `MessagePublishingFailed` with `NotPublished` (section 3.10).
   3. So every message our producers send fits every consumer’s limit, whatever its memory, and row 23 can’t arise from them.
   4. **What L is:** a limit on the **uncompressed** value. The broker limits each chunk’s compressed size, and chunking lets a message span many chunks, so without L nothing bounded a value; a 100 MB value of zeros compresses into one chunk and is left undelivered by a consumer on a 64 MB limit (probed, row 19 of section 1). Refusing above L is new, and the owner asked for it: until now nothing stopped a producer writing what consumers couldn’t read.
   5. **Why 12 MB: what a topic consumer can hold, against a stated budget.**
      1. **Received payloads, per segment held:** its queue of Q = 10 values (section 3.2, item 4); up to P = 10 partial chunked messages, each a buffer of its declared size, at most L from our producers (rows 25 and 27); and one message being reassembled and decompressed, compressed and decompressed at once, 2L. That’s (Q + P + 2)·L = 22L.
      2. **Received payloads, per topic consumer:** v5’s own buffer, which holds its queue size plus one in-flight message per segment receive loop (`V5ReceiveQueue:49-51`), so Q + S; and the payload of the message handed to the caller, 1. So payloads total (11 + 23S)·L.
      3. **Decoded copies of the handed message, on the heap:** `data()`’s copy (L), Pulsar’s `autoConsume()` record in the writer’s schema, our own decode of `message.data()` into the reader’s schema, and the domain value. Each decoded form can take 2L or more: Avro strings become UTF-16 `String`s, and a JSON value becomes a `String` and then a `JSONObject` tree, which can be several times larger. Counting 2L each, that’s at least 7L more.
      4. **A held skip keeps only the message’s ID**, never the message (section 3.2, item 2), so held skips add nothing here.
      5. **So a topic consumer holding S segments holds at least (18 + 23S)·L at the worst case**: 41L for one segment, 64L for two. That needs every buffered message near L at once and ten producers interleaving chunked messages; the services’ events are a few kilobytes. With Pulsar’s default queue of 1,000 the payloads alone are (1,001 + 1,013S)·L, which no budget covers. That’s why the queue drops to 10.
      6. **Heap and direct memory both count.** Past the direct-memory cap, Pulsar’s client allocator falls back to heap (row 24 of section 1). Netty’s direct-memory counter is shared, though: r2dbc’s reactor-netty and Jetty draw on the same cap, and neither falls back to heap. So once Pulsar’s payloads fill the cap, their allocations fail until Pulsar releases memory.
      7. **The budget.** element-service’s container has 4,096 MB (/Users/msollecito/coding/workspace/element-service-example/content/chart/values.yaml:91-94), and its heap is 70% of it, 2,867 MB. No direct-memory cap is set today, so direct memory defaults to the heap’s size, far more than the 1.2 GB the container has left: a large enough burst gets the container killed. Both services add `-XX:MaxDirectMemorySize=512m` to their Jib `jvmFlags`, beside `MaxRAMPercentage` (/Users/msollecito/coding/workspace/element-service-example/content/service/starter/build.gradle.kts:57-64 and /Users/msollecito/coding/workspace/modulith-example/content/service/starter/build.gradle.kts:55-62). Heap plus direct memory is then 3,379 MB, leaving 717 MB for metaspace, code cache, thread stacks and the collector. modulith-example declares no container limit at all (it has no chart), so the same flags are all that bound it. The budget for one topic consumer’s worst case is 1 GB: the 512 MB direct cap plus about a sixth of the heap.
      8. **The worst case for each L,** for a topic consumer holding one or two segments, with the payloads’ share in brackets:

         | L | One segment, 41L (payloads 34L) | Two segments, 64L (payloads 57L) |
         |---|---|---|
         | 4 MB | 164 MB (136 MB) | 256 MB (228 MB) |
         | 8 MB | 328 MB (272 MB) | 512 MB (456 MB) |
         | 12 MB | 492 MB (408 MB) | 768 MB (684 MB) |
         | 16 MB | 656 MB (544 MB) | 1,024 MB (912 MB) |
         | 64 MB | 2,624 MB (2,176 MB) | 4,096 MB (3,648 MB) |

      9. **So L = 12 MB**: the worst case for two segments is 768 MB, leaving 256 MB of the 1 GB budget. 16 MB, last round’s figure, reaches 1,024 MB at two segments, with no margin once the decoded copies are counted. Each service has one topic consumer today. An instance holds more than one segment when its topic has split and fewer instances than segments are running. 64 MB would need 2.6 GB for a single segment, nearly the whole heap, and nothing in the workspace sends values near even 12 MB. 4 MB would sit below the broker’s 5 MB `maxMessageSize`, so our producers would never chunk; 12 MB keeps chunking for values from 5 to 12 MB, as the owner asked.
      10. **What the shared cap still allows.** At 12 MB the payloads can exceed the 512 MB cap only with two segments held (684 MB). Then reactor-netty’s and Jetty’s allocations fail until the burst is consumed and Pulsar frees its buffers. A test pins recovery: a burst of values of L, buffered by a stalled consumer holding two segments, while the service reads and writes the database and serves HTTP. Afterwards both still work, and every value arrives. Keeping Pulsar off direct memory altogether is a proposal, not part of this design (section 8, item 20).
      11. One send may exceed the client’s memory limit for pending sends (64 MB by default), so a value of L never waits forever for room (`MemoryLimitController.tryReserveMemory`).
   6. **How it behaves with chunking, probed** (row 19 of section 1), with chunks of 5 MB and the client’s limit at 64 MB: values of 20, 64 and 70 MB that don’t compress arrived intact, in 5, 13 and 15 chunks. The 70 MB one passed the consumer because its limit is per chunk: only the producer’s check bounds a chunked value at L.
   7. **Proved by behaviour,** because v5’s configuration can’t be read back (section 3.8). Using bytes that don’t compress, a test checks that a consumer receives a value of exactly L and that the producer refuses L plus one byte. It records how many chunks each takes, and whether Pulsar’s chunk size counts the message’s metadata; from source, the producer reserves the metadata’s size in each chunk (`ProducerImpl:661-665`).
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
4. **Not used for decoding:** `Schema.generic`, which silently misreads (row 3). `V5Interop`, which is `@InterfaceAudience.Private`, is used only in the Pulsar-internals file, and only to read the broker-entry metadata (sections 3.7 and 3.13), never for schemas.
5. **What we give up.** With `autoConsume()`, the broker no longer checks a consumer’s schema at subscribe. Producers are still checked under `BACKWARD_TRANSITIVE`, and our resolution step is the consumer’s check.
6. **The schema specification:** v1 written and v2 read with its default, v2 produced and read, and every case in section 3.3, item 5.

### 3.5 Message IDs: our own versioned codec

1. **Domain values.**
   1. `Message.Id` keeps its shape: `topic`, `partition`, `stringRepresentation` and `Comparable` (section 3.14).
   2. The Pulsar adapter has two cases:
      1. `PulsarMessageId(topic, segment, ledger, entry, batchIndex)`, with equality by value. It compares by segment, ledger, entry and batch index: position order within a segment, and a consistent order across segments, as today’s IDs compare by position with the partition as a tiebreak. Its `partition` is null, as for a topic without partitions today: a scalable topic has segments, not partitions.
      2. `UnrecognisedMessageId(topic, text)`, with equality by text, kept when the `-:TOPIC:` part parses but the rest doesn’t (item 2.3). It compares with other unrecognised IDs by text, and comparing it with a `PulsarMessageId` fails, as comparing IDs of different kinds fails today. A value whose topic can’t be parsed fails to read, as today.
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
   4. **Chunked messages.** A chunked message’s ID carries the last chunk’s position in its top-level fields and the first chunk’s in field 7 (`ChunkMessageIdImpl.toByteArray`). Probed (row 19 of section 1): a 20 MB message in 5 chunks gave `08 03 10 04 30 00 3a 06 08 03 10 00 30 00`, ledger 3 and entry 4 at the top, and field 7 holding ledger 3, entry 0. The codec keeps the last chunk’s position, which identifies the message as uniquely as any entry does, and skips field 7.
   5. A real-broker test pins the extraction for a plain, a batched and a chunked message, so a change to Pulsar’s layout fails our build.
   6. Reading a stored ID never touches Pulsar.
4. **The message codec specification** (compatibility-and-wire-formats rule 5):
   1. Every ID reads back as written.
   2. The bytes are pinned, case by case.
   3. An unknown marker, a wrong length and foreign bytes read as unrecognised, keeping the text.
   4. An unrecognised value round-trips exactly: the whole original property value, `-:TOPIC:` included, is written back byte for byte, not re-wrapped.
   5. The protobuf parser’s rules: a missing field 4 reads as −1, a missing ledger or entry is unrecognised, an 11-byte varint and a truncated one are refused, and a length-delimited field before or after the varints is skipped, including the probed chunked ID above, which reads as the last chunk’s position.
   6. `PulsarMessageId` ordering: by position within a segment, and consistently across segments.
   7. A fuzz target decodes arbitrary input, expecting an unrecognised ID or one that re-encodes to the same text, for the codec and for the protobuf parser alike.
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

        /** A topic that splits and merges segments with load, keeping each segment in order. */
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

1. **Production modules depend on `pulsar-client-v5` only**, except for the `compileOnly` pair in item 5. The v4 API is then on the runtime classpath only, so a v4 import fails to compile in production code, apart from that one file (build-and-checks rules 1 and 3).
2. **Admin lives in test support.** `pulsar-test-utils` depends on `pulsar-client-admin-original` and exposes it as `api`, because its admin helpers take and return admin types. Test and specification modules that use it therefore see the v4 API too.
3. **How the backstop check treats that.** The architecture check banning `org.apache.pulsar.client.api.` imports without `.v5.` applies to main source sets of production modules. It exempts test source sets and modules on the test-support convention (`sollecitom.kotlin-test-support-conventions`), where the admin API belongs. A production module can’t depend on a test-support module: the existing role boundaries already refuse that.
4. **Avro.** Our modules keep declaring `org.apache.avro:avro` (1.12.2), and Pulsar’s unshaded client uses the same classes (probed).
5. **One file reaches Pulsar’s internals: `PulsarClientInternals.kt` in the messaging adapter module.** v5 lacks three things the design needs: turning off the chunk expiry, sizing the receive queue (section 3.2, item 4), and reading the broker-entry metadata (section 3.13). The file holds all three, and nothing else touches Pulsar’s internals.
   1. **Typed, not reflective, where it can be.** The module adds `compileOnly` dependencies on `pulsar-client-api` (the v4 API, for `V5Interop.v4Message`’s return type) and `pulsar-client-original` (for `ConsumerConfigurationData`). Both are at the version the catalog pins for `pulsar-client-v5`, and both are on the runtime classpath already through `pulsar-client-v5`. Calls are then checked by the compiler. A missing method fails the build, where reflection would fail only at run time.
   2. **One reflective step stays:** the builders keep their configuration in a private field (`conf`, `StreamConsumerBuilderV5:42`, `QueueConsumerBuilderV5:45`), so the file reads that field by reflection, then uses the typed setters.
   3. **The architecture check names the exemption.** Its ban on `org.apache.pulsar.client.api.` imports without `.v5.`, and on `org.apache.pulsar.client.impl.`, exempts exactly this file by path, and the check’s own test fails if the list holds anything else.
   4. **Safety settings fail closed; observability fails soft.** The file is its own class, and each call into it is wrapped where it’s made, catching `ReflectiveOperationException`, `RuntimeException` and `LinkageError`. That includes `NoSuchMethodError` and `NoClassDefFoundError`, and a `VerifyError` raised while the class itself loads.
      1. **The chunk expiry, the receive queue and the chunk-aware acknowledgement** (section 3.2, items 4 and 7) guard against data loss and unbounded memory. If any of them can’t be applied, or a setting doesn’t read back as set, the consumer refuses to start and its readiness fails, naming the cause (section 3.9).
      2. **`brokerEntry`** is observability. If it can’t be read, it’s null, logged once at error level, and shown in the health detail; the message is processed as usual.
   5. **Pinned, wherever the adapter runs.**
      1. **A no-broker contract test**, `PulsarClientInternalsContract`, in `pulsar-test-utils`. It applies the internals to real Stream and Queue consumer builders and reads `conf` back, asserting the expiry is 0 and the queue is 10. It also resolves every class and field the chunk-aware acknowledgement reads (section 3.2, item 7). It needs no broker, so it’s fast. Every module that uses the adapter runs it as a one-line subclass in its tests: swissknife’s, pillar’s and each service’s. A field renamed in the Pulsar version a service actually resolves then fails that service’s build, not only swissknife’s.
      2. The version pin (section 3.3, item 5.3) fails swissknife’s build when Pulsar changes.
      3. Real-broker tests cover each use: the stall case and the hand-over case (section 3.1, cases 8 and 9) and the stamping test (section 3.13, item 4).
      4. The upstream issue asks for each as public API (section 9), which would delete the file.
   6. **Why not reflection throughout:** it compiles whatever Pulsar changes, so the first sign of a renamed method would be the soft fallback in production instead of a failed build.

### 3.8 Client configuration

1. **The settings** are `<root>.broker.url`, `<root>.connection.timeout`, `<root>.operation.timeout`, `<root>.consumer.hand.over.limit` and `<root>.consumer.chunk.abandonment.window` (section 3.2, item 7.4).
   1. A broker URL with another scheme is a named problem that lists the accepted values: “accepts `pulsar://` or `pulsar+ssl://`”, as `OutOfRange` does. It never surfaces as an exception from the builder at start-up (configuration rule 9).
   2. Lookups use the operation timeout, as v5 does.
   3. The hand-over limit is a duration with units, `2m` by default: how long a consumer’s subscribe may be refused as busy before it warns (section 3.9). It belongs to the client’s settings, not to each consumer’s options, because its right value follows the broker’s consumer session grace period, which the client can’t read, and because tests shorten it through the environment like any other setting.
2. **What happens to the keys v5 can’t honour.** `lookup.timeout` and `configuration.*` go, because v5 has nothing to give them to: its builder has no lookup timeout (lookups use the operation timeout) and no `loadConf` (section 3.14). A stale key falls under the root’s `UnknownKeys` policy: reported by default for this root, so a service that still sets one keeps starting, and refused with `UnknownKeys.Refuse`. There is no compatibility shim; CONTEXT.md rules them out.
3. **Each setting reaches the client** (configuration rule 5). The tests that prove it are rewritten for the v5 builder, which has no readable configuration, so they test behaviour instead:
   1. **The connection timeout** reaches only `ConnectionPool`’s Netty `CONNECT_TIMEOUT_MILLIS`, which bounds the TCP connect. So it’s proved against a local endpoint that never completes the TCP handshake. No single mechanism does that on both platforms (probed with raw sockets):
      1. on Linux, a listening socket that’s never accepted, with its backlog already full: the kernel drops further SYNs, and a connect hangs until its own timeout. On macOS the same setup is refused at once with a reset;
      2. on macOS, an unassigned loopback address such as `127.0.0.2`: `lo0` drops the SYN and the connect hangs. On Linux the whole of `127/8` is local, so it’s refused at once.

      A small test fixture picks the mechanism by operating system and checks it first with a raw socket: if that connect completes or is refused within a second, the fixture fails, so the test can’t pass for the wrong reason. The test then asserts the client fails after the configured timeout, not before, and within a bound. Neither Toxiproxy, which accepts at once, nor a public unroutable address, which depends on the host’s network, can do this;
   2. **the operation timeout**, through a Toxiproxy `timeout` toxic added once the client is connected, so the TCP connect and the protocol handshake are done and only the request stalls. Producer creation then fails after the operation timeout, not before.
4. **TLS and authentication** go through `newClient(environment, customize)`, which customises the v5 `PulsarClientBuilder`, until a deployment needs typed settings. The client is built once at the composition root from deployment-specific objects (an `Authentication`, a `TlsPolicy`), and v5’s typed builder is already job-shaped.
5. **Producers and consumers keep their customisers**, now over the v5 builders (section 3.10), because removing them would delete a capability today’s callers have.

### 3.9 Readiness and missing topics

1. **The client check** creates a producer on a missing tenant:
   1. `NotFoundException` means passed.
   2. “Broker does not support scalable topics” fails, naming `scalableTopicsEnabled=false`.
   3. A connection failure fails, naming the broker URL.

   If a producer is unexpectedly created (someone made that tenant), the check closes it. The disabled-feature message is matched as text, because v5 has no type for it, and a test against a broker with the setting off pins it.
2. **Each consumer adapter is `ReadinessAware`**, and services add their consumers to the driven adapters their readiness derives from.
   1. It **fails** readiness, naming the cause, only for a refusal no retry can fix: a missing topic, scalable topics disabled, an authorisation failure, or a Pulsar client that can’t take the settings that prevent chunk loss (section 3.7, item 5.4).
   2. It **stays ready** for anything it retries, and says so in its health detail: timeouts, connection failures, `ConsumerBusy` and `ConsumerAssignException`. Failing on those would bring back the rollout deadlock.
   3. **It never fails on `ConsumerBusy` or `ConsumerAssignException`, however long they last.** A connected owner releases a segment only once its application has acknowledged everything it was handed, with no bound (row 15). So an old instance retrying a stuck message keeps the new instance busy for as long as the message is stuck. Failing readiness after a limit would stop the new instance, which carries the fix, from ever rolling out.
   4. Past the client’s hand-over limit (section 3.8), it logs a warning and shows it in its health detail: “busy for N minutes: another consumer holds the segment, or two live instances share the name `…`”. Duplicate names are prevented by how names are built: pod names in services, random names in tests (section 3.2, item 6).
   5. **Incomplete chunked messages show in the health detail.** For each segment, any chunked message still incomplete after the abandonment window (section 3.2, item 7.4) is listed: segment, producer name, first-chunk position, chunks received of the total, and age. For example, “incomplete chunked message from producer `…` on `segment://…`, first chunk 3:271, 412 of 4,096 chunks, 2 hours”. It’s read through the internals file and fails soft, because it’s observability. It doesn’t fail readiness: nothing is lost, and the README says what to do (section 3.12, item 1.3).
   6. Specification cases:
      1. two consumers with the same name: the second warns past the limit and stays ready;
      2. an old consumer is stuck on a message and a new one joins: the new one stays ready until the old one stops, then takes over and consumes.
3. **Automatic topic creation stays off.** `configureNamespace` defaults to off, and swissknife’s README will state it as a requirement for any namespace our services use; it doesn’t yet. With creation on, a typo creates a topic (row 8).
4. **A missing topic is named.** Producer and consumer creation turn `NotFoundException` into “topic `topic://…` does not exist; scalable topics must be created before use”.

### 3.10 Producer and options

1. **Customisers stay, over the v5 builders.** Every factory keeps its `customize` parameter, typed on v5’s `StreamConsumerBuilder` or `ProducerBuilder`, applied after the adapter’s own settings as today, so today’s precedence holds. Today’s defaults carry over:
   1. swissknife’s consumer default, `defaultConsumerCustomization()`, keeps Earliest. Failover, its subscription type, is what the Stream consumer does on a broker with one bucket per segment (section 3.1). `startPaused` becomes the adapter starting its pump only on `start()`, the same observable behaviour. Acknowledgement receipts have no v5 equivalent (section 3.14).
   2. swissknife’s producer default, `defaultProducerCustomization()`, keeps batching off, chunking on and ZLIB. The chunk size is left to the broker’s `maxMessageSize` (a policy chunk size of L, which `ProducerImpl:364` lowers to `maxMessageSize`). Murmur3 has no v5 setting: a scalable topic routes by its own key hash, and the first probe found v4 and v5 route keys alike.
   3. pillar’s factories keep their `{ this }` default, which leaves Pulsar’s defaults: Latest for consumers; batching on, chunking off and no compression for producers. Services pass swissknife’s defaults through their connectors today, and keep doing so.
   4. A subscription type is no longer a builder setting in v5. Exclusive and Failover map to the Stream consumer; Shared maps to a shared consumer over v5’s Queue consumer, from its own factory with a customiser over `QueueConsumerBuilder`: unordered, acknowledged one message at a time, with the same receive-side decoding and skip rule, a skip acknowledging only itself (section 3.14). It gets the same chunk-expiry setting through the internals file, and a receive queue of 10 through the builder’s own `receiverQueueSize` (`QueueConsumerBuilderV5:188`), which its customiser may change. A chunked message’s chunks all reach one Queue consumer (row 23 of section 1).
   5. **The adapter’s own settings, applied before the customiser,** keep today’s behaviour where v5’s defaults differ. v5’s producer blocks a send when the client’s memory limit is full (`ProducerBuilderV5:52-54`, `blockIfQueueFull(true)`), where v4’s fails it at once. The producer adapter sets `blockIfQueueFull(false)`, so a full limit still fails the send, as `MessagePublishingFailed` with `NotPublished`. A test fills the limit and pins that the send fails rather than blocks.
2. **Consumer options.** `PulsarStreamConsumerOptions(decodeRetry = DecodeRetry())` is a plain class (compatibility rule 7). The initial position stays a customiser setting, as today.
   1. `DecodeRetry(initialDelay = 1.seconds, maximumDelay = 1.minutes)` is how long `receive()` waits before re-attempting a decode that must be retried (section 3.3, item 1): the initial delay first, then doubling up to the maximum. It’s a small plain value, comparable and with a defined shape, where a delay sequence could be once-only and escape `receive()` when exhausted. pillar’s `EventProcessingRetry(initialDelay, maximumDelay)` is exactly that policy and maps onto it, so the policy is configured once, in pillar.
3. **The producer refuses a value above L.** Its `Schema.encode` refuses an encoded value larger than L (16 MB recommended, decision 3), whatever the customiser sets, so anything our producers write our consumers can read (section 3.3, the size bound that closes row 23). Chunking stays on by default, as today.
4. **`MessagePublishingFailed(topic, effect, cause)`** is a published `messaging-domain` exception that `MessageProducer` documents (api-and-sdk-design rule 13). Its effect is either:
   1. `NotPublished`, when creating the producer was refused (a missing topic or an incompatible schema), or when the client refused the message before transmitting it. Each such refusal is matched by class and pinned by a test:
      1. an oversized message: our encoder’s refusal above L (section 3.3), and Pulsar’s refusal of a compressed size above the broker’s `maxMessageSize` (`ProducerImpl:617`). The v5 API has no type for the latter: v4 throws `InvalidMessageException`, which `V5ExceptionMappings.toV5Exception` doesn’t list, so it reaches us as a plain v5 `PulsarClientException` caused by it, matched by the v4 class’s name in the cause chain. A producer whose customiser turns chunking off reaches it for a value between `maxMessageSize` and L, so it’s mapped, and a test pins the matching by sending incompressible bytes above `maxMessageSize` through a producer without our encoder;
      2. an encode failure: our `Schema.encode` failing, found in the cause chain whatever Pulsar wraps it in;
      3. a closed producer: v5’s `PulsarClientException.AlreadyClosedException`, which `V5ExceptionMappings` maps from v4’s;
      4. a full memory limit: v5’s `MemoryBufferIsFullException` and `ProducerQueueIsFullException`, mapped from v4’s (`V5ExceptionMappings:72-75`), raised at once because the adapter sets `blockIfQueueFull(false)` (item 1.5); or
   2. `MayHaveBeenPublished`, for any other failure after the send started.

### 3.11 Domain changes and deletions

1. **Deleted, because v5 can’t provide them** (section 3.14; decision 1), in the last implementation step, once the owner decides (section 5, step 11):
   1. `PartitionAssignmentChangesAwareMessageConsumer`, `PartitionedAwareMessageConsumer`, `PartitionAssignmentChangesAware`, `PartitionAssignmentChange`, `PartitionAssigned`, `PartitionUnassigned`, `TopicPartition`, and `newPartitionAssignmentAwareMessageConsumer`. v5’s consumer builders take no listener, so assignment changes can’t be observed.
   2. The v4 helpers in `pulsar-utils`, which the v4 API’s removal takes with it.
2. **Kept as today:** `Message.Id.topic`, `Message.Id.partition` (null on a scalable topic, as on a topic without partitions today), `Topic.Partition`, `Comparable` on `Message.Id` and `ReceivedMessage`, and `ReceivedMessage.producerName` as a non-null `Name`. v5’s `producerName()` is an `Optional`, but every message carries one, because `producer_name` is a required field of Pulsar’s message metadata; the adapter fails loudly if one is ever missing.
3. **Added:** `ReceivedMessage.brokerEntry`, the broker-entry index and publish time (section 3.13).

### 3.12 Broker and test container

1. **Two broker settings are required for per-segment order**, `scalableTopicEntryBucketBudget=1` and `scalableTopicEntryBucketMaxPerSegment=1` (section 3.1). Both are broker-wide; Pulsar has no per-namespace or per-topic form. swissknife’s README states them as a requirement for operators, beside automatic topic creation off; without them the order guarantee falls back to per key. Recording the broker-entry index needs two more (section 3.13).
   1. **When to set them.** Both apply only to segments created after they’re set (section 3.1, item 2.3). So the README says to set them before creating any topic, and to check each existing topic: its stats list each segment’s `entryBuckets`. A topic with segments above 1 is recreated, or each active segment is rebucketed to 1 with `rebucketSegment`. The maximum allows that, but it isn’t probed.
   2. **What standby means.** With autoscaling off, consumers beyond the segment count stand by. With it on, a consumer joining a topic whose busiest segment takes at least 1,000 messages a second splits that segment and takes a child (section 3.1, item 2.2). The README says so, so operators read a growing segment count as expected.
   3. **Operator procedure for an abandoned chunked message.** It matters on a Queue subscription or a Stream segment shared by key, where the abandoned chunks are never acknowledged (section 3.3, row 24). Steps:
      1. Find it from the health line: segment, producer, first-chunk position.
      2. Confirm the producer is gone: its name isn’t among the segment’s producers in the stats.
      3. Confirm the subscription’s backlog on that segment equals the abandoned chunks still unacknowledged, so nothing else is pending.
      4. Seek that subscription on that segment past the message’s last stored chunk, through the segment admin’s `seek`. That acknowledges the chunks, and anything before them, which step 3 showed was already acknowledged.
      5. A Stream segment held whole needs nothing: the abandonment window clears it.
      The specification case for it (section 3.1, case 10) checks the health line and the backlog the procedure relies on.
   4. **Operator note.** `rebucketSegment` above the per-segment maximum is refused, so it can’t share a segment by key while the maximum is 1. Raising the maximum and then rebucketing would share segments by key again, dropping the guarantee to per key for those segments.
2. **The test container sets** through `withBrokerEnv`:
   1. the two order settings;
   2. `brokerEntryMetadataInterceptors` and `exposingBrokerEntryMetadataToClientEnabled=true` (section 3.13);
   3. a short `scalableTopicConsumerSessionGracePeriodSeconds`;
   4. `scalableTopicAutoScaleEnabled=false`, so segment counts stay what each test created.

   A dedicated test switches autoscaling on to cover split and merge, and one runs against the default bucket budget for the per-key fallback.
3. **Toxiproxy** comes in as a test dependency of `pulsar-test-utils` (Testcontainers’ Toxiproxy module), for the operation-timeout test and the dropped-connection case. It lets a test cut or stall an established connection on its own schedule, which pausing or killing the container can’t do precisely. The connection-timeout test uses the local black-hole fixture instead (section 3.8).

### 3.13 The broker-entry index

The owner requires PIP-70’s per-partition index and broker publish time to keep working on our topics.

1. **It works on scalable topics, per segment** (source and probe, row 20 of section 1).
   1. `AppendIndexMetadataInterceptor` and `AppendBrokerTimestampMetadataInterceptor` still exist in 5.0.2 (`org.apache.pulsar.common.intercept`), enabled with `brokerEntryMetadataInterceptors`, and sent to clients when `exposingBrokerEntryMetadataToClientEnabled=true` (default false).
   2. The index lives in each managed ledger, that is each segment topic, starting at 0 (`AppendIndexMetadataInterceptor` starts at −1). Nothing in the scalable-topic code seeds it.
   3. **Across a split or a merge it restarts:** probed, segment 0 counted 0 to 5; after a split its children 1 and 2 each started again at 0; after merging them, segment 3 started at 0. So it isn’t continuous per key range. The pair (segment, index) is unique and increasing within a segment.
   4. It counts entries, not messages: a 3-chunk message advanced it by 3 and carried the last chunk’s index (probed). Without chunking or batching it’s dense per segment.
   5. The broker publish time is the broker’s clock, distinct from the producer’s publish time, which is what v5’s `Message.publishTime()` returns (`MessageV5:139`, despite its doc).
2. **The v5 `Message` doesn’t expose either.** The only route is `V5Interop.v4Message(message)`, which returns the underlying v4 message with `getIndex()` and `getBrokerPublishTime()`, probed. `V5Interop` is `@InterfaceAudience.Private`: “not a public API … may change without notice”.
3. **How the adapter exposes it.** `ReceivedMessage` gains `brokerEntry: BrokerEntry?`, null when the broker doesn’t stamp entries. `BrokerEntry(log: Name, index: Long?, publishedAt: Instant?)` is a plain published class in `messaging-domain`: `log` names what the index counts within, the segment topic for Pulsar (`segment://…`), so an index is never compared across logs; `index` and `publishedAt` are each null when the broker runs only the other interceptor. The adapter reads it in the Pulsar-internals file (section 3.7, item 5), typed against the v4 API through the `compileOnly` dependency. If that route ever stops working, including with a `LinkageError`, it returns null and logs once, rather than failing the message.
4. **Pinned, broker side:** the test container enables both interceptors and the exposure setting (section 3.12). A real-broker test then proves the broker stamps entries on scalable topics: every received message carries an index and a broker publish time, the index is dense and increasing within a segment, a chunked message advances it by its chunk count, it restarts on a split and a merge, and the broker’s time differs from the producer’s. A second container without the interceptors gives `brokerEntry` null, which shows that the broker stamps the values and the client never makes them up. The test reads through the consumer, because the admin route `examineMessage` answers 404 for `segment://` topics in 5.0.2 (row 20 of section 1). The version pin (section 3.3, item 5.3) fails the build when either version changes, so the `V5Interop` route is re-checked. The upstream issue asks for both on the v5 `Message` (section 9).
5. **What it gives us:** observability, not identity. IDs, dedup and order checks already use positions, which are unique and increasing within a segment and exist whether or not the interceptors run, so they don’t change. The index adds a dense count per segment for lag and gap reporting, and the broker’s clock for latency; a gap in a segment without chunking means an entry this consumer never saw, such as one Pulsar dropped before delivery (section 3.3, rows 19 to 26).

### 3.14 Behaviour kept and changed

The owner’s rule for this design: nothing is deleted or changed unless it’s strictly better, or the owner decided it. Each change against today:

| # | Change | Verdict |
|---|---|---|
| 1 | Default initial position from Latest to Earliest | **Restored.** swissknife’s factories default to Earliest today and keep it; pillar’s `{ this }` default keeps Pulsar’s Latest. Customisers stay, so nothing moves (section 3.10). |
| 2 | Decode failures skip instead of halting | **Owner decided:** keep. |
| 3 | The partition-assignment-aware consumer and its types deleted | **Can’t be kept on v5:** its consumer builders take no listener, so assignment changes can’t be observed. Only swissknife’s own tests use it. Decision 1, the last implementation step, and an item in the upstream issue. |
| 4 | `lookup.timeout` and `configuration.*` retired | **Can’t be kept on v5:** no lookup timeout (lookups use the operation timeout) and no `loadConf`. A stale key is reported, not refused, by default, so no service stops starting (section 3.8). |
| 5 | Send failures translated to `MessagePublishingFailed` | **Strictly better.** The v4 exception type goes with the v4 API whatever we do; the translation adds whether the message may have been published, and keeps Pulsar’s exception as its cause. |
| 6 | `producerName` optional | **Restored:** stays a non-null `Name` (section 3.11). |
| 7 | `Comparable` dropped | **Restored:** IDs compare by position, as today (section 3.5). |
| 8 | `Message.Id.topic` and `Message.Id.partition` removed | **Restored:** both stay; `partition` is null on a scalable topic, as on a topic without partitions today. |
| 9 | Producer and consumer customisers removed | **Restored**, over the v5 builders (section 3.10). |
| 10 | Choosing a subscription type | **Restored where v5 can express it:** Exclusive and Failover map to the Stream consumer, Shared to a shared consumer over the Queue consumer. Key_Shared order is the Stream consumer on a broker that shares segments by key, a broker-wide setting (section 3.1). An Exclusive subscription’s second consumer stands by instead of failing to subscribe, or, with autoscaling on and a busy segment, splits it and takes a child (section 3.1). |
| 11 | Order per key | **Restored to per segment**, as per partition today, on brokers with the two settings (section 3.1). |
| 12 | Chunking off | **Restored:** on by default, as today. |
| 13 | A value above L refused | **Owner decided** (section 3.3, the size bound). L’s value is decision 3: 16 MB recommended against the 64 MB discussed. |
| 14 | `acknowledge()` cumulative | **Forced by v5’s ordered consumer:** only the Queue consumer acknowledges one message at a time. In receive order, it acknowledges nothing the caller hasn’t handled (section 3.1). |
| 15 | Acknowledgement receipts | **Forced by v5:** it has none. |
| 16 | A crashed consumer holds its segments for up to 60 seconds, where Failover moved at once | **Forced by v5’s sessions**; operators can shorten `scalableTopicConsumerSessionGracePeriodSeconds`. |
| 17 | `persistent://` and `non-persistent://` topics replaced by `topic://` | **Owner decided:** native scalable topics everywhere. |
| 18 | The ID string format | **Forced by v5’s IDs**; nothing is stored, and unrecognised IDs are now tolerated where today they throw (section 3.5). |
| 19 | Decode retries inside `receive()`, readiness per consumer, the skip table, dedup | **Additions**, removing nothing. |
| 20 | Incomplete chunked messages no longer expire after a minute | **Strictly better.** With the expiry, a consumer stalled behind a stuck message loses a valid chunked message, on today’s client too (probed, row 22 of section 1). An abandoned partial message is held until pushed out instead, at most ten per segment, within the memory bound (section 3.3, rows 24 and 25). |
| 21 | Each segment prefetches 10 messages, not 1,000 | **Decision 3.** It bounds memory (section 3.3, the size bound). The throughput cost is measured in step 6. The shared consumer’s customiser can still set its own. |
| 22 | v5’s producer blocks a send when the memory limit is full | **Restored:** the adapter sets `blockIfQueueFull(false)`, so a full limit fails the send at once, as today (section 3.10, item 1.5). |
| 23 | Builder settings v5 doesn’t have | **Can’t be kept on v5.** The Stream consumer has no `receiverQueueSize`, non-durable mode, `priorityLevel`, chunk settings, ack timeout, negative-acknowledgement delay or backoff, dead letter policy, `topicsPattern` (only a whole namespace), event listener or batch receive. The producer has no `hashingScheme` (only `useJavaStringHashForLegacyTopics`), `messageRouter` or routing mode, batcher, `maxPendingMessages` (the client’s memory limit replaces it) or `autoUpdatePartitions`. No caller in the workspace sets any of them beyond swissknife’s defaults, which map as follows. `subscriptionMode(Durable)` is v5’s only mode, so it’s kept. `autoUpdatePartitions(true)` on both sides: a scalable topic follows its own splits and merges, so it’s kept in effect. Murmur3: row 11 and section 3.10. The chunk expiry and the receive queue go through the internals file (rows 20 and 21). |
| 24 | `start()` no longer fails when subscribing fails | **Forced by v5’s hand-over.** Today `start()` throws if the consumer isn’t connected (`PulsarMessageConsumer.kt:28`). On v5 a subscribe can be refused as busy for as long as an old instance holds a stuck message, so failing would stop the fix from rolling out. The adapter retries, and readiness fails for refusals no retry fixes: a missing topic, scalable topics disabled, authorisation (sections 3.2, item 5, and 3.9). |
| 25 | `name` and `subscriptionName` available before subscribing | **Strictly better:** today both throw before `start()` (`PulsarMessageConsumer.kt:20-21`, `:39`). They now come from the options and the instance information (section 3.2, item 6). |
| 26 | Direct memory capped at 512 MB in both services | **Decision 3.** Today the cap defaults to the heap’s size, past what the container has left. Above the cap, Pulsar’s buffers go to heap (probed, row 24 of section 1). |
| 27 | Acknowledgement held behind an incomplete chunked message | **Restored:** today’s individual acknowledgements never cover an undelivered chunk, so a hand-over keeps the message (probed, row 25 of section 1). v5’s cumulative acknowledgement would lose it; the adapter holds it back instead (section 3.2, item 7). |

## 4. Decisions for the owner

1.\* **Accept deleting the partition-assignment-aware consumer and its types** (sections 3.11 and 3.14). v5’s consumer builders take no listener, so assignment changes can’t be observed; only swissknife’s own tests use it. I recommend accepting, and asking upstream for an assignment listener (section 9). The alternative is to keep a v4 consumer for it, which brings back the v4 API the owner chose to remove. Nothing waits on this: the deletion is the last implementation step (section 5, step 11), and until then the consumer stays on the v4 client.
2.\* **Post the upstream issue** in section 9. I recommend yes. Its fixes would remove our double decode, the class-name matching and the stack-frame checks in section 3.3, and the Pulsar-internals file (section 3.7, item 5).
3.\* **The memory bound** (section 3.3, the size bound): L = 16 MB, 10 messages prefetched per segment, and `-XX:MaxDirectMemorySize=512m` in both services. I recommend yes. A topic consumer holding two segments then needs at most 880 MB in the worst case, inside a stated 1 GB budget. The 64 MB you discussed would need about 2.1 GB for a single segment, three quarters of the heap. Keeping Pulsar’s 1,000-message queue leaves no bound at all. The costs: values from 16 to 64 MB are refused, and prefetching less may lower throughput, which step 6 measures. modulith-example has no container memory limit; the same flags are its only bound.

Decided within the design, unless you object:

4. `autoConsume()` with our own resolution.
5. The skip rule in section 3.3: one principle, one table of every decoding exception, one classifier driven by it.
6. Exact-ID dedup, bounded to 64 segments.
7. Skipping inside `receive()`, with a skip’s acknowledgement held while earlier messages are outstanding.
8. Customisers over the v5 builders, with today’s defaults, and the decode retry as the one option.
9. The `segment-position.1` codec, with unrecognised IDs kept as text and IDs comparable as today.
10. The `Topic` kind.
11. Per-segment order through two broker settings, stated as an operator requirement, with per-key order as the fallback.
12. Per-consumer readiness that never fails on a busy segment, with the hand-over limit as a client setting.
13. `acknowledgmentGroupTime` zero.
14. The test-container settings, Toxiproxy for the operation-timeout and dropped-connection tests, and a local black hole per operating system for the connection timeout.
15. `receive()` owning decode retries, under the consumer options’ `DecodeRetry`, which pillar’s policy maps onto.
16. Chunking on by default, as today, and the bound L on encoded values and on consumers’ uncompressed limit (its value is decision 3).
17. `ReceivedMessage.brokerEntry`, read through the Pulsar-internals file until v5 exposes it.
18. A shared consumer over v5’s Queue consumer, for what `SubscriptionType.Shared` did.
19. The chunk expiry turned off, through one Pulsar-internals file: typed through `compileOnly` dependencies and exempted by name in the architecture check. The safety settings fail closed, read back after they’re set and checked by a no-broker contract test in every module that uses the adapter; only `brokerEntry` falls back softly (section 3.7, item 5). I rejected two alternatives, compared below.
20. `blockIfQueueFull(false)` on every producer, keeping today’s fail-fast send.
21. Acknowledgement held behind the oldest incomplete chunked message on each segment held whole, released once the message completes or is judged abandoned by publish time, with a 10-minute window as a client setting (section 3.2, item 7).
22. Incomplete chunked messages older than the window in the health detail, and an operator procedure for abandoned ones on shared segments.

**The chunk-loss options compared** (decision 19):

1. **Expiry off through the internals file (chosen).** One setting, probed (row 22 of section 1): nothing lost on the Stream consumer, and the broker keeps each chunked message on one Queue consumer (row 23), so it covers the shared consumer too. It costs a contained dependency on Pulsar internals and a held partial message when a producer abandons one mid-send.
2. **Our own chunking in the codec** (a value split into ordered messages with one key, reassembled by our consumer, acknowledged once complete, its declared size checked against L). Rejected. Cumulative acknowledgement covers everything before a position, so every acknowledgement after a partial value’s first chunk would have to be held back until it completes. That changes when `acknowledge()` takes effect. It also adds a versioned chunk format, its hostile-input review and a reassembly buffer of our own, with the same memory bound. And it fails for the shared consumer: our chunks are separate messages, which a Shared subscription spreads across consumers. Its one gain, checking the declared size, is asked upstream instead (section 9, item 8).
3. **A longer expiry** (an hour, say). Rejected: a retry in place lasts until a fix ships, which can take days, so it only moves the loss later. And it needs the same internals file.

## 5. Rollout

Steps 1 to 5 are single changes, each leaving every main branch building and green, and each released on its own. Steps 1, 2 and 3 change published contracts or a wire format, so they get two reviewers. Step 3 also gets the hostile-input review.

1. **swissknife `messaging-domain`, deletions and changes.**
   1. `MessagePublishingFailed` with its effect (thrown by the v4 producer for now), and `ReceivedMessage.brokerEntry` with a null default, which the v4 adapter fills from v4’s `getIndex()` and `getBrokerPublishTime()`. The section 3.11 deletions wait for step 11.
   2. The acknowledgement docs say acknowledging a message “may also acknowledge earlier messages”. That’s true of the v4 adapter now and of the v5 one later, so callers learn the rule before it bites.
   3. pillar is untouched: `Message.Id`, `ReceivedMessage.topic`, `producerName` and the spies’ parameters all stay.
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
   2. The customisers move to the v5 builders with today’s defaults, plus `blockIfQueueFull(false)`; the shared consumer over the Queue consumer; the bound L in the client and the encoder; the Pulsar-internals file, which turns the chunk expiry off, sets the receive queue to 10 and reads `brokerEntry`, with its `compileOnly` dependencies and its named exemption in the architecture check.
   3. The v4 dependency, the v4 schemas and `Topic`’s v4 kinds go, and `pulsar-client-admin-original` comes in as `api` of `pulsar-test-utils`, with Toxiproxy beside it. The one exception is the partition-assignment-aware consumer, which waits on decision 1. It stays on the v4 client, with its factory and tests, in its own files, which the architecture check exempts by name until step 11. The adapter keeps the v4 client as a dependency for it alone.
   4. The behavioural timeout tests are rewritten, the “auto-created topics are partitioned” test is replaced by the missing-topic refusal, and the benchmark is added: `toByteArray()`, the double decode, and consumer throughput with 10 messages prefetched against 1,000.
   5. It’s three reviewable commits: client, producer, consumer.

   It can’t be released in parts without a build running both clients and both ID forms: the client type runs through about a dozen published signatures, and received IDs feed produced properties.
7. **pillar.** The Pulsar modules’ signatures. The processor loses its halting decode path. `UndecodableMessageException`, `UndecodableMessageSpy` and the processor tests asserting the exception are replaced by tests that type and version mismatches retry. Its consumers get a `DecodeRetry` mapped from its `EventProcessingRetry`, and the paused-broker and dropped-connection cases run through its processor (section 3.3, item 5.6). Its factories’ customisers are typed on the v5 builders, keeping their `{ this }` default. Docs: per-segment order, receive-order acknowledgement.
8. **modulith-example.** `topic://`, module factory types, consumers in the readiness set, test specifications (initial segments, automatic creation off, the test-container settings of section 3.12), and `-XX:MaxDirectMemorySize=512m` in the Jib `jvmFlags` (decision 3). The lookup-timeout and pass-through text in /Users/msollecito/coding/workspace/modulith-example/docs/service-shape-refactoring-plan.md (row D16) and the README’s settings are updated.
9. **element-service-example.** The same, including the direct-memory flag, plus the notifier’s catch, the local starter’s readiness, and the README’s settings.

10. **examples and docs.**
    1. The examples repository.
    2. swissknife’s README: settings, and the requirements for operators. Automatic topic creation off. `scalableTopicEntryBucketBudget=1` and `scalableTopicEntryBucketMaxPerSegment=1` for per-segment order, set before any topic is created, with how to check and fix existing topics. When autoscaling splits on a consumer joining. The `rebucketSegment` note. The procedure for an abandoned chunked message. The requirements behind the abandonment window: producers’ send timeouts well below it, and producers’ clocks within minutes when the broker doesn’t stamp times. The two PIP-70 settings for `brokerEntry` (section 3.12).
    3. The release notes: skip instead of crash loop, receive-order (cumulative) acknowledgement, the 60-second hold, the value limit L, no chunked message lost to a stall, the smaller prefetch, a shared consumer instead of `SubscriptionType.Shared`.
    4. A decision record.
    5. The Pulsar section of /Users/msollecito/coding/workspace/analysis/library-feature-adoption/messaging-data-identity.md, pointing here.

11. **swissknife, the partition-assignment-aware consumer**, once decision 1 is taken, and last because it waits on the owner. If accepted: the section 3.11 deletions in the adapter and `messaging-domain`, the v4 client dependency it alone kept, and its exemption in the architecture check. Two reviewers, since it changes published contracts. The release notes add its removal.

**A follow-up for a defect already on main:** a topic name may contain either separator.

1. `-:TOPIC:` in a name is lost: the serde strips it wherever it occurs, with `replace("-:TOPIC:", "")` on the whole value (S/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/MessageIdStringSerde.kt:18).
2. `-:ID:` in a name survives today, because the serde splits at its last occurrence (:17-18) and hex never contains it. It still leaves the format ambiguous for any other reader.

I propose that `Topic` refuse both `-:TOPIC:` and `-:ID:` in names, as its own small change before step 3, so no parser of the format has to guess.

## 6. What we lose and what we gain

| We lose | Weight |
|---|---|
| The partition-assignment-aware consumer. | Low: only swissknife’s own tests use it (decision 1). |
| Order guaranteed by the client alone: per-segment order now needs two broker-wide settings the client can’t check. | Medium: stated as an operator requirement, set in the test container, and per key at worst. |
| Order among keyless messages across a split’s children. | Low: the same as across partitions today, and only with autoscaling on. |
| Acknowledgement receipts. | Low: delivery is at-least-once anyway. |
| Immediate failover on a crash: up to 60 seconds by default. | Medium for latency; brokers can tune it. |
| One decode per message: there are now two, plus `toByteArray()`. | Measured in step 6. |
| The broker checking a consumer’s schema at subscribe. | Low: our resolution is the consumer’s check. |
| `loadConf` and a separate lookup timeout. | Low: no service sets them. |
| Values whose encoding exceeds L, 16 MB recommended (decision 3). | Low: nothing in the workspace sends values near that size. |
| A prefetch of 1,000 messages per segment: now 10. | Unknown until step 6 measures it; the price of a memory bound. |
| Code that depends on nothing private in Pulsar: one file now reaches its internals. | Low: one named file, typed where it can be, failing soft to today’s behaviour, pinned by tests. |
| The shaded classpath. | Medium: more to align, now visible to pins and scans. |

| We gain | Weight |
|---|---|
| Topics that split and merge with load, each segment kept in full order, and consumers standing by past the segment count. | The capability the owner chose v5 for; no service needs it yet. |
| A poison message no longer crash-loops a service, and a bug stops its key range without losing data. | High, for reliability. |
| Corrupt data and our own bugs kept apart by types. | High, for maintainability. |
| Anything our producers write, our consumers can read. | Moderate: until now nothing bounded a value. |
| The broker-entry index and publish time on every received message. | Moderate, for observability. |
| A stalled consumer no longer loses the chunked messages behind it, which today’s client does. | High, for the owner’s rule: no valid message lost. |
| A stated memory bound, and a direct-memory cap that keeps the JVM within its container. | Moderate, for reliability. |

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
15. **Corrupt messages Pulsar drops itself bypass our skip log** (section 3.3, rows 19 to 22 and 26). They match the rule’s outcome, and Pulsar logs each one, but our skip log and its fields (key, event type) don’t see them. A payload that won’t decompress on a shared segment may also linger unacknowledged, holding the cursor back, until someone removes it.
16. **Per-segment order rests on two broker-wide settings the client can’t check** (section 3.1). A broker without them shares segments by key once consumers outnumber segments, and the guarantee silently falls back to per key. Contained by the README’s operator requirement, the test container, the specification case, and every service keying its events, so the fallback is still per-key order.
17. **Pulsar can still drop a valid chunked message in one case** (section 3.3, row 25): when more than ten partial messages are pending on one segment consumer, the oldest is left for our next cumulative acknowledgement. It needs more than ten producers interleaving chunked messages on one segment, or abandoned partial messages piling up, which the expiry used to clear. Contained by that being far from our traffic and by a restart clearing them; the upstream issue asks for the settings. The minute-long expiry, which a stall triggers today, is off (row 24).
18. **One file depends on Pulsar internals** (section 3.7, item 5): a private field of the builders, `ConsumerConfigurationData`’s setters, `V5Interop`, which is private, and, for the chunk-aware acknowledgement, `ScalableStreamConsumer`’s segment consumers and `ConsumerImpl`’s incomplete-chunk state, read under its lock. That last part is the most intricate: a misread could hold acknowledgements too long, which costs redelivery, or too briefly, which brings back the hand-over loss. A Pulsar release can change any of them. Contained by typed calls through `compileOnly`, so most changes fail the build; by the no-broker contract test in every module that uses the adapter, which catches a service resolving a different Pulsar version; by the version pin and the real-broker tests; and by failing closed: a consumer whose safety settings can’t be applied and read back refuses to start, with readiness naming the cause. Only `brokerEntry` fails soft. The upstream issue asks for each as public API.
19. **The memory bound assumes a topic consumer holds at most two segments** (section 3.3, the size bound). An instance alone on a topic that has split into many segments could buffer more in the worst case, which means every buffered message near L at once. Pulsar falls back to heap above the direct cap (probed), but reactor-netty and Jetty share that cap and don’t, so a burst that fills it fails their allocations until it’s consumed. Contained by the usual values being kilobytes, autoscaling only splitting under load that would also bring more instances, and the burst test, which pins that the database and HTTP recover.
20. **Prefetching 10 messages per segment may cost throughput** that 1,000 gave. Unmeasured until step 6’s benchmark. If it’s too slow, a larger queue with a smaller L keeps the same bound.
21. **An abandoned chunked message on a shared subscription needs an operator** (section 3.3, row 24). On a Queue subscription or a Stream segment shared by key, its chunks are never acknowledged, so the backlog never reaches zero and the message takes one of ten slots on every reconnect. On a shared Stream segment, a split’s children then wait for good for that subscription. Nothing is lost. Contained by the health line, the README procedure and the specification case pinning the consequence. Having the adapter acknowledge an abandoned message’s chunks itself would remove the manual step (proposed, not designed).
22. **The abandonment window rests on producers’ send timeouts and clocks** (section 3.2, item 7.4). A producer with an unbounded send timeout, or producer clocks skewed by more than the window when the broker doesn’t stamp times, could have a slow but valid message judged abandoned. If its segment then changes hands before it completes, it’s lost. Contained by the 10-minute default against a 30-second send timeout, the README’s requirements, and the broker’s own clock when the timestamp interceptor runs, as the test container and the README set it.

## 8. What I couldn’t verify

1. The reconnect duplicates and the hand-over of a leaving consumer’s entries. They come from source and the reviews; the step-6 specification cases will show them.
2. The cost of the double decode and of `toByteArray()`, and v5’s throughput against v4.
3. Per-segment order across a load-driven split or a merge with our processor. The probe split by admin call; a split that autoscaling triggers takes the same layout path (`SegmentLayout.splitSegment`).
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
14. Row 25 of section 3.3, a chunked message evicted past ten pending, and row 27, a first chunk declaring a huge size: read in source, not probed. Row 24 is probed (row 22 of section 1).
15. The shared consumer over v5’s Queue consumer: designed from the API. Only its chunk handling is probed (row 23 of section 1).
16. The broker-entry index on a multi-broker cluster, and when a segment’s ownership moves between brokers. The probe ran in standalone mode; the index lives in the managed ledger, which moves with the topic.
17. Consumer throughput with 10 messages prefetched per segment against 1,000. Step 6 measures it.
18. Rebucketing an existing segment down to 1 bucket to fix a topic created before the settings (section 3.12, item 1.1). The controller’s check allows it; the probe covered only rebucketing up.
19. Exactly where Pulsar puts a buffered value when direct memory isn’t exhausted. The probe shows values spilling to heap under a 64 MB cap (row 24 of section 1), and the source shows the fallback. The bound counts heap and direct together, so the split between them doesn’t change it.
20. Keeping Pulsar off direct memory, proposed rather than designed: with `-Dpulsar.allocator.pooled=false` Pulsar’s client allocates on the heap. Probed with a 64 MB cap and 240 MB buffered: Pulsar’s direct memory stayed at 0.26 MB and every value arrived (row 24 of section 1). That would leave the whole cap to reactor-netty and Jetty. Its throughput and GC cost are unmeasured.
21. The chunk-aware acknowledgement and the abandonment rule (section 3.2, item 7): designed from source and the hand-over probe. The specification cases 9 and 10 are their first test.

## 9. Draft upstream issue (not posted)

**Title:** [Bug][client-v5] Schemas implemented against the v5 `Schema` interface never receive the writer’s schema version, and v5 messages don’t expose it (plus v5 API gaps: broker-entry metadata, chunk reassembly and receive-queue settings, assignment events; and an unchecked chunk allocation)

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
5. Expose the broker-entry metadata on the v5 `Message`: `Optional<Long> brokerEntryIndex()` and `Optional<Instant> brokerPublishTime()`. Today only `V5Interop`, which is private, reaches them, and `publishTime()` returns the producer’s time while its doc says the broker’s.
6. Expose chunk reassembly and the receive queue on `StreamConsumerBuilder` and `QueueConsumerBuilder`: the pending-chunked-message limit, the incomplete-chunk expiry, what happens to an evicted message, and the receive-queue size. Today the first three are fixed at 10, one minute and “acknowledge on expiry”. That drops a valid message whenever a consumer stops receiving for a minute or two with a chunked message mid-dispatch. Intermediate chunks return their permits only locally, and permits go back only at half the queue, so dispatch stops mid-message. Reproduced on 5.0.2, on the v5 Stream consumer and on the v4 consumer with its defaults: a consumer that took one message, stalled 150 seconds, then drained lost the chunked message that was cut; with the expiry at 0 nothing was lost. Also consider making the expiry default off for ordered consumers, where an acknowledged partial message is a silent loss.
7. Add an assignment listener to the Stream consumer, as v4’s `ConsumerEventListener` gave Failover subscriptions, so an application can see which segments it holds.
8. Check a first chunk’s `totalChunkMsgSize` against the consumer’s uncompressed limit times its chunk count before allocating the reassembly buffer (`ConsumerImpl:1995-1996`). Today a corrupt or hostile first chunk can claim up to about 2 GB, allocated at once.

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
// 3 consumers on 1 segment, default bucket budget: all active, each key on one consumer, per-key order held.
// 3 consumers on 1 segment, scalableTopicEntryBucketBudget=1 and scalableTopicEntryBucketMaxPerSegment=1: one active, all 60 in order;
//   stop it: another receives the next 60 in order. Budget 1 alone with autoscaling on: rebucketed, all three active.
// Split mid-stream with both settings: parent drained first by one consumer; each child on one consumer, in order; keys in order.
// Chunking (batching off, 5 MB chunks, limit 64 MB): 20/64/70 MB intact in 5/13/15 chunks; 100 MB of zeros in 1 chunk left undelivered,
//   covered by the next cumulative acknowledgement. Chunked ID: 08 03 10 04 30 00 3a 06 08 03 10 00 30 00 (last chunk 3:4, field 7 first chunk 3:0).
// Broker-entry index (V5Interop.v4Message(m).getIndex()): segment 0: 0..5; split children: from 0; merged child: from 0; 3-chunk message: +3.
// Missing topic:// with auto creation off: NotFoundException "Scalable topic not found".
// Stall: first, 1,600 small, 4 chunked x 300 chunks, last; take first, stall 150 s, drain. Broker permits 0 during the stall.
//   default expiry: BIG0001 LOST (v5 Stream consumer, and v4 Failover with 600 small); expiry 0 via the builder's conf: none lost;
//   expiry 0 and receiverQueueSize 10: none lost.
// Two Queue consumers, 20 chunked 1 MB values (64 KB chunks): each value whole on exactly one consumer, 20 of 20.
// MaxDirectMemorySize=64m, 30 x 8 MB incompressible buffered by a stalled consumer: Netty direct 8.6 MB, heap 411 MB, 30 of 30 intact.
// admin.topics().examineMessage on segment://: HTTP 404.
```

## 11. Sources

1. Pulsar 5.0.2 sources jars from Maven Central:
   1. `pulsar-client-api-v5`;
   2. `pulsar-client-v5`: `SchemaAdapter`, `MessageIdV5`, `MessageV5`, `V5Interop`, `V5ExceptionMappings`, `ScalableStreamConsumer`, `ScalableQueueConsumer`, `ScalableConsumerClient`, `ScalableTopicProducer`, `StreamConsumerBuilderV5`, `QueueConsumerBuilderV5`, `ProducerBuilderV5`, `V5ReceiveQueue`, `PulsarClientBuilderV5`, `PulsarClientProviderV5`;
   3. `pulsar-client-original`: `MessageImpl`, `PulsarClientImpl`, `ClientCnx`, `ConnectionPool`, `BinaryProtoLookupService`, `AutoConsumeSchema`, `MultiVersionGenericAvroReader`, `AbstractMultiVersionReader`, `MultiVersionSchemaInfoProvider`, `ConsumerConfigurationData`, `ConsumerBase` (memory limit and queue auto-scaling), `ConsumerImpl` (chunk reassembly, permits, expiry and decompression), `ProducerImpl`, `ChunkMessageIdImpl`, `MemoryLimitController`;
   4. `pulsar-broker`: `SubscriptionCoordinator`, `ConsumerSession`, `ScalableTopicController`, `ScalableTopicService`, `SegmentLayout`, `AutoScalePolicyEvaluator`, `EntryBucketSplits`, `DagWatchSession`, `ServerCnx`, `SharedConsumerAssignor`, `PersistentDispatcherMultipleConsumers`, `admin.v2.Segments`;
   5. `pulsar-common`: `AppendIndexMetadataInterceptor`, `AppendBrokerTimestampMetadataInterceptor`, `PulsarByteBufAllocator`; `pulsar-client-admin-api`: `ScalableTopics`, `SegmentTopicStats`;
   6. `pulsar-broker-common`: `ServiceConfiguration` (`scalableTopicEntryBucketBudget`, `scalableTopicEntryBucketMaxPerSegment`, `exposingBrokerEntryMetadataToClientEnabled`);
   7. `org.apache.avro:avro` 1.12.2: `BinaryDecoder`, `ResolvingDecoder`, `FastReaderBuilder`, `GenericDatumReader`, `GenericData`, `SystemLimitException`, `io.parsing.Symbol`, `util.ByteBufferInputStream`; and Pulsar’s `MessageV5`, `MessageImpl`, `AutoConsumeSchema`, `AbstractStructSchema`, `GenericAvroSchema`, `AbstractMultiVersionReader`, `MultiVersionGenericAvroReader` and `GenericAvroReader`.
2. The `apachepulsar/pulsar:5.0.2` image: `/pulsar/conf/standalone.conf:469`, `/pulsar/conf/broker.conf:906`.
3. The services’ Jib settings and chart: /Users/msollecito/coding/workspace/element-service-example/content/service/starter/build.gradle.kts:47-64, /Users/msollecito/coding/workspace/modulith-example/content/service/starter/build.gradle.kts:45-62, /Users/msollecito/coding/workspace/element-service-example/content/chart/values.yaml:91-94.
4. The v5 client docs and migration guide: https://pulsar.apache.org/docs/client-libraries/java-v5/ and https://pulsar.apache.org/docs/client-libraries/java-migrate-to-v5/
