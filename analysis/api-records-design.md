# API records: what customers compile against, recorded and checked before anything is published

> **Scrapped by the owner, 30 December 2026:** no breaking-change checks on the owner's own libraries. Step 1 is removed from gradle-plugins; this design is kept for the record.

> **In short:** compatibility rule 6 asks each published module to keep a record of its API, checked by every build,
> so an API change shows in review. None of the publishing repositories has one. The K5 data-class sweep needs them
> first, so that each batch's diff shows exactly what it removes.
>
> 1. **The binary record comes from the ABI validation built into the Kotlin Gradle plugin** (decided), set up once in
>    gradle-plugins' `maven-publish-conventions`. It records the published jar.
> 2. **The records live in one `api-records` folder at each repository's root,** mirroring the source tree. Validation
>    is always on in a published module. Until the repository has the folder, only the comparison is skipped, with a
>    warning (decided). So `updateApiRecords` can write the first records, and a follow-up step, dated below, removes
>    that condition.
> 3. **Nothing is published past a stale record.** Every publication task depends on the comparison wherever it's
>    active, so neither `build` nor `just publish` can skip it.
> 4. **A source record follows, as a dated step before K5's batch 1** (lead's decision). The binary record can't see
>    many compile breaks (nullability, parameter names, variance and more, listed below), so rule 6 isn't met for
>    compile breaks until it exists.
> 5. **Four Kotlin producers:** swissknife, pillar and lattice first, then gradle-plugins' own record as a later step.
>    acme-schema-catalogue gets no Kotlin record: its API is its schemas, governed by compatibility rules 1 to 5.
> 6. **Kotlin is never adopted by the automatic update** (lead's decision). A new Kotlin can change every record with no
>    API change, so it moves only as its own reviewed batch. `just update-workspace` lists it as held back.
>
> **What a record diff means:** a change with no diff under `api-records/` changed no *binary* API. It may still
> change source API in the ways listed under “What the binary record can't see”, until the source record exists.

## Why

1. **Rule 6.** “What customers compile against keeps a record of its API, checked by every build, so a change shows in
   review.” Today an API change shows only by reading the source.
2. **The data-class sweep depends on it** (lead's decision). Each batch removes `copy` and `componentN` from published
   types, and its record diff should list exactly that.
3. **Accidental API shows up.** No repository uses Kotlin's explicit-API mode, so every public-by-default declaration
   is API. The first records show how much of it is meant.

## Decisions taken

1. **Tool:** the Kotlin Gradle plugin's built-in ABI validation (`checkKotlinAbi`, `updateKotlinAbi`), not the separate
   binary-compatibility-validator, which is in maintenance mode. The cost: it's experimental, behind
   `@OptIn(ExperimentalAbiValidation::class)`, and its DSL has changed between Kotlin releases. Kept in one
   convention, such a change costs one edit (and see “Kotlin upgrades”).
2. **Rollout:** gated on the root `api-records` folder, as in “Bootstrap” below.
3. **Where:** gradle-plugins, in `maven-publish-conventions` for each published module and
   `publish-if-changed-conventions` for each repository's root tasks.
4. **What counts as API:** everything public. No exclusion by annotation: what isn't API is `internal`, with
   `@PublishedApi` where inline code needs it. So the record and Kotlin's own visibility never disagree.

## What changes for whom

1. **Library authors:** changing a published signature fails `build`, and publication, until they run
   `./gradlew updateApiRecords` and commit the record diff.
2. **Reviewers:** a change touching binary API shows a diff under `api-records/`. One with no diff changed no binary
   API. Source-API changes need the source record.
3. **The daily loop:** unchanged in shape. `build` compares, and every publication task depends on the comparison
   too.
4. **Services:** no change. They publish nothing.

## Plan, with dates (proposed for the lead's plan)

| Step | What | By |
|---|---|---|
| 1 | gradle-plugins: the convention, its functional tests, ARCHITECTURE.md's records guide, the Kotlin hold, a release | 6 January 2027 |
| 2 | swissknife, pillar and lattice, after the workspace update brings step 1: each commits its first records, reviewed as a baseline | 8 January 2027 |
| 3 | gradle-plugins: the source record (below), and each producer's first source records | 13 January 2027 |
| 4 | gradle-plugins: remove the folder condition, so a published module without records fails | 13 January 2027 |
| 5 | gradle-plugins: its own records, through `java-gradle-plugin`'s build | after step 4 |
| 6 | K5's batch 1 | not before step 4, and after test 8.7 has shown how hidden constructors appear in the record |

### Release order, with J9 and J10 (proposed)

J9 is held to land as J10's first step, and J10 waits on F's steps 6 to 9, so it comes well after these steps.

1. **Step 1 lands on gradle-plugins main on its own,** without J9, and is released. The folder condition means the
   workspace update that brings it to every repository fails no build. The Kotlin hold ships in that release, so no
   Kotlin release can move the producers between their baselines and step 4.
2. **Steps 2 to 4 follow in order,** each with its own gradle-plugins release where one is needed. Test 8.7's result,
   known in step 1, settles before step 2 whether K5 keeps hidden constructors or uses companion factories.
3. **J9 rebases onto main when J10 starts,** as the second to land. If step 5 has landed by then, J9's change also
   updates gradle-plugins' own records, since `verifyFailurePolicy` is new convention API. No release carries J9
   together with an API-records step, so a failure after a workspace update points at one change.
4. **K5's batch 1** comes after step 4, and doesn't wait for J9 or J10.

## Appendix A: how it works

### The convention, per published module (`maven-publish-conventions`)

1. **Validation is always enabled** for the module's JVM target, with the opt-in, recording the published jar
   (`binariesSource = MAVEN_PUBLICATIONS`), so the record describes exactly what customers download.
2. **The reference folder** (`referenceDumpDir`) is `<repository root>/api-records/<module's path from the root>`, so
   `modules/core/domain` keeps its record in `api-records/modules/core/domain/`. No module holds its own records.
3. **`check` runs `checkKotlinAbi`,** the plugin's own wiring.
4. **Every publication task depends on `checkKotlinAbi`** wherever the comparison is active: each
   `PublishToMavenLocal` and `PublishToMavenRepository`. So `just publish`, which calls `publishToMavenLocal` through
   `publish-if-changed.sh`, can't publish past a stale record, whatever ran before it.
5. **A published module without the Kotlin JVM plugin is refused** with a named problem, since it would otherwise
   publish with no record.
6. **A published module with no classes and no record is skipped** (lead's decision). A class is any `.class` entry
   in the published jar outside `META-INF/`, or under `META-INF/versions/`, other than `module-info.class`. The comparison runs
   `onlyIf` the jar holds a class or the module has a record, read when the task runs. So:
   1. acme-schema-catalogue's four modules publish only resources, its schemas, so they get no record, as
      compatibility rules 1 to 5 govern them;
   2. once such a module gains a class, the comparison runs and fails on the missing record, naming the update task, so
      code can't slip in unrecorded;
   3. a recorded module that loses all its classes still runs the comparison, which fails because its whole API is
      gone; accepting that deletes the record;
   4. a class-less jar with any record fails, naming `updateApiRecords`, whatever the record holds, even when it's
      empty. So an empty record written by a module's own `updateKotlinAbi` can't be committed and pass.

### Bootstrap: the folder condition

1. **Validation, and so `updateKotlinAbi`, is always on.** Only the comparison waits for the folder:
   `checkKotlinAbi` runs `onlyIf` the root `api-records` folder exists, and otherwise logs one warning naming
   `updateApiRecords`.
2. **The folder is read through Gradle's layout API** (a `Directory` from the root project's layout, checked inside
   `onlyIf`, which runs when the task does). So the answer is never stored stale in the configuration cache.
3. **Where the folder exists, a module without its record fails,** naming the module and the update task.
4. **Step 4 removes the condition,** once the three producers have records.

### Root tasks (`publish-if-changed-conventions`)

1. **`updateApiRecords`** is the only way records are accepted, and the only task the docs and our failure messages
   name. The Kotlin plugin's own comparison failure names the module's `updateKotlinAbi`, and its text can't be
   changed, so the docs say that isn't how a change is accepted.
   For each published module it runs `updateKotlinAbi` when the jar holds a class, and deletes the module's record when
   it holds none, so no empty record is ever committed. It creates the folder on first use, deletes orphaned records,
   and writes `api-records/kotlin-version`. Running a module's `updateKotlinAbi` alone isn't supported: it leaves
   `kotlin-version` as it was, and the comparison reads it only to explain a failure.
2. **`writeApiRecords`** copies each module's freshly written dump into `build/api-records/…`, in the same layout and
   under the same class rule, so `diff -r api-records build/api-records` shows every change at once. It's never
   committed. It's configuration-cache compatible: its inputs and outputs are files and providers, with no `Project`
   at execution time.
3. **`checkApiRecordOrphans`**, wired into `check`, fails when `api-records/` holds a record for a module that's gone
   or no longer published, naming it and the update task. It ignores `api-records/kotlin-version`, which belongs to no
   module.
4. **Isolated projects:** the root never reads another project's model. Each published module exposes its record path
   as an outgoing variant with its own attribute (`maven-publish-conventions` adds it). The root adds every project as
   a dependency of one resolvable configuration and reads the variants through a lenient artifact view, so an
   unpublished project contributes nothing. This is the aggregation pattern Gradle's isolated-projects mode allows.
   `writeApiRecords` collects the dumps the same way.

### Kotlin upgrades

The dump comes from the Kotlin Gradle plugin, so a Kotlin version can change every record without any API change.

1. **A Kotlin bump in gradle-plugins lands as one batch,** as J10 does: the gradle-plugins release, and in each
   producer a change that only regenerates its records, reviewed. It's made on a tree with no other change, so every
   diff in it comes from the Kotlin version, and no other API change is accepted with it.
2. **The records note the Kotlin version that wrote them** (`api-records/kotlin-version`, written by
   `updateApiRecords`). When it differs from the build's, a failing comparison says so: the records were written by
   Kotlin X, this build uses Y, so regenerate them in the Kotlin upgrade's batch.
3. **The automatic update never adopts Kotlin** (lead's decision). Without this, `just update-workspace` would adopt a
   Kotlin release once it passed the release-age gate, publish gradle-plugins, and move every producer onto it in the
   same run, failing every producer whose record changed: J9's lesson again.
   1. **What's held:** every catalog entry in the Kotlin family, meaning group `org.jetbrains.kotlin` or a group
      starting with `org.jetbrains.kotlin.` (the Gradle plugin markers). This includes the Kotlin Gradle plugin and
      `kotlin-reflect`, but not `org.jetbrains.kotlinx`, whose libraries don't write the records.
   2. **Where:** one selector rule, beside `ReleaseAgeGate`, used by `DependencyUpdateConvention` (every repository's
      catalog: the producers declare their own `kotlin` version too) and by gradle-plugins' own `versionCatalogUpdate`,
      which applies the age rule by hand today. The current version is always admitted, as the age gate admits it.
   3. **How it's reported:** through the gate's reporting, as “Holding back `<module>:<version>`: Kotlin moves only in
      its own batch, because it rewrites the API records”. Every “Holding back” line in a recipe's output already
      reaches the HELD BACK section of the update summary (`held_release_lines` in `scripts/workspace.sh`, tested in
      `scripts/test-update-summary.sh`), so a newer Kotlin shows there with no change to the scripts.
   4. **How Kotlin then moves:** the upgrade batch edits `kotlin` in each catalog by hand.

### What the binary record holds, and what it can't see

It holds the JVM view: each public class and member with its erased signature. That includes what the compiler
generates: `copy`, `componentN`, functions' `$default` methods, constructors' synthetic defaults constructors
(`<init>(…, int, DefaultConstructorMarker)`), `@JvmOverloads` overloads, companion members, the `…Kt` classes
of top-level declarations, and the mangled names of functions taking value classes.

It can't see these source breaks:

1. nullability;
2. generic type arguments (erased);
3. declared variance (`out`, `in`);
4. parameter names, which callers using named arguments rely on;
5. typealiases;
6. opt-in markers;
7. `operator`, `infix` and `fun interface`;
8. default values, beyond the existence of a function's `$default` method or a constructor's synthetic one taking a
   `DefaultConstructorMarker`;
9. `const` values;
10. new sealed subclasses and enum cases, which show only as additions, though they break a caller's exhaustive
    `when`.

### The source record (step 3)

1. **What it records:** for each public declaration, everything in the list above, plus each sealed type's permitted
   subclasses. It writes one file per module beside the binary record (`….kotlin.api`).
2. **How:** a task in gradle-plugins reading each published class's Kotlin metadata with JetBrains'
   `kotlin-metadata-jvm` library. No maintained tool records this for Kotlin on the JVM, so it's code to write, test
   and keep in step with Kotlin's metadata.
3. **Checked the same way:** in `check`, before every publication task, written under `build/api-records`, and
   accepted by `updateApiRecords`.

### Tests (gradle-plugins functional tests, through real builds)

1. A changed public signature fails `check`, naming the record. `updateApiRecords` accepts it, and `check` passes.
2. Publishing with a stale record fails, through `publishToMavenLocal` alone.
3. In a repository with no `api-records` folder, `check` passes with the warning, and `updateApiRecords` creates the
   folder and the records.
4. Where the folder exists, a published module without its record fails.
5. A record whose module was deleted, or is no longer published, fails `checkApiRecordOrphans`, and
   `updateApiRecords` deletes it. `api-records/kotlin-version` is never reported. The orphan check and
   `writeApiRecords` also pass with isolated projects on (`org.gradle.unsafe.isolated-projects=true`).
6. An unpublished module gets no record, and a published module without the Kotlin plugin is refused. Under the class
   rule:
   1. a published module whose jar holds only resources (and a `module-info.class`) passes, and `updateApiRecords`
      and `writeApiRecords` write no record for it;
   2. once it gains a class, it fails, naming the missing record;
   3. a recorded module that loses all its classes fails, and `updateApiRecords` deletes its record; accepting it
      through the module's `updateKotlinAbi` instead, which writes an empty record, still fails, naming
      `updateApiRecords`.
7. The record sits at the root path that mirrors the module's.
8. What the record pins:
   1. an `internal` declaration stays out, and an `@PublishedApi internal` one stays in;
   2. a data class turned into a plain class shows `copy` and `componentN` removed;
   3. an added default parameter shows;
   4. a companion extension shows;
   5. a new sealed subclass shows as an addition;
   6. `@JvmOverloads` shows its overloads;
   7. a constructor kept as `@Deprecated(level = DeprecationLevel.HIDDEN)` stays in the record, and so does its
      synthetic defaults constructor, `<init>(…, int, DefaultConstructorMarker)`, so removing either fails. The K5
      sweep's way of adding a property relies on it, so this test lands before K5's batch 1. If it shows the record
      drops synthetic or hidden members, the records can't enforce that rule, and K5 uses companion factories with a
      private constructor for the types that gain properties instead (lead's decision, in the K5 plan).
9. A comparison failing after a Kotlin version change says so. `updateApiRecords` rewrites `api-records/kotlin-version`.
10. `writeApiRecords` and the comparison run with the configuration cache on, and the cache entry is reused when
    nothing changed.
11. The Kotlin hold: given a catalog with `kotlin` at one version and a newer one old enough to pass the age gate, the
    catalog update keeps the current version and prints “Holding back …” for it, both through
    `DependencyUpdateConvention` and through gradle-plugins' own build. An `org.jetbrains.kotlinx` entry still updates.

### A guide to reading the records (in gradle-plugins' ARCHITECTURE.md)

1. **Value classes mangle names:** a function taking one shows as `name-<hash>`, and changing the value class changes
   the hash.
2. **Top-level declarations live in their file's class:** `Foo.kt`'s top-level functions are in `FooKt`. Moving an
   extension to another file renames its class, a real binary break that the record shows as a removal and an
   addition.
3. **Hidden constructors are kept on purpose:** when a property is added, the old constructor stays, with its
   defaults, as `@Deprecated(level = DeprecationLevel.HIDDEN)`, so compiled callers keep linking. That includes its
   synthetic defaults constructor, `<init>(…, int, DefaultConstructorMarker)`, which callers that omitted arguments
   link to. Each added property leaves one for good. It's how compatibility is kept, not a deprecation cycle, so a
   record showing them is right, and removing one is a binary break. If test 8.7 shows the record can't see them,
   the types gaining properties use companion factories with a private constructor instead, and this entry changes
   with it.
4. **Proposed policy, not adopted here:** published files with top-level declarations name their class with
   `@file:JvmName`, so moving code between files can't break callers. It's its own decision, since it changes every
   such file.

### What it skips or blocks

1. **Every API change needs an update step,** and a stale record fails the build and publication until it's accepted.
2. **Kotlin upgrades become a batch** across producers (above).
3. **A repository without records isn't compared** until step 4, but validation runs, so step 4 is a small change.
4. **acme-schema-catalogue** gets no record: its modules' jars hold no classes, so neither the comparison nor the
   update touches them, and compatibility rules 1 to 5 govern its schemas.
5. **A newer Kotlin waits** in the HELD BACK section of every update summary until its batch is made.
6. **The J9 and J10 sequence:** this touches the same convention plugins as J9. Whichever lands second rebases. The
   release order is in the plan.

### Review

It decides every producer's build and its publication, so it gets two reviewers, as J9 did.
