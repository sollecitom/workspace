# Programming principles

> **Read this page fully, then read every document your task touches before you start.** This tree is how I build
> software and how I work with others, people or AI, distilled from building a large system together. Anyone pointed
> here should work the way we work now: same process, same structure, same code and tests, without my repeating any of
> it.

## Which document to read

| When the task involves | Read |
|---|---|
| Anything at all (how we talk, decide, batch, push and delegate) | [working-together.md](working-together.md) |
| Where code goes: modules, slices, ports, dependencies, libraries | [architecture-and-modules.md](design/architecture-and-modules.md) |
| Writing or reviewing code of any kind, build scripts included | [code-style.md](code/code-style.md) |
| Deciding what to test, at which level, with which kind of test | [test-strategy.md](testing/test-strategy.md) |
| Writing or reviewing a test | [test-style.md](testing/test-style.md) |
| A public API, an SDK, extension points, CLIs, test kits for customers | [api-and-sdk-design.md](design/api-and-sdk-design.md) |
| Settings, configuration files, start-up validation | [configuration.md](design/configuration.md) |
| Wire messages, stored formats, published types, versions | [compatibility-and-wire-formats.md](design/compatibility-and-wire-formats.md) |
| Speed, memory, benchmarks, budgets | [performance.md](code/performance.md) |
| Build logic, structure and style checks, which command to run | [build-and-checks.md](code/build-and-checks.md) |
| READMEs, proposals, status reports, docs for peers | [writing-docs-and-proposals.md](writing/writing-docs-and-proposals.md) |
| A user interface | [uis-over-an-sdk.md](design/uis-over-an-sdk.md) |
| Copying style from my own projects | [reference-projects.md](references/reference-projects.md) |
| A project in Kotlin | [kotlin.md](languages/kotlin.md) |
| Working as an AI agent: chat, shell commands, briefs, running agents | [llm-programming-principles.md](agents/llm-programming-principles.md) |

Every principle lives in exactly one document; the others link to it. Code and doc examples are in Kotlin, the
language I use most, but each rule is stated for what it means in any language; how a rule is written in Kotlin, where
that takes Kotlin's own mechanics, is in [kotlin.md](languages/kotlin.md).

## Installing these principles for an AI agent

An agent loads three documents at start-up, from its own bootstrap file (for Claude Code, `~/.claude/CLAUDE.md`):

```
@~/coding/workspace/programming-principles/README.md
@~/coding/workspace/programming-principles/working-together.md
@~/coding/workspace/programming-principles/agents/llm-programming-principles.md
```

It reads every other document when its task touches it, as the table above says. A project's own principles live in
that project and load only as its own context, from the project's bootstrap file (its `CLAUDE.md`), never from the
general one.

## Always, whatever the task

These come up in every piece of work. The first three live in [working-together.md](working-together.md):

1. **Every correction is a principle:** generalise it, write it where it governs, and sweep every other instance now.
2. **Requests word for word:** before calling anything done, re-read what I asked, exactly as written.
3. **Verify once, at the end** of a batch of low-risk changes; how much to check before sharing follows what mistakes
   cost.

An AI agent also keeps these, from [llm-programming-principles.md](agents/llm-programming-principles.md):

4. **A principle reaches everything:** propose it to me before writing it, put it in every brief, and apply it to all
   new work.
5. **Reply first, then work;** long work runs in background agents, so my questions never pause it.
6. **Literal shell commands:** no `$(…)`, `${…}`, loops or assignments.
7. **Chat format:** numbered lists restarting at 1 each reply, an asterisk on each number that needs my answer, full
   absolute paths, curly quotes in prose.

## The principles behind all the others

These apply to everything: code, configuration, CLI output, help, docs and comments.

1. **Changing software is the job: finding where to change, knowing the change works, knowing nothing else broke.**
   The work is never finished, so every structure, name, test and doc is judged by how much it lowers the cost of the
   next change. Readability, modularity and the quality of the tests matter most, because they serve all three.

2. **Name things for what they represent, not their current value or value set.** Names outlive values. Say “the
   payment provider”, not a vendor; “the retry interval”, not its default; never enumerate today's members of a set
   or hard-code a count of things that grow. Exempt: identifiers, text about one specific tool's behaviour, and dated
   measurements, which record what was true then.

3. **Sets, not singletons.** Unless the domain makes something one forever (a default), model it as a set of one
   today and many tomorrow: lists in configuration, plural names, code that iterates. Turning one into many later
   touches every caller; starting with a set touches none.

4. **Build for the user's job, not the data.** Start from the job users hire the product for and their circumstances,
   and shape UIs, workflows, CLIs, configuration and processes around it, instead of exposing the underlying data or
   knobs to manipulate. It takes more effort and makes far more effective products. A “deploy” command that does the
   steps beats five commands mirroring five tables.

5. **Design to minimise the cost of future change.** Pass a decision everything it could use in principle, typically
   all the business information at hand, even when today's logic reads a fraction of it, so changing the logic changes
   one place, not every call site and the chain of calls to it. A function choosing an operation's idempotency key
   takes the whole operation, not the partition id it happens to use today. The same holds for every public entry
   point (a function, constructor, factory, API, command or configuration file): its signature belongs to its
   contract, and what the implementation reads today is the implementation's own detail. Choose its inputs by what
   its role could use, never by what the current implementation happens to read, so a change inside never changes the
   signature or reaches its callers. A factory for a service component takes the configuration even if today's
   component reads none. Version each value and message on its own
   ([compatibility-and-wire-formats.md](design/compatibility-and-wire-formats.md)).

6. **Standing concerns on every change:** user experience, reliability, performance, maintainability, security,
   compliance. Name the trade-off whenever one costs another, so the choice is visible and reversible. A compromise
   in the product (a known gap, a shortcut, a flaw kept for now) is made only when really needed, and written down
   with its reason and its fix in a list the code points to at each site, so it can be found and paid off later.

7. **Behaviour follows a real need.** A new structure carries only the behaviour its real users need, found by moving
   them onto it, not by anticipating. What no user reaches goes, and wanted extras are planned as their own work.
   Checks on the structure itself (layers, boundaries, naming) are not behaviour and stay. Speculative behaviour is
   code to read, test and keep compatible, bought with no evidence anyone needs it.

These shape how anything new is built, not only refactoring: new code goes into this structure as it is written.
