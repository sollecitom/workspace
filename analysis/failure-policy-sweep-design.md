# Change J: the failure policy everywhere

Revised 29 December 2026, 15:30 GMT, after both reviewers' first round (section 12 lists each finding and where it's
resolved). Paths are relative to /Users/msollecito/coding/workspace, and line numbers are those of each repo's `main`
at the time of writing (swissknife `cc2ac9a`, pillar `975c088`). Row numbers are unchanged from the first draft, so
review comments still point at the right rows.

> **In short.** Code-style rule 43 asks every broad catch to go through one named failure policy, so fatal failures
> and the caller's cancellation are never swallowed. Change A added the blocking policy, `catchingFailures`, and one
> user. J adds the coroutine form and five small helpers beside it, moves all 61 broad catches in main code onto them
> (or removes the need for a catch), rewrites five `…OrFailure` functions so they no longer catch broadly,
> names in advance the sites F and M will add, and adds a build check, so a new broad catch fails the build. Each site
> is kept exactly or changes in a way that is strictly better, with its reason and the test that shows it.

## 1. What, why, and where the plan's framing changes

**The problem.** A hand-written catch-all is where fatal failures and cancellation get lost. Today, in main code:

1. pillar's event processor retries an `OutOfMemoryError` or a `LinkageError` in place, for ever
   (`MessagingEventProcessor.kt:79`), and reports one thrown while decoding as an undecodable message (`:69`);
2. `runCatching` in blocking code swallows an `InterruptedException` without setting the interrupt flag again: the
   licence audit's POM download (`LicenseAudit.kt:1033`) carries on to the next repository after one;
3. a readiness check that throws a `NotImplementedError` makes the whole readiness report throw instead of reporting
   that one component as failed;
4. five sites (three readiness checks and the processor's two loops) repeat the coroutine rule by hand, with
   `currentCoroutineContext().ensureActive()` in the catch, and a sixth (`StandardLifecycleManager.kt:42`) writes it
   another way.

**Why now.** F (Pulsar v5) and M (JDBC) are about to rewrite several of these files and add catch sites of their own
(section 3, “Sites F and M will add”). If the coroutine policy lands first, they write against it.

**Where the code disagrees with the plan.**

1. **The count is 61 in main source sets, not 47, plus 192 in test source sets.** I can't reproduce 47; 61 is every
   `catch` of `Throwable`, `Exception`, `RuntimeException` or `Error` and every `runCatching`, `mapCatching` and
   `recoverCatching` in the seven repos (aliases, typealiases and spacing variants searched too; none exist). Per repo:
   swissknife 43, element-service 7, pillar 6, tools 3, lattice 1, modulith 1.
2. **What they become:** 40 go onto the policy's forms (4 onto `rethrowingAfter`, 21 onto `catchingFailures`, 14 onto
   `suspendCatchingFailures`, 1 onto `suspendCatchingEverything`); 13 become a typed catch; 2 need no exception; 5 are
   rewritten without a catch; 1 is the policy itself.
3. **The `…OrFailure` functions stay, without their catch.** They're library API: having no caller in the workspace
   doesn't make a function worthless (owner, 29 December 2026). Their one flaw is the `runCatching`, which swallows
   cancellation and fatal failures; J4 removes it and keeps every recoverable outcome (section 4).
4. **The `…OrNull` functions built on catches stay nullable.** Their null means one thing (absent, or not of the asked
   type), as Kotlin's own `getOrNull` does. They lose the catch-all, not the null.
5. **Test code moves onto the policy too.** Tests capture failures with `runCatching` today; the owner decided the
   check covers test source sets (section 11, question 1), so J8 converts them, in changes of their own.
6. **One site must hand over everything, fatal failures included:** the processor's outer loop, whose handler halts
   the process. No uncaught-exception handler is installed anywhere in the workspace, so a fatal failure passed on from
   there would kill the processor silently while the service stayed up. It gets a named last-resort form.

## 2. The API

Everything lives in a module of its own, `swissknife/modules/kotlin/failure-policy` (build name
`kotlin-failure-policy`, package `sollecitom.libs.swissknife.kotlin.failure.policy`), which depends only on
kotlinx-coroutines-core (lead's decision). J1 moves `catchingFailures` and its tests there from kotlin-extensions'
`throwables` package; its one user, `Retries.kt`, changes its import. kotlin-extensions exposes the module through
`api`, so its users need no new dependency line, and the loggers depend on the small module alone. That module's main
source set is the build check's only exempt scope, and holds nothing but the policy (section 6). `Throwable.causes`
stays in kotlin-extensions.

### Signatures

```kotlin
// CatchingFailures.kt, @file:MustUseReturnValues

/** (exists, unchanged) The failure policy for code that runs on its own thread: fatal failures rethrown, an InterruptedException returned with the thread's interrupt flag set again. */
fun <RESULT> catchingFailures(block: () -> RESULT): Result<RESULT>

/**
 * The failure policy for coroutines: runs [block] and returns what it returned, or the failure it threw.
 * When the caller is no longer active, whatever [block] threw is the caller's own cancellation showing through, so it rethrows the caller's cancellation instead of returning a failure.
 * While the caller is still active, a cancellation [block] throws is the block's own failure (a timeout expiring inside it, or a task it awaited being cancelled), returned like any other.
 * Under `NonCancellable` the caller is always active, so every cancellation is returned as a failure.
 * The runtime's fatal failures are rethrown, even while the caller is being cancelled.
 * An [InterruptedException] is returned as a failure and the interrupt flag is left alone: in a coroutine the catch can run on another thread than the interrupted one,
 * and a dispatcher's worker clears the flag only when it parks, so setting it again would interrupt whatever runs next on that thread (`runBlocking` even cancels itself on a set flag).
 */
suspend fun <RESULT> suspendCatchingFailures(block: suspend () -> RESULT): Result<RESULT>

/** Rethrows this failure unless it is an [Exception]: for a site that translates exceptions and lets every [Error] pass, as a catch of `Exception` did. */
fun <RESULT> Result<RESULT>.exceptionsOnly(): Result<RESULT>

// CatchingEverything.kt, @file:MustUseReturnValues

/**
 * The failure policy for the top of a long-running coroutine, where nothing above can handle a failure: returns whatever [block] throws, fatal failures included, so the owner can halt.
 * A fatal failure is returned even while the caller is being cancelled, so an out-of-memory error during a stop still halts. Any other failure while the caller is no longer active is the caller's cancellation, which is rethrown.
 * It never sets the interrupt flag, for the reason [suspendCatchingFailures] gives.
 */
suspend fun <RESULT> suspendCatchingEverything(block: suspend () -> RESULT): Result<RESULT>

// RethrowingAfter.kt

/**
 * Runs [block]; if it throws anything, fatal failures included, runs [cleanUp] with that failure and rethrows it, with any failure of [cleanUp] suppressed onto it through [addSuppressedFailureOf].
 * [block] may suspend; [cleanUp] runs on the calling thread and can't, and in a coroutine it shouldn't make interruptible blocking calls, since an interruption it throws sets that thread's flag again.
 */
inline fun <RESULT> rethrowingAfter(crossinline cleanUp: (Throwable) -> Unit, block: () -> RESULT): RESULT

// SuppressedFailures.kt

/** Runs [step] on this thread and adds whatever it throws, fatal failures included, to this failure's suppressed ones (never this failure itself), so this failure stays the one its caller sees. An interruption also sets the thread's interrupt flag again. */
fun Throwable.addSuppressedFailureOf(step: () -> Unit)

// FailureDescriptions.kt

/** What this failure says about itself: its message, or its class name when it has none or a blank one. Reading it runs the thrower's code, so anything that read throws, a stack overflow included, gives the class name instead, and an interruption it throws sets the thread's flag again. Never throws. */
fun Throwable.description(): String

/** This failure's stack trace as text. If printing it throws (a recursing message, a chain of causes too deep to print), it gives the class name and this failure's own frames, read inside the same containment; if reading the frames throws too, the class name alone. An interruption either read throws sets the thread's flag again. Never throws. */
fun Throwable.stackTraceText(): String
```

The coroutine form's body:

```kotlin
suspend fun <RESULT> suspendCatchingFailures(block: suspend () -> RESULT): Result<RESULT> = try {
    Result.success(block())
} catch (failure: Throwable) {
    failure.rethrowIfFatal()                     // VirtualMachineError, LinkageError
    currentCoroutineContext().ensureActive()     // the caller's own cancellation goes on
    Result.failure(failure)                      // the interrupt flag is left alone
}
```

`description()` and `stackTraceText()` catch `Throwable` themselves rather than going through the policy, because the
policy rethrows the `StackOverflowError` a recursing `getMessage()` causes. Their fallback is `javaClass.name`, which
runs no code of the thrower's (never `::class.simpleName`); `stackTraceText()` reads `getStackTrace()`, which a
subclass can override, inside its containment too, and ends at `javaClass.name`. **Deliberately, they hide an
`OutOfMemoryError` raised while reading a failure**, answering with the class name: they run while a failure is
already being handled or logged, and a second failure escaping from there would replace the first, which is what the
caller is reporting. A real memory shortage surfaces again at the next allocation.

Choices, each with its reason:

1. **A distinct name, not an overload.** Checked with the Kotlin 2.5.0 compiler: `catchingFailures(() -> R)` beside
   `suspend catchingFailures(suspend () -> R)` is an overload ambiguity at every call with a lambda inside a coroutine,
   whether the lambda suspends or not. `suspend…` is Kotlin's prefix for a suspending variant.
2. **In coroutine code, always the coroutine form, even around code that doesn't suspend.** The blocking form sets the
   interrupt flag again, which is right on a thread of one's own and wrong on a dispatcher's worker. Row 41 moves to
   the coroutine form for this reason, and so does F's decode site (F3). Rows 30 and 31 keep the blocking form on
   purpose: they run inside Pulsar's blocking `Schema.decode`, where the catch runs on the very thread that was
   interrupted, with no suspension in between, so setting the flag again restores that thread's own state. (Which
   thread that is doesn't matter: v4 decodes lazily, on whichever thread calls `getValue()`.) The compiler can't hold this rule, so the check names it as a limit (section 6).
3. **When the caller is cancelled, the caller's cancellation wins, whatever the block threw** (fatal failures aside).
   Rethrowing only when the failure is itself a `CancellationException` would return an `IOException` from a socket
   the cancellation closed as an ordinary failure, to be logged, recorded or retried by a caller already cancelled.
   The five hand-written sites already do this. The block's own failure is not suppressed onto the cancellation: the
   cancellation exception is the job's, which may be an instance the canceller reuses (a cached cause, or kotlinx's
   own), so suppressing onto it would leak one coroutine's failures into another's and grow without bound. The lost
   failure is a consequence of the cancellation.
4. **Fatal failures before cancellation,** in both coroutine forms.
5. **`@file:MustUseReturnValues` on both policy files.** Checked with the 2.5.0 compiler in its default `check` mode:
   `catchingFailures { … }` as a bare statement warns, while `.onFailure { … }` and `.getOrElse { … }` don't. A
   dropped result is a silent catch-all, so section 6 makes it an error.
6. **`suspendCatchingEverything` returns a `Result`** like the other forms, and the caller writes
   `.onFailure(::halt)`. A handler that throws is outside the policy: its failure propagates out of the coroutine to
   its scope (for the processor, a `SupervisorJob`, so the thread's default handler prints it). That's why J2 makes
   `ProcessHalter.halt` start its deadline thread before it logs anything.
7. **`rethrowingAfter` replaces the rethrow exemption the first draft gave the check.** Rethrowing by hand has too many
   spellings a token rule can't judge (`if (x) throw e`, `a ?: throw e`, shadowing, translating then rethrowing);
   one inline helper has none. Inline, so the guarded block can suspend.
8. **`exceptionsOnly()`** keeps today's behaviour at the eight sites that translate exceptions and let errors pass
   (rows 29 to 31, 34, 39, 49, 51, 52), instead of each writing `if (it !is Exception) throw it`.
9. **No length cap in `description()`.** No real need found: the parsers we use bound what their messages quote, and
   request headers are bounded by Jetty. Escaping stays in each log format, because JSON and plain text escape
   differently.

### The cancellation semantics, as tiny models

Each case is a coroutine `caller` running code around `suspendCatchingFailures`; “caller active” is
`currentCoroutineContext().isActive` at the moment of the catch.

| # | Case | Code | Caller active? | Outcome |
|---|---|---|---|---|
| 1 | Active, ordinary failure | `send` throws `IOException` | yes | `Result.failure(IOException)` |
| 2 | Caller cancelled | `caller.cancel()` while the block waits in `delay` | no | the caller's `CancellationException` is rethrown; the statement after the call never runs |
| 3 | Timeout inside the block | `suspendCatchingFailures { withTimeout(1.seconds) { delay(2.seconds) } }` | yes | `Result.failure(TimeoutCancellationException)`; the caller carries on |
| 4 | Timeout around the policy | `withTimeout(1.seconds) { suspendCatchingFailures { delay(2.seconds) } }` | no | rethrown: `withTimeout` throws to its own caller, and `withTimeoutOrNull` returns null |
| 5 | Awaiting a task cancelled elsewhere | `suspendCatchingFailures { deferredFromAnotherScope.await() }` | yes | `Result.failure(CancellationException)` |
| 6 | Nested scope, a child fails | `suspendCatchingFailures { coroutineScope { launch { error("boom") } } }` | yes (only the inner scope is cancelled) | `Result.failure(IllegalStateException("boom"))` |
| 7 | Nested scope, the caller is cancelled | `caller.cancel()` inside `coroutineScope { … }` in the block | no | rethrown |
| 8 | Another failure while the caller is cancelled | `try { awaitCancellation() } finally { throw IOException() }` | no | the caller's cancellation is rethrown; the `IOException` is dropped (choice 3) |
| 9 | Fatal | the block throws `OutOfMemoryError`, the caller active or not | either | the `OutOfMemoryError` is rethrown |
| 10 | Success while cancelled | the block returns without suspending after the caller was cancelled | no | `Result.success`; the caller stops at its next suspension point |
| 11 | Interruption | `withContext(Dispatchers.IO) { throw InterruptedException() }` | yes | `Result.failure(InterruptedException)`; no thread's flag is set |
| 12 | Under `NonCancellable` | `withContext(NonCancellable) { suspendCatchingFailures { … } }`, any cancellation | always yes | `Result.failure(…)`: every cancellation is the block's own |

Case 6 shows that only the inner scope is cancelled when a child fails: the caller stays active, so the child's failure
is returned. `suspendCatchingEverything`
follows the same table, except that in case 9 it returns the fatal failure, whether the caller is active or not.

## 3. Every broad catch in main code, in one pass

Columns: the site; what it does today; what it becomes; **K** = kept exactly, **B** = strictly better. “Plain errors”
are errors other than fatal ones (`AssertionError`, `NotImplementedError`).

**Where a B is proven.** A B that comes only from what the policy itself decides (fatal failures pass on, an
interruption is kept, a cleanup failure is suppressed) is proven by the policy's own tests, since a rule is tested
where it's decided (test-strategy rule 10); the site adds no logic of its own. A B that depends on the site's own logic
has a test of its own in section 7.

### Rethrowing and typed catches (rows 1 to 17, and row 46)

| # | Site | Today | Becomes | | Why |
|---|---|---|---|---|---|
| 1 | swissknife kotlin/extensions `CatchingFailures.kt:14` | the policy | moved unchanged into `kotlin/failure-policy`, the exempt source set | K | |
| 2 | swissknife core/domain `StandardLifecycleManager.kt:21` | catch `Throwable`, rethrow it with the steps' failures suppressed | `rethrowingAfter(cleanUp = { failure -> shutdown.failures.forEach { failure.addSuppressed(it.cause) } }) { shutdown.steps() }` | K | always rethrew the same instance |
| 3 | swissknife security/scan `Retries.kt:44` | catch `Throwable`, release, rethrow | `rethrowingAfter(cleanUp = { release() }) { attempt() }` | K | same suppression and interrupt handling as `releaseAfter` |
| 4 | tools package-migrator `StaticPackageMigration.kt:63` | catch `Exception`, roll back, rethrow | `rethrowingAfter(cleanUp = { restoreOriginals() }) { … }` | B | it now also rolls back on an `Error`, and a failing rollback is suppressed onto the original failure instead of replacing it (both decided by `rethrowingAfter`) |
| 5–11 | swissknife json/utils `JsonExtensions.kt:13, 16, 19, 21, 23, 29, 35` | `runCatching { getX(field) }.getOrNull()` | `try { getX(field) } catch (_: JSONException) { null }`, and for `getBigInteger` also `catch (_: ArithmeticException) { null }` | B | org.json's getters throw `JSONException`, except `getBigInteger`, which truncates a decimal with `toBigInteger()` outside its own catch, so a value too small for that (`1e-999999999`) throws `ArithmeticException`; with both typed catches the null is unchanged, and fatal failures no longer read as “absent” |
| 12 | swissknife json/utils `JsonExtensions.kt:31` (`getItem`) | `runCatching { get(index) as JSONObject }` | typed catch of `JSONException` and `ClassCastException` | B | the two ways it fails today |
| 13 | swissknife core/domain `SpecificCurrencyAmountTemplate.kt:48` | `runCatching { toBigIntegerExact() }.getOrElse { throw IAE(it) }` | `catch (failure: ArithmeticException) { throw IllegalArgumentException(failure) }` | B | same exception and cause; an out-of-memory error is no longer reported as a bad amount |
| 14 | swissknife core/domain `Version.kt:50` | catch `Exception`, fall back to `Simple` | typed catches of `IllegalArgumentException` and `IllegalStateException`, the two `Semantic.parse` throws | K | |
| 15 | swissknife logger/core `LoggingNameResolver.kt:25` | catch `Exception` around `getDeclaredField` | `catch (_: NoSuchFieldException)` | K | the only exception it throws now the security manager is gone |
| 16 | modulith payment-command-endpoint `ApplicationImplementation.kt:43` | catch `Exception`, return a result for one type, rethrow the rest | `catch (_: SendPaymentCommand.CannotTargetSourceAccountException) { return CannotTargetSourceAccount }` | K | |
| 17 | swissknife security/scan `Retries.kt:56` (`releaseAfter`) | catch `Throwable`, suppress onto the first failure | deleted: row 3's `rethrowingAfter` does it through `addSuppressedFailureOf` | K | |
| 46 | tools license-audit `LicenseAudit.kt:1033` | `runCatching { httpClient.send(…) }.getOrNull()` | `rethrowingAfter(cleanUp = { cachedPom.toFile().delete() }) { try { httpClient.send(…) } catch (_: IOException) { null } }`, so the half-written cache file is still deleted (`LicenseAudit.kt:1022`, `:1033-1037`) whatever ends the fetch | B | an interruption now stops the audit instead of the remaining repositories being fetched regardless, and leaves no cache file behind (test in section 7). `send`'s other exceptions (`IllegalArgumentException` for a request that couldn't be built) can't arise from these requests |

### No exception needed (rows 18, 19)

| # | Site | Today | Becomes | | Why |
|---|---|---|---|---|---|
| 18 | swissknife avro/schema/repository/domain `LocalResourcesAvroSchemaRepository.kt:10` | reads the whole schema and catches any failure to answer “does it exist?” | `ResourceLoader.resolveOrNull(path)?.let { ResourceAvroSchemaLocator(path) }`. `resolveOrNull` is new in resource-utils; its KDoc says null means “not on the classpath”, and that a name in URL form is returned as its URL unchecked, as `resolve` does. `resolve` becomes `resolveOrNull(…) ?: notFound` | B | present and absent schemas answer as before; a present but unreadable one now gives a locator whose read fails with its own I/O error, instead of reading as absent (test in section 7). A root package in URL form was never supported by the repository's other half (`findAllInNamespace` scans the classpath); with one, a missing schema now fails on reading instead of reading as absent |
| 19 | lattice framework/core `Position.kt:34` | `runCatching { distanceTo(other) }.getOrNull()` | `if (isRelatableTo(other)) distanceTo(other) else null`, with `isRelatableTo` an internal top-level function in `Position.kt` that `requireRelatable` uses too | B | the same answers for the default `distanceTo`; an implementation's own failure inside an overridden `distanceTo` now surfaces instead of reading as “unrelated” (test in section 7) |

### Rewritten without a catch (rows 20 to 24): section 4

`Access.kt:54, 56`, `InvocationContext.kt:55, 62` (swissknife correlation/core/domain) and `Message.kt:54` (swissknife
messaging/domain).

### Blocking code, onto `catchingFailures` (rows 25 to 45 and 47, except 41)

| # | Site | Today | Becomes | | Why |
|---|---|---|---|---|---|
| 25 | swissknife correlation/core/domain `Toggle.kt:8` | `runCatching { … }.isSuccess` | `catchingFailures { … }.isSuccess` | B | fatal failures no longer read as “doesn't accept” |
| 26–28 | swissknife openapi/checking/checker `ExamplesSchemaComplianceRule.kt:96, 99, 102` | `runCatching { … }.getOrElse { violation }` | `catchingFailures { … }.getOrElse { violation }` | B | fatal failures pass on (risk 4 on stack overflows) |
| 29 | swissknife openapi/provider `LocationBasedOpenApiProvider.kt:48` | catch `SSLHandshakeException`, then `Exception`, wrap in `ReadContentException` | `catchingFailures { read(location) }.exceptionsOnly().getOrElse { throw it.asReadContentException(location) }`, the SSL message chosen by type | B | plain errors still pass unwrapped; an interruption now keeps the flag (decided by the policy) |
| 30 | swissknife pulsar/avro/serialization `PulsarSchemas.kt:70` | catch `Exception`, wrap in `SchemaSerializationException` unless it is one | `catchingFailures(step).exceptionsOnly().getOrElse { throw it as? SchemaSerializationException ?: SchemaSerializationException(it) }` | B | errors pass as before (this matters for change I: an undecodable message is skipped, a mapping bug isn't); an interruption in the writer-schema fetch (`getSchemaByVersion(…).get()`) now keeps the flag of the thread it interrupted |
| 31 | swissknife pulsar/json/serialization `PulsarSchemas.kt:18` | catch `Exception`, wrap in `SchemaSerializationException` (no pass-through) | `catchingFailures { … }.exceptionsOnly().getOrElse { throw SchemaSerializationException(it) }` | B | as row 30, with no pass-through, as today |
| 32 | swissknife pulsar/utils `PulsarAdminClientExtensions.kt:24` | `runCatching { update partitions }.onFailure { create }` | `catchingFailures { … }.onFailure { create }` | B | fatal failures no longer trigger a create |
| 33 | swissknife security/scan `DockerImageSecurityAssertions.kt:78` | `runCatching { File(path).readText() }.getOrNull()` | `catchingFailures { … }.getOrNull()` | B | as 32 |
| 34 | swissknife security/scan `TrivyImageScanner.kt:128` | catch `Exception` into `Attempt.Failed` | `catchingFailures { … }.exceptionsOnly().getOrElse { Attempt.Failed(it as Exception, output) }` | B | a plain error still propagates instead of being retried; an interruption now keeps the flag |
| 35–38 | swissknife security/scan `TrivyImageScanner.kt:167, 168, 173, 174` | `runCatching { read logs }.getOrDefault("")` | `catchingFailures { … }.getOrDefault("")` | B | as 32 |
| 39 | swissknife security/scan `TrivyImageScanner.kt:196` | catch `Exception` into `TrivyScanFailed` | `catchingFailures { … }.exceptionsOnly().getOrElse { throw TrivyScanFailed(…, cause = it) }` | K | a plain error still propagates, rather than becoming a `TrivyScanFailed` that row 34 would retry |
| 40 | swissknife web/api/utils `CatchAndLogErrorsRequestFilter.kt:17` | catch `Throwable`, rethrow non-`Exception`s, log, answer 500 | `catchingFailures { next(request) }.getOrElse { log; 500 }` | B | a plain error from a handler now gets our logged 500 with its fixed body instead of Jetty's (test in section 7) |
| 42 | pillar web/api/gateway `GatewayInvocationContextFilter.kt:78` | `runCatching { context }.map { next(…) }.getOrElse { refusal }` | `catchingFailures { context }.map { next(…) }.getOrElse { refusal }` | B | fatal failures no longer answer 400 (risk 4) |
| 43 | pillar web/api/utils `GatewayInfoContextParsingFilter.kt:27` | `runCatching`, then `isSuccess` / `exceptionOrNull()!!` | `catchingFailures { … }.fold(onSuccess = { … }, onFailure = { refusal(request, it) })` | B | as 42, and the `!!` goes |
| 44 | pillar web/api/utils `GatewayInfoContextParsingFilter.kt:49` | `runCatching { decode }.getOrElse { error("… ${cause.message}") }` | `catchingFailures { … }.getOrElse { cause -> error("… ${cause.description()}") }` | B | as 42; a failure without a message names its class instead of printing “null” |
| 45 | tools license-audit `LicenseAudit.kt:462` | `runCatching { parse cache }` | `catchingFailures { … }` | B | as 32 |
| 47 | swissknife avro/schema/catalogue/test/utils `SchemaContainerTestSpecification.kt:18` | `val result = runCatching { … }` (a specification's act) | `val result = catchingFailures { … }` | K | |

### Coroutines (rows 41 and 48 to 61)

| # | Site | Today | Becomes | | Why |
|---|---|---|---|---|---|
| 41 | pillar messaging/implementation `MessagingEventProcessor.kt:69` (`decoding`, called inside `consume()`) | catch `Throwable` into `UndecodableMessageException` | `suspendCatchingFailures(action).getOrElse { throw UndecodableMessageException(…, cause = it) }`, `decoding` becoming `suspend` (choice 2) | B | a fatal failure now halts the processor as itself, not as an undecodable message (test in section 7). F's step 7 deletes this path and its test; if F's step lands first, row 41 drops out of J5 |
| 48 | swissknife core/domain `StandardLifecycleManager.kt:42` | catch `Exception`, rethrow if the caller is cancelled, else log and record | `suspendCatchingFailures { component.stop() }.onFailure { log; record }`; the internal `FailureToStop.cause` widens from `Exception` to `Throwable` | B | a plain error from one component's stop is recorded and the later steps run, as `ShutdownScope.stopping` promises (test in section 7). Cancellation is unchanged: it runs under `NonCancellable` (case 12), and no flag is set, so a later blocking stop step isn't interrupted |
| 49 | swissknife core/domain `Stoppable.kt:32` (shutdown hook) | catch `Exception`, log | `suspendCatchingFailures { stop() }.exceptionsOnly().onFailure { log }`; `stopOnJvmShutdown`'s KDoc narrows from “a failure to stop is logged” to “an exception thrown while stopping is logged” | K, except that a plain error during cancellation reads as the cancellation | a plain error escapes the hook thread as before; nothing can observe the difference short of exiting the JVM, so I don't claim one. One log line goes: a shutdown hook whose stop is interrupted by a cancellation no longer logs it as “Failed to stop”, since the policy rethrows the cancellation before the log |
| 50 | swissknife readiness/domain `ReadinessProbes.kt:115` | catch `Exception`, `ensureActive()`, log, `Failed` | `suspendCatchingFailures { coroutineScope { … } }.getOrElse { log; Failed(…) }`; `lastThrown` widens to `KClass<out Throwable>` | B | a check throwing a plain error reports “failed”, still naming only the class; today it reaches every caller and `check()`'s `awaitAll` cancels the other components' answers (test in section 7). The class KDoc changes with it: line 40's “A check that throws an [Exception]” becomes “A check that throws”, and line 41's “An [Error] reaches every caller” becomes “A fatal failure reaches every caller”. `ReadinessProbes.kt:108`, the typed catch of `CancellationException` in `resultUnlessCancelled`, stays: it's a hand-written cancellation rule, kept as it is and reviewed against rule 43 |
| 51 | swissknife pulsar/utils `PulsarReadinessCheck.kt:27` | catch `Exception`, `ensureActive()`, `Failed` | `suspendCatchingFailures { … }.exceptionsOnly().getOrElse { Failed(…) }` | K, except that a plain error during cancellation reads as the cancellation | the policy's `ensureActive()` runs before `exceptionsOnly()`, so a plain error thrown while the caller is being cancelled becomes the cancellation, where `catch (Exception)` let it through; the caller is cancelled either way |
| 52 | swissknife sql/postgres/utils `PostgresReadinessCheck.kt:29` | the same | the same, wherever `PostgresReadinessCheck` lives at J1's base (M may move it first) | K, except that a plain error during cancellation reads as the cancellation | as row 51 |
| 53 | pillar messaging/implementation `MessagingEventProcessor.kt:79` (retry loop) | catch `Throwable`, `ensureActive()`, log, wait, retry | `suspendCatchingFailures { action() }` in the loop | B | a fatal failure now halts the process through row 54 instead of being retried for ever (test in section 7) |
| 54 | pillar messaging/implementation `MessagingEventProcessor.kt:45` (outer loop) | catch `Throwable`, `ensureActive()`, log, `onFatalFailure` | `suspendCatchingEverything { messages.collect { … } }.onFailure(::halt)` | B | the same, except that a fatal failure thrown while the processor is being stopped now still halts, where `ensureActive()` used to hide it behind the cancellation (test in section 7) |
| 55–61 | element compliance-plan-outputs-manager repository test/specification `CompliancePlanOutputsRepositoryTestSpecification.kt:367, 383, 403, 604, 610, 617, 623` | `val attempt = runCatching { repository.… }` | `val attempt = suspendCatchingFailures { repository.… }` | K | a specification's act |

### Messages and stack traces of caught failures read in log text

| Site | Change | Step | | Why |
|---|---|---|---|---|
| `ReadinessProbes.kt:126`, `MessagingEventProcessor.kt:47`, `GatewayInfoContextParsingFilter.kt:42`, `GatewayInvocationContextFilter.kt:175` | `${error.message}` becomes `${error.description()}` | J2, J5, J6 | B | no “null”, and a failure whose message can't be read no longer throws out of the catch handling it |
| swissknife core/domain `ProcessHalter.kt:23` | starts the deadline thread first, then logs `reason.description()` | J2 | B | a reason whose message throws can no longer stop the halt from starting (test in section 7) |
| pillar web/api/utils `LensFailureResponses.kt:23` | `failure.cause?.message` (request content) becomes `failure.cause?.description() ?: "no cause"` | J6 | B | read safely; “no cause” instead of “null” (test in section 7) |
| swissknife security/scan `TrivyImageScanner.kt:209` | `failed.cause.message?.let { … }` becomes `failed.cause.description()`, so the class-name fallback on line 210 is dead and goes | J2 | K | the summary reads the same whenever there is a message |
| logger/core `DefaultFormatToString.kt:13`, logger/json/formatter `DefaultFormatToJson.kt:31` | `stackTraceToString()` becomes `stackTraceText()`; JSON's `message` field becomes `description()` | J2 | B | section 5 |
| swissknife avro/serialization/utils `AvroSerializationUtils.kt:26` | `catch (e: NullPointerException) { error(e.message!!) }` becomes `error(e.description())` | J3 | B | a null pointer exception without a message (which the JVM's helpful messages usually prevent, but not always) no longer throws a second `NullPointerException` from `!!` |

The two violation messages in `ExamplesSchemaComplianceRule.kt:210, 215` describe exceptions from json-sKema about our
own specification files; they stay as they are.

### Sites F and M will add, and what each must become

These come from the designs as they stand: /Users/msollecito/coding/workspace-worktrees/workspace-pulsar-design/analysis/pulsar-v5-migration-design.md
(F, at `c69efce`) and /Users/msollecito/coding/workspace/analysis/jdbc-switch-design.md (M). The lead passes F's
amendments to the Pulsar design's fix round.

| # | Planned site | Design says | Must become |
|---|---|---|---|
| F1 | `PulsarClientInternals.kt` wrapper around each call into Pulsar's internals (F §3.7 item 5.4, line 395; also line 185) | catches `ReflectiveOperationException`, `RuntimeException` and `LinkageError` into a sealed `Applied` / `Refused(cause)` | a typed catch of `ReflectiveOperationException` and `LinkageError`, then `catchingFailures { … }` for the rest, all mapped to `Refused`. **A named exception to rule 43, stated as a rule (lead's decision): a `LinkageError` is handled only where code probes an optional or internal API**, because a class, field or method missing from the library build on the classpath is then exactly the expected outcome being probed. It has two sites: this one, and gradle-plugins' `CheckMinimumDependencyVersionsTask.kt:46`, which probes Gradle's internal version ordering and turns a missing one into a `GradleException` naming the cause. The typed catch isn't a root type, so the check passes it; the design, each site's KDoc or comment, and code-style rule 43 (an owner edit, section 8, note 2) state the rule |
| F2 | The same file's `brokerEntry` read (F line 533) | returns null on any failure, `LinkageError` included, logging once | the same shape as F1 |
| F3 | The decode classifier around Pulsar's `value()` (F §3.3, `PulsarDecoding.decode`, table rows 1 to 18) | catches everything and classifies it, rows 10 (`StackOverflowError`) and 11 (any other `Error`, such as `OutOfMemoryError`) as **Retry** | `suspendCatchingFailures { message.value() }`, since `receive()` is coroutine code and choice 2 holds there even around a call that doesn't suspend (lead's decision), then the classifier over the returned failure. Rows 10 and 11 become fatal: rethrown, reaching the processor's last resort, which halts (lead's decision, section 11, item 1; passed to the Pulsar design's fix round) |
| F4 | The decode retry inside `receive()` (F §3.3 item 3) | re-attempts a decode that must be retried, waiting by `DecodeRetry` | each attempt through F3; the wait is a suspension, so the loop stops on the caller's cancellation |
| F5 | The subscribe retry (F §3.2 item 5) | retries a failed subscribe with capped backoff until stopped | each attempt through `suspendCatchingFailures`, so a fatal failure halts and a stop ends the loop |
| F6 | The client and per-consumer readiness checks (F §3.9) | a producer on a missing tenant: `NotFoundException` passes, other failures fail, naming the cause | the typed catch of the expected `NotFoundException`, then `suspendCatchingFailures { … }.exceptionsOnly()` as rows 51 and 52, with the same exception: a plain error during cancellation reads as the cancellation |
| M1 | The virtual-thread hand-off (M §3 item 1, the atomic slot) | a blocking task's outcome must resume the waiting coroutine, whatever it throws | no catch of ours: run the task as a `CompletableFuture` on the virtual-thread executor and `await()` it, as the JDK future carries every `Throwable`, fatal ones included, to the waiter, who applies the policy. The task keeps code-style rule 48's atomic slot inside it: cancelling `await()` doesn't stop the blocking call, so a resource the task acquires after the waiter left is handed to the slot and closed by whichever side sees the other's mark. If a hand-written resume is needed instead, it goes into the policy module as a helper |
| M2 | The client's typed catches of `SQLException` and `CancellationException` (M line 575) | typed | stay typed, which the check passes; the `CancellationException` ones are hand-written cancellation rules, reviewed against rule 43 like `ReadinessProbes.kt:108` |

J10 starts by running the inventory again, so any site F, M or anything else added since gets its own change before
the version move.

## 4. The sealed-result migration

**`…OrFailure` (five functions): kept, without their catch** (J4). The owner overruled their deletion (29 December
2026): “Those are libraries. If I'm not using a function it doesn't mean it has no value. Are they useful? Keep them.
Are they flawed, tell me.” The rule holds across J: a library function with no caller in the workspace is kept unless
it is flawed, and then the flaw is fixed. J deletes no API.

| Function | Today | Becomes |
|---|---|---|
| `Access.authenticatedOrFailure()` | `runCatching { authenticatedOrThrow() }` | `authenticatedOrNull()?.let { Result.success(it) } ?: Result.failure(…)`, the failure the same `IllegalStateException` `authenticatedOrThrow()` throws |
| `Access.unauthenticatedOrFailure()` | the same shape | the same shape, over `unauthenticatedOrNull()` |
| `InvocationContext<Access>.authenticatedOrFailure()` | the same shape | the same shape |
| `InvocationContext<Access>.unauthenticatedOrFailure()` | the same shape | the same shape |
| `Message<*>.keyOrFailure()` | the same shape | the same shape, over `keyOrNull`; it sits in messaging-domain, which Pulsar's change has in flight, so J10's inventory re-run takes it |

**The flaw.** Each wraps `…OrNull() ?: error(…)` in `runCatching`, so besides the expected failure it would also return
a cancellation or a fatal failure as a `Result`. Nothing in the `…OrNull()` call can throw either in practice, but the
form invites it. **Kept (K):** every outcome stays the same, the failure an `IllegalStateException` with the message
`…OrThrow()` gives, so `AccessTestFactoryTests` stays as it is. The message is one fact in two places, so each
`…OrThrow()` and `…OrFailure()` pair shares a private function building the exception.

**`…OrNull` built on catches (ten functions): stay nullable**, rows 5 to 12, 18 and 19. Where an outcome has more than
one way to go wrong, the codebase's pattern is a sealed result (`JsonParsing<…>`, `ReadinessCheckResult`).

**The return-value checker.** In its default `check` mode, Kotlin 2.5 reports unused results only for declarations
marked `@MustUseReturnValues`, which the standard library is; marking the policy files brings the policy under it. The
full mode stays the trial the plan has as recommendation 7.

## 5. What the description helpers add beyond 1.0.103

1. **Escaping that covers more than ASCII, and the failure itself.** 1.0.103's `\p{Cntrl}` is ASCII-only, so C1
   controls (U+0085, U+009B) and the bidirectional overrides pass, and the failure's stack trace isn't escaped at all.
   J2 escapes both the message and the stack trace with
   `[\p{Cc}\p{Zl}\p{Zp}\u202A-\u202E\u2066-\u2069&&[^\n\t]]`, escaping before indenting, so no line break slips past
   the indent. A carriage return is now escaped rather than turned into an indented line.
2. **Reading a failure can't make logging throw.** `message`, `toString()` and the stack trace run the thrower's code,
   and a recursing `getMessage()` or a chain of 10,000 causes throws `StackOverflowError` from `stackTraceToString()`.
   Both log formats read the failure through `stackTraceText()` and `description()`, which never throw.
3. **No “null”.** `description()` names the class when there's no message; the JSON format's `message` field becomes
   `description()`, so it's never blank.

## 6. The build check

**What it refuses**, in the Kotlin source sets the owner's answer to question 1 (section 11) puts in scope, of every
module that applies `sollecitom.kotlin-library-conventions` (which every role plugin applies), and in gradle-plugins'
own sources (build-and-checks rule 4):

1. a try's `catch` clause whose type is `Throwable`, `Exception`, `RuntimeException` or `Error`: plain, fully
   qualified (`kotlin.…`, `java.lang.…`), in backticks, through an import alias, or through a chain of typealiases
   declared in the same source set, resolved transitively;
2. any use of `runCatching`, `mapCatching` or `recoverCatching`, with or without a receiver, or referenced;
3. every other `catch` token, as Flow's `.catch` operator, which catches fatal failures too: `flow.catch { }`,
   `fun <T> Flow<T>.safe() = catch { … }`, `with(flow) { catch { } }`;
4. any use of `stackTraceToString` or `printStackTrace` (code-style rule 24: describing a failure has one direct form,
   `stackTraceText()`).

**How it reads code.** With the Kotlin lexer (`org.jetbrains.kotlin.lexer.KotlinLexer`), never raw text. I ran it from
kotlin-compiler-embeddable 2.5.0 on a sample: it tokenises our experimental syntax (`context(…)`, `companion fun`),
keeps comments and string parts as their own tokens, and tokenises `${…}` templates as code. Names are compared with
backticks stripped.

**Telling a try's `catch` from Flow's.** The check matches braces over the whole file, recording what opened each block
(`try`, a catch clause, anything else). A `catch` token is a try clause only when the nearest preceding token, skipping
whitespace and comments, is a `}` that closes a `try` block or an earlier catch block. Every other `catch` token is
rule 3. The clause's parameter is read after any annotations (`catch (@Suppress("x") e: Throwable)`) and before an
optional trailing comma.

**Where it gets the lexer.** The task reads the Kotlin plugin's own `kotlinCompilerClasspath` configuration, so it's
the exact version each module compiles with, and runs in a Gradle worker with class-loader isolation (build-and-checks
rule 8). gradle-plugins compiles the worker against `kotlin-compiler-embeddable` as `compileOnly`, at the catalog's
Kotlin version, and its unit tests have it as `testImplementation`. The canary's TestKit build applies the Kotlin
plugin, so its `kotlinCompilerClasspath` supplies the lexer as in any real module.

**Its one exemption** is exactly the main source set of `kotlin-failure-policy`, which holds the policy and nothing
else. That module declares it in its build script (`failurePolicy { holdsThePolicy() }`), and no other module may.
It's a module-level declaration, never a package. The task fails if a module declares it and its main source set holds
none of the refused forms, so the declaration can't go stale, and fails if two modules in one build declare it. The
policy module's test source set is checked like any other.

**gradle-plugins' own sources.** gradle-plugins doesn't apply its own conventions, so a unit test runs the same rule
over its main and test source directories, which the test task passes in from the build's source-set model (never a
hard-coded path), and expects no finding.

**What it says.** One line per finding, naming what to do:
`…/Toggle.kt:8: runCatching catches everything, including the caller's cancellation and fatal failures: use catchingFailures { … }, or suspendCatchingFailures { … } in a coroutine, or catch the exception type you expect`.

**Limits, named in its doc.**

1. `retry` and `retryWhen` on a Flow, which can retry a fatal failure; a typealias to a root type declared in another
   module; and Java sources (none exist in these repos).
2. `catch (e: CancellationException)` and `catch (e: IllegalStateException)` in coroutines, which classify
   cancellation by hand (`CancellationException` is an `IllegalStateException`); these are left to review against
   rule 43.
3. A result discarded on purpose (`val _ = catchingFailures { … }`) or handled by an empty `.onFailure {}`; and the
   blocking form used inside coroutine code (choice 2).
4. A file that declares its own type called `Error` and catches it is flagged, which is the safe direction.
5. “No other module may declare `holdsThePolicy()`” is enforced only within one build: a module in another repo could
   declare it too and exempt its own main source set. Each repo builds alone, so no check sees both; review covers it,
   and the declaration is easy to search for.

**Shape and wiring.** `verifyFailurePolicy`, one task per source set plus an aggregate, wired into `check`, beside the
existing `verifyArchitecture` and named like it (build-and-checks proposes a `checkStyle` command, which this
workspace doesn't have). Inputs are the source files; the output is a report file, so it's up to date while the
sources are unchanged.

**Return values.** The same gradle-plugins release adds `-Xwarning-level=RETURN_VALUE_NOT_USED:error` to the Kotlin
convention: in `check` mode, a dropped result of the standard library or of the policy fails the compile. Change A
fixed the five warnings it reported in swissknife; how many the other repos hold is unknown, so J10 is where any show
up (risk 5).

## 7. Tests that fail without each subtle part

Each test names the wrong implementation it rules out. Coroutine tests run in `runTest` unless stated, and wait on
conditions, never on time. “The statement after the call never runs” is asserted with a flag set on the line after
the policy call, since kotlinx completes a cancelled coroutine exceptionally even when its body returns, so a job's
final state alone can't tell the variants apart.

**The coroutine policy** (`SuspendCatchingFailuresTests`):

1. `a timeout expiring inside the block` (case 3): returns the `TimeoutCancellationException`, and the statement after
   the call runs. Fails for a policy that rethrows every cancellation.
2. `the caller cancelled while the block runs` (case 2): the statement after the call never runs. Fails for
   `runCatching`.
3. `a timeout around the policy while the block fails for another reason`: `withTimeout(…) { suspendCatchingFailures {
   try { awaitCancellation() } finally { throw IOException() } }; reached = true }` throws
   `TimeoutCancellationException` and `reached` stays false. Fails for `runCatching` and for the variant that rethrows
   only when the failure is a `CancellationException`, both of which return the `IOException`.
4. `withTimeoutOrNull around the policy` (case 4): returns null, and the statement after the call never runs.
5. `awaiting a task cancelled elsewhere` (case 5): returns the `CancellationException`. Fails for a policy that
   rethrows on `is CancellationException` alone.
6. `a child failing inside a scope in the block`: a pin for case 6, returning the child's failure.
7. `another failure while the caller is being cancelled` (case 8): the statement after the call never runs. Fails for
   the rethrow-only-cancellations variant.
8. `an interruption inside the block` (case 11): `runBlocking { suspendCatchingFailures { withContext(io) { throw
   InterruptedException() } }; delay(10.milliseconds); "done" }` returns `"done"`, where `io` is a single-thread
   dispatcher the test owns, and the test thread has no interrupt flag afterwards. Fails for a policy that sets the
   flag again (`runBlocking` would cancel itself at the `delay`).
9. `a block that runs out of memory`, `a block that fails to link a class`: rethrown, as the blocking policy's tests.
10. `a fatal failure while the caller is being cancelled`: the `OutOfMemoryError` is rethrown, not the cancellation.

**The last-resort form** (`SuspendCatchingEverythingTests`): a fatal failure is returned (fails if built on the
policy); a fatal failure thrown while the caller is being cancelled is returned too (fails for the first draft's
`ensureActive()` first); any other failure while the caller is cancelled rethrows the cancellation; no thread's flag is
set.

**`rethrowingAfter`** (`RethrowingAfterTests`): rethrows the same instance; runs the cleanup on an `Error`; a cleanup
failure, even a fatal one, is suppressed, not thrown; the block can suspend. **`addSuppressedFailureOf`**
(taking over from `AttemptReleasingTests`): never suppresses a failure onto itself (`addSuppressed(this)` throws); sets
the flag again after an interruption. **`exceptionsOnly`**: rethrows an `Error`, keeps an `Exception`.

**The descriptions** (`FailureDescriptionsTests`): a failure whose `getMessage()` recurses is described by its class
name (fails if the read isn't contained, or goes through the policy, which rethrows the overflow); no message gives the
class name; `stackTraceText()` of a chain of 10,000 causes returns the class name and the failure's own frames (fails on
`stackTraceToString()`).

**The log formats** (`DefaultFormatToStringTests`, `DefaultFormatToJsonTests`): a failure whose message holds `ESC`,
U+0085, U+009B, U+202E and U+2066 prints each escaped, in the message and in the stack trace (fails on today's code); a
failure whose `toString` throws is logged, naming its class (fails today: the logger throws).

**Sites whose B depends on their own logic**, each failing on today's code:

1. `ReadinessProbesTests` (row 50): a check throwing `NotImplementedError` reports failed, and the other components
   still report.
2. `StandardLifecycleManagerTests` (row 48): a stop step throwing `NotImplementedError` is recorded, and the steps after
   it run; and after a step that threw `InterruptedException` from a coroutine on another thread, a later blocking
   stop step records no failure (fails if the coroutine policy set the flag again).
3. `CatchAndLogErrorsRequestFilterTests` (row 40): a handler throwing `AssertionError` gets the 500 with the fixed body.
4. `MessagingEventProcessorTests` (rows 41, 53, 54): a handler throwing `NoClassDefFoundError` halts with that failure
   (today it's retried for ever, so the bounded wait fails); a fatal failure while decoding reaches `onFatalFailure` as
   itself; a handler that throws `OutOfMemoryError` from a `finally` while the processor is being stopped still halts.
5. `ProcessHalterTests`: a reason whose `getMessage()` throws still calls the exit and the forced halt.
6. `LensFailureResponsesTests` (or the filter's own): a lens failure whose cause's `getMessage()` throws still answers
   400.
7. `LocalResourcesAvroSchemaRepositoryTests` (row 18): run in a thread of the test's own whose context class loader
   returns, for the schema's path, a URL whose stream fails, the repository gives a locator, and reading it fails with
   that I/O error (today: null). `ResourceLoaderTest`: `resolveOrNull` of a missing resource is null.
8. `PositionTests` in lattice framework/core (row 19): an implementation written in the test whose overridden
   `distanceTo` throws `IllegalStateException` for related positions makes `distanceToOrNull` throw it (today: null).
9. `WorkspaceLicenseAuditTests` (row 46): a POM fetch from a loopback server that sends the response headers and part
   of the body, then stalls, its thread then interrupted (the partial body makes `BodyHandlers.ofFile` create the file,
   so the cleanup has something to delete; a server that never answers would leave no file and the assertion would
   pass without the cleanup), ends the audit with the interruption instead of trying the next repository, and leaves no cache file
   at the POM's path (fails today on the first claim; the second pins the cleanup `rethrowingAfter` keeps).

**Pins that pass today** (they hold a bound risk 4 relies on, so they can't fail on today's code):
`GatewayInfoContextParsingFilterTests`, calling the filter directly: an invocation-context header nested exactly at
`JsonParsing.MAX_NESTING_DEPTH` (512) answers 400 for its schema, not with a stack overflow, and one level deeper
answers 400 from the JSON check.

**The build check** (gradle-plugins): unit tests on literal inputs for each refused form (plain, qualified, backticked,
import alias, a two-step typealias chain, an annotated parameter, a trailing comma, `runCatching` with and without a
receiver, `mapCatching`, Flow's `.catch` in each of the three spellings in section 6, `stackTraceToString`,
`printStackTrace`), a try whose block ends in a string template containing braces right before its `catch` (so brace
matching must skip template braces correctly), and each non-finding (a typed catch, `catch (e: CancellationException)`, a catch in a comment or a
string, the policy module's main source set). Further tests: a module declaring the policy with nothing refused in it
fails; two declaring modules fail; the rule over gradle-plugins' own sources finds nothing. **A canary**: a TestKit
build applying the real conventions, with one `runCatching` planted in its main source set, fails `check` naming the
file and line; another drops a standard-library result and fails to compile.

## 8. Rollout

Small single-purpose changes, each ending green with its own build. Heavy jobs go through the shared slot, one at a time.

| Step | Change | Repo | Reviewers | Depends on |
|---|---|---|---|---|
| J1 | The `kotlin-failure-policy` module, with `catchingFailures` and its tests moved into it and kotlin-extensions exposing it through `api`; the policy family (section 2) with its tests and `@file:MustUseReturnValues`; its swissknife users rows 2, 3, 17 and 48 to 50 (rows 51 and 52 move to J10); a short failure-policy section in swissknife's README | swissknife | **two** (published API, concurrency) | nothing |
| J1b | `Throwable.causes` keeps its seen set by identity, not equality, since equality runs the thrower's code | swissknife | one | J1 |
| J1c | `Throwable.causes` reads each cause through `catchingFailures`, since `getCause()` runs the thrower's code: a cause that can't be read ends the chain | swissknife | one | J1b |
| J2 | Both log formats read failures through the helpers; the escaping of section 5 for the message and the stack trace; `ProcessHalter`; the swissknife `.message` lines and `TrivyImageScanner.kt:209–210` | swissknife | one | J1 |
| J3 | The blocking sweep without API change: rows 5 to 15, 25 to 29, 33 to 40, 47, and `AvroSerializationUtils.kt:26` (rows 30 to 32 move to J10) | swissknife | one, **plus a hostile-input review** of rows 5 to 12 | J1 |
| J4 | The four `…OrFailure` functions in correlation-core-domain without their catch (section 4; `keyOrFailure` waits for J10, as messaging is in flight); add `ResourceLoader.resolveOrNull` and use it (row 18) | swissknife | **two** (published API) | J1 |
| — | Publish swissknife once, after J1 to J4 | | | |
| J5 | The processor: rows 41 (unless F's step 7 has removed it), 53, 54 and its `.message` line | pillar | **two** (concurrency), **plus a hostile-input review** of row 41 | swissknife published; before F's step 7 |
| J5w | CONTEXT.md stops calling the processor's retry-and-halt behaviour a “failure policy” (one word, one concept) | workspace | one | J5 |
| J6 | The gateway filters: rows 42 to 44, their log lines, `LensFailureResponses.kt:23` | pillar | one, **plus a hostile-input review** of rows 42 to 44 | swissknife published |
| — | Publish pillar | | | |
| J7 | One change per repo: lattice row 19; modulith row 16; element rows 55 to 61; tools rows 4, 45 and 46 | four repos | one each | swissknife (and pillar) published |
| J8 | The test sweep (the owner answered yes to question 1), one change per repo (swissknife 152, pillar 16, element 12, lattice 8, modulith 3, examples 1), the compiler telling which sites need the coroutine form. The test sites in the modules F and M rewrite (swissknife messaging-domain, the Pulsar and SQL modules: 47 sites; pillar messaging; the examples repo's Pulsar module) move to J10's re-run. Tests whose claim is that something escapes every catch (a fatal failure rethrown, a cancellation propagated) use assertk's `assertFailure { … }`: the one place an act sits inside an assertion, because capturing it with a catch would be the very thing under test | six repos | one each | J1 published |
| J9 | `verifyFailurePolicy` and the return-value error level, with tests and canary; ARCHITECTURE.md's “What fails the build” | gradle-plugins | **two** (published convention API, and it decides every repo's build) | held: it lands as J10's first step, rebased onto gradle-plugins main and bumped then (note 5) |
| J10 | First J9 lands, rebased onto gradle-plugins main and bumped at that time; then the inventory again (section 3), each new site its own change, rows 51 and 52 among them in their new homes (Pulsar's step 6 rewrites `PulsarReadinessCheck`, JDBC's step 5 deletes `PostgresReadinessCheck`, so neither is changed in J1), and rows 30 to 32 in theirs (the Pulsar implementation rewrites both `PulsarSchemas.kt` files and `PulsarAdminClientExtensions.kt`, so none is changed in J3), with rows 30 and 31's hostile-input review; the J8 test sites deferred from those modules; then every repo that uses the conventions (the seven here and acme-schema-catalogue) moves to the new gradle-plugins version, and `kotlin-failure-policy` declares the policy | eight repos | one | J9 published; J1 to J8; F's steps 6 to 9 and M's steps 4 and 5 landed |

Notes:

1. **F and M.** Rows 30 to 32, 51 and 54 sit in files F rewrites (rows 30 to 32, 51 and 52 move to J10's re-run instead of being changed first); row 41 is deleted by F's step 7; row 52 sits in the file
   M moves. J's changes still make them (a few lines each), so F and M rebase onto the policy's shape, and the sites F
   and M add have their target shape fixed in section 3. Their briefs carry the principle: “every broad catch goes
   through the failure policy; in coroutine code, `suspendCatchingFailures`, even around code that doesn't suspend”.
2. **Docs follow behaviour.** J1 adds swissknife's README section; J9 updates gradle-plugins' ARCHITECTURE.md;
   J5w the workspace's CONTEXT.md. Principle-doc edits are the owner's to confirm: build-and-checks rule 3's list, and code-style
   rule 43's named exception, a `LinkageError` handled only where code probes an optional or internal API. The test
   idiom is the workspace's own, so it goes in /Users/msollecito/coding/workspace/CONTEXT.md's workspace rules, not in
   the generic principles (section 11, question 1).
3. **Weight.** logger-core and logger-json-formatter gain a dependency on `kotlin-failure-policy` only, whose one
   dependency, kotlinx-coroutines-core, logger-core already carries through kotlinx-coroutines-slf4j. No module gains a
   third-party jar.
4. **kotlin-extensions re-exports the policy** through `api(projects.kotlinFailurePolicy)`, a named exception to
   build-and-checks rule 1 (lead's decision): once J9 lands nearly every module needs the policy, and kotlin-extensions
   already re-exports kotlinx-coroutines the same way, so its users reach the policy without a declaration each.
5. **J9 never reaches main before the sites are clean** (lead's decision, after both J9 reviewers). Once a
   gradle-plugins version is published, the workspace update's `update-internal-catalog-versions.sh` moves every
   repository onto it, so each would fail its build until its sites are fixed. J9's branch also sits on an older main
   and reuses a version main has since published. So J9 is held, and lands as J10's first step: rebased onto
   gradle-plugins main and bumped then, in the same pass that moves the repositories, with their sites already clean.

## 9. Behaviour kept and changed

Everything not listed is kept exactly. Each change is strictly better for the reason given, proven where section 3
says.

1. **Fatal failures now pass on** wherever a `runCatching` or `catch (Throwable)` swallowed or translated them (rows 5
   to 13, 25 to 28, 32, 33, 35 to 38, 41 to 45, 53); the processor halts on one instead of retrying it for ever, and
   halts even when one comes during a stop (row 54).
2. **Plain errors are contained at the boundaries that promise containment and have a test for it** (rows 40, 48, 50):
   HTTP answers our 500, a readiness check reports failed, one component's failed stop no longer stops the shutdown.
   Everywhere else that caught only `Exception`, they pass as before (`exceptionsOnly()`, rows 29 to 31, 34, 39, 49, 51,
   52). `ReadinessProbes`' KDoc changes to match (row 50).
3. **Interruptions are kept** on the thread that received them wherever blocking code swallowed them (every row onto
   `catchingFailures`; notably 29, 30, 31 and 34, which were marked K in the first draft), stop the licence audit (row 46), and are never set again on a coroutine's worker thread.
4. **Cleanup after a failure** rolls back on an `Error` too, and a failing rollback no longer replaces the original
   failure (row 4).
5. **Failures read safely in logs**: wider escaping in the plain format, the stack trace escaped too, no logger or halt
   failure from a failure's own code, a class name instead of “null” (sections 3 and 5).
6. **Two `…OrNull` answers** stop hiding a real failure (rows 18, 19).
7. **Five `…OrFailure` functions no longer catch broadly**, with every recoverable outcome kept (section 4).
8. **The build** refuses new broad catches and dropped policy results.
9. **An unreadable cause ends the chain instead of throwing** in `Throwable.causes` (J1c).

## 10. Risks and opportunities, ranked

1. **Overlap with F and M (high, schedule).** Three changes touching the same files invites merge churn and a rebase
   that quietly brings back a hand-written catch. Mitigation: J1 first and small; target shapes for F's and M's own
   sites written down now; J10 re-runs the inventory and the check catches any regression mechanically.
2. **F's decode table must change with J (medium, coordination).** Its rows 10 and 11 now halt (section 11, item 1);
   until the Pulsar design's fix round lands, the two designs disagree, and F's implementation must follow the revised
   table.
3. **Change I's skip rule depends on what counts as “undecodable” (high, correctness).** Rows 30 and 31 keep today's
   pass-through of errors deliberately, so a serde's `TODO()` can't become a skipped message.
4. **Stack overflows are fatal under the policy, on untrusted input (medium).** Rows 26 to 28, 41 and 42 to 44 caught
   `StackOverflowError` before. Row 41 decodes message bytes from outside and rows 42 to 44 request headers:
   1. the invocation-context header's JSON is bounded at 512 levels, by Jackson's check and by org.json's own limit,
      and a pin holds it (section 7);
   2. bearer tokens go through jose4j, whose JSON parser keeps its own stack rather than recursing;
   3. Avro decoding recurses only through a recursive schema: I scanned all 128 `.avsc` files in the workspace, 191
      references between named types, all resolved, and found no cycle, within a file or across files. A schema added
      later could introduce one; under F3 it would halt the processor rather than retry for ever on a stack that can't
      grow;
   4. the OpenAPI rule reads only our own specification files.
5. **The return-value error level could fail a repo's build A didn't cover (low).** J10 finds it at once; the fix is to
   handle the result.
6. **The test sweep's size (medium, scope).** 192 test sites, five times the main-code edits, all mechanical; the
   compiler finds the ones that need the coroutine form. Four bare `isFailure()` assertions (one inside a shared
   test-utils assertion) could pass on a fatal failure today, which the conversion ends.
7. **Opportunity: `Toggle.accepts` uses exceptions for an expected outcome.** It stays as it is in J, behind the
   policy; `Version.parse` stays too, as library API (section 4's rule).
8. **Opportunity: the check is the workspace's first source rule,** the place the other machine-checkable code-style
   rules would plug into later.

## 11. Decisions taken after the first round (lead, 29 December 2026)

1. **Fatal failures while decoding halt.** F's table retried `StackOverflowError` (its row 10) and any other `Error`
   (row 11). Both are fatal under rule 43: a retry in place reuses the same thread's stack and the same heap, so it can
   never succeed, while a consumer that halts is visible and restarts with more stack or heap. F3 follows this, and the
   lead has passed it to the Pulsar design's fix round. There is no second named exception to rule 43. F3 uses the
   coroutine form (choice 2, lead's decision after the reviewers split); rows 30 and 31 stay blocking, as they run
   inside Pulsar's blocking `Schema.decode`.
2. **The policy has a module of its own,** `kotlin-failure-policy`, created in J1, and the check's exemption is exactly
   its main source set (sections 2 and 6). The loggers depend on it alone (section 8, note 3).

**Answered by the owner:**

1. **The check covers test source sets** (owner, 29 December 2026: yes), so it covers **all source sets**. J8 converts
   the 192 test sites, one change per repo: each `runCatching` becomes `catchingFailures`, or `suspendCatchingFailures`
   where the act suspends, and tests whose claim is that a fatal failure or cancellation propagates use assertk's
   `assertFailure { … }`. `CatchAndLogErrorsRequestFilterTests.kt:43` (`stackTraceToString()`) moves to
   `stackTraceText()` in J8. The idiom is the workspace's own, so it's a local rule in
   /Users/msollecito/coding/workspace/CONTEXT.md under “Workspace rules” (applied by the lead); the generic test-style
   rule 9 stays as it is.

## 12. The first review round, finding by finding

| # | Finding | Resolution |
|---|---|---|
| 1 | The coroutine form must not set the interrupt flag | Section 2: the KDoc says why; case 11; test 8 replaced (a single-thread dispatcher makes “no thread left flagged” checkable); rows 30, 31, 34 marked B for the blocking form's kept interruption; the last-resort form never sets it either; row 41 moves to the coroutine form (choice 2) |
| 2 | Drop the rethrow exemption | `rethrowingAfter` (section 2, choice 7); rows 2, 3, 4 and 17 onto it; row 4 B; the one exemption is the policy module's main source set, declared at module level, never a package (section 6) |
| 3 | Classifying `catch` tokens, and the check's reach | Brace-matched try/catch clauses, every other `catch` as Flow's; backticks, typealias chains, annotated parameters, trailing commas, each with a unit test; limits named; `compileOnly` for the worker and how the canary gets the lexer; gradle-plugins' own sources; `stackTraceToString` and `printStackTrace` refused (section 6) |
| 4 | F and M add catch sites | Rows F1 to F6, M1, M2 with their target shapes and the named `LinkageError` exception; J10 re-runs the inventory; J10 waits for F's steps 6 to 9 and M's steps 4 and 5; row 52 wherever the file lives; row 41 deleted by F's step 7; J5w in the workspace repo |
| 5 | Unsharp tests | Section 7: the statement after the call asserted; test 3's block; the `withTimeoutOrNull` test; test 6 as a pin for case 6; the deep-JSON test restated as a pin that passes today, calling the filter directly; tests for rows 18 and 19; rows 49, 51 and 52 now K through `exceptionsOnly()`; row 39 now K; row 29's B is the policy's interruption, proven by the policy's test |
| 6 | The safe readers can throw | `description()` and `stackTraceText()` catch every `Throwable`, fall back to `javaClass.name` (plus the failure's own frames for the stack trace); tests for a recursing message and a 10,000-cause chain |
| 7 | Missed log sites | `ProcessHalter.kt:23` in J2 (deadline thread first), `LensFailureResponses.kt:23` in J6, each with a test |
| 8 | Plain-format escaping | The character class, for message and trace, escaping before indenting; C1 and bidi test cases (sections 5, 7) |
| 9 | Rows 29, 39, 46 | 29 and 39 rethrow non-`Exception`s through `exceptionsOnly()`; 46 a typed `IOException` catch, with a test |
| 10 | Row 41 in risk 4 | Risk 4 with the 512 bound, jose4j, Jackson, and the `.avsc` scan (no cycle, within or across files); the pin at `MAX_NESTING_DEPTH` |
| 11 | `suspendCatchingEverything` | Returns `Result`, `@MustUseReturnValues`; a fatal failure wins over cancellation (row 54 B, tested); a throwing handler specified (choice 6); case 8's dropped failure explained (choice 3) |
| 12 | Hostile-input reviews | Named for J3, J5 and J6 in section 8 |
| 13 | J4 proceeds | Section 4, with reviewer 1's fallback kept |
| 14 | J8's form for propagation tests | `assertFailure { … }`, stated in J8 |
| 15 | Accuracy | `isRelatableTo` internal (row 19); `resolveOrNull`'s KDoc and URL-form names (row 18); `FailureToStop.cause` and `lastThrown` widen (rows 48, 50); `TrivyImageScanner.kt:210` dead; `ReadinessProbes.kt:108` kept and the KDoc's line 40 updated (row 50); `AvroSerializationUtils.kt:26`; row 31's lack of pass-through; the `NonCancellable` caveat (KDoc, case 12); `Throwable.causes` by identity (J1b) |

## Appendix A: broad catches in test source sets (192)

All but one are `runCatching` acts, as test-style rule 9 prescribes. The other is a catch of `Exception` in
element-service's `LocalExampleServiceStarter.kt:78` (a Pulsar readiness poll in a test starter), which F replaces with
swissknife's readiness check. As the owner answered yes to question 1, each `runCatching` becomes `catchingFailures`, or
`suspendCatchingFailures` where the compiler says the act suspends, and tests of propagation use `assertFailure`.

| File | Count | Lines |
|---|---|---|
| element-service-example/content/modules/compliance-plan-outputs-manager/application/tests/…/ApplicationTests.kt | 1 | 174 |
| element-service-example/content/modules/compliance-plan-outputs-manager/application/tests/…/CompliancePlanEventProcessingTests.kt | 1 | 102 |
| element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/…/PostgresCompliancePlansRepositoryTests.kt | 1 | 72 |
| element-service-example/content/modules/compliance-plans-viewer/application/tests/…/CompliancePlanEventProcessingTests.kt | 1 | 84 |
| element-service-example/content/service/test/in-process/…/LocalExampleServiceStarter.kt | 1 | 78 |
| element-service-example/content/service/test/in-process/…/ServiceConfigurationTests.kt | 4 | 30, 40, 50, 60 |
| element-service-example/content/shared/compliance/plan/domain/model/…/MarketTests.kt | 1 | 17 |
| element-service-example/content/shared/compliance/plan/domain/model/…/StandardsDevelopingOrganizationTests.kt | 1 | 17 |
| element-service-example/content/shared/compliance/plan/messaging/serialization/avro/…/UnknownEnumSymbolTests.kt | 1 | 53 |
| examples/modules/pulsar/messaging/…/TransactionTests.kt | 1 | 28 |
| lattice/modules/framework/in-memory/…/InMemoryPositionTests.kt | 6 | 32, 42, 50, 75, 95, 98 |
| lattice/modules/usage-example/…/BoundaryConditionTests.kt | 2 | 69, 80 |
| modulith-example/content/modules/payment-command-endpoint/adapters/driven/nats/…/StubbedSendPaymentProcessingResultSubscriberTests.kt | 1 | 28 |
| modulith-example/content/service/test/in-process/…/ServiceConfigurationTests.kt | 2 | 30, 40 |
| pillar/modules/avro/serialization/core/…/CurrencyAmountAvroSerdeTests.kt | 2 | 37, 46 |
| pillar/modules/avro/serialization/core/…/IdAvroSerdeTests.kt | 1 | 33 |
| pillar/modules/avro/serialization/core/…/MonthAndYearAvroSerdeTests.kt | 1 | 41 |
| pillar/modules/json/serialization/core/…/CurrencyAmountJsonSerializationTests.kt | 1 | 40 |
| pillar/modules/json/serialization/core/…/MonthAndYearJsonSerializationTests.kt | 1 | 29 |
| pillar/modules/json/serialization/correlation/core/…/ToggleValueNumberJsonSerializationTests.kt | 3 | 27, 37, 47 |
| pillar/modules/messaging/implementation/…/MessagingEventProcessorTests.kt | 5 | 178, 188, 201, 275, 390 |
| pillar/modules/web/api/gateway/src/test/kotlin/GatewayTokenVerifierTests.kt | 1 | 88 |
| pillar/modules/web/api/test/utils/…/TestContainersLocalPodWithDrivingAdapterTests.kt | 1 | 27 |
| swissknife/modules/avro/serialization/utils/…/AvroGenericRecordTests.kt | 2 | 113, 121 |
| swissknife/modules/compliance-checker/domain/…/ComplianceRuleTests.kt | 1 | 61 |
| swissknife/modules/configuration/domain/…/ConfigurationProblemsTests.kt | 6 | 37, 47, 59, 88, 96, 112 |
| swissknife/modules/configuration/domain/…/EnvironmentKeyTests.kt | 3 | 51, 80, 90 |
| swissknife/modules/configuration/http4k/…/ConfigurationTests.kt | 4 | 45, 58, 86, 98 |
| swissknife/modules/core/domain/…/EmailAddressTests.kt | 2 | 21, 30 |
| swissknife/modules/core/domain/…/IdStringFormTests.kt | 1 | 60 |
| swissknife/modules/core/domain/…/IpAddressTests.kt | 7 | 23, 32, 41, 50, 59, 69, 78 |
| swissknife/modules/core/domain/…/KnownCurrenciesExampleTests.kt | 1 | 33 |
| swissknife/modules/core/domain/…/NameTests.kt | 1 | 31 |
| swissknife/modules/core/domain/…/ProcessHalterTests.kt | 1 | 31 |
| swissknife/modules/core/domain/…/StandardLifecycleManagerTests.kt | 7 | 37, 56, 86, 102, 117, 125, 145 |
| swissknife/modules/core/domain/…/StoppableShutdownTests.kt | 1 | 38 |
| swissknife/modules/core/domain/…/UUIDTests.kt | 1 | 186 |
| swissknife/modules/correlation/core/test/utils/…/AccessTestFactoryTests.kt | 2 | 73, 156 |
| swissknife/modules/correlation/core/test/utils/…/TraceTests.kt | 1 | 26 |
| swissknife/modules/cryptography/domain/…/KeyPairTests.kt | 1 | 38 |
| swissknife/modules/cryptography/implementation/bouncy-castle/…/XtsAesTests.kt | 1 | 37 |
| swissknife/modules/ddd/domain/…/HappeningTypeTests.kt | 1 | 86 |
| swissknife/modules/http4k/utils/…/BodyLensExtensionsTests.kt | 4 | 43, 54, 64, 75 |
| swissknife/modules/http4k/utils/…/ResponseExtensionsTests.kt | 1 | 41 |
| swissknife/modules/json/parsing/…/JsonParsingTests.kt | 7 | 35, 76, 117, 125, 151, 178, 202 |
| swissknife/modules/json/utils/…/JsonExtensionsTests.kt | 4 | 454, 464, 474, 484 |
| swissknife/modules/kotlin/failure-policy/…/CatchingFailuresTests.kt | 2 | 56, 64 (J8: `assertFailure`) |
| swissknife/modules/kotlin/extensions/…/DeferredExtensionsTests.kt | 1 | 25 |
| swissknife/modules/kotlin/extensions/…/FlowChunkingExtensionsTests.kt | 1 | 105 |
| swissknife/modules/kotlin/extensions/…/NumberExtensionsTests.kt | 1 | 23 |
| swissknife/modules/lens/correlation/extensions/…/ToggleValueLensTests.kt | 2 | 50, 60 |
| swissknife/modules/logging/standard/configuration/…/LoggingLevelConfigurationTests.kt | 1 | 57 |
| swissknife/modules/messaging/domain/…/CompositeEventProcessingUtilsTests.kt | 1 | 30 |
| swissknife/modules/messaging/domain/…/MessageContextTests.kt | 3 | 56, 64, 118 |
| swissknife/modules/messaging/domain/…/TenantAgnosticTopicTests.kt | 2 | 129, 137 |
| swissknife/modules/messaging/domain/…/TopicTests.kt | 5 | 141, 151, 161, 201, 222 |
| swissknife/modules/openapi/parser/…/OpenApiParserTest.kt | 5 | 26, 37, 49, 60, 77 |
| swissknife/modules/openapi/validation/http4k/validator/…/Http4kRequestOpenApiValidationTests.kt | 1 | 42 |
| swissknife/modules/protected-value/factory/aes/…/AesProtectedValueTests.kt | 3 | 37, 112, 139 |
| swissknife/modules/pulsar/domain/…/PulsarClientConfigurationTests.kt | 7 | 101, 111, 121, 136, 146, 159, 170 |
| swissknife/modules/pulsar/json/serialization/…/JsonPulsarSchemaTests.kt | 2 | 36, 46 |
| swissknife/modules/pulsar/messaging/adapter/…/PulsarMessagingTests.kt | 1 | 84 |
| swissknife/modules/readiness/domain/…/ReadinessProbesTests.kt | 1 | 244 |
| swissknife/modules/resource/utils/…/ResourceLoaderTest.kt | 4 | 49, 57, 65, 73 |
| swissknife/modules/security/scan/…/AttemptReleasingTests.kt | 4 | 61, 73, 85, 96 |
| swissknife/modules/security/scan/…/TrivyImageScannerTests.kt | 2 | 33, 43 |
| swissknife/modules/service/domain/…/ProcessHalterFromEnvironmentTests.kt | 3 | 45, 55, 65 |
| swissknife/modules/service/domain/…/ServiceModulesLifecycleTests.kt | 2 | 50, 83 |
| swissknife/modules/service/domain/…/StartupReadinessTests.kt | 2 | 64, 75 |
| swissknife/modules/sql/domain/…/SqlConnectionConfigurationTests.kt | 4 | 77, 91, 108, 119 |
| swissknife/modules/sql/migrator/flyway/…/FlywayDatabaseMigratorTests.kt | 5 | 44, 54, 66, 69, 85 |
| swissknife/modules/sql/postgres/migrator/flyway/…/PostgresFlywayMigratorTests.kt | 14 | 52, 64, 78, 90, 100, 121, 132, 141, 154, 156, 174, 176, 196, 203 |
| swissknife/modules/sql/postgres/pagination/utils/…/SelectPageTests.kt | 1 | 61 |
| swissknife/modules/sql/postgres/utils/…/PostgresClientAndCheckTests.kt | 2 | 136, 154 |
| swissknife/modules/web/api/utils/…/ContentNegotiationExtensionsTests.kt | 1 | 17 |
| swissknife/modules/web/api/utils/…/HealthHttpDrivingAdapterTests.kt | 2 | 58, 71 |
| swissknife/modules/web/api/utils/…/HttpApiTests.kt | 3 | 87, 208, 217 |
| swissknife/modules/web/api/utils/…/HttpDrivingAdapterConfigurationTests.kt | 2 | 36, 49 |
| swissknife/modules/web/api/utils/…/LoopbackShadowingTests.kt | 2 | 30, 42 |

## Appendix B: what I checked, and how

1. The inventory: every `catch` of the four root types (any spacing, plain, qualified, aliased) and every
   `runCatching`, `mapCatching`, `recoverCatching`, Flow `.catch`, `CoroutineExceptionHandler`, `stackTraceToString`,
   `printStackTrace` and typealias to a root type, in `.kt` and `.kts` files of the seven repos, outside `build/`. No
   Java sources exist in them. gradle-plugins and acme-schema-catalogue have none of the catches.
2. With the Kotlin 2.5.0 compiler from the Gradle cache, run directly on scratch files: the overload ambiguity (choice
   1), and that `@file:MustUseReturnValues` makes a dropped policy result warn in `check` mode while `.onFailure { }`
   doesn't (choice 5).
3. With kotlin-compiler-embeddable 2.5.0's `KotlinLexer` on a sample: experimental syntax, comments, strings,
   templates and import aliases tokenise as section 6 relies on.
4. A script over all 128 `.avsc` files: named types, the references between them, and cycles (none; risk 4).
5. Not run: any Gradle build or test. Claims about behaviour come from reading the code, and each that matters has a
   test in section 7.
