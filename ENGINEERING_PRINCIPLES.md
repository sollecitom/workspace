# Engineering principles

Apply to everything developed in any project: code, configuration, CLI output, help, docs and comments.

- **Name things for what they represent, not their current value or value set.** "3P", not a vendor; "the
  calibration model", not today's model; "the retry interval", not its default; no enumerating today's members
  of a set, no hard-coded counts of things that grow. Exempt: identifiers, text about one specific tool's
  behaviour, dated measurements (they record what was true then).
- **Sets, not singletons.** Unless the domain makes something one forever (a default), model it as a set of one
  today and many tomorrow: lists in configuration, plural names, code that iterates.
- **Build for the user's job, not the data.** Start from the job users hire the product for and their
  circumstances, and shape UIs, workflows, CLIs, configuration and processes around it, instead of exposing the
  underlying data or knobs to manipulate. It takes more effort and makes far more effective products.
- **Configuration in two layers.** A declarative intent states what the user cares about (e.g. predictable
  latency over the lowest average, reads over writes) and resolves to individual settings. Each setting stays
  changeable on its own where allowed, and an explicit setting wins over intent. Every effective value shows
  where it came from. The mapping from intent to settings can improve without changing users' files.
- **No magic values in configuration.** Every choice is a union of cases, each case a structure with room for
  its own settings; off and automatic are cases too. No booleans, strings, 0, -1 or "" carrying meaning. Durations
  carry units (`"30m"`, `"6h"`, `"1d"`). Configuration is readable, extensible and versioned, schema and values alike.
- **Design to minimise the cost of future change.** Version each value and message on its own (implicitly at
  version 1), so one can evolve, be served old and new side by side, and retire, without the rest. Pass a decision
  everything it could use in principle, typically all the business information at hand, even when today's logic reads
  a fraction of it, so changing the logic changes one place, not every call site and the chain of calls to it.
  For example, a function choosing an operation's idempotency key takes the whole operation, not the partition id
  it happens to use today.
- **Standing concerns on every change:** user experience, reliability, performance, maintainability, security,
  compliance. Name the trade-off when one costs another.
- **CLIs:** a human view on a terminal, machine-readable (tab-separated) when piped, `--json` for programs;
  errors say what to do next.
- **Requests word for word:** before calling a batch done, re-read each request exactly as it was written and
  check every part of it is done.
- **Docs follow behaviour:** each batch updates the project's plans and decision records; a changed rule updates
  every doc that states it; plans give each step a status.

# Testing

Each test trades granularity, effectiveness and speed. Spend each where it buys the most, and test nothing twice.

- **Each thing tested once, where it lives.** Behaviour (rules, permissions, validation, what a command changes,
  ordering and filtering) is proven by black-box specs against the SDK's contract, run by every implementation.
  Tests above check only what their level adds: UI flow tests check what the screens do with the SDK's answers
  (what's shown, which call an action makes, how slow and failing calls look); browser journeys check only what
  needs a real browser (devices and gestures, security policies, accessibility, keyboard-only paths, tabs in sync).
- **A few smoke journeys on top.** Around 5–10 at steady state, browser-driven, end to end and black box: each uses
  the whole product as people would, from signing up to deleting the account. Coarse and slow, but when one fails,
  something real is broken, and the finer tests say what. Only what people can really do: a feature not yet built
  is left out, never faked. Separate from guided demos, which tell a story at a person's pace and do more than test.
- **Trimming never leaves a test that can't fail.** A screen still shows what an action did; whatever a removed
  check covered is proven somewhere named. Watch a new test fail once, with its premise broken, before trusting it.
- **What's done, apart from how.** A test names the intent (move a unit into another) and checks what follows;
  each way a person does it (dragging, a button, the keyboard) maps to the SDK call it makes, and runs on the
  devices that have that way.
- **No test doubles, no back doors.** Tests go through public contracts only. What only tests need (slow, failing
  or lost calls; what the app asked) comes from a test SDK: a contract extending the SDK's, implemented around the
  in-memory implementation. The SDK's contract and its implementations know nothing of testing. The only stand-ins
  are for platform features a test environment lacks.
- **Arrange, act, assert,** apart and in that order, one act per test. Tests read as plain stories, and refer to
  seed data by its part in the story, never by its names.

# UIs over an SDK

- **SDK first.** The UI is built against an SDK: interfaces in a contract package, implementations behind it, in
  memory with demo data first and over the network later. Only the entry point picks the implementation. The
  backend is shaped by what the screens needed, and passes the same black-box specs.
- **The SDK decides; clients do no data work.** Searching, filtering and deciding are queries the implementation
  answers. The SDK reports each user's permissions, and the UI shows or hides by those alone, never by reasoning
  about roles. Errors are codes with parameters, which clients put into words; limits are exported constants.
- **Commands, queries and events.** Commands that create something take a client-chosen request id, so a retry
  never does it twice. Lists come a page at a time, by position rather than offset, with filters in the query.
- **Extensions beside the contract, never inside it.** Demo-only commands (moving the clock, signing in as anyone)
  live in a demo contract that extends the SDK's, and test-only controls in a test contract; the SDK knows neither.
- **Portable.** The SDK runs unchanged on every client platform (browsers, server runtimes, mobile): no
  platform-only APIs, checked by its types, with a smoke run on a plain server runtime.
- **Layers kept apart by lint.** Pages, logic, presentation and styling in separate places, with the rules enforced
  by the linter rather than remembered.

# Architecture and modules

- **Vertical slices with ports and adapters.** A product splits into slices by what it does, never into
  horizontal tiers shared by every feature. Inside a slice: its domain, one use case per operation (a small
  interface each, the application only combining them), driving adapters at the boundary that each depend on
  the one use case they call, and driven adapters behind ports the slice's domain declares. Slices don't
  reach into each other; what's truly shared lives in a thin shared kernel.
- **Segregated interfaces.** Nothing depends on more than it needs: small role interfaces, each handed only to
  the code that uses it, never a wide context or facade passed everywhere. A consumer's dependencies read as
  the list of things it actually does.
- **Components as contract, implementations and specification.** Each component is a contract module, one or
  more implementation modules, test fixtures, and a test specification every implementation runs. Granular
  modules are welcome; a module holding only dependencies is fine, and gains code when it needs it.
- **The compiler forbids what shouldn't happen.** Boundaries are made impossible to cross, not checked
  afterwards: module dependencies only on contracts, `api` against `implementation` scoping so nothing leaks,
  implementations `internal` or `private` and built through factories, explicit-API mode on contracts. Tests
  enforce only what the compiler can't express (naming conventions, required specifications).
- **A core stays unaware of its adapters.** A product built to host others (a platform, an engine) never
  names what runs on it; comparisons, compatibility and specifics of a hosted product live in that adapter.
- **Hot paths stay direct.** Between components on a hot path, calls are direct through their contracts;
  events and messages are for what's naturally asynchronous, never a layering device.
- **Identity is explicit and unique.** Every long-lived thing has a unique id (random, ULID or similar), apart
  from any role or position it holds, and the id shows in logs and diagnostics.
- **When optimisation forces a trade-off,** favour the most frequent and important operations over rare ones,
  only when the trade-off is real, and write down the trade-off taken. On small machines, memory held comes
  before CPU at saturation, which comes before allocation rate.

These shape how anything new is built from now on, not only refactoring: new code goes into this structure as
it is written.

# Writing proposals and docs

A doc is only as good as the opinions it changes, and it has to be read first. Readability is a requirement.

- **Lead with what and why.** The first page stands alone: the problem, the idea, why it matters now, and what
  you ask of the reader, explicitly. Keep the how short; mechanics and fine print go in an appendix.
- **Make it scannable.** A short summary callout at the top, headings that say something, tables for
  comparisons, bullets with a one-line point, short paragraphs with space around tables and callouts.
- **Cut hard.** Keep every load-bearing fact, number and link; drop restatement and process narration.
- **Concrete over abstract.** A worked example or a number beats a paragraph of explanation.
- **Refer back, never forward.** Point to what the reader has already seen. If a point needs something that comes
  later, state it in place instead of saying "below".
