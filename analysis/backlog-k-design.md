# Backlog K: bounded request concurrency, a read deadline, and errors as codes with parameters

> Written 29 December 2026 for review before any code; revised the same day for the first review. Two independent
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
   1. infrastructure refusals (400 lens failures, 408, 413, 415, 500) as `text/plain` English sentences
      (`RequestBodySizeLimit`, pillar's `plainTextRefusal`, `CatchAndLogErrorsRequestFilter`);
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
4. The remaining members are the reason's properties. **Kebab-case, recorded as a choice:** every other JSON field the
   services exchange is kebab-case (`continuation-token`, `inclusive-minimum-state`), and RFC 9457's own members
   (`type`, `status`) are single words, so nothing clashes; camelCase would make error bodies the one exception.
5. No English. Clients word it; `curl` users read `type` and `reason`. (Question 3 below.)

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
   caller never assumes nothing happened.
3. Pillar's test assertions (`ApiErrorTestAssertions` becomes `HttpFailureAssertions`) read through the same reader.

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
| http4k `CatchLensFailure`, unsupported content type | 415 | http4k's | `http.unsupported-media-type` |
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
3. The health, metrics and OpenAPI endpoints: operator-facing, outside the API contract.
4. Pulsar and NATS failures: messaging, not HTTP.

### What changes where

1. swissknife: the model and serde; `RequestBodySizeLimit`, `CatchAndLogErrorsRequestFilter` and K-a's 503 answer
   with it.
2. pillar: `plainTextRefusal` and `LensFailureResponses` become typed failures; `ApiError` and `ErrorCode` (ULIDs and
   English messages) are replaced by `acme.authenticated-access-required`, `acme.unauthenticated-access-required` and
   `acme.customer-required`. No shims: nothing outside the workspace reads them (CONTEXT.md).
3. acme-schema-catalogue: `ApiError.json` becomes `HttpFailure.json`, one schema with the common members and
   `additionalProperties` open for each reason's facts, plus one schema per reason the specs reference.
4. modulith-example and element-service-example: every `BadRequest`, `RequestTimeout`, `ContentTooLarge`,
   `UnsupportedMediaType`, `Forbidden`, `ApiError` and `UnexpectedError` response in both `api.yaml` files, their
   examples, and the contract tests asserting them.

### Tests that fail without it

1. Each reason, written and read back, keeps its name, code, effect and facts, one case per reason (wire names pinned
   exactly: they are promised).
2. Each reason validates against the catalogue's schema (pillar's serde tests).
3. An unknown reason reads as its code group's `Unrecognised`, keeping name, effect and fields; an unknown code reads as
   the root's `Unrecognised`, defaulting a missing effect to `may-have-applied`.
4. Each refusal site in the table answers its typed failure, through the service's HTTP API, checked by the contract
   tests against the specs.
5. No refusal body repeats request content (the lens failure keeps only lens metadata, as today).

### Behaviour changes

Every refusal body changes shape and content type. **Strictly better** by rule 14: clients can act on a stable name
and its facts, in any language; nothing outside the workspace parses today's sentences or ULIDs.

## Questions for the owner

1. **K-a at all** (the lead recommends dropping it). If yes: a concurrency bound derived from the heap, 1 s wait, 30 s
   body deadline, 30 s idle timeout, revisited with a load run.
2. **problem+json with `type` as `/problems/<code>`** (recommended: a standard every HTTP client library recognises)
   **or our own media type**.
3. **No English in error bodies** (recommended, rule 14) **or a `title` beside the code for humans reading raw
   responses**.
4. **Split K-b's acme-schema-catalogue part out** if the owner wants the schema published first; otherwise one batch
   across five repos.

## Order and reviews

1. K-b now: swissknife (model, serde), pillar (reasons, refusals, serde tests against the catalogue),
   acme-schema-catalogue, both services. Two reviewers (wire format); one hostile-input review of the reader.
2. K-a only if the owner says yes, after K-b, adding `http.server-busy` and the 503 and 408 declarations. Two reviewers
   (concurrency).
