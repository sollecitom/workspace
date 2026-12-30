# Architecture and modules

> **Goals:** developers find where a change belongs without knowing the codebase. Most changes stay inside one module,
> because each module holds what changes together. One part changes without anyone understanding or touching the
> rest. How something is done (a storage engine, a transport) is replaced without changing the code that uses it. A
> change rebuilds and retests only what it affects. Whatever uses the product from outside (an adapter, an extension,
> a client) can move into a project of its own as it is. Fine-grained modules cost nothing per operation.

The build enforces most of what follows ([build-and-checks.md](../code/build-and-checks.md)). Naming inside modules (files,
packages, types) is in [code-style.md](../code/code-style.md).

## Slices and use cases

1. **Vertical slices with ports and adapters.** A product splits into slices by what it does (`orders`, `payments`),
   never into horizontal tiers shared by every feature. Inside a slice: its domain; one use case per operation, each a
   small interface, with the application only combining them; driving adapters at the boundary, each depending on the
   one use case it calls; and driven adapters behind ports the slice's domain declares. Slices don't reach into each
   other; what's truly shared lives in a thin shared kernel. A change to one feature then stays in one slice, and a
   reader reads one slice and nothing else.

2. **Vertical, never by kind of thing.** There is no module for events, errors, logs, statistics or messages: each
   component owns its own. A wire protocol module only frames and versions messages; membership, replication and
   routing each define their own messages, each versioned on its own. Settings follow the same rule
   ([configuration.md](configuration.md), rule 5). A module for a kind of thing couples every feature to every other.
   Question any module named after a kind of thing, or after a vague area like “data” or “common”.

3. **One interface per use case.** A use case is one interface with one function and its nested `Arguments` and
   `Result` (`interface PlaceOrder { suspend fun placeOrder(arguments: Arguments): Result }`). The application is an
   interface combining them (`interface Application : PlaceOrder, CancelOrder`), with a private implementation built
   by a factory. The interfaces hide how domain types, factories and components combine to deliver each use case, so
   the driving adapters (an HTTP endpoint, a gRPC server, an SDK) don't change when those insides do. The same holds one
   level down: an engine component's contract is its use cases (`ClusterJoining`), and its domain stays internal. Where
   a use case belongs to a component, the slice's adapter serves it directly rather than wrapping it.

4. **Contracts state the what, never the technology.** A contract says what its user needs: a flow of commands, a place
   to load and save snapshots. It never assumes a file, a socket or a database, and never names one. Sub-flows that
   could have several implementations are injected behind such contracts. Each implementation is then proven against
   the contract, with its real infrastructure, by the contract's specification ([test-strategy.md](../testing/test-strategy.md)).

5. **Segregated interfaces.** Nothing depends on more than it needs: small role interfaces, each handed only to the
   code that uses it, never a wide context or facade passed everywhere. Ports split by role (`OrdersReader`,
   `OrdersWriter`, and `OrdersRepository : OrdersReader, OrdersWriter` for whoever needs both). A consumer's
   dependencies read as the list of things it actually does. Function parameters follow the same rule
   ([code-style.md](../code/code-style.md), “ask for the narrowest capability”).

## Modules

6. **Granular, by responsibility, in layers.** Each module does one thing and holds what changes together, so a change
   stays inside one module and rebuilds and retests only what depends on it. Node-to-node exchange, for example, is a
   transport contract, the wire protocol, a socket transport, an in-memory transport, and the specification both
   transports pass: five modules. Group modules in nested folders so the tree is navigable.

7. **Granularity is not the risk; wrong boundaries are.** Internals made public to cross a module, or one change
   touching many modules, mean the boundaries are wrong, not that there are too many modules. When people lose track
   of where code goes, the answer is an obvious, navigable tree, never fewer modules. Never argue for merging modules
   on their count alone.

8. **A contract only where a change would cascade.** For each module ask: if how this is provided changed, would the
   change reach across the codebase? If yes, it sits behind a contract, with a black-box specification every
   implementation runs. If no, as for most code (types, utility functions, data), it's a library: implementation plus
   tests, used directly. Not every module has the same shape; contracts everywhere are ceremony where nothing would
   cascade.

9. **Components are a contract, implementations, and a specification.** Each component that has a contract is a
   contract module, one or more implementation modules, a specification every implementation runs, and test utilities.
   Granular modules are welcome; a module holding only dependencies is fine, and gains code when it needs it. A
   contract that isn't customer-facing lives with the component it's the contract of, never in an outer “contracts”
   folder.

10. **The leaf folder says what a module is, and a folder is a module or a folder of modules, never both.** A component
    is a folder whose modules sit side by side, named by role:
    1. `api`: the component's contract.
    2. `implementation`, or the technology's name when there are several (`socket`, `in-memory`, `postgres`): beside
       the contract. An implementation of an inner port is named for what it is, in the area that provides it
       (`persistence/file-snapshot-store`).
    3. A plain name for a library (`model`, `planning`).
    4. `test/specification`: the contract's black-box tests.
    5. `test/utils`: a test kit, or a folder of them, one per language customers write.
    6. `test/performance`: the component's benchmarks and budgets ([test-strategy.md](../testing/test-strategy.md), rule 30).
    7. In a driving adapter, `messages` for what it defines for its clients, and `server` for what serves them.
    8. `module`: a slice, wired.

    A path then says what a module is and what it may depend on, without opening it.

11. **Names follow folders.** A module's build name and its package come from its path
    (`code/node/cluster/transport/socket` is `:node-cluster-transport-socket` and `….node.cluster.transport.socket`),
    so a name says where the code runs. Each module has a one-sentence description of what it is, in a file at its
    package root.

12. **Assemblies list their modules by hand,** in the order they start, with no classpath scanning and no reflection.
    Starting and stopping are then readable and debuggable: modules start in order and stop in reverse, each stopped
    independently so one failure doesn't stop the others.

## Dependencies

13. **Dependencies point inward: lower-level code depends on higher-level abstractions, never the reverse.** A higher
    level module never changes because a lower one does, and never has its types on its compile classpath, directly or
    transitively through another module's `api`. A port lives in a module of its own, at the level of abstraction of
    the code that uses it, imported by both that code and the port's implementation. It never lives with its
    implementation, and never in the consumer's own module either, or the implementation would compile against the
    consumer. Two examples:
    1. The orders application needs somewhere to keep orders. The orders domain declares `OrdersRepository` in its own
       module; the Postgres adapter implements it. The application never sees a type the database layer declares.
    2. Taking snapshots needs a place to keep them. The engine declares the snapshot-store port beside snapshot-taking,
       and persistence's file store implements it.

    Areas are rings, not a stack: the API innermost, then the domain with the ports it needs, then the use cases, then
    the adapters (persistence, networking, serving), then the wiring.

14. **Only assemblies construct and inject.** A slice's `module`, the service's starter or packaging, and test runners
    choose implementations and wire them together; nothing else constructs an implementation. Depend on contracts and
    libraries, never on implementations. A module depends on its own area and the rings inside it, never on an outer
    ring or on a sibling area in its own ring.

15. **A server defines its APIs, and its clients import them, never the reverse.** A client reaches a server only
    through what the server publishes for it: its model, the messages its driving adapters define, and messages it
    shares across endpoints (a failure table both sides read). The server never depends on client code, not even in
    its tests. What a customer gets is proven in examples and system tests that belong to neither side. Shared
    libraries depend only on other libraries.

16. **A core stays unaware of its adapters.** A product built to host others (a platform, an engine) never names what
    runs on it, in code or in docs. Comparisons, compatibility and specifics of a hosted product live in that adapter,
    which depends on the core and only on what the core publishes. A general library holds what could be open-sourced;
    anything naming a company or a hosted product lives in a layer of its own.

17. **Check what a dependency brings before adding it.** A module dependency is its whole transitive weight, not the one
    type wanted. Domain modules stay light: interfaces and values, no framework. Adapters carry the heavy libraries.
    Before adding a dependency, look at what it depends on; a configuration interface that drags in a web framework is
    a different decision from one that depends on nothing.

18. **No module depends on another module's tests.** Test code other modules use lives in the main sources of its own
    `test/specification` or `test/utils` module, never in a test jar, another module's test sources or the build tool's
    test fixtures. Another module's tests aren't a contract; depending on them couples to internals that move.

## Runtime shape

19. **Every side effect comes in through an interface.** Production code takes its clock, randomness, ids, threads and
    schedulers, I/O, network and every other side effect through interfaces passed in, never reached statically: no
    `Instant.now()`, `UUID.randomUUID()`, `Random()`, `Thread.sleep` or global singletons inside logic. Tests then inject
    deterministic real alternatives (a clock they move, a seeded random, an in-memory network) instead of mocking or
    waiting. Architecture checks ban the static calls outside the wiring. Dependency injection is also how a module is
    decomposed into smaller ones and how a sub-flow takes different implementations.

20. **No process-wide state.** What belongs to an instance is passed in, and ambient capabilities travel as context
    ([code-style.md](../code/code-style.md), rule 23). No component starts a thread of its own: it asks the platform for a
    named thread, so a test can run every thread deterministically from a seed. The build reads compiled classes and refuses a thread-local, a mutable static field, or
    a static holding an atomic, a concurrent collection or a mutable flow.

21. **Hot paths stay direct.** Between components on a hot path, calls are direct through their contracts; events and
    messages are for what's naturally asynchronous, never a layering device. Per-operation costs are in
    [performance.md](../code/performance.md).

22. **Identity is explicit and unique.** Every long-lived thing has a unique id (random, ULID or similar), apart from
    any role or position it holds, and the id shows in logs and diagnostics. A role changes hands; an id never does.

## Libraries

23. **Own small libraries for what no good library covers; use mature third-party libraries freely.** Don't write an
    in-house replacement for a mature library (a TOML parser, say). A known hard problem (resolving generic types,
    parsing, date and time arithmetic) goes to a proven library from the first fix; when review finds a second hole
    in hand-written code for one, switch to a library instead of patching again. Don't depend on a personal library
    either: copy what's useful from it into the project's own small modules. For code that embeds in customers'
    processes, weigh what a library adds to their classpath (few transitive dependencies, or shaded), and record the
    choice in a decision record. Code copied from outside the repository keeps a comment naming where it came from,
    and its licence notices verbatim in the file, as licences such as Apache 2.0 require; code moved within the
    repository needs neither, since version control already records its history.

24. **A library exists for a real use, and is then complete for its concept.** Whether a library (or any module,
    behaviour or contract member) exists at all follows a real need ([README.md](../README.md), “Behaviour follows a real
    need”). Once a small general-purpose library exists, its API covers its concept's natural operations, not only
    the one today's caller needs: a money type that adds also subtracts. Half a concept invites callers to work around
    the missing half in their own code, and adding it later, once workarounds exist, costs more than writing it now.
