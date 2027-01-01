# Are there better alternatives to the libraries we use?

> Last updated 28 December 2026, 19:51 GMT. Scope: every library and plugin in the ten catalogs, the container images in /Users/msollecito/coding/workspace/swissknife/container-versions.properties, and what the two service images actually ship (their Jib classpath files, written today). Release dates come from Maven Central and the Gradle Plugin Portal; usage counts come from the source trees (facts excluded, since it’s unwired); one probe compared JSON parsers. It doesn’t repeat what the three sections found about features of the libraries we keep: see [language-build-test.md](language-build-test.md), [messaging-data-identity.md](messaging-data-identity.md) and [http-security-observability-other.md](http-security-observability-other.md).

For most of the stack the current choice is still the best one, and I’d keep it: http4k, Jetty, Avro, kotlinx, Micrometer, swagger-parser, the Atlassian validator, json-sKema, yauaa, the id libraries, Testcontainers and version-catalog-update. The two loudest candidates turned out weaker than expected. Replacing org.json would touch 270 files, and a probe showed kotlinx-serialization is *less* strict than org.json’s strict mode: it accepts a bare `0x1F` and silently keeps the last of two duplicate keys. Nimbus JOSE+JWT would only pay once its 11.0 release ships ML-DSA, which is still a snapshot. Where a change does pay, it’s mostly removal, and I’d suggest five in this order. First, drop Guava: three call sites put it on every classpath, and the JDK and Caffeine cover them. Second, drop semver4j (last released 2019): gradle-plugins exports it onto every repo’s build classpath, and Gradle’s own version constraints do its job. Third, for the owner to weigh: Flyway instead of Liquibase. Our changelog is already plain SQL files, Flyway Community is Apache-2.0, and it locks on Postgres by itself, which would delete our hand-written advisory-lock service and up to eight transitive jars, among them jaxb-api, which the licence policy reviews. Fourth, move the SBOM to the CycloneDX plugin, whose README confirms configuration-cache support. Fifth, spike plain JDBC on virtual threads in place of R2DBC, Reactor and Spring. Separately, the review found four risks nobody asked about, and two are cheap to fix now. Our container updater pins a new Trivy release the moment it appears, which is exactly how the March 2026 compromise spread. And the element-service image runs reactor-netty 1.1.22, from a line that ended in June 2025, built for Netty 4.1 and reactor-core 3.5, next to Netty 4.2 and reactor-core 3.9.

## Ranked: switch or drop

| # | Library | Alternative | Gain | Migration cost | Risk | Verdict |
|---|---|---|---|---|---|---|
| 1 | Guava 33.8.0 | `InetAddress.ofLiteral` and `ClassLoader.getResource` (JDK), Caffeine 3.3.1 for the gateway’s token cache | Guava, `failureaccess` and `listenablefuture` leave every classpath: they reach the images only through our three call sites, since swagger declares Guava test-scoped. The cache can take an injected `Ticker`, where Guava reads the system clock | Three call sites and three build lines | Low. `ofLiteral` accepts forms such as `127.1` that Guava rejects, so pin the accepted inputs with a test | Drop |
| 2 | semver4j 3.1.0 (13 September 2019) | Gradle’s own version constraints for minimum versions; a few lines for the strict `x.y.z` gate | A 2019 jar stops being exported as `api` onto every repo’s build classpath. Minimum versions get compared by Gradle’s ordering, the same one that resolves them | Three files in gradle-plugins | Low | Drop |
| 3 | Liquibase 5.0.5 (FSL-1.1-ALv2) | Flyway Community 13.15.0 (Apache-2.0) | An allowed licence instead of one under review. Flyway’s built-in Postgres advisory lock deletes our 90-line lock service and its tests. Up to eight jars leave the migrator image: `snakeyaml`, `liquibase-slf4j`, and Liquibase’s `opencsv`, `jaxb-api` (CDDL/GPL, reviewed) and commons jars (`collections4`, `text`, `lang3`, `io`; the service image keeps those swagger-parser also needs) | Rename 14 SQL files to Flyway’s versioned names; replace an 82-line migrator with about 15 lines | Low. The history table changes, so existing databases need a one-off baseline | Suggest, for the owner (Liquibase was kept on 28 December) |
| 4 | Hand-written SBOM init script | CycloneDX Gradle plugin 3.6.1 (Apache-2.0) | Its README says it “supports configuration cache, parallel execution, Gradle up-to-date checks, and the build cache”, which settles the language section’s open question. It resolves licences through parent POMs instead of regexes over cache folders | Medium: a convention plugin, and mapping the audit’s configurations to `includeConfigs`/`skipConfigs` | Medium. The audit’s input format changes, so compare one repo’s output first | Switch |
| 5 | git-version 5.2.0 | `providers.exec { commandLine("git", "rev-parse", "HEAD") }` | One fewer plugin in every repo, and a value computed lazily, in a way the configuration cache stores | The two services’ image tags; elsewhere the section already removes it | Low | Drop |
| 6 | Bouncy Castle 1.87 (cryptography module) | JDK 25’s own ML-KEM (`javax.crypto.KEM`), ML-DSA and AES | Standard APIs. No JVM-wide `Security.addProvider` side effect. One provider for JWTs and cryptography, where today JWTs use the JDK’s ML-DSA and cryptography uses BC’s. No size gain, though: Pulsar’s client ships `bcprov` anyway | About five files, plus round-trip tests of stored key encodings | Medium. ML-KEM and ML-DSA private-key PKCS#8 encodings must read back across providers | Switch after round-trip tests; drop the unused `bcpkix` and `bcutil` now |
| 7 | R2DBC (spi, pool, postgresql) and spring-r2dbc | pgjdbc (already shipped for migrations) and HikariCP 7.1.0, run on a virtual-thread dispatcher. Second choice: the Vert.x reactive Postgres client 5.2.5 | About 15 jars fewer (Reactor core, netty and pool; Spring core, beans, tx, r2dbc; the R2DBC trio; coroutines-reactive and -reactor). One Postgres driver and one connection configuration for the application and its migrations. One concurrency model instead of three | Medium: about 300 lines of swissknife SQL utilities and about 800 lines of element-service repositories, plus tests | Medium. Cancelling a coroutine doesn’t interrupt a JDBC call, so statement timeouts are needed. Performance is unmeasured | Spike, after the Reactor alignment fix (risk 2) |
| 8 | Jib Gradle plugin 3.5.6 | Our own configuration-cache-compatible task on `jib-core` 0.28.4 (11 December 2026) | Every build runs with the configuration cache in one Gradle invocation, instead of two. Gradle 10 is unblocked on our side | Medium: about 150 lines, replacing parts of our 350-line convention | Medium. `jib-core` is a 0.x API | Watch the upstream fix (pull request 4535); build this only if it hasn’t landed when Gradle 10 nears |
| 9 | assertk 0.28.1 | Kotest assertions 6.3.0 (Apache-2.0, released 18 December 2026) | A maintained library. assertk last released in April 2024, and its move to an `org.assertk` group, committed in September 2025, was never published | Large: 280 files in 135 modules, 48 of them in published test-utils modules | Low (test-only), but heavy churn | Keep; switch if a Kotlin release breaks assertk or a fix we need doesn’t ship |
| 10 | jose4j 0.9.7 | Nimbus JOSE+JWT 11.0, once released | Our own ML-DSA algorithm class goes; an active project (Nimbus 10.11.1 shipped on 10 December 2026; jose4j had a 30-month gap before 0.9.7) | Small to medium: about 350 lines behind our `JwtProcessor` port | Low. Our tokens already use RFC 9964’s identifiers (`ML-DSA-44/65/87`, key type `AKP`), so tokens don’t change | Keep; revisit when Nimbus 11.0 ships ML-DSA |

Kept, with the reason in brief (details are under the library’s heading further on):

1. **org.json:** the alternatives aren’t stricter, and the switch would touch 270 files.
2. **Jackson in element-service’s persistence:** fold it into the existing serdes only when those adapters next change.
3. **json-sKema:** the only JVM engine with schema introspection that doesn’t collide with the validator’s networknt 2.
4. **swagger-parser and the Atlassian validator:** nothing else on the JVM parses and validates OpenAPI 3.1 at this level.
5. **The log4j bridge:** our own logger is the backend, so there’s no log4j or Logback to choose between.
6. **The Prometheus client:** it’s the library Micrometer’s registry already runs on.
7. **yauaa:** the only maintained user-agent parser.
8. **ulid-creator and ksuid-creator:** the standard library has no ULID or KSUID.
9. **Testcontainers modules and version-catalog-update:** maintained, and nothing better fits.

## Risks found along the way, ranked

| # | Risk | Evidence | Suggested fix | Cost |
|---|---|---|---|---|
| 1 | New container releases are adopted the moment they appear | /Users/msollecito/coding/workspace/swissknife/scripts/update-container-versions.sh:53-65 takes the highest Trivy tag and re-pins its digest. Trivy 0.69.4 to 0.69.6 were malicious from 19 to 23 March 2026 (an infostealer published with stolen credentials, per Docker’s advisory of 23 March). Digest pinning guards against a moved tag, not against a malicious new release that we pin ourselves | A minimum release age (seven days, say) before the updater accepts any image, and the same rule for catalog updates. Check signatures where the publisher signs its images | Small: a date filter on the Docker Hub tag list the script already fetches |
| 2 | The element-service image runs mismatched Reactor libraries | The image carries `reactor-netty-core-1.1.22` (13 August 2024; the 1.1 line ended with 1.1.31 on 10 June 2025; built against Netty 4.1.112 and reactor-core 3.5) next to `reactor-core-3.9.1` and Netty 4.2.18. r2dbc-postgresql 1.1.4, released 18 December 2026, still declares reactor-netty 1.1.22. Reactor’s own BOM, 2026.0.1, pairs reactor-core 3.9.1 with reactor-netty-core 1.4.1 (Netty 4.2.22) | Import `io.projectreactor:reactor-bom:2026.0.1` where the SQL modules are declared (/Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/utils/build.gradle.kts:8) | One line, then the SQL tests |
| 3 | Tests and production run different kotlin-reflect versions | /Users/msollecito/coding/workspace/swissknife/modules/test/utils/build.gradle.kts:16 adds kotlin-reflect 2.5.0 to every test run. Both service images ship `kotlin-reflect-2.1.21.jar` beside `kotlin-stdlib-2.5.0.jar`, pulled by jackson-module-kotlin through http4k’s Jackson format. element-service maps its database JSON with jackson-module-kotlin | Align kotlin-reflect to the Kotlin version in the Kotlin convention (a constraint), so production gets what tests get | One convention line |
| 4 | Two Bouncy Castle providers in the modulith image | jnats 2.27.0 declares `bcprov-lts8on` 2.73.13 at compile scope, so the image holds it beside `bcprov-jdk18on`, with overlapping `org.bouncycastle` classes. The only NATS code is a stub marked “TODO delete after the NATS round-trip will be implemented” (/Users/msollecito/coding/workspace/modulith-example/content/modules/payment-command-endpoint/adapters/driven/nats/src/main/kotlin/sollecitom/services/modulith_example/modules/payment_command_endpoint/adapters/driven/nats/StubbedSendPaymentProcessingResultSubscriber.kt:9). /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/KotlinLibraryConventions.kt:91 already notes the clash | Leave the NATS adapter out of the image until the round-trip exists (principle 7) | A few build lines |

## Details per library

### JSON: org.json, Jackson and json-sKema

1. **Usage.** org.json is imported in 270 files across 44 modules (247 files in 39 production modules) in swissknife, pillar, tools and both services. It’s the published contract: `typealias JsonSerializer<VALUE> = Serializer<VALUE, JSONObject>` at /Users/msollecito/coding/workspace/swissknife/modules/json/utils/src/main/kotlin/sollecitom/libs/swissknife/json/utils/serde/JsonSerializer.kt:6, and its `JsonDeserializer` twin. Serdes call org.json directly (`JSONObject().apply { put(…) }`) plus our `getRequired…` helpers.
2. **Alternatives.** kotlinx-serialization-json 1.13.0 (JetBrains, Apache-2.0, monthly releases), used through `JsonElement`, so no compiler plugin is needed. Or Jackson 3’s tree model, which every service already ships for YAML configuration (through http4k-format-jackson-yaml), and which networknt’s schema validator reads natively.
3. **The probe** (org.json 20261213, kotlinx-serialization-json 1.13.0, JDK 25):

   | Input | kotlinx `parseToJsonElement` | org.json lenient | org.json strict |
   |---|---|---|---|
   | `{"a":1} trailing` | rejected | accepted, drops the tail | rejected |
   | `{a: hello, 'b': 'c'}` | rejected | accepted | rejected |
   | `{"a":1,}` | rejected | accepted | rejected |
   | `{"n":0x1F}` | **accepted, and re-emitted as `{"n":0x1F}`, which isn’t JSON** | accepted as the string `"0x1F"` | rejected |
   | `{"a":1,"a":2}` | **accepted, keeps 2** | rejected (duplicate key) | rejected |
   | 40-digit decimal | kept exactly | kept (trailing zero dropped, same value) | kept |
   | keys `z,y,x,w,b,a` | insertion order | hash order (`a,b,w,x,y,z`) | hash order |

4. **Verdict: keep org.json,** with strict mode at the trust boundaries (recommendation 1 of the HTTP section, in change A). Strict org.json rejects everything the alternatives reject, plus duplicate keys, which are a known source of parser-disagreement attacks. kotlinx’s gains are immutability, insertion-ordered keys and Kotlin builders. They’re real, but they don’t pay for 270 files and a published-contract break. Jackson would need extra features turned on to match (duplicate detection, at least), and its mutable `ObjectNode` fits our style no better. One caveat: org.json’s strict mode had bugs fixed in two consecutive releases (20251224 and 20261213), so the strict helper’s tests should pin each rejection above.
5. **A performance note for the strict helper.** Every schema validation parses with org.json, re-serialises to text and parses again with json-sKema’s own parser (/Users/msollecito/coding/workspace/swissknife/modules/json/utils/src/main/kotlin/sollecitom/libs/swissknife/json/utils/JsonSchema.kt:73). If the helper validates the raw request text, one serialisation disappears from every validated request.
6. **json-sKema 0.33.0** (MIT, one maintainer, a release about every two months). It validates messages in production and backs our `JsonSchema` introspection, which pillar’s schema rules use. It’s used in only three production files (/Users/msollecito/coding/workspace/swissknife/modules/json/utils/src/main/kotlin/sollecitom/libs/swissknife/json/utils/JsonSchema.kt, JsonSchemaUtils.kt beside it, and the response validator), so the seam is narrow if it ever needs replacing. networknt 3.0.9 (Apache-2.0) is the obvious candidate, but the Atlassian validator 3.0.0 pins networknt 2.0.1, so adopting networknt 3 would put two majors on test classpaths. Keep.
7. **Jackson 2.23.1 in element-service** (13 files in five modules: /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/domain/build.gradle.kts:6-7 and the two repository adapters). It maps database JSON columns through jackson-module-kotlin, while the rest of the workspace uses our serdes. Moving these adapters onto the serdes would give one JSON model per service, but the dependency gain is small, because http4k’s YAML configuration keeps Jackson in every image. The stored JSON must read back unchanged. Consider it when the adapters next change.

### JWT: jose4j 0.9.7 against Nimbus JOSE+JWT

1. **Usage.** 15 files, about 350 production lines in four swissknife modules under /Users/msollecito/coding/workspace/swissknife/modules/jwt/jose4j, behind our `JwtProcessor` and issuer ports. It includes our own ML-DSA signature algorithm (/Users/msollecito/coding/workspace/swissknife/modules/jwt/jose4j/utils/src/main/kotlin/sollecitom/libs/swissknife/jwt/jose4j/utils/MLDSAJoseSignatureAlgorithm.kt), with RFC 9964’s identifiers and `AKP` key type (/Users/msollecito/coding/workspace/swissknife/modules/jwt/domain/src/main/kotlin/sollecitom/libs/swissknife/jwt/domain/MLDSA.kt).
2. **Maintenance.** jose4j has one maintainer: 0.9.6 came out on 6 March 2024 and 0.9.7 on 9 September 2026. Nimbus (Connect2id, Apache-2.0) has had 299 releases, the latest 10.11.1 on 10 December 2026. Its blog of 15 December 2026 benchmarks ML-DSA in an 11.0 snapshot whose release is “pending final security reviews”.
3. **Verdict: keep now; switch when Nimbus 11.0 ships.** Today a switch would still need our ML-DSA class, so it buys only maintenance confidence for a rewrite of about 350 lines. Once 11.0 is out, the switch deletes our algorithm class and gets Nimbus’s JWK-set caching with outage tolerance. No token changes, since the identifiers already match the RFC.

### OpenAPI: swagger-parser 2.1.49, the Atlassian validator 3.0.0, json-sKema

1. **Usage.** swagger-parser appears in 54 files across nine modules. It isn’t test-only: the services ship it to serve their resolved specification as JSON or YAML (/Users/msollecito/coding/workspace/swissknife/modules/web/openapi/utils/src/main/kotlin/sollecitom/libs/swissknife/web/openapi/utils/OpenApiEndpoint.kt:6-7, /Users/msollecito/coding/workspace/swissknife/modules/openapi/provider/src/main/kotlin/sollecitom/libs/swissknife/openapi/provider/provider/LocationBasedOpenApiProvider.kt:22). The validator appears in 15 files across four modules, all test-time.
2. **Verdict: keep both.** swagger-parser (84 releases, latest 17 November 2026) is the reference OpenAPI 3.1 parser on the JVM. The alternatives (openapi4j, KaiZen’s parser) are unmaintained. The validator is the only maintained request and response validator with full 3.1 support. The HTTP section’s spike (dropping our response-body workaround) is the improvement here, not a different library.

### semver4j 3.1.0

1. **Usage.** Three files, not the two the language section counted: /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGate.kt:3 and :180-206, /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/update/DependencyVersion.kt:3-40 and :73, and /Users/msollecito/coding/workspace/gradle-plugins/buildSrc/build.gradle.kts:11. It’s exported as `api` at /Users/msollecito/coding/workspace/gradle-plugins/components/base/build.gradle.kts:2.
2. **Maintenance.** The `com.vdurmont` jar dates from 13 September 2019. A maintained fork exists, `org.semver4j:semver4j` 6.2.0 (MIT, 12 December 2026).
3. **Verdict: drop, rather than move to the fork.** The publication gate compares our own strictly `x.y.z` versions, which takes a few lines. `DependencyVersion` compares third-party versions such as `1.0.3.RELEASE`, `33.8.0-jre` and `20261213` by trying semver variants in turn. That ordering can disagree with the one Gradle resolves by. Expressing minimum versions as Gradle constraints (`require`) lets Gradle pick the higher version itself, and retires the comparison altogether (architecture rule 23).

### Guava 33.8.0 and Caffeine

1. **Usage.** Three files in three production modules: /Users/msollecito/coding/workspace/swissknife/modules/core/domain/src/main/kotlin/sollecitom/libs/swissknife/core/domain/networking/IpAddress.kt:3, /Users/msollecito/coding/workspace/swissknife/modules/resource/utils/src/main/kotlin/sollecitom/libs/swissknife/resource/utils/ResourceLoader.kt:3, and /Users/msollecito/coding/workspace/pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayTokenVerifier.kt:23, a `CacheBuilder` with size and expire-after-write.
2. **The HTTP section** already covers the first two (JDK replacements). Caffeine 3.3.1 (Apache-2.0, 75 releases, latest 13 October 2026) is the cache Guava’s own documentation points to. It takes a `Ticker`, so cache expiry can follow an injected clock, as our architecture rule on static side effects asks.
3. **Verdict: drop Guava entirely.** With the gateway on Caffeine, nothing brings Guava into the images, since swagger-parser and swagger-core declare it test-scoped.

### Bouncy Castle 1.87

1. **Usage.** Five files in one module, /Users/msollecito/coding/workspace/swissknife/modules/cryptography/implementation/bouncy-castle: ML-DSA, ML-KEM through BC’s own `KEMGenerateSpec`, AES-GCM and AES-ECB (for our XTS mode), key factories, and a JVM-wide `Security.addProvider` (Providers.kt:15). `bcpkix` and `bcutil` are declared at build.gradle.kts:10-11, but nothing imports their packages.
2. **Alternative.** JDK 25 ships ML-KEM, ML-DSA (both since JDK 24) and AES-GCM, and `javax.crypto.KEM` since 21. XTS isn’t in either provider, so our own XTS stays either way.
3. **Verdict: switch to the JDK’s providers after round-trip tests,** and drop `bcpkix` and `bcutil` now. The gain is in the code, not the size: Pulsar’s client keeps `bcprov` on Pulsar services’ classpaths. The risk is stored keys. ML-KEM and ML-DSA private keys have more than one PKCS#8 form (seed, expanded, or both), so a test should read keys written by BC 1.87 with the JDK, and the reverse, before any stored value depends on it. The HTTP section’s `javax.crypto.KEM` step is the natural first move.

### Logging: the log4j-to-slf4j bridge, against Logback

1. **Usage.** No log4j or Logback API is imported anywhere. Our logger is its own SLF4J provider (843 production lines under /Users/msollecito/coding/workspace/swissknife/modules/logger, `KLogSlf4jServiceProvider`). The bridge exists only because yauaa logs through the log4j API (/Users/msollecito/coding/workspace/swissknife/modules/web/client-info/analyzer/build.gradle.kts:13).
2. **Verdict: keep.** Logback (1.6.10, 17 December 2026) is mature, but adopting it means XML or Groovy configuration outside our typed-settings model, to replace a small backend that works. The bridge is the right way to route yauaa’s logs into it.

### Metrics: the Prometheus client and Micrometer

1. **Usage.** Micrometer appears in 25 files across 11 modules. The Prometheus client is used directly in one file, for content negotiation (/Users/msollecito/coding/workspace/swissknife/modules/web/api/utils/src/main/kotlin/sollecitom/libs/swissknife/web/api/utils/api/PrometheusMetrics.kt:4).
2. **Verdict: keep both.** This isn’t two metrics stacks. `micrometer-registry-prometheus` 1.18 runs on the same `prometheus-metrics` 1.x libraries, and our direct dependency only names one of them explicitly. OpenTelemetry stays as the owner decided.

### Database access: R2DBC and spring-r2dbc

1. **Usage.** 19 files import R2DBC and 20 import Spring, in swissknife’s SQL modules (/Users/msollecito/coding/workspace/swissknife/modules/sql/reactive/utils/build.gradle.kts:8-14, /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/utils/build.gradle.kts:8) and in element-service’s two repository adapters. That’s about 1,800 lines including tests; modulith-example has no SQL. Spring is used for `DatabaseClient` and reactive transactions only (change A already moves Spring Data out).
2. **Maintenance.** r2dbc-spi 1.0.0 dates from 25 April 2022, and nothing since. r2dbc-pool 1.0.3 came after a 26-month gap. r2dbc-postgresql is maintained (1.1.4, 18 December 2026), but it still declares a reactor-netty from a line that has ended (risk 2).
3. **Alternatives:**
   1. *pgjdbc and HikariCP on virtual threads.* pgjdbc (208 releases, already in the images for migrations) and HikariCP 7.1.0 (Apache-2.0). Our Jetty already runs requests on virtual threads, and JDK 24 removed virtual-thread pinning in `synchronized`, so a blocking driver on a virtual-thread dispatcher no longer wastes platform threads. The database pool, not the driver, is what bounds concurrency.
   2. *Vert.x reactive Postgres client 5.2.5.* EPL-2.0 or Apache-2.0, with coroutine bindings. Non-blocking, and fast, but it brings `vertx-core`.
   3. *jOOQ 3.21* (Apache-2.0 for open-source databases) or *Exposed 1.6* (Apache-2.0, with an R2DBC module). Both are query layers. Exposed’s R2DBC module still sits on r2dbc-postgresql, and both add code generation or a DSL we don’t need for about 800 lines of SQL.
4. **Verdict: spike the first option,** behind the existing swissknife SQL API, measuring one repository’s tests and a load run. It removes about 15 jars and two of our three concurrency models, and the application would use the same driver and connection settings as its migrations. Before any spike, align Reactor (risk 2), which is a one-line fix that stands on its own.

### Migrations: Liquibase 5.0.5 against Flyway 13.15.0

1. **Usage.** Four files: /Users/msollecito/coding/workspace/swissknife/modules/sql/migrator/liquibase/src/main/kotlin/sollecitom/libs/swissknife/sql/migrator/liquibase/LiquibaseDatabaseMigrator.kt (82 lines behind our `SqlDatabaseMigrator` port) and /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/migrator/liquibase/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/migrator/liquibase/PostgresAdvisoryLockService.kt (90 lines and a 64-line test). The changelog (/Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/domain/src/main/resources/database/migrations/changelog.yaml) only lists 14 plain SQL files, with no Liquibase changesets, rollbacks or contexts.
2. **Flyway Community** is Apache-2.0 (checked in the 13.15.0 parent POM), with 325 releases, the latest on 16 December 2026, and a core whose dependencies are almost all optional. On Postgres it takes an advisory lock itself, transactional by default, session-level with `postgresql.transactional.lock=false` (Redgate’s documentation), which covers what our lock service does.
3. **What a switch would cost.** The SQL files get renamed to `V1_2_0__create_compliance_plan_table.sql` and so on. The migrator shrinks to `Flyway.configure().dataSource(…).locations(…).load().migrate()`. Existing databases need a one-off baseline, because the history moves from `databasechangelog` to `flyway_schema_history`.
4. **Verdict: a suggestion for the owner.** Liquibase under FSL was approved for our own migrations, and nothing here makes it wrong. Flyway would turn a licence under review into an allowed one, delete our hand-written lock and remove up to eight transitive jars from the migrator image (all eight are listed in its Jib classpath file today), among them jaxb-api 2.3.1, which the policy reviews as CDDL/GPL.

### assertk 0.28.1 against Kotest assertions

1. **Usage.** 280 files in 135 modules, every repo but acme-schema-catalogue. 48 of those files are in published test-utils modules, so customers’ tests would meet it too.
2. **Maintenance.** No release since 17 April 2024. The repository moved to `assertk-org` in December 2025, its last commit. A group change to `org.assertk` was committed in September 2025 but never published: nothing exists at that coordinate on Maven Central. Kotest assertions 6.3.0 (Apache-2.0, 18 December 2026) runs under JUnit without Kotest’s runner, and pulls only its own shared modules, java-diff-utils and kotlin-reflect.
3. **Verdict: keep, with a trigger.** assertk is plain Kotlin with no compiler plugin, so it’s unlikely to break, and a 280-file move buys nothing visible today. I’d switch if a Kotlin release breaks it or a fix we need doesn’t ship. New test-kit assertions should stay thin wrappers, so a later move stays mechanical.

### Ids and user agents: yauaa, ulid-creator, ksuid-creator

1. **Usage.** yauaa is used in one file (/Users/msollecito/coding/workspace/swissknife/modules/web/client-info/analyzer). The id libraries are used in five files in /Users/msollecito/coding/workspace/swissknife/modules/core/domain/src/main/kotlin/sollecitom/libs/swissknife/core/domain/identity, wrapped in our own `ULID` and `KSUID` types.
2. **Verdict: keep all three.** yauaa (116 releases, 8.4.0 on 22 December 2026) is the only maintained Java user-agent parser; uap-java last released in November 2023. Kotlin’s `Uuid` covers UUIDs, which we already use, but not ULIDs or KSUIDs, whose text formats are standards that any compliant library renders the same way. ksuid-creator hasn’t released since December 2023, but it implements a fixed specification in a tiny jar with no dependencies.

### Build plugins: Jib, git-version, version-catalog-update, the SBOM script

1. **Jib 3.5.6** (11 December 2026). It’s still maintained, but configuration-cache support has been an open issue (#3132) since 2021, and a fix pull request (#4535) is open, last updated 12 December 2026. Our convention (/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/jib/JibDockerBuildConvention.kt:118) marks its tasks incompatible, which is why the services build in two Gradle invocations. `jib-core` (0.28.4, 11 December 2026) is the same engine as a library, so our own task could hold only configuration-cache-safe inputs. Dockerfile builds would lose Jib’s reproducible layering. Verdict: watch #4535, and keep the `jib-core` task in reserve for Gradle 10.
2. **git-version 5.2.0.** Only the two services read it, for the commit hash. Verdict: drop, as in the table.
3. **version-catalog-update 1.1.3** (23 December 2026; two releases in two months). Its Gradle 10 problem was fixed in 1.1.3 itself (issue 192), so only Jib still blocks Gradle 10. Renovate would need a hosted repository. Verdict: keep.
4. **The SBOM init script against the CycloneDX plugin 3.6.1.** Verdict: switch, as in the table. It removes the cache-walking POM lookup and the `--no-configuration-cache` exception.

### Libraries that are clearly fine, a line each

1. **Kotlin, kotlinx-coroutines 1.11.0 and kotlinx-datetime 0.9.1:** the platform; nothing competes.
2. **http4k 6.61 and Jetty 12.1:** current, and our whole HTTP layer is built on them.
3. **Avro 1.12.2:** it’s our wire and stored format, so any alternative would change bytes.
4. **Pulsar 5.0.2:** the v5 client migration is decided and designed separately.
5. **jnats 2.27.0:** the official client; see risk 4 for what it brings along.
6. **The Postgres JDBC driver 42.7.15:** the reference driver.
7. **Keycloak authz client 26.0.13 and testcontainers-keycloak 4.4.1:** test-only, and upstream’s own pins.
8. **SLF4J 2.0.20:** the logging façade our provider implements.
9. **Micrometer 1.18.1 and micrometer-java21:** http4k’s metrics integration and virtual-thread metrics.
10. **commons-codec 1.23.0:** used only for BLAKE3, which the JDK lacks, in a small jar with no dependencies.
11. **ClassGraph 6.0.4:** one start-up resource scan, which the JDK has no equivalent for.
12. **SnakeYAML 2.7:** the licence-audit tool and Liquibase’s YAML changelog; it would leave the images with Liquibase.
13. **OpenTelemetry 1.69.1:** kept as the owner decided.
14. **Testcontainers 2.0.5 and its Postgres, Pulsar and Grafana modules:** the standard.
15. **JUnit 6.1.3, the Kotlin Gradle plugin and foojay:** the platform.
16. **The container images (Trivy, Pulsar, Keycloak, Postgres, NATS, Temurin on UBI 10 Minimal):** official images. Switching scanners (Grype, for one) wouldn’t address risk 1, which concerns how any image is updated.

## What I couldn’t verify

1. Whether kotlin-reflect 2.1.21 actually fails on classes compiled with Kotlin 2.5 in production (risk 3). The versions differ; I didn’t run the image.
2. Whether r2dbc-postgresql 1.1.4 runs unchanged on reactor-netty 1.4.1 (risk 2). The SQL tests would show it.
3. Performance of JDBC on virtual threads against R2DBC for our repositories. Unmeasured.
4. Whether ML-KEM and ML-DSA private keys encoded by Bouncy Castle 1.87 read back in the JDK, and the reverse.
5. Nimbus 11.0’s release date and final ML-DSA API.
6. Whether Aqua signs every Trivy release, which risk 1’s signature check would rely on.
7. jose4j 0.9.7’s release notes. They now live in the repository (commit of 9 September 2026), but I couldn’t fetch the file.

## Sources

1. Maven Central `maven-metadata.xml` and POM `Last-Modified` dates for every library named here, and the Gradle Plugin Portal for Jib, CycloneDX, git-version and version-catalog-update, all fetched on 28 December 2026.
2. POMs read for dependencies and licences: flyway-parent and flyway-core 13.15.0, liquibase-core 5.0.5, r2dbc-postgresql 1.1.4, reactor-netty-core 1.1.22 and 1.4.1, reactor-bom 2026.0.1, openapi-request-validator 3.0.0, swagger-parser-v3 2.1.49, swagger-core 2.2.55, jnats 2.27.0, kotest-assertions-core-jvm 6.3.0, json-sKema 0.33.0, org.json 20261213, org.semver4j 6.2.0.
3. Service images: /Users/msollecito/coding/workspace/element-service-example/content/service/starter/build/jib-cache/jib-classpath-file and /Users/msollecito/coding/workspace/modulith-example/content/service/starter/build/jib-cache/jib-classpath-file (both written 28 December 2026).
4. Docker, “Trivy supply chain compromise: what Docker Hub users should know”, 23 March 2026: https://www.docker.com/blog/trivy-supply-chain-compromise-what-docker-hub-users-should-know/
5. Connect2id, “How fast is ML-DSA signing and verification in Nimbus JOSE+JWT?”, 15 December 2026: https://connect2id.com/blog/ml-dsa-performance-with-nimbus-jose-jwt
6. CycloneDX Gradle plugin README: https://github.com/CycloneDX/cyclonedx-gradle-plugin
7. Jib configuration-cache issue and pull request: https://github.com/GoogleContainerTools/jib/issues/3132 and https://github.com/GoogleContainerTools/jib/pull/4535
8. Redgate, Flyway PostgreSQL transactional lock setting: https://documentation.red-gate.com/fd/flyway-postgresql-transactional-lock-setting-277579114.html
9. assertk repository and commits, through GitHub’s API: https://github.com/assertk-org/assertk
10. The JSON probe: a single Java source run on Temurin 25 against org.json 20261213 and kotlinx-serialization-json 1.13.0, in a scratch directory outside the repositories, since deleted.
