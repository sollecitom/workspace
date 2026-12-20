# Build and checks

> **Goals:** developers know what a module may depend on from what it is, declared once, and learn of a wrong
> dependency or a broken rule from the build, never in review. Nobody has to remember a boundary. Asking for an answer
> is cheap: an unchanged tree rebuilds nothing, and each concern has one command.

## The compiler and the build forbid

1. **The compiler forbids what shouldn't happen.** Boundaries are made impossible to cross, not checked afterwards:
   module dependencies only on contracts; `api` against `implementation` scoping, so nothing leaks transitively;
   implementations `internal` or `private`, built through factories; explicit-API mode on contracts, so every public
   declaration is deliberate. Tests and checks enforce only what the compiler can't express (naming conventions,
   required specifications).

2. **Each module declares its role once,** by applying one role plugin, which decides what the module may depend on and
   how it's built:

   | Role | What the module is |
   |---|---|
   | `api` | A component's contract: what others compile against, in explicit-API mode |
   | `library` | Plain types and functions used directly |
   | `implementation` | Machinery only assemblies wire; everything internal except its public factories |
   | `specification` | A contract's black-box tests, written as interfaces each implementation's tests implement |
   | `testkit` | What only tests need, around a component's in-memory implementation |
   | a facade per language | The customer API in that language |
   | `assembly` | Chooses implementations and wires them |
   | `example` | Curated examples as executable tests |

   The role plugins also refuse a module whose folder fits another role or holds other modules.

3. **The build enforces how code reads, wherever a machine can check it.** Each rule of [code-style.md](code-style.md)
   and [test-style.md](test-style.md) that a machine can check is a case of one source-rule type, read once per source
   set, with its own tests on literal inputs. The checks we keep:
   1. a missing brace, a blank line missing after a signature or added after an init or scope block's opening line, a
      statement wrapped at a dot, an operator or an `=`, an annotation sharing its declaration's line;
   2. a type's equality split apart or written without its hash or display;
   3. a published constructor that can fail, a published data class, a published lookup by a typed key;
   4. a name joined by hand where a function nests it;
   5. a collection asserted equal to one built in place, an act inside its assertion, a sentence pinned in full;
   6. a roundabout spelling where a direct form says what's meant;
   7. a file named as a bucket, or for nothing it declares;
   8. a context parameter of a whole platform;
   9. a factory returning an anonymous object;
   10. a doc comment on a private declaration;
   11. another platform's older types where the language's own exist (Java's time types in Kotlin code), outside a
       short list of the places that call an API needing them, each listed with its reason.

   Structure checks hold the rest: module dependencies, packages under their module's prefix and under a size limit,
   file sizes, unique type names, every implementation running its contract's specification, runners' names, a test
   for every start-up refusal, no hand-written stubs of the system's contracts, test kits' own tests, no process-wide
   state in compiled classes, type parameters declared invariant where they could vary (read from the compiled classes'
   metadata, which holds each member's types as written), and calls only to the platform API of each module's minimum
   version. Everything else is left to review.

4. **The rules apply to the build's own code.** Build logic is code: it reads as code-style says, and the source rules
   run over its sources and file names too, so a rule added reaches the build itself.

5. **What no check can hold, the IDE settings hold.** A committed code style keeps the IDE's reformat in line with the
   rules, and a committed inspection profile warns about what the compiler doesn't (an unused receiver), and shows in
   the editor some of what the build checks (a type parameter that could vary).

6. **A check's failure says what to do next.** “Package `orders` holds 31 files; split it into its logical parts”, not
   “package too large”.

## Commands

7. **One command per concern, each from the root over every module, each up to date while what it reads is unchanged.**
   `build` compiles and tests and does nothing else: run it, or the module's `test`, while editing. At the end of a
   batch, run the full gate once; it's the gate before a push.

   | Command | What it checks |
   |---|---|
   | `build`, `check`, `test` | The code compiles and its tests pass |
   | `checkStyle` | How code reads: every source rule, one task per source set |
   | `checkStructure` | How modules fit together, as listed in 3 |
   | `checkSurfaces` | What customers see: API records, dependencies' licences |
   | `budgets` | Promised allocation and footprint lines, one class per process |
   | `simulations` | Guarantees across seeded fault schedules, fresh seeds each run, for a configurable simulated duration |
   | `linearisabilityChecks` | Concurrency checks at the deep depth |
   | `checkAll` | All of the above, plus build-logic tests that run real builds: the full gate |
   | `benchmarks`, `compareBenchmarks` | Measure and compare; never gate |
   | `fuzzing` | Searches for new failing inputs for a configurable duration; never gates |
   | `compatibility` | An adapter against the product it adapts |

   A command whose modules have nothing to run skips without starting a process.

8. **A change to the build's conventions reruns only what reads them,** never a compile or a test. Code that tasks carry
   from one build to the next is loaded from a classpath of its own, apart from the conventions. A choice the
   conventions make for a task is configuration (a property, a provider), never an action or argument provider written
   in the conventions or a build script; anything a task must carry is a class on that task classpath.

9. **What ships is audited.** Published modules' dependency licences are checked, and built images are scanned for known
   vulnerabilities, in their own test kind.
