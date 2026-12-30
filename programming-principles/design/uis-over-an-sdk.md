# UIs over an SDK

> **In short:** a UI is a client of an SDK that decides everything; the UI only shows and asks. Build the SDK first,
> in memory with demo data, and let the screens shape the backend.

The SDK's own design (errors as codes, commands and queries, demo and test contracts beside it) is in
[api-and-sdk-design.md](api-and-sdk-design.md); how UIs are tested is in [test-strategy.md](../testing/test-strategy.md).

1. **SDK first.** The UI is built against an SDK: interfaces in a contract package, implementations behind it, in memory
   with demo data first and over the network later. Only the entry point picks the implementation. The backend is
   shaped by what the screens needed, and passes the same black-box specifications as the in-memory implementation.

2. **The SDK decides; clients do no data work.** Searching, filtering and deciding are queries the implementation
   answers. The SDK reports each user's permissions, and the UI shows or hides by those alone, never by reasoning about
   roles. A client that filters or decides duplicates logic every other client must then copy exactly.

3. **Portable.** The SDK runs unchanged on every client platform (browsers, server runtimes, mobile): no platform-only
   APIs, checked by its types, with a smoke run on a plain server runtime.

4. **Layers kept apart by lint.** Pages, logic, presentation and styling live in separate places, with the rules
   enforced by the linter rather than remembered.

5. **Each UI test checks only what its level adds.** Behaviour (rules, permissions, validation, what a command changes,
   ordering and filtering) is proven by the SDK's black-box specifications, run by every implementation. UI flow tests
   check what the screens do with the SDK's answers: what's shown, which call an action makes, how slow and failing
   calls look. Browser journeys check only what needs a real browser: devices and gestures, security policies,
   accessibility, keyboard-only paths, tabs in sync. Slow, failing or lost calls come from the test SDK.
