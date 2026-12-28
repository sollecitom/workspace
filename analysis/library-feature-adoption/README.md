# Are we using what our upgraded libraries offer?

Written 28 December 2026, 18:44 GMT, from three sections researched against official release notes and checked
against the jars we use:

1. [language-build-test.md](language-build-test.md): JDK, Kotlin, kotlinx, Gradle and its plugins, JUnit, assertk,
   Testcontainers.
2. [messaging-data-identity.md](messaging-data-identity.md): Pulsar, Avro, NATS, Postgres and R2DBC, Keycloak,
   Liquibase.
3. [http-security-observability-other.md](http-security-observability-other.md): http4k, Jetty, OpenAPI validation,
   jose4j, logging and metrics, JSON, ids, and every other catalog entry.

**The answer: partly.** Language upgrades were adopted: context parameters, companion extensions, `kotlin.time`, the
standard `Uuid`, Testcontainers 2's packages, JUnit 6's `suspend` tests. Pulsar 5 was not: the upgrade changed a
version pin and one admin call. Adopting its v5 client isn't possible yet, though, because the v5 `Schema` interface
can't fetch a message's writer schema, which our Avro decoding needs. Elsewhere the gaps are of three kinds rather
than unused new APIs: features we have had all along and never turned on (strict JSON parsing), workarounds an
upgrade made obsolete (response-body validation, a stale Avro suppression), and dependencies with no user that still
ship (coroutine debug tooling, Spring Data, OpenTelemetry). Three deprecations from this update pass need fixing:
`TimeZone.currentSystemDefault()` (kotlinx-datetime 0.9), Avro's `Schema.Parser.addTypes(Map)`, and Gradle 10's
`Task.getProject()` at execution time, which only Jib and version-catalog-update upstream can fix.

## Recommendations, ranked

| # | What | Why | Cost | Section |
|---|---|---|---|---|
| 1 | Parse JSON strictly at trust boundaries (request bodies, the invocation-context header, Pulsar JSON) | The lenient parser accepts trailing garbage, unquoted keys and trailing commas, and the schema check runs after it | One swissknife helper, about six call sites; clients sending malformed JSON get a 400 | HTTP |
| 2 | Stop shipping `kotlinx-coroutines-debug` and the empty `kotlinx-coroutines-jdk8` | Nothing calls them; production images carry ByteBuddy, its agent and JNA 5.9.0 from 2021 | Two lines | Language |
| 3 | Run the service images on the JDK we compile and test on (25, the LTS), with `--enable-native-access=ALL-UNNAMED` | Images follow the newest Temurin (27, not LTS) since 20 November, and Netty's restricted-method warnings are silenced only in tests | Convention change in gradle-plugins | Language |
| 4 | One size limit for request bodies, in the services and the gateway | http4k caps gzipped bodies at 10 MB; plain bodies are unlimited | Small, in pillar and the gateway | HTTP |
| 5 | Delete `newJKSJwtProcessor` | Unused, and the only JWT factory without algorithm constraints or an expiry requirement | Deletion | HTTP |
| 6 | Take the time zone from the caller (kotlinx-datetime 0.9) and use the library's `todayIn` | Fixes the deprecation at four swissknife sites; matches our rule against static side effects | Small API change in swissknife | Language |
| 7 | Fix what Kotlin 2.5's unused-return-value checker flags, then trial its full mode | Five sites today, including a bare `runCatching { container.stop() }` that bypasses the failure policy; full mode makes a dropped sealed result a compile error | Small, then a trial | Language |
| 8 | Name the Atlassian validator's new artifact, `openapi-request-validator-core` | 3.0.0 renamed it; we resolve through a relocation stub, so update passes may stop finding releases | One line | HTTP |
| 9 | Depend on `spring-r2dbc` instead of `spring-data-r2dbc` | Nothing imports Spring Data; four artifacts fewer in every SQL service | Two catalog lines | Messaging |
| 10 | Replace Avro's deprecated `addTypes(Map)` | Identical behaviour; the suppression's reason (Pulsar's Avro) no longer holds | One line | Messaging |
| 11 | Pin the Gradle daemon's JVM to 25 (`updateDaemonJvm`) | It runs on whatever Homebrew installed last; Gradle 9.9 won't support JDK 28 (March 2027) | One generated file per repo | Language |
| 12 | Document that the Pulsar 5 client verifies TLS hostnames by default | A broker certificate without matching names stops connecting | One README sentence | Messaging |
| 13 | Pin the NATS test image to a server version | `alpine3.25` tracks whichever server was published last | Script filter and one constant | Messaging |
| 14 | Spike: drop our response-body validation workaround for validator 3.0.0's OpenAPI 3.1 support | All 14 specs are 3.1; the workaround loses `const`; the JVM-wide `BIND_TYPE_AND_TYPES` property may go too | A spike, then a deletion | HTTP |
| 15 | Remove OpenTelemetry from both services, or finish wiring it (owner) | The SDK ships, the only call is commented out, and a required setting is read by nothing | Small either way | HTTP |

Smaller items, each in its section:

1. Language and build:
   1. `org.gradle.tooling.parallel`.
   2. The obsolete `ExperimentalUuidApi` opt-in.
   3. Call-site `ExperimentalCoroutinesApi` opt-ins moved to the conventions.
   4. git-version removed from the seven repos that never use it.
   5. One test shape.
   6. The CycloneDX plugin instead of the hand-written SBOM script.
2. HTTP and the rest:
   1. http4k's `Status.description` throws on a line break, so a lens failure text could turn a 400 into a 500.
   2. Micrometer 1.18 throws on a meter-name collision at registration, inside a request.
   3. yauaa client hints.
   4. Guava out of `core-domain` via `InetAddress.ofLiteral`.
   5. `javax.crypto.KEM` instead of Bouncy Castle's KEM classes.
   6. A bound on Jetty's virtual-thread concurrency.
3. Messaging: a schema backward-compatibility check in acme-schema-catalogue, using Avro's `SchemaCompatibility`.

## Decisions to record

1. **Stay on Pulsar's v4 client API and regular topics.**
   1. Blockers: the v5 `Schema` can't fetch a writer schema; brokers need `scalableTopicsEnabled=true` even for
      existing topics; our stored message ids and our published `Topic` type have no room for the `topic://` domain.
   2. No service needs elastic topics, and the 1.7× throughput figure comes from one Key_Shared benchmark, while we
      use Failover.
   3. Reopen when v5 can fetch writer schemas, or a service needs elastic topics.
2. **Stay on Gradle 9** until Jib and version-catalog-update stop calling `Task.getProject()` at execution time.

## Owner decisions

1. OpenTelemetry: remove, or finish wiring (item 15).
2. Liquibase 5 is under FSL-1.1-ALv2. The licence policy asks for an explicit business or legal decision before
   shipping it, and element's migrator ships it.

## Change plan

Status: researched; no change started. Pushing waits until these changes land (owner, 28 December 2026).

| Change | Contents | Repo | Status |
|---|---|---|---|
| A | Items 2, 5, 6, 7, 8, 9, 10, 12, 13 and the strict-JSON helper (item 1) | swissknife, one release | Not started; items 1 and 6 get a design review first |
| B | Items 3 and 11, opt-ins, `tooling.parallel`, git-version removal | gradle-plugins and every repo's `gradle.properties` | Not started |
| C | Strict-JSON call sites, body size limits (item 4), OpenTelemetry (item 15, once decided) | pillar, gateway, services | Waits on A |
| D | Response-validation spike (item 14) | swissknife | Not started |
| E | The two decision records | modulith-example plan or each repo's records | Not started |

## Not verified

Listed in each section, chiefly:

1. Whether r2dbc-postgresql 1.1.4 fixes the DNS-resolver leak reported against 1.1.3.
2. Whether the v5 Pulsar client reads our stored v4 message ids.
3. How many warnings Kotlin's full return-value mode raises.
4. jose4j 0.9.7's release notes (the wiki returns 404).
5. Whether `BIND_TYPE_AND_TYPES` is still needed.
