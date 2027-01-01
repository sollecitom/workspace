# Closing what a cancelled Pulsar subscribe or creation makes: design

Written 31 Dec 2026 19:03 GMT against swissknife main at ee358e4c, and updated after an independent review (verdict “ready after named fixes”), whose findings are folded in below. The implementation is on branch `pulsar-subscribe-leak` in /Users/msollecito/coding/workspace-worktrees/pulsar-leak-swissknife.

## What and why

When something stops waiting for a Pulsar consumer or producer while it is still being created, the adapter loses track of it. Pulsar's v5 client keeps creating it anyway, and nothing ever closes the result:

1. **Ordered consumer:** the orphan holds the topic's segments, so the next consumer on the subscription gets nothing and nothing reports an error. The probe saw this 4 times in 10, and the broker still listed the stopped consumer holding segment 0 at the end of the run.
2. **Shared consumer:** the same orphan. It prefetches up to the receive queue's worth of messages per segment and never hands them over, so those messages wait until the client closes. This is inferred from shared dispatch, not run.
3. **Producer:** the orphan keeps the producer's name. Later creations under that name are probably refused as busy until the client closes, which leaves the producer unusable. This is inferred from the broker's named-producer rule, not run.

The fix: the creation belongs to the consumer or producer object, not to whoever awaits it. A cancelled waiter leaves the creation running. The next waiter takes it over (only the producer ever has one), and `stop()` closes whatever it makes, waiting for that close up to the client's operation timeout. One helper does this at all three sites. It applies code-style rule 55 (a resource acquired by a call the caller can be cancelled out of is handed to an owner, never returned across the cancellation) to futures.

**The lead's sketch, challenged.** “Keep the in-flight future and close what it produces later” does not work as written if the future is still awaited with `kotlinx.coroutines.future.await()`. On cancellation, `await()` calls `future.cancel(false)` on that very future (kotlinx-coroutines 1.11.0 sources, `jvmMain/future/Future.kt`). The kept future then holds a `CancellationException`, and the consumer v5 makes later lands in an upstream stage nobody can reach. The future has to be awaited without being cancelled: `future.asDeferred().await()`, which is exactly what the kotlinx docs advise. The rest of the sketch holds, with three changes:

1. the producer takes over a creation in flight instead of closing it;
2. stop waits once, up to one bound, for all topics together, not per topic;
3. stop's wait is bounded by the client's operation timeout, read from the client.

## 1. The failure at each site, checked

All three builders return a chain of futures ending in `exceptionallyCompose` (javap of `pulsar-client-v5-5.0.2.jar`):

| Site | v5 chain | Closed by v5 on failure | Closed on success or cancellation |
|---|---|---|---|
| `StreamConsumerBuilderV5.subscribeAsync` | `ScalableConsumerClient.start()` → `thenCompose(ScalableStreamConsumer.createAsync)` → `whenComplete(close the client if failed)` → `exceptionallyCompose` | yes (the `whenComplete` lambda closes it only when there's a throwable) | no |
| `QueueConsumerBuilderV5.subscribeAsync` | `DagWatchClient.start()` → `thenCompose(ScalableQueueConsumer.createAsync)` → `exceptionallyCompose` | yes (`createAsyncImpl` closes the consumer on failure) | no |
| `ProducerBuilderV5.createAsync` | `DagWatchClient.start()` → `thenCompose(new ScalableTopicProducer, registerProducer, eagerAttachInitialAsync)` → `exceptionallyCompose` | yes (`closeAsync` on failure) | no |

Cancelling a `CompletableFuture` completes only that future and its dependents, never the stages it depends on. So cancelling the returned future stops nothing, and what the chain makes is dropped. Each site then leaks:

1. **Ordered consumer** (`PulsarStreamMessageConsumer.kt:218`, `subscribingUntilStopped(…) { builder.subscribeAsync().await() }`):
   1. `start()` launches the pump, and the pump calls `subscribeAsync()`;
   2. `stop()` (line 120) runs `cancelAndJoin`, and `await()` cancels the returned future and throws;
   3. the pump ends, so `consumer` (line 191, set at line 200) is still null;
   4. `TopicStream.close()` (line 303) closes only `consumer`, which closes nothing;
   5. v5 finishes the subscribe, and the `ScalableStreamConsumer` it made keeps the scalable consumer session and its segments until the client closes.

   **Leaks.** This matches the probe: the stopped consumer's name was still assigned segment 0 after 20 s.
2. **Shared consumer** (`PulsarSharedMessageConsumer.kt:148`): the same sequence through `stop()` (line 91) and `TopicQueue.close()` (line 195). **Leaks.**
3. **Producer** (`PulsarMessageProducer.kt:51`): **leaks, but not on a stop as the brief says.** `stop()` (line 41) takes the `creation` mutex, which the creating caller holds across `createAsync().await()`. So stop waits for the creation to finish and then closes the producer; a stop during creation does not leak. The leak comes from a **cancelled caller**: a `produce()` or `start()` cancelled while it waits for the creation (a `withTimeout`, or a request cancelled at shutdown).
   1. `await()` cancels the future, and `withLock` releases the mutex;
   2. `producer` stays null;
   3. v5 finishes the creation: `ScalableTopicProducer` registers with the client and attaches segment producers named `<name>-<segment>` (from the bytecode around `ScalableTopicProducer`'s `setProducerName`);
   4. the next `produce()` creates a second producer under the same names;
   5. `stop()` never closes the first one; only the client's close does, since `PulsarClientV5.closeAsync` closes every registered producer.

Each orphan therefore lives until the client closes. v5 closes registered producers then, and v4 closes the segment consumers it owns.

Nothing else in the adapter breaks the hand-over: `suspendCatchingFailures` never checks for cancellation after a success, and nothing suspends between the await returning and `consumer = subscribed` / `producer = it`. `subscribeAsync` and `createAsync` are called at these three places only.

## 2. The helper

`InFlightCreation<CREATED>`, an internal class in /Users/msollecito/coding/workspace-worktrees/pulsar-leak-swissknife/modules/pulsar/messaging/adapter/src/main/kotlin/sollecitom/libs/swissknife/pulsar/messaging/adapter/InFlightCreation.kt. It sits in the adapter's root package because the producer is there and both consumers are in `consumer`.

```kotlin
internal class InFlightCreation<CREATED : Any>(private val description: String, private val logger: Logger, private val closeCreated: (CREATED) -> CompletableFuture<*>) {

    private val inFlight = AtomicReference<CompletableFuture<CREATED>?>()
    private val closing = AtomicReference<CompletableFuture<*>>(CompletableFuture.completedFuture(null))

    suspend fun created(create: () -> CompletableFuture<CREATED>, store: (CREATED) -> Unit): CREATED {

        currentCoroutineContext().ensureActive()
        val creating = inFlight.get()?.takeUnless { it.isCompletedExceptionally } ?: started(create())
        val created = creating.asDeferred().await()
        store(created)
        if (!inFlight.compareAndSet(creating, null)) throw CancellationException("$description was closed while it was handed over")
        return created
    }

    fun close() {

        val abandoned = inFlight.getAndSet(null) ?: return
        val closed = abandoned.closedOnceCreated()
        closing.updateAndGet { earlier -> CompletableFuture.allOf(earlier, closed) }
    }

    suspend fun awaitClosed() {
        closing.get().asDeferred().await()
    }
    // started(): sets the slot and drops a creation that fails; closedOnceCreated(): closes what was made, never fails, and logs a close failure
    // with the owner's logger, at debug when the client had already closed it (AlreadyClosed, v5's class or v4's matched by name), at warn otherwise.
}
```

The review's fixes, all in this shape:

1. **The owner holds the creation at every moment.** `created(create, store)` hands the result to `store` (`{ consumer = it }`, `{ producer = it }`) before the creation leaves the slot. This also closes the window on main where a fail-closed shutdown (`closeFailed`) could run between the await returning and `consumer = subscribed`, with neither side holding the consumer.
2. **A `close()` racing the hand-over wins:** if `close()` took the slot while the waiter was resuming, the waiter throws `CancellationException` instead of returning a consumer that is being closed.
3. **Only a live creation is taken over** (`takeUnless { it.isCompletedExceptionally }`), and the KDoc states “one caller at a time”: the pump is sequential and the producer serialises creation behind its mutex.
4. **No close is ever forgotten:** every close is combined into `closing` (`allOf`), so a fail-closed shutdown followed by a stop waits for all of them. `created()` checks `ensureActive()` before starting a creation, so a pump cancelled before it suspends starts nothing new.
5. **Close failures are logged under the owning consumer's or producer's logger**, which is passed in. A refusal because the client had already closed is logged at debug, since the client's close already closed the resource.

How each site uses it:

```kotlin
// PulsarStreamMessageConsumer.TopicStream; PulsarSharedMessageConsumer.TopicQueue is the same with QueueConsumer and its own wording
private val subscribing = InFlightCreation<StreamConsumer<RAW>>(description = "Pulsar consumer '${name.value}' on topic ${topic.fullName.value}", logger = logger) { it.async().close() }

private suspend fun subscribe(): StreamConsumer<RAW>? = subscribingUntilStopped(name.value, topic, health) { subscribing.created(builder::subscribeAsync) { consumer = it } }

// close() and closeWithoutWaiting() call subscribing.close() first; awaitSubscribeClosed() = subscribing.awaitClosed()

override suspend fun stop() {
    lifecycle.withLock {

        stopped = true
        scope.coroutineContext.job.cancelAndJoin()
        streams.forEach { it.close() }
        deliveries.close()
        streams.forEach { it.assignments?.stopped() }
        health.stopped()
        awaitSubscribesClosed()
    }
}

// PulsarMessageProducer: stop() closes the creation in flight, closes the producer as before, then waits; producer() creates through
creating.created(create = { producerBuilder.producerName(name.value).topic(topic.clientTopicName()).createAsync() }) { producer = it }
```

**The wait is the last step of stop** (review finding 1, a must). Before it, readiness, a parked `receive()`, blocked readiness checks and unassignments all already show the consumer stopped, and a stop cancelled during the wait has done every other step.

Supporting changes:

1. **One place decides the bound:** `PulsarClient.creationCloseWait()` in `CreationCloseWait.kt` returns the client's operation timeout, read through the new `PulsarClient.operationTimeout(): Reached<Duration>` in `ClientInternals.kt`. It is refused with `PulsarClientUnsupported("read its operation timeout")`.
   1. The factories read it **after** the size limit, so the existing size-limit refusals and their tests are unchanged.
   2. `PulsarClientInternalsSpecification` gains a no-broker test that it reads back as configured.
   3. Whether stop may wait that long is still open (question 1); changing the answer means changing only this function.
2. `creationCloseWait: Duration` is passed to the three internal constructors.
3. `PulsarMessageProducer` goes from `private` to `internal`, so a test can construct it with a stand-in builder. It also gains a `Loggable` companion.

Considered and rejected:

1. Catching `CancellationException` around the await: misses the prompt-cancellation case.
2. Reusing sql-postgres-access's `HandOver`: internal to that module, and built for blocking tasks.
3. `future.copy().await()`: works, but `asDeferred().await()` is the form kotlinx documents.

## 3. What stop waits for, and its bound

`stop()` waits for the close of whatever subscribe or creation was in flight when its pumps were cancelled. That covers the subscribe completing and v5's close future completing. For the producer, it covers a creation left behind by a cancelled caller.

**The bound is the client's operation timeout** (`pulsar.operation.timeout`, default 30 s), counted once for each consumer's or producer's stop, across all its topics, because every close starts before the one wait. The creation is not reliably bounded on its own:

1. The session subscribe goes through `ClientCnx.sendScalableSessionRequest` → `sendRequestAndHandleTimeout`, so it is bounded by the operation timeout.
2. The first step, `DagWatchClient.start()`, has no timer. It fails when the connection fails or closes, or when the broker returns an error. On a live connection to a broker that never sends the layout, it waits until keep-alive gives up, or for good.
3. Even a creation that is making progress can outlast the bound. `ScalableStreamConsumer.subscribeInitialWithRetry` keeps retrying the segment subscribes until its own start plus the operation timeout; it retries on a busy refusal during a hand-over, for example. That start comes after the lookup and the session subscribe, so a live creation can finish after stop's wait has ended, and stop's warning fires then (review finding 4).

So stop has to bound its own wait. The bound changes only how long stop waits, never whether the orphan is closed: the close is attached to the creation and runs whenever the creation completes, even after stop has returned, and a warning says so.

**If the late close fails,** it is logged under the owning consumer's or producer's logger, as a warning in today's close-failure wording (“Failed to close Pulsar consumer '…' on topic …”), and `stop()` does not throw it. A refusal because the client had already closed is logged at debug, since closing the client closed the resource. Otherwise the orphan lives until the client closes, as every orphan does today.

**On a fail-closed shutdown** (`closeFailed`), `closeWithoutWaiting()` starts the same close without waiting, so an orphan is closed there too.

**Residual:** a creation that never completes has made nothing we can close. v5's DAG watch session keeps reconnecting until the client closes, and v5 offers no way to cancel it.

## 4. What callers can see

| Change | Verdict |
|---|---|
| A consumer's `stop()` and `close()` return only once a subscribe left in flight is closed, so the subscription is free for the next consumer | Better |
| The same for the producer, for a creation left by a cancelled `produce()` or `start()` | Better |
| A `produce()` or `start()` after a cancelled one takes over the creation in flight instead of creating a second producer under the same name | Better |
| That later caller can receive the failure of a creation the cancelled caller started: the same kind of creation failure, from the same builder | Neutral |
| Exceptions: the cancelled caller still gets its own `CancellationException`; creation failures surface as before (`asDeferred` unwraps `CompletionException` as `await` does); `stop()` never throws for the late close | Neutral |
| New warnings: a late close that fails, and a stop that returned before the late close finished | Better |
| The factories make one more internals read, refused with `PulsarClientUnsupported` only on a Pulsar build without it, beside the size-limit read that would already fail | Neutral |
| **Worst case: `stop()` takes up to one operation timeout longer** (30 s by default) when a creation is in flight and the broker is slow or stalled; normally it is milliseconds. The bound applies once per consumer or producer, not per topic. `StandardLifecycleManager.stopAll` stops components one after another, so a service with N components each holding a stuck creation waits up to N × the timeout at shutdown. Today it returns at once and leaks | **Question 1** |

### Questions for the owner

1. Do we accept that worst case, so that stop returns with nothing left holding a segment or a name? My recommendation is yes. The alternative is a shorter fixed bound, which saves shutdown time and makes it more likely that the next consumer briefly receives nothing.

## 5. The regression test

The constraint: `boundReceiveQueue` (internals, `ConsumerInternals.kt`) finds the builder's configuration through `javaClass.getDeclaredField("conf")`. A `java.lang.reflect.Proxy` stand-in builder, the module's own pattern in `ConsumerFatalFailureTests`, is therefore refused, and the ordered consumer's `start()` fails with `PulsarClientUnsupported`. The shared consumer doesn't bound through internals, and the producer only needs to be constructible.

Options:

1. **Stand-in builders through each component's own start, stop and produce, no broker** (recommended as the regression test).
   1. How it works: a stand-in builder whose subscribe or create future the test completes, and a stand-in consumer or producer that records `async().close()`.
   2. The ordered consumer's stand-in is a small class that delegates to a Proxy and declares the configuration field under v5's name, so the internals can bound it. The field is used in its `consumerName` override, so nothing is unused.
   3. Pros: deterministic and fast; it fails on today's code and passes with the fix; it covers every site, which code-style rule 55 asks for (“test a cancellation at each hand-over”).
   4. Cons: the ordered stand-in repeats a private field name of v5's builder. If Pulsar renames it, the internals specification fails first and this stand-in has to follow.
2. **Kept broker test from the probe:** stop a consumer straight after starting it, then check that the next consumer on its subscription receives the message.
   1. Pros: proves the symptom users see, on a real broker, through public factories.
   2. Cons: it fails only about 4 in 10 runs on today's code, so it is an overlap test, not the regression proof. It needs Docker.
3. **Toxiproxy holding the subscribe on a real broker:** deterministic ordering against a real broker. Not recommended: it needs two containers, it is slow, and it is uncertain that scalable-topic lookups stay behind the proxy.
4. **Moving `boundReceiveQueue` into the factory** so a Proxy stand-in works for the ordered consumer: removes the field coupling, but changes production code for testability and moves a fail-closed point. Not now; it could be a follow-up.

**Recommendation:** option 1 at all three sites, plus a few tests of the helper's own rules (the wait, the take-over, the dropped failure, the logged close failure), plus option 2 as one kept broker test. Option 2 is also run ten times once, uncommitted, to confirm the diagnosis: expect 0 failures in 10.

**The probe should become a kept test, rewritten.** It loses `@RepeatedTest`, the log file at an absolute home path, the stats string, and the `FLAKE` name, and it uses the class's helpers (`newTopic`, `produce`, `json`, `consuming`). The interleaved probe passed 30 of 30 and was diagnostic only, so it is dropped.

**What was built** (titles follow test-style rule 2, the scenario in the gerund; see finding 7):

1. `CreationAfterStopTests`, with one `@Nested` class per site (`OrderedConsumer`, `SharedConsumer`, `MessageProducer`):
   1. “completing a subscribe after its consumer stopped”, at each consumer: the regression test. The consumer's wait is short, so stop returns, then the test completes the held subscribe and asserts that what it made was closed. On today's code, stop cancels the held future, so nothing made is ever closed.
   2. “stopping a consumer while its subscribe is in flight”, at each consumer (review finding 2, a must). The wait is long and stop runs concurrently. The test waits until stop is waiting: the readiness check returns once stop has marked the consumer stopped, which comes just before the wait. Then it completes the held subscribe and asserts the order of events: closed first, stop returned second. It also asserts that readiness had already failed, which proves finding 1.
   3. “completing a creation after the producer stopped, its start cancelled while waiting for it”, and “starting a producer again after a start cancelled while it was being created”, which asserts that only one creation was requested.
2. `InFlightCreationTests`, for the helper's own rules: taking over a creation a cancelled caller left, starting anew after a creation failed, a close failure logged as a warning, and no warning when the client had already closed.
3. The kept broker test in `PulsarStreamConsumerTests`, “starting a consumer on the subscription of one stopped as soon as it started”: the probe without `@RepeatedTest`, the log file or the stats.

**The stand-ins.**

1. The ordered consumer's builder is a class that delegates to a Proxy. It declares the `conf` field itself, because `getDeclaredField` doesn't see a base class's field (review finding 10.1), and uses the field in its `consumerName` override.
2. Every late close in these tests completes synchronously inside `complete()`, so no assertion waits on it. If a close ever becomes asynchronous, a test awaits it with a bound (finding 10.3).

**Proving that the tests fail on today's code:** the new constructors don't exist on main, so only the helper wiring is reverted. Each site goes back to `builder.subscribeAsync().await()` / `createAsync().await()` with its own store, the new parameters stay, and the new tests run once (finding 10.2).

**Results** (branch `pulsar-subscribe-leak`, head 916cbd55):

1. **With only the wiring reverted:** all 6 `CreationAfterStopTests` fail. The completing tests at each site fail because nothing made is closed; the stop-waits tests at each consumer fail because the only event recorded is “stop returned”; the producer take-over test fails because the second start awaits the cancelled future.
2. **With the fix:**
   1. the new tests pass, 19 in all, counting `InFlightCreationTests`, `ConsumerFatalFailureTests` and the internals specification;
   2. the four modules' `check` passes 246 tests: the adapter's 188 (the kept broker test among them), internals 19, test-utils 3 and security-scan 36;
   3. swissknife's full `build` passes, with no warnings in the changed files.
3. **Kept broker test, ten runs on its own (uncommitted `@RepeatedTest(10)`):** 0 of 10 fail with the fix, and 3 of 10 fail with the wiring reverted (the probe saw 4 of 10). This supports the diagnosis; see finding 8 for what it can't show.

## 6. Recommendation 13: Trivy's `withFileSystemBind`

The bind calls are now at `TrivyImageScanner.kt:148-149` (the recommendation cited 141-142). The comment goes directly above the two `withFileSystemBind` lines:

```kotlin
        // Bound, not copied, though Testcontainers deprecates withFileSystemBind for withCopyToContainer: a copy can't carry Trivy's DB updates back to the host cache,
        // and copying the image archive in would add a full copy of the image to every scan.
```

## 7. Risks and opportunities not asked for, ranked

Parked by the coordinator, already on main and not fixed in this change:

1. `PulsarReadinessCheck.kt:42` awaits `createAsync()` the same way (low impact).
2. Producer `stop()` waits without limit behind the creation lock (item 3 below).
3. A cancelled `stop()` skips the later topics' closes: `streams.forEach { it.close() }` stops at the cancellation.
4. A consumer can be closed twice after `closeFailed` and then `stop()`: `closeWithoutWaiting()` and `close()` both close `consumer`.

Proposal, not built: a build check refusing `subscribeAsync().await()` and `createAsync().await()`, so the helper can't be bypassed.

**Second review round** (two code reviews, both “land after named fixes”), done in new commits:

1. **The helper is one atomic state** (`Idle`, `InFlight(creating, startedAt, closing)`, `Closed(closing)`), and every state carries every close still running. The slot is claimed before anything is created, so only the claimant creates. Callers still take turns (the producer's lock, a consumer topic's one pump): two waiting on one creation at once would have the second's hand-over fail as if closed, which both confirming reviewers noted can't happen today. `close()` is final and publishes its close future in the same step it takes the slot, and nothing is created after it.
2. **A creation is taken over only while it's younger than the close wait,** or once it has completed. An older one is abandoned (still closed once it completes) and a new one starts, so a creation that never completes no longer holds every later `produce()`.
3. **The producer waits for the late close outside its creation lock.**
4. **A fatal failure in a late close** is logged at ERROR and handed to the thread's uncaught-exception handler. The codebase has no helper for fatal failures on callback threads, so the helper uses `fatalFailure` from the failure policy directly.
5. **A zero close wait means “don't wait”, with no warning.** One function, `awaitCreationsClosed`, does the bounded wait for all three sites.

1. **The producer's leak is likely worse than the consumer's.** After one cancelled `produce()` during creation, later creations under the same name are probably refused as busy until the client closes. The fix above covers it; a broker test that cancels a first `produce()` would confirm it.
2. **The sketch as written would not have fixed anything,** because `await()` cancels the future being kept (section 1). Any other “keep the future” fix in the codebase needs the same check.
3. **The producer's `stop()` can already wait without bound** (exists on main): it waits for the `creation` mutex, which a live caller holds across the creation, and v5's lookup step has no timeout. The fix is to await outside the lock and publish under it. Not in this change.
4. **`closeFailed` race** (existed on main, same defect class): if the pump received a subscribed consumer while `closeWithoutWaiting()` ran on another thread, before `consumer = subscribed`, nobody closed it. **Now fixed:** the creation leaves the slot only after the owner has stored the consumer (review finding 8).
5. **`stop()` closes topics one after another,** each close bounded by the operation timeout. Closing them concurrently would cap a many-topic shutdown.
6. **An upstream report to Pulsar:** v5 builders could close what they make when the returned future is cancelled, which would make this whole class of leak impossible. The report carries no project details.
7. **The module's test titles state outcomes** (“a fatal failure while subscribing closes the consumer…”), contrary to test-style rule 2. A sweep candidate; the new tests use scenario titles.
8. **The original flaky test is not named in the evidence.** The probe reproduces the mechanism, but tying it to the flaky test is still the 90% claim until the kept test and the ten-run check agree.
