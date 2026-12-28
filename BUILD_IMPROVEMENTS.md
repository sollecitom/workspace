# Build improvements to revisit

Ideas measured or designed but not implemented. Numbers are from 2026-10-07 (11-core laptop).

## Gradle daemon

On in every repo since 28 December 2026 (`modulith-example/docs/gradle-configuration-speed-plan.md`, decision 1).

- Risk seen: a daemon started from a sandboxed process is reused by a later build and can't reach Docker, so Jib fails.
- Remedy: agents build with `--no-daemon`, so no sandboxed process leaves a daemon behind (plan, decision 12). A daemon
  that fails this way is stopped by its pid, or with `./gradlew --stop` from a shell outside the sandbox.

## Kotlin compile daemon

Not used: Kotlin compiles in-process inside the warm Gradle daemon, so the compiler stays JIT-warm without a second
JVM (`modulith-example/docs/gradle-configuration-speed-plan.md`, decision 3). The ~4s a Kotlin daemon saved per full
swissknife compile was measured with the Gradle daemon off, and has not been measured against a warm one.

## One container per build, stopped with the build

Today every container-backed test class starts its own Pulsar (and Postgres in element): ~7 Pulsar starts per full workspace build, ~5s each.

How:
- A Gradle shared build service (`BuildService` + `AutoCloseable`) in gradle-plugins starts the container lazily, the first time a test task that needs it runs, and stops it in `close()`.
- Gradle closes build services when the build finishes, including on failure or cancellation, so nothing outlives the build. No Testcontainers reuse mode.
- Test tasks declare `usesService(...)` and get the container's address through system properties. Test specs read the address when it's present and fall back to starting their own container otherwise, so IDE runs keep working.
- Scope is one repo build: each repo in `build-workspace` gets its own instance.

Costs:
- Tests must not assume a fresh broker or database: unique topic names (most already do) and isolated database schemas or data per test class.
- Containers become shared state between test JVMs of the same build, so failures can cross tests.

Expected gain: ~20–30s per full workspace build.

## Keep security scans apart from container-backed tests

In a repo build, `securityScan` (Trivy, CPU and I/O heavy) runs in parallel with `containerBasedServiceTest`, which drives two service containers plus Pulsar (and Postgres in element). The contention can slow a service container's first responses.

How: in the gradle-plugins conventions, make the two tasks share a build service with `maxParallelUsages = 1`, or make `securityScan` run after the container tests with `mustRunAfter`.

Cost: the two run one after the other, adding the shorter of the two to every service repo build.

Evidence so far: none. The element OpenAPI timeout that prompted this (2026-11-12) turned out to be the service dereferencing its spec on the first `GET /api` (fixed in swissknife 408c7d0), not contention. Do this only if contention shows up as a cause.

## Rejected

- **Skip `jibDockerBuild` when the image is unchanged** (fingerprint label on the image + `onlyIf` with `docker image inspect`): tried 2026-10-07, saved ~3.5s per service repo on a no-change build (no-change `build-workspace` 77s → 71s). Not worth the extra convention complexity; reverted (gradle-plugins 3ef2b2f).
