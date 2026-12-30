# Kotlin

> **In short:** the rules that apply to Kotlin projects. Each is how a general rule is written in Kotlin, and links
> back to it; read it with that rule.

Rules about a Java surface over a Kotlin core belong to the project that has one, in its own principles.

## Code

1. **Ambient capabilities are context parameters** ([code-style.md](../code/code-style.md), rule 23):
   `context(clock: Clock, log: Log)`, put in scope once, near the top of the call stack. A build plugin's `apply` opens
   `with(project)` once around its `Project.` steps.

2. **Every public type has a companion object,** even an empty one ([code-style.md](../code/code-style.md), rule 39), so
   factories, codecs and test factories hang off it as extensions and show up when you type the type's name:
   `fun Transport.Companion.socket(…)`, called as `Transport.socket(…)`.

3. **Kotlin's standard types, Java's only at the edge** ([code-style.md](../code/code-style.md), rule 36). Kotlin code uses
   Kotlin's types (`kotlin.time`'s `Instant`, `Duration` and `Clock`) and never declares its own type beside one, such
   as a project's own `Clock` interface. Java's (`java.time`) appear only where Java callers see them or a Java
   library's call needs them, converted at that edge.

4. **Experimental APIs are opted into once, in the build** ([code-style.md](../code/code-style.md), rule 44): the compiler's
   opt-ins in the build conventions and the inspection profile, never at a call site.

5. **Explicit-API mode on contracts** ([build-and-checks.md](../code/build-and-checks.md), rule 1), so every public declaration
   is deliberate.

## Coroutines

6. **Suspend where code waits** ([performance.md](../code/performance.md), rule 6). Coroutines suit code that waits (retries,
   remote calls, coordination), confined to the product's own dispatchers; what runs per operation stays plain
   functions.

7. **A cancellation is the caller's only while the caller is no longer active** ([code-style.md](../code/code-style.md),
   rule 43). In coroutine code, a cancellation thrown while the caller is no longer active is the caller's own, and
   passes on; one thrown while it still is (a timeout, a cancelled task it awaited) is the step's own failure.
   Blocking code can't be cancelled that way, so there every cancellation is the awaited task's failure.

8. **A resource acquired inside `withContext` is handed to its owner inside it** ([code-style.md](../code/code-style.md),
   rule 55). `withContext` throws on cancellation even after its block has finished, so
   `val c = withContext(io) { pool.connection }; try { … } finally { c.close() }` leaks a connection whenever the
   cancellation lands during `pool.connection`. Write
   `val slot = AtomicReference<Connection?>(); try { withContext(io) { slot.set(pool.connection) }; … } finally { slot.getAndSet(null)?.close() }`
   instead.

## Tests

9. **A test class is `@TestInstance(PER_CLASS)`, and each test a backticked sentence** ([test-style.md](../testing/test-style.md),
   rule 1): ``fun `attempting to place an order for an unknown customer`()``.
