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

