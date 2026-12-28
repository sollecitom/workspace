# Configuration

> **Goals:** users state what they care about and get sensible settings; operators see every setting's effective value
> and where it came from. Nothing a user gives is silently ignored or guessed: a product never runs on something it
> misread, and it names every problem at once. A strict rule can still be relaxed by whoever owns it, for exactly their
> scope.

## Shape

1. **Configuration in two layers.** A declarative intent states what the user cares about (predictable latency over the
   lowest average, reads over writes) and resolves to individual settings. Each setting stays changeable on its own
   where allowed, and an explicit setting wins over the intent. Every effective value shows where it came from. The
   mapping from intent to settings can improve without changing users' files. Example: a benchmark run's depth is
   `quick` (seconds per benchmark, for a direction while working) or `full` (numbers worth keeping), and gives forks,
   warm-ups, iterations and their durations; each can be set on its own and then wins; the run prints each effective
   value with its source.

2. **No magic values.** Every choice is a union of cases, each case a structure with room for its own settings; off and
   automatic are cases too. No booleans, strings, `0`, `-1` or `""` carrying meaning:
   `retries: { exponential: { initial: "100ms", max: "30s" } }` or `retries: { off: {} }`, never `retries: -1`.

3. **Quantities carry units:** durations (`"30m"`, `"6h"`, `"1d"`, `"500ms"`) and sizes (`"1MiB"`, `"512KiB"`), in files,
   command-line properties and defaults alike. A bare number is refused, and each value is checked against the range
   its use accepts (a size buffered into an array can't exceed the largest array).

4. **Readable, extensible and versioned,** schema and values alike, each value versioned on its own
   ([compatibility-and-wire-formats.md](compatibility-and-wire-formats.md)).

## Declaring settings

5. **Settings are declared by the component that reads them.** Each is typed, and declared with its default, its meaning,
   and whether it may change while running (`ReplicationSettings.backupTimeout`). Extensions declare theirs too. Each
   component hands its settings over through what its assembly gets from it; the configuration module only collects
   and resolves them, refusing to start when two declare the same name. A declared setting must reach what it
   governs: production factories take their settings as required parameters, with no default arguments a caller can
   silently fall back on, and each setting has a test that changing it changes the behaviour it names.

6. **Every source can override any setting, on by default:** files, override maps, and the environment (variables under
   the product's prefix). A value set by a runtime change wins over every other source. The effective configuration
   shows each value with its source (`from the environment variable APP_X`).

## Start-up validation

7. **Refuse to start on anything given that isn't recognised or accepted, naming every problem at once.** Never ignore,
   never guess. That covers a key naming no setting (including an environment variable under the prefix), a value its
   setting refuses, an enabled extension not found or declaring outside its namespace, a structure of an unknown type,
   and so on for every input. The refusal holds every problem; every kind of problem has a test through the product's
   public API, and the build fails when a kind of problem has none.

8. **Whatever is selected by a name or a key is named once in its scope,** or the product refuses to start, naming the
   duplicate and each part that names it, whether one part declares it twice or two parts declare it once each. Each
   new kind of thing selected by name comes with its refusal. A collection unique by construction (a set of names, a
   registry whose contract says registering again replaces) needs no check.

9. **No start-up path ends in an exception for anything the product is given.** A bad value, key or name, an extension
   throwing while it's built, a validation rule that throws: each is a named problem in the one refusal, beside the
   others. Only the product's own bugs and unbuilt code throw.

10. **One function judges both paths.** Whatever is accepted both at start and by a runtime change is judged by one
    function, published beside what declares the thing judged; each path words the verdict its own way (a start-up
    problem, a change's refusal). Two copies would drift apart. Where the compiler can enforce it, that function is the
    only caller of the functions it composes. Questions only one path asks (a name clashing with the stored catalogue at
    runtime) stay with that path.

11. **A strict rule is a default its declarer owns, changed for its own scope through a general mechanism, never
    hard-coded in the core; where scopes nest, the most specific decides inside it.** Whoever declares settings declares
    how a key in its namespace that names no setting is treated: `UnknownKeys.Refuse`, the default, or
    `UnknownKeys.Report` (start, log the key with where it came from, list it in the effective configuration). An
    adapter imitating a lenient product reports unknown keys in its own namespace while keeping its own settings strict
    in a namespace nested inside. The core's own namespace always refuses. A per-object scope (a structure's settings)
    is judged on its own, untouched by its owner's namespace policy.

Choosing an implementation per machine size, automatically and overridably, is in [performance.md](performance.md).
