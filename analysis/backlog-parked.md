# Parked backlog: what I'd do, and why

Weak tests and untested contracts, ranked, with why each might not be a problem: [backlog-weak-tests.md](backlog-weak-tests.md).
What was done, and what was considered and not done: [REVIEW-GUIDE.md](library-feature-adoption/REVIEW-GUIDE.md).

> Parked by the owner on 30 December 2026: every change serves the goal. The goal is
> the library work: switch the libraries in groups 1 and 2 and use the up-to-date versions' patterns, keeping every
> behaviour unless the change is strictly better. Each item below was already there before that work, or adds a rule of
> our own, so none is needed to reach the goal. Each says what the problem is, what I'd do, and why, so it can be
> picked up as it stands. The plan, [README.md](library-feature-adoption/README.md), keeps the items' rows and points
> here. The sections from “User-Agent analyses queue behind one lock” on hold items still open from the work itself, which the owner hasn't parked.

## K-a: memory held by requests in flight

1. **Problem.** A service handles any number of requests at once, each body up to 1 MiB. Parsed JSON takes far more
   memory than its text: 1 MiB shaped `[{},{},…]` holds about 28 MiB. With element's heap (2.87 GB), about 96 such
   requests at once exhaust it, and the images exit on out-of-memory, so every request in flight fails and the pod
   restarts. Measurements: [backlog-k-design.md](backlog-k-design.md), “Measured: what a bound would protect”.
2. **What I'd do.** Bound the values in one body, checked by the strict JSON pass that already reads every body
   before org.json builds its tree, so a refused body never takes the memory. The owner's refinement: derive the
   bound from the operation's schema where it can be derived (`maxItems`, `maxProperties`, fixed properties, nested),
   and refuse a body holding more values than any valid body could; where the schema leaves a count open, fall back to
   a configured default. The refusal is a typed problem (K-b's `http.request-body-too-large`, measured as values), so
   clients see a documented 413.
3. **Why this and not a concurrency limit.** A limit safe for the worst body shape is about 24 requests at once, far
   fewer than a database pool or an ordinary burst wants. The value bound protects memory without limiting
   concurrency, and the schema-derived form never refuses a valid body.

## K7: failing response bodies

1. **Problem.** A response body that fails while streaming ends the stream inside http4k's `transferTo`, so the client
   gets a well-formed response with a truncated body (unless `Content-Length` was set), and nobody logs it.
2. **What I'd do.** The design in [k7-failing-response-bodies-design.md](k7-failing-response-bodies-design.md): a Jetty response wrapper inside K6's
   handler holds back http4k's last write, so a failure before any byte gets the fixed 500 and a later one aborts the
   connection; an upstream http4k issue.
3. **Why it can wait.** No response body in the workspace streams today, so no request can hit it; it lands with the
   first streaming body.

## K8: org.json's unbounded constructors

1. **Problem.** org.json has no nesting limit of its own; only swissknife's JSON parsing module's pre-check bounds
   depth at 512, and nothing stops code elsewhere calling org.json's string constructors directly.
2. **What I'd do.** A gradle-plugins build check refusing `JSONObject(String)`, `JSONArray(String)` and `JSONTokener`
   outside the parsing module, with the module's API as the way to parse.
3. **Why.** It keeps K6's depth bound from being bypassed by a new call site.

## K10: `$` in schema patterns, pattern CPU

1. **Problem.** Java's `$` also matches before a final newline, so `^[A-Za-z0-9_-]+$` accepts `"abc\n"`, which matters
   wherever such a value reaches a header or a log; K11 bounds pattern shapes, but schemas written before it may still
   use `$` this way.
2. **What I'd do.** A schema rule requiring `\z` (or the absence of `$`) at the end of anchored patterns in request
   schemas, with the catalogue's patterns moved to it.
3. **Why.** A value that passes validation with a trailing newline can split a header or a log line.

## K12: `uniqueItems` on crafted strings

1. **Problem.** json-sKema's `uniqueItems` turns quadratic on strings whose hashes collide: 8,192 such strings (about
   250 KB) took 536 ms against about 1 ms for distinct ones, about 8 s for a 1 MiB body. No schema in the catalogue,
   pillar or swissknife uses `uniqueItems` today.
2. **What I'd do.** A schema rule refusing `uniqueItems` on request schemas, beside K11's rules.
3. **Why.** It keeps the first schema that adds it from opening a CPU cost per request.

## F2: Pulsar follow-ups

1. **Consumers' health detail.** /readiness shows pass or fail; the detail (what a consumer is retrying) reaches only
   the log. I'd add a readiness result type that carries detail into the response body, once a reader needs it.
2. **A stale `pulsar.` setting reported twice in element.** Its client and its consumer options each read the settings.
   I'd add settings-based overloads (`PulsarClientSettings.newClient` in swissknife, the consumer options in pillar)
   so element reads its settings once.
3. **Per-service message size limits.** A v5 consumer accepts messages up to the larger of its own limit and the
   broker's. I'd have each chart set `PULSAR_MESSAGE_SIZE_LIMIT` to its event size and give its topics a broker-side
   `maxMessageSize` policy at that limit, after a probe of whether that policy reaches scalable topics' segments.
4. **The receive queue from the environment.** `eventConsumerOptions` would read it, so a service can lower it without
   a code change.
5. **Pulsar's buffers on heap.** Measure `-Dpulsar.allocator.pooled=false` against throughput, leaving direct memory
   to Jetty.
6. **Smaller open items.** Element's memory headroom (about 660 MiB outside heap and direct memory at the chart's
   4,096 MB); `Topic` repeated in element's specifications; test consumers stopped only on success; no deterministic
   test of the ordered hand-over; modulith's account event processor not wired (a TODO on main).

## J5: the event processor's halting (pillar `MessagingEventProcessor`)

Found by J5's reviewers, all already on pillar main before J5.

1. **Not a defect with a real consumer: a finite flow passed to `withMessages` ends processing silently.**
   1. **Problem.** If the message flow completes normally, the processor's coroutine ends with no halt and no log.
      A consumer's flow can't do that: swissknife's `MessageConsumer.messages` and `StreamConsumer.messages` loop
      while the coroutine is active, so they end only through the processor's own `stop()`, and a consumer closed
      underneath makes `receive()` throw, which halts. Only a hand-built finite flow given to `withMessages` (as
      tests do) reaches the silent end. The comment on `processing` (“whatever ends the flow of messages, other than
      the processor being stopped, halts it”) overstates this one case.
   2. **What I'd do.** Nothing in the code; at most make the comment say a flow completing normally ends the
      processor without a halt.
   3. **Why.** The owner pointed out the streams are hot and a processor is only closed explicitly; the code agrees.
      My earlier “reliability gap” wording was wrong.
2. **The halt is logged before it starts.**
   1. **Problem.** `halt` logs the failure, then calls `onFatalFailure`. If the log write blocks (a full stdout pipe,
      the case `ProcessHalter`'s deadline guards against), the halt never starts.
   2. **What I'd do.** Call `onFatalFailure` first and log afterwards, or log in a `finally`, or drop this log line,
      since the halter logs the same failure itself.
   3. **Why.** The halt must not depend on the log working; J2 already orders `ProcessHalter.halt` that way.
3. **A cleanup in the retry loop can replace a fatal failure in flight.**
   1. **Problem.** `retryingInPlace`'s `finally { if (failures > 0) processingEnded() }` replaces a fatal failure
      already propagating when `processingEnded()` throws after a retry. While stopping, the replacement isn't fatal,
      so the last resort reads it as the stop's cancellation and nothing halts; while running, the processor halts
      with the wrong failure.
   2. **What I'd do.** Run that call so its failure is suppressed onto the one in flight (`rethrowingAfter`, or
      `addSuppressedFailureOf`), with a test of a throwing `processingEnded()` after a fatal failure.
   3. **Why.** A fatal failure must always reach the halt as itself.

## J10: `rethrowingAfter` and `addSuppressedFailureOf` can hide a fatal failure (swissknife kotlin-failure-policy)

Found by the hostile reviewer of `suspendRethrowingAfter`; both functions were already on main before J10.

1. **Problem.** Both suppress a cleanup's failure onto the failure in flight and rethrow that failure, even when the
   cleanup's failure is fatal (a rollback or a close running out of memory) and the failure in flight isn't. Every
   policy check reads only the thrown failure and its JDK transport wrappers, never the suppressed list, so the caller
   translates or retries instead of halting. Neither unwraps a fatal failure the block threw inside a JDK transport
   wrapper either, where the policy's other forms do.
2. **What I'd do.** Bring both up to J10's `suspendRethrowingAfter`: a fatal cleanup failure is thrown, unwrapped, with
   the failure in flight suppressed onto it; a fatal failure carried by a wrapper is rethrown unwrapped, with the
   wrapper suppressed. Change `addSuppressedFailureOf`'s KDoc, which chooses today's behaviour on purpose, and
   `RethrowingAfterTests`' “a cleanup that fails fatally”, which pins it.
3. **Why.** A fatal failure must reach the halt as itself; rule 43 says fatal failures pass on.

## J10: `isFatal` reads a wrapper's cause each time it's asked (swissknife kotlin-failure-policy, low)

Found by the hostile reviewer of `suspendRethrowingAfter`; module-wide and already on main before J10.

1. **Problem.** `isFatal` and `fatalFailure` walk the JDK transport wrappers' `getCause()` on every read, and code
   that asks twice (once to decide, once to act) runs the thrower's code twice. A wrapper subclass whose `getCause()`
   answers differently between reads could steer a decision. Nothing is hidden by it today: what's thrown still counts
   as fatal under the read that chose it.
2. **What I'd do.** Read `fatalFailure` once per decision across the module and branch on the value, as J10's
   `failureAfterCleanUp` does.
3. **Why.** The policy's answer about a failure shouldn't depend on how often the failure is asked.

## J10: element's failed-start test doesn't check its halter (element `InProcessServiceTests`, low)

Found by J10's reviewer; already on main before J10.

1. **Problem.** “a service whose consumed topic doesn't exist refuses to start” passes a fresh `RecordingProcessHalter()`
   that nothing checks, so a halt during the failed start would go unnoticed.
2. **What I'd do.** Keep the halter in a value and call `assertNoHalts()` after the stop, as the K6 follow-up did for the
   contract specifications.
3. **Why.** A test that builds a halter should say whether it halted.

## J10: smaller follow-ups from the J10 site review (swissknife, low)

1. **SQL access's typed cancellation catches aren't in the sweep's inventory.** `CancellableStep.kt:79`,
   `PooledSqlClient.kt:172` and `:191`, and `HeldConnection.kt:36` catch `CancellationException`, clean up (abandon or
   cancel the task, doom a failed transaction) and always rethrow, so nothing is swallowed. I'd record them in
   [failure-policy-sweep-design.md](failure-policy-sweep-design.md) as named hand-written cancellation rules beside `ReadinessProbes.kt:108`, so the
   inventory and J9's docs cover them.
2. **The transaction tests assert only that an attempt failed.** Three `SqlTransactionTests` check `isFailure()`. I'd
   assert the action's own failure (type and message), so a rollback failure replacing it would fail them.
3. **The consumer test helper discards any failure.** `PulsarStreamConsumerTests.collectAcknowledging` ends silently on
   any non-fatal failure, a failing `acknowledge()` included, not only the stopped consumer's. I'd rethrow anything but
   the stopped consumer's failure.

## Landed after all: K2 and K3

Both were listed here as parked on 30 December 2026, but the history shows each had already landed with the combined
landing of 29 December 2026, so nothing of either is left parked (corrected 30 December 2026, 17:08 GMT). Their
original entries follow, each with what landed.

### K2: response content type, type parameter names

1. **Problem.** A response without `Content-Type` falls back to the accepted type instead of failing the contract
   check; 15 older swissknife files use single-letter type parameters.
2. **What I'd do.** Report a missing response `Content-Type` as a contract failure in the OpenAPI validator's response
   check, with a test per case; rename the type parameters for what they represent.
3. **Why.** A contract test that passes a response the specification doesn't describe hides a real client break; the
   names follow the code style.
4. **Landed.** A response body sent without `Content-Type` is a contract failure,
   `validation.response.contentType.missing`, while the body is still checked against the accepted type's schema
   (swissknife `78cf20cc`, with `377c9b02` for empty streamed bodies); the 15 files' type parameters are whole words
   (`33abf998`); merged as `05f20723`, published in swissknife 1.0.105. Two single-letter type parameters exist in
   code written later by the JDBC work, outside K2's 15 files: `ResultRows.kt`'s private `whileReadable`
   ([ResultRows.kt](../swissknife/modules/sql/postgres/access/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/access/ResultRows.kt))
   and `ResolvedConnectionDataSource.kt`'s override of JDBC's `Wrapper.unwrap`
   ([ResolvedConnectionDataSource.kt](../swissknife/modules/sql/postgres/connection/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/connection/ResolvedConnectionDataSource.kt)).

### K3: token expiry clock, BOM alignment

1. **Problem.** jose4j checks a token's `exp` against the system clock while the gateway uses the injected clock, so
   tests and the gateway's own time disagree; nothing checks that BOM-managed library families resolve to the BOM's
   version.
2. **What I'd do.** Pass the injected clock's time through jose4j's `setEvaluationTime` (a `JwtProcessor` API change,
   so its callers move with it); add a build check in gradle-plugins that each BOM-managed family resolves to the BOM's
   version.
3. **Why.** One clock makes expiry testable and consistent; a family split across versions fails at run time, not at
   build time.
4. **Landed.**
   1. The clock: `JwtProcessor.readAndVerify` takes the time to judge expiry, not-before and issued-at against, passed
      to jose4j's `setEvaluationTime`, with one builder per verification (swissknife `8c2f4997`, `d9780438`, merged
      `bc9fd2e8`, in 1.0.105); the gateway passes its injected clock and logs a refused token by its jose4j error codes
      (pillar `5dbc257`, `9478dd0`, `12f12de`, `f21983f`, merged `0fee10c`, in 1.0.70).
   2. The build check: `check` fails when a module a platform in the graph manages resolves to another version
      (gradle-plugins `720aa1b`, `6877e81`, `65af3fb`, merged `88eae28`, in 1.0.66).
   3. The plan's K3 row also listed dropping the validator's Swagger 2 converter: swissknife `1126be67`, in 1.0.104.

## Dropped, kept for the record

1. **K5, the data-class sweep.** The owner: the data-class rule belongs to another project, not these Kotlin
   libraries. The plan is kept in [k5-data-class-sweep-plan.md](k5-data-class-sweep-plan.md).
2. **K13 and K14, warming the User-Agent analyzer and a pool for its analyses.** They compensated for K11's analysis
   gate, since removed (owner, 30 December 2026; swissknife 1.0.114), and the analyser is built at start-up again. The
   revised K13 design is kept on workspace branch `k13-design`, unreviewed.

## J9 follow-up: empty failure handlers

1. **Problem.** J9's check refuses a dropped result, but not an empty handler such as `getOrElse {}` or
   `onFailure {}`, which discards a failure just as silently.
2. **What I'd do.** A rule in `verifyFailurePolicy` refusing an empty failure handler, with deliberate discards
   written as `val _ = …` and a comment, as J10's fixes already are.
3. **Why it can wait.** It's a gap in a check, not a defect found in the code; how many empty handlers exist today
   isn't known, since no check looks for them yet.

## User-Agent analyses queue behind one lock

1. **Problem.** Yauaa 8.4.0 runs one analysis at a time: its matcher's `parse` holds a lock for the whole match
   (seen in the jar's bytecode, 31 December 2026). So analyses never ran in parallel, with or without K11's gate. With
   the gate gone, a User-Agent within the caps costs up to about 60 ms, so about 16 crafted values a second keep the
   lock busy and every request carrying a User-Agent waits behind them; Yauaa's result cache doesn't help against
   varied values.
2. **What I'd do.** Nothing in the libraries, as the owner decided: the gateway checks requests before they reach a
   service (owner, 30 December 2026: “we can do this at gateway level at some point”). If a service ever needs it, a
   pool of analysers sharing one configuration (Yauaa's `cloneWithSharedAnalyzerConfig`) or a timed wait that gives
   an unknown client.
3. **Why it can wait.** No service in the workspace uses pillar's gateway filter today, so none loads Yauaa.

## Where the services’ consumers start

1. **Problem.** Both services pass swissknife’s `defaultConsumerCustomization()` themselves, which starts a new
   subscription from the earliest message, so a new subscription of theirs processes every event already on the
   topic. Pillar’s factories, called without a customiser, start from the latest message since batch K, as Pulsar’s
   own default did before the migration.
2. **What I’d do.** The owner will set the services’ start position (30 December 2026). Passing pillar’s
   `eventConsumerCustomization()` instead would give them the latest start, as before the migration.
3. **Why.** It decides whether a service’s new subscription replays a topic’s history or takes only new events.

## The stub NATS adapter in the modulith image

1. **Problem.** Change G listed keeping modulith-example’s stub NATS adapter out of its image, and no commit did it:
   `jnats` and swissknife’s `nats-client` are still in the image. The only NATS code is a stub marked “TODO delete after
   the NATS round-trip will be implemented”
   ([StubbedSendPaymentProcessingResultSubscriber.kt](../modulith-example/content/modules/payment-command-endpoint/adapters/driven/nats/src/main/kotlin/sollecitom/services/modulith_example/modules/payment_command_endpoint/adapters/driven/nats/StubbedSendPaymentProcessingResultSubscriber.kt)).
   The alternatives report found `jnats` brings `bcprov-lts8on` beside `bcprov-jdk18on`: two Bouncy Castle providers
   with overlapping classes in one image.
2. **What I’d do.** Keep the adapter out of the service image until the NATS round trip exists, or delete the stub as
   its TODO says.
3. **Why.** The image carries a library it doesn’t use, and a second, overlapping cryptography provider.

## Smaller items not taken up

The adoption report listed these besides its ranked items. None was taken up, and no decision about them is
recorded.

1. **swissknife’s unused `guava` catalog entry.** The catalog still declares `guava` 33.8.0-jre, and no build uses it.
   I’d delete the entry and its version.
2. **Micrometer’s meter-name collisions.** Micrometer 1.18 checks name collisions when a meter registers. Pillar’s
   registry throws on a registration failure, and http4k registers its timers lazily per request, so a collision
   would fail a request with 500 instead of failing the scrape. I’d make a collision show at start-up or in a test
   instead. http4k’s tags are consistent today, so the risk is low.
3. **Yauaa’s client hints.** Chromium freezes much of the User-Agent string. I’d have `ClientInfoAnalyzer` take the
   request’s headers and call Yauaa’s `parse(Map<String, String>)`, which reads User-Agent Client Hints, and build the
   analyser with only the 12 fields we read.
4. **`javax.crypto.KEM`.** I’d move ML-KEM key encapsulation from Bouncy Castle’s own `KEMGenerateSpec` and
   `KEMExtractSpec` to the standard API, after tests that read keys written by each provider with the other, then
   decide whether Bouncy Castle is still needed.
5. **A schema compatibility check in acme-schema-catalogue.** I’d check each published Avro schema against the
   previous published version with Avro’s `SchemaCompatibility`, so an incompatible schema fails the catalogue’s
   build instead of a Pulsar registration at run time.

Why they can wait: each improves on code that works today, and none fixes a defect a caller meets now.

## Pulsar: follow-ups from the subscribe-leak fix (swissknife 1.0.117)

Found in the fix's two reviews (1 January 2027). Each is marked as introduced by the fix or already on main; none blocked it.

1. No test drives the window between claiming a creation and `close()` taking it directly; the race tests cover the hand-over and a close after completion. Introduced; low.
2. A fatal failure while closing a late creation goes to the thread's uncaught-exception handler, logged at ERROR, not to `stop()`'s caller, because `stop()` has usually returned by then. Introduced, by design; low.
3. A consumer closed twice, a cancelled `stop()` skipping the closes of later topics, and the producer's `stop()` waiting without a limit behind its creation lock. Already on main; low.
4. `PulsarReadinessCheck.kt:42` still calls `createAsync().await()`, which cancels the creation's future when cancelled, the pattern the fix removed elsewhere. Already on main; low.
5. A build check refusing `subscribeAsync().await()` and `createAsync().await()` outside `InFlightCreation`, so a new site can't bring the leak back. Proposal.
6. Closing a consumer's topics in parallel in `stop()`: today they close one after another, each waiting up to the operation timeout for a late creation. Proposal; matters only with many topics still subscribing at stop time.
7. Naming and consistency nits: `takeOverWithin` against the close wait's name, `TimeSource` injected in one class and not the others, `CancellationException` against `IllegalStateException` for a closed creation, the long chain in `start()`, and test titles against test-style rule 2.
8. Upstream: suggest Pulsar close what a v5 builder created when its future is cancelled, as it does on failure.

## JDK version: follow-ups from the JDK 27 move

Found in the move's reviews (31 December 2026 to 1 January 2027); low, none done.

1. Anchor the daemon match used before a JDK folder is removed on `<folder>/Contents/Home/bin/java` and Gradle's daemon main class, with negative tests for near-miss processes.
2. Kotlin compile daemons started on a JDK that cleanup removes are not stopped (Gradle's are).
3. A takeover guard left by a killed update run must be deleted by hand; the refusal names its path.
4. A `just stop-gradle-daemons` recipe for the workspace's own daemon registry.
5. Gradle's auto-provisioned JDKs 21 and 22 in `~/.gradle/jdks` are unused since detection is off for the workspace's builds; the owner decides whether to delete them.
6. `scripts/test-build-warnings.sh` failed once, silently, in a run under heavy load (1 January 2027). Not reproduced since: it passed six runs in a row, and the suspected cause is ruled out, as back-to-back writes never shared a timestamp (0 of 200). The test now names the check that fails, so the next failure shows its cause.

## Release-age flags: follow-ups (1 January 2027)

From the flags' reviews; low, none blocking.

1. A stale “Allowing Java image” line after a failed JDK move (from the confirmation of the flags' fix round): not reproduced, either with a library's build failing or with the service's own build failing after its update pinned the candidate's digest, so no fix was made. `scripts/test-jdk-move.sh` guards the behaviour.
2. gradle-plugins reads the release-age policy when `versionCatalogUpdate` is in the task graph, but version-catalog-update also registers `versionCatalogUpdate<Name>` for each extra catalog in `versionCatalogs`; running one alone would skip that read, and a malformed value would be swallowed as unresolved libraries again. No workspace build declares extra catalogs. Fix if one does: match every `VersionCatalogUpdateTask` in the graph, which also stops configuring the task in builds that don't run it.
3. What version-catalog-update does when a library and a plugin share one version ref and the age holds one but not the other (from the design review): not checked.
