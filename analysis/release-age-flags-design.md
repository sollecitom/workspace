# Minimum release age as a flag: design

Written 2027-01-01 12:14 GMT, against the main checkouts under /Users/msollecito/coding/workspace (gradle-plugins 1.0.75,
swissknife 1.0.116) and the JVM flag's in-progress commit c27c03f (branch `jvm-release-age-flag`). No code changed.

## What changes for the owner

By default, `just update-workspace` takes every new library, Gradle plugin, Gradle and container image release as soon as
it's out: no minimum age. JDK builds and Java base images keep their own seven-day rule and their own flag.

```
just update-workspace                                        # no minimum age: take everything new
just update-workspace --minimum-release-age=7d               # today's behaviour: hold anything published under 7 days ago
just update-workspace --minimum-release-age=7d --skip-release-age-for=org.example:library,gradle
                                                             # as above, but take those two now
just update-workspace --no-cache --skip-jvm-release-age --minimum-release-age=36h
                                                             # flags combine, in any order
```

Durations are a whole number with a unit: `7d`, `36h`, `90m`, or `0`. A repo's own `just update-all` has no minimum age
either.

With a minimum age set, the **Held back** section of the update summary at the end of the run lists each release it
kept out:

```
║ HELD BACK
║ ▸ swissknife
║    Holding back org.example:library 2.0.0, staying on 1.4.0: 4d 21h left of the 7d minimum release age (published 2026-12-30 10:00 UTC by https://repo.maven.apache.org/maven2/); to take it now, add --skip-release-age-for=org.example:library
║    Holding back plugin org.jetbrains.kotlin.jvm 2.5.10, staying on 2.5.0: 6d 2h left of the 7d minimum release age (published 2027-01-01 08:00 UTC by https://plugins.gradle.org/m2/); to take it now, add --skip-release-age-for=org.jetbrains.kotlin.jvm
║    Holding back Gradle 9.10.0, staying on 9.9.4: 2d 3h left of the 7d minimum release age (published 2026-12-27 14:40 UTC); to take it now, add --skip-release-age-for=gradle
║    Holding back container image pulsar 5.0.3, staying on 5.0.2: 5h 10m left of the 7d minimum release age (pushed 2026-12-25 17:24 UTC); to take it now, add --skip-release-age-for=pulsar
║    Holding back container image trivy 0.77.0's new digest sha256:3f…, staying on its current digest: 12m left of the 7d minimum release age (pushed 2026-12-25 12:26 UTC); to take it now, add --skip-release-age-for=trivy
```

Each release taken early because of `--skip-release-age-for` shows under **Other updates**, beside the update itself:

```
║    Dependency org-example-library: 1.4.0 → 2.0.0
║    Allowing org.example:library 2.0.0 before its minimum release age: --skip-release-age-for=org.example:library
```

And a name that held nothing back in that run gets a line of its own, so a stale name in a command isn't silently ignored:

```
║ ▸ workspace
║    --skip-release-age-for=gradle changed nothing: no update step held it back for its age in this run
```

Residual risk, accepted by the owner: at zero, a malicious release is adopted the day it's published, before anyone
can find and pull it.

## 1. Flags on `just update-workspace`

1. `--minimum-release-age=<duration>`. It names what it sets: the phrase “minimum release age” already appears in every
   held line, in the plugin, and in the README. The duration is `<n>d`, `<n>h`, `<n>m` (whole numbers) or `0`. The
   default is `0`. It applies to libraries, Gradle plugins, Gradle versions and the container images in swissknife's
   `container-versions.properties`. It doesn't apply to JDK builds or Java base images, which keep their seven days
   and `--skip-jvm-release-age`.
2. `--skip-release-age-for=<name>[,<name>…]`, which can be given more than once (the names are combined). It lifts the
   age for the named releases in this run, and nothing else (section 4). It pairs with `--skip-jvm-release-age`, the
   JVM flag of the same kind, and says exactly what it lifts. The alternative `--take-now=` reads well but doesn't say
   it lifts only the age.
3. Only the `=` form is accepted. `just` joins `*flags` with spaces, so the space form (`--minimum-release-age 7d`)
   makes the next word ambiguous. It gets its own error saying to write `--minimum-release-age=7d`.
4. Combining: the four flags (`--no-cache`, `--skip-jvm-release-age`, `--minimum-release-age=…`,
   `--skip-release-age-for=…`) go in any order, and each combination is valid except as listed below.
   `--minimum-release-age=0 --skip-jvm-release-age` means “no minimum age for anything this run”.
5. Errors. Each stops the run before the lock, the requirements step or any repo step, and names the supported flags:
   1. an unknown flag: `Unknown flag '--fast' (supported: --no-cache, --skip-jvm-release-age, --minimum-release-age=<duration>, --skip-release-age-for=<name>[,<name>…])`;
   2. a bad duration: `Invalid --minimum-release-age '7': use a whole number with a unit (7d, 36h or 90m), or 0 for none`;
   3. `--minimum-release-age` given twice, even with the same value: `--minimum-release-age is given twice ('7d', '3d'); give it once`;
   4. `--skip-release-age-for` with no positive minimum age: `--skip-release-age-for needs --minimum-release-age: with no minimum age nothing is held back`;
   5. an empty name (`--skip-release-age-for=` or `a,,b`);
   6. a name that no listed repo's catalog, no `container-versions.properties` and not `gradle` matches:
      `--skip-release-age-for: no repo updates 'org.example:libary' (a name is group:artifact, a plugin id, gradle, or a container image key in swissknife/container-versions.properties)`.
      A typo fails in the first second instead of after a whole workspace run.

**Where the parsing lives (recommended: in workspace.sh).** The JVM flag parses its flag in the justfile, with a regex in
a `just` expression. That doesn't extend well. `just` has no arithmetic (a duration can't become seconds), one regex
can't report which flag is wrong, and collecting a repeated flag's values is impractical. So `update-workspace` passes
its flags to a new `update` command of workspace.sh, which parses them, sets the variables in section 2 and runs the
same pipeline `execute` runs:

```
[positional-arguments]
@update-workspace *flags:
    WORKSPACE_PRODUCERS='{{publishable}}' bash ./scripts/workspace.sh update '{{workspace_and_modules}}' "$@"
```

`[positional-arguments]` with `"$@"` passes each flag as one word, with no re-splitting by the shell. This takes over
the JVM flag's parsing, with its variable and behaviour unchanged. The justfile keeps its
`export WORKSPACE_SKIP_JVM_RELEASE_AGE := ""` guard and adds the same guard for the two new variables. So `just execute
update …` and a value in your shell never carry an age into a workspace flow: only `update` sets them.

## 2. How the duration reaches every site

workspace.sh's `update` command always assigns and exports two variables (so a value inherited from the shell is
overwritten), next to the JVM one:

1. `WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS`: the minimum age in whole seconds, `0` by default. The duration is parsed once,
   at the entry point. So the sites never parse `7d`: they check for digits and format seconds back into text.
2. `WORKSPACE_SKIP_RELEASE_AGE_FOR`: the names, comma-separated, de-duplicated and sorted. Empty by default.

They reach the sites the way `WORKSPACE_UPDATE_EVENTS_FILE` does today: the environment of `run_just_recipe_with_gradle_lock_retry`
→ `script … bash -lc` → the repo's `just update-all` → `./gradlew versionCatalogUpdate`, `./scripts/update-gradle.sh`,
`./scripts/update-container-versions.sh`. The Gradle client hands its environment to the daemon for each build, which
`UpdateSummaryTask` already relies on.

1. **Libraries and plugins (gradle-plugins).** `DependencyUpdateConvention` builds the gate from a new `ReleaseAgePolicy`,
   read with `providers.environmentVariable(…)`: the minimum age and the skipped names. With the variable absent or
   empty, there's no minimum age and no names. A malformed value (not digits, say) fails the task, naming the variable.
   gradle-plugins' own `build.gradle.kts` uses the same policy instead of `ReleaseAgeGate.DEFAULT_MINIMUM_AGE`
   (buildSrc compiles the gate's sources from `components/base`, so the new file joins buildSrc's include list).
2. **Gradle versions (each repo's `scripts/update-gradle.sh`).** It reads the two variables, defaulting to `0` and empty.
   The formatting and matching come from a new shared helper, `/Users/msollecito/coding/workspace/scripts/release-age.sh`,
   sourced from `../scripts/release-age.sh`, the same way the script already calls `../scripts/build-warnings.sh`.
   At `0` with no names the helper isn't needed, so the script still runs outside the workspace. With a positive age and
   no helper, it fails, saying so.
3. **Container images (swissknife's `scripts/update-container-versions.sh`).** It sources
   `$workspace_root/scripts/release-age.sh` (it already runs `$workspace_root/scripts/append-workspace-event.sh`).
4. **A repo's own `just update-all` run directly** has no minimum age, because nothing sets the variables. Repo justfiles
   don't guard them, so `WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS=604800 just update-all` in one repo works. That's
   documented as the way to check one repo, and no repo recipe gets a flag of its own, since nobody has asked for one.

**At zero, the age is never looked up.** This is a behaviour change, not only a new default. Today the gate refuses a
release whose publication time can't be read (`PublicationUnknown`), `update-gradle.sh` holds back a distribution
with no readable `Last-Modified`, and the container script won't adopt a tag with no push time. At zero, all three
admit without asking (no HEAD requests to each repository). Otherwise, the default would still hold releases back, for
an age rule that's switched off.

## 3. The held line, and the remaining time

One shape for every kind, still starting with `Holding back` (the key that `held_release_lines` collects, that
`print_update_lines` sorts into **Held back**, and that the JDK lines share):

```
Holding back <what> <new>, staying on <current>: <remaining> left of the <age> minimum release age (published <UTC time>[ by <repository>]); to take it now, add --skip-release-age-for=<name>
```

| Kind | `<what> <new>` | `<name>` |
|---|---|---|
| Library | `org.example:library 2.0.0` | `org.example:library` |
| Gradle plugin (marker `id:id.gradle.plugin`) | `plugin org.jetbrains.kotlin.jvm 2.5.10` | `org.jetbrains.kotlin.jvm` (the id in the catalog) |
| Gradle | `Gradle 9.10.0` | `gradle` |
| Container image tag | `container image pulsar 5.0.3` (“pushed”, not “published”) | `pulsar` (its key in `container-versions.properties`) |
| Container image digest of the current tag | `container image trivy 0.77.0's new digest sha256:…`, `staying on its current digest` | `trivy` |

An unknown age (only with a positive minimum age):
`Holding back org.example:library 2.0.0, staying on 1.4.0: its publication time is unknown (<cause>), so the 7d minimum release age can't be checked; to take it now, add --skip-release-age-for=org.example:library`.

1. **Remaining time.** The remaining time is rounded up at the smallest unit shown, so it never says less than what's
   left. At most two units are shown, and a trailing zero unit is dropped: `4d 21h`, `6d`, `5h 10m`, `3h`, `12m`. It is
   the time left when the update step ran, a few minutes before the summary prints. The UTC time of publication is
   shown too, so the reader can work out the exact moment. The age uses the same formatter (`7d`, `1d 12h` for `36h`).
2. **Times.** Times are shown as `YYYY-MM-DD HH:MM UTC` for every kind. Today the plugin prints `Instant.toString()`
   (`2027-01-02T10:00:00Z`) and the scripts print `2027-01-03 10:00 UTC`; this picks the readable one.
3. **“To take it now”** says to add the flag, instead of giving a whole command. A whole command would have to repeat the
   run's other flags, and without `--minimum-release-age` the flag is refused anyway. The JVM hint names a whole
   command because its flag needs no others.
4. **“Allowing” lines.** Each release admitted only because of `--skip-release-age-for` prints
   `Allowing <what> <new> before its minimum release age: --skip-release-age-for=<name>`, the wording of the JVM's
   `Allowing … before its minimum release age: --skip-jvm-release-age`. workspace.sh collects these lines with the held
   lines into the summary (**Other updates**), and keeps a run-wide list of the names that matched, for the “changed
   nothing” line.

## 4. `--skip-release-age-for`

1. **What it names: every kind the minimum age covers. This is broader than the owner's wording, “specific
   libraries”; see question 1.** It covers libraries and plugins, `gradle`, and container image keys. Every held line
   then carries its own way out. Without it, a young Gradle release could only be taken with `--minimum-release-age=0`,
   which drops the age for everything.
2. **Matching.** A name matches exactly, case-sensitive, with no wildcards: a library's `group:artifact`, a plugin's id,
   `gradle`, or an image key. Names are checked up front against the listed repos' catalogs (`module = "g:a"` and
   `id = "…"`, the only two forms any catalog uses today), swissknife's `container-versions.properties` and `gradle`.
   An unknown name is an error (section 1). A known name that no step held back in the run gets the “changed nothing”
   line in the summary, a warning rather than a failure, because by then the run has done its work.
3. **It lifts the age only.** The gate still admits only what the version selector (`PREFER_STABLE`) admits. Internal
   modules and the current version are decided as today. The container script still requires a valid digest and a
   matching tag filter. Gradle must still be a final, released, unbroken release whose checksum downloads. It doesn't
   touch JDK builds or Java images, which have `--skip-jvm-release-age`. For a named release the age is still looked up,
   so an old enough release gets no “Allowing” line and counts as “changed nothing”. A named release whose publication
   time is unknown is admitted, with an “Allowing” line: its age is the only thing the lookup decides.
4. **Several versions of one library.** Gradle asks the selector about candidate versions from highest down, until one
   is admitted, so each younger version above the adopted one gets a line (already the case today). A name admits the
   highest candidate the selector accepts.

## 5. Existing per-item overrides and holds

1. **There are none for non-JVM releases.** `policy/release-age-overrides.txt` holds only `image` (Java base image) and
   `jdk` lines. `policy/version-holds.txt` holds only `brew` and `jdk` lines. No catalog or build file pins a library,
   sets `versionSelector`, or sets `versionCatalog.minimumReleaseAge`. So nothing needs migrating, and both policy files
   stay JVM-only.
2. **The plugin's `versionCatalog.minimumReleaseAge` extension property: remove it (recommended).** No repo sets it, and
   the flag is now the one way to set the age. Keeping it would mean defining which one wins over the flag, for no
   user. `ReleaseAgeGate.DEFAULT_MINIMUM_AGE` goes too. `versionSelector` has no user either, but it isn't part of this
   change.
3. **No standing library overrides are added.** `--skip-release-age-for` is per run. If the owner later wants a
   standing exception for a library, it becomes a new line kind in `release-age-overrides.txt`, planned separately.

## 6. The JVM rule: same flag shape later?

1. **Option A:** replace `--skip-jvm-release-age` with `--minimum-jvm-release-age=<duration>`, defaulting to `7d`, where
   `=0` does what the skip does. It's one shape for both rules, and the JDK could then use `3d`.
2. **Option B (recommended):** keep `--skip-jvm-release-age` as it lands. The job it serves is “take the new JDK now”,
   which an on/off flag says best. Nobody has asked for a JVM age other than 7 days or none. The JVM rule also has a
   different default, for a reason (the JDK runs every build and service). Moving to A later is cheap: `release-age.sh`
   already parses durations and formats remaining time, so A is a parser call and a variable. The trigger is the first
   time the owner wants a JVM age other than 7 days or zero.

## 7. Files to change, order, tests

See the implementation brief below for the steps. In short:

| Repo | Files |
|---|---|
| gradle-plugins | `components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/update/ReleaseAgeGate.kt`, new `ReleaseAgePolicy.kt` beside it, `DependencyUpdateConvention.kt`; `build.gradle.kts` (own catalog update); `buildSrc/build.gradle.kts` (include the new file); tests `ReleaseAgeGateTests.kt`, new `ReleaseAgePolicyTests.kt`, `DependencyUpdateConventionTests.kt`; `scripts/update-gradle.sh`; `README.md` (lines 27 and 34) |
| workspace | `justfile`; `scripts/workspace.sh`; new `scripts/release-age.sh`; tests `scripts/test-workspace-guards.sh`, `scripts/test-update-summary.sh`, `scripts/test-update-gradle.sh`, new `scripts/test-release-age.sh`, new `scripts/test-update-container-versions.sh`; `README.md` (“Update Everything”, line 67 and the summary paragraph), `CONTEXT.md` (line 39 flags, line 134 plugin row, line 161 container images) |
| swissknife | `scripts/update-container-versions.sh`, `scripts/update-gradle.sh` |
| pillar, lattice, tools, examples, modulith-example, element-service-example, acme-schema-catalogue | `scripts/update-gradle.sh` (identical copy); README headings “published for at least seven days” in acme-schema-catalogue, examples, tools |
| facts | nothing: it isn't wired into the workspace flows, and `test-update-gradle.sh` already exempts its copy |

**How the copies stay in sync today.** The nine `update-gradle.sh` copies in the workspace flows (gradle-plugins,
acme-schema-catalogue, swissknife, pillar, lattice, tools, examples, modulith-example, element-service-example) are byte
for byte the same. `scripts/test-update-gradle.sh` compares each one with swissknife's (`cmp`), except facts', which
differs by the `build-warnings.sh keep` block. That's a test someone has to run, not a build check, so every copy must
change in the same session.

## 8. Risks, ranked

1. **From this change: a release is adopted the day it's published.** That's the supply-chain exposure the owner
   accepted. `--minimum-release-age=7d` restores today's protection per run.
2. **Already there, widened by this change: a shared version ref can split.** `kotlin` serves `kotlin-reflect` (on Maven
   Central) and the `org.jetbrains.kotlin.jvm` plugin marker (on the Plugin Portal), each with its own publication
   time. With an age set, one can be admitted and the other held, as today. With `--skip-release-age-for`, naming one
   member and not the other does the same on purpose. What version-catalog-update does with a ref whose entries
   resolve to different versions must be pinned by a test. Each held line names its own entry, so naming both is
   always possible.
3. **From this change: the flag parsing moves out of the JVM flag's justfile expression.** If the two land out of order,
   or the JVM tests aren't carried over, `--skip-jvm-release-age` could regress. The implementation lands after the
   JVM flag and keeps its test cases (as tests of `parse_update_flags`).
4. **From this change: the up-front name check reads catalogs with a regex.** A future entry in the `group = / name =`
   form would be refused as unknown. A test pins the two forms in use, and the error names the forms it reads.
5. **From this change: nine copies must change together.** `test-update-gradle.sh` catches a copy left behind, but only
   when it's run.
6. **From this change: a shell value reaches a directly run repo recipe.** That's deliberate, for checking one repo. The
   workspace flows are guarded by the justfile's exports.
7. **From this change: the remaining time is a few minutes stale** by the time the summary prints. The absolute UTC time
   beside it is exact.
8. **Already there: repeated lines.** A young Gradle release is listed once per repo (nine lines), and each young version
   of a library above the adopted one gets its own line. A later change could de-duplicate them.

## Implementation brief (for the agent implementing this right after the JVM flag lands)

**Goal you own:** the owner's request, word for word: “Keep the behaviour, but move it to a flag that allows a duration
argument (default to zero). Again, info new available versions within that duration at the end of the build, saying we
didn't upgrade, along with the remaining time. And provide a flag to update some specific libraries as part of the
build.” Build it as this note designs it. Challenge the design with evidence where the code disagrees with it. Report
unasked risks and opportunities, ranked. Fix what's clear.

**Principles that govern the work:**

1. Literal shell commands only: no `$(…)`, `${…}`, variables, assignments or loops in the commands you type. Use
   `command grep`, and chain steps with `&&`.
2. Verify once, at the end. Run the full checks after the last commit, and fix forward in a follow-up commit.
3. Each repo commits its own change, naming its paths (never `git commit -a` in the workspace repo, where the owner keeps
   uncommitted edits). Never push: the lead pushes.
4. Name things for what they represent, never their current value: no “seven”, and no list of today's image keys in
   docs or messages.
5. Scratch files go in a git-ignored `.scratch/` in the repo, never /tmp, and you remove them when done.
6. Never revert anyone else's edits.
7. No code in a doc that a reader doesn't need. Docs follow behaviour in the same commit.

**Prerequisite.** The JVM flag (`jvm-release-age-flag`) is on main. Start from its justfile, `jdk-version.sh` and tests.

**Steps, in order:**

1. **gradle-plugins** (`/Users/msollecito/coding/workspace/gradle-plugins`):
   1. New `ReleaseAgePolicy.kt` beside `ReleaseAgeGate.kt`:
      1. It holds the minimum age (a `Duration`, zero by default) and the skipped names (a set).
      2. `ReleaseAgePolicy.from(providers)` reads `WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS` (digits only, otherwise fail
         naming the variable) and `WORKSPACE_SKIP_RELEASE_AGE_FOR` (comma-separated, with blank entries failing).
      3. Add the file to `buildSrc/build.gradle.kts`'s include list.
   2. `ReleaseAgeGate.kt`:
      1. It takes the policy.
      2. Adoption order: the current version, then internal, then zero age (`Admitted.NoMinimumAge`, no lookup), then
         the lookup. Too recent or unknown becomes `Admitted.AgeSkipped` when the release's name is skipped (it reports
         the “Allowing” line), otherwise `Refused`.
      3. A release's name is `group:artifact`, or the plugin id when the module is `<group>.gradle.plugin`.
      4. The refusal texts and the remaining-time and UTC formats are exactly as in section 3; `reason` needs the
         current version, which `admits` already receives.
      5. Remove `DEFAULT_MINIMUM_AGE`.
   3. `DependencyUpdateConvention.kt`: remove the `minimumReleaseAge` extension property, and build the gate from the
      policy. Root `build.gradle.kts`: build the gate from the policy, with `isInternal = { false }` as today.
   4. Tests, in the existing style (assertk, `@Nested`, backtick names starting “attempting to…”):
      1. `ReleaseAgeGateTests`:
         1. At zero age, the gate admits without a lookup (use a publications stub that fails if called), and admits a
            release whose publication is unknown.
         2. A skipped name admits a young release and an unknown one, each reporting the “Allowing” line once. A skipped
            name on an old enough release reports nothing.
         3. A plugin marker's name is its id.
         4. The held line's exact text.
         5. The remaining time, rounded up at the smallest shown unit (cases `4d 20h 30m` → `4d 21h`, `23h 59m 30s` →
            `1d`, `30s` → `1m`).
      2. New `ReleaseAgePolicyTests` (absent → zero and none, `604800` → 7 days, `7d` fails, names split with the blank
         entry failing).
      3. `DependencyUpdateConventionTests`: applying the convention with no variable means no minimum age.
   5. Copy the new `update-gradle.sh` (step 2.3) into `scripts/`, and update `README.md` (lines 27 and 34) and
      `CHANGELOG`/`IMPROVEMENTS.md` if they record plugin behaviour.
2. **workspace** (`/Users/msollecito/coding/workspace`):
   1. New `scripts/release-age.sh`:
      1. `release_age_seconds_of <text>` (the grammar in section 1; fails otherwise).
      2. `release_age_text <seconds>` and `release_age_remaining_text <seconds>` (section 3's formatter, rounding up).
      3. `release_age_utc_time <epoch>` (GNU and BSD `date`, as the scripts do today).
      4. `release_age_skipped_for <name>` (exact match in `WORKSPACE_SKIP_RELEASE_AGE_FOR`).
      5. `release_age_hint <name>` and `release_age_allowing_line <what> <name>`.
   2. `scripts/workspace.sh`:
      1. A new `update` command: `parse_update_flags` (every rule and error in section 1, the JVM flag included), the
         up-front name check against the listed repos' catalogs and `container-versions.properties`, always
         assigning and exporting the three variables, then the same pipeline as `execute` with
         `update build|rebuild publish license-audit-compact cleanup`.
      2. `held_release_lines` also collects `Allowing … --skip-release-age-for=<name>` lines, and appends each matched
         name to a run-wide file, created beside the other pipeline summary files and removed by `cleanup`.
      3. Before `print_summary_box "UPDATE SUMMARY"`, add the “changed nothing” line under `workspace` for each
         unmatched name.
   3. `justfile`: the recipe in section 1 (`[positional-arguments]`), with export guards for
      `WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS` and `WORKSPACE_SKIP_RELEASE_AGE_FOR` beside the JVM one, and the flags
      comment updated. Update swissknife's `scripts/update-gradle.sh` as the master copy:
      1. It reads the two variables, defaulting to `0` and empty.
      2. It sources `../scripts/release-age.sh` when present, and fails when the age is positive and the helper is
         missing.
      3. At zero it skips the `Last-Modified` lookup and takes the highest final release.
      4. A skipped `gradle` takes a young or unknown-age release with the “Allowing” line.
      5. Held lines are as in section 3.
   4. Tests, in each file's existing style (bash, `fail`, sandboxes, PATH shims):
      1. `test-workspace-guards.sh`: replace the JVM flag's `--dry-run` cases with cases of `parse_update_flags`
         (sourced with `sed -n`), one per rule in section 1, the JVM cases carried over. The environment-leak case stays
         for all three variables.
      2. `test-update-summary.sh`: the new held line kinds land under **Held back**, an “Allowing” line under
         **Other updates**, and a “changed nothing” line under `workspace`.
      3. `test-update-gradle.sh`:
         1. At zero a young release is adopted, and so is one with an unreadable `Last-Modified`, which is held back at
            `604800` with the new line.
         2. `--skip-release-age-for=gradle` adopts it with the “Allowing” line.
         3. The copy-comparison check is unchanged.
      4. New `test-release-age.sh`: the grammar, the formatter and the matcher.
      5. New `test-update-container-versions.sh`:
         1. It runs a sandboxed swissknife layout (the properties file plus a Kotlin file per image) with a `curl` shim
            serving Docker Hub JSON.
         2. At zero a young tag is adopted and a new digest is refreshed at once.
         3. At `604800` the tag is held with the new line.
         4. A skipped key adopts it with the “Allowing” line.
   5. `README.md` and `CONTEXT.md`: the flags, the default, the held and “Allowing” lines, and that JDK builds and Java
      images keep their own rule and flag.
3. **swissknife** (`/Users/msollecito/coding/workspace/swissknife`): `scripts/update-container-versions.sh`:
   1. It reads the two variables and sources the helper.
   2. At zero, `is_old_enough` is true for any push time, including an unknown one, so a new digest of the current tag
      is refreshed at once.
   3. A skipped key admits its young tag or digest with the “Allowing” line.
   4. Held lines are as in section 3, with the current version or digest.

   Also commit the master `scripts/update-gradle.sh`.
4. **pillar, lattice, tools, examples, modulith-example, element-service-example, acme-schema-catalogue**: copy
   swissknife's `scripts/update-gradle.sh` byte for byte. Fix the README headings that say “published for at least
   seven days” (acme-schema-catalogue, examples, tools).
5. **Verify once:**
   1. Run `bash scripts/test-workspace-guards.sh`, `test-update-summary.sh`, `test-update-gradle.sh`,
      `test-release-age.sh`, `test-update-container-versions.sh`, `test-base-image-digests.sh`, `test-jdk-version.sh`
      and `test-ensure-workspace-requirements.sh` from the workspace.
   2. Run `./gradlew build` in gradle-plugins.
   3. Then hand the lead this end-to-end check, to run in a heavy slot: `just update-workspace --minimum-release-age=7d`
      should hold what today's rule holds (compare its **Held back** with the last run's, with the new text), and a
      plain `just update-workspace` should hold nothing non-JVM.
   4. The gradle-plugins change needs no manual publication. The run's publish step publishes the next plugin version
      first, and each later repo's `update-internal-dependencies` adopts it in the same run, before its
      `versionCatalogUpdate`.

**Landing order:** gradle-plugins, then workspace, then swissknife, then the other repos, as a stack pushed together.
Don't run a workspace update between them, because a copy of `update-gradle.sh` that sources a helper not yet on main
would fail with a positive age.

**Report:** per repo, the commit hash, its paths, the test results, and ranked findings, including what
version-catalog-update does with a split shared ref (risk 2).

## Questions for the owner (each with my recommendation)

1. **“Update some specific libraries”: libraries only, or every kind the age covers?** I recommend every kind
   (libraries, plugins, `gradle`, container image keys), with one name per held line, so every held line has its own
   way out.
2. **`--skip-release-age-for` without `--minimum-release-age`: refuse, or accept and ignore?** I recommend refusing at the
   start: with no age nothing is held, so the command shows a misunderstanding.
3. **“At the end of the build”: is the Held back section of the update summary enough?** That section prints after every
   repo has built, but before the build and warnings summaries. I recommend keeping it there, one place for everything
   held. The alternative is to repeat the held lines as the very last thing printed.
4. **A name that exists but held nothing back: warn or fail?** I recommend warning in the summary, because by then the run
   has done its work. An unknown name fails at the start.
5. **The JVM rule: same duration shape later?** I recommend keeping `--skip-jvm-release-age` as it is (section 6, option
   B) until someone needs a JVM age other than 7 days or zero.
