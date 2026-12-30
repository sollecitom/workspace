# Reference projects

> **In short:** three of my own projects show the structure and style these principles grew from. Read them for the
> shape of slices, use cases, specifications and test kits. Where they differ from the principles, follow the
> principles: the projects are older, and inputs, not gospel. All are MIT-licensed and mine, so copying a utility is
> fine, with a comment naming where it came from.

| Project | What it shows best |
|---|---|
| `/Users/msollecito/coding/workspace/element-service-example` | The most complete slice layout: several slices, driven-port specifications run against Postgres, one service specification run in-process and against containers |
| `/Users/msollecito/coding/workspace/modulith-example` | The same template, sparser; the driving adapter contract test pattern over HTTP |
| `/Users/msollecito/coding/workspace/swissknife` | General-purpose libraries: core types, generators, test kits; `area/sub-area/role` module naming |

## What to copy

1. **Slice layout.** `modules/<slice>/{domain/model, domain/ports, application/model, adapters/driving/<tech>,
   adapters/driven/<tech>, module/implementation, module/test/specification}`, with `domain/test/utils` and
   `application/test/utils` as main source sets of their own modules. A shared kernel in `shared/`, the composition
   root in `service/starter`, service tests in `service/test/{specification, in-process, containerized}`. Copy the
   structure, naming folders as [architecture-and-modules.md](../design/architecture-and-modules.md) rule 10 does: a use case's
   contract is `api`, not `application/model`, and the wired slice is `module`, not `module/implementation`.

2. **Use cases.** One `fun interface` per use case with nested `Arguments` and `Result`
   (`modulith-example/content/modules/payment-command-endpoint/application/model/.../send_payment/SendPayment.kt`), an
   `Application` interface combining them, a `private class ApplicationImplementation`, and
   `fun Application.Companion.create(…)` factories taking capabilities as context parameters.

3. **Driving adapter contract tests.** `PaymentCommandEndpointHttpDrivingAdapterContractTests` holds one `@Nested`
   runner per endpoint, each implementing that endpoint's specification; the specification stubs the use case with a
   lambda, serves the real HTTP adapter on a random port, sends a request, and checks the response, its OpenAPI
   compliance, what the use case received, the captured logs and the latency metric
   (`modulith-example/content/modules/payment-command-endpoint/adapters/driving/http/contract/tests`).

4. **Specifications that compose.** `ServiceTestSpecification : …, ModulesTestSpecification`, and one repository
   specification run by the Postgres adapter, which adds only technology-specific tests (an id containing SQL)
   (`element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository`).

5. **Test factories on companions.** `fun Pagination.Arguments.Companion.create(limit: Int = random.nextInt(1..50), …)`
   in `swissknife/modules/pagination/test/utils/.../PaginationTestFactory.kt`: random, valid defaults, under context
   parameters for the randomness and ids.

6. **Nesting by part.** `swissknife/modules/pagination/domain/src/test/.../PaginationTests.kt` groups its tests in
   `@Nested inner class Arguments`, `Information`, `PageCreation`.

7. **General apart from specific.** swissknife holds what could be open-sourced; anything naming a company lives in a
   separate layer, the same rule as a core staying unaware of its adapters.

## Where they're weak: follow the principles instead

| Seen in the projects | Do instead |
|---|---|
| Nullable “none” (`sortOrder: SortOrder?`, `continuationToken: Name?`) | A sealed case (`Unsorted`, `LastPage`) ([code-style.md](../code/code-style.md)) |
| String switches choosing an implementation (`"postgres" -> …`) | A configuration case per implementation ([configuration.md](../design/configuration.md)) |
| Public adapter classes (`PostgresCompliancePlansRepository`) | `internal` classes behind factories on the contract's companion |
| No explicit-API mode | Explicit-API mode on contracts ([build-and-checks.md](../code/build-and-checks.md)) |
| Hand-rolled `Stubbed*` classes with `TODO` members; `var received…` captured in each test | Shared lambda stubs with thread-safe recorders, made once in test utilities ([test-strategy.md](../testing/test-strategy.md)) |
| Outcome titles (`total items count is stored correctly`, `… is rejected without returning other customers' plans`) | Scenario titles (`creating pagination information`, `attempting to read with a continuation token containing SQL`) ([test-style.md](../testing/test-style.md)) |
| Tests of getters and constructor read-backs (`PaginationTests`) | Tests of logic only |
| Each endpoint test rebuilding its meter registry, context and request in full | Factories and helpers, so the arrange shows only the scenario |
| Several facts per test, `isEqualTo(listOf(…))` on collections | One fact per assertion; `containsExactly` |
| Literal content as names (`Name("next-token")`) | Values named for their part, generated where any value works |
| Commented-out code and stray `TODO`s | Neither |
| Suspending everywhere, allocating freely | Fine at the edges; measure on hot paths ([performance.md](../code/performance.md)) |
