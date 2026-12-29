# Change J: the failure policy everywhere

Written 29 December 2026, 14:36 GMT, for two independent reviewers, before any code. Paths are relative to
/Users/msollecito/coding/workspace, and line numbers are those of each repo's `main` at the time of writing
(swissknife `cc2ac9a`, pillar `975c088`).

> **In short.** Code-style rule 43 asks every broad catch to go through one named failure policy, so fatal failures
> and the caller's cancellation are never swallowed. Change A added the blocking policy, `catchingFailures`, and one
> user. J adds the coroutine form and four small helpers beside it, moves all 61 broad catches in main code onto them (or
> removes the need for a catch), deletes five `…OrFailure` functions that wrap an expected outcome in an exception,
> and adds a build check, so a new broad catch fails the build. Most sites keep their behaviour exactly; the rest
> change only in ways that are strictly better, each listed with its reason. **What I ask of reviewers:** check every
> row of the inventory (section 3), the cancellation semantics and their tests (sections 2 and 7), and the check's
> exemptions (section 6).

## 1. What, why, and where the plan's framing changes

**The problem.** A hand-written catch-all is where fatal failures and cancellation get lost. Today, in main code:

1. pillar's event processor retries an `OutOfMemoryError` or a `LinkageError` in place, for ever
   (`MessagingEventProcessor.kt:79`), and reports one thrown while decoding as an undecodable message (`:69`);
2. `runCatching` in blocking code swallows an `InterruptedException` without setting the interrupt flag again, so the
   thread above never sees the interruption: the licence audit's POM download (`LicenseAudit.kt:1033`) carries on to
   the next repository after one;
3. a readiness check that throws a `NotImplementedError` makes the whole readiness report throw instead of reporting
   that one component as failed, because the hand-written catches take `Exception`;
4. five sites (three readiness checks and the processor's two loops) repeat the coroutine rule by hand, with
   `currentCoroutineContext().ensureActive()` in the catch, and a sixth (`StandardLifecycleManager.kt:42`) writes it
   another way.

**Why now.** F (Pulsar v5) and M (JDBC) are about to rewrite several of these files. If the coroutine policy lands first,
they write against it instead of copying the hand-written forms once more.

**Where the code disagrees with the plan.**

1. **The count is 61 in main source sets, not 47, plus 192 in test source sets.** I can't reproduce 47; 61 is every
   `catch` of `Throwable`, `Exception`, `RuntimeException` or `Error` and every `runCatching`, `mapCatching` and
   `recoverCatching` in the seven repos, with aliases, typealiases and spacing variants searched too (none exist). Per
   repo: swissknife 43, pillar 6, element-service 7, tools 3, lattice 1, modulith 1.
2. **Only 37 of the 61 need the policy.** Three already rethrow what they catch and are fine as they are (section 6
   recognises them). Twelve catch one expected exception type and become a typed catch. Two need no exception at all.
   Five are the `…OrFailure` wrappers, deleted. One is the policy itself, and one moves into it.
3. **The `…OrFailure` functions don't need sealed results: the sealed type already exists.** `Access` is sealed
   (`Authenticated`, `Unauthenticated`), and every wrapper has an `…OrNull` sibling. Four of the five have no caller
   anywhere; the fifth is called only by its own test. Wrapping them in a new sealed type would be behaviour no user
   needs (principle 7), so I'd suggest deleting them (section 4).
4. **The `…OrNull` functions built on catches stay nullable.** Their null means one thing (absent, or not of the asked
   type), which is what Kotlin's own `getOrNull` means. They lose the catch-all, not the null.
5. **Test code follows test-style rule 9 today, which prescribes `val attempt = runCatching { … }`.** Whether the
   check covers test source sets is the owner's call (question 1). The design works either way; the rollout keeps the
   test sweep in changes of its own, which drop out if the answer is no.
6. **One site must keep catching everything, fatal failures included:** the processor's outer loop hands any failure
   to `onFatalFailure`, which halts the process. No uncaught-exception handler is installed anywhere in the workspace,
   so a fatal failure passed on from there would kill the processor silently while the service stayed up. It moves
   onto a named last-resort form of the policy instead of an exemption mark.

## 2. The API

Everything lives in `swissknife/modules/kotlin/extensions`, package `…kotlin.extensions.throwables`, beside
`catchingFailures`. That module is already what nearly every other depends on, and the package is the build check's
one exempt scope (section 6).

### Signatures

```kotlin
// CatchingFailures.kt, annotated @file:MustUseReturnValues

/** (exists, unchanged) The failure policy for blocking code. */
fun <RESULT> catchingFailures(block: () -> RESULT): Result<RESULT>

/**
 * The failure policy for coroutines: runs [block] and returns what it returned, or the failure it threw.
 * When the caller is no longer active, whatever [block] threw is the caller's own cancellation showing through, so it rethrows the caller's cancellation instead of returning a failure.
 * While the caller is still active, a cancellation [block] throws is the block's own failure (a timeout expiring inside it, or a task it awaited being cancelled), returned like any other.
 * Like [catchingFailures], it rethrows the runtime's fatal failures, and returns an [InterruptedException] with the thread's interrupt flag set again.
 */
suspend fun <RESULT> suspendCatchingFailures(block: suspend () -> RESULT): Result<RESULT>

// CatchingEverything.kt

/**
 * The failure policy for the top of a long-running coroutine, where nothing above can handle a failure: runs [block] and hands [onFailure] whatever it throws, fatal failures included, so the owner can halt.
 * The caller's own cancellation is rethrown, not handed over.
 */
suspend fun suspendCatchingEverything(onFailure: (Throwable) -> Unit, block: suspend () -> Unit)

// SuppressedFailures.kt

/**
 * Runs [step] and adds whatever it throws, fatal failures included, to this failure's suppressed ones, so this failure stays the one its caller sees: closing after a failure uses it.
 * An interruption also sets the thread's interrupt flag again.
 */
fun Throwable.addSuppressedFailureOf(step: () -> Unit)

// FailureDescriptions.kt

/** What this failure says about itself: its message, or its class name when it has none. Reading a failure runs the code of whoever threw it, so it's read through the failure policy, falling back to the class name. */
fun Throwable.description(): String

/** This failure's stack trace as text, read the same way, falling back to its [description]. */
fun Throwable.stackTraceText(): String
```

The bodies are a few lines each:

```kotlin
suspend fun <RESULT> suspendCatchingFailures(block: suspend () -> RESULT): Result<RESULT> = try {
    Result.success(block())
} catch (thrown: Throwable) {
    val failure = thrown.passedOnIfUnrecoverable()   // the existing private helper: fatal rethrown, interrupt flag restored
    currentCoroutineContext().ensureActive()          // the caller's own cancellation goes on
    Result.failure(failure)
}
```

Choices, each with its reason:

1. **A distinct name, not an overload.** I checked with the Kotlin 2.5.0 compiler: `catchingFailures(() -> R)` beside
   `suspend catchingFailures(suspend () -> R)` is an overload ambiguity at every call with a lambda inside a coroutine,
   whether the lambda suspends or not.
   `suspend…` is Kotlin's prefix for a suspending variant (`suspendCoroutine`, `suspendCancellableCoroutine`).
2. **Non-inline, like `catchingFailures`.** A non-suspending lambda can't call suspending code, so the compiler stops
   the blocking form being used where the caller's cancellation could show through.
3. **When the caller is cancelled, the caller's cancellation wins, whatever the block threw.** The alternative,
   rethrowing only when the failure is itself a `CancellationException`, would return an `IOException` from a socket
   the cancellation closed as an ordinary failure, to be logged, recorded or retried by a caller that is already
   cancelled. The five hand-written sites today do what I propose (`ensureActive()` in the catch), so they keep their
   behaviour; `StandardLifecycleManager` uses the other form, but it runs under `NonCancellable`, where both agree.
4. **Fatal failures before cancellation.** An out-of-memory error thrown while the caller is being cancelled goes on
   as itself, never hidden behind a cancellation.
5. **`@file:MustUseReturnValues` on the policy file.** Checked with the 2.5.0 compiler in its default `check` mode:
   `catchingFailures { … }` as a bare statement warns (“unused return value”), while `.onFailure { … }`,
   `.getOrElse { … }` and the like don't. A dropped result is a silent catch-all, so section 6 makes it an error.
6. **The last-resort form exists for one user today,** the processor's loop. Without it that site would need an
   exemption mark; with it, the check has one exempt scope and no marks.
7. **No length cap in `description()`.** I looked for a real need and found none: the parsers we use bound what their
   messages quote (Jackson keeps excerpts short, org.json names positions), and request headers are bounded by Jetty.
   Escaping stays where it belongs, in each log format, because JSON and plain text escape differently.

### The cancellation semantics, as tiny models

Each case is a coroutine `caller` running code around the policy; “caller active” is `currentCoroutineContext().isActive`
at the moment of the catch.

| # | Case | Code | Caller active? | Outcome |
|---|---|---|---|---|
| 1 | Active, ordinary failure | `suspendCatchingFailures { client.send() }`, `send` throws `IOException` | yes | `Result.failure(IOException)` |
| 2 | Caller cancelled | `caller.cancel()` while the block is suspended in `delay` | no | the caller's `CancellationException` is rethrown; the line after the call never runs |
| 3 | Timeout inside the block | `suspendCatchingFailures { withTimeout(1.seconds) { delay(2.seconds) } }` | yes | `Result.failure(TimeoutCancellationException)`; the caller carries on |
| 4 | Timeout around the policy | `withTimeout(1.seconds) { suspendCatchingFailures { delay(2.seconds) } }` | no (the timeout cancels the caller) | rethrown, so `withTimeout` throws `TimeoutCancellationException` to its own caller, as it should |
| 5 | Awaiting a task cancelled elsewhere | `suspendCatchingFailures { deferredFromAnotherScope.await() }` | yes | `Result.failure(CancellationException)`: the awaited task's failure |
| 6 | Nested scope, a child fails | `suspendCatchingFailures { coroutineScope { launch { error("boom") } } }` | yes (only the inner scope is cancelled) | `Result.failure(IllegalStateException("boom"))` |
| 7 | Nested scope, the caller is cancelled | `caller.cancel()` while inside `coroutineScope { … }` in the block | no | rethrown |
| 8 | Another failure while the caller is cancelled | `try { awaitCancellation() } finally { throw IOException() }`, caller cancelled | no | rethrown (choice 3) |
| 9 | Fatal | the block throws `OutOfMemoryError` | either | the `OutOfMemoryError` is rethrown |
| 10 | Success while cancelled | the block returns without suspending after the caller was cancelled | no | `Result.success`; the caller stops at its next suspension point, as with any suspending call |

Two subtleties the models show:

1. **Case 6 rules out the plausible wrong implementation**, wrapping the block in its own `coroutineScope` to give it a
   scope receiver: a failing child cancels that scope, so `ensureActive()` inside it would rethrow instead of returning
   the child's failure. The policy reads the caller's context, never one it created.
2. **A race between a block's genuine failure and the caller's cancellation resolves towards cancellation.** That's
   always safe: a cancelled caller discards the outcome anyway.

`suspendCatchingEverything` follows rows 1 to 8 the same way, except that it hands the failure to `onFailure` instead
of returning it, and in row 9 it hands the fatal failure over too.

## 3. Every broad catch in main code, in one pass

Columns: the site; what it does today; what it becomes; **K** = kept exactly, **B** = strictly better (the reason is in
the last column). “Policy” is `catchingFailures` in blocking code and `suspendCatchingFailures` in a coroutine. Errors
other than fatal ones (`AssertionError`, `NotImplementedError`) are called “plain errors” below.

### Already right, or one-line typed catches (17)

| # | Site | Today | Becomes | | Why |
|---|---|---|---|---|---|
| 1 | swissknife kotlin/extensions `CatchingFailures.kt:14` | the policy | unchanged, exempt by scope | K | |
| 2 | swissknife core/domain `StandardLifecycleManager.kt:21` | catch `Throwable`, rethrow it with the steps' failures suppressed | same, written `shutdown.failures.forEach { failure.addSuppressed(it.cause) }` then `throw failure`, so the check sees a rethrow | K | always rethrows the same instance |
| 3 | swissknife security/scan `Retries.kt:44` | catch `Throwable`, release, rethrow | unchanged | K | rethrows |
| 4 | tools package-migrator `StaticPackageMigration.kt:63` | catch `Exception`, roll back, rethrow | unchanged | K | rethrows |
| 5–11 | swissknife json/utils `JsonExtensions.kt:13, 16, 19, 21, 23, 29, 35` | `runCatching { getX(field) }.getOrNull()` | `try { getX(field) } catch (_: JSONException) { null }` | B | org.json's getters throw only `JSONException`, so the null is unchanged; fatal failures no longer read as “absent” |
| 12 | swissknife json/utils `JsonExtensions.kt:31` (`getItem`) | `runCatching { get(index) as JSONObject }` | typed catch of `JSONException` and `ClassCastException` | B | the two ways it fails today |
| 13 | swissknife core/domain `SpecificCurrencyAmountTemplate.kt:48` | `runCatching { toBigIntegerExact() }.getOrElse { throw IAE(it) }` | `catch (failure: ArithmeticException) { throw IllegalArgumentException(failure) }` | B | same exception and cause; an out-of-memory error is no longer reported as a bad amount |
| 14 | swissknife core/domain `Version.kt:50` | catch `Exception`, fall back to `Simple` | typed catches of `IllegalArgumentException` and `IllegalStateException`, the two that `require` and `error` throw in `Semantic.parse` | K | the same inputs fall back |
| 15 | swissknife logger/core `LoggingNameResolver.kt:25` | catch `Exception` around `getDeclaredField` | `catch (_: NoSuchFieldException)` | K | the only exception it can throw since the security manager went |
| 16 | modulith payment-command-endpoint `ApplicationImplementation.kt:43` | catch `Exception`, return a result for one type, rethrow the rest | `catch (_: SendPaymentCommand.CannotTargetSourceAccountException) { return CannotTargetSourceAccount }` | K | others already propagated unchanged |
| 17 | swissknife security/scan `Retries.kt:56` (`releaseAfter`) | catch `Throwable`, suppress onto the first failure | `thrown.addSuppressedFailureOf(release)`, moved into the policy package | K | same behaviour, now the shared closing helper code-style rule 3 asks for |

### No exception needed (2)

| # | Site | Today | Becomes | | Why |
|---|---|---|---|---|---|
| 18 | swissknife avro/schema/repository/domain `LocalResourcesAvroSchemaRepository.kt:10` | reads the whole schema and catches any failure to answer “does it exist?” | `ResourceLoader.resolveOrNull(path)?.let { ResourceAvroSchemaLocator(path) }`; `resolveOrNull` is new in resource-utils, and `resolve` becomes `resolveOrNull(…) ?: notFound` | B | present and absent schemas answer as before; a present but unreadable one now fails with its own I/O error when read, instead of reading as “no such schema”, and the file is no longer read twice |
| 19 | lattice framework/core `Position.kt:34` | `runCatching { distanceTo(other) }.getOrNull()` | `if (isRelatableTo(other)) distanceTo(other) else null`, with `requireRelatable` using the same check | B | same answers for the default `distanceTo`; an implementation's own failure inside an overridden `distanceTo` now surfaces instead of reading as “unrelated” |

### Deleted with their API (5): section 4

| # | Site |
|---|---|
| 20, 21 | swissknife correlation/core/domain `Access.kt:54, 56` (`authenticatedOrFailure`, `unauthenticatedOrFailure`) |
| 22, 23 | swissknife correlation/core/domain `InvocationContext.kt:55, 62` (the same pair) |
| 24 | swissknife messaging/domain `Message.kt:54` (`keyOrFailure`) |

### Blocking code, onto `catchingFailures` (23)

| # | Site | Today | Becomes | | Why |
|---|---|---|---|---|---|
| 25 | swissknife correlation/core/domain `Toggle.kt:8` | `runCatching { … }.isSuccess` | `catchingFailures { … }.isSuccess` | B | fatal failures no longer read as “doesn't accept” |
| 26–28 | swissknife openapi/checking/checker `ExamplesSchemaComplianceRule.kt:96, 99, 102` | `runCatching { … }.getOrElse { violation }` | `catchingFailures { … }.getOrElse { violation }` | B | fatal failures pass on (see risk 4 on stack overflows) |
| 29 | swissknife openapi/provider `LocationBasedOpenApiProvider.kt:48` | catch `SSLHandshakeException`, then `Exception`, wrap in `ReadContentException` | `catchingFailures { read(location) }.getOrElse { failure -> throw failure.asReadContentException(location) }`, the SSL message chosen by type | B | same wrapping; an interruption now sets the flag again |
| 30 | swissknife pulsar/avro/serialization `PulsarSchemas.kt:70` | catch `Exception`, wrap in `SchemaSerializationException` unless it is one | `catchingFailures(step).getOrElse { throw it.asSerializationFailure() }`, where plain errors and `SchemaSerializationException` pass as they are | K | Errors passed through before and still do; this matters for change I, where an undecodable message is skipped and a mapping bug isn't |
| 31 | swissknife pulsar/json/serialization `PulsarSchemas.kt:18` | the same | the same | K | the same |
| 32 | swissknife pulsar/utils `PulsarAdminClientExtensions.kt:24` | `runCatching { update partitions }.onFailure { create }` | `catchingFailures { … }.onFailure { create }` | B | fatal failures no longer trigger a create |
| 33 | swissknife security/scan `DockerImageSecurityAssertions.kt:78` | `runCatching { File(path).readText() }.getOrNull()` | `catchingFailures { … }.getOrNull()` | B | as 32 |
| 34 | swissknife security/scan `TrivyImageScanner.kt:128` | catch `Exception` into `Attempt.Failed` | `catchingFailures { … }.getOrElse { failure -> failure.asFailedAttempt(output) }`, rethrowing anything that isn't an `Exception` | K | a plain error still propagates instead of being retried, as `Attempt.Failed` takes an `Exception` |
| 35–38 | swissknife security/scan `TrivyImageScanner.kt:167, 168, 173, 174` | `runCatching { read logs }.getOrDefault("")` | `catchingFailures { … }.getOrDefault("")` | B | as 32 |
| 39 | swissknife security/scan `TrivyImageScanner.kt:196` | catch `Exception` into `TrivyScanFailed` | `catchingFailures { … }.getOrElse { throw TrivyScanFailed(…, cause = it) }` | B | a plain error in report parsing now fails the scan with Trivy's output kept beside it |
| 40 | swissknife web/api/utils `CatchAndLogErrorsRequestFilter.kt:17` | catch `Throwable`, rethrow non-`Exception`s, log, answer 500 | `catchingFailures { next(request) }.getOrElse { log; 500 }` | B | a plain error from a handler now gets our logged 500 with its fixed body instead of Jetty's |
| 41 | pillar messaging/implementation `MessagingEventProcessor.kt:69` (`decoding`) | catch `Throwable` into `UndecodableMessageException` | `catchingFailures(action).getOrElse { throw UndecodableMessageException(…, cause = it) }` | B | a fatal failure now halts the processor as itself, not reported as an undecodable message |
| 42 | pillar web/api/gateway `GatewayInvocationContextFilter.kt:78` | `runCatching { context }.map { next(…) }.getOrElse { refusal }` | `catchingFailures { context }.map { next(…) }.getOrElse { refusal }` | B | fatal failures no longer answer 400 (see risk 4) |
| 43 | pillar web/api/utils `GatewayInfoContextParsingFilter.kt:27` | `runCatching`, then `isSuccess` / `exceptionOrNull()!!` | `catchingFailures { … }.fold(onSuccess = { … }, onFailure = { refusal(request, it) })` | B | as 42, and the `!!` goes |
| 44 | pillar web/api/utils `GatewayInfoContextParsingFilter.kt:49` | `runCatching { decode }.getOrElse { error("… ${cause.message}") }` | `catchingFailures { … }.getOrElse { cause -> error("… ${cause.description()}") }` | B | a failure without a message now names its class instead of printing “null” |
| 45 | tools license-audit `LicenseAudit.kt:462` | `runCatching { parse cache }` | `catchingFailures { … }` | B | as 32 |
| 46 | tools license-audit `LicenseAudit.kt:1033` | `runCatching { httpClient.send(…) }.getOrNull()` | `catchingFailures { … }.getOrNull()` | B | an interruption now sets the flag again, so the remaining repositories stop at once instead of being fetched regardless |
| 47 | swissknife avro/schema/catalogue/test/utils `SchemaContainerTestSpecification.kt:18` | `val result = runCatching { … }` (a specification's act) | `val result = catchingFailures { … }` | K | |

### Coroutines, onto `suspendCatchingFailures` (13) and `suspendCatchingEverything` (1)

| # | Site | Today | Becomes | | Why |
|---|---|---|---|---|---|
| 48 | swissknife core/domain `StandardLifecycleManager.kt:42` | catch `Exception`, rethrow if the caller is cancelled, else log and record | `suspendCatchingFailures { component.stop() }.onFailure { log; record }` | B | a plain error from one component's stop is recorded and the later steps still run, as `ShutdownScope.stopping` promises; cancellation is unchanged (it runs under `NonCancellable`) |
| 49 | swissknife core/domain `Stoppable.kt:32` (shutdown hook) | catch `Exception`, log | `suspendCatchingFailures { stop() }.onFailure { log }` | B | a plain error is logged as the KDoc promises, instead of escaping the hook thread |
| 50 | swissknife readiness/domain `ReadinessProbes.kt:115` | catch `Exception`, `ensureActive()`, log, `Failed` | `suspendCatchingFailures { coroutineScope { … } }.getOrElse { log; Failed(…) }` | B | a check throwing a plain error reports “failed”, still naming only the class; today it reaches every caller and `check()`'s `awaitAll` cancels the other components' answers. This changes a documented promise: the class KDoc's “An [Error] reaches every caller” becomes “a fatal failure reaches every caller”, and `lastThrown` widens to `Throwable` |
| 51 | swissknife pulsar/utils `PulsarReadinessCheck.kt:27` | catch `Exception`, `ensureActive()`, `Failed` | `suspendCatchingFailures { … }.getOrElse { Failed(…) }` | B | as 50 |
| 52 | swissknife sql/postgres/utils `PostgresReadinessCheck.kt:29` | the same | the same | B | as 50 |
| 53 | pillar messaging/implementation `MessagingEventProcessor.kt:79` (retry loop) | catch `Throwable`, `ensureActive()`, log, wait, retry | `suspendCatchingFailures { action() }` in the loop | B | a fatal failure now halts the process through the outer loop (row 54) instead of being retried for ever |
| 54 | pillar messaging/implementation `MessagingEventProcessor.kt:45` (outer loop) | catch `Throwable`, `ensureActive()`, log, `onFatalFailure` | `suspendCatchingEverything(onFailure = ::halt) { messages.collect { … } }` | K | identical semantics, named |
| 55–61 | element compliance-plan-outputs-manager repository test/specification `CompliancePlanOutputsRepositoryTestSpecification.kt:367, 383, 403, 604, 610, 617, 623` | `val attempt = runCatching { repository.… }` | `val attempt = suspendCatchingFailures { repository.… }` | K | a specification's act |

Sites the coming changes will rewrite anyway: 30, 31, 51 and 54 by F (Pulsar v5 and change I), 52 by M (JDBC). Section 8
orders the work so that they write against the policy rather than around it.

### Messages of caught failures read in log text (6 more lines, not catches)

`ReadinessProbes.kt:126`, `TrivyImageScanner.kt:209`, `MessagingEventProcessor.kt:47`,
`GatewayInfoContextParsingFilter.kt:42`, `GatewayInvocationContextFilter.kt:175`: `${error.message}` becomes
`${error.description()}` (**B**: no “null”, and a failure whose message can't be read no longer throws out of the catch
that is handling it). The two violation messages in `ExamplesSchemaComplianceRule.kt:210, 215` describe exceptions from
json-sKema about our own specification files; they stay as they are.

## 4. The sealed-result migration

**`…OrFailure` (five functions): deleted.**

| Function | Callers in the workspace | What a caller uses instead |
|---|---|---|
| `Access.authenticatedOrFailure()` | `AccessTestFactoryTests.kt:83` and `:166` (its own test) | `when (access) { is Access.Authenticated -> …; is Access.Unauthenticated -> … }`, or `authenticatedOrNull()` |
| `Access.unauthenticatedOrFailure()` | none | the same |
| `InvocationContext<Access>.authenticatedOrFailure()` | none | `authenticatedOrNull()` |
| `InvocationContext<Access>.unauthenticatedOrFailure()` | none | `unauthenticatedOrNull()` |
| `Message<*>.keyOrFailure()` | none | `keyOrNull` |

Why delete rather than give them a sealed result: each wraps `…OrNull() ?: error(…)` in `runCatching`, so it turns an
expected outcome into an `IllegalStateException` inside a `Result`, the opposite of rule 43. The sealed result callers
need already exists (`Access` itself) and so does the nullable form. The two tests named “fluent handling with result”
become tests of `authenticatedOrNull()`, which have no equivalent today. The functionality stays reachable; only a
redundant spelling goes (question 2).

**`…OrNull` built on catches (ten functions): stay nullable**, rows 5 to 12, 18 and 19. Two other places already show
the codebase's pattern for an outcome with more than one way to go wrong, which I'd follow wherever one comes up:
`JsonParsing<…>` from `JSONObject.attemptToParse` and `ReadinessCheckResult`.

**The return-value checker.** In its default `check` mode, Kotlin 2.5 reports unused results only for declarations
marked `@MustUseReturnValues`, which the standard library is. Marking the policy file brings the policy under it
(choice 5). The full mode, which would cover every function of ours, stays the trial the plan already has as
recommendation 7: how many warnings it raises is still unmeasured.

## 5. What the description helper adds beyond 1.0.103

swissknife 1.0.103 escapes control characters in the plain log format's *message* and indents its later lines. Reading
the code, three gaps remain, and the helper closes them:

1. **The failure itself isn't escaped.** `DefaultFormatToString` prints `entry.error?.stackTraceToString()` with only
   `prependIndent()`. A carriage return in an exception's message is indented away, but an `ESC[2J` or a U+2028 reaches
   the terminal raw. Exception messages are where request content most often ends up (a parser quoting what it
   refused). The plain format will escape the stack trace with the same character class it uses for the message.
2. **Reading a failure runs the thrower's code.** `message`, `toString()` and the stack trace call overridable methods
   of code we don't own: an event handler, a readiness check, a component's stop. If one throws, the logger throws from
   inside the catch that was handling the original failure, bypassing the policy. Both log formats (plain and JSON)
   read the failure through `stackTraceText()` and `description()`, so no logged failure can make logging throw.
3. **`${error.message}` prints “null”** for a failure without a message. `description()` names the class instead.

The JSON format's `message` field becomes `description()` as well (**B**: never blank). JSON quoting already escapes
control characters, so nothing else changes there.

## 6. The build check

**What it refuses**, in every Kotlin source set of every module that applies `sollecitom.kotlin-library-conventions`
(which every role plugin includes):

1. a `catch` clause whose type is `Throwable`, `Exception`, `RuntimeException` or `Error`, written plainly, fully
   qualified (`kotlin.…`, `java.lang.…`), through an import alias, or through a typealias declared in the same source
   set;
2. any use of `runCatching`, `mapCatching` or `recoverCatching`, called with or without a receiver or referenced;
3. Flow's `.catch { … }` operator, which also catches fatal failures (no site uses it today; it's the next plausible
   way in).

**How it reads code.** With the Kotlin lexer (`org.jetbrains.kotlin.lexer.KotlinLexer`), as build-and-checks rule 3
asks: never raw text. I ran it from kotlin-compiler-embeddable 2.5.0 on a sample: it tokenises our experimental syntax
(`context(…)`, `companion fun`) without trouble, keeps comments and string parts as their own tokens (so a catch inside
a comment or a string is never flagged), and tokenises `${…}` templates as code (so a `runCatching` inside one is). A
catch clause is the identifier `catch` after a closing brace and before an opening parenthesis; Flow's operator is
`catch` after a dot.

**Where it gets the lexer.** From the Kotlin plugin's own `kotlinCompilerClasspath` configuration, so it's the exact
version each module compiles with and no new dependency. It runs in a Gradle worker with class-loader isolation, as
build-and-checks rule 8 asks of code a task carries.

**Exemptions, by scope, never by mark:**

1. **The policy's package.** The module that implements the policy declares it once in its build script:
   `failurePolicy { implementedIn("sollecitom.libs.swissknife.kotlin.extensions.throwables") }`. No other module
   declares anything. The task fails if a declared package holds no file, so the declaration can't go stale after the
   policy moves.
2. **A catch that always rethrows what it caught:** its block's last statement is `throw <the catch parameter>`, and
   the block holds no `return`, `break` or `continue` token. That's certain from the tokens, and it covers rows 2, 3
   and 4. A catch that rethrows a *different* exception is not exempt, as it would turn an out-of-memory error into a
   translated one.

**What it says.** One line per finding, naming what to do:
`…/Toggle.kt:8: runCatching catches everything, including the caller's cancellation and fatal failures: use catchingFailures { … }, or suspendCatchingFailures { … } in a coroutine, or catch the exception type you expect`.

**Limits, named in its doc.** A typealias to a root type declared in another module isn't resolved (a lexer can't see
across modules; a contrived construction, so review covers it). A file that declares its own type called `Error` and
catches it is flagged, which is the safe direction: qualify it or rename it.

**Shape and wiring.** `verifyFailurePolicy`, one task per source set plus an aggregate, wired into `check`, beside the
existing `verifyArchitecture` and named like it. build-and-checks proposes a `checkStyle` command, which this workspace
doesn't have; I'd keep the shape that exists here (rule 10: same behaviour, same shape) and leave a rename to whenever
`checkStyle` arrives. Inputs are the source files and the declared package; the output is a report file, so it's up to
date while the sources are unchanged.

**Return values.** The same gradle-plugins release adds `-Xwarning-level=RETURN_VALUE_NOT_USED:error` to the Kotlin
convention. In `check` mode that refuses a dropped result of the standard library or of the policy, and nothing else.
Change A fixed the five warnings it reported in swissknife. How many the other repos hold is unknown, since their last
problem reports cover only what each recompiled, so J10 is where any show up (risk 5).

## 7. Tests that fail without each subtle part

Each test names the wrong implementation it rules out. Coroutine tests run in `runTest` and wait on conditions, never on
time.

**The coroutine policy** (`SuspendCatchingFailuresTests`, kotlin-extensions):

1. `a timeout expiring inside the block`: returns the `TimeoutCancellationException` and the caller carries on. Fails
   for a policy that rethrows every cancellation.
2. `the caller cancelled while the block runs`: the caller's line after the call never runs and its job ends
   cancelled. Fails for `runCatching`, which returns the cancellation.
3. `a timeout around the policy`: `withTimeout` throws to its caller. Fails for a policy that judges by the failure's
   type rather than the caller's state.
4. `awaiting a task cancelled elsewhere`: returns the `CancellationException`. Fails for a policy that rethrows on
   `is CancellationException` alone.
5. `a child failing inside a scope in the block`: returns the child's failure. Fails for a policy that reads a scope it
   created itself.
6. `another failure while the caller is being cancelled`: the caller ends cancelled. Fails for the rethrow-only-
   cancellations variant (choice 3).
7. `a block that runs out of memory`, `a block that fails to link a class`, `a block that is interrupted`: as the
   blocking policy's tests, which exist.

**The last-resort form** (`SuspendCatchingEverythingTests`): a fatal failure reaches `onFailure` (fails if implemented
on the policy, which rethrows it); the caller's cancellation is rethrown and `onFailure` never runs; a cancellation
thrown while the caller is active reaches `onFailure`.

**The closing helper** (`AddSuppressedFailureOfTests`, taking over from `AttemptReleasingTests`): a fatal failure in the
step is suppressed, not thrown; the same instance is never suppressed onto itself (`addSuppressed(this)` throws); an
interruption sets the flag again.

**The descriptions** (`FailureDescriptionsTests`): a failure whose `message` throws is described by its class name
(fails if the message is read outside the policy); no message gives the class name; a failure whose `toString` throws
still gives a stack trace text.

**The log formats** (`DefaultFormatToStringTests`, `DefaultFormatToJsonTests`): a failure whose message holds `ESC` and
U+2028 prints them escaped (fails on today's code); a failure whose `toString` throws is logged, naming its class (fails
on today's code, where the logger throws).

**The sites made strictly better**, each failing on today's code:

1. `ReadinessProbesTests`: a check throwing `NotImplementedError` reports failed, and the other checks in the group
   still report.
2. `StandardLifecycleManagerTests`: a stop step throwing `NotImplementedError` is recorded, and the steps after it run.
3. `HttpApiTests` (or the filter's own): a handler throwing `AssertionError` gets the 500 with the fixed body.
4. `MessagingEventProcessorTests`: a handler throwing `NoClassDefFoundError` halts the processor with that failure
   (today it's retried for ever, so the test's bounded wait fails); a fatal failure while decoding reaches
   `onFatalFailure` as itself, not as `UndecodableMessageException`.
5. `GatewayInfoContextParsingFilterTests`: an invocation-context header whose JSON is nested deeper than the JSON
   check allows answers 400, not a stack overflow (pins the bound risk 4 relies on).
6. `LocalResourcesAvroSchemaRepositoryTests`: an absent schema gives null and a present one a locator (kept); `ResourceLoaderTest`: `resolveOrNull` of an absent resource is null.
7. `InMemoryPositionTests`: the existing null-across-partitions test stays.

**The build check** (gradle-plugins): unit tests on literal token inputs for each refused form (plain, qualified,
import alias, typealias, `runCatching` with and without a receiver, `mapCatching`, Flow `.catch`), each exemption
(rethrow, policy package), each non-finding (a typed catch, `catch (e: CancellationException)`, a catch in a comment or
a string), and a rethrow with a `return` inside, which is flagged. **A canary**: a TestKit build applying the real
conventions, with one `runCatching` planted in its main source set, fails `check` naming the file and line; a second
with a declared policy package that holds nothing fails too; a third drops a standard-library result and fails to
compile.

## 8. Rollout

Small single-purpose changes, each ending green with its own build. Heavy jobs go through the shared slot, one at a time.

| Step | Change | Repo | Reviewers | Depends on |
|---|---|---|---|---|
| J1 | The policy family (section 2), its tests, `@file:MustUseReturnValues`, and its coroutine users in swissknife: rows 2, 17, 48 to 52 | swissknife | **two** (published API, concurrency) | nothing |
| J2 | Both log formats read failures through the helpers; the plain format escapes the stack trace; the `.message` log lines in swissknife (`ReadinessProbes.kt:126`, `TrivyImageScanner.kt:209`) | swissknife | one | J1 |
| J3 | The blocking sweep without API change: rows 5 to 15, 25 to 40, 47 | swissknife | one | J1 |
| J4 | Delete the five `…OrFailure` functions; add `ResourceLoader.resolveOrNull` and use it (row 18) | swissknife | **two** (published API) | J1 |
| — | Publish swissknife once, after J1 to J4 | | | |
| J5 | The processor: rows 41, 53, 54 and its `.message` line; CONTEXT.md stops calling the processor's retry-and-halt behaviour a “failure policy” (one word, one concept) | pillar | **two** (concurrency) | swissknife published; before F's change I step |
| J6 | The gateway filters: rows 42 to 44 and their log lines | pillar | one | swissknife published |
| — | Publish pillar | | | |
| J7 | One change per repo: lattice row 19; modulith row 16; element rows 55 to 61; tools rows 45 and 46 | four repos | one each | swissknife (and pillar) published |
| J8 | Only if the owner answers yes to question 1: the test sweep, one change per repo (swissknife 152, pillar 16, element 12, lattice 8, modulith 3, examples 1), mechanical, the compiler telling which sites need the coroutine form | six repos | one each | J1 published |
| J9 | `verifyFailurePolicy` and the return-value error level, with tests and canary; ARCHITECTURE.md's “What fails the build” | gradle-plugins | **two** (published convention API, and it decides every repo's build) | nothing: a repo meets the check only when it moves to the new version |
| J10 | Every repo that uses the conventions (the seven here and acme-schema-catalogue) moves to the new gradle-plugins version; kotlin-extensions declares its policy package | eight repos | one | J9 published; J1 to J8; F and M landed |

Notes:

1. **F and M.** Rows 30, 31, 51 and 54 sit in files F rewrites, and row 52 in one M rewrites. J1 and J5 still make
   them (a few lines each), so F and M rebase onto the policy shape rather than reinvent it; their briefs should carry
   the principle (“every broad catch goes through the failure policy; in a coroutine, `suspendCatchingFailures`”).
   J10 is the only step that waits for both.
2. **Docs follow behaviour.** J1 adds a short failure-policy section to swissknife's README; J9 updates gradle-plugins'
   ARCHITECTURE.md. Principle-doc edits (build-and-checks rule 3's list; test-style rule 9 if question 1 is yes) are the
   owner's to confirm.
3. **Weight.** logger-core and logger-json-formatter gain a dependency on kotlin-extensions, which adds
   kotlinx-coroutines-reactive and kotlinx-datetime where they weren't already. Every service has them through
   core-domain; tools' package-migrator, which uses only the logger, gains them.

## 9. Behaviour kept and changed

Everything not listed here is kept exactly. Each change is strictly better for the reason given.

1. **Fatal failures now pass on** wherever a `runCatching` or `catch (Throwable)` swallowed or translated them (rows 5
   to 13, 25 to 28, 32, 33, 35 to 38, 41 to 46, 53). Most visible: the processor halts on a fatal failure instead of
   retrying it for ever, and no longer reports one as an undecodable message.
2. **Plain errors are contained at the boundaries that promise containment** (rows 40, 48 to 52): HTTP answers our 500,
   a readiness check reports failed, one component's failed stop no longer stops the shutdown. At the translation sites
   (rows 30, 31, 34) they propagate as before. One documented promise changes with this: `ReadinessProbes`' KDoc says
   an `Error` reaches every caller; after J1, only a fatal failure does (row 50).
3. **Interruptions are kept** where they were swallowed (rows 29, 46).
4. **Failures read safely in logs**: escaped stack traces in the plain format, no logger failure from a failure's own
   code, a class name instead of “null” (sections 3 and 5).
5. **Two `…OrNull` answers** stop hiding a real failure (rows 18, 19).
6. **Five redundant functions go** (section 4).
7. **The build** refuses new broad catches and dropped policy results.

## 10. Risks and opportunities, ranked

1. **Overlap with F and M (high, schedule).** Three changes touching the same files invites merge churn and, worse, a
   rebase that quietly brings back a hand-written catch. Mitigation: J1 first and small; J10's check catches any
   regression mechanically.
2. **Change I's skip rule depends on what counts as “undecodable” (high, correctness).** If the Pulsar schemas wrapped
   plain errors into `SchemaSerializationException`, a serde's `TODO()` would become a skipped message. Rows 30 and 31
   keep today's pass-through deliberately, and J5's processor test pins that a fatal failure halts as itself.
3. **The test-source question (medium, scope).** Covering tests is five times the edits, all mechanical; not covering
   them leaves `runCatching` in tests able to swallow a cancellation or an out-of-memory error, and four bare
   `isFailure()` assertions (one inside a shared test-utils assertion) that would pass on one.
4. **Stack overflows are fatal under the policy (medium).** Rows 26 to 28 and 42 to 44 caught `StackOverflowError`
   before. The invocation-context header's JSON (rows 43, 44) goes through Jackson's nesting bound before org.json sees
   it (test 5 in section 7 pins that). The gateway (row 42) parses a bearer token with jose4j, whose JSON parser, as
   far as I can tell, keeps its own stack rather than recursing; a reviewer could confirm. The OpenAPI rule reads only
   our specification files. If a reviewer finds an unbounded recursion on untrusted input, the fix is the bound, not
   catching the overflow.
5. **The return-value error level could fail a repo's build that A didn't cover (low).** J10 finds it at once, and the
   fix is to handle the result.
6. **Opportunity: `Version.parse` has no caller** in the workspace, and `Toggle.accepts` uses exceptions for an expected
   outcome. Neither is J's to change; both are candidates for the next principle-7 pass.
7. **Opportunity: the check is the workspace's first source rule.** Shaped as a rule plus a task per source set, it's the
   place the other machine-checkable code-style rules (build-and-checks rule 3's list) would plug into later.

## 11. Questions for the owner

1. **Should the check cover test source sets?** I'd suggest yes, with test-style rule 9's act becoming
   `val attempt = catchingFailures { … }` (or `suspendCatchingFailures`): one idiom everywhere, and no test can pass
   by swallowing a cancellation or a fatal failure. The cost is about 190 mechanical edits in their own changes (J8).
   If no, the check skips test source sets and J8 drops out.
2. **May the five `…OrFailure` functions be deleted** rather than given a sealed result? I'd suggest yes: four have no
   caller, the fifth only its own test, and the sealed type (`Access`) and the nullable forms already give callers
   every outcome.

## Appendix A: broad catches in test source sets (192)

All but one are `runCatching` acts, as test-style rule 9 prescribes. The other is a catch of `Exception` in
element-service's `LocalExampleServiceStarter.kt:78` (a Pulsar readiness poll in a test starter). If question 1 is
yes, that one becomes `suspendCatchingFailures { … }.isSuccess`, and each `runCatching` becomes `catchingFailures`, or
`suspendCatchingFailures` where the compiler says the act suspends.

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
| swissknife/modules/kotlin/extensions/…/CatchingFailuresTests.kt | 2 | 56, 64 |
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
   `runCatching`, `mapCatching`, `recoverCatching`, Flow `.catch`, `CoroutineExceptionHandler` and typealias to a root
   type, in `.kt` and `.kts` files of the seven repos, outside `build/`. No Java sources exist in them. gradle-plugins
   and acme-schema-catalogue have none.
2. With the Kotlin 2.5.0 compiler from the Gradle cache, run directly on scratch files: the overload ambiguity (choice
   1), and that `@file:MustUseReturnValues` makes a dropped policy result warn in `check` mode while `.onFailure { }`
   doesn't (choice 5).
3. With kotlin-compiler-embeddable 2.5.0's `KotlinLexer` on a sample: experimental syntax, comments, strings,
   templates and import aliases tokenise as section 6 relies on.
4. Not run: any Gradle build or test. The design's claims about behaviour come from reading the code; each claim that
   matters has a test in section 7.
