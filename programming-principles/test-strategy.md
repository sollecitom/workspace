# Test strategy

> **Goals:** a green build means the change works and nothing else broke. A red build says what broke and gives a way
> to replay it. Either answer comes fast enough to ask for it on every change. So each behaviour is proven at its
> level, by a test that can't pass for the wrong reason, and a failure replays from its seed.

Each test trades granularity, effectiveness and speed. Spend each where it buys the most. What matters most, in order:
that a test states the intended behaviour (rule 1), that it is fast and deterministic, and that it reads as a sentence.
Tests matter as much as the code under any deadline; holding them to this needs no extra review, only these questions
asked of each new test. Overlap matters least: a few tests covering the same ground, especially at different levels,
cost less than hunting them down, so extend an existing test rather than copy it, and don't chase the rest. One test
may assert several claims about one act, one assertion per claim. How a single test reads (titles,
arrange-act-assert, factories, assertions) is in [test-style.md](test-style.md).

## What a test proves

1. **Start from the behaviour, never the code.** Ask how you'd know the black-box unit of behaviour works, write one
   concrete example of the scenario, and confirm the behaviour, watching the test fail first. No test asserts how the
   code works (internal calls, message sequences, data structures, which class did what). The litmus test: would it
   still pass after rewriting the implementation from scratch behind the same contract? If not, it tests the code, and
   it's rewritten, or retired once its behaviour is proven elsewhere. The intended behaviour is what the contract
   promises and a customer should get (for an adapter, what the product it stands in for does). Existing code, the
   code being replaced included, shows which behaviours exist but is never the oracle: where it differs from the
   intent, the test states the intent and the code is fixed.

2. **A test proves what the compiler can't.** It never asserts what a type already fixes: a final override's value, a
   constant, which sealed case a value is when its type says so, a property a constructor set and that's read straight
   back, a default its signature states. Such a test is deleted, or becomes a test of the behaviour it meant to check.

3. **A test proves logic,** never a getter, nor a `toString` that only writes its fields into a sentence. A `toString`
   that decides something is tested: one joining every start-up problem is an operator's only view of them.

4. **A test exercises production code.** A class written in a test only stands in for something the code under test
   takes from outside (an extension, a codec, a callback) and is handed to that code. It is never the thing asserted
   on: a test asserting what its own helper does only tests the test.

5. **Every promise has its scenario.** What a type's docs promise (an order, an expiry, thread safety, an answer arriving
   later) has a test. Every test kit tests its own promises.

6. **Pin only what's promised.** A message, a `toString` or a log line is checked for naming its facts, one `contains`
   per fact, never compared in full, so rewording it breaks nothing. What is promised is pinned exactly (wire names,
   published formats, stable identifiers), one case each, so a failure names the case. A test states a rule through the
   constant that expresses it (`"n".repeat(Name.MAX_LENGTH + 1)`), and pins the value itself only where that value is
   promised (a limit customers rely on, a stored or wire format).

7. **A test can't pass for the wrong reason.** A wait that times out fails; it never falls through. Every outcome is
   asserted, and no future or error is discarded. A stage starts only once it has observed the condition it depends
   on. Tests check identities and multiplicities, never aggregate counts. A claim about processes is tested with real
   processes. Watch every new test fail once, with its premise broken, before trusting it, and against the most
   plausible wrong implementation, not only a missing one: an immediate or made-up answer, a reordering, an empty
   trace, a stub. A test that only fails against `TODO()` proves the code exists, not that it behaves. A test arranges
   its state through the entry points the product uses: a helper that sets the outcome directly (an already-proven
   state, say) skips the very path where the bug lives.

8. **Trimming never leaves a test that can't fail.** A screen still shows what an action did; whatever a removed check
   covered is proven somewhere named. Nor is a bound or a gate loosened to let a change pass: a check that fails is
   fixed at its cause, or the failure is reported and pinned as a named, failing test of the defect it shows.

## Where a test lives

9. **Each thing tested where it lives; higher levels overlap on purpose, a little.** Each rule is proven
   exhaustively by the specification at its level. A few higher-level tests deliberately exercise representative
   paths through each module, because they catch wiring the module tests can't. Don't flag that overlap as
   duplication. A plain copy of a check at the same level is worth folding when you're in that code, not worth a
   hunt.

10. **A test lives where its rule is decided, and goes through that decider's own API.** If an extension enforces or
    provides a behaviour, the test lives with the extension. If the host requires extensions to behave a way and
    enforces it, the test lives with the host, through the host's API, not the extension's. A rule is never tested
    through a helper inside its module, or from a module that only uses it. Test code sits with its decider too: an
    assertion on the model's failure type belongs to the model's test kit.

11. **A test about one member of a family lives with that member;** the root's test class holds only what's true of
    every member, and isn't written if there's nothing. Each part's failures are tested in that part, in one class per
    part (`BillingFailuresTests`).

## Specifications

12. **Each behaviour lives in one specification.** A specification is an interface in a `test/specification` module's
    main sources. Its tests are default `@Test` methods; its abstract members are where an implementation plugs in. A
    runner binds one implementation (`class SocketTransportTests : TransportSpecification`). There's one runner per
    implementation, named `<Implementation>Tests`, never `…SpecificationTests`. A runner may add tests for what only its
    implementation promises (a file store reopened on its folder after a writer died part-way), but never overrides the
    specification's tests. Every implementation of a contract runs its contract's specification, checked by the build,
    even while the implementation is only a signature. A contract promises only what a test can hold an implementation
    or caller to; a clause no test can check is dropped, never kept by inventing a declaration for it. Each promise a
    contract states is tested through every entry point that can break it (a direct call, a dry run, a planned batch),
    not only the one that first came to mind. A use case's specification is named after it (`OrdersWriting`,
    `OrdersWritingSpecification`), so looking up the use case finds its contract, its proof and its callers.

13. **One specification per component.** Where a component's implementations do several use cases, or a contract
    extends others, one specification combines theirs, named for what it specifies
    (`OrdersUseCasesSpecification : OrdersWritingSpecification, OrdersReadingSpecification`), and runners implement that
    one alone. A new use case then reaches every implementation by one line in one place.

14. **A specification runs per member it's about, never on one example member.** A specification that checks what any
    endpoint, method or codec could break runs once for each of them, typically as one `@Nested` runner per member. Run
    on one example, it says nothing about the others.

## Doubles and test kits

15. **No mocks, no back doors.** Tests go through public contracts only. A test double is a small implementation of a
    narrow contract, injected; never a mock of a type. A module is tested without its dependencies by injecting their
    alternatives (an in-memory implementation, a test SDK, a stub of one narrow port), not by mocking.

16. **Stubs are shared lambdas.** A use case or port a test stubs is a single-method interface (`fun interface`), stubbed
    by a lambda made once in its owner's test utilities (`OrdersWriting.answering(outcome, received)`), never by a class
    each test writes again. The stub records what it received in a thread-safe recorder, because a served adapter calls
    it on its transport's threads. A stand-in for something customers write (an extension, a codec) stays a class in
    the test. The build refuses a test class implementing one of the system's own contracts.

17. **What only tests need comes from a test kit,** a contract extending the SDK's, implemented around the in-memory
    implementation: slow, failing or lost calls; faults at a named phase; a clock the test moves; a seed; what the app
    asked. The SDK's contract and its implementations know nothing of testing. The only stand-ins are for platform
    features a test environment lacks. Test kits for code customers write are in
    [api-and-sdk-design.md](api-and-sdk-design.md).

## Reproducible, fast, honest

18. **Reproducible by default.** A test class gets a test platform by delegation
    (`class OrdersTests : TestPlatform by TestPlatform.create()`) providing a clock, seeded randomness and ids, the
    threads work runs on, and the seed itself, each a capability of its own. A failure prints its seed, and an
    environment variable replays it. Distributed faults are injected at named phases through test kits
    (`faults.holdNext(CallPhase.BeforeAdmission)`, continuing once `hold.reached()`), never by sleeping. Tests wait on
    conditions, never on time (`awaitUntil`, `eventually`, bounded by `LONG_ENOUGH`). Nor do they depend on the machine
    they run on: no real name lookups (a refused name is one the parser rejects, or one a resolver the test controls
    refuses), and sockets bind loopback only, so a run never needs a network or raises a firewall prompt.

19. **Randomised inputs from our own generators.** Generators are endless lazy sequences, drawn afresh per test from the
    test's platform, never from the global `Random`. `X.random()` is one value, `X.randoms()` as many as a test takes,
    `X.cases()` the type's edge cases first (empty, one element, the longest, non-ASCII) then random values,
    `String.invalidCases()` texts that aren't valid Unicode. A value only compared by identity, whose text no outcome
    depends on (an idempotency key), comes from its type's own factory, as customers make it. A randomised test checks
    cases one by one (`orders.cases().take(100).forEachCase { order -> … }`), and a failure names the case's number,
    its input and the seed. A stateful mechanism with many interacting steps (a store's planner, a queue, a protocol)
    also gets a seeded sequence test against a plain reference model, comparing after every step, on a budget small
    enough for the normal suite. It runs over every implementation of the mechanism, not only the test double, and it
    checks the promises between stages at every step (what an early stage accepted, a later stage never refuses).
    It varies the timing of every recovery step too: a harness that always recovers at once (resyncs the moment a
    copy falls behind, retries the moment a call fails) hides every defect that lives in the window before recovery.
    Hand-picked sequences prove the cases someone thought of; the model finds the rest.
    It earns its place by failing, unprompted, on a defect review found. When review finds a second defect of one
    class by hand, that is the cue to build one, before fixing the instance.

20. **Tests come before the code, reporting “not implemented yet”.** From the start, a test says what the product
    promises, written as it will be once the code keeps the promise, and never bent to pass. Code not built yet is a
    signature that throws `TODO("not implemented yet")`, never an in-memory stand-in or logic written for the test. A
    test reaching such code is aborted, not failed, by an extension every test task runs, and the build prints these
    separately (“not implemented yet: N”). Red then means broken, never unbuilt, and a test is disabled only for another
    reason, which it states.

21. **Fast, granular tests inform the work; long runs only confirm.** Every fix and feature comes with the fastest test
    that proves it: a unit test, a randomised model check, deterministic fault staging (a message dropped at a named
    phase), a per-call budget rather than a wall-clock benchmark. Each class of data loss gets a fast deterministic
    regression test, not only a simulation seed. A case a seed happened to find is written out as an explicit sequence,
    never pinned as that seed: a change to the generators moves the seed off the case, and the test then passes
    while covering nothing. Random suites reach a class of cases through what their generators can build, never
    through a lucky seed. A fast correctness gate (seconds to a couple of minutes) runs on every
    change; hours-long fault runs and container suites confirm, they don't discover. Allocation and GC checks are their
    own isolated tests, never folded into behaviour tests.

22. **The everyday check stays fast and needs no containers.** It runs library, contract and customer specifications,
    and system tests in one process and on a simulated cluster. Each slower kind has a source set and a task of its own,
    which the everyday check compiles but never runs. The full gate before a push runs budgets and short simulations,
    because a promise that never gates rots. Benchmarks measure and never gate; fuzzing searches outside the gate, but
    every test run replays each fuzz target's saved inputs, so a fixed finding stays fixed. Test classes run in
    parallel, a class's tests one after another, each under a default timeout that dumps the threads when it expires.
    Commands are in [build-and-checks.md](build-and-checks.md).

## Levels and kinds

23. **Levels, each proving what it adds.**

    | Level | What it proves | Example |
    |---|---|---|
    | Library tests | Pure code, on literal values | `NameTests` |
    | Contract specifications | One component as a black box, run by every implementation: an in-memory one where cheap, and the real one | `TransportSpecification`, run by the in-memory and socket transports |
    | Customer specifications | What customers write, with test utilities to run it without the product; our own implementations pass the same ones | `KeyCodecSpecification`, run by our codecs and by an example's |
    | System tests | The product used as customers use it, through its public API; the only tests crossing components. One specification runs on each setup (embedded, remote, clustered) at each depth (in this process, as separate processes, on the built image) | `SystemSpecification`, with one runner per setup and depth |
    | Compatibility | An adapter behaves as the product it adapts: the same specifications run against both | `UnknownConfigurationSpecification`, one runner per product |
    | Smoke journeys | The whole product end to end, as people use it, a handful in all | signing up, using each main feature once, deleting the account |

24. **Distributed tests go after what trips distribution:** membership, partitions moving, members dying, messages lost,
    held or reordered, splits, rolling upgrades, agreement across members. They don't re-test single-node rules such
    as a refused setting value. Each such test records its history of operations and judges it with checks, one per
    promise the product makes (acknowledged writes survive, retries under one key apply once, a refused write applied
    nothing, every call is answered once faults end), and nothing more.

25. **A list of known failures is a ratchet.** When a foreign test suite runs against the product, each run is judged
    against a committed list of tests known to fail: a failing test the list doesn't name fails the run, and so does a
    listed test now passing, so the list always says what fails now. Where the product deliberately does better than
    the one it adapts, the scenario stays, listed as a known difference, and runs every time with its outcome flipped,
    so it fails once the other product stops failing it.

26. **A few smoke journeys on top.** Around five to ten at steady state, end to end and black box (browser-driven for a
    UI): each uses the whole product as people would, from signing up to deleting the account. Coarse and slow, but
    when one fails, something real is broken, and the finer tests say what. Only what people can really do: a feature
    not yet built is left out, never faked. They're separate from guided demos, which tell a story at a person's pace
    and do more than test.

27. **What's done, apart from how.** A test names the intent (move an item into a folder) and checks what follows. Each
    way a person does it (dragging, a button, the keyboard) maps to the SDK call it makes, and runs on the devices that
    have that way.

28. **An adapter is tested as deployed, from outside.** A driving adapter's test stubs the application it drives, starts
    the adapter as it runs in production, calls it as its callers do over its real transport, and checks the whole
    interaction: the answer, what the application received, a refusal, an answer arriving later, the application
    throwing, the logs and the metrics. The real transport shows on both sides: the production server started in the
    test, called by a plain client of that transport (a raw gRPC channel, an HTTP client), never a helper hiding either.
    A transport specification every endpoint runs covers malformed and failed calls: a request it can't read, a method
    it doesn't serve, a deadline, a cancelled call, many clients at once. A driven adapter runs its port's specification
    against the real infrastructure (a database, a file, a socket), and the same specification runs against the
    in-memory implementation.

    What's costly to start is started once: a server or cluster is started once per test class and shared by its
    tests, with stubs steered per test and each test reading only its own calls and logs. A specification every
    endpoint runs lives in the module that wires them all, against one server serving every endpoint, with a nested
    class per endpoint and per method; any one of them still runs alone from the IDE, so no disabled copies exist.

    **What can interact is tested together.** Working alone doesn't prove working together: parts that share a
    server, threads or state are also tested together where they're wired, with the scenarios where they meet (a call
    held on one endpoint while another answers, a call failing on one while another keeps answering).

29. **Every kind of test has its exemplar from the start,** so new work copies a good test instead of inventing a kind.
    A kind with no exemplar yet is marked planned, with the work that will bring it.

    | Kind | What its tests prove |
    |---|---|
    | A library | Its rules, on literal values |
    | Domain types | What the model refuses, and what applying a change to it produces |
    | A codec | The codec specification over its values: edge cases first, then random values, each value its own case |
    | A component's use cases | Its contract, as a black box, on every implementation |
    | A driven port | What the code using the port relies on, on every implementation, plus what only the real dependency shows, including the dependency failing |
    | The application's use cases | Each use case's promises: idempotency, ordering, and what a refusal changed |
    | A driving adapter | The adapter as deployed, from outside (28) |
    | An adapter's messages | Each message's codec against the message codec specification, bytes pinned case by case ([compatibility-and-wire-formats.md](compatibility-and-wire-formats.md)) |
    | A slice's module | Its wiring, serving a call through each driving adapter |
    | Packaging | A packaged product passing the gateway's specifications, including what it refuses to start on |
    | A client facade | The facade called as customers call it, on a stubbed gateway: each call reaches the gateway encoded, each answer decoded, a failure becomes the customer's exception, an answer arriving later, a cancelled call |
    | A client transport | Its specification against a stand-in server on loopback: answered, refused, an unknown reason, nothing reachable, a timeout, a dropped connection, an answer from a later version |
    | A test kit | Its own promises: faults at a phase, a movable clock, a stub answering as stubbed; kits in each customer language behave alike |
    | Settings | Declared by the component reading them, resolved with their sources |
    | System tests | The product as customers use it, on each setup, with distribution faults judged by guarantee checks |
    | End-to-end contract | The gateway's specifications against real deployments: remote, clustered, a process of its own |
    | Compatibility | An adapter against the product it adapts; the adapted product's own suite against a known-failures ratchet |
    | Image security | No known vulnerability in what ships |
    | Build logic | Each rule on literal inputs; each convention in a real build |
    | Structure and style checks | Each rule on literal inputs, and once in a real build |
    | Concurrency | A thread-safe type is linearisable: whatever threads call at once, each answer is one a sequential model would give. Quick in every run, deep in the full gate |
    | Micro-benchmarks | Time and bytes per operation on a hot path; measure, never gate ([performance.md](performance.md)) |
    | Budgets | Bytes a call allocates and an entry holds stay under a promised line; they gate |
    | Seeded simulations | Guarantees across seeded fault schedules, every thread on one driving thread in an order drawn from the seed, with a clock that moves only as work runs; each case one seed, named with how to replay it |
    | Fault injection across processes | Real crashes and cut links: a process killed, a relay in front of each member cut or held |
    | Fuzzing | Decoders, on inputs nobody thought of, never failing except by refusing; saved inputs replayed every run |
    | Macro benchmarks against a baseline | Speed relative to a baseline product or engine, per workload, as ratios |

30. **Performance tests live in a `performance` module beside what they measure,** so the implementation's build carries
    none of their tools (a benchmark harness, a memory-layout library, a slow test task). Benchmarks that measure and
    budgets that gate sit in the component's `test/performance` module, next to its specification and test kit, and
    reach the implementation only through its public factories, as the product does: `OrdersUseCases.create(…)`, never
    an internal class. Where a component has several implementations (storage engines), one performance module
    measures them all, side by side.

## Changing a behaviour

31. **A behaviour change starts at its specification and follows one name outward.** Each step is found from the use
    case's name, in this order:
    1. the use case's specification (`OrdersWritingSpecification`): say what changes, and watch it fail;
    2. the use case's contract (`OrdersWriting`), starting with its doc;
    3. its implementations, until the specification passes on every one;
    4. its driving adapters, only if what they hand the use case or what they answer changed (their tests stub the use
       case, serve the adapter as deployed and call it from outside), and the adapter's messages only if what clients
       send changed;
    5. the slice's module, only if what it wires changed.

    The build then says what else broke: it reruns every test depending on what changed, and the checks hold the
    boundaries.

## Moving to a new structure

32. **A migration rewrites the suite; it doesn't copy it.** The old tests stay, untouched and running, until the whole
    migration is complete: they are the safety net and the record of what the product does. Each new test states the
    intended behaviour (what the contract promises and a customer should get), never the existing code or its
    structure: the old code and the old tests that cover it are where behaviours are found, not the oracle, and where
    they differ from the intent the test states the intent and the code is fixed. Every behaviour an old test pins gets
    a new test, at the level where it belongs ([Levels and kinds](#levels-and-kinds)); some overlap across levels is
    fine, slow tests become fast ones, and code that resists a good test changes until it doesn't. A behaviour leaves
    the old suite only when a new test pins it, and the old suite is deleted only when nothing in it is left unpinned.
    Other work pauses during the migration, so the target doesn't move under it.
