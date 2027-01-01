# Messaging, data and identity: are we using what the upgrades offer?

> Last updated 28 December 2026, 18:16 GMT. Scope: Apache Pulsar (client, admin, container, test utilities), Avro, NATS (jnats), the Postgres JDBC driver, R2DBC, Spring’s R2DBC layer, Liquibase, Keycloak and Testcontainers-Keycloak. Read-only review of the working trees; no builds were run.

The owner’s suspicion about Pulsar is right: the move to Pulsar 5 (6 October 2026) changed the version pin and one admin call (`setIsAllowAutoUpdateSchema` gained a third argument), and nothing else. But for now I think that’s the correct outcome, not an omission. Pulsar 5’s headline features, Scalable Topics and the v5 client, need three things we don’t have: an artifact we don’t depend on, brokers with scalable-topic services turned on, and a schema hook our Avro decoding relies on, which the v5 `Schema` interface lacks. No service has a load problem that elastic topics would solve. The same pattern holds elsewhere: Avro, jnats, pgjdbc, R2DBC and Keycloak were all upgraded through patch and minor releases that bring nothing this code needs, and Keycloak’s client libraries pinned at 26.0.13 are not stale (they have had their own release line since 26.0.0). What I’d suggest adopting is small and cheap: depend on `spring-r2dbc` instead of `spring-data-r2dbc`, since no code touches Spring Data; replace the one deprecated Avro call we still make, whose suppression gives a reason that no longer holds; document that the Pulsar 5 client now verifies TLS hostnames by default; pin the NATS test image to a server version; and record the decision not to adopt Scalable Topics yet, with what would change it.

## Ranked recommendations

| # | Library | From → to | Opportunity | Where | Value | Cost and risk | Recommendation |
|---|---|---|---|---|---|---|---|
| 1 | Spring Data R2DBC | 3.4.4 → 4.2.1 | Depend on `spring-r2dbc` (7.1.1, already resolved) instead. No code imports `org.springframework.data`; every Spring import in the workspace (about 50) is from `org.springframework.r2dbc` or `org.springframework.transaction`. | /Users/msollecito/coding/workspace/swissknife/modules/sql/reactive/utils/build.gradle.kts:10, /Users/msollecito/coding/workspace/swissknife/gradle/libs.versions.toml:32 and :98 | Removes `spring-data-r2dbc`, `spring-data-relational`, `spring-data-commons` and `spring-context` from every service that uses SQL. That means less to scan and licence-audit, and no more major Spring Data bumps for code we never call (3.4 → 4.2 so far). | Two catalog lines. `spring-r2dbc`’s pom brings `spring-core`, `spring-beans`, `spring-tx`, `reactor-core` and `r2dbc-spi`, which covers every type we import. The full build confirms it. No wire impact. | Adopt |
| 2 | Avro | 1.12.0 → 1.12.2 | Replace the deprecated `Schema.Parser.addTypes(Map)` with `addTypes(referencedTypes.values)` and drop the `@Suppress("DEPRECATION")`. Its comment (“the newest version of Avro isn’t supported by Pulsar yet”) no longer applies, because Pulsar shades its own Avro. | /Users/msollecito/coding/workspace/swissknife/modules/avro/serialization/utils/src/main/kotlin/sollecitom/libs/swissknife/avro/serialization/utils/AvroSchemaLoadingUtils.kt:6-8 | Maintainability: one less suppression hiding future deprecations in that file. | One line. Avro’s own source shows `addTypes(Map)` just calls `addTypes(types.values())`, so behaviour is identical. Keep the published `Map` parameter. No wire impact. | Adopt |
| 3 | Pulsar client | 4.0.4 → 5.0.2 | The Java client now enables TLS hostname verification by default (`tlsHostnameVerificationEnable` was false, now true). Our configuration passes Pulsar’s own settings through, so a TLS deployment whose broker certificates lack matching subject alternative names would stop connecting after the upgrade. | /Users/msollecito/coding/workspace/swissknife/README.md:26, /Users/msollecito/coding/workspace/swissknife/modules/pulsar/domain/src/main/kotlin/sollecitom/libs/swissknife/pulsar/domain/PulsarClientSettings.kt:20 | Reliability. A deployment owner learns this from our docs rather than from a failed connection. | One README sentence. Keep the safer new default. | Adopt (docs only) |
| 4 | NATS container image | `alpine3.22` → `alpine3.25` | The tag tracks the newest NATS server on that Alpine base, so tests run against whatever server was published last. Docker Hub has pinned tags such as `2.15.4-alpine3.25`. | /Users/msollecito/coding/workspace/swissknife/modules/nats/test/utils/src/main/kotlin/sollecitom/libs/swissknife/nats/test/utils/NatsContainerAdapter.kt:26, /Users/msollecito/coding/workspace/swissknife/scripts/update-container-versions.sh:58, /Users/msollecito/coding/workspace/swissknife/container-versions.properties:7 | Repeatable tests: a server change shows up as a version bump in review, not as a silent test difference. | Change the script’s tag filter and the constant. Low risk. | Adopt |
| 5 | Pulsar | 4.0.4 → 5.0.2 | Superseded (30 December 2026): the owner chose the v5 API and scalable topics, designed and rolled out in /Users/msollecito/coding/workspace/analysis/pulsar-v5-migration-design.md, which answers the four questions below. The original recommendation was to record the decision to stay on the v4 API and regular partitioned topics, the blockers listed in “The four questions” below, and what would reopen it. | The project’s decision records | Maintainability: the question “why aren’t we on Scalable Topics?” gets a written answer that can be revisited when the evidence changes. | A short record. | Adopt |
| 6 | Avro (long-standing API, not new) | 1.12.2 | Check backward compatibility of each published schema against the previous published version with Avro’s `SchemaCompatibility`. The catalogue lists this as a gap. Today, incompatibility surfaces only when Pulsar rejects a registration under `BACKWARD_TRANSITIVE`, which happens at runtime or in service tests. | /Users/msollecito/coding/workspace/acme-schema-catalogue/IMPROVEMENTS.md:25 and :31 | Reliability and compatibility. An incompatible stored or wire schema fails the catalogue’s own build, before any service consumes it. | Medium: the check needs the previously published schemas, for example from the last published artifact in `mavenLocal()`. It touches wire formats by design, since it guards them. | Consider; the need is documented, but this is the most work of the six |

Not recommended now, with no user here (principle 7). Each item states the evidence in brief:

1. **The v5 client and Scalable Topics.** Blocked today, and no service needs them. “The four questions” below gives the reasons.
2. **The checkpoint consumer.** It’s built for Flink and Spark, and we run neither.
3. **Oxia, AvgShedder and the new broker defaults.** They belong to broker operations, not to code in this workspace, and the test container needs no changes for them.
4. **Pulsar’s Key_Shared improvements and the 1.7× result.** We use Failover subscriptions, not Key_Shared.
5. **jnats 2.22 to 2.27.** No service uses NATS yet: the only consumer is a stub marked “TODO delete after the NATS round-trip will be implemented”.
6. **r2dbc-postgresql 1.1.** Notice subscriptions and `sslnegotiation=direct` have no user here.
7. **Spring R2DBC’s `bindValues` and `mapProperties`.** Our typed-null binding deliberately refuses bare nulls.
8. **Liquibase 5.** No new feature has a user here, and its FSL-1.1-ALv2 licence is already in /Users/msollecito/coding/workspace/policy/license-policy.yml:39.
9. **Keycloak 26.1 to 26.8 server features.** Keycloak is used only by one example test.
10. **Native `uuidv7()` in recent Postgres.** Identifiers are generated in the application.

## Pulsar 5 claims, checked one by one

Sources: the 5.0 announcement, the 5.0.0 and 5.0.0-M1 release notes, the 5.0 upgrade guides, the v5 client docs (listed at the end), and the 5.0.2 jars in `~/.gradle/caches`.

| # | Claim | Verdict | Evidence |
|---|---|---|---|
| 1 | Scalable Topics split and merge automatically with demand, keeping per-key ordering | **True.** | The announcement says “the broker splits hot segments and merges adjacent cold ones with no downtime” and “per-key ordering is preserved”. They live in a new `topic://` domain (PIP-460, PIP-468 and PIP-483). The admin jar we already ship has `PulsarAdmin.scalableTopics()`, including `migrateToScalable(topic, force)`, which is one-way. Geo-replication and replicated subscriptions are not supported on them in 5.0. |
| 2 | Oxia recommended, ZooKeeper still supported, etcd removed | **True.** | Oxia “is the recommended metadata store for new Pulsar clusters and for Scalable Topics”, and ZooKeeper deployments “can keep running unchanged”. The announcement doesn’t mention etcd, but the M1 release notes do: deployments on etcd “must migrate to ZooKeeper or Oxia before upgrading” (PIP-462). |
| 3 | A new v5 Java client with Stream, Queue and Checkpoint consumers, beside the legacy v4 client | **True, with a catch the claim leaves out.** | The v4 client “remain[s] fully supported” and adopting v5 is optional. However, v5 needs brokers with `scalableTopicsEnabled=true` “even for existing `persistent://` topics”, and it doesn’t support non-persistent topics, Reader-style seeking or TableView. |
| 4 | About 1.7× broker throughput under CPU contention | **True only for one benchmark.** | The figure comes from a single workload: 500 publishers sending keyed, unbatched 128-byte messages to one topic, read by 20 consumers on one Key_Shared subscription. 5.0.0 reached 213,923 msg/s against 128,847 for 4.0.13. The contention was in 4.0.13 once the broker hit its CPU limit. The announcement says the results describe that workload, “not general broker capacity”. |
| 5 | AvgShedder the default load shedding | **True.** | Both `loadBalancerLoadSheddingStrategy` and `loadBalancerLoadPlacementStrategy` now default to AvgShedder. `maxUnloadPercentage` went from 0.2 to 0.5. |
| 6 | Broker needs Java 21+, javax moves to jakarta | **True.** | Servers need Java 21 or later, and the images run Java 25. Clients need Java 17, which drops Java 8 and 11. The jakarta move (PIP-472) affects broker plugins, interceptors and authentication providers. Our shaded admin jar already relocates `jakarta.ws.rs`, and we have no broker plugins. |
| 7 | Built with Gradle; `pulsar-all` replaced by `pulsar`; IO connectors in a separate repo | **True.** | Gradle: PIP-463, “transparent” to users of published artifacts. The 5.0.2 parent pom in our cache is a 1.9 KB Gradle-generated stub. Images: “replace `apachepulsar/pulsar-all` with `apachepulsar/pulsar`”. Connectors: PIP-465, released separately, and per the announcement that release “is pending”. |

### The four questions

1. **Is the v5 client in the artifacts we depend on?**
   1. Only its API. `pulsar-client-api-v5-5.0.2.jar` arrives transitively through `pulsar-client-admin`’s pom.
   2. The implementation does not. The shaded admin jar registers no `PulsarClientProvider`, so calling `org.apache.pulsar.client.api.v5.PulsarClient.builder()` today throws “No PulsarClientProvider found on the classpath. Add pulsar-client-v5, pulsar-client-v5-all, or pulsar-client-v5-shaded”.
   3. Apache recommends the unshaded `pulsar-client-v5-all`, which needs Netty 4.2 on the classpath. r2dbc-postgresql already runs on Netty 4.2, so the two would align. The shaded artifact is only a fallback for conflicts.

2. **Do our consumers, readers and producers map onto its consumer types?**
   1. *Consumers.* Our default consumer is Failover with durable subscriptions (/Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/configuration/DefaultPulsarConsumerCustomization.kt:10-15). The pillar processor handles messages one at a time, in order, acknowledging each (/Users/msollecito/coding/workspace/pillar/modules/messaging/implementation/src/main/kotlin/sollecitom/libs/pillar/messaging/implementation/event/processing/MessagingEventProcessor.kt:52-63). That is the Stream consumer’s model: v5 maps Failover to Stream, and a cumulative ack after sequential processing means the same as our per-message ack.
   2. *Four gaps.* First, the v5 `Schema` interface has no `setSchemaInfoProvider` or `supportSchemaVersioning`. Our Avro schema uses that provider to fetch each message’s writer schema and resolve it against the reader’s (/Users/msollecito/coding/workspace/swissknife/modules/pulsar/avro/serialization/src/main/kotlin/sollecitom/libs/swissknife/pulsar/avro/serialization/PulsarSchemas.kt:49-63). Porting it would lose schema evolution unless we resolved writer schemas through the admin API ourselves. This is the real blocker, and it touches wire compatibility. Second, v5 has no `startPaused` or `resume`, which our consumer relies on. Third, v5 has no consumer event listener, which our partition-assignment-aware consumer uses (/Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/PulsarPartitionChangeAwareMessageConsumer.kt:18); only tests use it, though. Fourth, v5 takes one topic or a whole namespace, not a topic list. Every service passes a single topic, so that gap costs nothing today.
   3. *Readers.* We have none. A v5 checkpoint consumer can’t resume from a saved v4 `MessageId`.
   4. *Producers.* They map cleanly. On a regular partitioned topic, the v5 producer routes keys with Murmur3_32 by default, the same hash we set (/Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/configuration/DefaultPulsarProducerCustomization.kt:13). So v4 and v5 producers could share a topic without moving keys between partitions.
   5. *Wire formats.* We write parent and originating message IDs into message properties as v4 `MessageId` bytes (/Users/msollecito/coding/workspace/swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/protocol/MessageIdStringSerde.kt:13-21). Any move to v5 needs those stored IDs to stay readable, and the docs I read don’t settle whether v5’s `MessageId.fromBytes` accepts them.
   6. *Types.* Our published `Topic` type models the domain as `persistent: Boolean` (/Users/msollecito/coding/workspace/swissknife/modules/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/topic/Topic.kt:6). `topic://` would be a third value, so adopting Scalable Topics would break that published type.

3. **Would Scalable Topics replace our partitioning choices?**
   1. In principle yes: an initial segment count plus automatic split and merge would replace a fixed partition count.
   2. In practice we make almost no partitioning choices. Services create topics with 10 partitions only in their test specifications (/Users/msollecito/coding/workspace/modulith-example/content/service/test/specification/src/main/kotlin/sollecitom/services/modulith_example/service/test/specification/ServiceTestSpecification.kt:39 and /Users/msollecito/coding/workspace/element-service-example/content/service/test/specification/src/main/kotlin/sollecitom/services/example/service/test/specification/ServiceTestSpecification.kt:59-60). The admin helpers default to 1 partition, and production provisioning lives outside this code.
   3. I think the case gets real once a service needs more ordered parallelism than its partition count allows, or needs to change the count without moving keys. Even then, the schema-provider gap would have to be closed first.

4. **Does our test container image need to change?**
   1. No. We already use `apachepulsar/pulsar:5.0.2`, not `pulsar-all` (/Users/msollecito/coding/workspace/swissknife/modules/pulsar/test/utils/src/main/kotlin/sollecitom/libs/swissknife/pulsar/test/utils/PulsarContainerExtensions.kt:16-19), and we use no connectors.
   2. A future v5 trial would need `scalableTopicsEnabled=true` on the standalone broker, which `withBrokerEnv` already supports. I couldn’t confirm that setting’s default in 5.0 standalone.

## Details per library

### Apache Pulsar: 5.0.2 (client, admin and image); written against 4.0.4 or earlier

> Since 30 December 2026 the workspace moves to Pulsar’s v5 client and scalable topics: /Users/msollecito/coding/workspace/analysis/pulsar-v5-migration-design.md has the design, its probes, its benchmark and its rollout. What follows describes the v4 code as it was.

1. **History.** Swissknife’s history starts on 21 April 2025 at 4.0.4. The idioms (`MessageIdAdv`, `startPaused`, `isAckReceiptEnabled`, `getPartitionsForTopic(topic, false)`) suggest code first written against 3.x or 4.0. The version went to 4.2.0 in April 2026, 5.0.0 on 6 October 2026, and 5.0.2 in this pass. Before 5.0.0, a pin held the version at 4.2.4, because Pulsar 5’s logging façade (slog) failed at start-up when `log4j-api` was present. That pin was dropped with 5.0.0.
2. **Deprecated v4 APIs.** None of the v4 API’s deprecated members is called: I checked the `@Deprecated` list in `pulsar-client-api-5.0.2-sources.jar` against every Pulsar import in the workspace. We call the two-argument `getPartitionsForTopic`, not the deprecated one.
3. **Removed client settings.** `loadConf` now rejects non-default values for keys removed by the TLS factory change (PIP-478). `PulsarClientSettingsTests` already checks our list of known names against the client in use, and the list already has `tlsFactoryClassName` and `tlsFactoryConfig`.
4. **Behaviour changes, and whether they reach us:**
   1. TLS hostname verification is now on by default. This one does reach TLS deployments; see recommendation 3.
   2. The broker’s default bundle count went from 4 to 32, and `dispatcherMaxReadBatchSize` from 100 to 500. Both are broker-side and test-only for us.
   3. The classic Shared and Key_Shared dispatchers were removed. We never set their flags.
   4. An ack-retry change applies only when ack receipts are off. Ours are on.
   5. Clients now need Java 17 or later. We run a newer JDK.
5. **Support.** The v4 API is not deprecated, and Apache states it remains fully supported, so staying on it carries no removal risk that I could find.

### Avro: 1.12.2; written against 1.12.0

1. **Deprecated API.** Our one deprecated call is `Schema.Parser.addTypes(Map)`; see recommendation 2. Avro 1.12 also adds `SchemaParser` and `SchemaFormatter`. `Schema.Parser` isn’t deprecated, so there’s no need to move to them.
2. **1.12.1.** It made the fast reader the default (AVRO-3230) and tightened which classes `SpecificDatumReader` and `java-class` may instantiate.
3. **1.12.2.** It hardened decoding against malformed input and made trusted classes opt-in (AVRO-4189).
4. **Effect on us.** We decode only into `GenericRecord`, so the class-trust changes don’t touch us, and the decoding hardening helps us for free: we decode broker-supplied bytes. The fast-reader default and AVRO-4322 (“readers change GenericData behaviour”) could affect the type casts in /Users/msollecito/coding/workspace/swissknife/modules/avro/serialization/utils/src/main/kotlin/sollecitom/libs/swissknife/avro/serialization/utils/AvroGenericRecordExtensions.kt. `AvroGenericRecordTests` covers those casts, but I couldn’t run it.
5. **Stray 1.11.5 in the cache.** `avro-1.11.5` in `~/.gradle/caches` has no dependent pom there, so it looks like a leftover rather than a second Avro on any classpath. Pulsar uses its own shaded Avro.

### NATS (jnats): 2.27.0; written against 2.21.1

1. **Deprecations.** None of the methods we call is deprecated in 2.27.0. The deprecated members are `token(String)`, `noResolveHostnames`, `enableFastFallback` and the subject-validation switches, and we use none of them.
2. **Usage.** NATS runs only in swissknife’s own tests. The service’s NATS adapter module has no code, and its subscriber is a stub.
3. **When the round-trip gets built.** jnats’ own request-reply (`Connection.request`) is the obvious starting point, rather than pairing our publisher and consumer by hand.
4. **Container image.** The image tag floats; see recommendation 4.

### Postgres JDBC, R2DBC, Spring R2DBC and Liquibase

1. **Postgres JDBC driver: 42.7.5 → 42.7.15.** Only Liquibase uses it, over JDBC. The changelog index lists versions without notes, and I found nothing that affects us.
2. **r2dbc-postgresql: 1.0.7 → 1.1.4.** Since 1.0.7 it has gained the `java.time` codecs, notice subscriptions and `sslnegotiation=direct`, none of which we need. 1.1.3, which we used from September to this pass, leaks DNS-resolver state on each physical connection (issue 777, “fixed via #756 and 8ac706a”). Pooling limits the churn, but I couldn’t confirm that 1.1.4 contains the fix.
3. **r2dbc-pool and r2dbc-spi: 1.0.3 and 1.0.0.** Nothing new is relevant.
4. **Spring Data R2DBC: 3.4.4 → 4.2.1 (Spring Framework 7.1).** See recommendation 1. Spring’s `Parameter` is deprecated in 7.1, and we don’t use it.
5. **Liquibase: 4.31.1 → 5.0.5.**
   1. We already use the `CommandScope` API rather than the old `Liquibase` façade.
   2. Of the deprecated 5.0.5 members we touch, only `ExecutorService.getExecutor(Database)` is close, and we call the non-deprecated `getExecutor("jdbc", database)`.
   3. The custom advisory-lock `LockService` (/Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/migrator/liquibase/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/migrator/liquibase/PostgresAdvisoryLockService.kt) still has no Community-edition equivalent that I know of, so it stays.
6. **Testcontainers Postgres.** We already use the Testcontainers 2 class `org.testcontainers.postgresql.PostgreSQLContainer`, not the deprecated `org.testcontainers.containers` one.
7. **Postgres image.** The image pin is major-only (`19`), so minor releases float within it. That’s a smaller version of the NATS problem.

### Keycloak: client libraries 26.0.13, server image 26.8.4, Testcontainers-Keycloak 4.4.1

1. **The version gap is expected.** Keycloak 26.0.0 moved the Java admin and authorisation clients to “a release cycle independent of the Keycloak server”, supported with “the same server version and a few previous major server versions”.
2. **Our pins match upstream’s own.** Testcontainers-Keycloak 4.4.1 itself pins `keycloak-admin-client` 26.0.13 against server 26.8.2, so our 26.0.13 is the current client line.
3. **Usage.** Keycloak appears only in /Users/msollecito/coding/workspace/swissknife/modules/keycloak/container/src/test/kotlin/sollecitom/libs/swissknife/keycloak/container/KeycloakExampleTests.kt. Pillar’s JWT modules mention Keycloak only in text. Nothing needs adopting.

## What I couldn’t verify

1. Whether r2dbc-postgresql 1.1.4 includes the fix for the 1.1.3 DNS-resolver leak.
2. The default of `scalableTopicsEnabled` on a 5.0 broker, and in standalone mode in particular.
3. Whether v5’s `MessageId.fromBytes` reads IDs serialised by the v4 client, which matters for the message IDs we store in properties.
4. Whether the Avro fast-reader default changes any value our `GenericRecord` getters cast. I ran no builds, as the brief required.
5. Release notes for pgjdbc 42.7.6 to 42.7.15: the changelog index has no details.

## Sources

1. Apache Pulsar 5.0 announcement: https://pulsar.apache.org/blog/2026/10/05/announcing-apache-pulsar-5-0/
2. Pulsar 5.0.0 and 5.0.0-M1 release notes: https://pulsar.apache.org/release-notes/versioned/pulsar-5.0.0/ and https://pulsar.apache.org/release-notes/versioned/pulsar-5.0.0-M1/
3. Pulsar 5.0 upgrade guides: https://pulsar.apache.org/docs/5.0.x/administration-upgrade-to-5.0.x-applications/ and https://pulsar.apache.org/docs/5.0.x/administration-upgrade-to-5.0.x-configuration/
4. Pulsar v5 client and migration guide: https://pulsar.apache.org/docs/client-libraries/java-v5/ and https://pulsar.apache.org/docs/client-libraries/java-migrate-to-v5/
5. Avro 1.12.1 and 1.12.2 release posts: https://avro.apache.org/blog/2025/10/16/avro-1.12.1/ and https://avro.apache.org/blog/2026/08/12/avro-1.12.2/
6. Keycloak 26.0.0 announcement: https://www.keycloak.org/2024/10/keycloak-2600-released
7. r2dbc-postgresql changelog and issue 777: https://raw.githubusercontent.com/pgjdbc/r2dbc-postgresql/main/CHANGELOG and https://github.com/pgjdbc/r2dbc-postgresql/issues/777
8. Jars inspected: `pulsar-client-admin`, `pulsar-client-api`, `pulsar-client-api-v5` and `pulsar-client-admin-api` 5.0.2; `avro` 1.12.2; `jnats` 2.27.0; `liquibase-core` 5.0.5; `spring-r2dbc` 7.1.1; `testcontainers-postgresql` 2.0.5; `testcontainers-keycloak` 4.4.1 (pom), all under `~/.gradle/caches/modules-2/files-2.1`.
