# K5 data-class sweep: plan

> **Dropped by the owner, 30 December 2026:** the data-class rule doesn't apply to these Kotlin libraries. This plan is kept for the record.

> **In short:** swissknife and pillar publish 167 public data classes in the main sources of their published modules
> (155 in swissknife, 12 in pillar). Compatibility rule 7 says published types are plain classes with equality written
> by hand, so adding a property never breaks a compiled caller.
>
> 1. **135 become plain classes,** since each is likely to grow.
> 2. **10 also have callers in the workspace that use `copy` or destructuring,** named below. Each caller changes in the
>    same batch, except `CapturedLogs`'s 48 destructuring sites: there, the plain class keeps explicit `component1` and
>    `component2` operators, so none of them changes.
> 3. **22 are values whose structure is their definition** (a key pair, an amount in a currency, a toggle's identity
>    and value), which I'd keep as data classes. Rule 7 as written allows no such exception, so keeping them is the
>    owner's call (decision 1 below).
>
> The sweep runs in ten batches by module. Five touch nothing in flight and can start now. The other five wait for K6,
> Pulsar or K9 to land, since those change the same files. K9 made its new types plain classes; K6's and Pulsar's new
> data classes join their module's batch (decision 2). API records and an equality-checking helper come first.

Surveyed at swissknife `f92c006c` and pillar `acd616e` (main), with the callers searched in swissknife, pillar,
element-service-example, modulith-example, examples and lattice.

## Decisions for the owner

**1\* Keep 22 definitional values as data classes, or convert all 167?** Rule 7: “Data classes only for types nothing
outside compiles against.” Its reason is that adding a property to a data class changes its constructor, `copy` and
`componentN`, which breaks compiled callers.

1. **Keep the 22 (my recommendation),** with the reason beside each. Their structure is their definition: a key pair
   has a private and a public key, Avro's full name is a namespace and a name, a toggle value is an identity and a
   value. Nothing will be added to them, so the reason for rule 7 doesn't apply, and their `copy` and destructuring
   stay useful. Rule 7 would gain one sentence: “A value whose structure is its definition (a pair of keys, an amount in
   a currency) may stay a data class, with the reason in its KDoc.”
2. **Convert all 167.** Rule 7 stays absolute, at the cost of hand-written equality for 22 types that won't change.

The sweep doesn't depend on this: the 22 are listed apart, and whichever is chosen applies to them alone. Until the
owner answers (lead's decision, 30 December 2026), the 22 come last within each of batches 1 to 5, so a batch can stop
before them, or take them in, without reordering anything else.

**2. The data classes the in-flight branches add (decided by the lead, 30 December 2026).**

| Branch | Type | Module |
|---|---|---|
| K6 | `HaltingState`'s `Counted` | core-domain |
| K6 | `RecordingProcessHalter`'s `Halt` | core-test-utils |
| K6 | `BoundedRecursivePatternRule.Violation` | json-utils |
| K9 | `ConfigurationProblem.UnreadableSource` and its `Position` | configuration-domain |
| Pulsar | `Releasing`, `Skip` and `Retry` (visibility to check; private ones don't count) | pulsar modules |

K9 wasn't running, so its new types (`UnreadableSource`, `Position`, and the later `SetTwiceInSource`) became plain
classes on its own branch. K6's and Pulsar's join the batch for their module, so no running job widens:

1. `Counted` and `Halt` join batch 1 (core-domain, and core-test-utils, which batch 1 takes in for them);
2. `BoundedRecursivePatternRule.Violation` joins batch 7 (json-utils);
3. Pulsar's three join batch 8, if they're public.

## How each type changes

1. **A plain class with equality written by hand.** `equals` compares the same properties the data class compared,
   `hashCode` combines them (`Objects.hash`), and `toString` keeps the data class's exact format (`Name(a=…, b=…)`)
   unless the type already writes its own. So nothing observable changes but `copy` and `componentN`. Log lines, test
   messages and assertions on text stay as they are. Where a data class already overrides `equals` for an array (the
   five cryptography and file types holding a `ByteArray`), the plain class keeps that override.
2. **`copy` callers construct the value instead,** passing the unchanged properties. No `with…` functions are added:
   six test callers of `SqlConnectionOptions.copy` are the only repeated use, and a constructor call says the same
   (principle 7).
3. **Destructuring callers** read the properties by name, except `CapturedLogs` (below).
4. **`CapturedLogs` keeps `component1` and `component2`** as explicit operators on the plain class. Its 48
   destructuring sites (`val (response, logs) = withCapturedLogs { … }`) are its main use. Explicit operators don't
   change when a property is added, so they don't run into rule 7's problem.
5. **Each batch's review** checks that equality is unchanged: the module's existing tests compare these values, and
   the review reads each hand-written `equals` against the old property list.

### Before batch 1: how a property is added without breaking callers

A plain class doesn't settle rule 7 by itself. Its public constructor takes every property, so adding one changes the
constructor's signature and breaks every compiled caller that constructs the type, exactly as with a data class
(API records review, 30 December 2026). The sweep's design must choose one of these before batch 1, and say how the
choice itself is staged:

| Option | How a property is added later | Staging the change now |
|---|---|---|
| 1. Keep the public constructor, and keep the old one when adding (recommended) | the new property comes with a default, and the previous constructor stays as a secondary one delegating to the new, so its JVM signature remains. The API records flag a removed constructor, so forgetting it fails the build | nothing to stage: the batches keep today's constructors, and callers keep calling them. The rule goes in the convention guide and in rule 7's text |
| 2. Companion factories, with an internal or private constructor | a factory gains an overload, or a parameter with a default plus `@JvmOverloads` | every caller that constructs a converted type moves to the factory in the same batch that hides the constructor. Tests construct these types widely, so each batch grows, or it's split in two (add factories and move callers, then hide constructors) |
| 3. Builders | a builder gains a setter | as option 2, and heavier for small values |

**Decided: option 1, with the hidden-constructor rule** (lead's decision, after the API records review, 30 December
2026). Many constructors already have default parameters (`Pagination.Arguments` has `continuationToken = null`),
and old callers that omitted such an argument link to the compiler's synthetic constructor
(`<init>(int, String, int, DefaultConstructorMarker)`). So:

1. **When a property is added, the old constructor stays with its defaults,** marked
   `@Deprecated(level = DeprecationLevel.HIDDEN)`, and delegates to the new primary constructor, passing the new
   property's default. The default is named once, as a private `val` in the companion (`const` where the type
   allows), and both constructors use it; a class without a companion gets a `private companion object`, so the
   record gains no public `Companion`. So old compiled callers and new source callers can't get different values.
   Overload resolution doesn't see hidden declarations, so Kotlin calls resolve to the new primary constructor with
   no ambiguity. The old JVM signatures stay for compiled callers, including its synthetic defaults
   constructor, `<init>(…, int, DefaultConstructorMarker)`. Dropping the defaults instead would remove that synthetic
   constructor (a binary break), and keeping a visible one would make calls that omit arguments ambiguous (a compile
   error).
2. **The new property goes last, with a default,** so every existing call, positional or named, still compiles
   against the new primary constructor. A property with no sensible default for old callers can't be added this way:
   it's a breaking change, and needs its own decision.
3. **A test per added property** calls the constructor without the new argument, positionally and with named
   arguments, so a call that stops compiling fails the build.
4. **The API records enforce the binary half:** they flag a removed constructor. Hidden declarations compile as
   synthetic, so the API records' functional test 8.7 confirms that a hidden constructor and its synthetic defaults
   constructor still appear in the record. That test lands before batch 1.
5. **If test 8.7 shows the record drops them** (lead's decision): the records can't enforce this rule, so the types
   that gain properties use companion factories with a private constructor (option 2) instead of hidden
   constructors.
6. **What only the source record catches:** reordering or renaming a kept constructor's parameters keeps its JVM
   signature when the types match, so the binary record misses it, while callers using named arguments or positional
   source break. Only the source record (the API records design's step 3) catches that.
7. **The trade-off, stated in the convention guide:** each added property leaves one hidden constructor in the class
   for good. That's how compatibility is kept, not a deprecation cycle: they're never removed.

Why option 1. It costs nothing now. It keeps the types' construction as readable as today. And the API
records make the one rule it depends on, never removing a constructor, a build failure rather than a review point.
Option 2 suits types whose construction should be validated or hidden anyway, and can be chosen for those one at a
time.

## Order and how the batches rebase

1. **Batches 1 to 5 can start now.** They touch only files that K6, Pulsar and K9 don't change. K6 changes
   core-domain's lifecycle files, but none of the data-class files in core-domain.
2. **Batches 6 and 7 wait for K6,** which changes `JsonSchema.kt`, `ExamplesSchemaComplianceRule.kt` and
   `HealthHttpDrivingAdapter.kt`, each of which holds data classes here.
3. **Batch 8 waits for Pulsar,** which changes `Topic.kt` (`Namespace`) and the messaging test utilities.
4. **Batch 9 waits for K9,** which adds two problem cases to `ConfigurationProblem.kt`.
5. **Batch 10 is pillar's own,** and can run with any swissknife batch. A batch whose swissknife types have pillar or
   service callers (2, 3 and 8) lands with a paired change in those repositories, at the same combined landing.
6. **Each batch is one module group:** 2 to 32 types, all with the same mechanical change, so one reviewer reads it in
   one sitting. One reviewer per batch is enough, since it's a plain change within a module, unless the batch carries
   callers in other repositories.

## Risks and opportunities, ranked

1. **No API record exists yet (rule 6).** Neither library keeps the binary and source API records rule 6 asks for. With
   them, each batch's diff would show exactly the `copy` and `componentN` functions it removes, and nothing else.
   **Decided:** the records land before batch 1, as their own change, designed in `api-records-design.md`.
2. **Equality by hand can drift.** A hand-written `equals` that misses a property passes every test that doesn't vary
   it. Each batch's review checks the property lists. A small test per batch, comparing values that differ in each
   property in turn, would catch a miss. **Decided:** the helper is written in batch 1, in `test-utils`, and every
   later batch uses it for the types it converts.
3. **Customers' `copy` calls break at compile time,** not silently. The workspace's callers are all listed, and outside
   callers get a compile error naming the removed function. That's the right failure, and a release note per batch
   names the types.
4. **`OpenApiField` holds a function** (`getter`), so its equality is by the function's identity. That's unchanged by
   the sweep, but worth a note in its KDoc, since a set of fields relies on it.
5. **`toString` kept in the data-class format** makes the change invisible in logs. It also keeps formats nobody chose.
   Each type could print a better one later, on its own.

## The types, by batch

Category 1: keep as a data class (decision 1). Category 2: likely to grow, so it becomes a plain class. Category 3: a
plain class whose callers in the workspace change, named.

### Batch 1: Leaf values, touched by nothing in flight

Also in this batch: the equality-checking test helper in `test-utils`, and K6's `Counted` (core-domain) and `Halt`
(core-test-utils) once K6 has landed, or in a follow-up batch if it hasn't.

Data classes: 28. Kept: 14. Plain classes: 13. Plain classes whose callers change: 1.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `Inline` | swissknife `core-domain` | 2 | it gains fields |
| `Remote` | swissknife `core-domain` | 2 | it gains fields |
| `InstanceInfo` | swissknife `core-domain` | 2 | it gains fields |
| `Semantic` | swissknife `core-domain` | 2 | it gains fields |
| `Page` | swissknife `pagination-domain` | 2 | pagination gains fields, such as a sort field or links |
| `Arguments` | swissknife `pagination-domain` | 2 | pagination gains fields, such as a sort field or links |
| `Information` | swissknife `pagination-domain` | 2 | pagination gains fields, such as a sort field or links |
| `SortOrder` | swissknife `pagination-domain` | 2 | pagination gains fields, such as a sort field or links |
| `Failed` | swissknife `readiness-domain` | 2 | a failure gains detail, such as its cause |
| `SqlConnectionOptions` | swissknife `sql-domain` | 3 | connection options gain fields; `copy(schemeLessURI = …)` in six swissknife tests: `FlywayDatabaseMigratorTests.kt:111`, `AccessTestSupport.kt:84`, `SqlCancellationTests.kt:270`, `ResolvedPostgresConnectionTests.kt:132` and `:305`, `PostgresFlywayMigratorTests.kt:158` |
| `SqlClientSettings` | swissknife `sql-postgres-access` | 2 | settings grow |
| `TransactionDefinition` | swissknife `sql-postgres-access` | 2 | settings grow |
| `DockerImage` | swissknife `security-scan` | 2 | a scan result gains fields as the scanner's report does |
| `Vulnerability` | swissknife `security-scan` | 2 | a scan result gains fields as the scanner's report does |
| `GenericCurrencyAmount` | swissknife `core-domain` | 1 | an amount is its units in a currency, by definition |
| `Simple` | swissknife `core-domain` | 1 | a version that is one name |
| `Configured` | swissknife `sql-postgres-access` | 1 | one setting's chosen value |
| `Configured` | swissknife `sql-postgres-access` | 1 | one setting's chosen value |
| `Limited` | swissknife `sql-postgres-access` | 1 | one setting's chosen value |
| `Limited` | swissknife `sql-postgres-access` | 1 | one setting's chosen value |
| `Configured` | swissknife `sql-postgres-access` | 1 | one setting's chosen value |
| `TypedNull` | swissknife `sql-postgres-access` | 1 | a null of one column type |
| `Entity` | swissknife `sql-postgres-pagination-utils` | 1 | a row is its primary key and its value |
| `AvroSchemaName` | swissknife `avro-schema-repository-domain` | 1 | Avro's full name is a namespace and a name |
| `FirstBytesAfter` | swissknife `test-utils` | 1 | a relay's pace is its one timing |
| `EachChunkAfter` | swissknife `test-utils` | 1 | a relay's pace is its one timing |
| `Trickling` | swissknife `test-utils` | 1 | a relay's pace is its one timing |
| `TestArgument` | swissknife `test-utils` | 1 | one named value |

### Batch 2: Correlation and client information, with pillar's four test callers

Data classes: 32. Kept: 4. Plain classes: 25. Plain classes whose callers change: 3.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `Agent` | swissknife `web-client-info-domain` | 2 | client information grows with the analyser |
| `ClientInfo` | swissknife `web-client-info-domain` | 2 | client information grows with the analyser |
| `Device` | swissknife `web-client-info-domain` | 2 | client information grows with the analyser |
| `LayoutEngine` | swissknife `web-client-info-domain` | 2 | client information grows with the analyser |
| `OperatingSystem` | swissknife `web-client-info-domain` | 2 | client information grows with the analyser |
| `Unauthenticated` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `Authenticated` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `UserAccount` | swissknife `correlation-core-domain` | 3 | the domain model grows; `copy(locale = null)` in pillar's `AccountAvroSerdeTests.kt:20` and `ActorAccountJsonSerializationTests.kt:22` |
| `External` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `Internal` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `ActorOnBehalf` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `DirectActor` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `ImpersonatingActor` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `Token` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `CredentialsBasedAuthentication` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `FederatedAuthentication` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `StatelessAuthentication` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `Customer` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `IdentityProvider` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `Origin` | swissknife `correlation-core-domain` | 3 | the domain model grows; `copy(ipAddress = null)` in pillar's `OriginAvroSerdeTests.kt:20` and `OriginJsonSerializationTests.kt:20` |
| `AccessContainer` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `FederatedSession` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `InvocationContext` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `IdempotencyContext` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `Toggles` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `ExternalInvocationTrace` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `InvocationTrace` | swissknife `correlation-core-domain` | 3 | the domain model grows; `copy()` in swissknife's `TraceTests.kt:24` |
| `Trace` | swissknife `correlation-core-domain` | 2 | the domain model grows |
| `BooleanToggleValue` | swissknife `correlation-core-domain` | 1 | a toggle's identity and its value |
| `DecimalToggleValue` | swissknife `correlation-core-domain` | 1 | a toggle's identity and its value |
| `EnumToggleValue` | swissknife `correlation-core-domain` | 1 | a toggle's identity and its value |
| `IntegerToggleValue` | swissknife `correlation-core-domain` | 1 | a toggle's identity and its value |

### Batch 3: Cryptography and swissknife's JWT settings

Data classes: 13. Kept: 2. Plain classes: 8. Plain classes whose callers change: 3.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `KeyPairArguments` | swissknife `cryptography-domain` | 2 | arguments and metadata gain fields as algorithms do |
| `Signature` | swissknife `cryptography-domain` | 3 | arguments and metadata gain fields as algorithms do; `copy` in `CryptographyTestSpecification.kt:130` |
| `Metadata` in `Signature.kt` | swissknife `cryptography-domain` | 3 | arguments and metadata gain fields as algorithms do; `copy` in `CryptographyTestSpecification.kt:130` |
| `KeyPairArguments` | swissknife `cryptography-domain` | 2 | arguments and metadata gain fields as algorithms do |
| `Metadata` in `CryptographicKey.kt` | swissknife `cryptography-domain` | 2 | arguments and metadata gain fields as algorithms do |
| `EncryptedData` | swissknife `cryptography-domain` | 2 | arguments and metadata gain fields as algorithms do |
| `Metadata` in `EncryptionMode.kt` | swissknife `cryptography-domain` | 2 | arguments and metadata gain fields as algorithms do |
| `Metadata` in `EncryptionMode.kt` | swissknife `cryptography-domain` | 2 | arguments and metadata gain fields as algorithms do |
| `SymmetricKeyWithEncapsulation` | swissknife `cryptography-domain` | 3 | arguments and metadata gain fields as algorithms do; destructured in `CryptographyTestSpecification.kt:42` (a published test specification's main source) |
| `KeyArguments` | swissknife `cryptography-domain` | 2 | arguments and metadata gain fields as algorithms do |
| `Configuration` in `JwtProcessor.kt` | swissknife `jwt-domain` | 2 | claims and settings grow with the protocol |
| `KeyPair` | swissknife `cryptography-domain` | 1 | a private key and its public key, by definition |
| `StringOrURI` | swissknife `jwt-domain` | 1 | JWT's StringOrURI is one string |

### Batch 4: Schema checkers, outside K6's files

Data classes: 19. Kept: 0. Plain classes: 19. Plain classes whose callers change: 0.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `NonCompliant` | swissknife `compliance-checker-domain` | 2 | a result gains detail |
| `NonCompliant` | swissknife `compliance-checker-domain` | 2 | a result gains detail |
| `MandatoryEnumDefaultSymbolRule` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryEnumDefaultSymbolRule.kt` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `MandatoryNamespacePrefixRule` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryNamespacePrefixRule.kt` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `NullNotFirst` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `MissingNullDefault` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `TopicEventUnionRule` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `TopicEventUnionRule.kt` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `UppercaseSchemaNameRule.kt` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `WhitelistedAlphabetFieldNameRule` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `WhitelistedAlphabetFieldNameRule.kt` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `WhitelistedAlphabetNamespaceNameRule` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `WhitelistedAlphabetNamespaceNameRule.kt` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `WhitelistedAlphabetSchemaNameRule` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `WhitelistedAlphabetSchemaNameRule.kt` | swissknife `avro-schema-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Invalid` | swissknife `openapi-parser` | 2 | an error gains detail, such as where it is |
| `Error` | swissknife `openapi-parser` | 2 | an error gains detail, such as where it is |

### Batch 5: Logging

Data classes: 2. Kept: 0. Plain classes: 1. Plain classes whose callers change: 1.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `LogEntry` | swissknife `logger-core` | 2 | a log entry gains fields |
| `CapturedLogs` | swissknife `logger-test-utils` | 3 | captured output gains parts; destructured at 48 sites: swissknife 19 (core-domain 6, logger-test-utils 4, readiness-domain 2, service-domain 2, web-api-utils 2, configuration-domain, micrometer-utils, pulsar-utils), pillar 9, element 15, modulith 5. Keep them unchanged with explicit `component1` and `component2` operators on the plain class |

### Batch 6: After K6 lands: the OpenAPI checker

Data classes: 25. Kept: 0. Plain classes: 25. Plain classes whose callers change: 0.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `OperationWithContext` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `OpenApiField` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `OperationWithMethod` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `ParameterWithLocation` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `FieldRulesViolation` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `DisallowReservedCharactersInParameterValuesRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `EnforceCamelCaseOperationIdRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `EnforceOperationDescriptionDifferentFromSummaryRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `MediaTypeWithName` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `ResponseBody` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Parameter` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `ExampleInfo` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `ForbiddenRequestBodyRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `LowercasePathNameRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryInfoFieldsRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryOperationFieldsRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryRequestBodyContentMediaTypesRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryRequestBodyDescriptionRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryRequestBodyRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryVersioningPathPrefixRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `WhitelistedAlphabetParameterNameRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `WhitelistedAlphabetPathNameRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `WhitelistedOpenApiVersionFieldRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `MandatorySuffixTextFieldRule` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatorySuffixTextFieldRule.kt` | swissknife `openapi-checking-checker` | 2 | a rule gains options and a violation gains detail, such as where it is |

### Batch 7: After K6 lands: the JSON checker and the web API

Data classes: 18. Kept: 0. Plain classes: 18. Plain classes whose callers change: 0.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `JsonSchema` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `ValidationFailure` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Property` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `DisallowConstKeywordRule.kt` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `DisallowRequiringUndeclaredPropertiesRule.kt` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `EnforcedAdditionalPropertiesValueRule` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `EnforcedAdditionalPropertiesValueRule.kt` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `MandatoryAdditionalPropertiesRule` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `MandatoryAdditionalPropertiesRule.kt` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `WhitelistedAlphabetFieldNameRule` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `Violation` in `WhitelistedAlphabetFieldNameRule.kt` | swissknife `json-utils` | 2 | a rule gains options and a violation gains detail, such as where it is |
| `InvalidRequest` | swissknife `web-api-domain` | 2 | a reason's facts grow |
| `RequestBodyTooLarge` | swissknife `web-api-domain` | 2 | a reason's facts grow |
| `ReceivedHttpFailure` | swissknife `web-api-utils` | 2 | configuration and results grow |
| `Configuration` in `HealthHttpDrivingAdapter.kt` | swissknife `web-api-utils` | 2 | configuration and results grow |
| `Configuration` in `HttpDrivingAdapter.kt` | swissknife `web-api-utils` | 2 | configuration and results grow |
| `Key` | swissknife `web-api-utils` | 2 | configuration and results grow |
| `TimerMeasurements` | swissknife `web-api-utils` | 2 | configuration and results grow |

### Batch 8: After Pulsar lands: events and messaging

Data classes: 13. Kept: 2. Plain classes: 10. Plain classes whose callers change: 1.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `ByValue` | swissknife `ddd-domain` | 2 | the event model grows |
| `ByIdAndCustomer` | swissknife `ddd-domain` | 2 | the event model grows |
| `Metadata` in `Event.kt` | swissknife `ddd-domain` | 2 | the event model grows |
| `Composite` | swissknife `ddd-domain` | 2 | the event model grows |
| `Reference` | swissknife `ddd-domain` | 2 | the event model grows |
| `Context` | swissknife `ddd-domain` | 2 | the event model grows |
| `Type` | swissknife `ddd-domain` | 1 | a happening's type is its name and its version |
| `Context` | swissknife `messaging-domain` | 2 | the messaging model grows |
| `OutboundMessage` | swissknife `messaging-domain` | 2 | the messaging model grows |
| `Namespace` | swissknife `messaging-domain` | 1 | a Pulsar namespace is a tenant and a name |
| `EventAndParentContext` | swissknife `messaging-test-utils` | 2 | a spy mirrors the messaging model, which grows |
| `ReceivedMessageSpy` | swissknife `messaging-test-utils` | 2 | a spy mirrors the messaging model, which grows |
| `EventFields` | pillar `avro-serialization-ddd` | 3 | an event's fields grow with the event model; destructured in examples' `TransactionEventAvroSerde.kt:27` |

### Batch 9: After K9 lands: configuration problems

Data classes: 6. Kept: 0. Plain classes: 6. Plain classes whose callers change: 0.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `MissingValue` | swissknife `configuration-domain` | 2 | a problem gains detail, such as the source that set a key (K9's finding 17) |
| `InvalidValue` | swissknife `configuration-domain` | 2 | a problem gains detail, such as the source that set a key (K9's finding 17) |
| `OutOfRange` | swissknife `configuration-domain` | 2 | a problem gains detail, such as the source that set a key (K9's finding 17) |
| `UnknownSetting` | swissknife `configuration-domain` | 2 | a problem gains detail, such as the source that set a key (K9's finding 17) |
| `NotAccepted` | swissknife `configuration-domain` | 2 | a problem gains detail, such as the source that set a key (K9's finding 17) |
| `SetTwice` | swissknife `configuration-domain` | 2 | a problem gains detail, such as the source that set a key (K9's finding 17) |

### Batch 10: pillar's own types

Data classes: 11. Kept: 0. Plain classes: 10. Plain classes whose callers change: 1.

| Type | Module | Category | Why, and the callers that change |
|---|---|---|---|
| `Access` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `Parameters` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `Authentication` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `Issuer` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `OpenIdConnectParams` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `Organization` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `Session` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `TargetApplication` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `Token` | pillar `jwt-domain` | 2 | claims and settings grow with the protocol |
| `User` | pillar `jwt-domain` | 3 | claims and settings grow with the protocol; `copy` in pillar's `AcmeJwtSchemeTests.kt:236`, `:256` and `:266` |
| `InvalidInvocationContext` | pillar `web-api-domain` | 2 | a reason's facts grow |

