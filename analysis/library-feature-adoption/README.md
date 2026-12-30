# Are we using what our upgraded libraries offer?

Written 28 December 2026, 18:44 GMT, from three sections researched against official release notes and checked
against the jars we use:

1. [language-build-test.md](language-build-test.md): JDK, Kotlin, kotlinx, Gradle and its plugins, JUnit, assertk,
   Testcontainers.
2. [messaging-data-identity.md](messaging-data-identity.md): Pulsar, Avro, NATS, Postgres and R2DBC, Keycloak,
   Liquibase.
3. [http-security-observability-other.md](http-security-observability-other.md): http4k, Jetty, OpenAPI validation,
   jose4j, logging and metrics, JSON, ids, and every other catalog entry.
4. [alternatives.md](alternatives.md): better alternatives to the libraries we use. Most choices stay best; the gains
   are mostly removals (Guava, semver4j, git-version, unused Bouncy Castle jars), two version mismatches in the
   images (reactor-netty, kotlin-reflect), and a supply-chain gap (updates adopt a release the moment it appears).
   org.json and jose4j stay: kotlinx-serialization is less strict, and Nimbus lacks a released ML-DSA.

**The answer: partly.** Language upgrades were adopted: context parameters, companion extensions, `kotlin.time`, the
standard `Uuid`, Testcontainers 2's packages, JUnit 6's `suspend` tests. Pulsar 5 was not: the upgrade changed a
version pin and one admin call. Adopting its v5 client isn't possible yet, though, because the v5 `Schema` interface
can't fetch a message's writer schema, which our Avro decoding needs. Elsewhere the gaps are of three kinds rather
than unused new APIs: features we have had all along and never turned on (strict JSON parsing), workarounds an
upgrade made obsolete (response-body validation, a stale Avro suppression), and dependencies with no user that still
ship (coroutine debug tooling, Spring Data, OpenTelemetry). Three deprecations from this update pass need fixing:
`TimeZone.currentSystemDefault()` (kotlinx-datetime 0.9), Avro's `Schema.Parser.addTypes(Map)`, and Gradle 10's
`Task.getProject()` at execution time, which only Jib upstream can fix (version-catalog-update 1.1.3 fixed its call).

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

1. **Adopt the Pulsar v5 client and its semantics** (owner, 28 December 2026). The section's blocker, Avro
   writer-schema decoding, holds only for a schema we write against the v5 `Schema` interface: the v5 client wraps it
   in `V4SchemaWrapper`, which reports no versioning, so `decode` always gets a null version. Pulsar's own
   `Schema.generic(SchemaInfo)` keeps versioning and resolves the writer schema into ours as the reader, and
   `nativeObject()` gives the Avro `GenericRecord` our serdes take (traced in 5.0.2's sources; a probe against a real
   broker is part of the design). Design: [../pulsar-v5-migration-design.md](../pulsar-v5-migration-design.md).
2. **Stay on Gradle 9** until Jib stops calling `Task.getProject()` at execution time (version-catalog-update 1.1.3 already stopped). Recorded as decision 14 in modulith-example's docs/gradle-configuration-speed-plan.md (change E, landed 30 December 2026).
3. **K-b's decisions, deleted public APIs and departures from its design**, recorded when K-b lands: the decision
   records and the as-built list in [../backlog-k-design.md](../backlog-k-design.md) (sections “Decision records” and
   “As built: deleted public APIs and departures from this design”).

## Owner decisions

1. OpenTelemetry: keep as it is for now (owner, 28 December 2026).
2. Liquibase 5 under FSL-1.1-ALv2: approved for migrating our own databases only (owner, 28 December 2026), recorded in
   /Users/msollecito/coding/workspace/policy/license-policy.yml.
3. Flyway instead of Liquibase: approved by the owner (“as long as it works well”), change L. Suggested, and approved by the owner as a spike of JDBC with HikariCP on virtual threads
   instead of R2DBC (about 15 jars fewer; coroutine cancellation doesn't stop a running query).
4. Items 1, 4, 5, 8 and 14 approved explicitly (owner, 28 December 2026); the rest approved as unmarked.

## Change plan

How the work runs (lead's decision, 29 December 2026, after the machine overloaded and the owner had to stop the terminal): one Gradle or Docker job at a time across all agents, run with `--max-workers=2`, beside at most one read-only agent. Other agents share the machine (owner, 29 December 2026), so a heavy job starts only while the one-minute load is below the core count (11), and runs with `--max-workers=1` while the load is high. `fseventsd` was at 99% CPU from the build churn of many parallel worktree builds, amplified by the endpoint scanners.

## Where things stand (30 December 2026, 00:26 GMT)

1. **Landed on local main, nothing pushed:** L (Flyway, swissknife 1.0.99), A (1.0.100), 1.0.101 (Jackson CVEs, log redaction), C (pillar 1.0.68 and the services), G2 (swissknife 1.0.102, pillar 1.0.69), 1.0.103 (plain-log escaping), JDBC rollout steps 1 and 2. The owner pushes after review.
2. **G1/B/H landed** (29 December 2026, review confirmed after three rounds): gradle-plugins 1.0.63 published; swissknife, pillar, both services, examples, tools, lattice, acme-schema-catalogue and workspace on the tested heads, with the consumers on swissknife 1.0.103 and pillar 1.0.69. Every SBOM matches the old snapshot (1,447 audit and 1,218 shipped coordinates), the licence audit is clean. Pillar main carries build-only changes not yet published; they ship with the next pillar release. facts stays on branch `library-adoption-g1` (its main doesn't build: gradle-plugins 1.0.43 is gone from Maven Local).
3. **Also landed:** swissknife 1.0.104 (OpenAPI 3.x only: the Swagger 2 converter, swagger-core 1.6 and Guava are off the validator's classpath; a Swagger 2 spec is refused), and gradle-plugins 1.0.64, which fixes a regression G1 introduced: the publication gate read the root project's `unspecified` version and refused every publish. swissknife and pillar use 1.0.64; the other repos pick it up through their catalog update. Proposal for the owner: a change that touches publishing runs a real publish in its final check. Kept worktrees: the two `*-jdbc-spike` ones (the switch design cites them) and `facts-g1`.
4. **Combined landing done (29 December 2026, 21:51 GMT):** published gradle-plugins 1.0.66, acme-schema-catalogue 1.0.22, swissknife 1.0.105, pillar 1.0.70 and lattice 1.0.46; tools, examples, modulith-example and element-service-example on their tested heads; workspace scripts (K3, K4) merged. Every repo built once, both services' image checks green (12 and 17 container tests, Trivy), licence audit clean (0 denied, 59 to review). It carried JDBC steps 4–6, J1–J4, J1b, J1c, json-utils, J6–J8, Pulsar steps 1–4 and K2–K4.
5. **K-b and JDBC follow-ups landed (30 December 2026):** published acme-schema-catalogue 1.0.23, swissknife 1.0.106 (K-b plus `jdbc-refused-dispatch`) and pillar 1.0.71; modulith-example and element-service-example on their tested heads. Every failure is a typed `application/problem+json` body, read leniently and bounded; three reviewers confirmed. One build per repo: swissknife 1,375 tests, pillar 1,839, modulith 76 plus 12 container tests, element 536 plus 17, Trivy green, licence audit 0 denied.
6. **Running now:**
   1. Pulsar v5 (F): steps 5 and 6 approved by both reviewers once a small fix round is in (queued behind step 7; no build of its own); step 7 (client, producer, consumer on v5) building; then steps 8 to 11 and 13. Steps 6 to 9 land together.
   2. Pulsar steps 5–7 rebase onto the K-b landing and take swissknife 1.0.107 onwards.
   3. J: J5 waits on pillar messaging (Pulsar step 7); J9 (the build check) and J10 wait on F's steps 6 to 9.
   4. Waiting on the owner: K-a (concurrency bound and read deadline); the lead recommends dropping it.
7. **How the work runs:** one heavy job at a time, started only while the one-minute load is below 25 (owner, 29 December 2026: build less, one build at a time, build once at the end of each batch); other agents share the machine.

| Change | Contents | Repo | Status |
|---|---|---|---|
| A | Items 2, 5, 6, 7, 8, 9, 10, 12, 13, the strict-JSON helper (item 1, validated with jackson-core's streaming parser), the body size limit (item 4, default `1MiB`) and the non-suspending failure policy | swissknife, one release | Landed on local main 28 December 2026 as swissknife 1.0.100 (`3fab136`, published); full build green |
| B | Items 3 and 11, opt-ins, `tooling.parallel`, git-version removal | gradle-plugins and every repo's `gradle.properties` | Running with G's build-logic half (G1) |
| C | Strict-JSON call sites (pillar's `LogsAssertions`, element's base64-cursor filters), silent number narrowing (element `IndexJsonSerde`, pillar `MonthAndYearJsonSerde` and `IntegerToggleValueJsonSerde`), body size limits wired into pillar's `GunZip` and the services' configuration tests, one shared lens-failure handler (http4k's status text throws on a line break) | pillar, gateway, services | Landed on local main 29 December 2026 in six repos (pillar `22393a1` as 1.0.68, element `a63b7af`, modulith `8fe84c5`, examples, tools, lattice); review confirmed after a fix round (one gzip member only, fixed refusal bodies, 408 and 413 declared). Pillar 1.0.68 to be published when the heavy-job slot frees. The confirm found log injection through the plain log format, fixed at the root in swissknife 1.0.103 (branch `plain-log-escaping`), which pillar's G2 step moves onto |
| D | Response-validation spike (item 14) | swissknife | Folded into A |
| E | Gradle 9 decision record | modulith-example plan | Landed 30 December 2026 as decision 14: Jib 3.5.6 alone blocks Gradle 10 (jib issues 4468 and 3132, pull request 4535 open) |
| F | Pulsar v5 adoption: native scalable topics, no migration (no data exists); design at ../pulsar-v5-migration-design.md | swissknife, pillar, services, examples | Revised for the owner's answers (29 December 2026): per-segment order by broker settings, chunking with a 64 MB limit, the PIP-70 broker entry index exposed per segment, no test or scenario breaks under either order mode. Both reviewers re-reviewing. Waits on the owner for one deletion: the partition-assignment-aware consumer (v5 has no assignment listener) |
| G | From alternatives.md: align reactor-netty with `reactor-bom` 2026.0.1 and kotlin-reflect with the Kotlin version; drop Guava (JDK, and Caffeine for the gateway's token cache), semver4j (Gradle's version constraints), bcpkix and bcutil; keep the stub NATS adapter out of the modulith image | swissknife, gradle-plugins, pillar, services | Two halves. G1 build logic done across 11 repos (gradle-plugins `2921057` as 1.0.63): semver4j replaced by Gradle metadata rules, git-version by `providers.exec`, the SBOM script by CycloneDX (identical 1,548 jar coordinates), kotlin-reflect 2.5.0 in images, JDK 25 images with native access (Netty warnings gone), daemon JVM pinned. Review found a `strictly` or enforced-platform version below a minimum silently wins, the base-image gate freezes the Java image, the SBOM changed meaning, and the audit filter fails open; fix round running with H2 built in. G2 landed: swissknife 1.0.102 and pillar 1.0.69 (on swissknife 1.0.103), both published, review confirmed. G1's fix round confirmed apart from one new issue (the base-image selection could move back to an older digest after an override expires); the last fixes and the consumers' moves to swissknife 1.0.103 and pillar 1.0.69 run together, with one verification, then all 11 repos land with gradle-plugins 1.0.63. G2 library code done (swissknife `dfd8449` as 1.0.101, pillar `27aa969`), in review: Guava out of every image (it stays on the OpenAPI validator's classpaths through swagger-core), bcpkix and bcutil out, reactor-bom aligned, the gateway's token cache expires by the injected clock, and IPv6 clients no longer get 400 from the gateway. Pillar moves to 1.0.101 after C lands. Bouncy Castle stays: AES, GCM and XTS-AES use it |
| H | A minimum release age (seven days) before the update scripts adopt an image or library release | workspace scripts | Done with G1, in review: Docker Hub push times, POM `Last-Modified` and wrapper upload dates gate adoption. Follow-up H2 (lead's decision): base-image updates pin the newest digest at least seven days old, bounding the delay to about a week (Temurin tags rebuild every 1.5 days, so holding the current pin could wait 40–52 days), plus an expiring hold override for urgent fixes |
| L | Replace Liquibase with Flyway (owner: “as long as it works well”). Done on branch `flyway` (swissknife, element-service, workspace, lattice): schema provably identical, Flyway's lock proven by tests, our lock service deleted, 8 jars out, migrator twice as fast | swissknife, element-service-example | Landed on local main 28 December 2026: swissknife `b7faae4` (1.0.99, published), element-service `edfef00` (image and container tests green), workspace, lattice. Both reviewers confirmed the session-lock fix |
| L2 | Follow-ups from L, in element-service-example | element-service-example | Landed 30 December 2026 (`9a8d131`, reviewed and confirmed; build and image checks green): the repositories' serialization helpers moved to `shared-repository-postgres-serialization`, so the service image carries no migrator module or migration; `migrator-postgres-domain` became `migrator-postgres-migrations`; `verifyImageExcludesMigrator` keeps it that way; a container test runs the migrator image (migrates, a second run changes nothing, a bad `POSTGRES_CONNECTION_TIMEOUT` is refused); V1 drops the unused questionnaire tables, the duplicate `Questionnaire_Instance` index and `cp_out_req_visibility_idx`. Already settled before L2: R2DBC, Reactor, Spring and Netty were out of the migrator image, and the migrator honoured the timeout |
| M | Spike: JDBC with HikariCP on virtual threads instead of R2DBC, keeping `Flow<X>` results streamed from a cursor with cancellation (owner); report at ../jdbc-spike.md | swissknife, services | Design confirmed by both reviewers after five rounds (29 December 2026, workspace `85a438f`); rollout steps 1 and 2 landed; steps 4 (`sql-postgres-connection`), 5 (`sql-postgres-access` with the R2DBC modules deleted, two reviewers) and 6 (element-service) queued behind the heavy-job slot; step 3 (gradle-plugins role rules) after G1 lands |
| J | The failure policy's suspend form (rethrows cancellation only when the coroutine is no longer active), a helper to describe caught failures safely, the sweep of 47 broad catches, sealed results for the `…OrFailure`/`…OrNull` APIs, and a build check | swissknife and its users | Not started; two reviewers |
| N | The migrator logged the full JDBC URL, which can carry `password` or `sslpassword` (on main since the first commit): connection options describe their location only | swissknife | Done on branch `migrator-log-redaction` (`cdcd831`, which also keeps every host of a URL with several hosts); ships with the next swissknife release |
| K4 | Backlog from G1's review: digest-pin the Postgres, Pulsar, Keycloak and NATS test images; checksum the daemon JVM download; show held-back releases in the update summary | workspace, swissknife | Landed 29 December 2026 with the combined landing (test images pinned by digest, daemon JDKs from Homebrew instead of a download, the held-back summary in scripts/workspace.sh) |
| P | Owner decisions, 29 December 2026: keep the partition-assignment-aware consumer (it invalidates and reloads per-partition caches), wired to v5's internal assignment listener through the internals file, failing closed, probe first; the Pulsar size limit is configurable, 16 MB in tests; the upstream issue (apache/pulsar#29836) and its follow-up comment with four more gaps (../pulsar-v5-upstream-comment.md) are posted; a second issue, apache/pulsar#29939 (chunk loss on a segment move, the acknowledgement race, a public assignment listener), and a clarifying reply on #29836 are posted (29 December 2026); chunking off by default, the payload limit defaults to the broker's; drop the validator's Swagger 2 converter, so 3.x only | swissknife | Queued behind the heavy-job slot |
| K3 | Backlog from G2: jose4j checks `exp` against the system clock while the gateway uses the injected one (pass the time through `setEvaluationTime`, a `JwtProcessor` API change); a build check that BOM-managed families resolve to the BOM's version; owner decision: drop the validator's Swagger 2 converter (removes Guava and Swagger 1.x, but Swagger 2.0 specs stop being accepted) | swissknife, gradle-plugins | Not started |
| O | swissknife 1.0.101 (landed and published 29 December 2026): Jackson 3.1.10 for CVE-2026-68494, CVE-2026-89407 and CVE-2026-89425, and the log redaction (N). Proposal: a vulnerability check in swissknife's own build, since only the services' image scans caught the pin | swissknife | Done |
| K2 | Backlog: report a missing response `Content-Type` as a contract failure (today it falls back to the accepted type); 15 older swissknife files with single-letter type parameters | swissknife | Not started |
| K | Backlog: bounded request concurrency and a read deadline (the body limit caps one request, not all of them); error bodies as codes with parameters (api-and-sdk-design rule 14) | swissknife, pillar | Not started |
| K5 | Data-class sweep planned (../k5-data-class-sweep-plan.md: 167 published data classes, ten batches, API records first); items 1, 2 and the examples rule landed 30 December 2026 as swissknife 1.0.107 (both reviewers approved) with modulith-example's two corrected examples; the consumers adopt 1.0.107 at the next combined landing. Follow-ups: both services' invocation-context header example writes versions as objects where the catalogue requires strings; the examples rule doesn't decode a `contentEncoding: base64url` example to check it against `contentSchema`; the data-class sweep waits for Pulsar. Backlog from K-b's reviews (29 December 2026), each already on main: a Jetty error handler that writes the fixed `http.server-failed` body when a fatal error (`VirtualMachineError`, `LinkageError`) gets past the filters, since Jetty's page shows the exception's class and message; json-utils' `wholeNumberOrNull` and `getIntArrayOrNull` build a `BigDecimal` from a string of any length, quadratic in its digits (about 21 s for 1M digits), so refuse long or non-number strings first; `ExamplesSchemaComplianceRule` accepts any example under an inline `type: string` schema, because the example is cast to text first; the published data classes (about 180 in swissknife, plus K-b's `InvalidInvocationContext` and `Source.Header`) become plain classes, per compatibility rule 7 | swissknife | Not started |
| K6 | From K5 (30 December 2026): Jetty 12.1 catches every `Throwable` a handler throws and keeps serving, so a fatal failure in a request never halted the process. Design confirmed and merged (../k6-fatal-errors-in-requests-design.md): an outermost Jetty handler calling a required `onFatalFailure`; one halter per process, first halt wins, the halting state passed in explicitly so tests never reach it; fatal failures wrapped in the JDK's transport wrappers count; every recursive reader of request input capped and tested (Yauaa's User-Agent length, schema patterns at most 1,000 characters). Swissknife step being written; the services' step lands after Pulsar's service steps | swissknife, services | In progress |
| K7 | From K6's design review (30 December 2026), already on main: a failing response body closes the stream inside http4k's `transferTo`, so the client gets a well-formed response with a truncated body unless a `Content-Length` was set, and nobody logs the failure. Design written (../k7-failing-response-bodies-design.md): a Jetty response wrapper inside K6's handler holds back http4k's last write, so a failure before any byte gets K5's fixed 500 and a later one aborts. Parked (lead, principle 7): no response body in the workspace streams today, so no request can hit it; it lands with the first streaming body, and an upstream http4k issue is proposed | swissknife | Parked |
| K8 | From K6's design (30 December 2026): a build check refusing org.json's string constructors outside swissknife's JSON parsing module, since org.json alone has no nesting limit (it catches its own `StackOverflowError` and throws a `JSONException`) and only the parsing module's pre-check bounds depth at 512. Joins the J9/J10 build-check work | gradle-plugins | Not started |
| K9 | From L2's review: Jackson 2 came into every image only to read YAML configuration. Design merged (../k9-yaml-configuration-design.md): YAML reading moves to its own `configuration-yaml` module (the owner's rule keeps the feature); `StandardEnvironment` takes sources; malformed, missing, oversized and colliding files are refused naming the file and line, never quoting it; empty files read as no settings; a build check keeps Jackson and YAML out of `configuration-http4k`. Coded and reviewed (approved), fix round in confirmation; lands at the next combined landing | swissknife | In review |
| K10 | From K6's review (30 December 2026), already on main: Java's `$` also matches before a final newline, so a pattern like `^[A-Za-z0-9_-]+$` accepts `"abc\n"`, which matters wherever such a value reaches a header or a log; and backtracking CPU in schema patterns is unbounded (an unanchored `[a-z]+$` takes about 1 s on 40 KB, growing with the square of the length). Proposal: anchor with `\z`, and bound validation work | swissknife, catalogue | Not started |
| K11 | K6 follow-ups from its confirmations (30 December 2026): a pattern may use one variable-width quantifier (anchored, so matching stays linear; json-sKema runs the pattern whatever `maxLength` says); a schema rule refusing `$ref` cycles so the depth cap's headroom is checked; Yauaa's length cap lowered to 256 (its cost grows with the square of the length); the analyzer's warning escapes the User-Agent it logs; KDoc and test corrections (CPU wording, the interrupted-deadline comment, `RecordingProcessHalter.halts`, the worst-case stack test, the design's table) | swissknife | Not started; after K6 lands |
| AR | API records (compatibility rule 6), design confirmed by both reviewers (../api-records-design.md): Kotlin's built-in ABI validation in gradle-plugins' publish conventions, records under each repo's `api-records/`, the check gating every publication, Kotlin held out of automatic updates and upgraded as one reviewed batch, the source record as a dated step before K5's batch 1. Release order: step 1 alone, then steps 2–4; J9 lands separately when J10 starts | gradle-plugins, every producer | Design confirmed; step 1 next |
| I | No dead letter queue (owner, 28 December 2026): a message is skipped (acknowledged and logged) only when its bytes can't be decoded; a decoded record our serde can't map is a bug and retries or halts until fixed; every other failure retries in place. Today a decode failure halts the processor; it becomes a skip. Folded into change F | pillar, swissknife | Decided; part of F |

## Not verified

Listed in each section, chiefly:

1. Whether r2dbc-postgresql 1.1.4 fixes the DNS-resolver leak reported against 1.1.3.
2. Whether the v5 Pulsar client reads our stored v4 message ids.
3. How many warnings Kotlin's full return-value mode raises.
4. jose4j 0.9.7's release notes (the wiki returns 404).
5. Whether `BIND_TYPE_AND_TYPES` is still needed.
