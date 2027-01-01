# K7: a response body that fails partway is aborted, not passed off as complete

> **In short:** today, when a response body fails while Jetty is sending it, the client gets a well-formed response
> with the handler's status (usually 200) and a truncated body. Nobody logs the failure. The fix is a Jetty response
> wrapper, installed by `HttpApi` just inside K6's halting handler, that holds back the empty “last” write http4k
> makes when it closes the body's stream. When the handler then fails:
>
> 1. a response with bytes already sent is aborted;
> 2. a response with nothing sent yet gets K5's fixed 500.
>
> On success, Jetty sends the last write itself.
>
> One decision is the owner's (below): **no production endpoint streams a body today**, so this guards a failure no
> live request can hit yet. I recommend parking the change, with this design ready, until the first streaming body
> arrives, and landing it with that body.

## The problem

http4k's Jetty handler copies a response's body into Jetty like this (`Http4kJettyHttpHandler.kt`, http4k 6.61.0.0):

```kotlin
body.stream.use { input -> Content.Sink.asOutputStream(response).use { output -> input.copyTo(output) } }
```

When the copy throws, `use` closes the output stream on the way out. Closing Jetty's `ContentSinkOutputStream` writes
`last = true` (`ContentSinkOutputStream.java:92-102`, Jetty 12.1.13), and that completes the response. The failure
then reaches Jetty, but there is nothing left to fail:

| When the body fails | What the client gets today | Who logs it |
|---|---|---|
| After some bytes were sent, no `Content-Length` | a complete chunked response: the handler's status, a truncated body, the terminating chunk | nobody (below) |
| Before any byte was sent, no `Content-Length` | the handler's status with an empty body and `Content-Length: 0`. Jetty computes the length from the bytes written (`HttpChannelState.java:1580-1585`) | nobody |
| With a `Content-Length` set | the response is aborted, since the last write sees the length mismatch (`HttpChannelState.java:1382-1396`) | not established: the write failure takes the stream-failure path, which logs at debug level; test 3 records it |

**Nobody logs it, from reading the code.** The failure comes out of `handle` after the last write has completed, so
Jetty's `completeChannelCallback` finds the response committed and its last send complete. It fails no stream, since
`lockedGetCompleteStreamFailure` adds the callback's failure only in the `FAILED` send state
(`HttpChannelState.java:661-673`), and it never calls `Response.writeError`, the step that logs at warning level. The
copy runs outside http4k's filters, so `catchAndLogErrors` never sees it either. K7's tests pin this.

The truncated 200 is the worst way to fail: the client takes a partial answer for a whole one. It defeats K5's fixed
500 in the same way, and applies to any failure in a body, fatal or not. K6 left it as this follow-up (K6 design,
appendix A, “What the client gets before the halt”).

**Who can hit it today: nobody, on our services.** Every response body in swissknife, pillar and the two services is
built in memory. A search of the four repositories' main sources finds no streaming response body: the only `Body` of
a stream is a request body in pillar's test specification. Copying an in-memory body can only fail on the write:

1. **The client went away,** and then it sees nothing anyway.
2. **The JVM ran out of memory,** and `-XX:+ExitOnOutOfMemoryError` ends the process.

So this design guards the first streaming body (a large report sent as it's generated, say), not a live defect.

## The idea

1. **Hold back the empty last write.** `HttpApi` wraps the Jetty `Response` it hands to http4k in a
   `Response.Wrapper`. The wrapper treats a write of `last = true` with no content as already done: it succeeds that
   write's callback at once, without passing the write on. Any write carrying content goes through unchanged, even a
   last one.
2. **On success, Jetty completes the response.** http4k calls `callback.succeeded()` after the copy. Jetty then sends
   the last write itself, since none was sent (`completeChannelCallback`: “is a last stream send needed”,
   `HttpChannelState.java:1700-1726`). The client gets the same bytes as today: the terminating chunk, or the computed
   `Content-Length` when nothing was written.
3. **On failure, Jetty fails the response.** The failure propagates out of `handle`, and Jetty fails the request's
   callback.
   1. **Nothing sent yet:** the response isn't committed, so Jetty answers through its error handler. That's K5's
      fixed 500 with the `http.server-failed` body, with every header the handler had set dropped, except `Server` and
      `Date` (`ErrorResponse`, `HttpChannelState.java:1840-1873`).
   2. **Bytes already sent:** the response is committed and its last write never happened. Jetty marks the send
      failed and fails the stream, which aborts it (`HttpChannelState.java:1773-1777`, then `completeStream` once the handler returns, `HttpChannelState.java:819-836`).
4. **The wrapper logs the failure.** In the aborted case, Jetty logs it only at debug level (“aborting”,
   `HttpConnection.java:1711-1713`). So the wrapper logs a body failure at warning level, naming the request's method
   and path (never its query), like K6's halt. It logs at debug level when the failure came from the client side (a
   write to the response failed), since a client hanging up isn't a server fault and would otherwise flood the log.
5. **It sits just inside K6's handler.** `HttpApi` installs both after `asServer`, around whatever http4k put in the
   server:

   ```kotlin
   jetty.handler = FatalFailureHaltingHandler(FailedBodyAbortingHandler(jetty.handler), halter)
   ```

   K7's wrapper rethrows every failure unchanged, so K6 still sees each one.

## What the client sees

| Client and connection | A body that fails after bytes were sent |
|---|---|
| HTTP/1.1, chunked (no `Content-Length`): every streaming body | Jetty closes the connection without the terminating zero-length chunk (`HttpStreamOverHTTP1.abort` closes the endpoint). Every conforming client reports an incomplete body: Java's `HttpClient` throws an `IOException`, curl exits with code 18 (“transfer closed with outstanding read data remaining”) |
| HTTP/1.1, `Content-Length` set | the connection closes before the declared length, as today. Clients report a short body |
| HTTP/1.0, or HTTP/1.1 with `Connection: close` and no `Content-Length` | the body is delimited by the connection closing, so an abort looks exactly like the end of the body. This can't be fixed without a length. HTTP/1.0 clients are rare, and our clients speak HTTP/1.1 |
| HTTP/2 | Jetty resets that one stream (`RST_STREAM`), and the connection and its other streams carry on. **Not reachable today:** `jettyLoomServer` installs only `HttpConnectionFactory` (HTTP/1.1). If an HTTP/2 connector is added, the same test should run over it |
| Through a reverse proxy | the proxy sees its upstream close early. A streaming proxy passes that on as its own abort, and a proxy that buffers the whole response may answer 502 instead. Either is a failure the client sees; which one depends on the proxy, so it's to confirm for each deployment |

A body that fails before any byte is sent gets K5's 500 in every case. That's the case where K5's fixed answer is
lost today.

An aborted response looks like a network failure. So, for a request that changes something, the client can't tell
whether it applied, which is exactly what K5's `may-have-applied` effect already says about a 500. Clients that retry
idempotent requests on a reset connection will retry a `GET`, which is what they should do.

## Decision for the owner

**1\* Land now, or with the first streaming body?**

1. **Land with the first streaming body (recommended).** Principle 7: no request can reach this behaviour today, so
   until then it's code to read, test and keep in step with Jetty and http4k for no live benefit. The design is ready,
   and the change is small: one wrapper, about 30 lines, and its tests. It should ship in the same change as the
   first body that streams, so that change can't ship without it. I'd add one line to the swissknife backlog saying
   so.
2. **Land now.** `HttpApi` is a library entry point: any endpoint may return any http4k body, and the failure it
   prevents is the worst kind, a partial answer taken for a whole one. The cost is the upkeep above.

Either way, K6 lands first and doesn't depend on K7. K6's third test asserts only that the halt is called, as its
design already says.

## Appendix A: how it works

### Where to hook it

| Option | How | Cost | Verdict |
|---|---|---|---|
| 1. A response wrapper that holds back the empty last write | a `Handler.Wrapper` passes a `Response.Wrapper` down to http4k's handler | depends on http4k closing the stream with an empty last write, which Jetty's `ContentSinkOutputStream.close` does. A test pins it | proposed |
| 2. Our own handler instead of `Http4kJettyHttpHandler` | copy http4k's handler with a transfer that doesn't close on failure | forks http4k's request conversion (`asHttp4kRequest` is `internal`), so every http4k upgrade must be checked against the copy. It also replaces http4k's `Jetty` server config, since that's what installs the handler | rejected: more code, coupled to http4k internals |
| 3. Fix it in http4k | `transferTo` closes the output stream only after a successful copy | best for everyone, but it waits on a release | propose it upstream, worded generically. Once a release has it, option 1 goes |
| 4. Buffer each body in memory before sending | a filter turns every stream into an in-memory body, so failures come before the commit | memory grows with the body, and streaming is lost, the one case this is for | rejected |
| 5. Signal the failure in a trailer | send a trailer saying the body failed | clients don't read trailers, so they still see a complete success | rejected |

### The wrapper

`FailedBodyAbortingHandler` is a `Handler.Wrapper` in `web-api-utils`, next to K6's handler. It is `internal`, and
`HttpApi` installs it.

1. `handle(request, response, callback)` calls the wrapped handler with `BodyEndHoldingResponse(response)`.
2. `BodyEndHoldingResponse.write(last, content, callback)`:
   1. `last` with no content: succeeds `callback` at once and records that the body ended;
   2. anything else: passes on to the wrapped response, recording if that write fails (the client side failed).
3. If the wrapped handler throws, the handler logs the failure, at warning level or at debug level when a write had
   failed, naming the request's method and path. It then rethrows the failure unchanged.

Jetty's error path never goes through the wrapper. `Response.writeError` writes through Jetty's own `ErrorResponse`
and its own callback, so K5's 500 is written whole.

### How it fits K6

1. **Order.** K6's handler is outermost and sees every failure, K7's own included. K7's handler rethrows unchanged,
   so K6's halt is called exactly as before. K6's halt returns at once, so the abort isn't delayed.
2. **K6's table changes when K7 lands.** In K6's “What the client gets before the halt”, the two body rows become:
   1. before any byte: the fixed 500;
   2. after bytes were sent, with or without `Content-Length`: aborted.

   That doc is updated in the same change (docs follow behaviour), and K6's third test gains the client's view.
3. **A correction to K6, from this reading.** K6's appendix says that, for a body failure on a committed response,
   Jetty's `Response.writeError` logs the failure and only fails the callback. Per the code above, Jetty doesn't call
   `writeError` there at all, so it logs nothing. It changes nothing in K6's behaviour: its halter logs every fatal
   failure itself. K6's “Logging” item should say Jetty's warning covers only failures before the response is
   committed.
4. **Landing.** Both change `HttpApi.server()`, so K7 lands after K6.

### Tests, through a real server

They use raw sockets, as K5's `HttpApiTests` do (`exchange`), since only the bytes on the wire show a missing
terminating chunk. Each one is written first against today's code, where it fails as the problem table says.

1. **A body that fails after bytes were sent is aborted.** An endpoint returns a streaming body that yields 10 KB,
   then throws an exception. The client reads the status line, the headers and 10 KB of chunks, then end of stream
   with no terminating chunk. The server keeps serving: a second request on a new connection is answered.
2. **A body that fails before any byte gets the fixed 500.** The body throws on its first read. The client gets K5's
   500, with `application/problem+json` and the `http.server-failed` body, none of the handler's headers, and the
   connection kept alive.
3. **A body with a `Content-Length` is still aborted.** As test 1, with the length declared: the connection closes
   short of it.
4. **Bodies that succeed are unchanged.** In memory, streaming, empty, a `HEAD` and a 204: each gets the same bytes
   and framing as today (`Content-Length` or chunked with its terminating chunk), and the connection stays alive.
5. **A fatal failure in a body halts and aborts.** The body throws `StackOverflowError` after 10 KB: K6's recording
   halter is called once, and the client sees the abort.
6. **The failure is logged once.** Test 1 records one warning naming the method and path, without the query.
7. **A client hanging up isn't a server fault.** The client closes the socket while a large body is being written:
   one debug line and no warning, and the server keeps serving.
8. **Through Java's `HttpClient`.** Test 1 seen by a real client: `send` throws an `IOException`, never returning a
   200. This is the check a reader can trust without reading HTTP framing.

### What the rule skips or blocks

1. **Code that expects the last write to go out inside `close`.** Nothing between our wrapper and http4k's handler
   does. http4k's `StatisticsHandler` counts on completion, not on the last write, and no `GzipHandler` is installed.
   A handler added there later that ends its output with a last write carrying content (compression does) passes
   through unchanged, since only an empty last write is held back.
2. **The handlers the wrapper covers.** It wraps whatever http4k put in the server, which can include its WebSocket
   and server-sent-events handlers. `HttpApi` passes neither today. If one is added, holding back its empty last
   write is still harmless: Jetty sends it when the handler's callback succeeds. A test should pin that when it
   happens.
3. **When the terminating chunk goes out.** It's sent when the handler's callback succeeds instead of inside `close`:
   the same thread, a few calls later.
4. **Keep-alive.** An aborted response closes its HTTP/1.1 connection, so the client's pool reconnects, and any
   requests pipelined behind it on that connection are dropped. A failed body is rare enough that this costs nothing
   noticeable.
5. **What it can't fix.** Close-delimited responses (HTTP/1.0, or `Connection: close` with no length) look complete
   when aborted. Neither can it fix what a proxy does with an abort.
6. **The 500's headers.** Headers the handler set before the body failed (a `Content-Type`, a `Location`) are dropped
   from K5's 500, as Jetty's error response keeps only `Server` and `Date`. That's right for a failure.
7. **Rules it now runs before.** It runs inside K6's handler and outside http4k's filters, so no filter's rule changes:
   `RequestBodySizeLimit`'s 413, 400 and 408 answers are in-memory bodies, written whole as today.

### Rollout

One swissknife change in `web-api-utils`, after K6 lands:

1. `FailedBodyAbortingHandler` and its response wrapper, installed in `HttpApi.server()`;
2. the tests above;
3. `HttpApi`'s KDoc: a failing body is aborted, or answered with the fixed 500 when nothing was sent;
4. K6's design table and its logging item, as above.

The services need no change: they get it with the swissknife version. Separately, an upstream http4k issue proposing
option 3.
