# Performance

> **Goals:** the operations customers run most are as fast as they can be, on every machine size the product serves.
> Progress is decided on fast, honest comparisons run on every change that touches speed. Promised costs gate the build;
> measurements inform it.

## Priorities

1. **When optimisation forces a trade-off, favour the most frequent and important operations over rare ones,** only when
   the trade-off is real, never as an excuse, and write down the trade-off taken. Customers judge a product on the
   operations they run most (reads and writes before transactions), and a uniform gap everywhere is worse than a gap on
   rare paths.

2. **Rank resources by what decides whether a deployment fits, and record the ranking in the project.** When
   resources trade against each other (memory held, CPU at saturation, allocation rate, say), the one that decides
   whether a deployment fits at all comes first. The project's own principles say which order it chose for which
   machines, and why.

3. **Every internal value that sizes threads or memory derives from the machine,** through an injected view, so tests
   can vary it, never a fixed number, and a test shows a small and a large machine each getting a bounded value.

## The per-operation path

4. **Names and ids resolve to handles once, off the per-operation path.** A call made per operation carries handles,
   keys and values, never a name to look up: `tenant.map(name)` resolves the map once, then `get` and `set` take only
   keys and values.

5. **Fine-grained modules cost nothing per operation.** Module boundaries are compile-time structure; between components
   on the hot path, calls are direct through their contracts
   ([architecture-and-modules.md](../design/architecture-and-modules.md), “hot paths stay direct”).

6. **Asynchronous machinery only where code waits; plain calls on the per-operation path.** Code that waits (retries,
   remote calls, coordination) may suspend or run asynchronously; what runs per operation stays plain function calls.
   A benchmark confirms a pattern before it spreads. The Kotlin form, with coroutines, is in [kotlin.md](../languages/kotlin.md).

7. **Measure before copying an idiom into a hot loop.** Allocating freely (pairs, copies, `toList()`) is fine at the
   edges; on a hot path, measure it first.

## Measuring

8. **Two instruments: one for progress, one for headline numbers.** Progress, and “are we faster than the baseline?”,
   come from fast relative comparisons: both contenders run interleaved, under the same conditions on the same machine,
   reported as ratios, plus per-call budgets. Run them on every change that touches speed, and decide on them. Exact
   absolute numbers come from rare runs on a quiet machine with capped resources; never block a decision on those.

9. **Budgets gate.** What a call allocates and what an entry holds stay under a promised line, measured in a process of
   their own, one test class at a time, so no other test's allocation counts. The full gate runs them. Each line's
   comment says what the line is. Deterministic lines (bytes, entries, thread hand-offs) always gate. A time line gates
   only on a quiet machine: the full gate judges it only when the load per processor at the measurement's start is at
   or below a stated threshold, and otherwise reports it as not judged, with the load. A busy machine then never fails
   the gate or costs a rerun, and a gross slowdown is still caught on a quiet one. A line measures what is really
   there: rounding, averaging or repeated runs never hide a real cost, such as an allocation every few calls. The cost
   is removed, or the line rises to the true figure with a comment naming it. A byte or hand-off figure that moves with
   machine load is a defect in the measured path, not noise: make the path deterministic before trusting its line.
   Allocation is measured with the runtime's optimisations that remove allocations switched off (escape analysis on
   the JVM), since whether they fire depends on the compiler's state. The figures are upper bounds, not what
   production sees. Changing a measuring condition re-measures every line on the same unchanged code and lists old and
   new figures per line; that moves the yardstick, not the limit, so it is never a loosening. Both conditions run on
   the same fixtures and load controls, and each rebased line keeps at most its old absolute slack above the new
   figure, never a fresh percentage margin.

10. **Benchmarks measure; they never gate.** The build compiles them but doesn't run them. A module can name a baseline
    among a parameter's values, and each run then reports the others as ratios to it. Each run is kept with its
    settings, runtime and commit; a comparison with the previous run flags a benchmark noticeably slower whose confidence
    interval doesn't overlap, and only reports, because numbers on a shared machine move with its load. A benchmark
    reaching unbuilt code is reported as not implemented yet. Numbers worth keeping become dated measurements in the
    docs. Run settings come in two layers ([configuration.md](../design/configuration.md)).

How docs describe performance, in absolute terms, is in [writing-docs-and-proposals.md](../writing/writing-docs-and-proposals.md),
rule 11.
