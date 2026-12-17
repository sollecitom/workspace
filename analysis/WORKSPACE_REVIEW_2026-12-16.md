# Workspace review · 16 December 2026

**Fix the checks that can return a false pass first.** Malformed Trivy results produced zero findings, a malformed dependency list passed the license audit, and a child without a justfile reported a successful build. For services, the first priorities are customer authorization and preserving accepted changes across retries. For Lattice, three small tests reproduced three correctness failures despite a passing suite.

The [workspace recipes](../justfile#L5) for `just build-workspace` and `just update-workspace` select five producers and five consumers. This review covers those projects and their shared build and update scripts. It excludes `facts` and unrelated workflows. Findings reflect the working files, including local changes to service tracing and tests. The December 11 reviews in this directory supplied leads. I rechecked the paths cited here. The working changes address trace propagation. Authorization, redelivery and payment outcomes remain open.

| Priority | Where to start | Evidence to require before closing |
|---|---|---|
| 1 | Build, scan and license checks, findings 1–5 | Break each input in turn and see a failed run. Ensure each expected image and project is present. |
| 2 | Pillar, Swissknife and the two services, findings 6–15 | Deny cross-customer access, preserve a concurrent edit, replay a delivery without duplicating effects, verify actual payment outcomes. |
| 3 | Lattice, findings 16–19 | Run the three tests in the appendix and add a concurrent projection test. |
| 4 | Publication, updates, performance and maintainability, findings 20–30 | Exercise a fresh local repository, a stale local copy and a failed update. Add contract tests at the owning layer. |

**High** means a wrong result, lost data, security exposure or a false assurance that could materially affect a consumer. **Medium** marks conditional failures and important verification gaps. **Advisory** marks improvements. “Reproduced” identifies an executed failure case. The remaining findings follow from source inspection. Risks in examples depend on how people reuse or expose them.

**Evidence summary.** I reproduced failure cases for findings 1–5, 16–18, 21 and 29. Finding 2 includes a source-only observation about advisory freshness. The [verification record](#verification-record) gives the revisions and test scope.

## Build and audit results

### 1. High · A malformed scan can report a clean image · Reproduced

[TrivyImageScanner.kt:143–191](../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/TrivyImageScanner.kt#L143) accepts a JSON object with a recognised key, then treats a wrong-shaped `Results` array as empty. It also skips non-object results and malformed vulnerability arrays. I called `parseReport` from the local Swissknife 1.0.81 JAR. `{}` failed as expected. Each of `{"Results":{}}`, `{"Results":[false]}` and `{"Results":[{"Vulnerabilities":"bad"}]}` returned zero findings. A valid empty array did too. [The assertion](../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/DockerImageSecurityAssertions.kt#L39) can consequently classify every accepted CVE as stale.

Validate the supported report version and field types. Preserve Trivy’s documented empty-report cases. Fail the task on malformed structures and leave suppression files untouched. Add those four cases to [the parser suite](../swissknife/modules/security/scan/src/test/kotlin/sollecitom/libs/swissknife/security/scan/TrivyImageScannerTests.kt#L167).

### 2. High · A scan can miss new advisories or remove exceptions with incomplete evidence · Reproduced in part

[The Gradle test task](../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/security/scan/SecurityScanConvention.kt#L45) tracks the build fingerprint and arguments. It has no input for advisory database freshness. An unchanged image can retain yesterday’s successful result. Separately, [the update script](../scripts/workspace.sh#L401) counts reports it finds on disk. Element has [a service](../element-service-example/content/service/test/security-scan/build.gradle.kts#L10) and [a migrator](../element-service-example/content/migrator/postgres/security-scan/build.gradle.kts#L10). With only a service report in a temporary tree, the function removed the sole exception even though the migrator report was missing. The existing [two-report test](../scripts/test-remove-stale-accepted-vulnerabilities.sh#L12) passed.

Have maintenance runs refresh scans under a declared freshness policy. Require one successful report per expected image, tied to this run, the built image ID and database revision. Skip edits and report the missing evidence if any check fails. Test missing, obsolete and conflicting reports.

### 3. High · The license audit accepts an invalid dependency snapshot · Reproduced

[LicenseAudit.kt:224–248](../tools/modules/license-audit/app/src/main/kotlin/sollecitom/tools/license_audit/app/LicenseAudit.kt#L224) substitutes an empty array when `components` has the wrong type and skips invalid elements. In an isolated workspace with a fixture snapshot generator, `{"repo":"sample","components":"broken"}` returned exit 0 with `--force`. A failed exporter or format change can therefore look like a dependency-free project.

Require the expected repo, schema and component fields. Reject an absent or malformed list while allowing an explicitly empty array. Exercise the CLI exit status and ensure an invalid report never replaces a valid cache entry.

### 4. High · Commented-out POM licenses can win indefinitely · Reproduced

[The POM regex](../tools/modules/license-audit/app/src/main/kotlin/sollecitom/tools/license_audit/app/LicenseAudit.kt#L1104) accepted an MIT license inside an XML comment as the only license. I replaced the fixture POM with an active `GPL-3.0-only` license and reran `--force`. It still passed. Moving aside the temporary resolver cache made the same POM return `DENY` and exit 1. [The coordinate cache](../tools/modules/license-audit/app/src/main/kotlin/sollecitom/tools/license_audit/app/LicenseAudit.kt#L996) survives a forced repository evaluation. The [documented two cache layers](../README.md#L149) omit this source of stale decisions.

Parse the project’s actual license and parent elements with a namespace-aware XML parser that disables external access. Key decisions by POM content and inherited metadata, version the extractor, and let a forced audit refresh the resolver. Test comment-only, inherited and changed licenses.

### 5. High · A missing child justfile can turn a build into a no-op · Reproduced

[The runner](../scripts/workspace.sh#L185) changes directory and invokes `just` by name. In a temporary copy containing the root justfile and an empty child directory, `just --show build` resolved to [the root placeholder](../justfile#L18) and `just build` exited 0. [Publication](../scripts/workspace.sh#L696) also treats a missing recipe as optional. This needs an existing directory with no local justfile. A missing directory itself fails at `cd`.

Validate the complete project list and each required recipe before any updates. Pass the explicit child justfile to both discovery and execution, and require `publish` for each producer. Add the empty-directory fixture to a shell test.

## Identity, storage and delivery

### 6. High · A customer override can cross the authorization boundary

[Pillar’s gateway](../pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayInvocationContextFilter.kt#L165) accepts a target customer from a request header and [copies it into authenticated context](../pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayInvocationContextFilter.kt#L126). [Swissknife](../swissknife/modules/correlation/core/domain/src/main/kotlin/sollecitom/libs/swissknife/correlation/core/domain/context/InvocationContext.kt#L36) gives it precedence over the actor’s customer. [Customer-scoped routing](../pillar/modules/web/api/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/utils/endpoint/RoutingExtensions.kt#L34) checks authentication and presence. [The test](../pillar/modules/web/api/utils/src/test/kotlin/sollecitom/libs/pillar/web/api/utils/endpoint/CustomerScopedRoutingTests.kt#L74) explicitly allows an override for a user. Element [passes the selected customer to the query](../element-service-example/content/modules/compliance-plans-viewer/adapters/driving/http/endpoint/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driving/http/endpoint/get_compliance_plans/GetCompliancePlansQueryEndpoint.kt#L21). A user from A who can supply B’s target header can select B without a delegation check in this chain.

The [standard service path](../pillar/modules/web/api/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/utils/api/HttpApiExtensions.kt#L13) instead accepts [a schema-checked Base64 context](../pillar/modules/web/api/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/utils/InvocationContextHeaderValue.kt#L13) through [the forwarded-header filter](../pillar/modules/web/api/utils/src/main/kotlin/sollecitom/libs/pillar/web/api/utils/filters/correlation/GatewayInfoContextParsingFilter.kt#L39). Its safety depends on authenticated ingress and header stripping. I did not establish public reachability. Restrict overrides to authorised delegates, bind them to the tenant, and reject caller-supplied internal context at ingress. Test user A targeting B, a permitted service delegate, and a direct request with a fabricated context.

### 7. High · JWT verification crosses issuer boundaries on a cache hit

[The gateway cache](../pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayInvocationContextFilter.kt#L105) looks up the bearer token alone and rechecks time. [Issuer selection](../pillar/modules/web/api/gateway/src/main/kotlin/sollecitom/libs/pillar/web/api/gateway/GatewayInvocationContextFilter.kt#L187) runs on a miss. With one filter serving A and B, the same unexpired token accepted on A can reach B without invoking B’s issuer resolver. Even on a miss, [the chosen JWT builder](../swissknife/modules/jwt/jose4j/processor/src/main/kotlin/sollecitom/libs/swissknife/jwt/jose4j/processor/JwtProcessorFactory.kt#L18) skips audience validation. [Parsing the audience](../pillar/modules/jwt/domain/src/main/kotlin/sollecitom/libs/pillar/jwt/domain/AcmeJwtScheme.kt#L128) does not enforce the intended recipient.

Resolve the trusted authority, issuer and intended audience before lookup. Bind the cache key to that policy and key revision, verify audience membership and retain time checks. Test both domain orders with a warm cache and a same-issuer token for another audience. This affects consumers of the gateway filter. The standard backend filter in finding 6 has a separate trust model.

### 8. High if exposed to ordinary users · The event bridge accepts producer authority from the body

[Element’s POST route](../element-service-example/content/modules/http-event-bridge/adapters/driving/http/endpoint/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/adapters/driving/http/endpoint/compliance_plan/CompliancePlanEventEndpoint.kt#L23) requires authentication and logs the full arguments. [The working application](../element-service-example/content/modules/http-event-bridge/application/model/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/application/model/ApplicationImplementation.kt#L30) republishes the supplied event intact. The new relay log links traces but does not establish that this caller can publish for the embedded customer. [The output manager](../element-service-example/content/modules/compliance-plan-outputs-manager/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/application/model/ApplicationImplementation.kt#L60) can then persist that plan and emit a follow-up event.

Require a publisher permission and validate the event’s tenant, customer and producer against the verified caller. Keep legitimate upstream metadata after that check. Log identifiers and outcomes. Verify an ordinary authenticated user and a producer for another tenant both fail before publication.

### 9. Medium · Protected field labels can change without invalidating the ciphertext

[The AES-GCM factory](../swissknife/modules/protected-value/factory/aes/src/main/kotlin/sollecitom/libs/swissknife/protected_value/implementation/bouncy_castle/GcmAes256ProtectedValueFactory.kt#L15) authenticates only the owner’s raw string as associated data. [The Avro adapter](../pillar/modules/protected-value/messaging/serialization/avro/src/main/kotlin/sollecitom/libs/pillar/protected_value/messaging/serialization/avro/ProtectedStringAvroSerde.kt#L21) reads the field name and typed owner separately. [The access hook](../swissknife/modules/protected-value/domain/src/main/kotlin/sollecitom/libs/swissknife/protected_value/domain/ProtectedValueData.kt#L11) sees the supplied label before decryption. With the same owner and key, changing the label preserves a valid tag. This matters when a consumer relies on that label for audit or access decisions.

Version the envelope. Authenticate the canonical typed owner, field identity and purpose, and check the expected field at the destination to prevent substitution of an entire valid envelope. Test a renamed field, a swapped envelope and legacy reads.

### 10. High · A refresh can erase a successful applicability decision

[The refresh](../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/operations/RequirementsOperations.kt#L84) reads prior decisions, deletes the plan’s rows and inserts replacements with the saved values. [Confirmation](../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/operations/RequirementsOperations.kt#L69) updates a matching conditional row independently. Under PostgreSQL’s default read committed isolation, refresh reads null, confirmation writes true and commits, then refresh deletes the updated row and restores null. The transaction around the refresh still permits this sequence.

Keep decisions in a separate relation keyed by customer, plan and stable requirement ID, or lock the same parent before either operation. Use two database connections and pause after the first read. Require the successful choice to survive, including when the refresh retries.

### 11. High · Acknowledgement failures can repeat committed work

[Pillar retries](../pillar/modules/messaging/domain/src/main/kotlin/sollecitom/libs/pillar/messaging/domain/event/processing/MessagingEventProcessor.kt#L52) the [handler and acknowledgement together](../pillar/modules/messaging/domain/src/main/kotlin/sollecitom/libs/pillar/messaging/domain/event/processing/MessagingEventProcessor.kt#L86). Element [stores outputs and publishes](../element-service-example/content/modules/compliance-plan-outputs-manager/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/application/model/ApplicationImplementation.kt#L119) before acknowledgement. [Each retry creates a new child ID](../element-service-example/content/modules/compliance-plan-outputs-manager/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/application/model/ApplicationImplementation.kt#L132). A lost acknowledgement after publication can generate another child and another [notification](../element-service-example/content/modules/http-event-bridge/application/model/src/main/kotlin/sollecitom/services/example/modules/http_event_bridge/application/model/ApplicationImplementation.kt#L47). A crash after storage also leaves publication dependent on redelivery.

Record the consumed event ID, business change and outgoing message in one transaction. Use a stable outgoing identity, retry pending sends and deduplicate notifications. Test failure after commit, after send and during acknowledgement. Retrying only the acknowledgement would still leave crash recovery open.

### 12. High · A late event can move a plan backwards

[The viewer](../element-service-example/content/modules/compliance-plans-viewer/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/application/model/ApplicationImplementation.kt#L42) maps each event independently. [Its upsert](../element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/PostgresCompliancePlansRepository.kt#L119) overwrites the state and entitlements on conflict. Deliver requirements-ready, then replay an earlier standards-ready event. The row now shows the earlier state. Deduplicating identical event IDs alone cannot handle distinct events arriving out of order.

Persist a source revision per plan and condition updates on it. Define how a new analysis resets progression. Test reverse order, duplicate delivery and a legitimate new generation.

### 13. High on upgrades · Historical migrations discard stored data

[The active changelog](../element-service-example/content/migrator/postgres/domain/src/main/resources/database/migrations/changelog.yaml#L20) includes [a cascading plan drop](../element-service-example/content/migrator/postgres/domain/src/main/resources/database/migrations/changelog/1_4_modify_compliance_plan_table/1_4_0_create_compliance_plan_table.sql#L1) and two replacements of the requirements table, [1.4.2](../element-service-example/content/migrator/postgres/domain/src/main/resources/database/migrations/changelog/1_4_modify_compliance_plan_table/1_4_2_add_requirement_id_column.sql#L1) and [1.4.3](../element-service-example/content/migrator/postgres/domain/src/main/resources/database/migrations/changelog/1_4_modify_compliance_plan_table/1_4_3_add_conditional_requirement_flag_column.sql#L1). A database crossing those versions loses rows, including any applicability values present before 1.4.3. This risk concerns upgrades across these changesets. Already-applied versions do not repeat on every startup.

Define the oldest supported upgrade. For supported populated installations, provide a pre-upgrade preservation and restore path or a verified replay source that also retains decisions. Keep applied checksums stable. If these versions were always disposable, specify the minimum baseline and reject unsupported upgrades before dropping anything.

### 14. Medium · A decodable unsupported version can block a subscription

[The processor](../pillar/modules/messaging/domain/src/main/kotlin/sollecitom/libs/pillar/messaging/domain/event/processing/MessagingEventProcessor.kt#L40) selects by name, while [the handler](../pillar/modules/messaging/domain/src/main/kotlin/sollecitom/libs/pillar/messaging/domain/event/processing/EventHandler.kt#L23) selects by full type. For a decodable v2 with only v1 registered, dispatch throws inside [an unbounded retry loop](../pillar/modules/messaging/domain/src/main/kotlin/sollecitom/libs/pillar/messaging/domain/event/processing/MessagingEventProcessor.kt#L71). Later messages in that collector wait indefinitely. An undecodable value takes a separate fatal path.

Classify unsupported versions before retry. Quarantine or stop explicitly according to ordering requirements, surface the blocked position in health checks and bound retries for transient failures. Test v2 followed by valid v1 and verify the chosen recovery path.

### 15. High for reuse · Modulith reports successful payment processing on a timer

[The running module](../modulith-example/content/modules/payment-command-endpoint/module/implementation/src/main/kotlin/sollecitom/services/modulith_example/modules/payment_command_endpoint/module/implementation/PaymentCommandEndpointModule.kt#L29) supplies a stub that delays two seconds and returns success. [The application](../modulith-example/content/modules/payment-command-endpoint/application/model/src/main/kotlin/sollecitom/services/modulith_example/modules/payment_command_endpoint/application/model/ApplicationImplementation.kt#L25) publishes with a fresh event ID and [the endpoint](../modulith-example/content/modules/payment-command-endpoint/adapters/driving/http/endpoint/src/main/kotlin/sollecitom/services/modulith_example/modules/payment_command_endpoint/adapters/driving/http/endpoint/SendPaymentCommandEndpoint.kt#L31) waits for the simulated outcome. Publication can succeed while no payment processor is running. A caller retry can also create a second command. This is an intentional demo stub, with a misleading success contract outside that setting.

Expose acceptance and a stable request ID until a correlated result exists. Restrict simulation to an explicit demo configuration. Test absent processors, rejection, duplicate requests and a response lost after publication. The modified trace assertion checks a different property.

## Lattice

### 16. High · Queued commands decide against an old balance · Reproduced

[The aggregate loop](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L173) appends a decision and completes the receipt, then updates state only when that event comes back through the stream. Queue deposits of 10 and 7 before the collector runs. The log contains both commands before the first decision event. [The bank aggregate](../lattice/modules/company/domain/src/main/kotlin/sollecitom/company/domain/Banking.kt#L45) produced a second `newBalance` of **7**, expected **17**. The separate read model sums the deltas, so checking only its final balance can hide the defect.

Advance authoritative state once per committed decision before evaluating the next command for the key. Use the recorded position to avoid applying the same event again during live consumption. Verify both emitted balances, a third command and replay.

### 17. High · History exposes other keys in the same partition · Reproduced

[The log](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L219) uses the key to choose a partition but stores only event and position. In a one-partition environment, I deposited once to A and requested history for untouched B. B returned **two records**, the command and decision for A. Separately, [every aggregate collector](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L194) calls its own event-key function on every domain event, including unrelated types.

Store the owning aggregate and routing key on every entry, filter before decoding or applying, and preserve the original offset. Test colliding keys, unrelated event types and bounded reads. Snapshot history under the same synchronization as appends. The current [writer mutex and reader monitor](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L237) do not exclude each other.

### 18. High · A duplicate command strands the original receipt · Reproduced

[Submission](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L148) overwrites the deferred result under the command ID. [Completion](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L202) removes the newest entry. I submitted the same command twice before dispatch. The second receipt completed and the first timed out after 500 ms. Nothing retains the original deferred for completion. Both commands also enter the log. [Stopping](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L171) cancels workers without resolving pending receipts or rejecting later submissions.

Reserve the ID and payload atomically, return the original result for retries and reject conflicting reuse. Clean up failed appends, settle pending callers on shutdown or worker failure, and set a bounded retention policy for receipts and [replayed history](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L233).

### 19. Medium · A query can claim progress beyond the answer it returned

[Query](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L159) computes the answer before reading progress. [Projection updates](../lattice/modules/framework/in-memory/src/main/kotlin/sollecitom/lattice/inmemory/InMemoryLattice.kt#L271) change state under a mutex, publish progress separately and allow readers to read state outside that lock. An answer can capture the old balance, suspend, then return alongside the newer position. A client can skip a change if it uses that position as a checkpoint.

Capture an immutable state and its progress together. For external materialised views, have the reader supply the exact version it observed. Pause an answer while applying the next event and verify the returned pair still represents one snapshot.

## Publication, updates and verification

### 20. High · An unchanged local publication can contain different bytes

[The publication gate](../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGate.kt#L67) compares build outputs with tracked hashes. For a match, [its local check](../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/maven/publish/PublicationHashGate.kt#L157) tests file existence. A different branch can publish different bytes under the same version. Switching back can yield `UNCHANGED`, and [the script](../scripts/publish-if-changed.sh#L105) skips the repair. A downstream build can then use code different from the producer just tested.

Compare the actual Maven Local artifacts and metadata against the tracked digests. Treat missing or mismatched bytes as local repair at the same version. Test an altered JAR and a replaced POM independently. Generate the tracked manifest from Gradle publications so [the script’s filesystem scan](../scripts/publish-if-changed.sh#L38) cannot silently omit a missing output.

### 21. Medium · Version synchronisation accepts partial publication evidence · Reproduced

[The updater](../scripts/update-internal-catalog-versions.sh#L70) considers only coordinates it can resolve. I used two libraries sharing `sdk = "1.0.0"`. With only one local metadata file advertising 1.0.1, no JARs and no second library, the script advanced both. [The fallback](../scripts/update-internal-catalog-versions.sh#L119) reads metadata without checking the files it names.

Require every coordinate using that reference to resolve at the same complete version. Verify marker POMs for plugins and expected artifacts for libraries. Leave the catalog unchanged and name missing coordinates on failure.

### 22. High · The clean build can verify obsolete internal versions

[`build-workspace --no-cache`](../justfile#L60) calls `rebuild publish`. All nine downstream projects sync internal versions in `build` and omit the sync in `rebuild`. Compare [Element’s build](../element-service-example/justfile#L15) with [its rebuild](../element-service-example/justfile#L35). If Swissknife publishes a new version, the next consumer can still resolve the old pinned version from Maven Local. [The catalogue rebuild](../acme-schema-catalogue/justfile#L32) also omits `clean`. The update pipeline includes its own prior update stage.

Run a single per-consumer sync step after upstream publication in both build modes. Define the clean step consistently. In a fixture, change a producer API and assert the resolved version inside each consumer under both recipes.

### 23. Medium · A cold update can require Swissknife before it has been published

[The runner](../scripts/workspace.sh#L955) completes one project at a time. The first producer’s [audit](../scripts/workspace.sh#L749) builds [the tools distribution](../scripts/workspace.sh#L735). Its [runtime depends on Swissknife](../tools/modules/license-audit/app/build.gradle.kts#L10), which comes later. The runner can also remain installed from the old tools graph during the rest of a normal update. My cached offline runs do not establish a cold bootstrap.

Make the audit executable independent of unpublished workspace libraries, or defer audits until the updated tools distribution has been built and before cleanup. Test with an empty internal Maven repository and verify which runner version actually executes.

### 24. Medium · A failed image update can leave an unverified base image configured

[Image selection](../scripts/workspace.sh#L365) writes the new pin before finishing fallback resolution or [running the update](../scripts/workspace.sh#L622). On a later error [the exit trap](../scripts/workspace.sh#L30) deletes the backup. [The retry branch](../scripts/workspace.sh#L654) can itself fail before the restore branch executes. The next build inherits an unverified change.

Stage the candidate or record the original property and restore just that property on all failure paths until verification succeeds. Inject failure during fallback lookup, dependency update and the second build. Preserve unrelated edits in the same file.

### 25. Medium · Security scan policy and image identity can drift

[Gradle passes a severity setting](../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/security/scan/SecurityScanConvention.kt#L122). [The shared test](../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/ImageSecurityScanTestSpecification.kt#L14) uses the [hard-coded default set](../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/DockerImageSecurityAssertions.kt#L33). Enabling MEDIUM in the convention would still permit a MEDIUM finding. The current defaults agree. [The service image](../element-service-example/content/service/starter/build.gradle.kts#L31) derives from repository configuration while [its scan](../element-service-example/content/service/test/security-scan/build.gradle.kts#L11) names a fixed tag. Changing the repository or retagging between tasks can select a different image.

Pass a validated policy into the assertion. Have Jib produce one immutable image ID for testing and scanning. Pin the [Trivy image](../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/TrivyImageScanner.kt#L70) by digest and prefer a read-only exported image archive. [Mounting the Docker socket read-only](../swissknife/modules/security/scan/src/main/kotlin/sollecitom/libs/swissknife/security/scan/TrivyImageScanner.kt#L108) still lets a compromised scanner issue daemon API requests. Test a changed repository, a replaced tag and a MEDIUM-only result.

### 26. Medium · Dependency enforcement depends on rule order and configuration coverage

[Minimum-version rules](../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersionConventions.kt#L15) evaluate every match against the original request. With version 1 requested, a group minimum of 3 followed by an artifact minimum of 2 can request 2 last. [Absent or incomparable versions](../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/dependency/version/MinimumDependencyVersion.kt#L15) also count as violations. This is a convention risk where matching rules overlap. I did not establish an active downgrade.

Separately, [the audit](../scripts/cyclonedx-init.gradle#L158) visits only standard main and test classpaths. A dependency unique to [the scanner source set](../gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/task/security/scan/SecurityScanConvention.kt#L53) or container tests can escape that inventory. Resolve one strongest applicable constraint, verify the selected graph and inventory each relevant source set. Use a Gradle TestKit consumer with reversed rule order, a BOM and a dependency unique to a custom test classpath.

## Application and maintenance improvements

### 27. Medium · A full Flow batch waits for another element

[The size predicate](../swissknife/modules/kotlin/extensions/src/main/kotlin/sollecitom/libs/swissknife/kotlin/extensions/flows/FlowChunkingExtensions.kt#L13) runs [before adding the received value](../swissknife/modules/kotlin/extensions/src/main/kotlin/sollecitom/libs/swissknife/kotlin/extensions/flows/FlowChunkingExtensions.kt#L48). An open upstream that emits exactly two elements then idles can leave `chunk(2).first()` suspended indefinitely. With a timer it waits for the next tick. [The existing time-or-size test](../swissknife/modules/kotlin/extensions/src/test/kotlin/sollecitom/libs/swissknife/kotlin/extensions/flows/FlowChunkingExtensionsTests.kt#L56) emits a third item immediately, so it misses that boundary.

Make the size overload flush when the Nth element arrives. Preserve the documented custom predicate semantics and define the empty-batch policy. Test a producer that suspends after exactly N emissions.

### 28. Medium · Element paging can misreport totals or promise an empty page

[The plan viewer](../element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/PostgresCompliancePlansRepository.kt#L38) runs count and page queries independently. An intervening insert or delete can yield a count inconsistent with the rows. [Swissknife’s shared paging helper](../swissknife/modules/sql/postgres/pagination/utils/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/pagination/utils/SqlEntityFilter.kt#L34) does use a repeatable-read snapshot, but reads only the limit. [Requirements](../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/filters/RequirementsFilter.kt#L47) and [standards](../element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres/filters/StandardsFilter.kt#L42) compare the current page size to the total. With four rows and limit two, page two still gets a token for an empty page three. [CSV export](../element-service-example/content/modules/compliance-plan-outputs-manager/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/application/model/report/csv/CSVRequirementsReportGenerator.kt#L15) also materialises all rows and then [joins and encodes them](../element-service-example/content/modules/compliance-plan-outputs-manager/application/model/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/application/model/report/csv/CSVFormat.kt#L7).

Combine the viewer’s limit-plus-one approach with the shared snapshot guarantee. Validate positive limits, and avoid counting every page for sequential exports. Stream large reports to a bounded destination. Test exact multiples and a concurrent insert.

### 29. Medium · The scorer gives invalid coverage a misleading result · Reproduced

[The coverage parser](../quality-scorer/content/kotlin/analysis/src/main/kotlin/sollecitom/quality/scorer/analysis/KoverCoverageParser.kt#L30) accepts negative integers, adds counters in an `Int` and treats zero total as full coverage. In a local CLI fixture with one Kotlin function, LINE missed/covered `0/0` scored **1.0** for coverage, while `100/0` scored **0.0**. With `-1/5`, [the model](../quality-scorer/content/kotlin/model/src/main/kotlin/sollecitom/quality/scorer/model/KotlinModel.kt#L6) threw an uncaught exception and the CLI exited 1 instead of its [documented input-error path](../quality-scorer/content/app/src/main/kotlin/sollecitom/quality/scorer/app/Main.kt#L12).

Validate the root, counter types and nonnegative bounds before calculating with checked arithmetic. Give zero measured lines an explicit no-data policy and translate malformed input to `InvalidInputException`. The [runnable JAR task](../quality-scorer/content/app/build.gradle.kts#L16) is registered separately from [the build recipe](../quality-scorer/justfile#L11). Wire a smoke test of that JAR into verification and check both JSON and exit status.

### 30. Medium · Package migration can leave a project half renamed

[The migrator](../tools/modules/package-migrator/domain/src/main/kotlin/sollecitom/tools/package_migrator/domain/StaticPackageMigration.kt#L18) rewrites references first, then moves files via a temporary package. [It reads and rewrites files in place](../tools/modules/package-migrator/domain/src/main/kotlin/sollecitom/tools/package_migrator/domain/StaticPackageMigration.kt#L92). A late destination collision can leave rewritten imports and partially moved files. [The CLI](../tools/modules/package-migrator/app/src/main/kotlin/sollecitom/tools/package_migrator/app/PackageMigrator.kt#L9) has a fixed sample mapping and defaults to the current directory. The workspace builds this tool but does not invoke a migration.

Require explicit mappings and a root, exclude binary files and symlinks to external targets, preflight every destination, and stage changes with a recovery plan. Test a collision on the final file and require the source tree to remain unchanged.

## Advisory coverage gaps

- **Schema catalogue.** The [Avro common module](../acme-schema-catalogue/modules/avro/common/build.gradle.kts#L1) and [JSON common module](../acme-schema-catalogue/modules/json/common/build.gradle.kts#L1) package resources. Gradle reported no test sources. All 119 Avro and 58 JSON files parsed as JSON in my syntax check. That cannot establish Avro name resolution, schema validity or compatibility. Resolve the full schema graph and compare supported reader/writer pairs with the previous published release. Exercise required fields, enum defaults and old payloads.
- **Examples.** [The two custom Pulsar scenarios](../examples/modules/pulsar/messaging/src/test/kotlin/sollecitom/examples/pulsar/messaging/PulsarMessagingTests.kt#L87) take three messages and check payloads and ancestry. [The flow](../swissknife/modules/messaging/domain/src/main/kotlin/sollecitom/libs/swissknife/messaging/domain/message/consumer/MessageConsumer.kt#L24) receives without acknowledging. [Teardown](../examples/modules/pulsar/messaging/src/test/kotlin/sollecitom/examples/pulsar/messaging/PulsarMessagingTests.kt#L64) stops the broker without explicitly closing the client and admin. Close resources on failure and demonstrate acknowledgement and redelivery by reopening the same subscription. Keep the existing earliest-position setup.
- **Runner maintenance.** Treat the [producer and consumer lists](../justfile#L6) as a manifest for required stages and audit scope. [The audit CLI defaults](../tools/modules/license-audit/app/src/main/kotlin/sollecitom/tools/license_audit/app/LicenseAudit.kt#L40) have already diverged from the active list, though the workspace passes explicit names. Replace [the process-wide Gradle kill](../scripts/workspace.sh#L112) on a lock timeout with diagnostics and a bounded retry scoped to the current build. A separate checkout’s daemon should survive a simulated lock timeout.

## Verification record

The reference point is workspace `ed09abc`. I dry-ran the two recipes and reviewed their scripts and selected implementation, test and configuration paths across all ten projects. I used temporary Git archives of the clean projects for Gradle tests with `--offline --no-daemon --no-configuration-cache --max-workers=3`. The existing tests below total **121 passed**. The three additional Lattice failures are separate.

| Project | Revision | Verification in this review |
|---|---|---|
| gradle-plugins | `bc51ce6` | `test` passed 10 tests across two test classes |
| acme-schema-catalogue | `7eee750` | `test` succeeded with no test sources. Parsed 177 schema files as JSON |
| swissknife | `375fa28` | `:security-scan:test :kotlin-extensions:test --tests '*FlowChunkingExtensionsTests'` passed 27 tests across the selected tasks. Also called the local scanner parser directly |
| pillar | `426041c` | `:web-api-utils:test :web-api-gateway:test` passed 12 utility tests. Gateway had no test sources |
| lattice | `f5c8007` | `test` passed 21. Three additional tests failed in a separate archive |
| tools | `29ed631` | `test` passed 18. Exercised the installed audit CLI against a temporary policy, snapshots and POMs |
| examples | `141abe9` | Inspected Pulsar test setup, receive paths and teardown |
| modulith-example | `ba8b2bf` plus local edit | Inspected payment wiring, command handling, HTTP response, build and modified trace test |
| element-service-example | `0c27938` plus local edits | Inspected event and HTTP paths, storage, migrations, image checks and working changes |
| quality-scorer | `fc00a69` | `test` passed 33. Exercised the CLI with local module JARs |

The root stale-exception test passed. Separate temporary fixtures reproduced findings 2, 5 and 21. The parser, audit and scoring probes used existing local binaries, whose source paths I also inspected. For the license fixtures I substituted a successful snapshot generator, copied the workspace policy, and used `pkg:maven/org.probe/lib@1`. These are consumer checks of supplied inputs. They do not show that Gradle or Trivy normally emits malformed data.

I did not run the full mutating pipelines, publish artifacts, update dependencies or tools, prune caches, start services, run Docker scans, exercise a live database or check for newly published CVEs. This was a targeted review of the active projects. A successful selected suite does not establish that all workspace builds pass.

## Appendix · Reproduce the Lattice failures

In a disposable copy of Lattice at `f5c8007` with the workspace dependencies available, save this as `modules/usage-example/src/test/kotlin/sollecitom/lattice/usage/ReviewTests.kt`. Run `./gradlew --offline --no-configuration-cache :usage-example:test --tests '*ReviewTests'`. Using one partition forces a collision. Using the blocking coroutine’s dispatcher queues both submissions before the worker can consume the first. No timing assumption is needed for the balance or history checks.

```kotlin
package sollecitom.lattice.usage

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.toList
import org.junit.jupiter.api.Test
import sollecitom.company.domain.*
import sollecitom.lattice.core.*
import sollecitom.lattice.inmemory.InMemoryLatticeEnvironment
import kotlin.coroutines.ContinuationInterceptor

class ReviewTests {
    private fun scenario(body: suspend (Lattice) -> Unit) = runBlocking {
        val env = InMemoryLatticeEnvironment(1, coroutineContext[ContinuationInterceptor] as CoroutineDispatcher)
        env.registerBanking()
        val lattice = env.start()
        try { withTimeout(5000L) { body(lattice) } } finally { lattice.stop() }
    }
    private val a = Account(AccountId("A"))
    @Test fun queued() = scenario { l ->
        val first = l.submit(a.deposit(10)).acceptedOrThrow()
        val second = l.submit(a.deposit(7)).acceptedOrThrow()
        first.awaitReaction<DepositProcessed>()
        val balance = second.awaitReaction<DepositProcessed>().value.newBalance
        check(balance == 17L) { "Expected 17, got $balance" }
    }
    @Test fun history() = scenario { l ->
        l.submit(a.deposit(10)).acceptedOrThrow().awaitReaction<DepositProcessed>()
        val other = l.history("B").toList()
        check(other.isEmpty()) { "Expected zero records for B, got ${other.size}" }
    }
    @Test fun duplicate() = scenario { l ->
        val cmd = a.deposit(1)
        val first = l.submit(cmd).acceptedOrThrow()
        val second = l.submit(cmd).acceptedOrThrow()
        second.verdict()
        check(withTimeoutOrNull(500L) { first.verdict() } != null) { "First receipt never resolved" }
    }
}

```
