# Change A: three designs for review

Written 28 December 2026, 19:07 GMT, for the design review of change A’s items 1, 5 and 7 (README items 1, 4 and
6), before any of them is coded. A fourth, shorter design covers a gap that item 8 ran into: the failure policy
the Trivy fix has to go through doesn’t exist yet.

## In short

1. **Strict JSON.** One pair of factories in `json-utils`, `JSONObject.parse(text)` and `JSONArray.parse(text)`, with
   `ByteArray` forms that also refuse invalid UTF-8. Every place that turns JSON text into org.json values calls them,
   not only the trust boundaries, with one listed exception. They throw org.json’s own `JSONException`. At HTTP
   boundaries that already becomes a 400; Pulsar wraps it in its `SchemaSerializationException`. A probe found a hole
   in org.json’s strict mode, which the factories close: a raw NUL character ends parsing, so
   `{"a":1}\u0000 anything` is accepted.
2. **Request-body size limit.** One setting, `service.request-body.max-size` (default `10MiB`), declared by
   `HttpDrivingAdapter.Configuration` beside the port. Swissknife already builds every endpoint server through
   `HttpApi`, so `HttpApi` enforces the limit itself, ahead of the caller’s filters. Every service then gets it
   without a filter chain having to remember it. A body over the limit gets a 413 and never reaches a handler.
   Change C passes the same value to pillar’s `GunZip`.
3. **Time zone from the caller.** Delete swissknife’s zone-reading helpers rather than re-shape them. Nothing in
   production calls them, and kotlinx-datetime 0.9 now has what they offered: `Clock.todayIn(zone)`,
   `context(timeZone) Clock.today()` and `LocalDate.yearMonth`. Callers pass the zone to the library. The Java clock
   adapter stops reading the machine’s zone and uses UTC.
4. **Failure policy (from item 8).** Code-style rule 43 asks every broad catch to go through one named failure
   policy, but no code in the workspace has one. I propose a small one in `kotlin-extensions`, used first by the
   Trivy scanner, with the other broad catches swept in a follow-up.

## 1. Strict JSON at the trust boundaries

### What changes for callers

1. **One way to parse JSON text.** `JSONObject.parse(text: String)`, `JSONObject.parse(bytes: ByteArray)`,
   `JSONArray.parse(text: String)` and `JSONArray.parse(bytes: ByteArray)` are companion extensions on org.json’s
   types. Kotlin 2.5 accepts them on Java classes; I compiled a probe in `json-utils` to check. So the call reads
   as a factory that may refuse (code-style rule 30), and completion finds it on the type. They live in
   `json-utils`, the lowest module that already exposes org.json as `api`, in a file named `JsonParsing.kt`.
2. **What they refuse:** anything RFC 8259 doesn’t allow. That means content after the value, unquoted or
   single-quoted keys and values, trailing commas, comments, other number notations (`0x1F`, `01`), duplicate keys,
   raw NUL characters and, in the `ByteArray` forms, invalid UTF-8. Standard JSON parses as before, including
   surrounding whitespace.
3. **How they refuse:** they throw org.json’s `JSONException`, with org.json’s message (for example
   `Strict mode error: Unparsed characters found at end of input text at 9 [character 10 line 1]`). The NUL check
   throws the same type. I don’t propose a new exception type. Every caller is a framework hook that needs an
   exception (an http4k lens, Pulsar’s `Schema.decode`, the header filter), none catches by type, and
   `JSONException` is already the library’s typed failure. A sealed-result form gets added when a caller has to
   branch on the outcome (principle 7).
4. **What a client sees:**
   1. *HTTP request bodies* (`Body.jsonObject()` and `Body.jsonArray()` in `http4k-utils`). http4k turns any exception
      in a lens’s mapping into a `LensFailure`, and the services’ `CatchLensFailure` answers 400. Malformed JSON already
      takes that path today. Strict parsing only widens what counts as malformed, and the schema check then sees exactly
      what the client sent.
   2. *The invocation-context header* (pillar). `GatewayInfoContextParsingFilter` already answers 400 to any
      exception from `fromHeaderValue`.
   3. *Pulsar JSON messages.* `decode` already wraps every failure in `SchemaSerializationException`, which consumers
      handle as an undecodable message today.

### Call sites

Swissknife (this change):

| Site | Today | Strict? |
|---|---|---|
| http4k-utils `BodyLensExtensions.kt:15` and `:18` (every JSON request body) | `JSONObject(text)`, `JSONArray(text)` | Yes: the trust boundary |
| pulsar-json-serialization `PulsarSchemas.kt:16` | `bytes.decodeToString()`, then lenient | Yes, through the `ByteArray` form, so invalid UTF-8 is refused rather than turned into U+FFFD |
| http4k-utils `ResponseExtensions.kt:11` and `:13` (`bodyJsonObject`, `bodyJsonArray`) | lenient | Yes: a client reading our own servers’ answers should catch a serializer bug, not mask it |
| jwt-jose4j-processor `JoseJwtAdapter.kt:13` (claims from a token) | lenient over jose4j’s re-serialisation | Yes, for one rule everywhere; no behaviour change, as jose4j writes standard JSON |
| json-utils `JsonSchemaUtils.kt:17` (schemas from resources) | lenient | Yes: a malformed schema file fails at load instead of loading half |
| openapi-checker `ExamplesSchemaComplianceRule.kt:118`, openapi-validator `ResponseJsonBodyValidator.kt:76` (is this text JSON?) | lenient guess | Yes: lenient mode reads `{a: b}` as an object. The second goes away if item 3’s spike deletes the validator |
| logger `DefaultFormatToString.kt:22`, logger-json-formatter `DefaultFormatToJson.kt:28` (embed a context value as JSON if it is JSON) | lenient guess | Yes. I disagree with the analysis here: strict only narrows what gets embedded as an object, and anything else is logged verbatim as text, which is more faithful. Still best-effort: failure falls back to the text |
| jwt-test-utils `ClaimsTestFactory.kt:6` | lenient | Yes |
| security-scan `TrivyImageScanner.kt:251` | lenient, on purpose | **No.** It scans the output for the first `{` that begins a Trivy report and parses from there to the end of the output, so it depends on org.json ignoring the log lines after the JSON. That’s our own tool’s output, not a trust boundary. Stays as is, with a one-line comment giving the reason |

Outside swissknife (change C moves these once this release is published):

| Repo | Site |
|---|---|
| pillar | `web/api/utils/.../InvocationContextHeaderValue.kt:15`: the header, through the `ByteArray` form (base64url bytes, then UTF-8) |
| pillar | `correlation/logging/test/utils/.../LogsAssertions.kt:38` and `:42` |
| element-service | `compliance-plan-outputs-manager/.../filters/StandardsFilter.kt:35` and `RequirementsFilter.kt:36`: base64 cursor values from query parameters, a trust boundary |
| element-service | `.../operations/CompliancePlansOperations.kt:46` (a stored JSON column), `migrator/postgres/domain/.../IdModule.kt:25` and `Serialization.kt:8` (Jackson’s re-serialisation) |
| element-service, modulith | `shared/correlation/logging/test/utils/.../InvocationContextLogAssertions.kt:25` |
| tools | `license-audit/.../LicenseAudit.kt:228` and `:458` (its own cache and SBOM files): optional, low value |

### Tests, each failing before the change

1. `JsonParsingTests` (json-utils), parameterised, one named case each:
   1. refused: trailing content, a second value, an unquoted key, a single-quoted value, a trailing comma, a hex number,
      a leading zero, a comment, a duplicate key, a NUL followed by content, invalid UTF-8 bytes, an array where an
      object is expected;
   2. accepted: surrounding whitespace, nesting, escapes, a number beyond `Double`.
2. `BodyLensExtensionsTests`: a body with trailing content is refused with a `LensFailure`. Today it succeeds.
3. Pulsar JSON schema: decoding a message with trailing content throws `SchemaSerializationException`. Today it
   decodes.
4. `ResponseExtensions`: reading a response body with trailing content throws.

### Follow-ups, proposed and not in change A

1. A style check (change B, gradle-plugins) that refuses `JSONObject(String)` and `JSONArray(String)`, with the Trivy
   site as its one listed exception (“the build refuses the roundabout spellings it knows”).
2. The principle, for the owner’s principles doc: “JSON text is parsed strictly, through one factory; the only
   lenient parse is one that deliberately reads a prefix, listed with its reason.”

### Open question for the review

1. The analysis scoped strict parsing to trust boundaries. I recommend every JSON parse, minus the listed exception:
   one rule needs no judgement per site and can be checked by the build. Is the logger change acceptable?

## 2. One request-body size limit

### What changes for callers

1. **The setting.** `service.request-body.max-size` is declared by `HttpDrivingAdapter.Configuration`
   (web-api-utils), beside `requestedPort`, which pillar’s `EndpointHttpDrivingAdapter` already reads through
   `Configuration.from(environment)`. So it reaches every service with no new plumbing. It defaults to `10MiB`, the
   cap http4k already puts on gzipped bodies, so the only behaviour a client sees change is a 413 for an
   uncompressed body over 10 MiB. Today such a body is read whole, with no limit. `Configuration.from` refuses an
   unreadable value at start-up, naming the key, as every key does.
2. **Its type.** Sizes carry their unit, as durations do (configuration rule 3): `10MiB`, `512KiB`, `1GiB` or `2048B`,
   in binary units, whole numbers only. A bare number is refused. The key type is a new
   `EnvironmentKey.sizeInBytes()`, parsing to a `Long` count of bytes. In code the value is named
   `maximumRequestBodySize`, and its KDoc says it counts bytes. I chose not to introduce a byte-size type: there’s
   one setting, and principle 7 says to add the type when a second appears. *Alternative:* `EnvironmentKey.int()` in
   bytes (its doc already says “such as a size”). It’s cheaper, but `10485760` is a magic number in a file, which
   configuration rule 3 argues against.
3. **Where it’s enforced.** In `HttpApi`, the server swissknife builds for every set of endpoints (pillar’s
   `mainHttpApi` calls it). The limit filter runs outermost, before the caller’s request filter. *Why there and
   not in pillar’s filter chains:* one place every endpoint server passes through, so no chain can forget it. The
   gateway has no `GunZip` and no limit today, and gets the limit as soon as its server is built from endpoints.
   Health servers aren’t limited: they serve only `GET`s and read no body.
4. **Required, not defaulted, in code.** `HttpApi`’s endpoint constructor and `mainHttpApi` gain a required
   `maximumRequestBodySize: Long` (configuration rule 5: production factories take their settings as required
   parameters). `HttpDrivingAdapter.Configuration` gains the field with no default, so code constructing it directly
   must choose. That’s a source break for pillar, which change C fixes.
5. **What the filter does:**
   1. A declared `Content-Length` over the limit gets a 413 straight away, without reading the body.
   2. Otherwise the filter reads at most one byte past the limit. More than the limit gets a 413; anything within it
      becomes the request body, held in memory.

   The answer is `413 Content Too Large` with a `text/plain` body naming the limit (`the request body is over the
   limit of 10485760 bytes`). The handler is never called. No log line, so oversized requests can’t flood the logs.
   *Why buffer:* every endpoint here reads its body whole through a lens anyway, so holding at most the limit costs
   nothing new. A limit that fails the stream mid-read would surface inside the lens, and http4k turns any exception
   there into a `LensFailure`, which is a 400, not a 413. The same reason rules out Jetty’s `SizeLimitHandler`,
   besides http4k replacing `server.handler`.
6. **Change C:** pillar passes `configuration.maximumRequestBodySize` to `mainHttpApi`, and to
   `RequestFilters.GunZip(maxDecompressedSize = …)` in `StandardHttpFilter`, so a decompressed body obeys the same
   limit. The gateway’s server, wherever it’s assembled, gets it through `HttpApi`.

### Trade-offs to name

1. A 413 answered before the caller’s filters isn’t counted by the request timer pillar installs. Counting it would
   mean putting the limit inside the caller’s chain, where a chain could leave it out.
2. Streaming uploads larger than the limit become impossible through `HttpApi`. No endpoint streams today.

### Tests, each failing before the change

1. `HttpApiTests`, with the server started as deployed and called by a plain HTTP client over loopback:
   1. a body of exactly the limit reaches the handler, byte for byte;
   2. a body over the limit with `Content-Length` gets a 413, and the handler records no call;
   3. a chunked body over the limit gets a 413, and the handler records no call.
2. `HttpDrivingAdapter.Configuration`: a configured size changes the limit (configuration rule 5), and an unreadable
   size is refused at start-up, naming the key.
3. `sizeInBytes` parsing: each unit, refusal of a bare number, of a fraction, of a negative, and of a value
   overflowing `Long`.

### Open questions for the review

1. Is `10MiB` the right default? JSON commands are small, so `1MiB` would be safer. `10MiB` changes nothing for
   gzipped clients and is the less surprising first step.
2. Units in configuration for sizes: adopt as a principle beside “durations carry units”?

## 3. Take the time zone from the caller

### What exists, and who calls it

1. kotlin-extensions `ClockExtensions.kt`: `Clock.localDateTime(timeZone = system)`, `Clock.localDate(…)`,
   `Clock.localTime(…)`, the three same-named properties (system zone), and `Clock.toJavaClock()`, whose adapter
   reads `ZoneId.systemDefault()`.
2. core-domain `MonthAndYear.kt`: `Clock.monthAndYear(timeZone = system)` and `LocalDate.monthAndYear`.
3. core-utils `TimeGenerator.kt`: `TimeGenerator.monthAndYear(timeZone = system)`.
4. Callers across the workspace: none in production. In pillar, `MonthAndYearAvroSerdeTests` calls `clock.localDate()`
   five times. In element-service, two test factories (`StandardTestFactories.kt:14` and
   `PublicationTestFactories.kt:15`) call `time.monthAndYear()` for a default publication date. `javaClock` feeds only
   http4k’s request timer, which reads instants.

### Proposal: delete them, and use the library

1. **Delete** `Clock.localDateTime`, `Clock.localDate` and `Clock.localTime` (functions and properties),
   `Clock.monthAndYear`, `LocalDate.monthAndYear` and `TimeGenerator.monthAndYear`. kotlinx-datetime 0.9.1 has each
   one we use, checked in its sources jar: `Clock.todayIn(timeZone)`, `context(timeZone: TimeZone) Clock.today()`,
   `LocalDate.yearMonth`, and `now().toLocalDateTime(timeZone)` for the rest. Its docs make injecting the zone “a
   strict requirement” for library code. That clears all four deprecation warnings and the static reads of the system
   zone (architecture rule 19), and adds nothing for us to own (architecture rule 23).
2. **How callers pass the zone:** to the library, in its own shape. A test that wants today picks its zone
   explicitly, `clock.todayIn(TimeZone.UTC)`, so it no longer depends on the machine (test-style rule 8). Production
   code that ever needs a local date takes the zone as a context parameter, `context(timeZone: TimeZone)`. That’s the
   library’s own shape, and an ambient capability beside the clock (code-style rule 23). It asks for both
   (`context(time: TimeGenerator, timeZone: TimeZone)`), never a zone folded into `TimeGenerator` (code-style rule
   22). The assembly puts it in scope once: from a typed setting, or from `TimeZoneContext.System.currentTimeZone()`
   in the starter, the one place allowed to read the system. Nothing needs that yet, so nothing is built for it
   (principle 7).
3. **The Java clock adapter’s zone becomes UTC,** fixed and documented. It’s an instant source for Java APIs (http4k’s
   timer). A zone taken from the machine would make anything formatting local times from it differ by host. A
   parameter for the zone gets added if a Java caller ever needs a local zone.
4. **Change C’s callers:**
   1. pillar `MonthAndYearAvroSerdeTests` uses `clock.todayIn(TimeZone.UTC).yearMonth`.
   2. element-service’s two factories default the publication date to a random `YearMonth` from the test’s random
      generator instead of the current month. That’s random, valid test data (test-style rule 5), and the default
      stops reading the clock at all. Neither factory’s callers needs a zone in scope, which avoids threading a
      context parameter through about 16 test files.

### Alternative considered

Keep swissknife wrappers, re-shaped to take the zone as a context parameter:
`context(timeZone: TimeZone) fun TimeGenerator.currentYearMonth()`. It keeps a “current month” utility, but every
caller of the two element-service factories, and of their callers, would need a zone in scope. That’s about 16 files,
for wrappers over a one-line library call. I recommend against it.

### Tests

1. `Clock.toJavaClock()` has UTC as its zone. Today it fails on any machine whose zone isn’t UTC, which includes the
   owner’s.
2. The deletions need no behaviour tests. The build proves nothing in swissknife still calls them. Change C’s compile
   proves the same for pillar and element-service.

## 4. A named failure policy (raised by item 8)

1. **The gap.** Code-style rule 43: “one named failure policy catches: it passes the runtime’s own fatal failures …
   and cancellation on, and translates the rest. Every broad catch goes through it.” No module in the workspace
   declares one. Swissknife has at least eight hand-written broad catches in main code, besides `runCatching` used as
   a catch-all. Examples: `CatchAndLogErrorsRequestFilter.kt:17`, `ReadinessProbes.kt:115`,
   `PulsarReadinessCheck.kt:27`, `PostgresReadinessCheck.kt:29`, `LoggingNameResolver.kt:25`,
   `LocationBasedOpenApiProvider.kt:48`, `Version.kt:50`, and both `PulsarSchemas.kt`. So item 8’s instruction that
   the Trivy stop “must go through the failure policy” has nothing to go through yet.
2. **Proposal.** A small policy in `kotlin-extensions`, the lowest module every other depends on:
   `inline fun <RESULT> catchingFailures(block: () -> RESULT): Result<RESULT>`. It rethrows `VirtualMachineError`,
   `LinkageError` and `CancellationException`. For an `InterruptedException`, it restores the interrupt flag before
   returning the failure. Everything else becomes a failed `Result`. It gets one test per kind.
3. **The Trivy site.** `container.stop()` in `scanOnce`’s `finally` goes through it. A failed stop is added as a
   suppressed failure to a failed attempt’s cause (code-style rule 3: closing keeps the first failure and suppresses
   later ones onto it). After a successful scan, it’s printed as the scanner prints its other notices, since the
   report is valid and Testcontainers’ reaper removes the container.
4. **Sweep.** The other broad catches move onto the policy in a follow-up change, with a style check refusing a bare
   catch of `Throwable` or `Exception` and `runCatching` outside it (change B). I haven’t started the Trivy site
   while this waits for review. The other four return-value sites of item 8 are going ahead.
