# API and SDK design

> **Goals:** customers learn what a module offers and promises from its surface, without reading its insides, and call
> it without surprises: no exception from the insides, no null, no hidden global state. Code compiled against a
> published type keeps compiling as the type grows. Anyone who writes code for the product (an extension, a codec)
> finds out in their own build that it's wrong, not in production.

Configuration APIs are in [configuration.md](configuration.md); keeping published types compatible is in
[compatibility-and-wire-formats.md](compatibility-and-wire-formats.md).

## The surface

1. **A small, deliberate contract, apart from the implementations.** What customers and adapters compile against lives
   in contract modules of its own; everything else is internal. The contract is what you promise to keep, so keep it
   as small as the users' needs ([README.md](README.md), “behaviour follows a real need”).

2. **Browseable APIs.** Everything is reached from a type the IDE completes (`Service.`, a node, a tenant), with
   factories as extensions on companions. There are no magic top-level functions to know about.

3. **Design by reading: write the target call site first.** Before choosing mechanisms, write how the finished
   code should read at its main call sites, the whole class or flow if that is the unit. Then choose
   receivers, factories, context parameters and names to make that reading true. A design that cannot be
   read as intended is not finished, however sound its parts.

4. **A contract's docs state its guarantees:** threading, ordering, idempotency, and what happens on failure. Each such
   promise has its test ([test-strategy.md](test-strategy.md)).

5. **Domain-level construction over raw plumbing.** `Extension.jarFromSystemProperty("app.extension-jar")`, giving a
   `Set<Extension>`, not `Path.of(System.getProperty(…))` at every call site.

6. **Generic types for generic concepts.** If a thing is only a reference, a name or a unique id, use the generic type
   (`Id`, `Name`), not `TenantId` or `PluginId`, unless the business invariants differ.

7. **The entry point is an unstarted thing, then `start()`, used as a resource:**
   `Service.node().embedded(configuration).start().use { node -> … }`. A client connects to a remote node
   (`Client.connectTo(address)`) rather than being a “remote node”.

8. **Idiomatic in each language, written once.** Each language customers write gets its own facade: in Kotlin,
   suspending calls and flows (where their latency and allocation cost is small, benchmarked before the API is fixed);
   in Java, blocking calls plus asynchronous variants returning a future, never pinning a virtual thread. Each call is
   implemented once, on one completion type the core returns; each language's face is a thin view that decides
   nothing. Kotlin gets reified generics (`tenant.structure<Counter>("visits")`) beside the class-taking form, whose
   name comes first and class second (`tenant.structure("visits", Counter::class.java)`, most-changing first).

9. **Each language's API speaks that language's standard types,** converted once, inside the API, at that edge. What
   Kotlin callers see uses Kotlin's types (`kotlin.time.Instant`, `Duration`); what Java callers see uses Java's
   (`java.time`). Each caller then writes its own idiom and never converts at the call, and some types don't cross at
   all (Java code can't use Kotlin's inline `Duration`). Where both languages share an API, a member taking or giving
   such a value has both forms: Kotlin's under the plain name, hidden from Java; Java's under the plain name in Java
   wherever the platform allows (a renamed accessor, an overload taking Java's type). So `timeout.duration` is a
   Kotlin `Duration` in Kotlin, and `timeout.getDuration()` a `java.time.Duration` in Java. An overridable member's
   Kotlin form asks its Java form by default, so the host reaches whichever one an implementation overrides. Hold the
   value in the type whose range covers both, so neither language loses what it gave.

10. **No redundant overloads.** An overload that only fills a default parameter needs a reason. With a separate facade per
   language, Kotlin uses defaults and Java gets its own overloads.

11. **Typesafe builders over nested constructors** for anything declarative. In a declarative builder, entries that
    declare something read `withX` (`withTenant(shop)`, `withFunction(shout) { … }`), settings are assignments, and
    builders of runtime changes keep verbs (`addTenant`, `registerFunction`).

12. **Defaults favour the common case.** Where the common case is “everything on”, the default is on and configuration
    turns things off, never the reverse: every installed extension is enabled for every tenant unless configuration
    disables it.

## Errors

13. **Errors are sealed results inside; exceptions only at the customer's edge.** Inside, each component returns its own
    sealed results. At the edge, a failure surfaces as one exception type carrying a `Failure`, which callers read by
    type:
    1. its **code** says what to do (`Failure.Missing`, `Failure.Refused`): a set that grows only in a major version;
    2. its **reason** says why (`UnknownTenant`): a case of its code, defined in its own part, made from its code's
       companion with exactly its typed facts; reasons are added freely;
    3. its **effect** says whether anything changed (applied, not applied, may have applied); where the code already
       fixes the effect (a refusal applied nothing), the type fixes it too.

14. **Errors are codes with parameters, which clients put into words.** On the wire, a reason keeps a stable name
    (`app.unknown-tenant`) and fields named after its properties, so a client in any language can word it. A client
    reads a reason it doesn't know as its code's `Unrecognised` case, keeping the name and fields as text. Limits are
    exported constants, never numbers repeated in clients.

## Commands, queries and events

15. **Commands that create something take a client-chosen request id,** so a retry never does it twice. The id is a
    sealed case, defaulting to none: `idempotency: Idempotency = Idempotency.None`, a key passed directly as a case.

16. **Lists come a page at a time, by position rather than offset,** with filters in the query. Offsets skip or repeat
    items when the list changes between pages.

## CLIs

17. **A CLI serves people, pipes and programs.** A human view on a terminal, tab-separated output when piped, `--json`
    for programs. Errors say what to do next.

## Code customers write

18. **Every contract customers implement ships with a test specification and test utilities.** Whenever a contract asks
    customers to implement something (a codec, a function run inside the product, an extension, a storage engine), add
    beside it a `test/specification` (test interfaces the author implements, supplying the implementation and sample
    data; our own implementations run the same one) and `test/utils` (to run it without the product: in-memory stores,
    a test node with faults and a movable clock, a seed that replays a run). Show each in the examples. An expectation
    in a doc is discovered in production; a specification the author runs fails in their build. Test kits exist in each
    language customers write, and behave alike.

19. **Extensions beside the contract, never inside it.** Demo-only commands (moving the clock, signing in as anyone) live
    in a demo contract that extends the SDK's; test-only controls live in a test contract. The SDK knows neither.

20. **Curated examples, written as executable tests.** Examples (not demos) show the API and the test kits as a customer
    or an extension author would write them, run in every build, and are where a newcomer starts.

## Extensions

21. **The host refuses to start with an enabled extension it can't accept,** naming the extension and the offending
    declaration, beside every other start-up problem ([configuration.md](configuration.md)). Its test lives in the host,
    through the host's API.

22. **An extension names everything it declares in its own namespace:** its settings, failure reasons, types and
    engines, and anything it can declare in future, under its own name (`counter.ceiling`, `counter.ceiling-reached`),
    never under the host's namespace or another extension's. Only a namespace's owner declares anything inside it. An
    extension's own failures are cases of the host's codes (a ceiling reached is a `Failure.Refused`), declared by the
    extension, so customers catch them by type or as any failed call. A failure for a reason the extension didn't
    declare reaches customers as an undeclared-extension failure, with the original as its cause.

23. **A rule about an extension is checked on the extension itself,** never only through what it declares, or an
    extension declaring nothing slips through.

24. **An extension's author finds out in their own tests whatever the host would refuse.** Each such refusal is decided
    once, by a function in the SDK part that declares the thing; the host calls that function, and that part's
    specification runs it on the extension alone: the same check, never a copy. The specifications are required of every
    extension they apply to, and extend one another as the SDK's interfaces do, so an extension's tests implement the
    one specification for what it is. Only problems that take two extensions to happen are left to the host.

25. **An extension brings its own libraries without breaking anything.** It loads in a class loader of its own, which
    shares with the host, parent-first, only the SDK, what the SDK builds on, and the language runtime. The extension
    compiles against those as compile-only and bundles everything else, so it hands the host the host's own types
    without converting them and never clashes with another extension's libraries.
