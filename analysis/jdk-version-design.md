# One JDK version for the whole workspace, moved forward by the update

> **In short.** Every repo already carries Gradle's own `gradle/gradle-daemon-jvm.properties`, byte-identical across
> repos. I'd make its `toolchainVersion` **the JDK version**. The conventions read it for the compile toolchain, the
> Kotlin JVM target and the test JVMs. The daemon already runs on it. Each service's base image must name the same
> major. So a JDK bump changes one line per repo, Gradle writes that line, and no plugin release is needed.
>
> **Which major the update picks.** It never goes past the newest Java version that the Gradle distribution's own
> compatibility table lists. That table ships in the distribution, so the update can read it. March 2027 therefore
> passes quietly: 28 is held, with no failed builds, until a Gradle release that lists 28 is adopted.
>
> **How a repo moves.** Each repo takes the new daemon file before its own update step. Its update and build then run
> on the new major, so it can load gradle-plugins as just republished on that major.
>
> **What happens when a bump fails.** The update puts back only the files the JDK move itself wrote, from backups kept
> in the run-state folder. It never overwrites a file someone has changed since.
>
> **Where the JDKs come from.** The workspace installs them itself, from Adoptium, verified with Adoptium's GPG
> signatures against a pinned key. Homebrew can't hold JDK 27: there is no `temurin@27` cask, and upgrading the
> `temurin` cask to 28 uninstalls 27.
>
> Written 31 December 2026, 10:34 GMT, and revised after two review rounds. Design only: nothing here is built or
> changed yet.

## What I ask of you

1. **Following non-LTS releases has a cost you should see once.** Non-LTS Temurin images stop being rebuilt soon after
   the next major ships. `26-jre-ubi10-minimal` was last pushed on 23 October 2026 and `24-jre` on 17 September 2025.
   When Gradle is slow to list a new major, the workspace stays on a JDK and image that get no fixes, for weeks.
   Meanwhile the security scan can start failing on base-OS CVEs whose only fix is the major Gradle doesn't list yet.
   The reviewer's “images on 25” would have avoided this. I've designed what you asked; confirm that you accept this
   cost.

Everything else below is decided. I'll take it as approved unless you object. One decision was taken with you already:
the move to 27 waits until a JDK 27 image digest is seven days old. The newest one was pushed on 28 December at 23:18
UTC, so the earliest date is 4 January 2027, 23:18 UTC. No override.

## Why the JDK version lives in the daemon file

| Option | Copies of the JDK version | How a bump works | Main weakness |
|---|---|---|---|
| A constant in gradle-plugins, bumped by the script, then a plugin release | 1 constant, plus a daemon file per repo, plus the image pins | Bash edits Kotlin source, gradle-plugins republishes, consumers pick it up | The daemon files still drift on their own. A trial on a consumer needs a release first |
| A Gradle property per repo (`jdkVersion=…`) | 2 per repo, plus the image pins | The script writes both | Two copies inside every repo, which can disagree |
| A file in the workspace repo | 1 | The script writes one file | A clone of one repo no longer builds on its own; the repos are separate public GitHub repos |
| **The daemon file each repo already has (chosen)** | **1 per repo, in Gradle's format, byte-identical across repos, plus the image pins, which are checked against it** | **Gradle writes it once (`updateDaemonJvm`); the script copies it to each repo** | The plugin reads a file Gradle generates. A missing file stops the build with a message naming it |

The daemon file has to exist anyway, because the owner wants the daemon on the JDK version too. Reading the other uses
from it removes every other copy. I checked the facts this rests on:

1. Every repo's daemon file is byte-identical today (same MD5 across gradle-plugins, pillar, modulith-example, tools
   and facts).
2. Test tasks already run on the toolchain's launcher: nothing in gradle-plugins sets `javaLauncher`.
3. `sollecitom.kotlin-jvm-conventions` (`BackendSkeletonKotlinJvmConventions`) is a published plugin id that no repo
   applies. It stays, and reads the same JDK version, so no second copy remains.
4. A service image runs the libraries' bytecode, and a 25 JRE can't load classes compiled for 27. That's why the images
   move in the same run as everything else.

## Which repos count: the pipeline's module list

The installer, the uniformity check and the bump all use the same module list: the one the justfile passes to
`workspace.sh`, which `workspace.sh` hands on to `ensure-workspace-requirements.sh`. That replaces today's glob over
`*/gradle/gradle-daemon-jvm.properties` (`scripts/ensure-workspace-requirements.sh:109`).

**`facts` is not in that list.** It's unwired from the workspace flows, and still on Gradle 9.9.3 and daemon 25. So:

1. the update never moves it;
2. the uniformity check ignores it;
3. the installer installs nothing for it.

Building it by hand needs a JDK 25; the existing `temurin@25` cask provides one for as long as you keep it. If `facts`
is wired back in, it joins the list, and the uniformity check forces it onto the JDK version.

## How the update moves the JDK version

The update moves the JDK version during `just update-workspace`, never in `build-workspace` or `pull-workspace`.

### 1. Pick a candidate, once per run

The current version is what every listed repo's daemon file names; repos that disagree stop the run, naming each repo
and its version. The candidate is the highest major that meets all of these:

1. **Adoptium has it.** Adoptium lists it in `api.adoptium.net/v3/info/available_releases` (`available_releases`;
   that endpoint carries no dates).
2. **Gradle lists it.** It's no higher than **Gradle's cap**:
   1. Take the lowest Gradle version among the listed repos' wrappers.
   2. Read the “Java Compatibility” table in that version's distribution, at
      `<Gradle user home>/wrapper/dists/gradle-<v>-all/<hash>/gradle-<v>/docs/userguide/compatibility.md`. The repos
      use the `-all` distribution.
   3. Count only the rows whose third column reads “X and after”, with X no later than that distribution's own
      version.
   4. The cap is the highest Java version among those rows. In 9.9.4 that's the row “27 | 9.8.0 | 9.8.0 and after”,
      at line 51.

   The table lists only versions Gradle has tested “without any warnings”, so it's a cautious cap.
3. **It's newer than the current version.**
4. **It's old enough.** Its first GA build was published at least seven days ago. That's the first entry of
   `/v3/assets/feature_releases/<major>/ga?os=mac&architecture=<arch>&image_type=jdk&vendor=eclipse&sort_order=ASC`,
   field `binaries[0].updated_at`. For 27 that is 2026-09-22T15:23:45Z; I checked the field and the ordering.
5. **It isn't held.** No unexpired `jdk <major> <until> <reason>` line names it in `policy/version-holds.txt` (a new
   kind beside `brew`).
6. **Every service can pin an image for it.** Each service repo has a digest of `<major>-<variant>` it may pin, using
   the existing `adoptable_image_reference`. Today, when no such digest exists, that function quietly returns the
   reference already pinned. The candidate check has to treat that as “no digest”. Checking this on every run starts
   the seven-day clock on the candidate's digests early.

**When the cap can't be read, the candidate is held.** That covers a missing distribution or a table in which no row
qualifies. The candidate is never adopted without the cap. Each failed condition gives a line like “Holding back JDK
28: Gradle 9.9.4 lists Java up to 27 for running Gradle”, which shows under **Held back** in the update summary.

**Why cap by the table.** Gradle doesn't refuse a newer JDK when it starts. Its `SupportedJavaVersions` carries only
minimums, and `updateDaemonJvm` refuses only versions below 8 (`DaemonJvmPropertiesModifier.java:80`). So a daemon
that Gradle doesn't support fails somewhere later in the build, or not at all. The cap keeps that case from ever
starting a bump. It also guarantees that every listed repo's Gradle runs on the candidate, which is what lets each
repo move before its own update step. Any Gradle the run upgrades to is newer, so it supports the candidate too. The
fallback stays for the failures nothing can predict.

### 2. Prepare

1. Install the candidate JDK beside the current one (see “Where the JDKs come from”, further on).
2. Run `./gradlew updateDaemonJvm --jvm-version=<candidate> --jvm-vendor=adoptium` once, in the first repo, on the
   current daemon.
3. Keep the file this writes under `.workspace-run-state/jdk-move/`, in the workspace root (the folder is already
   git-ignored), and put that repo's own file back.

### 3. Move each repo before its update step

A consumer's update step loads gradle-plugins from Maven Local at the version its internal catalog update just bumped
to (`update-all` runs `update-internal-dependencies`, then `versionCatalogUpdate`). Once gradle-plugins is republished
on the candidate, its module metadata asks for a daemon on the candidate. So a repo still on the old daemon couldn't
even run its update. Each repo therefore moves first. Per repo, the steps are:

1. **Back up and move.** Back up the repo's daemon file (see step 4), then copy in the candidate file.
2. **Pick the image (services).** `prepare_base_image_policy` targets the candidate major, and backs up the image pin
   before writing it.
3. **Run `update`** (`update-all`: internal catalog bump, `versionCatalogUpdate`, wrapper update), on the candidate
   daemon.
4. **Run `build` or `rebuild`** (`update-internal-catalog-versions.sh`, `./gradlew build`, and for services
   `verify-service-images.sh`), on the candidate. `.trivyignore` is backed up before
   `remove_stale_accepted_vulnerabilities` edits it.
5. **Run `publish`, the licence audit and `cleanup`** as today.

**Other flows never move a repo.** A pipeline without both `update` and `build`/`rebuild` leaves every repo where it
is. That covers `build-workspace`, `pull-workspace`, `update-internal`, and an `update` run without a build. These
flows only ever see repos on one major, because a move either completes or is put back.

### 4. Backups of what the move writes

The move writes three kinds of file, and backs up only those:

1. each listed repo's daemon file;
2. each service's `dockerBaseImageParam` line in `gradle.properties`;
3. `.trivyignore`, when the run edits it.

Each backup is one entry under `.workspace-run-state/jdk-move/<repo>/`. It holds the file's original content and the
SHA-256 of the content the run is about to write. An entry is written to a temporary name and renamed into place
before the file itself changes, so an entry is always complete, or absent. This extends what `restore_base_image_files`
already does for the image pin: it puts the pin back only when the file still holds the pin the run wrote.

**The restore never overwrites someone else's change.** For each entry:

1. if the file still holds what the run wrote, the original goes back;
2. if it already holds the original, there's nothing to do;
3. otherwise the file is left alone and reported as “gradle.properties in modulith-example changed since the update
   wrote it; left as is”.

The update touches nothing else in these repos. Uncommitted edits elsewhere are never at risk.

### 5. A failure puts every repo back on the old major

If a build fails while a candidate is in flight, the update:

1. restores every entry, as just described;
2. reports “Holding back JDK 28: the build failed on it in pillar (…); every repo stays on JDK 27; to stop retrying
   until a date, add `jdk 28 YYYY-MM-DD reason` to policy/version-holds.txt”;
3. resets the summaries and runs the module loop again from the first repo, with the candidate off.

Everything else the failed attempt changed stays, and the rerun redoes it on the old major: dependency updates,
catalogs, `currentVersion` and `publication-state.properties`. Each producer's artifacts now differ from its tracked
state (they were built for the candidate), so `publish-if-changed.sh` publishes the next version, for the old major.
Each consumer's internal catalog update takes that version before its `versionCatalogUpdate` runs. The candidate's
jars stay unused in Maven Local until cleanup.

A second failure exits as builds do today. `on_exit` restores the entries whenever a candidate is in flight, so a
failed update step, publish or licence audit, or Ctrl-C, leaves nothing mixed.

### 6. After a hard kill

A hard kill leaves complete entries in `.workspace-run-state/jdk-move/`. While any entry exists, or while listed repos'
daemon files differ, `check` (and so every build and pull) refuses. The message is: “An interrupted JDK move left the
repos on different JDK versions (gradle-plugins 28, pillar 27). Run `just update-workspace`: it first puts back what
the move wrote, then carries on.” The next update restores the entries before anything else, reporting each restored
or left-alone file.

### 7. Commit

Once the last repo's build passes, the entries are deleted, and each repo's summary shows “JDK: 25 → 27”. The
`cleanup` step removes the workspace's JDK installs that no listed repo names any more.

## Where the JDKs come from

**What I found.**

1. Homebrew has Temurin casks for LTS releases and a few old majors (`temurin@8, 11, 17, 19, 20, 21, 25`), and none
   for 26 or 27. JDK 27 is here only through the unversioned `temurin` cask.
2. That cask's install receipt uninstalls `pkgutil net.temurin.27.jdk`
   (`/opt/homebrew/Caskroom/temurin/.metadata/INSTALL_RECEIPT.json`), so upgrading the cask to 28 removes JDK 27.
3. `ensure_temurin` runs that upgrade at the start of every `update` and `install`.
4. Today `daemon_jdk_casks` would ask for a `temurin@27` cask that doesn't exist.

**Decision: the workspace installs the JDK version itself, from Adoptium, verified by signature.** For each major it
needs (the current one, plus a candidate during a bump), it does this:

1. Take the newest build from the assets endpoint above (`sort_order=DESC`) whose `binaries[0].updated_at` is at least
   seven days old.
2. Download the tarball from `package.link` and the signature from `package.signature_link`. Both are GitHub release
   assets; I checked that both links exist for 27.0.1.1+4.
3. Verify the signature with `gpg`, against a keyring holding only Adoptium's signing key, kept in
   `.workspace-run-state/`. The key's fingerprint is pinned in `policy/`. The owner's own keyring is never touched.
4. Unpack into a temporary directory on the same filesystem, refusing tar entries that are absolute or contain `..`,
   then move it atomically to `~/Library/Java/JavaVirtualMachines/temurin-<release>.jdk`. `release_name` must match
   `^jdk-[0-9][0-9.+]*$` before it's used in a path.
5. Leave a marker naming the release and the key that verified it. `check` requires a marked install of the JDK
   version.

**Why signatures, not the API's checksum.** The API's checksum most likely comes from the same GitHub release as the
download, so it isn't an independent check. A signature checked against a key pinned in the workspace is.
`gnupg` joins the workspace's Homebrew formulae. **Unverified:** the fingerprint to pin. The implementer takes it
from Adoptium's verification docs and confirms it on a known release before pinning it.

**Changed in the fix round: optional checksum pins.** `policy/jdk-build-checksums.txt` may pin a build's SHA-256, taken from
a source other than the download (the build this move installs is pinned, cross-checked against homebrew-cask), and a pinned
build must match it. The pin stays optional: requiring one for every build would stop the update moving to new builds on its
own, which the owner asked for. The trade-off: a build without a pin relies on the signature alone while the key's status is
unknown.

**Seven days applies to new majors and patch releases alike.** Change H sets a seven-day minimum release age for
every image or library release the update scripts adopt. A JDK build is such a release, so the same age applies.

**The rule for which installs count stays as it is today.** The JDKs the workspace needs are installed from a checked
source (this signed install, or a Homebrew cask, which Homebrew checks against its SHA-256), and Gradle's own
auto-download stays off. **Changed in the fix round:** every Gradle and licence-runner process the workspace scripts start
runs with `JAVA_HOME` set to the workspace's verified install of the repo's JDK version, and with Gradle's detection of other
JDKs off (`org.gradle.java.installations.auto-detect=false`, through `GRADLE_OPTS` for the client's daemon choice and a Gradle
property in the environment for toolchains), so the workspace flows never pick another JDK of the same major, nor one Gradle
provisioned earlier. Gradle hands a build to any idle daemon whose JDK meets the daemon file's criteria, whichever install it
runs on, so the same `GRADLE_OPTS` also gives the workspace's processes a daemon registry of their own
(`org.gradle.daemon.registry.base=<workspace>/.workspace-run-state/gradle-daemons`): only daemons they started, on verified
installs, are found there, never one an IDE or a hand-run `./gradlew` started. **What's still open:** Gradle run by hand, or
by an IDE, outside the workspace flows still detects any JDK and uses its usual daemons.

**The existing casks.**

1. The workspace stops installing and upgrading `temurin@<major>` casks; `daemon_jdk_casks` and `ensure_daemon_jdks`
   go.
2. It uninstalls nothing. `temurin@25`, which builds `facts`, and `temurin@17`, which no repo names, stay until you
   remove them.
3. `ensure_temurin`, your shell's `temurin` cask, stays as it is. Builds in the workspace flows don't depend on it: they run
   on the verified install, with detection of other JDKs off (see above). **Known gap:** its patch
   releases still skip the seven-day release age, because the shell's Java is yours and stays out of this design.

**`JAVA_HOME`.** The workspace never changes your shell. In the shell I ran in, `JAVA_HOME` points at
`temurin-25.jdk`. Scripts set `JAVA_HOME` only for the processes that need a particular JDK (see the licence runner
in “Runtime differences on 27”, further on).

**A cheaper alternative I rejected.** Keep Homebrew and copy the old bundle aside before the cask crosses a major. Fresh
installs would still fail in the gap, and every check would have to know about the copy.

## What happens to `dockerBaseImageMajor`

It goes away. The image's major is the repo's JDK version, so a separate setting could only disagree with it.

1. `prepare_base_image_policy` targets `<JDK version>-<variant>`, with today's digest rules: pinning by age, overrides,
   and never moving back.
2. The follow-latest branch, the per-module image fallback and the “Java image pinned” event go away.
3. A leftover `dockerBaseImageMajor` stops the update with “removed: the image follows the JDK version in
   gradle/gradle-daemon-jvm.properties”.
4. `verify-service-images.sh` refuses a pin whose tag major isn't the repo's JDK version, naming both. It's the only
   path that builds images, and the last place the tag is visible.
5. The services' `build.gradle.kts:17` fallback to `"eclipse-temurin:25-jre-noble"` goes; a missing
   `dockerBaseImageParam` stops the build.

## Runtime differences on 27

I checked these on the installed `temurin-27.jdk` (27.0.1.1+4) against `temurin-25.jdk` (25.0.2).

| Difference | 25 | 27 | Effect here |
|---|---|---|---|
| Compact object headers | off by default | **on by default** | Services already set it, so no change there. Test JVMs and daemons use less memory; benchmark numbers aren't comparable across the bump |
| Default GC | G1 (ergonomic) | G1 (ergonomic) | No change. Services set ZGC, test JVMs `-XX:+UseSerialGC`, daemons ZGC |
| `--sun-misc-unsafe-memory-access` | default `warn` | default `warn` | No change |
| `--illegal-final-field-mutation` | not present | default `warn` | New warnings, not failures. Watch the first run's logs |
| `--illegal-native-access` | default `warn` | default `warn` | No change. `ALL-UNNAMED` is enabled in both argument lists |

What the build does on 27:

1. **The gradle-plugins jars come out as Java 26 bytecode.** This follows from Gradle's embedded Kotlin, and is
   harmless:
   1. `kotlin-dsl` uses KGP 2.4.21 (a dependency of `gradle-kotlin-dsl-plugins` 6.7.13), never sets `jvmTarget`, and
      lowers JVM-target validation to a warning (`KotlinDslCompilerPlugins.kt`).
   2. With no toolchain configured, KGP takes the daemon's JVM. When Kotlin has no target for that version, it falls
      back to its newest, `JVM_26`, with the warning “Kotlin does not yet support 27 JDK target”
      (`DefaultKotlinJavaToolchain.kt:234-243`).
   3. Gradle 9.9.4 lists 27 for running Gradle, so the daemon itself is supported.

   The published module metadata takes `org.gradle.jvm.version` from the daemon (25 in `base-1.0.72.module` today),
   so consumers need a daemon on the candidate to load the republished plugin. That's why each repo moves before its
   update step (step 3 above). Expect two warnings in gradle-plugins' build log.
2. **The licence-audit runner runs on `JAVA_HOME`.** It runs in `workspace.sh` `run_module_license_audit` and in
   `scripts/run-license-audit.sh`. Once `tools` is compiled for 27, it can't start on 25. Both sites set `JAVA_HOME`
   to `/usr/libexec/java_home -v <tools' JDK version>`, for that process only. These two are the only places the
   workspace runs a JVM outside Gradle.

The only bytecode reader in the catalogs is `classgraph` 6.0.4 (swissknife). There's no ByteBuddy, MockK, Mockito,
ArchUnit or JaCoCo.

## Rollout

Every repo gets one landing build at the end: the update run itself.

1. **gradle-plugins, with no change in behaviour.**
   1. A new `JdkVersion` in `components/kotlin-jvm` reads `toolchainVersion` from
      `layout.settingsDirectory.file("gradle/gradle-daemon-jvm.properties")` through `providers.fileContents`, so the
      configuration cache tracks it.
   2. A missing file, or a file without the key, stops the build with a message naming the file and the
      `updateDaemonJvm` command. A malformed value never reaches the plugin: Gradle refuses it first
      (`DaemonJvmPropertiesAccessor.java:49`).
   3. `Plugins.JavaPlugin.configure` takes the version as a parameter.
   4. `KotlinTaskConventions` sets `jvmTarget` from it. A target the Kotlin version doesn't know stops the build,
      naming both.
   5. `BackendSkeletonKotlinJvmConventions` reads the same version.
   6. Both `UpdateSummaryTask`s report the daemon file as “JDK: M → N” and hide the `toolchainUrl.*` keys. They drop
      the `Plugins.kt` and `KotlinTaskConventions.kt` regex cases and the `dockerBaseImageMajor` suppression.

   Check: gradle-plugins `build` on the daemon at 25 gives toolchain 25 as before. Review: two reviewers, because the
   plugin ids are a published API. Lands through the normal run; consumers stay on 25.
2. **Workspace scripts and docs.**
   1. The module list is passed to the requirements script.
   2. The signed Adoptium installer.
   3. The candidate, with Gradle's cap.
   4. The move before each repo's update step, the backups and their careful restore, the fallback, the recovery
      after a kill, and the refusal of mixed majors.
   5. The `jdk` hold kind.
   6. The image follows the JDK version, with the check in `verify-service-images.sh`.
   7. `JAVA_HOME` for the licence runner.
   8. `dockerBaseImageMajor` and the services' default image go.
   9. Docs: `/Users/msollecito/coding/workspace/README.md` lines 15, 23, 25–26 and 66; `CONTEXT.md` lines 57 and 163;
      the “Java 25 (neither below nor above)” lines in the gradle-plugins and acme-schema-catalogue READMEs;
      `tools/README.md:7`; and `/Users/msollecito/coding/workspace/examples/README.md:7`, which says 25 and that
      Gradle downloads a missing JDK, though downloads are off. Each says “the JDK version in
      `gradle/gradle-daemon-jvm.properties`”. `/Users/msollecito/coding/workspace/analysis` is left alone.

   Check: every `scripts/test-*.sh` once, at the end of the batch. Review: one reviewer. It also gets the
   hostile-input pass, because the installer decodes Adoptium JSON, signatures and a tarball, and the cap reads a
   Markdown table. It also gets the new-rule pass, for what the refusals block: the uniformity refusal, the
   mixed-major refusal and the leftover `dockerBaseImageMajor`.
3. **`just update-workspace` on or after 4 January 2027, 23:18 UTC.** This run is the mechanism's first real
   candidate: Adoptium lists 27, Gradle 9.9.4 lists 27, and its first GA is long past seven days. Each repo moves to
   27 before its update step. Its daemon, toolchain, Kotlin target and tests all go from 25 to 27, and both services
   are pinned to `27-jre-ubi10-minimal@…`. Then `jibDockerBuild`, `containerBasedServiceTest` and `securityScan` run
   on the new image. A new finding on the 27 image triggers the fallback, and the summary names it.
4. **Land:** one commit per repo, naming its paths. Push each by its hash. `cleanup` removes the workspace's JDK 25
   install once no listed repo names it; the `temurin@25` cask stays for `facts`.

## March 2027, when Temurin 28 arrives

1. Adoptium lists 28 around mid-March. Gradle 9.9.4's table stops at 27, so every update reports “Holding back JDK 28:
   Gradle 9.9.4 lists Java up to 27 for running Gradle”. No bump is attempted and no build fails.
2. When Homebrew's `temurin` cask moves to 28, it uninstalls Homebrew's 27. The workspace's signed 27 stays, so builds
   don't notice.
3. Once a Gradle release whose table lists 28 has passed its own seven days, one update adopts that wrapper in every
   listed repo. The next update reads the new cap from the lowest version among them. If 28's first GA is at least
   seven days old and each service has a 28 digest it may pin, that run moves every repo to 28, with the fallback if
   anything else fails.
4. If that Gradle's embedded Kotlin has no JVM 28 target, the gradle-plugins jars fall back to its newest target, as
   they do on 27.
5. **What's left.** The table means Gradle tested that version, not that our build passes on it. A plugin such as Jib
   can still break on a new major. The fallback handles that.

## Ranked risks and opportunities

### Risks

1. **High: Homebrew can't hold a non-LTS JDK.** It's handled by the signed Adoptium installer. Without it, the first
   update after 28's cask lands breaks every build.
2. **Medium–high: unpatched JDK and image while Gradle lags** (the question to you). Expect the scan to need
   `.trivyignore` entries for a few weeks each spring and autumn.
3. **Medium: an image digest must be seven days old before a major can move.** The candidate check records digests
   early, so the clock is already running.
4. **Medium: a failed bump costs up to one extra run on each update** until it's held. The cap removes the common case,
   a JDK that Gradle doesn't support.
5. **Medium: the Adoptium signing key is a new trust root to maintain.** If Adoptium rotates it, the installer stops
   with a clear message until the pinned fingerprint is updated.
6. **Low: a restore can leave a file alone because it changed since the run wrote it.** The check then keeps refusing
   until you resolve that file by hand. That's the price of never overwriting your edits.
7. **Low: the cap parses a Markdown table.** If its format changes, no row qualifies, so the cap holds the candidate
   and says why.
8. **Low: the gradle-plugins jars are Java 26 bytecode on a 27 daemon,** with two warnings in that build's log.
9. **Low: compact headers in test JVMs and daemons.** Benchmark baselines from before the bump aren't comparable.
10. **Low: final-field mutation warnings** in logs; not failures on 27.

### Opportunities

1. JDK builds the workspace installs gain the seven-day release age that change H asks for.
2. Because the cap comes from Gradle's own table, the JDK version can never get ahead of Gradle, and no further policy
   is needed for that.
3. The root build of gradle-plugins keeps its own copy of `UpdateSummaryTask`. It could share the convention's
   through `buildSrc`, as `ReleaseAgeGate` already does. This is low priority.

## Tests

### Workspace scripts (stubbed `brew`, `curl`, `gpg`, `just`, `gradlew` and `docker`)

1. `test-ensure-workspace-requirements.sh`, rewritten for the installer:
   1. it installs the listed repos' JDK version;
   2. a bad signature installs nothing and names the file;
   3. a build younger than seven days is held and the previous patch is kept;
   4. listed repos naming different versions are refused, naming each;
   5. an unlisted repo (`facts`) is neither checked nor installed for;
   6. an unsupported vendor is refused;
   7. `check` names a missing install and the command that fixes it;
   8. tar entries escaping the target and a malformed `release_name` are refused;
   9. `install` installs after cloning.
2. A new `test-jdk-version.sh`, for the candidate:
   1. it's the highest Adoptium major within Gradle's cap;
   2. each of these gives its “Holding back JDK …” line: a major above the cap, one too young, one held, a service
      with no digest it may pin, and a cap that can't be read (missing distribution, or no qualifying row);
   3. the cap parser gets a literal copy of the 9.9.4 table and gives 27;
   4. a row reading “X and after” with X later than the distribution's own version doesn't count, and nor does a
      “… to 8.14.x” row;
   5. with repos on different Gradle versions, the cap comes from the lowest one's table;
   6. a malformed `jdk` hold fails the run, and an expired one is reported.
3. The move, the fallback and the recovery, with stubbed recipes:
   1. each repo's daemon file moves before its update step;
   2. a consumer's update runs with the candidate daemon file in place;
   3. a run without both `update` and a build moves nothing;
   4. a failure in the second repo restores every daemon file, the image pins and a `.trivyignore` entry deleted in
      the run;
   5. a file someone changed since the run wrote it is left alone and reported;
   6. an unrelated uncommitted edit in a repo survives the restore untouched;
   7. the rerun passes on the old major;
   8. a second failure exits non-zero with the entries restored;
   9. a failed update step, publish or licence audit with a candidate in flight restores through `on_exit`;
   10. a half-written entry (a temporary file left without its rename) is ignored;
   11. after a simulated kill, `check` refuses with the recovery message, and the next update restores and reports.
4. `test-base-image-digests.sh`: the target tag follows the JDK version; a candidate tag with no digest it may pin
   counts as not adoptable; a leftover `dockerBaseImageMajor` is refused.
5. A new `test-verify-service-images.sh`: a pin whose tag major differs from the JDK version is refused, naming both;
   a matching pin passes.
6. `test-update-summary.sh`: JDK hold lines go under **Held back**, and “JDK: 25 → 27” under **Other updates**. The
   “Java image fallback” fixture goes.
7. `test-workspace-guards.sh`: drop the image fallback cases; `restore_base_image_files` keeps its “only what the run
   wrote” behaviour.

### gradle-plugins (TestKit)

8. The toolchain, the main and test Kotlin targets, and the test launcher come from the daemon file. The fixture's
   file names a version different from the plugin's own, to prove it's read. The same holds for
   `sollecitom.kotlin-jvm-conventions`.
9. A missing daemon file is refused, with the file named.
10. A major the Kotlin version doesn't know is refused, naming both.
11. Changing the daemon file discards the configuration-cache entry.
12. The fixtures in `KotlinTaskConventionsTests` and `JibDockerBuildConventionTests` write a daemon file, through one
    shared helper.
13. Daemon file changes in the update summary give “JDK: M → N”, with no `toolchainUrl.*` lines.

## Appendix: hard-coded copies today

| Where | What |
|---|---|
| `/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/Plugins.kt:18` | `JavaVersion.VERSION_25` toolchain |
| `/Users/msollecito/coding/workspace/gradle-plugins/components/kotlin-jvm/src/main/kotlin/sollecitom/plugins/conventions/task/kotlin/KotlinTaskConventions.kt:69` | `JvmTarget.JVM_25` |
| `/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/BackendSkeletonKotlinJvmConventions.kt:38` | `JavaLanguageVersion.of(25)` |
| `*/gradle/gradle-daemon-jvm.properties` (10 repos, facts included) | `toolchainVersion=25`, identical files |
| `modulith-example` and `element-service-example` `gradle.properties` | `dockerBaseImageMajor=25`, and a pin on `25-jre-ubi10-minimal` |
| `modulith-example` and `element-service-example` `build.gradle.kts:17` | default image `eclipse-temurin:25-jre-noble` |
| `/Users/msollecito/coding/workspace/scripts/test-ensure-workspace-requirements.sh` | `temurin@25` and `temurin@26` fixtures (cask model) |
| READMEs: gradle-plugins, acme-schema-catalogue and examples (25), tools and facts (23) | a Java version requirement |
| `/Users/msollecito/coding/workspace/README.md:26`, `:66` | the hold example and the override example, with a JDK and tag version |

## Changes after review

### Round 1

1. **Wrong premise dropped.** gradle-plugins does build on 27. KGP 2.4.21 falls back to `JVM_26`, and `kotlin-dsl`
   lowers validation to a warning. I checked the sources in the Gradle cache, and that KGP 2.4.21's `JvmTarget` stops
   at 26. The “target 17” proposal, its question and the scratch pre-build are gone.
2. **Gradle's cap added.** Gradle's `compatibility.md` table now caps the candidate. This corrects my claim that there
   was no machine-readable maximum. Correction to the review: `updateDaemonJvm` refuses versions below 8, not below 17
   (`DaemonJvmPropertiesModifier.java:80`).
3. **One module list.** The installer, the uniformity check and the bump use the same list; `facts` stays on 25.
4. **Restore and recovery.** I added a fuller restore and recovery after a kill. Round 2 replaced it.
5. **Signatures instead of checksums.** The installer verifies GPG signatures against a pinned key; the fingerprint is
   still to be verified. `temurin@25` and `temurin@17` are kept, and your shell's `JAVA_HOME` is left alone.
6. **Smaller fixes.**
   1. Only the missing-file refusal is kept.
   2. The date endpoint and field are named and checked.
   3. `examples/README.md` was added to the docs list.
   4. `sollecitom.kotlin-jvm-conventions` is kept.
   5. The seven-day age is tied to change H.
   6. Waiting until 4 January is decided.

### Round 2

1. **Each repo moves before its update step, not before its build.** I confirmed the problem in
   `/Users/msollecito/coding/workspace/pillar/justfile` and `pillar/settings.gradle.kts`: the update bumps the
   internal catalog, then runs `versionCatalogUpdate`, which loads gradle-plugins from Maven Local. The cap makes the
   earlier move safe. I re-checked the order of steps for every flow (the move, “Other flows never move a repo”).
2. **No whole-tree snapshot.** Only the files the move writes are backed up: daemon files, image pins, and
   `.trivyignore` when the run edits it. Entries are atomic. A restore never overwrites a file changed since the run
   wrote it. Everything else is redone by the rerun, as `publish-if-changed.sh` and the internal catalog update
   already allow.
3. **No refusal of other JDKs.** `check` no longer refuses other JDKs of the same major. Today's rule stays, and the
   gap is stated in one line.
4. **Stricter cap parser.** It counts only “X and after” rows with X no later than the distribution's own version,
   and takes the lowest Gradle version among the listed repos. Both have tests.
5. **One known gap stated.** The Homebrew `temurin` cask's patch releases still skip the seven-day age.
