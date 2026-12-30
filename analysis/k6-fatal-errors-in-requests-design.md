# K6: a fatal failure while serving a request halts the process

> **In short:** today a fatal failure other than running out of memory (a class that can't link, a stack overflow)
> inside an HTTP request is caught and logged by Jetty, and the service keeps serving in a state nobody can trust. I'd suggest an outermost Jetty handler
> that hands such a failure to the service's `ProcessHalter`, as the message processors already do, and lets Jetty
> answer the request as it does now. Two decisions are asked of the owner, at the end of this page.

## The problem

The failure policy says a fatal failure (`VirtualMachineError`, `LinkageError`) is one no caller can handle, so every
broad catch passes it on and the process is meant to halt. The message processors honour that: each is built with
`onFatalFailure = ProcessHalter.fromEnvironment(environment)::halt`. The HTTP path doesn't.

1. `catchingFailures`, and so `catchAndLogErrors`, rethrows a fatal failure, as the policy says.
2. It reaches Jetty 12.1, which catches every `Throwable` a handler throws (`HttpChannelState`:
   `catch (Throwable t) { request._callback.failed(t); }`), logs it at warning level in `Response.writeError`, answers
   500, and goes on serving.

A real out-of-memory already ends the process: both services' images run with `-XX:+ExitOnOutOfMemoryError` (the
`jvmFlags` in each starter's `build.gradle.kts`, the migrator's too), so the JVM exits at once, without its shutdown
hooks. Every other fatal failure keeps serving: a `NoClassDefFoundError` from a half-deployed jar, an
`ExceptionInInitializerError`, a `StackOverflowError`, or another `VirtualMachineError`. Each leaves a process that
answers some requests and fails others, while its health check still says it's ready. A restart would put it right;
nothing asks for one.

## The idea

1. An outermost Jetty handler wraps whatever http4k installs. When a fatal failure comes out of the request, it calls
   the configured `onFatalFailure` (in services, `ProcessHalter.halt`), then rethrows it unchanged.
2. Jetty then answers as today. With K5's error handler, the client gets the fixed `http.server-failed` body, a 500
   whose effect is `may-have-applied`. If the response was already committed, the connection is cut instead.
3. `ProcessHalter.halt` returns at once, since the orderly exit and the forced deadline run on threads of their own. The
   request thread isn't held, so it can't block the shutdown that waits for it.
4. `HttpApi`, and the adapters built on it, take `onFatalFailure` as the message processors do. Services wire
   `ProcessHalter.fromEnvironment(environment)::halt`, so the halt honours the configured shutdown grace period.

Why now: K5 makes what the client sees safe, but leaves the process running after the failure. That was the reason
this change was split out. It's small, and it depends only on K5 landing first.

## Decisions asked of the owner

1. **Is a `StackOverflowError` fatal on the request path?** The policy counts it as fatal, since it's a
   `VirtualMachineError`. With this change, any request that can be made to recurse deeply enough restarts the
   process: one hostile request becomes an outage for everyone connected. JSON parsing already bounds nesting at 512,
   so I know of no such request today, but the risk grows with every recursive reader. I'd lean towards keeping it
   fatal, for one rule everywhere, and treating deep recursion on hostile input as the bug, as the parser does. The
   other choice is to answer it as a plain 500 on the request path only.
2. **Should the first halt win?** Several requests can hit the same failure at once, and each would call `halt`. Today
   that starts several deadlines and exit threads. The process still stops, since the second `exit` blocks and the
   first deadline forces it, but the halt is logged several times. I'd suggest making `ProcessHalter.halt` act once,
   which helps the message processors too.

## Appendix A: how it works

### Where the fatal failure surfaces in Jetty 12.1

1. `Http4kJettyHttpHandler.handle` runs the http4k application on the request's own virtual thread, and copies the
   response into Jetty's.
2. Whatever it throws goes up through the handler chain to `HttpChannelState`, which catches every `Throwable` and
   fails the request's callback.
3. The callback calls `Response.writeError(request, response, callback, 500, message, cause)`. That logs the cause at
   warning level. If the response isn't committed, it calls the server's error handler with an `ErrorRequest` holding
   the cause (attribute `org.eclipse.jetty.server.error_exception`); if it is, it just fails the callback, and Jetty
   aborts the connection.
4. A handler wrapped around http4k's sees the failure at step 2, committed or not. The error handler sees it only at
   step 3, and only when nothing was committed. That's why I'd suggest the wrapper rather than the error handler.

### What the client gets before the halt

| When the failure happens | What the client gets |
|---|---|
| Before the response is committed (nearly always) | 500, `application/problem+json`, the fixed `http.server-failed` body |
| While a committed body is being written | the connection closes mid-response |
| Another request, during the orderly shutdown | Jetty's graceful stop finishes it if it's in flight; a new one is refused (connection refused, or 503 depending on how far the stop has got; I haven't verified which in Jetty 12.1) |
| Anything still running when the grace period ends | the connection resets as the process stops |

Every one of these reads as `may-have-applied` or as a failed connection. A client never mistakes them for a refusal.

### How it fits `catchAndLogErrors` and `catchingFailures`

1. Neither changes. `catchingFailures` keeps rethrowing fatal failures, and `catchAndLogErrors` keeps answering every
   other failure itself, so the wrapper only ever sees what the policy passes on.
2. The wrapper is the one place on the HTTP path that acts on a fatal failure, as the processor's `onFatalFailure` is
   on the messaging path. A filter couldn't take its place: a filter runs inside http4k, so it misses failures while
   the response is copied to Jetty, and it could be left out of a filter chain.
3. `Throwable.isFatal` is internal to the failure policy today. The wrapper needs it, so I'd make it public there,
   keeping one definition of what counts as fatal.

### Which failures count

The failure policy's own list, unchanged. A JVM-raised `OutOfMemoryError` never reaches the wrapper in our services, since
`-XX:+ExitOnOutOfMemoryError` ends the process where it's thrown; the wrapper still covers one thrown by code, and any
service run without that flag.

1. `VirtualMachineError`: `OutOfMemoryError`, `StackOverflowError`, `InternalError`, `UnknownError`.
2. `LinkageError`: `NoClassDefFoundError`, `ExceptionInInitializerError`, `UnsatisfiedLinkError`,
   `IncompatibleClassChangeError` and the rest.

Everything else (exceptions, `AssertionError`, `NotImplementedError`) stays a 500 answered by `catchAndLogErrors`,
with no halt.

### Testing it without stopping the test JVM

`ProcessHalter`'s public constructor takes `exit` and `forceHalt` functions, and its tests already pass recorders
(`ProcessHalter(exit = { exitStatus.complete(it) }, forceHalt = {}, shutdownGracePeriod = 1.minutes)`). The HTTP tests
would pass `onFatalFailure` a recorder, or a `ProcessHalter` built that way, and go through a real server over a socket,
as K5's tests do.

1. An endpoint throwing `NoClassDefFoundError`: the halt is called once, with that failure, and the client gets the
   fixed 500 body.
2. An endpoint throwing an exception: no halt, and the same 500 from `catchAndLogErrors`.
3. A response whose body throws a `StackOverflowError` after it's committed: the halt is still called (the case the error
   handler alone would miss).
4. A fatal failure in a filter before routing (in `RequestBodySizeLimit`'s place): the halt is called.
5. Halting doesn't hold the request thread: the response arrives while a recording halter's `exit` blocks.

### What the rule skips or blocks

1. **The shutdown hooks.** `halt` starts `exitProcess` on its own thread, which runs `stopOnJvmShutdown`'s hook and so
   the service's `stop()`: the HTTP adapters (Jetty's graceful stop, 5 seconds by default), the modules, then Pulsar.
   The failing request has finished by then, since the wrapper rethrows at once and Jetty writes the 500, so Jetty's
   graceful stop never waits on it. Test 5 in the list above holds that.
2. **In-flight requests on other virtual threads.** Jetty's graceful stop lets them finish, and their effects may
   apply. Whatever runs past the halter's grace period (30 seconds by default) is cut by the forced halt. Their clients
   see `may-have-applied` or a reset, never a false refusal.
3. **New requests during the shutdown.** Jetty stops accepting them: the connector closes, or a request that gets in is
   answered 503 (not verified for Jetty 12.1's graceful stop).
4. **The health endpoint.** It's a second `HttpApi`, wired the same way, so it halts on its own fatal failures too. It
   stops during the shutdown like the rest, and the orchestrator sees the process go.
5. **A second fatal failure during the shutdown** still calls `halt`. The first deadline forces the stop whatever the
   second does (decision 2 asks whether to make that explicit).
6. **What the wrapper can't see:** failures on Jetty's own threads outside a request (acceptor, selector), coroutines a
   handler launches and doesn't await, and failures a third-party library swallows. These stay as they are today.
7. **Logging:** Jetty logs the failure at warning level, and `ProcessHalter` logs it again at error level as it halts.
   I'd keep both, since the first says which request failed and the second says why the process stopped.

### A related point, outside K6

Jetty's graceful-shutdown 503 carries no body under K5, so a client reads it as `about:blank`, `may-have-applied`,
although the request never reached a handler and nothing applied. That holds for every graceful stop, not only one a
halt starts. A declared reason for it (an `Unavailable` case with effect `not-applied`, or K-a's `http.server-busy` if
that goes ahead) would let clients retry it safely. It'd be its own change.

## Appendix B: alternatives considered

| Where to halt | Sees committed responses | Can be left out | Verdict |
|---|---|---|---|
| Outermost Jetty handler (proposed) | yes | no, `HttpApi` installs it | suggested |
| K5's error handler | no | no | misses failures while a body streams; mixes presentation with lifecycle |
| An http4k filter | no, and misses failures while the response is copied | yes, it could be left out of a chain | rejected |
| A JVM-wide uncaught-exception handler | no, since Jetty catches first | no | never runs for requests |
