# Review guide: the tests’ diffs

> Companion to [REVIEW-GUIDE.md](REVIEW-GUIDE.md) (“Tests to review”); written 30 December 2026, brought up to
> batch K at 23:15 UTC and to batch L on 31 December 2026, 00:27 UTC. For each test there it shows the important lines, copied from the source at the commit named above each
> block. A changed test shows its old and new lines (`-`/`+`). A new test shows its key lines as `+`, since there is
> no before. Where the test pins a main-code change, the main-code lines follow, before and after. `…` marks elided
> lines. “main” means the branch head at batch L: swissknife `4c6a13bb`, pillar `5235407`,
> element-service-example `54ede89`, gradle-plugins `c7c79ba`. Since then, swissknife 1.0.115 and pillar 1.0.78 turned
> many of these tests into plain `suspend fun` tests (REVIEW-GUIDE.md, section 20); their names and assertions are
> unchanged.

## HTTP

<a id="t1"></a>
### 1. Request bodies over the limit get 413

swissknife `390269fc`, `RequestBodySizeLimit.kt` (main code, new):

```diff
+internal class RequestBodySizeLimit(private val maximumSize: Long) : Filter {
+    private val bytesToRead = Math.toIntExact(Math.addExact(maximumSize, 1))
+    override fun invoke(next: HttpHandler): HttpHandler = { request ->
+        when (val body = request.bodyWithinLimit()) {
+            null -> overTheLimit()
+            else -> next(request.body(body))
+        }
+    }
…
+        val declaredSize = header("Content-Length")?.toLongOrNull()
+        if (declaredSize != null && declaredSize > maximumSize) { return null }
+        val bytes = body.stream.use { stream -> stream.readNBytes(bytesToRead) }
+        return if (bytes.size > maximumSize) null else Body(ByteBuffer.wrap(bytes))
```

swissknife `390269fc`, `HttpApiTests.kt` (test, new):

```diff
+        fun `declaring a body over the maximum size`() {
+            val status = send(headers = "Content-Length: ${maximumSize + 1}", body = ByteArray(0))
+            assertThat(status).isEqualTo(413)
+            assertThat(receivedBodies).isEmpty()
+        }
```

pillar `189df93`, `ErrorsEndpointHttpTestSpecification.kt` (test, changed; the three over-the-limit cases had been added
in `a416a5c` asserting status only):

```diff
-        assertThat(response.status).isEqualTo(Status.Companion.REQUEST_ENTITY_TOO_LARGE)
+        assertThat(response).isFailure(HttpFailure.Refused.requestBodyTooLarge(maximumSizeInBytes = maximumRequestBodySize))
```

Before, http4k capped only gzipped bodies, so a plain body of any size reached the handler. Now every server built
from endpoints answers 413 to a body over `request.body.max.size` before any filter runs: at once on the declared
length, otherwise after reading one byte past the limit. The plan’s item 4 asked for one size limit, and K-b later
turned the plain-text 413 into the typed problem the pillar assertion now checks.

<a id="t2"></a>
### 2. A gzipped body must be one well-formed member

pillar `edca4c3`, `GunZipWithinLimit.kt` (main code):

```diff
-import java.util.zip.GZIPInputStream
+import java.util.zip.Inflater
…
-            GZIPInputStream(body.stream).use { stream -> stream.readNBytes(bytesToRead) }
+        val inflater = Inflater(true)
…
+            val trailerStart = size - TRAILER_SIZE
+            if (littleEndianInt(trailerStart) != checksum || littleEndianInt(trailerStart + 4) != bytes.size.toLong()) return Decompression.NotOneGzipMember
```

pillar `edca4c3`, `StandardHttpFilterTests.kt` (test, new):

```diff
+    fun `a gzipped body of many empty members is refused with 400 before the handler reads it`() {
…
+        val emptyMember = ByteArray(0).gzipped()
+        val manyEmptyMembers = ByteArray(emptyMember.size * 20_000) { index -> emptyMember[index % emptyMember.size] }
+        val response = handler(Request(POST, "/things").header("Content-Encoding", "gzip").body(Body(ByteBuffer.wrap(manyEmptyMembers))))
+        assertThat(response.status).isEqualTo(BAD_REQUEST)
+        assertThat(response.bodyString()).isEqualTo(NOT_ONE_GZIP_MEMBER)
+        assertThat(handlerCalled).isFalse()
```

The JDK’s `GZIPInputStream` reads concatenated members, so a body of thousands of empty members kept it busy within
the size limit. Now exactly one member is accepted, its checksum and length checked against the trailer, with nothing
after it. The commit says no HTTP client sends several members.

<a id="t3"></a>
### 3. Malformed JSON is refused, and refusals never quote the text

swissknife `5df31855`, `BodyLensExtensions.kt` (main code):

```diff
-/** Creates a body lens spec for JSON objects with `application/json` content type. */
+/** Creates a body lens spec for a JSON object with `application/json` content type, reading the body's bytes and refusing anything [JSONObject.parse] refuses. */
```

swissknife `5df31855`, `JsonParsingTests.kt` (test, new):

```diff
+        fun `attempting to parse text that isn't standard JSON`(text: TestArgument<String>) {
+            val attempt = runCatching { JSONObject.parse(text.value) }
+            assertThat(attempt).failedThrowing<JSONException>()
+        }
+        private fun nonStandardTexts() = parameterizedTestArguments(
+            "content after the object" to """{"a":1} trailing""",
+            "an unquoted name" to """{a:1}""",
+            "a trailing comma" to """{"a":1,}""",
+            "a duplicate name" to """{"a":1,"a":2}""",
…
```

swissknife `d539f005`, `JsonParsingTests.kt` (test, new):

```diff
+        fun `attempting to parse an object that repeats a name`() {
+            val attempt = runCatching { JSONObject.parse("""{"a":1,"a":2}""") }
+            assertThat(attempt).failedThrowing<JSONException>().prop(Throwable::message).isEqualTo("not standard JSON: an object repeats a name at line 1, column 11")
+        }
```

pillar `0ad648e`, `InvocationContextHeaderValue.kt` (main code) and `GatewayInfoContextParsingFilterTests.kt` (test,
new):

```diff
-    val json = Base64.getUrlDecoder().decode(value).decodeToString().let(::JSONObject)
+    val json = JSONObject.parse(Base64.getUrlDecoder().decode(value))
…
+        val json = InvocationContext.authenticated().let(InvocationContext.jsonSerde::serialize).toString() + " and more"
+        val request = Request(GET, "/").header(headerName, Base64.getUrlEncoder().withoutPadding().encodeToString(json.toByteArray()))
+        val response = handler(request)
+        assertThat(response.status).isEqualTo(BAD_REQUEST)
+        assertThat(response.status.description).contains("not standard JSON")
```

pillar main `5235407`, the same test today (later commits moved the reason from the status line into a typed body):

```diff
+        assertThat(response.status).isEqualTo(BAD_REQUEST)
+        assertThat(response.receivedFailure(HttpFailure.acmeJsonSerde).failure).isEqualTo(refusal)
+        assertThat(logs.single().message).contains("not standard JSON")
```

org.json, even in strict mode, accepted trailing garbage, unquoted keys and trailing commas, and its messages quoted
the text. A Jackson streaming pass now refuses anything RFC 8259 doesn’t allow before org.json builds the value, and
the refusal names the kind and position only. This was the plan’s top-ranked item (strict JSON at trust boundaries).

<a id="t4"></a>
### 4. Numbers written as text, and numbers that would narrow, are refused

swissknife `05681c95`, `JsonExtensions.kt` (main code) and `JsonExtensionsTests.kt` (test, new):

```diff
+// Only a JSON number is read, never text: building a number from text takes time growing with the square of its length (about 20 s for a million digits).
…
-    val value = optBigDecimal(field, null)
+    val value = (opt(field) as? Number)?.toBigDecimalOrNull()
…
-fun JSONObject.getIntArrayOrNull(key: String): List<Int>? = getArrayOrNull(key)?.map { BigDecimal(it.toString()).intValueExact() }
…
+            val json = JSONObject().put("count", "42")
+            val result = catchingFailures { json.getIntOrNull("count") }
+            assertThat(result).failedThrowing<IllegalArgumentException>().hasMessage(NOT_AN_INT)
```

pillar `f4e6ba4`, the month-and-year serde (main code and test, new):

```diff
-        val year = getInt(Fields.YEAR)
+        val year = getRequiredInt(Fields.YEAR)
…
+    fun `a year beyond the range of an Int is refused, not wrapped into range`() {
+        val yearWrappingTo2024 = (1L shl 32) + 2024
+        val json = jsonSerde.serialize(YearMonth(year = 2024, month = Month.JANUARY)).put("year", yearWrappingTo2024)
+        val result = runCatching { jsonSerde.deserialize(json) }
+        assertThat(result).failedThrowing<ArithmeticException>()
+    }
```

element-service-example `72a4cf6` and `df91540`, `IndexJsonSerde` (main code) and `IndexJsonSerdeTests.kt` (test, new):

```diff
-        return Index(getInt(Fields.VALUE))
+        return Index(getRequiredInt(Fields.VALUE))
…
+        val valueWrappingTo3 = (1L shl 32) + 3
+        val json = Index.jsonSerde.serialize(Index(3)).put("value", valueWrappingTo3)
+        assertFailure { Index.jsonSerde.deserialize(json) }.isInstanceOf(ArithmeticException::class)
…
+    fun `an index with a fraction is refused, not truncated`() {
+        val json = Index.jsonSerde.serialize(Index(3)).put("value", BigDecimal("3.5"))
+        assertFailure { Index.jsonSerde.deserialize(json) }.isInstanceOf(ArithmeticException::class)
```

`optBigDecimal` parsed text, so `"42"` read as 42. Building a number from a long text is quadratic, and K5 found about
20 s for a million digits. org.json’s `getInt` wraps a value beyond `Int` and truncates a fraction. Both are now
refused by name, which was part of change C (silent number narrowing).

<a id="t5"></a>
### 5. Every refusal is an `application/problem+json` body

swissknife `14a5980a`, `HttpFailureResponses.kt` (main code) and `HttpFailureResponsesTests.kt` (test, new):

```diff
+fun Response.Companion.failure(failure: HttpFailure.Declared, serializer: JsonSerializer<HttpFailure>): Response = Response(failure.status).body(serializer.serialize(failure)).contentType(ContentType.APPLICATION_PROBLEM_JSON)
…
+        val failure = RequestBodyTooLarge(maximumSizeInBytes = 1024)
+        val response = Response.failure(failure, HttpFailure.jsonSerde)
+        assertThat(response.status).isEqualTo(Status.REQUEST_ENTITY_TOO_LARGE)
+        assertThat(response.header("Content-Type")).isEqualTo("application/problem+json")
+        assertThat(JSONObject(response.bodyString()).toMap()).isEqualTo(HttpFailure.jsonSerde.serialize(failure).toMap())
```

pillar `189df93` (main code, then test, changed):

```diff
-        apiError(code = ErrorCode.AuthenticatedAccessRequired)
+        Response.acmeFailure(HttpFailure.Refused.authenticatedAccessRequired)
…
-        assertThat(response).isApiErrorWithCode(code = ErrorCode.AuthenticatedAccessRequired)
+        assertThat(response).isFailure(HttpFailure.Refused.authenticatedAccessRequired)
-        assertThat(response.status).isEqualTo(Status.Companion.UNSUPPORTED_MEDIA_TYPE)
+        assertThat(response).isFailure(HttpFailure.Refused.unsupportedMediaType)
-        assertThat(response.status).isEqualTo(Status.Companion.BAD_REQUEST)
+        assertThat(response).isFailureOf<InvalidRequest>().prop(InvalidRequest::failures).all {
+            isNotEmpty()
+            each { failure -> failure.prop(InvalidRequest.Failure::location).isEqualTo("body") }
+        }
```

Refusals were `ApiError` JSON, plain text or empty bodies, and the shared tests checked only statuses. Every 4xx and
5xx is now an RFC 9457 problem with a stable reason name, a code and an effect, and the tests check the typed body.
The reason is K-b: errors as codes with parameters, which api-and-sdk-design rule 14 asks for.

<a id="t6"></a>
### 6. Jetty’s own error page is gone

swissknife `6f58ed0c`, `JettyLoomServer.kt` and `ProblemJsonErrorHandler.kt` (main code):

```diff
+    errorHandler = ProblemJsonErrorHandler
+    addConnector(ServerConnector(this, HttpConnectionFactory(HttpConfiguration().apply { sendServerVersion = false })).apply {
…
+internal object ProblemJsonErrorHandler : Request.Handler {
```

swissknife `6f58ed0c`, `HttpApiTests.kt` (test, new):

```diff
+        fun `a request Jetty refuses itself is answered with its status alone, echoing nothing and naming no server`() {
+            val response = exchange("GET /bad${FatallyFailingEndpoint.SECRET} HTTP/1.1\r\nHost: localhost\r\nA header without a colon\r\nConnection: close\r\n\r\n")
+            assertThat(response.status).isEqualTo(400)
+            assertThat(response.body).isEmpty()
+            assertThat(response.text).doesNotContain(FatallyFailingEndpoint.SECRET)
+            assertThat(response.text.lowercase()).doesNotContain("jetty")
+            assertThat(response.header("Server")).isNull()
+        }
```

Jetty’s own page showed the failure’s class and message, echoed the URI and named Jetty’s version. Jetty’s errors are
now the fixed `http.server-failed` body, or the status alone, with no `Server` header. This came from K-b’s reviews and
landed with K5.

<a id="t7"></a>
### 7. A fatal failure while serving halts the process

swissknife `6cd331e8`, `FatalFailureHaltingHandler.kt` (main code, new):

```diff
+internal class FatalFailureHaltingHandler(handler: Handler, private val halter: ProcessHalter) : Handler.Wrapper(handler) {
+    override fun handle(request: Request, response: Response, callback: Callback): Boolean = rethrowingAfter({ failure -> if (failure.isFatal) halter.halt(failure, request.servingCircumstances()) }) {
+        super.handle(request, response, callback)
+    }
+    private fun Request.servingCircumstances(): String = "serving $method ${httpURI.path}"
```

swissknife `6cd331e8`, `HttpApiFatalFailureTests.kt` (test, new):

```diff
+        val response = serving(halter, endpoints = setOf(FailingEndpoint("/fatal") { throw NoClassDefFoundError("missing") })) { exchange("GET /fatal?token=secret HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n") }
+        assertThat(response.status).isEqualTo(500)
+        assertThat(halter.halts).single().given { halt ->
+            assertThat(halt.reason).isInstanceOf<NoClassDefFoundError>()
+            assertThat(halt.circumstances).isEqualTo("serving GET /fatal")
+        }
…
+    fun `an exception in an endpoint doesn't halt`() {
+        val response = serving(halter, endpoints = setOf(FailingEndpoint("/broken") { throw IllegalStateException("broken") })) { exchange("GET /broken HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n") }
+        assertThat(response.status).isEqualTo(500)
+        assertThat(halter.halts).isEmpty()
```

Jetty catches every `Throwable` and keeps serving. A `NoClassDefFoundError` or a stack overflow left a process failing
some requests while reporting ready. Now the outermost handler hands any fatal failure to the process’s halter, naming
the method and path but never the query. This is K6.

<a id="t8"></a>
### 8. OpenAPI: Swagger 2 refused, and a response without `Content-Type` is a contract failure

swissknife `1126be67`, the validator’s `build.gradle.kts` and `OpenApiParserTest.kt` (test, new):

```diff
+        exclude(group = "io.swagger.parser.v3", module = "swagger-parser-v2-converter")
-    constraints {
-        // The validator's Swagger 2 converter reaches swagger-core 1.6, which asks for an older Guava than the catalog's; nothing else here uses Guava.
-        api(libs.guava)
-    }
…
+    fun `a Swagger 2 specification is refused, since only OpenAPI 3 is supported`() {
+        val swagger2 = """
+            swagger: "2.0"
…
+        val result = runCatching { parser.parseContent(swagger2) }
+        assertThat(result).failedThrowing<OpenApiParser.ParseException>()
```

swissknife `78cf20cc`, the response validator (main code) and `Http4kResponseBodyOpenApiValidationTests.kt` (test,
changed):

```diff
-    private val responseValidator: OpenApiInteractionValidator = OpenApiInteractionValidator.createFor(openApi).withLevelResolver(levels).withRejectUnknownResponseHeaders(rejectUnknownResponseHeaders).build()
+    private val responseValidator: OpenApiInteractionValidator = OpenApiInteractionValidator.createFor(openApi).withLevelResolver(levels).withCustomResponseValidation(ContentTypeRequiringResponseValidator).withRejectUnknownResponseHeaders(rejectUnknownResponseHeaders).build()
…
-    fun `are confirmed valid when a body sent without a content type matches the schema of the accepted type`() {
+    fun `are rejected as invalid when a body matching the schema of the accepted type is sent without a content type`() {
-        assertThat(report).hasNoErrors()
+        assertThat(report).containsOnly(ValidationReportError.Response.MissingContentType)
…
-        assertThat(report).containsOnly(ValidationReportError.Response.Body.MissingRequiredField)
+        assertThat(report).containsExactlyInAnyOrder(ValidationReportError.Response.MissingContentType, ValidationReportError.Response.Body.MissingRequiredField)
-        assertThat(report).hasExactlyOneErrorWithKey(ValidationReportError.Response.InvalidJson.key)
+        assertThat(report).containsExactlyInAnyOrder(ValidationReportError.Response.MissingContentType, ValidationReportError.Response.InvalidJson)
```

The Swagger 2 converter brought swagger-core 1.6 and Guava; dropping it was the owner’s decision, and a Swagger 2 spec
is now refused (all 14 workspace specs were 3.1). Before K2, a response body sent without `Content-Type` was checked
against the accepted type and could pass. A contract test thus accepted a response the spec doesn’t describe. It is
now reported as `MissingContentType`.

<a id="t9"></a>
### 9. IPv6 clients are accepted; ambiguous IPv4 forms stay refused

swissknife `bde2150f`, `IpAddress.kt` (main code) and `IpAddressTests.kt` (test, new):

```diff
-import com.google.common.net.InetAddresses
-        fun create(rawIpAddress: String): IpAddress = when (val ipAddress = InetAddresses.forString(rawIpAddress)) {
+        fun create(rawIpAddress: String): IpAddress = when (val ipAddress = rawIpAddress.toInetAddress()) {
+        private val UNAMBIGUOUS_IPV4 = Regex("""(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}""")
…
+            return InetAddress.ofLiteral(this)
…
+    @CsvSource("::1, 0:0:0:0:0:0:0:1", "2001:DB8::1, 2001:db8:0:0:0:0:0:1", "::1.2.3.4, 0:0:0:0:0:0:102:304", "fe80::1%1, fe80:0:0:0:0:0:0:1%1", "[::1], 0:0:0:0:0:0:0:1", "[fe80::1%1], fe80:0:0:0:0:0:0:1%1")
+    fun `attempting to create an IP address from an IPv6 literal`(literal: String, expectedText: String) {
+        val attempt = runCatching { IpAddress.create(literal) }
+        assertThat(attempt).isSuccess().isInstanceOf<IpAddress.V6>().prop(IpAddress::stringValue).isEqualTo(expectedText)
```

pillar `0f99e7f`, `GatewayInvocationContextFilterTests.kt` (test, new):

```diff
+    fun `receiving a request from an IPv6 client, whose address Jetty writes in brackets`() {
…
+        val response = gateway(request)
+        assertThat(response.status).isEqualTo(OK)
```

Guava’s `InetAddresses.forString` refused the bracketed IPv6 literal Jetty reports, so the gateway answered 400 to
every IPv6 client. The JDK’s `InetAddress.ofLiteral` takes it. A regular expression keeps Guava’s refusal of
ambiguous IPv4 forms such as `127.1`. This came from removing Guava (G2).

<a id="t10"></a>
### 10. JWTs are judged on the caller’s clock

swissknife `8c2f4997`, `JwtProcessor.kt` and `JoseJwtProcessor.kt` (main code) and `JwtExampleTests.kt` (test, new
and changed):

```diff
-    fun readAndVerify(jwt: String): JWT
+    fun readAndVerify(jwt: String, time: Instant): JWT
-    override fun readAndVerify(jwt: String) = consumer.processToClaims(jwt).toJwt()
+    override fun readAndVerify(jwt: String, time: Instant) = newConsumerBuilder().setEvaluationTime(time.toNumericDate()).build().processToClaims(jwt).toJwt()
…
-        assertThrows<InvalidJwtException> { processor.readAndVerify(issuedJwt) }
+        assertThrows<InvalidJwtException> { processor.readAndVerify(issuedJwt, time = now()) }
…
+    fun `verifying a token at a time after it expires, though the system clock has not reached its expiry`() {
+        val attempt = runCatching { processor.readAndVerify(issuedJwt, time = now() + 1.hours) }
+        assertThat(attempt).failedThrowing<InvalidJwtException>()
```

pillar `9478dd0`, `GatewayTokenVerifierTests.kt` (test, changed):

```diff
-        assertThrows<IllegalArgumentException> { verifier.verify(token, "a", now + 2.minutes) }
+        assertThrows<InvalidJwtException> { verifier.verify(token, "a", now + 2.minutes) }
```

jose4j judged a token’s `exp` against the system clock while the gateway used its injected clock, so the gateway’s own
check refused an expired token with an `IllegalArgumentException`. jose4j now judges at the time the caller passes, so
the refusal is jose4j’s own. This was K3’s first part.

<a id="t11"></a>
### 11. User-Agent and request-nesting caps

swissknife `6fad3b0c`, the analyzer (main code) and `NestedUserAgentTests.kt` (test, new):

```diff
+const val MAXIMUM_PARSED_USER_AGENT_NESTING_DEPTH = 8
…
+    fun `a user agent longer than the cap isn't analysed, so its client is unknown`(userAgent: TestArgument<String>) {
+        val clientInfo = analyzer(userAgent.value)
+        assertThat(clientInfo).isEqualTo(ClientInfo.unknown)
+    }
```

swissknife `9032c427` and `348d4580`, `JsonSchema.kt` (main code) and `JsonSchemaNestingTests.kt` (test, new):

```diff
+    fun validate(json: JSONObject, parentPath: List<String> = emptyList()): ValidationFailure? = value.validate(json.withinValidatedNestingDepth())?.adapted(parentPath)
+        require(depth <= JsonSchema.MAX_VALIDATED_NESTING_DEPTH) { "JSON nested deeper than ${JsonSchema.MAX_VALIDATED_NESTING_DEPTH} isn't validated" }
-        const val MAX_VALIDATED_NESTING_DEPTH = 64
+        const val MAX_VALIDATED_NESTING_DEPTH = 32
…
+        val attempt = onAVirtualThread { catchingFailures { selfReferringObject.validate(nestedObject(JsonSchema.MAX_VALIDATED_NESTING_DEPTH + 1)) } }
+        assertThat(attempt).failedThrowing<IllegalArgumentException>()
```

K6 halts on a `StackOverflowError`, so every reader that recurses over request input had to be capped first. Yauaa
recurses with a User-Agent’s nesting, and json-sKema with the JSON’s. A body 512 deep overflowed a request thread
against a self-referring schema, so validation refuses JSON deeper than 32 before it starts. Batch K renamed the
constant `DEFAULT_MAX_VALIDATED_NESTING_DEPTH` and made the depth a parameter (entry 12).

swissknife `9815f5cc` (batch L), `YauaaClientInfoAnalyzer.kt` (main code; the gate as K11 left it, `45869008`, then
removed):

```diff
-val ClientInfoAnalyzer.Companion.instance: ClientInfoAnalyzer get() = YauaaClientInfoAnalyzer.ofTheProcess
+val ClientInfoAnalyzer.Companion.instance: ClientInfoAnalyzer get() = YauaaClientInfoAnalyzer
…
-internal class YauaaClientInfoAnalyzer(private val concurrentAnalyses: Semaphore, private val permitWait: Duration = PERMIT_WAIT) : ClientInfoAnalyzer {
+private object YauaaClientInfoAnalyzer : Loggable(), ClientInfoAnalyzer {
…
-        if (!aPermitWithinTheWait()) {
-            recordASkippedAnalysis()
-            return ClientInfo.unknown
-        }
-        val userAgent = try {
-            analyzer.parse(userAgentValue)
-        } finally {
-            concurrentAnalyses.release()
-        }
+        val userAgent = analyzer.parse(userAgentValue)
…
-        /** The process's analyzer: a permit per two available processors, at least one. */
-        val ofTheProcess: ClientInfoAnalyzer by lazy { withAPermitPerTwoProcessors() }
…
-        // Built once, on first use, for every instance: building it loads Yauaa's rules, which takes seconds and much memory.
-        private val analyzer by lazy { UserAgentAnalyzer.newBuilder().hideMatcherLoadStats().withAllFields().withUserAgentMaxLength(MAXIMUM_PARSED_USER_AGENT_LENGTH).build() }
```

swissknife `937e3b13` (batch L), `YauaaClientInfoAnalyzer.kt` (main code; `9815f5cc` had kept the lazy build):

```diff
-    // Built on first use: building it loads Yauaa's rules, which takes seconds and much memory.
-    private val analyzer by lazy { UserAgentAnalyzer.newBuilder().hideMatcherLoadStats().withAllFields().withUserAgentMaxLength(MAXIMUM_PARSED_USER_AGENT_LENGTH).build() }
+    // Built on the first reference to the analyzer, which a service makes while wiring its filters at start: building it loads Yauaa's rules, which takes seconds and much memory, so no request waits for it.
+    private val analyzer = UserAgentAnalyzer.newBuilder().hideMatcherLoadStats().withAllFields().withUserAgentMaxLength(MAXIMUM_PARSED_USER_AGENT_LENGTH).build()
```

swissknife `9815f5cc` and `937e3b13` (batch L), `ConcurrentAnalysesTests.kt` (test, changed; the three gate cases,
`an analysis finding no permit free within its wait …`, `an analysis interrupted while waiting for a permit …` and
`an analysis gives its permit back …`, removed):

```diff
-    fun `ordinary traffic of distinct real User-Agents gets its clients analysed`() {
-        val analyzer = YauaaClientInfoAnalyzer.withAPermitPerTwoProcessors()
-        PreHeatCases.USERAGENTS.filterNot { it in DISTINCT_REAL_USER_AGENTS }.forEach { val _ = analyzer(it) }
…
-        assertThat(analyzer.skippedAnalyses).isLessThanOrEqualTo(TOLERATED_SKIPPED_ANALYSES)
-        assertThat(clients.count { it == ClientInfo.unknown }.toLong()).isEqualTo(analyzer.skippedAnalyses)
+    private val analyzer = ClientInfoAnalyzer.instance
+    fun `analysing distinct real user agents all at once`() {
+        val clients = DISTINCT_REAL_USER_AGENTS.analysedAllAtOnce()
+        assertThat(clients).each { it.isNotEqualTo(ClientInfo.unknown) }
+    }
…
+        val start = CountDownLatch(1)
+        val analyses = map { userAgent ->
+            executor.submit<ClientInfo> {
+                start.await()
+                analyzer(userAgent)
+            }
+        }
+        start.countDown()
```

K11’s gate let one analysis per two processors run at once and gave an unknown client to a request that found none
free within 5 ms, so under concurrency, and while the first analysis built Yauaa’s rules, some requests lost their
client info. The owner removed it (“Keep it unchecked … we can do this at gateway level at some point. Remove the
limit”); the caps stay. The owner also decided the analyser is built at start, as before K11: Yauaa’s rules load on
the first reference to `ClientInfoAnalyzer.instance`, which pillar’s gateway filter makes when a gateway service
builds it, so no request waits for them. No service in modulith-example, element-service-example or examples uses
that filter, so none loads Yauaa today. The test releases 50 distinct real User-Agents at once and checks each gets
its client. Yauaa 8.4.0’s matcher holds a lock for the whole match, so those analyses run one after another: the
test shows concurrent callers each get their client, not analyses running in parallel.

<a id="t12"></a>
### 12. Validation’s nesting depth is the caller’s to set, 32 by default

swissknife `5b9b697e`, `JsonSchema.kt` and `BoundedSchemaNestingRule.kt` (main code):

```diff
-    fun validate(json: JSONObject, parentPath: List<String> = emptyList()): ValidationFailure? = value.validate(json.withinValidatedNestingDepth())?.adapted(parentPath)
+    fun validate(json: JSONObject, parentPath: List<String> = emptyList(), maxNestingDepth: Int = DEFAULT_MAX_VALIDATED_NESTING_DEPTH): ValidationFailure? = value.validate(json.withinNestingDepth(maxNestingDepth))?.adapted(parentPath)
…
-        const val MAX_VALIDATED_NESTING_DEPTH = 32
+        const val DEFAULT_MAX_VALIDATED_NESTING_DEPTH = 32
…
-        require(depth <= JsonSchema.MAX_VALIDATED_NESTING_DEPTH) { "JSON nested deeper than ${JsonSchema.MAX_VALIDATED_NESTING_DEPTH} isn't validated" }
+        require(depth <= maxNestingDepth) { "JSON nested deeper than $maxNestingDepth isn't validated" }
…
-data object BoundedSchemaNestingRule : ComplianceRule<JsonSchema> {
…
-    const val MAXIMUM_NESTING_DEPTH = JsonSchema.MAX_VALIDATED_NESTING_DEPTH
+data class BoundedSchemaNestingRule(val maxNestingDepth: Int = JsonSchema.DEFAULT_MAX_VALIDATED_NESTING_DEPTH) : ComplianceRule<JsonSchema> {
…
-                nesting.levels > MAXIMUM_NESTING_DEPTH -> TooDeep(depth = nesting.levels)
+                nesting.levels > maxNestingDepth -> TooDeep(depth = nesting.levels, maxNestingDepth = maxNestingDepth)
```

swissknife `5b9b697e`, `JsonSchemaNestingTests.kt`, `BoundedSchemaNestingRuleTests.kt` and `BodyLensExtensionsTests.kt`
(tests, new):

```diff
+    fun `attempting to validate an object nested deeper than a raised depth allows`() {
+        val raisedDepth = JsonSchema.DEFAULT_MAX_VALIDATED_NESTING_DEPTH + 8
+        val attempt = catchingFailures { selfReferringObject.validate(nestedObject(raisedDepth + 1), maxNestingDepth = raisedDepth) }
+        assertThat(attempt).failedThrowing<IllegalArgumentException>()
+    }
…
+    fun `checking a schema nesting values one level deeper than a lowered depth`() {
+        val loweredDepth = JsonSchema.DEFAULT_MAX_VALIDATED_NESTING_DEPTH / 2
+        val schema = nestedProperties(levels = loweredDepth + 1).asSchema()
+        val result = schema.checkAgainstRules(BoundedSchemaNestingRule(maxNestingDepth = loweredDepth))
+        assertThat(result).isNotCompliantWithOnlyViolation(BoundedSchemaNestingRule.TooDeep(depth = loweredDepth + 1, maxNestingDepth = loweredDepth))
+    }
…
+    fun `attempting to read a body nested deeper than a configured depth`() {
+        val raisedDepth = JsonSchema.DEFAULT_MAX_VALIDATED_NESTING_DEPTH + 8
+        val lens = Body.jsonObject().map(AnyObjectSerde, maxNestingDepth = raisedDepth).toLens()
+        val request = nestedObject(depth = raisedDepth + 1).toString().asJsonRequest()
+        val attempt = catchingFailures { lens(request) }
+        assertThat(attempt).failedThrowing<LensFailure>()
```

swissknife `5b9b697e`, the existing cases (test, changed onto the default’s name):

```diff
-        val attempt = onASmallStack { catchingFailures { selfReferringObject.validate(nestedObject(JsonSchema.MAX_VALIDATED_NESTING_DEPTH + 1)) } }
+        val attempt = onASmallStack { catchingFailures { selfReferringObject.validate(nestedObject(JsonSchema.DEFAULT_MAX_VALIDATED_NESTING_DEPTH + 1)) } }
…
-        val result = schema.checkAgainstRules(BoundedSchemaNestingRule)
+        val result = schema.checkAgainstRules(BoundedSchemaNestingRule())
```

K6 fixed the depth at 32 for every caller. The owner asked for it to be configurable, 32 by default, and shared by the
schema rule, so a service that validates deeper JSON checks its schemas against the same depth. The KDoc says what
raising it costs: several stack frames a level, about 100 levels overflowed a 512 KiB stack, and a stack overflow
while reading a request halts the process. The default-depth cases still run on the smallest stack a service runs
with; the raised-depth cases run on the test thread’s, so they prove the parameter is honoured, not that a raised
depth fits a request thread. Nothing in pillar or the services raises it.

## Messaging

<a id="t13"></a>
### 13. A value over the size limit is refused instead of chunked

swissknife `f849e6d2`, the producer defaults and `SizeLimitedSchema.kt` (main code) and `PulsarProducerTests.kt`
(test, new):

```diff
-    return enableBatching(false)
-        .enableChunking(true)
-        .autoUpdatePartitions(true)
-        .compressionType(CompressionType.ZLIB)
-        .hashingScheme(HashingScheme.Murmur3_32Hash)
+    return batchingPolicy(BatchingPolicy.ofDisabled())
+        .chunkingPolicy(ChunkingPolicy.ofDisabled())
+        .compressionPolicy(CompressionPolicy.of(CompressionType.ZLIB))
…
+    override fun encode(message: VALUE): ByteArray = delegate.encode(message).also { if (it.size > limit) throw ValueTooLarge(size = it.size, limit = limit) }
…
+        val result = suspendCatchingFailures { producer.produce(outboundMessage(key = "key", value = Random.nextBytes(SIXTEEN_MIB + 1))) }
+        assertThat(result).isRefusedAs(Problem.Refused.TooLarge)
…
+    private fun assertk.Assert<Result<Message.Id>>.isRefusedAs(reason: Problem.Refused) = isFailure().isInstanceOf<MessagePublishingFailed>().all {
+        transform { it.problem }.isEqualTo(reason)
+        transform { it.effect }.isEqualTo(Effect.NotPublished)
+    }
```

pillar `513124d`, `PulsarFactoryDefaultsTests.kt` (test, new):

```diff
+        val tooLargeForOneEntry = newPaint(colour = CharArray(30 * MEBIBYTE) { LETTERS[random.nextInt(LETTERS.length)] }.concatToString())
+        val attempt = suspendCatchingFailures { producer.produce(topicAndSerde.toOutboundMessage(tooLargeForOneEntry)) }
+        assertThat(attempt.isFailure).isTrue()
```

The v4 producer chunked large values. Chunking was turned off because Pulsar can lose a chunked value when its segment
moves mid-value (probed, reported as apache/pulsar#29939). Every producer’s schema now refuses a value over the
client’s limit before it’s sent, so nothing our producers write is something our consumers can’t read.

<a id="t14"></a>
### 14. Only `topic://` topics exist

swissknife `aee3f65e`, `Topic.kt` (main code) and `TopicTests.kt` (test, new); `81803fdc` is the test removed:

```diff
-        data object Persistent : Kind {
-            override val protocol = Name("persistent")
-        data object NonPersistent : Kind {
-            override val protocol = Name("non-persistent")
-            internal val known: Set<Kind> = setOf(Persistent, NonPersistent, Scalable)
+            internal val known: Set<Kind> = setOf(Scalable)
…
-            val rawTopic = "persistent://my-tenant/my-namespace/my-topic"
-            val topic = Topic.parse(rawTopic)
-            assertThat(topic.persistent).isTrue()
+            val results = listOf("persistent://my-tenant/my-namespace/my-topic", "non-persistent://my-tenant/my-namespace/my-topic").map { catchingFailures { Topic.parse(it) } }
+            results.forEach { assertThat(it).isFailure().isInstanceOf<IllegalStateException>() }
```

Every topic is now a native scalable topic. No data exists, so there is no migration or compatibility layer (the
workspace’s templates rule). A `persistent://` literal left anywhere fails to parse instead of silently reaching a
v4-style topic.

<a id="t15"></a>
### 15. An undecodable message is skipped instead of halting the service

swissknife `aee3f65e`, `PulsarStreamMessageConsumer.kt` (main code) and `PulsarStreamConsumerTests.kt` (test, new):

```diff
+                is PulsarDecoding.Decoded -> handOver(message, id, place, decoding.raw, context)
+                is PulsarDecoding.Undecodable -> skip(message, id, place, decoding.row.toString())
…
+        produce(topic, json(1))
+        produce(topic, "not json")
+        produce(topic, json(3))
+        val subscription = Name.random()
+        consuming(topic, subscription) { consumer -> consumer.receive().also { consumer.receive() } }
+        val redelivered = consuming(topic, subscription) { it.receive() }
+        assertThat(redelivered.value).isEqualTo(1)
```

pillar `a6e55b4`, `MessagingEventProcessor.kt` (main code):

```diff
-        val declared = decoding { with(propertyNames) { eventType() } }
-            decoding {
-                check(declared in handler.handledTypes) { "Unsupported event type ${declared.stringValue}" }
-            retryingInPlace { processWithForkedContext { handler(it) } }
+        retryingInPlace { process() }
…
-        throw UndecodableMessageException(messageId = id, key = key, eventType = rawEventType, cause = error)
```

A decode failure used to throw `UndecodableMessageException`, which halted the processor, so the service
crash-looped on one bad message. The owner decided (decision I) that a message is skipped, acknowledged and logged,
only when its bytes can’t be decoded. The test shows a skip never acknowledges a message handed over before it.

<a id="t16"></a>
### 16. An unknown or unsupported type retries in place; a fatal failure halts

pillar `89f9f5e` → `a6e55b4`, `MessagingEventProcessorTests.kt` (test, changed):

```diff
-    fun `a message without an event type halts the processor without acknowledging it`() = runTest {
-        val untyped = UndecodableMessageSpy.withoutType<Event>()
-        val halted = CompletableDeferred<Throwable>()
-        val processor = EventProcessor.withMessages(flowOf(untyped), handling(TestEvent1.TYPE) { EventProcessingResult.Success }, scope = backgroundScope, onFatalFailure = halted::complete)
-        processor.start()
-        val failure = halted.await()
-        assertThat(failure).isInstanceOf<UndecodableMessageException>().all {
-            prop(UndecodableMessageException::messageId).isEqualTo(untyped.id)
-            prop(UndecodableMessageException::eventType).isNull()
-        }
-        assertThat(untyped).wasNotAcknowledgedSuccessfully()
+    fun `a message without an event type is retried in place without halting or acknowledging it`() = runTest {
+        val untyped = ReceivedMessage.inMemorySpy<Event>(testEvent1())
+        val outcome = processingFor(10.minutes, untyped)
+        assertThat(outcome).neverProcessedOrAcknowledged()
```

pillar `fae889e`, `MessagingEventProcessor.kt` (main code), and `70f6e6f`, the fatal-handler test (new):

```diff
-            } catch (error: Throwable) {
+            val failure = suspendCatchingFailures { action() }.exceptionOrNull()
…
+        val linkageFailure = NoClassDefFoundError("A class the handler needs can't be loaded")
+        val processor = EventProcessor.withMessages(flowOf<ReceivedMessage<Event>>(message), handling(TestEvent1.TYPE) { throw linkageFailure }, scope = backgroundScope, environment = Environment.EMPTY, onFatalFailure = halted::complete)
+        processor.start()
+        val failure = halted.await()
+        assertThat(failure).isTheOriginalOrARecoveredCopyOf(linkageFailure)
+        assertThat(message.processingFailures).isEmpty()
+        assertThat(message).wasNotAcknowledgedSuccessfully()
```

A missing or unsupported type is code not yet deployed, so it now retries in place like a failing handler instead of
halting. The `catch (error: Throwable)` retried an `OutOfMemoryError` for ever. Each attempt now runs under the
failure policy, so a fatal failure reaches the halter (Pulsar step 9 and J5).

pillar main `5235407`, `MessagingEventProcessor.kt` (main code, unchanged by batch L; the reports from `a40d94a`):

```diff
+                val failure = suspendCatchingFailures { action() }.exceptionOrNull() ?: return
+                failures++
…
+                    Step.Processing -> processingFailed(failure, failures, retryDelay)
…
+                delay(retryDelay)
+                retryDelay = retry.delayAfter(retryDelay)
+            }
+        } finally {
+            if (failures > 0) processingEnded()
```

pillar `45069d9` and `0b32739` (batch L), `MessagingEventProcessorTests.kt` (test, changed; the first case shown, the
other three change the same way):

```diff
-        val outcome = processingFor(10.minutes, untyped)
+        val outcome = processingFor(5.seconds, untyped)
         assertThat(outcome).neverProcessedOrAcknowledged()
+        assertThat(outcome.reports).containsExactly(
+            SourceReport.ProcessingFailed(attempt = 1, retryingIn = 1.seconds, at = 0.seconds),
+            SourceReport.ProcessingFailed(attempt = 2, retryingIn = 2.seconds, at = 1.seconds),
+            SourceReport.ProcessingFailed(attempt = 3, retryingIn = 4.seconds, at = (1 + 2).seconds),
+            SourceReport.ProcessingEnded(at = 5.seconds)
+        )
…
+    private class SourceReportsSpy(val delegate: ReceivedMessageSpy<out Event>, private val scheduler: TestCoroutineScheduler) : ReceivedMessage<Event> by delegate {
…
+        override fun processingFailed(failure: Throwable, attempt: Int, retryingIn: Duration) {
+            recorded += SourceReport.ProcessingFailed(attempt = attempt, retryingIn = retryingIn, at = scheduler.currentTime.milliseconds)
+            delegate.processingFailed(failure, attempt, retryingIn)
+        }
+        override fun processingEnded() {
+            recorded += SourceReport.ProcessingEnded(at = scheduler.currentTime.milliseconds)
+            delegate.processingEnded()
+        }
```

The four cases asserted only that nothing halted, reached the handler or was acknowledged, so a processor that
stalled after one attempt would have passed ([backlog-weak-tests.md](../backlog-weak-tests.md), entry 1). They now record what the message’s
source hears, on the test’s virtual clock: one report per attempt, its number and its doubling delay, then the end
of retrying when the processor stops. A source such as a Pulsar consumer shows these in its health detail. The
window shrank from 10 minutes to 5 seconds, so the list of reports is short and exact. `45069d9` also added a case in
which an unknown version is processed once the handler is upgraded to handle it; `0b32739` removed it in review,
since no production handler gains a type while its processor runs.

<a id="t17"></a>
### 17. A writer schema that can’t be fetched retries instead of halting

swissknife main `4c6a13bb`, `PulsarSchemaFetchRetryTests.kt` (test, new in `3daf5d44`):

```diff
+        pause()
+        val receiving = async { consumer.receive() }
+        val whilePaused = withTimeout(60.seconds) {
+            while (consumer.healthDetail.none { it.contains("retrying the decode") }) delay(100.milliseconds)
+            consumer.healthDetail
+        }
+        unpause()
+        val received = withTimeout(90.seconds) { receiving.await() }
…
+        assertThat(whilePaused).any { it.contains("retrying the decode") }
+        assertThat(received.value.first).isEqualTo("Paint")
```

With the broker paused, a schema fetch fails. Before, that failed the decode and halted the processor. Now the
decode table classifies it as a retry (row `SCHEMA_FETCH`): the consumer waits and retries, shows it in its health
detail, and hands the message over once the broker is back.

<a id="t18"></a>
### 18. Order holds when a segment changes owner

swissknife main `4c6a13bb`, `PulsarStreamConsumerTests.kt` (test, new):

```diff
+        val acknowledgingUpTo = AtomicInteger(20)
…
+        produceKeyedAndKeyless(topic, 1..30)
+        eventually { received.sumOf { it.size } == 30 }
+        eventually { backlog(topic, subscription) == 10L }
…
+        acknowledgingUpTo.set(Int.MAX_VALUE)
+        consumers[active].stop()
+        produceKeyedAndKeyless(topic, 31..60)
…
+        assertThat(firstRound[active]).isEqualTo((1..30).toList())
+        assertThat(secondRound.filter { it.isNotEmpty() }).containsExactly((21..60).toList())
+        assertThat(secondRound[active]).isEmpty()
```

v4’s Failover subscription switched owners at once, so two consumers could process the same messages concurrently.
v5 releases a segment only once its old owner has acknowledged what it was given. The next owner resumes at the first
unacknowledged message (21), in order, at the cost of a pause.

<a id="t19"></a>
### 19. Consumers join readiness, checked after the modules start

element-service-example `de36fb7`, `Service.kt` (main code) and `InProcessServiceTests.kt` (test, new):

```diff
-    private val drivenAdapters = setOf(sqlClient, pulsarClient) + modules.flatMap { it.readinessChecks }
+    private val drivenAdapters = setOf(sqlClient, pulsarClient)
+    private val moduleReadinessChecks = modules.flatMap { it.readinessChecks }.toSet()
…
-        ensureDrivenAdaptersAreReady()
+        ensureReady(drivenAdapters)
+        // Once started, each module's checks, such as a consumer's, which waits for its first subscribe: a missing topic stops the start-up, as v4's consumer start did.
+        ensureReady(moduleReadinessChecks)
…
+            val withoutTopics = WebService.elementExample(serviceEnvironment(database = postgresConnectionOptions, brokerUrl = brokerWithoutTopics.pulsarBrokerUrl), RecordingProcessHalter())
+            val attempt = suspendCatchingFailures { withoutTopics.start() }
+            suspendCatchingFailures { withoutTopics.stop() }
+            assertThat(attempt).isFailure().messageContains("compliance-plan-events")
```

swissknife main `4c6a13bb`, `ConsumerHealthTests.kt` (test, new in `3daf5d44`):

```diff
+        val health = ConsumerHealth(consumerName = CONSUMER, handOverLimit = 2.minutes, topics = emptySet(), timeSource = time)
+        health.subscribeFailed(topic, busy())
+        time += 5.hours
+        health.subscribeFailed(topic, busy())
+        assertThat(health.readiness).isEqualTo(ReadinessCheckResult.Passed)
```

v4’s `start()` failed when a subscribe failed. A v5 subscribe can be refused as busy for a long time with nothing
wrong, so it can’t be decided at `start()`. Readiness fails only for what no retry fixes, and services check their
consumers after starting the modules, so a missing topic still stops the start-up.

<a id="t20"></a>
### 20. Pillar’s consumer factories start a new subscription from the latest message; its producers take swissknife’s defaults

pillar `513124d`, `AvroPulsarClientUtils.kt` (main code) and `PulsarFactoryDefaultsTests.kt` (test, new; batch K
changed both, below):

```diff
-fun <EVENT : Event> PulsarClient.newMessageConsumer(topicAndSerde: TopicAndSerde<EVENT>, instanceInfo: InstanceInfo, options: PulsarStreamConsumerOptions, customize: StreamConsumerBuilder<GenericRecord>.() -> StreamConsumerBuilder<GenericRecord> = { this }): ReadinessAwareMessageConsumer<EVENT> = newMessageConsumer(topicAndSerde.serde, topicAndSerde.topic, instanceInfo, options, customize)
+fun <EVENT : Event> PulsarClient.newMessageConsumer(topicAndSerde: TopicAndSerde<EVENT>, instanceInfo: InstanceInfo, options: PulsarStreamConsumerOptions, customize: StreamConsumerBuilder<GenericRecord>.() -> StreamConsumerBuilder<GenericRecord> = { defaultConsumerCustomization() }): ReadinessAwareMessageConsumer<EVENT> = newMessageConsumer(topicAndSerde.serde, topicAndSerde.topic, instanceInfo, options, customize)
-fun <EVENT : Event> PulsarClient.newMessageProducer(topicAndSerde: TopicAndSerde<EVENT>, instanceInfo: InstanceInfo, customize: ProducerBuilder<EVENT>.() -> ProducerBuilder<EVENT> = { this }): MessageProducer<EVENT> = newMessageProducer(topicAndSerde.serde, topicAndSerde.topic, instanceInfo, customize)
+fun <EVENT : Event> PulsarClient.newMessageProducer(topicAndSerde: TopicAndSerde<EVENT>, instanceInfo: InstanceInfo, customize: ProducerBuilder<EVENT>.() -> ProducerBuilder<EVENT> = { defaultProducerCustomization() }): MessageProducer<EVENT> = newMessageProducer(topicAndSerde.serde, topicAndSerde.topic, instanceInfo, customize)
…
+        client.newMessageProducer(topicAndSerde, instance).also { producer -> producer.start(); producer.produce(topicAndSerde.toOutboundMessage(newPaint("written before the subscription"))); producer.stop() }
+        val consumer = client.newMessageConsumer(topicAndSerde, instance, options = PulsarStreamConsumerOptions())
+        consumer.start()
+        val received = withTimeout(30.seconds) { consumer.receive() }
+        consumer.stop()
+        assertThat(received.value.colour).isEqualTo("written before the subscription")
```

pillar `7f200cb` (batch K), `EventConsumerCustomization.kt` (main code, new), `AvroPulsarClientUtils.kt` and
`JsonPulsarClientUtils.kt` (main code) and `PulsarFactoryDefaultsTests.kt` (test, changed):

```diff
+fun <VALUE> StreamConsumerBuilder<VALUE>.eventConsumerCustomization(): StreamConsumerBuilder<VALUE> = defaultConsumerCustomization().subscriptionInitialPosition(SubscriptionInitialPosition.LATEST)
…
-… customize: StreamConsumerBuilder<GenericRecord>.() -> StreamConsumerBuilder<GenericRecord> = { defaultConsumerCustomization() }): ReadinessAwareMessageConsumer<EVENT> = …
+… customize: StreamConsumerBuilder<GenericRecord>.() -> StreamConsumerBuilder<GenericRecord> = { eventConsumerCustomization() }): ReadinessAwareMessageConsumer<EVENT> = …
…
-    fun `a consumer made without a customizer starts a new subscription from the earliest message`() = test(timeout = 60.seconds) {
+    fun `subscribing with a consumer made without a customizer, between two messages`() = test(timeout = 60.seconds) {
-        client.newMessageProducer(topicAndSerde, instance).also { producer -> producer.start(); producer.produce(topicAndSerde.toOutboundMessage(newPaint("written before the subscription"))); producer.stop() }
+        val producer = client.newMessageProducer(topicAndSerde, instance).apply { start() }
+        producer.produce(topicAndSerde.toOutboundMessage(newPaint("written before the subscription")))
         val consumer = client.newMessageConsumer(topicAndSerde, instance, options = PulsarStreamConsumerOptions())
         consumer.start()
+        val _ = consumer.checkReadiness(timeout = 30.seconds)
+        producer.produce(topicAndSerde.toOutboundMessage(newPaint("written after the subscription")))
…
-        assertThat(received.value.colour).isEqualTo("written before the subscription")
+        assertThat(received.value.colour).isEqualTo("written after the subscription")
```

The `{ this }` default left Pulsar’s own settings: a new subscription from the latest message, batching on, no
compression. `513124d`, a step 9 follow-up, made the factories apply swissknife’s customisations unless the caller
passes its own, so a new subscription read from the earliest message and producers stopped batching and chunking.
The owner hadn’t asked for the earliest start and asked for the latest, so batch K gave the consumer factories
`eventConsumerCustomization()`: swissknife’s consumer customisations with the start at the latest message, set
explicitly instead of left to Pulsar. Producers keep swissknife’s defaults (owner approved), and swissknife’s own
`defaultConsumerCustomization()` still starts from the earliest. The test now publishes before and after the
consumer is ready on a one-segment topic and receives only the later message. It runs the Avro factory only; the JSON
factory’s default is the same change, untested. Both services pass `defaultConsumerCustomization()` themselves, so
their consumers still start from the earliest message.

<a id="t21"></a>
### 21. Element reports only an unavailable Pulsar as a downstream outage

element-service-example `8a38fdd`, `PulsarCompliancePlanLifecycleNotifier` (main code) and its tests (new):

```diff
-        } catch (error: PulsarClientException) {
-            throw DownstreamServiceUnavailableException(cause = error, message = "Failed to publish JSON compliance plan event to Pulsar")
+        } catch (failure: MessagePublishingFailed) {
+            if (failure.problem !is MessagePublishingFailed.Problem.Unavailable) throw failure
+            throw DownstreamServiceUnavailableException(cause = failure, message = "Failed to publish JSON compliance plan event to Pulsar")
…
+        val failure = publishingFailure(Problem.Unavailable.Timeout)
+        assertThat(result).isFailure().isInstanceOf<DownstreamServiceUnavailableException>().transform { it.cause }.isSameInstanceAs(failure)
…
+        val failure = publishingFailure(Problem.Refused.NotEncodable)
+        assertThat(result).isFailure().isEqualTo(failure)
```

Every Pulsar client failure used to be reported as a downstream outage, so a value too large or not encodable looked
like a broker being down. With the typed `MessagePublishingFailed`, only an unavailable Pulsar is an outage, and a
refusal passes through as itself.

## SQL and migrations

<a id="t22"></a>
### 22. A read states its row cap, and more rows fail

element-service-example `f955a2e`, `CompliancePlansOperations.kt` (main code):

```diff
-import org.springframework.r2dbc.core.awaitSingleOrNull
-        }.awaitSingleOrNull()
+            RowLimit.of(1),
+        ) { row -> CompliancePlan.jsonSerde.deserialize(JSONObject.parse(row.getValue<String>("compliance_plan"))) }.singleOrNull()
```

swissknife `091ba21b`, `SqlClientTests.kt` (test, new):

```diff
+        val attempt = runCatching { client.query("SELECT nextval('$sequence') FROM generate_series(1, 1000000)", emptyList(), RowLimit.of(10)) { }.toList() }
+        val produced = client.query("SELECT last_value FROM $sequence", emptyList(), RowLimit.of(1)) { it.getValue<Long>("last_value") }.single()
+        assertThat(attempt).failedThrowing<SqlAccessFailure.RowLimitExceeded>()
+        assertThat(produced).isEqualTo(11L)
```

R2DBC’s reads had no cap, and `awaitSingleOrNull` returned the first of several rows. A standalone read now states its
cap, runs in one round trip, and fails with `RowLimitExceeded` after reading at most one row past it. The JDBC switch
design asked for this.

<a id="t23"></a>
### 23. A cancelled caller stops the running statement

swissknife main `4c6a13bb`, `SqlCancellationTests.kt` (test, new in `091ba21b`):

```diff
+            val calls: List<suspend () -> Unit> = listOf(
+                { client.query("SELECT pg_sleep(30)", emptyList(), RowLimit.of(1)) { }.toList() },
+                { client.inTransaction { stream("SELECT pg_sleep(30)", emptyList()) { }.toList() } },
+                { client.update("SELECT pg_sleep(30)") },
…
+                val took = measureTime { withTimeoutOrNull(300.milliseconds) { call() } }
+                assertThat(took).isLessThan(2.seconds)
+                awaitUntil(within = 2.seconds) { observer.sessionsOf(name) == 0L }
```

Coroutine cancellation didn’t stop a running R2DBC query; this was one reason for the switch. A cancelled caller now
cancels the statement on the server: a 30-second sleep ends within 2 seconds, and its session goes away.

<a id="t24"></a>
### 24. Connection URL options are classified, and refused by name

swissknife main `4c6a13bb`, `RefusedUrlOptions.kt` (main code, new in `7f3c921c`) and `UrlOptionsTests.kt` (test, new):

```diff
+internal class RefusedUrlOptions(names: ConnectionSettingNames) {
…
+        PGProperty.CONNECT_TIMEOUT to "is set from '${names.connectionTimeout}': set that instead, a duration in whole seconds, such as 5s",
+        PGProperty.SOCKET_TIMEOUT to "is set from '${names.responseTimeout}' while a connection opens: set that instead; what bounds reads once it's open is up to whoever uses the connection",
…
+        val names = refused.refusedNames + listOf("host", "Port", "DBNAME")
+        val unrefused = names.filterNot { name -> catchingFailures { resolve(query = "$name=x") }.isRefusing(option = name) }
+        assertThat(unrefused).isEmpty()
```

Nothing in our old SQL code refused a URL option. Each pgjdbc option is now honoured with a value check, or refused by
name at start-up when it would break the timeout model, the TLS mode or the hosts the URL names. Refusing the
`service` option closes a file that could set TLS behind our back.

<a id="t25"></a>
### 25. Flyway migrations

swissknife `81803fdc` (Liquibase, before) and `62ad62bc`, `e64d11e5` (Flyway, after), the migrator (main code):

```diff
-internal class LiquibaseDatabaseMigrator(private val connectionOptions: SqlConnectionOptions, private val changelogFilePath: String = defaultChangelogFilePath) : SqlDatabaseMigrator {
-        logger.info { "Started running migrations from $changelogFilePath against ${connectionOptions.jdbcURI}" }
-            val updateCommand = updateCommand(database, changelogFilePath)
+        val configuration = Flyway.configure().apply {
+            validateMigrationNaming(true)
+            failOnMissingLocations(true)
+            placeholderReplacement(false)
```

swissknife main `4c6a13bb`, `PostgresFlywayMigratorTests.kt` (tests, new in `62ad62bc`):

```diff
+        val misnamed = "V1_create_greetings.sql"
+        val attempt = suspendCatchingFailures { SqlDatabaseMigrator.applyFlywayMigrations(newDatabase().migrated(), locations = setOf("classpath:database/misnamed-migrations")) }
+        assertThat(attempt).failedThrowing<FlywayException>().messageContains(misnamed)
…
+        val attempt = suspendCatchingFailures { SqlDatabaseMigrator.applyFlywayMigrations(database.migrated(), locations = setOf("classpath:database/placeholder-like-migrations")) }
+        assertThat(attempt).isSuccess()
+        assertThat(database.text("SELECT text FROM templates")).isEqualTo("Hello, \${name}")
…
+                assertThat(firstOutcome).isSuccess()
+                assertThat(secondOutcome).isSuccess()
+                assertThat(database.migrationRuns()).isEqualTo(1L)
```

Liquibase 5 moved to a source-available licence, and Flyway does the job with plain SQL files and its own lock (owner:
“as long as it works well”). The migrator fails where Flyway alone would only warn: a misnamed file or a missing
location. Placeholders are off, so a literal `${` stays text, and concurrent migrators run the migrations once. The old
migrator also logged the full JDBC URL, which could carry a password (change N).

## Configuration

<a id="t26"></a>
### 26. YAML: colliding keys refused, empty documents hold no settings

swissknife `81803fdc`, `StandardEnvironment.kt` (before), and `bf873776`, the YAML reader (after):

```diff
-    return MapEnvironment.from(map.flatten().toMap().toProperties())
+    val setTwice = keysBySetting.values.filter { it.size > 1 }.flatMap { keys -> keys.drop(1).map { SetTwiceInSource(source = source, key = keys.first(), otherKey = it) } }
```

swissknife `bf873776` and `acd8d25c`, `YamlConfigurationTests.kt` (tests, new):

```diff
+            val attempt = catchingFailures { StandardEnvironment.fromYaml("server_port: 1\nserver:\n  port: 2\n".byteInputStream(), source = "collisions") }
+            assertThat(attempt.exceptionOrNull()?.message).isEqualTo("'server_port' and 'server.port' in 'collisions' set the same setting: set only one of them")
…
+            val documents = listOf("", "# every setting commented out\n# server:\n#   port: 8080\n", "~\n", "null\n")
+            documents.forEach { document ->
+                val environment = StandardEnvironment.fromYaml(document.byteInputStream(), source = "empty")
+                assertThat(environment.keys()).isEmpty()
```

The flattened pairs went through `java.util.Properties`, a `Hashtable`, so the hash decided which colliding key won,
not the file. An empty file threw Jackson’s `MismatchedInputException`. Both are now defined (owner’s decisions on
K9): a collision is refused as `SetTwiceInSource`, and an empty document holds no settings.

## The failure-policy sweep (J)

<a id="t27"></a>
### 27. A check that throws an `Error` fails only that check

swissknife `ca19802e`, `ReadinessProbes.kt` (main code) and `ReadinessProbesTests.kt` (test, new):

```diff
-        private suspend fun checkCatchingFailures(): ReadinessCheckResult = try {
-            coroutineScope { component.readinessCheck(this) }.also { lastThrown = null }
-        } catch (error: Exception) {
-            currentCoroutineContext().ensureActive()
+        private suspend fun checkCatchingFailures(): ReadinessCheckResult = suspendCatchingFailures { coroutineScope { component.readinessCheck(this) } }.onSuccess { lastThrown = null }.getOrElse { error -> threw(error) }
…
+        val unfinished = readinessAware("unfinished broker") { TODO("check the broker") }
+        val ready = readinessAware("ready broker") { ReadinessCheckResult.Passed }
+        val results = probesOf(unfinished, ready).use { probes -> probes.check().map { it.result } }
+        assertThat(results).containsExactly(ReadinessCheckResult.Failed("readiness check of 'unfinished broker' threw NotImplementedError"), ReadinessCheckResult.Passed)
```

`catch (error: Exception)` let a `NotImplementedError` (an `Error`) fail the whole readiness report. The failure
policy contains every non-fatal failure at this boundary, so that check alone fails, while a fatal failure still
propagates. This is J1, row 50 of the sweep.

<a id="t28"></a>
### 28. `…OrNull` answers stop hiding real failures

lattice `96b7a5e`, `Position.kt` (main code) and `PositionTests.kt` (test, new):

```diff
-fun Position.distanceToOrNull(other: Position): Long? = runCatching { distanceTo(other) }.getOrNull()
+fun Position.distanceToOrNull(other: Position): Long? = if (isRelatableTo(other)) distanceTo(other) else null
…
+        val attempt = catchingFailures { UnmeasurablePosition(partition = 1).distanceToOrNull(UnmeasurablePosition(partition = 1)) }
+        assertThat(attempt).failedThrowing<IllegalStateException>().hasMessage(UNMEASURABLE)
```

swissknife `5cf3ad6d`, `LocalResourcesAvroSchemaRepository.kt` (main code) and its test (new):

```diff
-    override fun getByFullyQualifiedNameOrNull(name: AvroSchemaName): AvroSchemaLocator? = runCatching {
-        name.path().also {
-            ensureResourceAtPathExists(it)
-        }.let(::ResourceAvroSchemaLocator)
-    }.getOrNull()
+    override fun getByFullyQualifiedNameOrNull(name: AvroSchemaName): AvroSchemaLocator? = name.path().let { path -> ResourceLoader.resolveOrNull(path)?.let { ResourceAvroSchemaLocator(path) } }
…
+        assertThat(locator.get()).isNotNull()
+        assertThat(reading.get()).failedThrowing<IOException>().hasMessage(UNREADABLE)
```

Both answered null after catching every failure, so a broken implementation, or a schema that couldn’t be read, looked
like “unrelated” or “not there”. Each now asks the question directly, and a real failure surfaces with its own error.
These are rows 18 and 19 of the sweep.

<a id="t29"></a>
### 29. `…OrFailure` outcomes kept

swissknife `5cf3ad6d`, `Access.kt` (main code), and `df52068f`, `OrFailureTests.kt` (test, new):

```diff
-fun Access.authenticatedOrFailure(): Result<Access.Authenticated> = runCatching { authenticatedOrThrow() }
+fun Access.authenticatedOrFailure(): Result<Access.Authenticated> = authenticatedOrNull()?.let { Result.success(it) } ?: Result.failure(unauthenticatedAccess())
…
+        assertThat(Access.unauthenticated().authenticatedOrFailure()).failedThrowing<IllegalStateException>().hasMessage("Access is unauthenticated")
```

`runCatching` would also have returned a cancellation or a fatal failure as a `Result`. The function is now built
without a catch, and the test pins that the outcome callers see is unchanged: the same `IllegalStateException` and
message. The owner kept these functions (“those are libraries”), so the flaw was fixed rather than the API deleted.

## Builds and images

<a id="t30"></a>
### 30. Builds refuse bypassing the failure policy, and a split BOM family

gradle-plugins `52b5847`, `FailurePolicyConventionsTests.kt` (test, new):

```diff
+        module("library", source = "fun read(): Int? = runCatching { \"1\".toInt() }.getOrNull()\n")
+        val output = runner("check").buildAndFail().output
+        assertThat(output).contains("library/src/main/kotlin/Main.kt:1: runCatching catches everything")
```

gradle-plugins `c488ade` (floors as constraints, main code) and `69252e7`, `MinimumDependencyVersionTests.kt` (test,
new):

```diff
-            resolutionStrategy.eachDependency {
-                // https://docs.gradle.org/current/userguide/resolution_rules.html
-                settings.vulnerableDependencies.requiredFloor(requested)?.let { useVersion(it) }
-            }
…
+        val result = checkMinimums(minimums = listOf(minimum("org.example", "module", "2.0.0")), dependencyLines = listOf("implementation enforcedPlatform('org.example:bom:1.0.0')", "implementation 'org.example:module'"))
+        assertThat(result.output).contains("org.example:module resolved to 1.0.0 in compileClasspath, below its minimum 2.0.0")
```

gradle-plugins `720aa1b`, `PlatformAlignmentTests.kt` (test, new):

```diff
+        writeBuild(dependencyLines = listOf("implementation platform('org.example:bom:1.0.0')", "implementation 'org.example:sibling'", "implementation 'org.example:consumer:1.0.0'"))
+        val result = runner(CHECK_TASK).buildAndFail()
+        assertThat(result.output).contains("org.example:module resolved to 2.0.0 in compileClasspath, while org.example:bom:1.0.0 manages it at 1.0.0")
```

Builds now fail on a broad catch (J9, so new code can’t bypass the policy) and on a floor that resolution kept below
its minimum. G1’s review found that a `strictly` or enforced-platform version below a floor silently won. Builds also
fail on a BOM family split across versions (K3), which would otherwise fail only at run time.

<a id="t31"></a>
### 31. Images: the whole runtime classpath, and native access

gradle-plugins `9571e37` and `165c886`, `JvmConfiguration.kt` and `JibDockerBuildConvention.kt` (main code) and
`JibDockerBuildConventionTests.kt` (test, new):

```diff
-    val mainArgs: List<String> = listOf()
+    val mainArgs: List<String> = listOf(
+        "--enable-native-access=ALL-UNNAMED",
…
+    private val Extension.imageJvmFlags: Provider<List<String>> get() = jvmFlags.orElse(Extension.defaultJvmFlags).map { JvmConfiguration.mainArgs + it }
…
+        val nonJars = files.filterNot { it.name.lowercase(Locale.ROOT).endsWith(JAR_EXTENSION) }
+        val entries = nonJars.map { "$libraries/${it.name}" }.sorted()
+        jib.container.setExtraClasspath(jib.container.extraClasspath.filterNot(entries::contains) + entries)
…
+        val image = imageBuiltWith("dependencies { runtimeOnly files('libs/checksum.nar') }") { nar("libs/checksum.nar") }
+        check("app/libs/checksum.nar" in image.keys) { "The image holds ${image.keys}" }
+        check("/app/libs/checksum.nar" in image.classpath()) { "The image's classpath is ${image.classpath()}" }
```

Jib put every runtime file into the image, but only the `.jar` files on its classpath. Pulsar v5’s BookKeeper
`circe-checksum`, published only as a `.nar`, was therefore missing at run time, and every publish in a container
failed. Images also run with native access now, so Netty’s restricted-method warnings, silenced only in tests before,
are gone (change B).

## Internal, lower priority

<a id="i1"></a>
### i1. Acknowledgement vectors and held skips

swissknife main `4c6a13bb`, `TopicAcknowledgementsTests.kt` (test, new):

```diff
+        val handed = acknowledgements.consumed(segment = A, position = "A1").also(acknowledgements::handedOver)
+        val skip = acknowledgements.consumed(segment = B, position = "B1")
+        assertThat(acknowledgements.skipped(skip)).isNull()
+        assertThat(acknowledgements.acknowledge(handed)).containsExactly(listOf("A1"), listOf("A1", "B1"))
+        assertThat(acknowledgements.heldSkips).isEqualTo(0)
```

A skip after an unacknowledged message is held, then sent with that message’s acknowledgement. This is how a skip
never acknowledges past a message still being handled (entry 15).

<a id="i2"></a>
### i2. The decode table

swissknife main `4c6a13bb`, `PulsarDecodeFailureTests.kt` (test, new):

```diff
+        val failure = wrapped(EOFException().thrownAt("org.apache.avro.io.BinaryDecoder").apply { initCause(PulsarClientException.TimeoutException("slow")) })
+        assertThat(PulsarDecodeFailure.classify(failure)).isInstanceOf<PulsarDecoding.Retry>().prop(PulsarDecoding.Retry::row).isEqualTo(DecodeRow.SCHEMA_FETCH)
```

What looks like corrupt bytes, but carries a Pulsar client exception in its chain, is retried as a schema fetch, never
skipped. This is the rule that keeps a transient failure from being dropped (entry 15).

<a id="i3"></a>
### i3. The assignment-aware consumer’s locking

swissknife main `4c6a13bb`, `PartitionAssignmentsTests.kt` (test, new):

```diff
+        assignments.handingOver(segment = 0, sequence = 1)
+        assignments.stopped()
+        val attempt = catchingFailures { assignments.handingOver(segment = 0, sequence = 2) }
+        assertThat(attempt).failedThrowing<ClosedReceiveChannelException>()
+        assertThat(reported.events).containsExactly("assigned 0", "unassigned 0")
```

The hand-over is decided under the lock `stop()` takes, so no message is handed over after its partition’s
`PartitionUnassigned` (Pulsar step 8’s fix round).

<a id="i4"></a>
### i4. v5’s internals stay reachable

swissknife main `4c6a13bb`, `PulsarClientInternalsSpecification.kt` (test kit, new):

```diff
+    fun `the Pulsar version on the runtime classpath is the one swissknife was built against`() {
+        assertThat(runtimePulsarVersion()).isInstanceOf<Reached.Applied<String>>().prop(Reached.Applied<String>::value).isEqualTo(BUILT_AGAINST_PULSAR_VERSION)
…
+            assertThat(builder.boundReceiveQueue(NON_DEFAULT_RECEIVE_QUEUE)).isInstanceOf<Reached.Applied<Unit>>()
…
+        assertThat(VectorAcknowledgement.resolve()).isInstanceOf<Reached.Applied<VectorAcknowledgement>>()
```

It runs without a broker in swissknife, pillar and each service’s starter. A Pulsar version that moved an internal the
consumer reaches fails that build, rather than a consumer in production.

<a id="i5"></a>
### i5. The failure policy’s cleanup forms

swissknife main `4c6a13bb`, `SuspendRethrowingAfterTests.kt` (new in J10) beside `RethrowingAfterTests.kt` (older):

```diff
+        assertFailure { suspendRethrowingAfter(cleanUp = { throw cleanupFailure }) { throw thrown } }.isSameInstanceAs(cleanupFailure)
+        assertThat(cleanupFailure.suppressedExceptions).containsExactly(thrown)
…
+        assertFailure { rethrowingAfter(cleanUp = { throw cleanupFailure }) { throw thrown } }.isSameInstanceAs(thrown)
+        assertThat(thrown.suppressedExceptions).containsExactly(cleanupFailure)
```

The two forms disagree on a fatal cleanup failure. The suspending one (J10) throws it; the blocking one hides it
inside the block’s failure. Bringing the blocking one up to the suspending one is parked in
[backlog-parked.md](../backlog-parked.md) (“J10: `rethrowingAfter` and `addSuppressedFailureOf` can hide a fatal
failure”).

<a id="i6"></a>
### i6. Transaction rollback

swissknife `5ebeca50`, `PooledSqlClient.kt` (main code):

```diff
-        val result = try {
+        val result = suspendRethrowingAfter(cleanUp = { transaction.rollback() }) {
…
-        } catch (failure: Throwable) {
-            // A failing rollback never replaces what ended the action, the caller's exception or its cancellation.
-            try {
-                transaction.rollback()
-            } catch (rollbackFailure: Throwable) {
-                failure.addSuppressed(rollbackFailure)
-            }
-            throw failure
```

The hand-written catch hid a fatal rollback failure, and could add a rollback failure to the caller’s own
cancellation. `suspendRethrowingAfter` throws the fatal one and leaves the cancellation alone (J10). `SqlTransactionTests`
checks the rows each transaction leaves.

<a id="i7"></a>
### i7. How the halt is forced

swissknife main `4c6a13bb`, `ProcessHalterTests.kt` (test):

```diff
+        val halter = halter(log = RecordingHaltLog(steps), startThread = { name, _, _ -> steps.add(name) })
+        halter.halt(IllegalStateException("Corrupted data"), CIRCUMSTANCES)
+        assertThat(steps.toList()).containsExactly(ProcessHalter.DEADLINE_THREAD_NAME, "halting while $CIRCUMSTANCES", ProcessHalter.EXIT_THREAD_NAME)
```

The deadline thread starts before the reason is logged, so a log write that blocks can’t stop the halt (J2). This is
what entries 7 and 16 rely on.

<a id="i8"></a>
### i8. Netty modules on one version

gradle-plugins `4a9c58b`, `VersionLineAlignmentRule.kt` (main code), and main `c7c79ba`, `AlignedVersionLinesTests.kt` (test, new):

```diff
+abstract class VersionLineAlignmentRule @Inject constructor(private val group: String, private val versionLinePrefix: String) : ComponentMetadataRule {
+        if (id.group == group && id.version.startsWith(versionLinePrefix)) context.details.belongsTo("$group:$VIRTUAL_PLATFORM_NAME-${versionLinePrefix.trimEnd('.')}:${id.version}")
…
+        val resolved = project.resolveThroughTheConvention(dependencies = listOf("io.netty:netty-common:$NETTY", "$HTTP_CLIENT_GROUP:$HTTP_CLIENT_NAME:$HTTP_CLIENT_VERSION"))
+        assertThat(resolved).contains("io.netty:netty-codec-http2:$NETTY")
+        assertThat(resolved).doesNotContain("io.netty:netty-codec-http2:$NETTY_BEHIND")
```

Pulsar v5’s `async-http-client` kept `netty-codec-http2` one patch behind the rest of Netty. A virtual platform puts
every Netty 4.x module on one version, the highest the graph asks for (gradle-plugins 1.0.71).
