# Backlog K: bounded request concurrency, a read deadline, and errors as codes with parameters

> Written 29 December 2026 for review before any code; revised the same day for the first and second reviews. Two independent
> changes. K-b changes what clients receive when a request is refused, and goes ahead. K-a, which bounds what every
> request together can hold, is **pending the owner's decision**: the lead recommends dropping it, since its gains
> aren't strictly better (503s under bursts, a database stall blocking unrelated endpoints, 408s for slow uploads). Its
> section stays, with the review's facts folded in, so it is ready if the answer is yes. Each lands on its own, with two
> reviewers (K-b is a wire format, K-a concurrency).

## Where things stand

1. **Concurrency.** `jettyLoomServer` runs every request on its own virtual thread with no bound
   (`QueuedThreadPool` with `newVirtualThreadPerTaskExecutor()`). `RequestBodySizeLimit` caps one body at
   `request.body.max.size` (1 MiB), but nothing caps how many bodies are buffered at once: 10,000 concurrent 1 MiB
   uploads hold 10 GiB, and every accepted request goes on to compete for the database pool and Pulsar producers.
2. **Read deadline.** A body is read by blocking reads, each bounded only by Jetty's idle timeout (30 s by default,
   reset on every byte). A sender that sends one byte every 29 seconds holds its buffer, its thread and, once K-a
   exists, its slot, indefinitely.
3. **Errors.** Three shapes reach clients today:
   1. infrastructure refusals (400 lens failures, 408, 413, 500) as `text/plain` English sentences
      (`RequestBodySizeLimit`, pillar's `plainTextRefusal`, `CatchAndLogErrorsRequestFilter`), and the 415 for an
      unsupported content type with an empty body (http4k's `CatchLensFailure`);
   2. `ApiError` as JSON `{ "message": "<English>", "code": "<ULID>" }` for 403 and 422 (pillar
      `RoutingExtensions.apiError`, schema `acme/common/web/api/ApiError.json`);
   3. domain outcomes inside 200 bodies (`"type": "compliance-plan-not-found-error", "is-error": true`), which already
      read as codes. These stay as they are: they are results, not refusals.

   None of 1 and 2 is a code with parameters (api-and-sdk-design rule 14): a client can only show our English, and the
   413 limit is a number inside a sentence.

## K-a: one bound on everything requests hold (pending the owner's decision)

### Target call site

```kotlin
HttpApi(endpoints, configuration, requestFilter, responseFilter)
```

`HttpApi` takes the whole `HttpDrivingAdapter.Configuration` (principle 5), not the fields today's implementation reads,
so a server setting added later changes no caller.

`HttpDrivingAdapter.Configuration.from(environment)` reads the new settings beside the port and body size, refusing
every problem at once, as it does today.

### Settings (declared in swissknife `web-api-utils`, each with its default and meaning)

| Setting | Type | Default | Meaning |
|---|---|---|---|
| `request.admission` | union: `bounded` or `unbounded` | `bounded` | How many requests the server handles at once |
| `request.admission.bounded.maximum.concurrent` | count, 1 to 100,000 | derived from the heap: a quarter of the maximum heap divided by `request.body.max.size` (256 with a 1 GiB heap and 1 MiB bodies) | Requests handled at once; the rest wait |
| `request.admission.bounded.maximum.wait` | duration | `1s` | How long a request waits for a slot before it is answered 503 with `Retry-After` |
| `request.body.read.deadline` | duration | `30s` | How long a request's whole body may take to arrive before it is answered 408 |
| `server.idle.timeout` | duration | `30s` | How long a connection may sit without a byte before Jetty closes it; set explicitly rather than inherited from Jetty's default, since it bounds each blocked read |

The memory bound is then `maximum.concurrent × request.body.max.size`, a quarter of the heap by default, stated in the
setting's doc; an explicit count overrides the derived one. `unbounded` is the explicit off case (configuration rule 2),
never `0`.

### Mechanism

1. **Admission by Jetty's `QoSHandler`** (`maxRequestCount`, `maxSuspend` for the wait, 503 when it runs out), wrapped
   around the handler http4k installs. The review showed this is reachable: `HttpApi` builds the Jetty `Server` itself
   (`jettyLoomServer`), so it can wrap `server.handler` after `Jetty.toServer` sets it and before `start()`. Jetty's
   handler suspends a waiting request without holding a thread, and answers 503 before the body is read, which a
   filter in http4k can't do. No catch block of ours (change J's sweep stays untouched).
2. **Not Jetty's `VirtualThreadPool.setMaxConcurrentTasks`:** it parks the excess tasks without limit or deadline, so
   the queue (and every parked connection's buffers) stays unbounded, and a parked request never gets a 503.
3. **The read deadline lives in `RequestBodySizeLimit`**: it reads in chunks and checks the remaining deadline,
   measured on the monotonic clock from the first read (code-style rule 23), between chunks. A single blocked read is
   still bounded by Jetty's idle timeout, so the worst case is deadline plus idle timeout, stated in the setting's
   doc. Jetty's `minRequestDataRate` was considered: it judges an average rate, so a sender that sends fast and then
   stalls just under the idle timeout passes it.
4. **The health adapter is its own `HttpApi`** on its own port, so probes keep their own slots and a saturated
   service still answers its liveness probe.

### Tests that fail without it (K-a)

1. With `maximum.concurrent = 2`, three requests whose handler waits on a latch: the third is answered 503 with
   `Retry-After` after `maximum.wait`, never reaching the handler; releasing one lets a fourth through.
2. A request refused 503 had its body unread (the stub body stream records reads).
3. A slot is released when the handler throws, and when the body read times out.
4. The idle timeout the setting names is the one the connector runs with.
5. A body sent in two chunks with a pause longer than the deadline but shorter than the idle timeout is answered 408.
6. Each setting changes what it names (configuration rule 5), and a bad value (a bare number, `0`, an unknown case)
   is a named start-up problem.

### Measured: what a bound would protect (30 December 2026)

Measured without changing anything, so the owner decides with numbers. The shapes are element's production chart
(4 CPUs, 4,096 MB) and both services' JVM flags (`-XX:MaxRAMPercentage=70`, ZGC, compact object headers). The tools
were two single-file Java programs: Jetty 12.1.13 built as `jettyLoomServer` builds it, and org.json 20261213 parsing
the body a request reads.

1. **Request threads: no bound.** Each request runs on its own virtual thread. With 1,000 requests arriving together
   and a handler that blocks, all 1,000 were in the handler at once. Jetty's platform pool stayed at 46 threads
   (minimum 8, maximum 200, 1 acceptor, 2 selectors with 4 CPUs) and played no part in the bound.
2. **Heap: 2.87 GB.** 70% of the 4,096 MB limit gives a maximum heap of 2,868,903,936 bytes, as the JVM reports it.
   The heap starts at the JVM's default, 1.5625% of the limit (about 64 MB), and grows. modulith-example has no chart,
   so its heap is 70% of whatever memory its container gets.
3. **One 1 MiB body shaped `[{},{},…]` holds about 28 MiB.**
   1. The body is 349,525 empty objects. Parsed, it holds 27,996,979 bytes: **26.7 times the body**.
   2. The buffered bytes and the decoded text add about 1.7 MB.
   3. In all, 29,674,700 bytes a request, 28.3 times the body.
   4. Under G1, which compresses references, the tree is 20.7 times the body. ZGC can't compress references, so the
      services pay the larger figure. The earlier estimate of about 23 times sat between the two.
   5. Not counted: schema validation, which writes the tree out as text again and has json-sKema parse it into a tree
      of its own. That adds more per request on endpoints that validate, so the real figure is higher.
4. **About 96 such requests at once exhaust the heap,** about 2.8 GB of parse trees from about 100 MB of bodies in
   flight. Today that ends the process: the images run with `-XX:+ExitOnOutOfMemoryError`, so every request in flight
   fails and the pod restarts. The depth and number caps (K5, K6) don't help, since the shape is wide, not deep.
5. **The default this design proposed is about 28 times too generous for this shape.** “A quarter of the maximum heap
   divided by `request.body.max.size`” gives 684 concurrent requests with this heap. At 28.3 MiB each, that's about
   20 GB, 7 times the whole heap. A bound that keeps the worst body shape within a quarter of the heap divides
   by the parse-tree factor too: 2,868,903,936 / 4 / (28.3 × 1 MiB), about **24 requests at once**. That's far fewer
   than a database pool or a modest burst wants, which is the trade-off behaviour change 1 names.
6. **What else would bound it.** A smaller `request.body.max.size` shrinks every term in proportion. Alternatively, a
   cap on the number of values in one body, checked by the strict JSON pass before org.json builds its tree, bounds
   the tree itself (349,525 values here) without bounding concurrency.

### Behaviour changes (K-a)

1. A request beyond the bound waits up to 1 s, then gets 503 (today: always admitted). **Not strictly better**: a burst
   that today succeeds slowly gets 503s, and a database stall holding every slot blocks unrelated endpoints. It trades
   those for a memory bound. The owner's call.
2. A body still arriving after 30 s gets 408 (today: no bound). **Not strictly better** for a slow but honest upload.
3. If K-a goes ahead, every service specification declares 503 (with `Retry-After`) on every operation, and 408 where
   it isn't already declared, in K-b's shape.

## K-b: errors as codes with parameters

### Wire shape (`application/problem+json`, RFC 9457)

```json
{ "type": "/problems/refused", "reason": "http.request-body-too-large", "status": 413, "effect": "not-applied", "maximum-size-in-bytes": 1048576 }
{ "type": "/problems/refused", "reason": "http.invalid-request", "status": 400, "effect": "not-applied", "failures": [ { "location": "body", "name": "pagination", "expected": "object" } ] }
{ "type": "/problems/refused", "reason": "acme.customer-required", "status": 403, "effect": "not-applied" }
{ "type": "/problems/failed", "reason": "http.server-failed", "status": 500, "effect": "may-have-applied" }
```

1. `type` carries the code (rule 13: what to do), as the relative URI reference `/problems/<code>` RFC 9457 expects
   there: `refused`, `missing`, `unavailable`, `failed`. A set that grows only in a major version, so a client can
   switch on it.
2. `reason` is the reason's stable name (rule 14), in the namespace of whoever declares it (`http.` for swissknife's
   transport refusals, `acme.` for pillar's company conventions). Reasons are added freely.
3. `effect` is whether anything changed. Every refusal before a handler ran is `not-applied`; a 500 is
   `may-have-applied`.
4. The remaining members are the reason's properties. **Kebab-case** (decision record below): every other JSON field
   the services exchange is kebab-case (`continuation-token`, `inclusive-minimum-state`), and RFC 9457's own members
   (`type`, `status`) are single words, so nothing clashes; camelCase would make error bodies the one exception.
5. No English. Clients word it; `curl` users read `type` and `reason`. (Question 3 below.)

### Reading bodies that don't match the model

Each case below has its own test in swissknife's serde tests (Tests, item 4).

1. **A known reason with a contradicting `effect`** (say `http.request-body-too-large` sent with `may-have-applied`):
   reads as its code group's `Unrecognised`, keeping the reason name, the fields and the effect it was sent. The
   server that answered is the authority on what happened (a newer version may raise the reason later in the
   request), and a typed case can't hold an effect other than its own, so the reader neither invents a fact nor drops
   one.
2. **Missing `type`, or `about:blank`:** RFC 9457 §3.1.1 says a missing `type` means `about:blank`, a problem with no
   meaning beyond the HTTP status. Without a code there is nothing to switch on, so it reads as the root's
   `HttpFailure.Unrecognised` with `type` `about:blank`, keeping any `reason` and fields, its effect the one sent or
   `may-have-applied` when absent. This is also what a body from a proxy or another framework reads as.
3. **`status` disagreeing with the HTTP status:** RFC 9457 §3.1.2 makes `status` advisory and lets consumers use it to
   recover the original status after an intermediary changed it (a proxy turning a 413 into a 502). The case comes
   from `type` and `reason`, never from either status, so a mismatch never makes a body unreadable; the HTTP status is
   kept as received beside the failure. Our own servers never send a mismatch: `HttpFailureAssertions` fails a test
   whose body `status` differs from the HTTP status (Tests, item 5).

### Model

```kotlin
// swissknife web-api-domain: the wire contract, every reason a typed case made with exactly its facts
sealed interface HttpFailure { val code: Code; val effect: Effect; val reason: ReasonName }
HttpFailure.Refused.requestBodyTooLarge(maximumSizeInBytes = limit)   // makes RequestBodyTooLarge
```

Open at its groups (code-style rule 32): one group per code, swissknife declares the `http.` reasons, pillar declares
`acme.` ones in its own part.

1. **The serde stays plain in swissknife**: it writes and reads the common members and each reason's facts, and knows
   nothing of the schema catalogue (swissknife sits below acme-schema-catalogue). Pillar's serde tests check every
   reason, swissknife's included, against the catalogue's `HttpFailure.json`, so the wire and the published schema
   can't drift.
2. **Reading what it doesn't know:** each code group has its own `Unrecognised` case (`HttpFailure.Refused.Unrecognised`,
   `HttpFailure.Failed.Unrecognised`, …) keeping the reason name and fields as text, so a caller still handles it by
   code. An unknown code (from a newer major version) reads as `HttpFailure.Unrecognised`, a case of the root, keeping
   `type`, `reason`, `effect` and fields; its effect is the one it was sent, or `may-have-applied` when absent, so a
   caller never assumes nothing happened. Wherever it appears, an `effect` value the reader doesn't know
   (`partly-applied` from a newer version, or garbage) reads as `may-have-applied`, like a missing one; on a known
   reason that contradicts the reason's own effect, so it reads as its group's `Unrecognised` (Reading bodies, item 1).
3. Pillar's test assertions (`ApiErrorTestAssertions` becomes `HttpFailureAssertions`) read through the same reader.
4. **Every reason is checked against the catalogue, provably.** Each swissknife-declared reason implements a sealed
   marker, `HttpReason`; the `Unrecognised` cases don't (they carry names nobody declared). swissknife's
   web-api-domain test fixtures publish one sample per `http.` reason, and a swissknife test fails when the leaf
   subclasses of `HttpReason` and the samples' classes differ, so a reason added without a sample breaks swissknife's
   build. Pillar does the same for its `acme.` reasons under its own marker (`AcmeReason`), and pillar's catalogue
   test iterates both sample lists, validating each written sample against `HttpFailure.json`. Without the marker, a
   new `http.` reason would reach the wire unchecked against the published schema until someone remembered to add it.
   1. **Where reasons live:** Kotlin requires a sealed type's direct subtypes to be in its module and package, so every
      `http.` reason lives in `HttpReason`'s package in swissknife web-api-domain, and every `acme.` reason in
      `AcmeReason`'s package in pillar. A reason declared elsewhere doesn't compile, which is what keeps the marker,
      and so the completeness test, honest.
   2. **How the test finds the leaves:** `Class.permittedSubclasses`, walked down to the leaves, not kotlin-reflect's
      `sealedSubclasses`. The JVM 25 target records a sealed class's permitted subclasses in the class file, and
      pillar has no kotlin-reflect, so both repos use the same plain-JVM walk with no new dependency.
5. **`Error.withMessage` is converted, not deleted.** swissknife's `web/api/utils/ErrorUtils.kt` builds a
   `{"message": <English>}` body: no workspace caller, and flawed against rule 14. Its role, building a refusal body
   in the web utilities, is the one K-b needs at every refusal site, so it becomes that builder: it takes an
   `HttpFailure` instead of a sentence and answers the HTTP response (status from the failure, `application/problem+json`,
   body written by the serde, so there is one writer). It is renamed to `Response.failure(failure)` in
   `HttpFailureResponses.kt`, because `Error` clashes with `kotlin.Error` at every call site, and every row of the table
   below answers through it.

### Every refusal site

| Site | Status | Today | Reason |
|---|---|---|---|
| swissknife `RequestBodySizeLimit`, body over the limit | 413 | plain text | `http.request-body-too-large` (`maximum-size-in-bytes`) |
| swissknife `RequestBodySizeLimit`, body unreadable | 400 | plain text | `http.request-body-unreadable` |
| swissknife `RequestBodySizeLimit`, body stopped arriving | 408 | plain text | `http.request-body-timed-out` |
| swissknife `CatchAndLogErrorsRequestFilter` | 500 | plain text | `http.server-failed` |
| pillar `GunZipWithinLimit`, decompressed over the limit | 413 | plain text | `http.request-body-too-large` (`maximum-size-in-bytes`) |
| pillar `GunZipWithinLimit`, not one gzip member | 400 | plain text | `http.request-body-not-gzip` |
| pillar `LensFailureResponses` (lens refused) | 400 | plain text | `http.invalid-request` (`failures`) |
| pillar `catchLensFailuresAsBadRequests`, unsupported content type (today http4k's `CatchLensFailure` answers it) | 415 | empty body | `http.unsupported-media-type` |
| pillar `GatewayInfoContextParsingFilter` | 400 | plain text | `acme.invalid-invocation-context` |
| pillar gateway `GatewayInvocationContextFilter` | 400 | plain text | `acme.invalid-invocation-context` |
| pillar `RoutingExtensions`, authenticated access required | 422 | `ApiError` | `acme.authenticated-access-required` |
| pillar `RoutingExtensions`, unauthenticated access required | 422 | `ApiError` | `acme.unauthenticated-access-required` |
| pillar `RoutingExtensions`, customer required | 403 | `ApiError` | `acme.customer-required` |
| K-a's admission, if it goes ahead | 503 | none | `http.server-busy` (`retry-after-seconds`) |

**Out of scope**, each with its reason:

1. Domain outcomes inside 200 bodies (`"is-error": true`): results the operation defines, not refusals.
2. http4k's 404 for an unknown route and 405 for an unknown method: no body today, and the OpenAPI contract already
   says which routes exist; adding a body is a separate, small change if a client needs one.
3. The success bodies of the health, metrics and OpenAPI (`/api`) endpoints: operator-facing, outside the API
   contract. Their refusals go through the same filters and change shape like every other.
4. Pulsar and NATS failures: messaging, not HTTP.
5. The errors Jetty writes itself: a malformed request (400), a URI too long (414), headers too large (431), and the
   503 while it shuts down gracefully. Jetty answers them before http4k runs, so no filter of ours sees them;
   changing them means a Jetty error handler, a separate change if a client needs one.

### What changes where

1. swissknife: the model, the serde, the `HttpReason` marker and its samples in the test fixtures; `Error.withMessage`
   converted to `Response.failure`; `RequestBodySizeLimit`, `CatchAndLogErrorsRequestFilter` and K-a's 503 answer
   with it.
2. pillar: `plainTextRefusal` and `LensFailureResponses` become typed failures; `ApiError` and `ErrorCode` (ULIDs and
   English messages) are replaced by `acme.authenticated-access-required`, `acme.unauthenticated-access-required` and
   `acme.customer-required`. No shims: nothing outside the workspace reads them (CONTEXT.md).
   `catchLensFailuresAsBadRequests` stops wrapping http4k's `CatchLensFailure`, which answers an unsupported content
   type with 415 and an empty body before its failure function runs; pillar's own filter catches the `LensFailure`
   and answers both cases, the 400 and the 415, through `Response.failure`. The `AcmeReason` marker and its samples,
   and the catalogue test iterating both sample lists.
3. acme-schema-catalogue: `ApiError.json` becomes `HttpFailure.json`, one schema with the common members and
   `additionalProperties` open for each reason's facts, plus one schema per reason the specs reference.
4. modulith-example and element-service-example: every `BadRequest`, `RequestTimeout`, `ContentTooLarge`,
   `UnsupportedMediaType`, `Forbidden`, `ApiError` and `UnexpectedError` response in both `api.yaml` files, their
   examples, and the contract tests asserting them.

### Tests that fail without it

1. Each reason, written and read back, keeps its name, code, effect and facts, one case per reason (wire names pinned
   exactly: they are promised).
2. Each reason validates against the catalogue's schema: pillar's catalogue test iterates swissknife's `http.` samples
   and pillar's `acme.` samples; swissknife's and pillar's completeness tests fail when a reason under `HttpReason` or
   `AcmeReason` has no sample.
3. An unknown reason reads as its code group's `Unrecognised`, keeping name, effect and fields; an unknown code reads as
   the root's `Unrecognised`, defaulting a missing effect to `may-have-applied`; an unknown `effect` value
   (`partly-applied`, and a non-word) reads as `may-have-applied` too, on an unknown code and on a known reason.
4. The three mismatches, one test each: a known reason with a contradicting `effect` reads as its group's
   `Unrecognised` with the effect sent; a missing `type` and an explicit `about:blank` both read as the root's
   `Unrecognised` with `type` `about:blank`; a body whose `status` differs from the HTTP status reads as the case its
   `type` and `reason` name, with the HTTP status kept as received.
5. Each refusal site in the table answers its typed failure, through the service's HTTP API, checked by the contract
   tests against the specs, with the body's `status` equal to the HTTP status. The 415 test sends an unsupported
   content type and fails today on the empty body.
6. `Response.failure` answers the failure's status, `application/problem+json` and the serde's body.
7. No refusal body repeats request content (the lens failure keeps only lens metadata, as today).

### Behaviour changes

Every refusal body changes shape and content type. **Strictly better** by rule 14: clients can act on a stable name
and its facts, in any language; nothing outside the workspace parses today's sentences or ULIDs.

### As built: deleted public APIs and departures from this design

Recorded after the first build and its reviews, and the fix round (29 December 2026). Where this list and the
sections above disagree, this list is what landed.

**Deleted public APIs** (no shims: nothing outside the workspace uses them, CONTEXT.md):

1. swissknife web-api-utils: `Error.withMessage(message): JSONObject` (`ErrorUtils.kt`), replaced by
   `Response.failure(failure, serializer)` in `HttpFailureResponses.kt`.
2. swissknife web-api-domain: `ApiError` and `ErrorCode` (they lived in swissknife, not pillar as "What changes where"
   says), replaced by the `acme.` reasons.
3. pillar json-serialization-web-api: `ApiError.jsonSerde`.
4. pillar web-api-utils: `Response.plainTextRefusal(status, reason)`.
5. pillar web-api-test-utils: `isApiError(code, message)` and `isApiErrorWithCode(code)`, replaced by `isFailure` and
   `isFailureOf`.
6. acme-schema-catalogue: `acme/common/web/api/ApiError.json`, replaced by `HttpFailure.json` and the per-reason
   schemas.

**Departures**, each with its reason:

1. **The schema is a union of closed per-reason schemas, and reading never validates against it** (replaces "What
   changes where", item 3). `HttpFailure.json` is a `oneOf` of one closed schema per reason, so the catalogue and the
   contract tests catch a misspelt or missing fact. Being closed, it would refuse any reason or fact a newer server
   adds, so clients read with the lenient reader (`HttpFailure.acmeJsonSerde`, a plain `JsonSerde`) and never validate
   against it; the schema's own description says so. The strict schema (`HttpFailure.acmeJsonSchema`) is used only by
   pillar's serde test specification and by the services' contract tests.
2. **`Response.failure` takes the serializer**, since swissknife's writer knows only the `http.` reasons; pillar adds
   `Response.acmeFailure(failure)`, which passes its serde.
3. **No `code` property on the model** (replaces `val code: Code` in "Model"). The code is the group the case belongs
   to (`Refused`, `Missing`, `Unavailable`, `Failed`), so a `when` over the groups is the switch, and a separate
   property could only disagree with it. The wire shape is unchanged: `type` is still `/problems/<code>`.
4. **`http.invalid-request` failures carry a `problem` fact** (`missing` or `invalid`), from the lens failure's kind;
   a value the reader doesn't know reads as `Problem.Unrecognised(name)`. The same holds for every closed set inside a
   reason (`measured`, the invocation context's `source`): an unknown value is that set's `Unrecognised` case, kept by
   name, for reading only, and the serde refuses to write one, so a server can't send a body its own schema refuses.
5. **`Unrecognised` cases keep each unknown fact as its JSON text**, and their `reason` and `status` are nullable, since
   a body from a proxy or another framework may carry neither.
6. **Pillar's OpenAPI rules check `application/problem+json`** (example required, example compliant with its schema),
   and swissknife's `ExamplesSchemaComplianceRule` now checks every `+json` media type: before, it checked
   `application/json` only, so problem+json examples were silently skipped.
7. **A new pillar module, `web-api-domain`**, holds `AcmeReason` and its reasons: sealed subtypes must share the
   marker's module, and json-serialization and web-api-utils both need them.
8. **`Declared` and `Undeclared` are facets, not subtypes.** The root's direct subtypes are exactly the four groups and
   `Unrecognised`, so a `when` over them is exhaustive with no `else`. `Declared` (reason name and status) is
   implemented by every typed reason, and `Response.failure` takes only a declared failure, so an `Unrecognised` can't
   be answered. `Undeclared` is sealed over the `Unrecognised` cases. Every type holding received text (the
   `Unrecognised` cases, `InvalidRequest.Failure`, `InvalidInvocationContext.Source.Header`) is a plain class whose
   `toString` escapes control, bidirectional and zero-width characters (`withControlCharactersEscaped`, public in
   swissknife web-api-domain), since that text comes from whoever sent the body.
9. **Facts restored where a plain-text refusal said more than its first typed form.** `http.request-body-too-large`
   says whether the limit applied to the body as sent or after decompression (`measured`: `as-sent`, `decompressed`).
   `acme.invalid-invocation-context` says where the context came from (`source`): for the header, which header, how
   many occurrences it allows, its encoding (an enum) and the schema its content must match; for the gateway, nothing
   more. Every value is ours, never echoed from the request, and the header's occurrences and encoding come from the
   constants its parsing enforces, so the refusal can't drift from what is checked.
10. **Bounds on what the reader takes from a response.** `Response.receivedFailure` reads a code and an effect only
    from an `application/problem+json` body of at most 64 KiB (`MAXIMUM_RECEIVED_FAILURE_BODY_SIZE_IN_BYTES`);
    anything else reads as `about:blank`, `may-have-applied`, with no fields. `status` is read only when it is a JSON
    number, and number facts must be numbers, so a long digit string is never parsed.
11. **The effect comes from `effect` alone.** A typed case's effect is its group's (`not-applied` for refusals, missing
    and unavailable; a failure's is its own), checked by a test over every sample; a received failure's effect is the
    one sent, so a received `Refused` promises nothing about what the server did beyond what it said.
12. **swissknife's serde is `HttpFailure.httpReasonsJsonSerde`**, named for what it reads, so it isn't mistaken for the
    serde a service uses (pillar's `acmeJsonSerde`).
13. **`isFailure` and `isFailureOf` take the deserializer** in swissknife's test utilities; pillar's thin wrappers pass
    its serde and validate the body against the strict schema. swissknife's serde README gives the recipe for a service
    declaring reasons of its own.

## Questions for the owner

1. **K-a at all** (the lead recommends dropping it). If yes: a concurrency bound derived from the heap, 1 s wait, 30 s
   body deadline, 30 s idle timeout, revisited with a load run.
2. **problem+json with `type` as `/problems/<code>`** (recommended: a standard every HTTP client library recognises)
   **or our own media type**.
3. **No English in error bodies** (recommended, rule 14) **or a `title` beside the code for humans reading raw
   responses**.

## Decision records

Entries for the project's decision records when K-b lands.

1. **Kebab-case extension members, departing from a SHOULD.** RFC 9457 §4 says extension member names SHOULD use only
   letters, digits and `_`, so that they can be serialised in formats other than JSON. That SHOULD exists for the XML
   form (Appendix B), which we don't serve; we serve `application/problem+json` only. Kebab-case keeps error bodies
   consistent with every other field the services exchange. Revisit if we ever serve `application/problem+xml`.
2. **`type` is `/problems/<code>`, which resolves to nothing served.** Accepted: clients switch on the value, never
   fetch it. RFC 9457 §3.1.1 recommends absolute URIs, and a full path when a relative one is used, which this is.
   The alternative is an absolute URI under a domain we own (say `https://problems.<domain>/<code>`); it costs a
   domain choice nobody needs today, and switching to it is a major-version change of `type`.
3. **Clients read failures leniently and never validate them against the published schema.** The catalogue's
   `HttpFailure.json` is closed per reason, so it checks what our servers send; a client validating against it would
   refuse every reason or fact a newer server adds. The lenient reader maps what it doesn't know to `Unrecognised`
   cases instead. Revisit if the schema ever becomes open per reason.
4. **What a client takes from a failure response is bounded**: only `application/problem+json`, at most 64 KiB,
   `status` and number facts only as JSON numbers. A response outside the bounds reads as `about:blank`,
   `may-have-applied`, so a hostile or broken server can't make a client hold or parse more than that. Revisit if a
   legitimate failure body ever needs more.

## Order and reviews

1. K-b now, landing in this order, each step one change:
   1. acme-schema-catalogue: adds `HttpFailure.json` and the per-reason schemas and removes `ApiError.json`, in one
      version. Nothing breaks: pillar still pins the previous catalogue version.
   2. swissknife: the model, serde, `HttpReason` and its samples, `Response.failure`, and its own refusal sites.
   3. pillar: the switching change, bumping both the catalogue and swissknife versions, with its reasons, its refusals,
      the 415 filter and the catalogue test.
   4. modulith-example and element-service-example: specs, examples and contract tests.

   Two reviewers (wire format); one hostile-input review of the reader.
2. K-a only if the owner says yes, after K-b, adding `http.server-busy` and the 503 and 408 declarations. Two reviewers
   (concurrency).
