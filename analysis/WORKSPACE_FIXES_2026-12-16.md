# Workspace fixes · 16 December 2026

I changed the shared scripts and nine projects from the [review](WORKSPACE_REVIEW_2026-12-16.md). Findings 16–19 are excluded. Existing service edits remain in place. The changes are local and uncommitted.

**Verification covered 244 passing test cases across selected tasks**, including three image scans. The checks ran in stages, with some repeated runs reusing up-to-date tasks. The total counts each selected test case once. I did not run either full workspace command, a workspace-wide license audit, a deployment or an upgrade of an existing database.

## Decisions that remain open

| Review | What remains | Decision or evidence needed |
|---|---|---|
| 6, 8 | The gateway rejects a direct user’s conflicting target and replaces external forwarded context. A backend still trusts its forwarded header. The event bridge still accepts authenticated callers and preserves their event payload. I removed whole-payload request logging. | Identify the authenticated ingress boundary, permitted publishing principals, delegated customer and tenant scopes, and how a backend verifies the sender. A JWT signature alone cannot prove delegation. |
| 11 | The in-process acknowledgement retry no longer reruns the handler. A restart or replay can still repeat a notification. | Agree on the business key, retention period and notification receiver’s deduplication contract. Persist the consumed ID, state and outgoing messages together and test restart after send. |
| 12 | An older event can replace newer viewer state. | Supply a monotonic upstream revision and rules for starting a new analysis. A timestamp or a fixed ranking of states can discard legitimate resets. |
| 13 | Historical SQL still drops populated tables on some upgrade paths. I preserved the existing migrations and checksums. | Specify the oldest supported version and a recovery source for prior decisions. Test a populated upgrade and recovery before deploying across those changesets. |
| 15 | The example payment subscriber still simulates successful processing. | Define the real result source and correlation protocol, or approve changing the API to report acceptance pending processing. The timer is unsuitable for real payment confirmation. |

## Implemented changes and limits

| Review | Changes |
|---|---|
| 1, 2, 25 | Reject malformed Trivy reports. Use the configured severity threshold. Run the scanner on a read-only Docker export, verify Jib’s configuration ID and pass the manifest digest to container tests. Disable scan task reuse. Require current reports from every scan project before pruning exceptions. Trivy manages its cached advisory database. No independent maximum database age is enforced. |
| 3, 4, 23 | Validate direct and aggregate snapshots. Parse Maven project and parent elements with external XML access disabled. Invalidate incompatible audit state and remove persistent coordinate-only license decisions. A forced evaluation reruns snapshot tasks and parses available POMs. The runner installed with only the Gradle plugins in a temporary Maven repository. |
| 5, 21, 22, 24 | Require local recipes before running the pipeline. Check the JARs and POMs behind advancing version references. Synchronise internal versions on rebuild. Clean the schema catalogue. Restore only the affected base image pin after failure and avoid terminating unrelated Gradle daemons. Shell fixtures exercise these cases. |
| 7 | Scope JWT verification to authority, issuer, signing key, audience and token. Check audience and validity. A real RSA test covers a warm cache, changed domain, wrong audience, expiry and key rotation. |
| 9 | New AES-GCM writes bind field name and typed owner. Legacy data remains readable. Consumers must still validate the expected destination to prevent swapping two complete valid envelopes. |
| 10, 28 | Serialize refresh and confirmation through PostgreSQL locks. Read plan counts and rows in one snapshot. Fetch one extra row to detect a full last page. The concurrent regression test uses two repository instances and does not force a particular interleaving. CSV generation still materialises the report in memory. |
| 14 | Halt through the existing fatal decode path on unsupported versions of handled types. Avoid endless dispatch attempts for those messages. The generic retry loop for transient failures still has no attempt limit. |
| 20, 26 | Compare local artifact bytes with tracked hashes. Build the publication inventory from Gradle’s declared artifacts and fail when files are absent. Select the strongest matching dependency floor. Include scan and container test classpaths in license snapshots. This does not verify every transitive version selected by arbitrary third-party resolution rules. |
| 27, 29, 30 | Emit full Flow batches immediately. Reject invalid coverage totals and zero measured lines. Run the packaged scorer in verification. Require explicit migration paths and mappings, preflight file collisions and stage recoverable originals. A process kill or disk failure can require manual recovery. |

The schema catalogue now resolves Avro dependencies and JSON references offline. Compatibility with an older published schema release still needs a designated baseline. The Pulsar examples close their resources and exercise redelivery on a reopened subscription.

## Compatibility and rollout

- **Images.** The existing base and the refreshed default Temurin 27 JRE both failed Trivy on five high-severity Go findings in Pebble. The pinned Temurin 27 UBI 10 Minimal variant passed all three scans and all 29 container service tests on this host. I removed the old glibc exception from both projects after all reports showed it absent. I added no exceptions. The OS change warrants checking any deployment-specific shell, certificate, agent and native library requirements.
- **Registry access.** The JVM’s direct registry requests failed with “Operation not permitted”. The service justfiles now use Docker to obtain the exact pinned digest and pass a local Docker reference to Jib. Direct Jib calls can still depend on registry access. Tests used the existing Maven coordinates in a separate repository and isolated local Docker tags.
- **Identity.** The gateway expects the request authority as audience by default. Configure the audience resolver for application IDs. Restrict accepted authorities explicitly.
- **Protected values.** Upgrade readers before writing the new AES-GCM format. Old readers cannot decrypt new envelopes. Earlier values authenticated only the owner and need trusted field verification before re-encryption.
- **Tools.** The package migrator requires explicit `--project`, `--from` and `--to`. Zero measured lines now produce an input error. The previous full-credit result could inflate scores.

## Test record

| Project | Passed | Scope |
|---|---:|---|
| Gradle plugins | 12 | Minimum versions and local publication. Plugin validation also passed. |
| Schema catalogue | 2 | Avro and JSON graph tests. Full catalogue build passed. |
| Swissknife | 49 | Scan parser, Kotlin extensions, protected values and PostgreSQL pagination |
| Pillar | 30 | API utilities, gateway and event processing |
| Tools | 21 | License audit and package migration |
| Examples | 4 | Pulsar messaging |
| Quality scorer | 34 | Domain, rules, analysis and app. Packaged CLI smoke test also passed. |
| Element | 79 | 45 PostgreSQL, 15 application, 17 container and 2 scans |
| Modulith | 13 | 12 container and 1 scan |

Both shell regression scripts passed. I also checked shell syntax, Git whitespace, recipe discovery and catalog updates against disposable copies. The temporary Maven repository isolated producer test publications from the normal developer repository.
