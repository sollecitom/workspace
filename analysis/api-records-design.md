# API records: what customers compile against, recorded and checked by every build

> **In short:** compatibility rule 6 asks each published module to keep a record of its API, checked by every build,
> so an API change shows in review. None of the five publishing repositories has one. The K5 data-class sweep needs
> them first, so that each batch's diff shows exactly the `copy` and `componentN` functions it removes.
>
> I propose:
>
> 1. **The binary record comes from the ABI validation built into the Kotlin Gradle plugin** (`checkKotlinAbi`,
>    `updateKotlinAbi`), not the separate binary-compatibility-validator plugin, which is in maintenance mode.
> 2. **It's set up once, in gradle-plugins' `maven-publish-conventions`,** so every published module gets it and no
>    unpublished one does.
> 3. **The records live in one `api-records` folder at each repository's root,** mirroring the source tree, as rule 6
>    says. `check`, and so `build`, compares against them. That makes the daily loop's `build`-before-`publish` the gate:
>    an API change that wasn't accepted stops the repository from publishing.
> 4. **It rolls out without a coordinated landing.** A repository is checked once it has an `api-records` folder, so
>    each producer commits its records in its own change after the gradle-plugins release reaches it. A follow-up
>    removes that condition once all five have records. This is J9's lesson: a gradle-plugins release reaches every
>    repository at the next workspace update, so a check that fails without records would break every producer at
>    once.
> 5. **The source record (parameter names, declared variance) comes second, as its own change.** The binary dump
>    doesn't hold them, no standard tool records them, and the sweep doesn't need them.

## Why

1. **Rule 6.** “What customers compile against keeps a record of its API, checked by every build, so a change shows in
   review.” Today an API change shows only by reading the source, and a removed or changed signature reaches customers
   unannounced.
2. **The data-class sweep depends on it** (lead's decision, 30 December 2026). Each of its ten batches removes `copy`
   and `componentN` from published types. With records, each batch's record diff is the exact list of what it removes.
3. **Accidental API shows up.** The libraries don't use Kotlin's explicit-API mode (no module sets `explicitApi`), so
   every `public`-by-default declaration is API. The first records will show how much of that is meant, which is input
   for the visibility work rule 6's neighbours ask for.

## Decisions to take

**1\* The tool for the binary record.**

| Option | For | Against |
|---|---|---|
| 1. The Kotlin Gradle plugin's built-in ABI validation (recommended) | where new work goes: the separate plugin's README says new features moved to it. Wired into `check` by default (`checkKotlinAbi`); filters by name and by annotation; the reference folder is configurable, so rule 6's single root folder fits | experimental: it needs an opt-in (`@OptIn(ExperimentalAbiValidation::class)`), and its DSL has changed between Kotlin releases (its legacy-dump extension was removed and folded into `AbiValidationExtension`). Kept in one convention, a change costs one edit in gradle-plugins |
| 2. kotlinx binary-compatibility-validator | stable, long used, the same `.api` text format | in maintenance mode: critical fixes only, so adopting it now means a migration later |
| 3. A JVM API differ (japicmp and the like) | compares two jars, no committed file | no record to review in a diff, which is rule 6's point; and it needs the previous release's jar to hand |

**2\* How it rolls out.**

| Option | How | Cost |
|---|---|---|
| 1. A repository is checked once it has records (recommended) | the convention runs `checkKotlinAbi` only where the repository's root has an `api-records` folder, and logs one warning where it hasn't | a repository without the folder isn't checked until a follow-up removes the condition, planned for once all five producers have records |
| 2. A coordinated pass, as J9 and J10 do | the gradle-plugins release and one records commit per producer land in the same workspace update | five repositories held for one landing; any one that fails holds the rest |
| 3. Opt-in by a property in each repository | `apiRecords=true` in `gradle.properties` | a sixth switch that can be left off, with no end date |

**3. Where the convention lives (decided in this design unless you object): gradle-plugins.** Five repositories
publish (gradle-plugins, acme-schema-catalogue with 4 published modules, swissknife with 109, pillar with 41, lattice
with 6). One convention keeps them alike. Per-repository build logic would copy it five times and drift.

## What changes for whom

1. **Library authors:** changing a published signature fails `build` until they run `./gradlew updateApiRecords` and
   commit the record diff, which review then sees.
2. **Reviewers:** a change touching published API shows a diff under `api-records/`. One with no such diff changed no
   API.
3. **The daily loop:** unchanged. `build` runs `check`, which runs the comparison, before `publish`, so an unaccepted
   API change can't be published.
4. **Services:** no change. They publish nothing.

## Appendix A: how it works

### The convention

1. **`maven-publish-conventions` enables the plugin's ABI validation** for the module's JVM target, with the opt-in,
   and points its reference folder (`referenceDumpDir`) at `<repository root>/api-records/<module's path from the
   root>`. So `modules/core/domain` keeps its record in `api-records/modules/core/domain/`, as rule 6's layout asks.
   No module holds its own records.
2. **The current records go under the build's output in the same layout.** A root task, `writeApiRecords`, copies
   each module's freshly written dump into `build/api-records/…`, so `diff -r api-records build/api-records` shows
   every change in the repository at once. It's never committed.
3. **One explicit task accepts a change:** a root `updateApiRecords` runs each module's `updateKotlinAbi`.
4. **`check` runs `checkKotlinAbi`**, the plugin's own wiring, so `build` and the publish loop both compare.
5. **Filters:** none at first, so the record is everything public. An annotation for internal-but-public API, if the
   libraries adopt one, would be the plugin's `annotatedWith` exclusion.
6. **The rollout condition** (decision 2, option 1): the convention checks for the root `api-records` folder. While
   it's missing, it skips the comparison with one warning naming the update task.

### What the binary record holds, and what it doesn't

The dump is the JVM view: each public class and member with its erased signature, including the `copy`, `componentN`
and `$default` methods the compiler generates. That covers what breaks compiled callers, rule 6's binary record.

It doesn't hold parameter names, so a renamed parameter (which breaks callers using named arguments), or declared
variance (`out T`, which breaks callers' generic code). Those are rule 6's source record.

### The source record, as a second change

1. **The tool:** a small task in gradle-plugins reading each published class's Kotlin metadata with JetBrains'
   `kotlin-metadata-jvm` library. It writes each public declaration with its parameter names, which parameters have
   defaults, its type parameters' variance, and nullability, in the same root layout (`api-records/…/<module>.kotlin.api`).
2. **Why second:** no maintained tool records this for Kotlin on the JVM, so it's code to write, test and keep in
   step with Kotlin's metadata. The sweep doesn't need it (its changes are binary), so the binary record lands first.
3. **Checked the same way:** wired into `check`, written under `build/api-records`, accepted by the same
   `updateApiRecords`.

### Tests

1. **gradle-plugins' functional tests,** through real builds as its other conventions are tested:
   1. a module that changes a public signature fails `check`, naming the record;
   2. `updateApiRecords` accepts the change, and `check` then passes;
   3. a repository without `api-records` passes, with the warning (until the condition is removed);
   4. an unpublished module gets no record;
   5. the record sits at the root path that mirrors the module's.
2. **The first records' change in each producer** carries its records as generated, with no code change, so review
   reads it as the baseline.

### What it skips or blocks

1. **Every API change now needs an update step.** That's the point, but it adds a command to each change that touches
   published API, and a stale record fails the build until it's accepted.
2. **Kotlin upgrades.** An experimental DSL change in a new Kotlin release breaks the convention, not each repository:
   one fix in gradle-plugins, released with that Kotlin version.
3. **A repository without records isn't checked** while the rollout condition stands (decision 2).
4. **gradle-plugins' own plugins.** Their extensions are API too, but they don't use `maven-publish-conventions`.
   Recording them is a follow-up in gradle-plugins' own build.
5. **The J9 and J10 sequence.** This change touches the same convention plugins J9 does. Whichever lands second
   rebases, and neither needs the other.

### Review

It decides every producer's build and adds a published convention's behaviour, so it gets two reviewers, as J9 did.

### Rollout

1. gradle-plugins: the convention, its functional tests, ARCHITECTURE.md's “What fails the build”, and a release.
2. Each producer, after the workspace update brings that release: one change committing its records, reviewed as the
   baseline.
3. gradle-plugins: remove the rollout condition once all five producers have records.
4. Later, its own change: the source record.
5. Then K5's batch 1.
