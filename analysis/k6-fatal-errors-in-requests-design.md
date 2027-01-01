# K6: a fatal failure while serving a request halts the process

> **In short:** today, when a request hits a fatal failure other than running out of memory (a class that can't link,
> a stack overflow), Jetty catches it, logs it and keeps serving, in a state nobody can trust. The fix is an outermost
> Jetty handler that hands such a failure to the process's one `ProcessHalter`, as the message processors already do,
> and lets Jetty answer the request as it does now.
>
> Four decisions are taken (below, with their reasons):
>
> 1. a `StackOverflowError` stays fatal, once every recursive reader of request input has a cap;
> 2. the first halt wins, process-wide;
> 3. the halter is a required input of `HttpApi` and of the service factories, so no test can exit the JVM;
> 4. a fatal failure carried inside one of the JDK's four transport wrappers counts as fatal, everywhere.

## The problem

The failure policy says a fatal failure (`VirtualMachineError`, `LinkageError`) is one no caller can handle. So every
broad catch passes it on, and the process is meant to halt. The message processors honour that: each is built with
`onFatalFailure = ProcessHalter.fromEnvironment(environment)::halt`. The HTTP path doesn't.

1. `catchingFailures`, and so `catchAndLogErrors`, rethrows a fatal failure, as the policy says.
2. The failure reaches Jetty 12.1, which catches every `Throwable` a handler throws:
   - `HttpChannelState` does `catch (Throwable t) { request._callback.failed(t); }`;
   - `Response.writeError` logs it at warning level, if it came before the response's last write;
   - Jetty answers 500 and goes on serving.

A real out-of-memory already ends the process. Both services' images run with `-XX:+ExitOnOutOfMemoryError` (the
`jvmFlags` in each starter's `build.gradle.kts`, and the migrator's), so the JVM exits at once, without running its
shutdown hooks.

Every other fatal failure leaves the process serving:

1. a `NoClassDefFoundError` from a half-deployed jar;
2. an `ExceptionInInitializerError`;
3. a `StackOverflowError`;
4. any other `VirtualMachineError`.

Each one leaves a process that answers some requests and fails others, while its health check still says it's ready.
A restart would put it right, but nothing asks for one.

## The idea

1. **An outermost handler acts on the failure.** It wraps whatever http4k installs. When a fatal failure comes out of
   a request, it calls the process's halter, naming the request (its method and path), then rethrows the failure
   unchanged.
2. **Jetty answers as it does today.** If the response isn't committed yet, K5's error handler (`ProblemJsonErrorHandler`,
   on swissknife main) sends the fixed `http.server-failed` body: a 500 whose effect is `may-have-applied`. If a body
   was being copied, the client gets what the table in appendix A says.
3. **The request thread isn't held.** `ProcessHalter.halt` returns at once, since the orderly exit and the forced
   deadline each run on a thread of their own. So the failing request can't block the shutdown that waits for it.
4. **`onFatalFailure` is a required input of `HttpApi`,** with no default, and of every adapter built on it. A default
   would let it be left out, which is the very argument against doing this in a filter.
5. **There is one halter per process.** Each starter builds it once and passes it to the service factory. The factory
   passes it to every processor and every `HttpApi`. The first halt wins. In-process tests pass a recorder instead.

Why now: K5 made what the client sees safe, but it leaves the process running after the failure. That was the reason
this change was split out of K5.

## Decisions taken

### 1. A `StackOverflowError` stays fatal on the request path

**Decision:** keep it fatal, as everywhere else. As part of K6, every recursive reader of request input gets a length
or depth cap and a test pinning it (the precondition, next section). The halt log names the request's method and
path, so a hostile request can be traced.

**Reasons:**

1. **Carrying on isn't safe either.** An overflow can land in a class initialiser, which poisons the class for good. It
   can also land in a `finally` that releases a lock, which leaves the lock held. Neither can be detected afterwards.
2. **One rule everywhere.** This matches the failure-policy sweep's decision that fatal failures while decoding halt
   the process.
3. **The cost is real, so the caps are the actual mitigation, not an extra.** Once any reader is unbounded, one request
   restarts the process for everyone connected. Repeated requests then make a longer outage, because the
   orchestrator's restart backoff grows.
4. **Constants are no proof.** The risk isn't limited to parsers. Java's regex engine recurses once per repetition of
   a quantified group. The review's probe on JDK 25 matched `"a" + "-b".repeat(n) + ".c"` against `ReasonName.FORMAT`
   (`ReasonName.kt:17`): it passed at 2,000 repetitions and overflowed the stack at 3,000, about 6 KB of input.
   `ReasonName` is only built from constants today, so there's no live hole, but nothing keeps it that way.

### 2. The first halt wins, process-wide

**Decision:** there is one halter per process, built once in each service's starter and passed to every processor and
to every `HttpApi`. Only the first call to `halt` starts the deadline and the orderly exit. Each later call is
recorded as “already halting”, never dropped silently: the first later failure of each class is logged in full at
error level, and the rest are counted in a summary line.

**Reasons:**

1. **A flag on each halter would remove no duplicates.** Each call to `ProcessHalter.fromEnvironment(environment)`
   builds a new halter. There are four today:
   - `AccountEventProcessorModule.kt:28`;
   - `CompliancePlansViewer.kt:41`;
   - `HttpEventBridge.kt:37`;
   - `CompliancePlanOutputsManager.kt:45`.

   K6 would add one more for each `HttpApi`. Only a halter shared by the whole process can act once.
2. **Several fatal failures at once are likely.** A fatal failure in a readiness check, for example, reaches every
   waiting health request through `Deferred.await`. Today each of those calls starts its own deadline and exit thread,
   and logs the halt again.
3. **A later failure is still evidence.** It may be a second cause, not the same one again, so it's recorded, not
   dropped.
4. **But it mustn't flood the log.** A systemic fatal failure (a `NoClassDefFoundError` on every request and every
   health probe) would otherwise write one stack trace per request for the whole grace period. Logging each failure
   class once in full, and counting the rest, keeps every distinct cause and stays bounded.

### 3. The halter is an input of the service factories, and `HttpApi` requires one

**Decision:** the service factories take the halter. The starter passes the real one. In-process tests pass a recorder,
and the test fails if anything was recorded. `HttpApi`'s `onFatalFailure` is required.

**Reasons:**

1. **Tests could exit the JVM.** Services build their halter from the environment alone
   (`WebService.modulithExample(environment)`). Once the halter is wired into `HttpApi`, any fatal failure in any request
   during an in-process service test would call `System.exit`. That kills Gradle's test executor and loses its reports.
   The processors carry this exposure already; K6 would extend it to every request.
2. **A required input can't be left out.** This is the reason the handler is preferred to a filter, so it applies to
   the handler's own input too.

### 4. A fatal failure carried by a JDK transport wrapper counts as fatal

**Decision:** a failure counts as fatal when it's fatal itself, or when it's a `CompletionException`,
`ExecutionException`, `InvocationTargetException` or `UndeclaredThrowableException` whose cause counts, following
those four wrappers only. No other wrapper, and no other cause, makes a failure fatal.

**What it changes:** the policy's one `isFatal`. So `catchingFailures` rethrows such a wrapper, and every broad catch
acts on it, for every caller, the messaging path included. Today the policy looks only at the outermost failure: a
`CompletionException` around a `NoClassDefFoundError` is answered as a plain 500 by `catchAndLogErrors`, or retried by
a processor, and nothing halts.

**Reasons:**

1. **It's strictly better.** A fatal failure that was only carried across a thread boundary is still fatal. The four
   wrappers exist only to carry a failure across a boundary (a future, a reflective call, a proxy) and say nothing of
   their own, so their cause is what happened.
2. **Walking every cause would restart on contained failures.** Libraries deliberately convert fatal failures they
   have contained. For example, org.json catches its own `StackOverflowError` and throws a `JSONException` with it as
   the cause (`JSONTokener.nextValue`). Following only the four wrappers leaves such a conversion non-fatal.
3. **The cost is known:** a wrapper type a library defines for the same purpose is missed. That's the same as today.

The options considered:

| Option | What counts as fatal | Cost |
|---|---|---|
| 1. Leave it | only a fatal failure itself | wrapped fatal failures keep the process serving |
| 2. Unwrap the JDK's transport wrappers (chosen) | a fatal failure, or one of the four wrappers whose cause counts, following such wrappers only | a wrapper type defined by a library is missed |
| 3. Walk every cause | any failure with a fatal failure anywhere in its causes | halts on failures a library deliberately recovered from |

**Knock-on effects, written down:**

1. **The messaging path.** A wrapped fatal failure in a message handler now halts the process instead of being
   retried. That's strictly better, for the reason above, but it's a change on the messaging path, so the failure
   policy's README says so.
2. **The Pulsar internals probe (change J, row F1).** Its typed `catch (ReflectiveOperationException)` must stay
   outside `catchingFailures`, so a probe's `InvocationTargetException(NoSuchMethodError)` still becomes `Refused`, as
   the probe means it to. That needs one line at that site and a test pinning it. An
   `UndeclaredThrowableException(LinkageError)` from a proxy would now halt instead, which is decision 4 working as
   meant.

It lands in K6's swissknife step, with tests for:

1. each wrapper type around each kind of fatal failure;
2. a wrapper of a wrapper;
3. a cycle among the wrappers' causes, walked through the policy's cycle-safe `causes`;
4. a wrapper around a non-fatal failure, which stays non-fatal;
5. a library's own wrapper around a fatal failure, which stays non-fatal;
6. `catchingFailures` rethrowing a wrapped fatal failure, as it rethrows a bare one.

## Precondition: every recursive reader of request input is capped

This is the list from decision 1, checked against swissknife main `f92c006c`, pillar main and the services. It covers
every reader of HTTP request input (bodies, headers, path, query) that recurses with the input's size or depth. Each
row needs a cap and a test pinning it before K6 lands.

| Reader | How it recurses | Cap | Test pinning it |
|---|---|---|---|
| JSON bodies (`Body.jsonObject`, `Body.jsonArray`) and the invocation-context header, through `JSONObject.parse` | org.json builds the tree recursively | Jackson's streaming check runs first, without recursion, and refuses nesting deeper than `JsonParsing.MAX_NESTING_DEPTH` (512) | exists: `JsonParsingTests` refuses depth 513. **To add:** a body 512 deep goes through the whole read path on a request thread (parsing, schema validation, deserialisation) and is answered, with no halt |
| Schema validation of those bodies and that header (`validatedAgainstSchemaOf`, `InvocationContextHeaderValue`) | `JsonSchema.validate` re-serialises the JSON (org.json, recursively). json-sKema then re-parses it and validates it recursively | the 512 cap above is too deep: K6's build found that validating a body 512 deep against a self-referring schema overflows a request thread's stack, since validation takes several frames a level. So `JsonSchema.validate` refuses JSON nested deeper than 32 (`MAX_VALIDATED_NESTING_DEPTH`), measured without recursion, before it validates; json-sKema's own parser cap is 100,000, too deep to protect the stack. The cap was 64 until review measured it: cold, validation against a self-referring schema held at 96 levels and overflowed at 112 on a 512 KiB stack, and after an earlier overflow 96 overflowed, so 64 used about 60% of the stack before the request path's own frames, with a margin that moves with JIT state. The deepest nesting any schema in the catalogue, pillar or the services allows is 12 (the services' `Arguments` bodies), with none recursive | `BoundedSchemaNestingRule` (K11) refuses a schema with a `$ref` cycle, a `$dynamicRef` or `$dynamicAnchor` (resolved while validating, so it can't be followed), values nested deeper than 32, or a path of more than 64 steps (keywords, combinators and references, each a validation frame group: a chain of 100 `allOf`s held on 512 KiB and one of 300 overflowed; the workspace's deepest take about 46), or more than 10,000 paths down it (validation's time on one value grows with them: a `oneOf` of 4 on each of 12 levels took 3.2 s on `{}`; the workspace's broadest schemas have about 1,300 by my estimate), or more than 16 paths reaching the schema of the same repeated values (json-sKema validates every element or property once per such path: 2,500 paths to one `items` took 691 ms on 1,000 empty objects, and 9,801 exhausted a 3 GiB heap on 10,000, an exit under `-XX:+ExitOnOutOfMemoryError`), with `unevaluatedItems` and `unevaluatedProperties` followed from their own fields, following every resolved reference, so the headroom is checked for every schema the rules run over (pillar's `AcmeJsonSchemaRules`). JSON 32 deep validates and 33 deep is refused, against self-referring object and array schemas on a 512 KiB stack; through a server, bodies 32, 33, 512 and 513 deep are answered, with no halt |
| Schema `pattern` and `format` keywords, and `patternProperties` keys | java.util.regex recurses once per repetition of a quantified group, and once per change of match width in a greedy counted range (appendix A, “Which patterns Java's regex engine repeats in a loop”) | no pattern in the schemas has a quantified group or a counted range above 100: the only one is `^[0-9]{1,100}$`, and no schema has `patternProperties`. json-sKema's `date-time` and `uri` checks use a regex whose only quantified groups are optional (`?`, which recurses once, not per repetition) and `java.net.URI` | **to add:** `BoundedRecursivePatternRule` accepts only the allow-list in appendix A (anchored, BMP literals and classes, greedy quantifiers with at most 4 of variable width, counted ranges up to 100, at most 256 characters), on every object with a `pattern` or `patternProperties` anywhere in the schema, whatever `maxLength` says; a schema the rule can't read as JSON is a violation. Tests: the rule refuses groups, alternation, flags, unanchored patterns, `[]`, counted ranges over 100, a second variable-width quantifier and 2,000 `[a-z]?`, wherever they sit (`$defs`, `definitions`, unknown keys, `examples`, `default`, `enum`), and accepts a 256-character pattern with one variable-width quantifier (`^a?` and literals) and today's patterns; through `JsonSchema.validate` at the depth cap on a 512 KiB stack, the worst accepted patterns (the most one-character classes or anchors a pattern can hold, matched to its end, and a repeated class on 100 KB) match with no overflow |
| `ReasonName.FORMAT` | `(-[a-z0-9]+)*` twice; overflows at about 6 KB | **to add:** refuse a reason name longer than 128 characters before matching | **to add:** a 10 KB name is refused with `IllegalArgumentException`, not an overflow |
| `CurrencyAmountJsonSerde`'s units (`^[0-9]{1,100}$`) | doesn't recurse: a character class, at most 100 repetitions | 100 digits | exists: `CurrencyAmountJsonSerializationTests` |
| http4k routing (`UriTemplate`: `^(/+)?(.*?)(/+)?$`, and `([^/]+)` for each variable) | no quantified group repeats without bound | Jetty's request-header limit (8 KiB) bounds the URI | **to add:** a request with the longest path Jetty accepts is answered 404, not an overflow |
| JWTs in pillar's gateway filters (jose4j, then `JoseJwtAdapter.claimsAsJson`) | jose4j parses with explicit stacks, not recursion. `JoseJwtAdapter` re-serialises the claims (`toJson`, recursively) before `JSONObject.parse` caps them at 512 | the 8 KiB header limit. **To confirm** in the code step whether jose4j reads the claims before verifying the signature. If it does, cap the claims' depth or size before jose4j reads them | **to add:** a token with the deepest claims an 8 KiB header can carry is refused or read, with no overflow; and, if the cap is needed, a test pinning it |
| User-Agent headers, which pillar's gateway reads for every request (`GatewayInvocationContextFilter.kt:78`, then swissknife's `YauaaClientInfoAnalyzer`) | Yauaa parses with an ANTLR-generated recursive-descent parser, which recurses with the value's bracket nesting: 512 characters of unclosed `(a/1` overflow a 512 KiB stack (236 characters did), and cost about 11 seconds of CPU on a larger stack | two caps. **Nesting:** swissknife measures the value's bracket nesting (`(`, `[` or `{` open at once, of any kind) in one pass, without recursion, before Yauaa runs, and doesn't analyse a value nested deeper than 8 (`MAXIMUM_PARSED_USER_AGENT_NESTING_DEPTH`): its client is unknown. The probe found 512 characters nested 8 deep never overflowed a 512 KiB stack and took at most 86 ms. **Punctuation:** nor one with more than 48 punctuation characters (anything but a letter, a digit, `.`, `_` or `-`: spaces, `/`, `;`, `,` and brackets included; `MAXIMUM_PARSED_USER_AGENT_PUNCTUATION`). Yauaa's time grows with the number of `/` multiplied by the other tokens: 256 characters of `/a` took a third of a second, and `(a/1` groups followed by `)(a` (only 9 separators) 300 ms. A first cap counting only `/`, `;` and `,` at 32 still let 160 ms through, since spaces and brackets multiply too. Measured over Yauaa's own 3,766 real test User-Agents of at most 256 characters: such characters number 22 at the median, 30 at the 90th percentile, 45 at the 99th and 58 at most, so 48 keeps 99.58% analysed (40 would keep 97.8%); parsing them takes 0.2 ms at the median, 1.4 ms at the 99th percentile and 6 ms at most, and the costliest shapes probed within 48 took about 55 ms (within 40, about 35). **Concurrency:** at most one analysis per two available processors runs at once, at least one (`YauaaClientInfoAnalyzer.ofTheProcess`, a semaphore); a request that finds no permit within 5 ms, or is interrupted waiting, gets an unknown client, and skipped analyses are counted and logged at most once a minute. A flood of crafted values keeps at most half the cores busy, and ordinary traffic finds a permit (50 distinct real User-Agents never analysed before, arriving one every 4 ms, are analysed); see [the analysis gate](#the-user-agent-analysis-gate-leads-decision-k11). **Length:** swissknife doesn't analyse a value longer than 256 characters (`MAXIMUM_PARSED_USER_AGENT_LENGTH`) either, checking the length itself before Yauaa runs: its client is unknown. Parsing costs time growing with the square of the length, about 0.8 seconds at 512 characters, on every request, so K11 lowered the cap from 512 to 256. Yauaa's own maximum (2,048 by default, `UserAgentStringMatchMaker.DEFAULT_USER_AGENT_MAX_LENGTH`, Yauaa 8.4.0, set to the same cap) reports an over-long value's client as a hacker's (`setAsHacker`, attack vector “Buffer overflow”), which mislabels a legitimate long User-Agent, so the check comes first. Before K6, values over 2,048 characters read as a hacker's; now they read as unknown, like every value over 256. The trade-offs: a User-Agent nested deeper than 8, longer than 256 characters or with more than 48 punctuation characters is not analysed (about 0.4% of real ones, mostly apps' embedded browsers), nor one arriving while every analysis permit is taken, so its client is unknown. Browsers' User-Agents are 100 to 200 characters and nest a few levels at most; some apps' embedded browsers write longer ones, whose clients are now unknown; and the alternatives are a halt (nesting) or most of a second of CPU per request (length) | the `(a/1` shape closed and unclosed, at the nesting cap and beyond it, at the length cap and at Jetty's 8 KiB header limit, is analysed on a 512 KiB stack without throwing and within 2 seconds; a value nested one level beyond the nesting cap, and one a character beyond the length cap, are analysed as unknown |
| Request values written to logs (`DefaultFormatToString`) | doesn't recurse: a single character class | none needed | none needed |
| Domain deserialisers (`JsonSerde`) | they follow the type's shape, so only a type that contains itself recurses with the input | none known. **To check** in the code step: list any such type and cap its depth | one for each type found |

Outside this list:

1. **Readers on the messaging path** (Avro, topic names) already halt on a fatal failure through the processors. The
   same argument applies to them, but they belong to the Pulsar work and to the failure-policy sweep's final step (J10),
   not to K6.
2. **Jetty's own parsing** of the request line and headers doesn't recurse.

A build check that refuses org.json's string constructors (`JSONObject(String)`, `JSONArray(String)`) outside the JSON
parsing module would keep the first row true: reached directly, org.json recurses until the stack overflows, then
converts the overflow into a `JSONException`. No request path does that today. The check is in the backlog, with the
other build checks of the failure-policy sweep (J9, J10), not in K6.

## Appendix A: how it works

### Where the fatal failure surfaces in Jetty 12.1

These are the review's findings against Jetty 12.1.13 and http4k 6.61.0.0.

1. **The handler is synchronous.** `Http4kJettyHttpHandler.handle` does all of the following inside `handle`, on the
   request's own virtual thread, and calls `callback.succeeded()` only afterwards:
   1. it runs the filters and the routes;
   2. it copies the whole body into Jetty's response (`transferTo`).
2. **So every fatal failure is a throw out of `handle`,** whether it's thrown before the response is committed, after
   it, or while a body is copied. Coroutine failures arrive the same way:
   - `asBlockingHandler` uses `runBlocking`, which rethrows;
   - http4k's `StatisticsHandler` rethrows too (`EventsHandler.java:86-89`).
3. **`HttpChannelState` catches the throw** and fails the request's callback.
4. **What Jetty does next depends on whether the response's last write has completed.**
   - If it hasn't, `Response.writeError` logs the cause at warning level. Then, if nothing is committed, it calls the
     server's error handler with the cause; if the response is committed, it only fails the callback.
   - If it has, Jetty never calls `Response.writeError`, so nothing logs the failure. A failing body is this case:
     closing the stream writes the last chunk first (next section). K7, parked, would log it.
5. **The wrapper must sit outside whatever http4k installs.** http4k's `toServer` puts its handler in
   `server.handler`, so `HttpApi` installs the wrapper around it after `asServer`.

### Why not K5's error handler

The review found the error handler worse than this design first said.

1. **A failing body never reaches it.** http4k's `transferTo` copies the body inside `use`, so a throw closes the output
   stream first. Closing it writes the last chunk (`ContentSinkOutputStream.java:100-101`), which completes the
   response. Jetty then never calls `writeError` at all, so neither the error handler nor Jetty's log sees the failure.
2. **So it misses more than committed responses.** It never sees a failure in a body, committed or not, and it only
   sees failures from before the body is copied.
3. **It mixes presentation with lifecycle.** The error handler shapes an answer. Halting the process is a different
   job, and it would still miss the cases above.

### What the client gets before the halt

| When the failure happens | What the client gets |
|---|---|
| Before the response is committed (nearly always) | 500, `application/problem+json`, the fixed `http.server-failed` body |
| While a body is being copied, with no `Content-Length` set | a well-formed response with the handler's status (usually 200) and a truncated body. Jetty computes the length from the bytes written so far (`HttpChannelState.java:1580-1585`). The connection isn't cut |
| While a body is being copied, with a `Content-Length` set | the response is aborted, since the write sees the length mismatch (`HttpChannelState.java:1382-1396`) |
| Another request, during the orderly shutdown | the details are under “What the rule skips or blocks”, items 2 and 3. No 503 is ever sent |
| Anything still running when the halter's grace period ends | the connection resets as the process stops |

The truncated body is a defect already on main, and it's wider than K6. Any failure in a body causes it, fatal or not,
and it also defeats K5's fixed 500 for body failures. Its fix is a transfer that fails the callback instead of closing
the stream. It's its own follow-up, K7 in the backlog. K6's tests assert only that the halt is called in this case.

### How it fits `catchAndLogErrors` and `catchingFailures`

1. **Neither changes shape.** Only what counts as fatal widens, by decision 4.
   - `catchingFailures` keeps rethrowing fatal failures, now including one carried by a JDK transport wrapper.
   - `catchAndLogErrors` keeps answering every other failure itself.
   - So the wrapper only ever sees what the policy passes on.
2. **The wrapper is the one place on the HTTP path that acts on a fatal failure,** as the processor's `onFatalFailure`
   is on the messaging path. A filter couldn't take its place: it runs inside http4k, so it misses failures while the
   response is copied, and it could be left out of a filter chain.
3. **`Throwable.isFatal` becomes public.** It's internal to the failure policy today, and the wrapper needs it. Making
   it public keeps one definition of what counts as fatal.
4. **A failure of the halt can't hide the original.** The wrapper calls the halter through the policy's
   `rethrowingAfter`, so if the halt itself fails, that failure is attached to the original, never put in its place.

### Which failures count

The failure policy's own list:

1. `VirtualMachineError`: `OutOfMemoryError`, `StackOverflowError`, `InternalError`, `UnknownError`;
2. `LinkageError`: `NoClassDefFoundError`, `ExceptionInInitializerError`, `UnsatisfiedLinkError`,
   `IncompatibleClassChangeError` and the rest.

In our services, a JVM-raised `OutOfMemoryError` never reaches the wrapper, because `-XX:+ExitOnOutOfMemoryError` ends
the process where it's thrown. The wrapper still covers one thrown by code, and any service run without that flag.

Everything else (exceptions, `AssertionError`, `NotImplementedError`) stays a 500 answered by `catchAndLogErrors`, with
no halt. By decision 4, a `CompletionException`, `ExecutionException`, `InvocationTargetException` or
`UndeclaredThrowableException` counts when its cause counts, following those four wrappers only.

### One halter per process

1. **`halt` takes the failure and where it happened.** From `HttpApi`, that's “serving `GET /v1/things`”: the method
   and the path, never the query, which can carry secrets. The logger escapes it as it does every value, and Jetty's
   header limit bounds its length. The processors pass a description of their own.
2. **The first call acts; every later call is recorded.** The first call does what `halt` does today. An atomic flag
   turns every later call into an “already halting” record. It starts no second deadline and no second exit.
   - The first later failure of each class is logged in full at error level, with where it happened.
   - The rest are counted. The count is logged synchronously, by the call that takes it across each power of ten (10,
     100, 1,000 and so on), and once more by the deadline thread just before the forced halt, if anything was counted
     since. That needs no timer thread, keeps the log bounded, and still logs the last counts if the forced halt
     comes.
3. **That state is passed in, explicitly.** The standard implementation takes a `HaltingState`: the flag, and the
   record of later failures. The parameter is required, with no default, so a test can't fall back to the process
   instance without saying so. There's one process instance, built once per process. `fromEnvironment` and the
   `system` factory both use it, so neither can act as a second, independent halter, and `system`'s KDoc says so.
   Anyone can still build a halter on a fresh state, which is what tests do. Tests pass a fresh `HaltingState`, or use plain recorders, and nothing in a test JVM halts through the
   process instance. So one test's halt can never turn another's into “already halting”, whatever the order or
   parallelism.
4. **A shutdown already under way needs nothing special.** If the orchestrator has started a shutdown, the halter's
   `exit` call parks: on JDK 25, `Runtime.exit` synchronises on `Shutdown.class` during a shutdown
   (`Shutdown.java:159-170`). The JVM then halts after its hooks, with the shutdown's own status. The deadline still
   starts once, so a shutdown stuck after a fatal failure still ends. There is no shutdown hook. The review found that
   one would change nothing: it would race the other hooks, which the JDK starts all at once, and registering it during
   a shutdown throws.
5. **Wiring:**
   - each starter's `main` builds `ProcessHalter.fromEnvironment(environment)` once;
   - it passes the halter to `WebService.elementExample(environment, halter)` (and `modulithExample`);
   - the service passes it to each module factory that runs a processor, and to `EndpointHttpDrivingAdapter.create`
     and `HealthHttpDrivingAdapter.create`;
   - those pass it on to `HttpApi`.

   The processors keep their `onFatalFailure: (Throwable) -> Unit`, since pillar messaging is in flight. Services pass
   them a lambda that calls the shared halter with the processor's description.
6. **The halter becomes an interface** (decided): `ProcessHalter` is an interface, `halt(reason, circumstances)`,
   with today's class as its standard implementation, built by `fromEnvironment`. This follows the codebase's
   `LifecycleManager.standard` idiom, and tests implement the interface with a recorder.
7. **`ProcessHalter.system` stays** (decided): an unused library API isn't dead code. It shares the process-wide state
   (item 3), through the process instance, so it can never become a second, independent halter.

### Testing it without stopping the test JVM

The `HttpApi` tests pass plain recorders, implementing the `ProcessHalter` interface. They go through a real server
over a socket, as K5's tests do.

1. **A fatal endpoint halts.** An endpoint throws `NoClassDefFoundError`. The halt is called once, with that failure
   and the request's method and path (not its query), and the client gets the fixed 500 body.
2. **An exception doesn't halt.** An endpoint throws an exception: no halt, and the same 500 from `catchAndLogErrors`.
3. **A fatal body halts.** A response whose body throws a `StackOverflowError` while it's copied: the halt is called.
   That's all this test asserts (see K7).
4. **A fatal filter halts.** A fatal failure in a filter before routing, in `RequestBodySizeLimit`'s place: the halt is
   called.
5. **Halting doesn't hold the request thread.** The response arrives while a recording halter's `exit` blocks.
6. **Two fatal failures at once give one halt.** Two concurrent requests both fail fatally, through a standard halter
   built with a fresh `HaltingState` and recording `exit` and `forceHalt`. `exit` and the deadline each start once, and
   the second failure is recorded as “already halting”.
7. **A request in flight completes during `HttpApi.stop()`.** It runs on another thread and started before the stop.

The `ProcessHalter` unit tests cover the rest:

8. **A halt during a shutdown starts the deadline and returns.** With an `exit` that parks, as the JDK's does during
   a shutdown, `halt` still returns at once, and the deadline starts once.
9. **The first later failure of each class is logged in full; the rest are counted.** Several later failures of two
   classes give two full lines, with their failures and where they happened. The count is logged as it crosses 10, and
   once more just before the forced halt.
10. **Halters built on one state act once between them.** Two standard halters sharing one fresh `HaltingState`: a
    halt through the second after a halt through the first is “already halting”, with no second exit or deadline.
11. **`system` and `fromEnvironment` use the process instance.** Checked by identity, without halting. The test's doc
    says why that's allowed: no test may change the process instance or halt through it, and an identity check does
    neither.

The failure policy's tests for decision 4 are listed with it.

The in-process service tests pass a recording halter to the service factory, and the test specification fails any
test after which something was recorded, with the recorded failure as the cause.

The precondition's pinning tests are listed in its table.

### What the rule skips or blocks

1. **The shutdown hooks.** `halt` starts `exitProcess` on its own thread. That runs `stopOnJvmShutdown`'s hook, and so
   the service's `stop()`: the HTTP adapters, then the modules, then Pulsar. By then the failing request has finished,
   since the wrapper rethrows at once and Jetty writes the 500, so the stop never waits on it. Test 5 pins that.
2. **In-flight requests on other virtual threads.** http4k's graceful mode installs `StatisticsHandler`, which isn't
   `Graceful` in Jetty 12.1. Only `GracefulHandler` is, and nothing installs it.
   - So requests in flight finish only because the connector's graceful shutdown waits for its connections to close,
     within `stopTimeout`: 5 seconds (`AbstractConnector.java:348-366`).
   - Their effects may apply. Whatever is still running at the end of that window has its connection closed.
   - The halter's grace period (30 seconds by default) bounds the whole orderly exit, and the forced halt cuts
     whatever is left.
   - Clients see a response, a `may-have-applied` failure or a reset, never a false refusal. Test 7 pins this.
3. **New requests during the shutdown.** Once the connector closes, new connections are refused. Requests on
   keep-alive connections that are already open keep being served during the 5-second window. No 503 is sent.
4. **The health endpoint.** It's a second `HttpApi`, given the same halter, so its fatal failures halt the process
   too. It stops during the shutdown like the rest, and the orchestrator sees the process go.
5. **A second fatal failure during the shutdown** is recorded as “already halting”: in full if it's the first of its
   class, counted otherwise. It starts no second deadline and no second exit (decision 2, tests 6 and 9).
6. **What the wrapper can't see.** These stay as they are today:
   1. failures on Jetty's own threads outside a request (the acceptor, the selector);
   2. failures in Jetty's error handler, which Jetty calls after the wrapper has rethrown. One is worth heading off: K5's
      `serverFailedBody` is built lazily on the first 500, so a linkage failure while building it would surface there,
      unseen. K6 builds it when the server is built (decided), which moves that failure to start-up, where it fails the
      start;
   3. failures in request customizers and compliance checks, which run before `server.handle`
      (`HttpChannelState.java:770-803`). We install no customizers;
   4. coroutines a handler launches and doesn't await;
   5. failures a third-party library swallows;
   6. a fatal failure inside a wrapper a library defines (decision 4 follows only the JDK's four).
7. **Logging.** The halter logs every fatal failure itself, at error level, naming the request, and records any later
   one as “already halting”. So K6 relies on no log line of Jetty's. Jetty adds a warning of its own only for a failure
   before the response's last write; a failure while a body is copied completes the response first, so Jetty logs
   nothing for it (K7, parked, would). Where both lines appear, both are kept: Jetty's belongs to the request, and the
   halter's says why the process stopped.

### Rollout

K6 lands as one batch, swissknife, pillar and both services together, before the Pulsar work, so publishing swissknife
never breaks pillar or the services at their next update: `mainHttpApi`, `HealthHttpDrivingAdapter.create` and
`ProcessHalter.halt` change their signatures. That puts the services' step ahead of the Pulsar work's service steps,
which rebase onto it.

1. **swissknife:**
   - the failure policy: `isFatal` public, the transport wrappers of decision 4, and a wrapped fatal failure passed on
     as the failure it carries, with the wrapper suppressed onto it, so a catch of `Exception` further on (http4k's
     health endpoint has one) can't swallow it;
   - `ProcessHalter`: the interface, the `HaltingState` passed in, with one process instance shared by `system` and
     `fromEnvironment`, acting once, the circumstances, the bounded “already halting” record, and a deadline that
     nothing can block before the forced halt;
   - the failure policy's README, for the messaging path's change;
   - the `HttpApi` wrapper with its required input, and `HealthHttpDrivingAdapter.create`;
   - the `ReasonName` cap, Yauaa's maximum User-Agent length set explicitly, schema validation's depth cap, the JWT
     claims' depth cap, and `BoundedRecursivePatternRule`;
   - the precondition tests, on a 512 KiB stack, the minimum `-Xss` the README states;
   - K5's body built when the server is built.
   The F1 line and its test belong to the Pulsar internals module, which is in flight, and go with it.
2. **pillar:** `EndpointHttpDrivingAdapter.create` takes the halter; `BoundedRecursivePatternRule` joins
   `AcmeJsonSchemaRules`, which then runs over the catalogue's schemas and the invocation-context schema.
3. **The services:** each starter builds the process's one halter and passes it to the service factory, which passes
   it to `EndpointHttpDrivingAdapter.create`, `HealthHttpDrivingAdapter.create` and every module that runs a processor;
   the in-process tests pass a recorder.

### Which patterns Java's regex engine repeats in a loop

`BoundedRecursivePatternRule` failed review three times while it tried to tell safe quantified groups from unsafe ones
(gaps in what it parsed, then per-group bounds, then `maxLength` protecting nothing while groups in sequence added up).
A deny-list of groups was tried next, on paper, and leaked too: a greedy counted range recurses on input whose
characters change width (below). So the rule is an allow-list, written here first to be broken on paper.

**The model.** A schema `pattern`, and every `patternProperties` key, starts with `^` and may use only:

1. the anchors `^` and `$`;
2. literal characters inside the Basic Multilingual Plane (not surrogates), written as themselves or, for a
   punctuation character, escaped with a backslash (`\.`, `\-`);
3. character classes made only of such characters and ranges between them, with no negation (`[^…]`), no nested class
   or intersection (`[a[b]]`, `&&`), and no predefined class or escape that stands for more than itself (`.`, `\w`,
   `\W`, `\s`, `\S`, `\d`, `\D`, `\R`, `\X`, `\p{…}`, `\P{…}`, `\x{…}`, `\u…`);
4. on a literal or a class, the quantifiers `*`, `+`, `?`, `{n}` with `n` at most 100, `{n,}`, and `{n,m}` with `m` at most 100, greedy
   only (no lazy `?` or possessive `+` suffix), with at most one variable-width quantifier (`*`, `+`, `?`, `{n,}`, or
   `{n,m}` with `n < m`) in a pattern, after which the pattern matches at most 256 characters (literals and classes, each
   fixed count counted in full); a fixed `{n}` isn't a variable-width quantifier.

Anything else is refused: groups of every kind, alternation, flags (`(?U)`, `(?x)`), backreferences, boundaries other
than `^` and `$`, and anything the reader doesn't recognise. A pattern is at most 256 characters long
(`MAXIMUM_PATTERN_LENGTH`), since each atom is a node that calls the next within its own frame, so the matcher recurses
as deep as the pattern is long: at depth 64, 2,000 optional classes overflowed every time, and 1,000 classes sometimes.
The leading `^` keeps `find()` from retrying the match at every start position, which makes even one quantifier
quadratic in the input's length (below). `maxLength` exempts nothing. The workspace's patterns, `^[0-9]{1,100}$` and the
header's `^[A-Za-z0-9_-]+$`, fit.

**Where it looks.** Every object anywhere in the schema's JSON with a string `pattern` or an object `patternProperties`
is checked, data positions (`enum`, `const`, `default`, `examples`) included. A walk by keyword position isn't enough:
json-sKema loads whatever a `$ref` points at as a schema, so `{"$ref": "#/foo/bar", "foo": {"bar": {"pattern": …}}}`,
`#/definitions/x`, `#/examples/0`, `#/default` and `#/enum/0` all apply a pattern no keyword position reaches.
Checking every object refuses at most a `pattern` that is only data, which is safe. A schema the rule can't read as
JSON is a violation.

**Why that's enough.** Every allowed atom matches exactly one UTF-16 unit, or nothing (a range spanning the surrogates,
such as `[ -\uFFFF]`, matches a lone surrogate as one unit, and can't match a pair). A quantified one compiles to a
loop: `*`, `+` and `{n,}` to `CharPropertyGreedy` (or its BMP form), which counts in one loop and backs off in another;
`{n}` to `Curly.match`'s `for` loop; `?` to `Ques`, one frame. A greedy `{n,m}` compiles to `Curly`, whose `match0`
recurses only when two consecutive matches differ in width, which an atom of fixed width never does, and the bound of
100 caps it even if that reasoning were wrong. With no groups and no alternation, the matcher's recursion is as deep as
the pattern is long, never deeper with the input.

**The claim behind it,** read from JDK 25's `java.util.regex.Pattern` (`closure`, `curly`, and the nodes below):

1. **Repeated in a loop, without recursing:**
   1. a greedy `*`, `+` or `{n,}` on a character or a character class compiles to `CharPropertyGreedy` (or its BMP
      form), which counts matches in a `while` loop and backs off in another;
   2. lazy and possessive quantifiers on a character or class (`Curly.match1`, `Curly.match2`) loop;
   3. `{n}` matches its `n` repetitions in a `for` loop (`Curly.match`) and then goes on;
   4. `matcher.find()`, which json-sKema calls, tries each start position in a loop;
   5. alternation (`Branch`), lookarounds and unquantified groups recurse only as deep as the pattern is long, not
      with the input.
2. **Recursing with the input:**
   1. any quantified group: `Loop`, `LazyLoop` and `Prolog` recurse once per repetition, `GroupCurly` backs off
      recursively, and `Ques` recurses once (bounded, but it's still a quantified group, so it's refused too);
   2. a greedy `Curly`, which is every `{n,m}` with `n < m` on any atom, and `*`, `+` and `{n,}` on an atom that isn't
      a character or class (`\R`, `\X`, a backreference). `Curly.match0` calls itself whenever two consecutive
      matches differ in width. A character class that can match both a BMP character (one UTF-16 unit) and a
      supplementary one (two), such as `.`, a negated class, `\S`, `\W`, `\D`, `\p{…}`, a class naming a character
      above U+FFFF, or `\w` under the `U` flag, changes width on input alternating the two; `\R` matches one or two
      units and `\X` any number.

**Probes** (JDK 25, a fresh 512 KiB platform thread, `Pattern.compile(regex).matcher(input).find()`):

| Pattern | Input | Result |
|---|---|---|
| `^(a\|b)*$` | 3,000 `a` | overflow |
| `^.*$`, `^[a-z]{0,100000}$`, `^.{0,100000}?$`, `^.{0,100000}+$` | 30,000 characters, `a` alternating with U+1F600 (or 30,000 `a`) | matched, at most 2 ms |
| `^.{0,100000}$`, `^[^x]{0,100000}$`, `^[a-z\x{1F600}]{0,100000}$` | `a` alternating with U+1F600, 5,000 pairs (15,000 UTF-16 units) | overflow; 3,000 pairs matched |
| `(?U)^\w{0,100000}$` | `a` alternating with U+10400, 10,000 pairs | overflow |
| `^\R{0,100000}$`, `^\R*$` | `\r\n\n` repeated 10,000 times (20,000 for `^\R*$`) | overflow; 5,000 repetitions matched `^\R{0,100000}$` |
| `^\X*$` | `a` alternating with U+1F600, 10,000 pairs | overflow |
| `^.{0,100}$` | 50 pairs | matched |

**What the probes show.** A deny-list of groups alone leaves point 2.2 open: `.{0,100000}`, `[^"]{1,50000}`,
`(?U)\w{0,100000}`, `\R*` and `\X*` overflow a fresh 512 KiB stack on 10 to 30 KB of input, less at JSON depth 64.
(`.*` itself loops, as `CharPropertyGreedy`, but `.` is refused anyway.) The allow-list refuses every one of them,
since none of their atoms is a fixed-width BMP literal or class.

**Reading the pattern's text.** The reader accepts only what it recognises, character by character, so anything
it misreads is refused rather than passed: a `(`, `|`, `.`, a backslash before a letter or digit, a `[` inside a class,
a `^` right after `[`, an empty class `[]` (Java reads a leading `]` as a literal), a quantifier with nothing allowed
before it or right after another quantifier, and a `{` that isn't a well-formed bound are each a violation.

**CPU.** A pattern runs whatever `maxLength` says (json-sKema doesn't check it first), and `HttpApi` has no timeout
that stops a running handler. Quantified characters backtrack without recursing, but variable-width quantifiers in
sequence backtrack polynomially in the input, and optional ones exponentially in their number: `^` + `a?` × n + `a{n}$`
on n `a` followed by `!` took 15 ms at n = 16 and 194 ms at n = 24, roughly doubling with each `?`, and `^` + `a?` × 127
+ `$`, which fits in 256 characters, pinned a request thread effectively for ever on a 128-character value. So a
pattern has at most one variable-width quantifier (K6 allowed four; K11 lowered it to one), every count is at most
100, and what follows the quantifier matches at most 256 characters: an uncapped fixed count after it made matching
quadratic (`^[a-z]*[a-z]{100000}$` took 11.3 s on 100,000 characters). Anchored at the start, a match is tried once,
and the quantifier backs off at most once per character, each back-off matching again at most 256 characters, so
matching is linear in the input. The leading `^` also removes `find()`'s retries at every start position. What stays is a linear scan of
whatever length the body carries, which `maxLength` checked before the pattern would bound; that is K10.

**Other files.** The rule reads one schema's JSON. A `$ref` to another file isn't followed, so each file is checked on
its own, which pillar's specification does for every schema in the catalogue.

### A known residual: json-sKema can replace a fatal error with `IllegalStateException`

json-sKema 0.33's `SchemaVisitor.internallyVisitCompositeSchema` pushes each schema onto its dynamic scope before a
`try` and checks, in the `finally`, that it pops its own. A `StackOverflowError` or `OutOfMemoryError` thrown at the pop
itself skips one, so the frame below pops the wrong schema and throws a bare `IllegalStateException`, which replaces the
fatal error. `isFatal` doesn't see it, so the process wouldn't halt. A reproduction on a 256 KiB stack turned 32 of 401
overflows into `IllegalStateException`. swissknife builds a new validator for each validation, so no validator state is
shared between requests; the risk is only this masking. It stays as a known residual: K6's caps keep stack overflows and
memory exhaustion out of validation (depth 32, 64 steps, 10,000 paths, 16 paths to repeated values), and the upstream
report is drafted in [json-skema-fatal-masking-upstream.md](json-skema-fatal-masking-upstream.md), for the owner to post.
No shim guesses at it from a stack trace.

### The User-Agent punctuation cap (lead's decision, K11)

The cap was first set at about 99% of real User-Agents analysed with a worst crafted case of about 20 ms. The
measurement over Yauaa's 3,766 real test User-Agents of at most 256 characters showed the two can't both hold: about
20 ms needs a cap near 28, which keeps only about 90% analysed.

| Cap on punctuation | Real User-Agents analysed | Costliest crafted shape within the cap |
|---|---|---|
| 40 | 97.8% | about 35 ms |
| 48 | 99.58% | about 55 ms |

The lead chose 48: 99.58% of real User-Agents are analysed, a crafted value costs at most about 55 ms of its own
request, and the cap on concurrent analyses (below) bounds how many run at once whatever clients send. The 20 ms
target was an estimate, which the data overrules.

### The User-Agent analysis gate (lead's decision, K11)

Removed on the owner's decision of 30 December 2026 (“Keep it unchecked … we can do this at gateway level at some point. Remove the limit”): every User-Agent within the caps above is analysed inline, as before K11; the caps stay.

The gate allows one analysis per two available processors, at least one, and a request waits up to 5 ms for a permit
before its client is unknown. The two reviewers weighed the alternatives (the losses without a wait are estimates, arrival rate times the 0.2 ms median parse on one permit; the flood's rate is from parse times measured within the caps):

| Gate | A flood of crafted values | Ordinary traffic |
|---|---|---|
| one permit per processor, at least two, 5 ms wait | keeps every core busy at about 15 crafted requests a second per core | analysed |
| one permit, no wait | bounded | an estimated 10% unanalysed at 500 requests a second, 40% at 2,000 |
| one permit per two processors, at least one, 5 ms wait (chosen) | keeps at most half the cores busy | analysed |

Half the processors keeps the protection, since a flood can't take the cores the service needs to serve requests,
and the 5 ms wait absorbs the bursts that turned ordinary traffic away without it: real parses take 0.2 ms at the
median. A request interrupted while waiting gets an unknown client and keeps its interrupt flag set, since client
information is never worth failing a request for. Skipped analyses, interrupted ones included, are counted and logged
at most once a minute.

What the tests pin: ordinary traffic of 50 distinct real User-Agents, never analysed before and arriving one every
4 ms at the process's gate, is analysed, with at most 5 skips tolerated for pauses such as a collection. A gate
without the wait passes that test too, so no test pins what the wait adds on bursts: a test of a few simultaneous
arrivals on one permit would, but a collection pause longer than the wait would fail it at random, so it is left out.

Known gap, closed by K13: until the JIT has compiled Yauaa's matchers, an uncached parse takes about 13 ms, so in a
process's first seconds the gate turns many ordinary requests away (49 of the first 50 in a simulation with one permit
and a request every 2 ms), where before K11 each got its client, slowly. K13 builds and preheats the analyzer when the
service starts, off the request path, and lands right after K11.

## Appendix B: alternatives considered

| Where to halt | Sees failures in bodies | Can be left out | Verdict |
|---|---|---|---|
| Outermost Jetty handler (proposed) | yes, since every failure is a throw out of `handle` | no, `HttpApi` installs it and requires its input | chosen |
| K5's error handler | no, since http4k completes the response before Jetty calls it | no | rejected: it misses every body failure, and it mixes presentation with lifecycle |
| An http4k filter | no, and it misses failures while the response is copied | yes, it could be left out of a chain | rejected |
| A JVM-wide uncaught-exception handler | no, since Jetty catches first | no | never runs for requests |
