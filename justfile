#!/usr/bin/env just --justfile

set quiet

# Project modules (order matters: dependencies first)
publishable := "gradle-plugins acme-schema-catalogue swissknife pillar lattice"
non_publishable := "tools examples modulith-example element-service-example"
all_modules := publishable + " " + non_publishable
workspace_and_modules := "workspace " + all_modules
# The minimum release ages and the names taken now (scripts/release-age.sh) are set only by the scripts the recipes taking their flags run, and the file of a
# requirements step's JDK lines only by workspace.sh; each is exported empty here, so a value in your shell never reaches a workspace flow.
export WORKSPACE_MINIMUM_RELEASE_AGE_SECONDS := ""
export WORKSPACE_JVM_MINIMUM_RELEASE_AGE_SECONDS := ""
export WORKSPACE_SKIP_RELEASE_AGE_FOR := ""
export WORKSPACE_JDK_SUMMARY_LINES_FILE := ""

# Git operations (workspace repo only — for the justfile, CONTEXT.md, analysis files)
push:
    git add -A && (git diff --quiet HEAD || git commit -am "WIP") && git pull --rebase origin main && git push origin main

pull:
    git pull --rebase origin main

build:
    @:

rebuild:
    @:

update-all:
    @:

update-internal-dependencies:
    @:

cleanup:
    @:

@check-workspace-requirements:
    bash ./scripts/ensure-workspace-requirements.sh check '{{all_modules}}'

# Each recipe that installs a JDK takes --jvm-minimum-release-age=<duration> and --skip-release-age-for=jdk, as update-workspace does.
[positional-arguments]
@ensure-workspace-requirements *flags:
    bash ./scripts/ensure-workspace-requirements.sh install '{{all_modules}}' "$@"

[positional-arguments]
@update-java-workspace *flags:
    bash ./scripts/ensure-workspace-requirements.sh update-java '{{all_modules}}' "$@"

@license-audit:
    bash ./scripts/workspace.sh license-audit '{{workspace_and_modules}}'

@license-audit-compact:
    bash ./scripts/workspace.sh license-audit-compact '{{workspace_and_modules}}'

# Workspace operations
# Workflow invariants:
# - workspace.sh runs every composed workspace flow through one pipeline (`run_execute_pipeline`): `execute` with explicit steps, and `update-workspace` with
#   its own, after reading its flags.
# - Workspace flows run sequentially in dependency order across all repos.
# - Within any repo, requested steps still execute in order.
# - There is no resume state: Gradle's own up-to-date checks make unchanged repos near-free,
#   so a re-run after a failure simply repeats the cheap work and continues.
# - `--no-cache` means "ignore Gradle's caches": it swaps `build` for `rebuild`
#   (`clean --rerun-tasks --refresh-dependencies`). It is a clean-room verification, not the daily loop.
# - `update-workspace` adopts every release as soon as it's out, unless a run sets a minimum release age: `--minimum-release-age=<duration>` for libraries,
#   plugins, Gradle and container images, `--jvm-minimum-release-age=<duration>` for JDK builds and Java base image digests (7d, 36h, 90m or 0). With one set,
#   each release held back is listed at the end, with the time left and the flag that takes it now: `--skip-release-age-for=<name>[,<name>…]`, which lifts
#   the age only, for that run. Standing exceptions for Java images and JDK builds go in policy/release-age-overrides.txt. Flags combine in any order.

# The daily loop: build every repo and publish the producers whose artifacts changed.
# Deliberately no `pull` and no `cleanup`, to keep the inner loop as short as possible.
@build-workspace flag="":
    {{ if flag == "" { "just execute build publish" } else if flag == "--no-cache" { "just execute rebuild publish" } else { error("Unknown flag '" + flag + "' (supported: --no-cache)") } }}

# Same as build-workspace, but pulls each repo first and prunes afterwards.
@pull-workspace flag="":
    {{ if flag == "" { "just execute pull build publish cleanup" } else if flag == "--no-cache" { "just execute pull rebuild publish cleanup" } else { error("Unknown flag '" + flag + "' (supported: --no-cache)") } }}

# The maintenance pass: also update external dependency versions and audit licenses.
# Security scanning is part of `build`/`rebuild` in the repos that produce container images.
# Each flag reaches workspace.sh as one word, which reads them all (parse_update_workspace_flags).
[positional-arguments]
@update-workspace *flags:
    WORKSPACE_PRODUCERS='{{publishable}}' bash ./scripts/workspace.sh update-workspace '{{workspace_and_modules}}' "$@"

@execute +steps:
    WORKSPACE_PRODUCERS='{{publishable}}' bash ./scripts/workspace.sh execute '{{workspace_and_modules}}' {{steps}}

[positional-arguments]
@install-workspace *flags:
    bash ./scripts/workspace.sh install '{{all_modules}}' "$@"

[positional-arguments]
@reinstall-workspace *flags:
    bash ./scripts/workspace.sh reinstall '{{all_modules}}' "$@"
