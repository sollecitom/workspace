# Build and checks

> **Goals:** developers know what a module may depend on from what it is, declared once, and learn of a wrong
> dependency or a broken rule from the build, never in review. Nobody has to remember a boundary. Asking for an answer
> is cheap: an unchanged tree rebuilds nothing, and each concern has one command.

## The compiler and the build forbid

1. **The compiler forbids what shouldn't happen.** Boundaries are made impossible to cross, not checked afterwards:
   module dependencies only on contracts; `api` against `implementation` scoping, so nothing leaks transitively;
   implementations `internal` or `private`, built through factories; every public declaration on a contract deliberate,
   where the compiler can insist on it (Kotlin's explicit-API mode, [kotlin.md](../languages/kotlin.md)). Tests and checks enforce
   only what the compiler can't express (naming conventions, required specifications).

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
   and [test-style.md](../testing/test-style.md) that a machine can check is a case of one source-rule type, read once per source
   set, with its own tests on literal inputs. Structure checks hold how modules fit together, the rules of
   [architecture-and-modules.md](../design/architecture-and-modules.md) a machine can check. The project's own principles list
   the checks it keeps. Everything else is left to review.

   A check reads what it judges in the form the tools themselves use: code through the language's syntax tree or
   lexer, never raw text, which formatting, aliases and literals fool; build facts (output folders, source sets)
   from the build's own model, read when the check runs. A text heuristic standing in for the real structure costs
   a review round for every form it misses. Where the real structure is out of reach, narrow the check to what it
   can judge with certainty, and leave the rest to review.

   Every check has a canary: a build test that plants one violation in the real build's layout and configuration
   (paths and source sets taken from the build's model, never a fixture's copy of them) and expects the refusal. Unit
   tests on literal inputs prove the rule; only the canary proves the check still looks where the code is. A check
   whose canary passes silently checks nothing. A check that selects what it inspects by name, prefix or type fails
   when it recognises nothing, so a rename can't turn it into a pass. Likewise it flags what it can't fully read (a
   type it can't resolve, a class it can't load) rather than skipping it, and its doc promises only what it reads, so
   a gap shows up as a flag in the build, not as a review finding. A check is retired only after its replacement is
   shown failing on every escape the old one caught: replace first, then remove. A check guards against honest
   mistakes in the team's own code, not deliberate evasion, which review covers: an escape a plausible mistake could
   produce is a defect, while a contrived construction is a limit its doc names, failing closed where that is cheap.
   Prefer a scope (a module, a package) to a list of named members: new code inside the scope is covered with no
   edit, and a check never names code that doesn't exist yet.

4. **The rules apply to the build's own code.** Build logic is code: it reads as code-style says, and the source rules
   run over its sources and file names too, so a rule added reaches the build itself.

5. **What no check can hold, the IDE settings hold.** A committed code style keeps the IDE's reformat in line with the
   rules ([code-style.md](code-style.md), rule 8), and a committed inspection profile warns about what the compiler
   doesn't (an unused receiver), and shows in the editor some of what the build checks (a type parameter that could
   vary).

6. **A check's failure says what to do next.** “Package `orders` holds 31 files; split it into its logical parts”, not
   “package too large”.

## Commands

7. **One command per concern, each from the root over every module, each up to date while what it reads is unchanged.**
   `build` compiles and tests and does nothing else: run it, or the module's `test`, while editing. Each other concern
   (how code reads, how modules fit together, each slower kind of test, say) has a command of its own, and one command,
   the full gate, runs every one that gates; benchmarks and fuzzing have commands too, and never gate. What a change
   runs before it's shared follows its risk, and the full gate runs every now and then, more often as fixing what it
   finds starts taking long ([working-together.md](../working-together.md), rule 10). The project's own principles list its
   commands.

   A command whose modules have nothing to run skips without starting a process. The full gate runs to the end even
   after a failure (Gradle's `--continue`), so one failure never hides the tasks after it, and a result's counts
   always cover every module. A gate run, and every build a test starts, reads its inputs fresh, never through
   file-system watching (Gradle's `--no-watch-fs`): watching is a speed aid for interactive builds, and a missed edit
   turns into a green result on stale classes. A change that adds a dependency first builds the one module that uses
   it, in the same environment the gate runs in (offline, if the gate is), so a dependency that won't resolve costs
   one module's build, not a full gate.

8. **A change to the build's conventions reruns only what reads them,** never a compile or a test. In Gradle, for
   example, which reruns a task whose implementation comes from changed classes, code that tasks carry from one build
   to the next is loaded from a classpath of its own, apart from the conventions. A choice the conventions make for a
   task is configuration (a property, a provider), never an action or argument provider written in the conventions or
   a build script; anything a task must carry is a class on that task classpath.

9. **What ships is audited.** Published modules' dependency licences are checked, and built images are scanned for known
   vulnerabilities, in their own test kind.
