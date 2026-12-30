# Code style

> **Goals:** a newcomer understands any line, comment and call on first reading, because names, docs and calls use the
> domain's words and calls read as sentences. Every choice a helper makes shows in its signature. Each goal has one
> direct form, found from its type and written once, so changing how a value is made changes one place. Nobody meets
> an operation a value can't do, because completion offers only what the type can do. Any file reads in one go.

Code doesn't just need to work. It must be as readable and understandable as possible: it states the what (and the why
when useful) and keeps the how separate, so people can check how if they want but aren't forced to. This applies to all
code: production, tests, build logic, scripts. The build refuses what a machine can check
([build-and-checks.md](build-and-checks.md)); the rest is held in review. Test-specific style is in
[test-style.md](../testing/test-style.md).

## How code reads

1. **The what apart from the how.** A function's main line states the rule. The mechanics (throwing an exception in a
   framework's form, wording a message, property plumbing, walking files) go in named private helpers:
   `?: throw invalidValue(value)`, not three lines building the exception inline.

2. **Decompose, and each step only lowers the abstraction.** A long function becomes named steps, each one level more
   concrete than its caller, so the code reads top-down. Keep coupling and cyclomatic complexity low.

3. **Phases, in order.** A function reads as a sequence of phases, never interleaved, as arrange, act and assert do in a
   test. Each phase is a named function or a short block set apart by a blank line. An override or a callback delegates
   to a function that names what it does: `close()` calls `printTestCounts()`. What can fail comes first (rule 48).

4. **The subject leads, left to right.** What a function acts on is its receiver: `module.pomFile()`,
   `project.library(alias)`, `request.encode()`, `endpoint.start(log)`. Chains beat nesting, so a helper is never
   wrapped around its subject (`ServedEndpoint.start(endpoint)`, `mapGateway(node)`). A factory that makes a new thing
   from its inputs stays on its type's companion: `GrpcClient.connectedTo(address)`.

5. **One statement per line.** That includes an expression body, which starts on its signature's line
   (`fun total() = values.sum()`, or `= withTimeout(limit) {` with its block below). A long statement isn't wrapped at a
   dot, an operator or an `=`; it names its steps as functions, extension functions first:
   `val given = overrides.overriddenValues() + configuration.explicitValues()`. There's no line-length limit, but don't
   make it absurd: too long means extract a named function, never wrap. These aren't wrapped statements: a block's own
   lines, multi-line strings, comments, and declarations putting one item per line (a collection's entries, a
   builder's).

6. **Braces on every control-flow body,** one-liners included: `if (done) { return result }`. Only a one-line
   `if … else …` that gives a value goes without.

7. **A blank line after a signature, and none after a block that has no signature.** A declaration with a signature
   (class, interface, object, companion, enum, function, constructor, accessor, test) has a blank line after its
   opening line: a signature can run long (name, parameters, supertypes, return type), and the blank line separates it
   from the body at a glance. An init block and a scope block (`use { node ->`, `runBlocking {`, `with(x) {`,
   `withContext(…) {`, `coroutineScope {`, Java's `try (…) {`) have no signature to set apart, so their body starts on
   the next line, as a control-flow body, a lambda handed to a function (`forEach {`) or a builder block does. An
   expression body's branches (`= when (x) {`) and an empty body take none either.

   ```kotlin
   fun placeOrder(arguments: Arguments): Result {

       val order = arguments.toOrder()
       if (order.isEmpty()) { return Result.Refused.EmptyOrder }
       return repository.connect().use { orders ->
           orders.save(order)
       }
   }
   ```

   Consecutive one-line properties are a type's state and sit together as one group, with no blank line between them,
   even where a `//` comment explains one; a blank line sets the group apart from the functions and other members
   around it. A property with a doc comment stands apart, as its comment is for the people who use it, and so does one
   declared over several lines (a block, an object, accessors below it, annotations above it), as a function does.

   ```kotlin
   class Shop(private val clock: Clock) {

       private val orders = mutableListOf<Order>()
       // Counted so the shop can close when nobody has come in for a while.
       private var visits = 0

       /** How many people the shop lets in at once. */
       val capacity = 10

       fun open() {

           visits = 0
       }
   }
   ```

8. **Laid out as the IDE formats it.** A declaration's annotations go on lines of their own, above it (`@JvmField` above
   `val noCodec`, `@Test` above `fun`); annotations on a parameter or an expression stay inline. The committed IDE
   settings keep the IDE's reformat to the rules above: no margin to wrap at, the blank line after a signature kept,
   imports in order without wildcards ([build-and-checks.md](build-and-checks.md), rule 5).

9. **Calls read as sentences.** Named arguments where they help (`awaitUntil(within = 50.milliseconds)`), no type
   arguments the compiler can infer, and the most direct standard-library call (`minOfOrNull`, not a sort and a
   `firstOrNull`). A factory is named for what it returns and its argument for what it is, so the call reads as one
   phrase: `useCases(configuration = withTenants(shop))`, not `serving(servingTenants(shop))`.

10. **Same behaviour, same shape, where they sit side by side.** Consistency is not uniformity for its own sake. It is
    that reading is a signal: a different shape implies different behaviour, so two neighbouring things that act the
    same but read differently mislead. `OrdersHttpDrivingAdapter.create(…)` beside a directly constructed
    `PaymentsHttpDrivingAdapter(…)` suggests a difference that isn't there. Make the shape match the behaviour, or the
    behaviour match the shape.

11. **Template only what is truly identical; composition stays explicit.** A shared mechanism earns its place where the
    pattern repeats exactly: starting a set of modules, shutting one component down. The sequence that composes them
    stays written out in one place, readable top to bottom, not dissolved into getters a template calls.
    Over-templating hides the one place a reader goes to see what happens.

12. **Comments explain, in plain English.** A comment or doc comment says what something is and why, in whole sentences
    a colleague would say aloud and a newcomer understands on first reading: never clever, compressed or mannered
    phrasing a reader has to decode. “The orders use cases for a service started with this configuration, before
    anything is written”, not “The orders use cases of a service started with [configuration], holding no order”;
    “Stops [node] and starts it again”, not “[node] stopped and started again”. Doc links resolve.

13. **Be conservative with comments, and keep them high-level.** A comment says only what there is to know that the
    code doesn't show, if anything; most code needs none. It's about purpose and what something is for, never granular
    detail. The test of a good comment: it almost never has to change when the code is refactored or its behaviour
    changes. Parameters, steps, counts, today's members and the order of calls are in the code, exactly and always
    current; a comment that repeats them goes stale and then misleads. Where a reason isn't obvious, the comment gives
    it, briefly. A few short lines a reader takes in at a glance: “Endpoints that work alone can still fail together
    on one server”, then a short list of what's not obvious (one server per class, so tests run one at a time; a
    nested class per method; the last test catches a method with no class), not nine lines narrating each test. No
    machine can tell whether a comment is needed, so review holds this. History never goes in a comment: where code
    came from, who wrote it and what it replaced are in version control, and copyright is in the licence file. The
    one exception is code copied from outside the repository, which keeps its source and licence notices
    ([architecture-and-modules.md](../design/architecture-and-modules.md), rule 23).

14. **A doc comment is for the people who use a declaration.** A `/** … */` comment shows wherever the declaration is
    used, and in generated docs, so it says what callers need: what the declaration does, promises and refuses. A
    private declaration has no callers outside its file or class, so its comment is for whoever changes the code there:
    a plain comment, written only where the reason isn't obvious from the code, and deleted where it only repeats it.
    A line or two is a `//` comment; anything longer is a block comment (`/* … */`), which reads better and can be
    structured, with a list where it has parts. The build refuses a doc comment on a private declaration, and a run of
    more than two `//` lines.

15. **No magic strings.** An identifier is a named constant, with a comment saying what it is.

16. **Declarations shaped like what they declare.** Use typesafe builders whose layout mirrors the shape: one item per
    line, nesting shown by indentation (a module tree in the build settings, minimum versions grouped by library). Never
    `platform { api(); test { … } }` on one line.

## Names

17. **Names say what a thing is, in the domain's words, so they read without context.** A constant names its quantity
    (`MAX_LENGTH`, not `LONGEST`). A function says what it does (`awaitApplied`, not `applied`). A boolean reads as a
    question (`isClosed`). A type is named for what it represents, never for how it's built today. A name that needs its
    comment to be understood is renamed. A failure is named for what the code observed, never for an intent or a cause
    it can't know: `CustomerCodeThrew`, not `CustomerCodeFailed`, since the customer may have thrown on purpose.

18. **Names stand alone.** A type's or file's name says its subject and its role, so it reads without its package or
    folder, and a search result, an open tab or a stack trace says what it is: `OrdersWritingSpecification`, not
    `WritingSpecification`; `MembershipView`, not `View`; `OrderTestFactories`, not `Orders`. No two modules declare a
    type with the same simple name. A file of top-level functions is named for their subject plus a role word
    (`KeyTestFactories.kt`, `FailureAssertions.kt`, `OrdersPlacingStubs.kt`), never the subject alone (`Keys.kt`) or
    the role alone (`Assertions.kt`). A file holding one function may be named for it (`ForEachCase.kt`) or for what it
    makes (`SocketTransport.kt` for `Transport.socket`). Never a bucket named for how its contents are used or written:
    `Utils`, `Helpers`, `Common`, `Misc`, `Stories`, `Extensions`.

19. **One concept, one word, and one word, one concept.** The same thing has the same name in every module, package and
    doc. No two things have near-identical names (`plugin` against `plugins`), and no word means two things. A “port” is
    only ever a port in the ports-and-adapters sense, so what a client calls to reach a server is a gateway, not a port;
    “in-process” only ever means in this process. No two components share a folder name across areas, so a search for
    a name lands on one thing.

20. **Generic parameters are whole uppercase words:** `VALUE`, `RESULT`, `ELEMENT`, never `T` and `R`.

## Functions and parameters

21. **Parameters ordered from the most often changed to the least,** by educated guess, never measured:
    `fun enrolStudentIntoCourse(student: Student, course: Course)`. The trailing lambda goes last, and defaults on a
    factory run from the most to the least often changed (the generated id last).

22. **Ask for the narrowest capability.** A function, context parameter, receiver or constructor takes the smallest role
    it uses: randomness, not the whole test platform. Needing two, it asks for both (`context(clock: Clock, log: Log)`),
    never for a combined interface. Its name and docs show it's narrow, so a reader doesn't take it for the whole. Only
    an assembly, or a test's body, holds the whole platform, and it hands each capability on as itself, so the code
    receiving it never changes. Business data is the other way round: a decision takes all of it (the principle on
    future change in [README.md](../README.md)).

23. **Ambient capabilities travel implicitly, and only they do:** the clock, logging and metrics, the caller's identity,
    cancellation, the threads to run on, and randomness in tests (in Kotlin, context parameters; see
    [kotlin.md](../languages/kotlin.md)). Business data never travels that way; it is passed as arguments. Best is putting a
    capability in scope once, near the top of the call stack, and never referencing it again. One unit of work reads
    the clock once and passes that instant down, so every decision in it (expired or not, what to charge, what to undo)
    agrees on the time. The type holds that rule: only the unit's owner can reach the clock, and everything below it
    receives the instant, so a second reading can't be written. A bounded wait's own elapsed time is not a reading of
    that clock (rule 53).

24. **Utilities name the goal, and each common use has its direct form.** A call says what it wants, never how the value
    is produced; the how lives once, inside the utility. “A valid idempotency key, any one” is
    `IdempotencyKey.random()`, never `IdempotencyKey.of(newId().text)`. One random value is `Name.random()`, never
    `Name.randoms().first()`; many are `Name.randoms()`. A goal gets its utility the second time it's needed. The build
    refuses the roundabout spellings it knows.

25. **A helper never hides a choice.** Each choice a helper, a test kit or a specification makes (a range, a duration, a
    count, an expiry, a size, a seed) is a named parameter defaulting to the value chosen, so readers see it in the
    signature and callers change it without a new helper: `aKey(lengths: IntRange = 1..32)`,
    `write(…, expiry = Expiry.Never, within = LONG_ENOUGH)`.

26. **Defaults only where callers rarely mean another value,** above all in test utilities (`within = LONG_ENOUGH`).
    Defaults in a customer API are decided case by case. A default value is a sealed case, never `null`.

27. **Nothing declared goes unused:** no parameter, receiver, import or type the body doesn't use. A generator's
    `Random` receiver is what it draws from (`fun Random.nextRequest() = GetRequest(tenant = nextText(lengths), …)`);
    a generator never takes a receiver and draws from somewhere else. The compiler doesn't report an unused receiver,
    so the committed inspection profile does. Two declarations are in use through their job, and their KDoc says so:
    1. A receiver that restricts where an extension is available. Module factories extend `ModuleHost` so they are
       offered only where a service declares its modules, never as top-level functions everywhere.
    2. An input a public entry point takes because its role could use it, though today's implementation doesn't
       ([README.md](../README.md), the principle on future change).

28. **Visibility as narrow as the use,** member by member, whatever the container's visibility. The members of a private
    companion are private too.

## Types

29. **A type offers only what all its values can do; a role only some values play is its own type.** Every name is
    validated text, compared exactly. Only a name that holds other names can nest them, so nesting belongs to a
    `Namespace` type wrapping the name: `namespace.nested("ceiling")` gives a `Name`, and a `Name` has no `nested`. A
    boundary rule the compiler can hold lives in the types, not in a run-time check or a reviewer's eye: a distinct
    type is built where the outside value enters (customer code as a `CustomerCallback`, say), and the APIs that need
    the rule accept only that type. A type that holds such a value uses it only through its own methods and never hands
    it back: no member's signature names the held type in any position (the type itself, its class, an array, a generic
    argument or bound, a function type), and one check over a whole scope holds this, rather than a list of the escapes
    found so far.

30. **A type whose creation can fail is created through a factory** on its companion (`Name.of(text)`,
    `Timeout.of(30.seconds)`), with a private constructor. The call then reads as one that may refuse, and the
    factory's doc says what it refuses. The rule is about refusing arguments, so the type can never be built
    invalid. A constructor whose only failure is running the caller's own code, contained, is outside it. Values
    validate on creation; broken invariants throw (`require`), impossible states fail loudly (`error(…)`).

31. **Typed hierarchies with exact-argument factories, never keyed bags.** A value with cases is a typed hierarchy: each
    case is created with exactly the typed facts it needs, read by its properties, and told apart by its type. It is
    never a bag of values put in and read back by key (`failure[FailureParameter.tenant]`), which compiles whatever is
    missing, extra or of the wrong type.

32. **A type family is navigable from its root.** A closed set the code alone decides is sealed, with each case nested
    under what it's a case of, so completion finds it (`ConfigurationProblem.UnknownSetting`). A family that grows, and
    that extensions add to, is open at its groups. Each member is then a top-level class in its own part's package,
    never in a central file every member passes through, with a factory on its group's companion:
    `Failure.Missing.unknownTenant(tenant)` makes an `UnknownTenant`. The factory never returns an anonymous
    `object : …`, so callers can still catch the member by type and read its typed facts.

33. **A list where order means something, a set where it doesn't,** with the order's meaning stated in the doc: backups
    in the order they're promoted; a batch's changes, each applied to what the ones before left; configuration sources
    in order of precedence. A map keys things that are looked up, never a sequence.

34. **“None” is a sealed case, never a null:** `expiry: Expiry = Expiry.Never`, a selector's `All` case, a sort's
    `Unsorted` case. A null says nothing about why it's there.

35. **Types say how they vary,** in a language that declares variance on the type. A type parameter only produced is
    declared covariant (`Decoder<out MESSAGE>`), one only consumed contravariant (`Encoder<in MESSAGE>`), so the
    compiler accepts every safe use; one both produced and consumed stays invariant (`Codec<VALUE>`). The build reads
    the compiled classes and refuses a public or internal class's type parameter that could vary but is invariant; the
    inspection profile shows the same in the IDE.

36. **The language's standard types, and another platform's only at the edge of an API that needs them.** Code uses
    its language's standard types and never defines its own type for a concept the standard library has (a project's
    own clock interface beside the standard one). One concept then has one type, and a value never needs converting
    between two types for it. A language sharing a platform with another uses the other's types only where that
    language's callers see them or a library's call needs them, converted at that edge (Kotlin on the JVM is in
    [kotlin.md](../languages/kotlin.md)). What each language's callers see is in [api-and-sdk-design.md](../design/api-and-sdk-design.md),
    rule 9. The build refuses the other platform's types outside a short list of such edges, each with its reason.

37. **A type combining roles delegates to them:**
    `class OrdersUnderTest(writing: OrdersWriting, reading: OrdersReading) : OrdersWriting by writing, OrdersReading by reading`.
    Callers call it as what it is and never reach through a property (`orders.writing.write`). A type holding parts it
    isn't (a module's endpoints) keeps them as properties.

38. **A thing carries what it knows.** A codec knows the type it encodes, so registering it is `register(codec)`, not
    `register(Order::class, codec)`.

39. **Typing a public type's name offers its factories.** Factories, codecs and test factories are found from the type
    they make, so they show up as soon as a reader types its name (in Kotlin, on a companion object every public type
    has; see [kotlin.md](../languages/kotlin.md)). Implementations are private or internal behind factories found from their
    contract (`Transport.socket(…)`). Members hold a type's own behaviour; extensions hold factories, conversions and
    capability helpers.

40. **A type's hand-written equality is one block, and whole.** A type that writes `equals` also writes `hashCode` and
    `toString` beside it, all three over the same facts, its one-line overrides together with no blank line between
    them, so they read as one concern.

41. **What people read in failures and logs prints as what it says.** A failure, a start-up problem, a refusal or a
    report prints as a sentence naming its facts, lower-case with no full stop, so it reads well alone, in a list or in
    an exception's message (`no tenant shop`). Where a failed call's code doesn't already say what the call changed,
    the sentence says it (`…; it may have applied`). An id prints as its text; a value named in such a sentence prints
    as the phrase it reads as there (`from the environment variable APP_X`, `at most 1000`). Nothing prints as a class
    name and a hash, or as `Type(field=value)`. Showing a report to people as a feature (the effective configuration, a
    table of members) is a named function, `printRuntimeConfiguration(output = System.out)`, never `toString()`.

42. **One source for each fact.** A fact the code promises (a reserved name, a limit, a prefix, a separator) is declared
    once, in the lowest module all its users may depend on, and everything refers to it, including tests that state a
    rule. A nested name is made by its function (`namespace.nested("ceiling")`), never by joining a dot by hand. A copy
    stays only where no dependency can reach the declaration (build logic built before the code), and it names the
    original.

43. **Expected outcomes are sealed results; exceptions are for bugs.** Inside a system, an expected failure is a case of
    a sealed result, each component's own. At a boundary, one named failure policy catches: it passes the runtime's own
    fatal failures (running out of memory, say) and the caller's own cancellation on, and translates the rest. A
    cancellation that isn't the caller's own (a timeout, a cancelled task it awaited) is the step's own failure (how
    Kotlin's coroutines tell the two apart is in [kotlin.md](../languages/kotlin.md)). Every broad catch goes through it, and a
    build check refuses a bare catch of the root exception types anywhere else, because a hand-written catch-all is
    where fatal failures get swallowed. In a product that runs customer code in its process, anything customer code
    hands back runs customer code when touched (an exception's message, its text form, equality): describe or compare
    it only inside the same containment, through one shared helper with a safe fallback such as the class name. A
    value customer code returns is checked against what its type promises (not null, say) inside that containment,
    once, in the helper every call goes through, since the compiler can't vouch for code it didn't compile. What
    customers see is in [api-and-sdk-design.md](../design/api-and-sdk-design.md).

44. **Experimental and incubating language features may be used.** Their warnings are turned off once, centrally (in
    the build conventions and the inspection profile), never at a call site.

## Files and packages

45. **A module's public surface reads like a table of contents:** one top-level type per file, named after it, with its
    factories and extensions in the same file.

46. **Small files, split by concept.** The build refuses a main source file over the project's line limit (500 lines
    is a good default). A closed hierarchy whose cases nest stays in one file, because the language declares nested
    classes only in the outer body, so its cases take as few lines as the rules allow. An open family's members each
    take a file of their own, in their part. Test files split by concept too, one concept's behaviours per test class,
    though the build doesn't count their lines. A file reaching the limit is a signal to split it, never a reason to
    bend its tests or move code out piecemeal.

47. **Packages are parts, at every level, under a prefix each module owns.** A package groups what changes together, as
    a module does. The core of a module sits at its root package, each coarse logical part is a package under it, and a
    package that grows flat splits into its parts at any depth; the build refuses a package over the project's file
    limit (25 files is a good default) and says to split it. No package, and no prefix, belongs to two modules, so a
    package name says which module it comes from. What customers import is the exception: short prefixes that change
    only when the API changes, never when a folder moves.

## Failures and concurrency

48. **Everything that can fail comes before the first change others can see.** Validating, size arithmetic, allocating
    and copying come first. The new state is prepared to one side, then published in one step, so a refusal or an
    out-of-memory error leaves the old state whole and usable. A test injects the failure and then uses the object
    again. The publishing step itself cannot fail, and a step that must always complete, such as releasing what was
    taken or closing, completes in `finally`. Where a failure genuinely can't be rolled back (running out of memory for
    small bookkeeping, say), one process-wide policy handles it, never a special case per component.

49. **Arithmetic on sizes can't wrap, and a shared count changes by deltas.** Size and capacity arithmetic uses exact
    operations, or compares a request against what remains instead of summing. A shared count changes by applying
    one's own delta under its lock, never by writing a total computed earlier, which would lose a concurrent change.

50. **Closing several things attempts every close,** keeps the first failure and suppresses the later ones onto it,
    through one shared helper rather than a loop written at each site.

51. **What a unit of work registers takes effect only when the unit commits.** Listeners, subscriptions and handles are
    staged, so a unit that is undone is dropped without running anything, least of all customer code. A cleanup step
    that runs after a rollback is a mechanism to remove, not to guard.

52. **Notices to listeners go through one serial queue,** so a listener whose callback causes a change hears of it
    after it returns, never re-entered.

53. **A bounded wait ends on its own remaining bound,** counted from its own start, so it ends even when the clock it
    was given stands still; it never restarts the whole wait after a wake-up. Its elapsed time is measured on the
    runtime's monotonic clock, inside the one shared wait helper and nowhere else. Its last check, past the bound or
    after an interruption, reads the awaited state directly and never waits again, not even for zero time: a
    zero-time wait can report “not yet” for something that already happened.

54. **Interrupting a stop or a close never skips its bounded steps.** Where the runtime can interrupt a waiting thread,
    a stop finishes its bounded steps and keeps the interruption for its caller (on the JVM, by restoring the thread's
    interrupt flag when it returns). That holds only for stop steps, chosen by the caller through their own entry
    point: an interruption thrown by a step that publishes or applies something is still that step's failure, never
    read as success.

55. **A blocking call never returns a resource across a point where the caller can be cancelled.** It hands what it
    acquired (a connection, a statement, a cursor, a file) to an owner whose `finally` already covers it, through one
    atomic slot that both sides swap. Otherwise a caller cancelled while the call runs throws instead of receiving the
    result, and nothing ever releases what was acquired. Test a cancellation at each hand-over. The Kotlin form, with
    `withContext`, is in [kotlin.md](../languages/kotlin.md).
