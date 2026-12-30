# Test style

> **In short:** a test reads as a plain story. Its title names the scenario, never the outcome. Its arrange shows only
> what the scenario is about, its act is one call, and its assertions read as sentences, each checking one fact. Tests
> nest by the part they're about.

What to test and where is in [test-strategy.md](test-strategy.md). The code style rules
([code-style.md](../code/code-style.md)) apply to tests too.

## The shape of a test

1. **Arrange, act, assert, apart and in that order, with one act.** Three blocks separated by blank lines. The test
   class is named `<Subject>Tests`, and each test is named by a sentence (the Kotlin form is in
   [kotlin.md](../languages/kotlin.md)). One act per test keeps a failure pointing at one thing.

   ```kotlin
   @Test
   fun `attempting to place an order for an unknown customer`() {

       val customer = Customer.create()
       val order = Order.create(customer = customer)

       val attempt = runCatching { orders.place(order) }

       assertThat(attempt).failedWith<UnknownCustomer>().prop(UnknownCustomer::customer).isEqualTo(customer)
   }
   ```

2. **A title names the scenario it showcases, never its outcome.** The title is the action someone takes, in the gerund:
   `nesting namespaces`, `starting a service whose configuration has several problems`. An act that can be turned away
   is “attempting to …” in every test of it, accepted or refused, so the wording never hints at the outcome
   (`attempting to create a blank name`, `attempting to create a name of the maximum length`). A plain act reads plainly
   (`comparing two names written alike`). The title uses the API's own words, one word per concept (`nesting a name in a
   namespace`, as `nested` does), avoids chains of possessives, names only what the test handles, and names the thing
   itself, never how it's represented (a namespace, not the namespace's name). A parameterised test's cases each name
   their case. Since a title promises no outcome, it can't claim something nothing asserts; whatever a test arranges,
   it either asserts on or doesn't arrange.

   **Trade-off:** a failing report shows the scenario, not the rule broken, so every assertion must say what it
   expected when it fails.

3. **Tests nest by part.** A test class groups its tests in `@Nested` inner classes, one per part of the subject
   (`PaginationTests.Arguments`, `PaginationTests.Information`), whenever that namespaces them better than a flat list.
   A specification run per member nests one runner per member (one `@Nested` class per endpoint).

4. **Refer to seed data by its part in the story, never by its names.** A test reads as a story about roles (the
   customer, the order written, the order written alike), so it still reads true when the seed data changes.

## The arrange

**A test makes what doesn't change from test to test effortless, so it shows only what does.** Whatever every test
repeats without it meaning anything (opening and closing a client, wiring stubs, filling in valid data, naming a
type over and over) belongs in the test kit: factories with defaults, `withX { }` scope functions on their owner,
builders whose receiver names the choices (`steer { throwing(cause) }`). Then the reader sees, and the writer types,
only what makes this test different. The rules below are cases of it.

5. **The arrange shows only what the scenario is about.** Test data comes from factories on companions
   (`Order.create(…)`), random and valid by default, so a test sets only what its story needs:
   `EntryWrite.create(expiry = Expiry.After(1.minutes))` in a test about expiry, nothing else. Everything a test sets
   is then a fact the reader should notice. Factories take the narrow test capabilities they use from context (the
   test's data source, never the whole platform), so they're only in scope where a test platform is, and they live
   in test-utils modules, never in a test source set, so every test that needs them shares one.

6. **Values are named for their part in the test, in plain words,** never for their content: `val written = Name.of(text)`
   and `val writtenAlike = Name.of(text)`, then `assertThat(written).isEqualTo(writtenAlike)`, not
   `assertThat(shop).isEqualTo(Name.of("shop"))`. Pick the word a reader takes at face value: `write`, not `handedOn`,
   which reads as an acknowledgement. Where the rule holds for any value, the value is generated
   (`String.randoms(lengths = 1..Name.MAX_LENGTH)`). Two things stay literal: a constant declared once and named for
   its role (`SEED`), and an expected literal that's the point of the test (a wire byte, a promised name).

7. **No setup read a million times.** One example shows the full form of starting the product; the rest use test-kit
   helpers and factories (`withStartedService { … }`, a stubbed customer).

8. **Capabilities come in once, by delegation, and a test overrides one by naming it.** The class takes its platform by
   delegation (`class OrdersTests : TestPlatform by TestPlatform.create()`), where `create(…)` takes every capability as
   a parameter with a default, so a class customises by naming one (`TestPlatform.create(clock = fixed)`). Defaults are
   sealed cases, never nullable. A test needing a stateful capability of its own (a clock it steps) opens
   `withPlatform(clock = …) { … }`, which copies the class's platform with the named overrides. A test never changes
   process-wide configuration (the global logging function, system properties, the default locale or time zone), not
   even with a restore in `finally`: tests run in parallel, so a swap leaks into its neighbours and a restore can undo
   theirs. It observes through a fixture scoped to what it owns, as logs are captured by logger name with
   `withCapturedLogs { … }`.

## The act and the assertions

9. **A failure is captured, then asserted.** The act is `val attempt = runCatching { … }`, checked with a domain
   assertion: `assertThat(attempt).failedWith<UnknownTenant>()` returns the typed failure, so its facts read as
   `.prop(UnknownTenant::tenant).isEqualTo(tenant)`. `failedThrowing<IllegalArgumentException>()` checks for something
   that isn't the product's own failure, and `succeededWithResult(expected)` checks an answer.

10. **No act and no values built inside an assertion.** Whatever a test reads from the code under test is read first, into
    a value named for its part (`val standing = orders.read(id)`, then `assertThat(standing)`), never inside
    `assertThat(…)`, and that includes a read through an index (`prices[key]`). Only a standard projection of a named
    value (`map`, `single`) or a literal index (`lines[0]`) may stay inside.

11. **Assertions read as sentences.** A custom assertion is named so that `assertThat(x).` followed by its name reads as
    plain English: `assertThat(read).containsTheSameDataAs(message)`, `assertThat(attempt).refusedToStartFor(problem)`.
    Never a name only its author understands (`carriesWhat`).

12. **Assertions say what they mean.**
    1. A collection is asserted by its items: `containsExactly` where order is part of the claim,
       `containsExactlyInAnyOrder` where it isn't, never `isEqualTo(listOf(…))`.
    2. Two values are shown equal by asserting one against the other, never by comparing them into a boolean and
       asserting `isEqualTo(true)`.
    3. An expected throw is `failedThrowing<…>()` after a `runCatching` act; a success is `succeededWithResult(…)`.
    4. Each claim gets one assertion, never two facts packed into a pair or a list. When several claims read one value,
       assert through `val refusal = assertThat(…)`.
    5. Something without value equality (a byte array) is compared by a domain assertion.

13. **Domain assertions live beside the type they assert,** in its test kit, and each names the expected case or value
    beside what it got. An outcome's case and facts are checked by one (`assertThat(reused).refusedWith<KeyReused>()`),
    never by a chain of `isInstanceOf` and `prop`. One that reads a part of its subject names that part
    (`transform(name = "kinds of problem")`), so a failure report says what it was reading.

14. **A sentence is never written out in full in an assertion.** A promised sentence is a case from a parameter source, or
    is arranged before the assertion in a value named for what it is; anything else is checked for naming its facts
    ([test-strategy.md](test-strategy.md), “pin only what's promised”).

## Files

15. **Test helpers are named for subject and role:** `OrderTestFactories.kt`, `FailureAssertions.kt`,
    `OrdersWritingStubs.kt`, `TestDataGenerators.kt`. Shared ones live in `test/utils` modules, never copied into each
    test.
