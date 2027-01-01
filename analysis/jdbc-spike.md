# Moving SQL from R2DBC to JDBC on virtual threads: the spike

> Last updated 28 December 2026, 22:01 GMT. A working prototype in swissknife, one element-service repository ported and passing its tests on both stacks, and both stacks measured under the same load against Testcontainers Postgres 19 on JDK 25.0.2. Spike branches: `jdbc-spike` in /Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike and /Users/msollecito/coding/workspace-worktrees/element-service-example-jdbc-spike.

## Recommendation: switch, and decide how standalone reads stream

I think we should switch. The case doesn’t rest on throughput, where the result is mixed. It rests on everything around it:

1. **Lighter.** The service image loses 43 jars (15.9 MiB of its 108.7 MiB of libraries) and gains 2 (HikariCP and our client, 0.24 MiB). A JVM using the JDBC client loads 2,860 classes instead of 5,099, reaches its first query result in 0.78 s instead of 1.01 s, and holds 106 MiB of resident memory instead of 181 MiB.
2. **More correct today.** The current stack hung in a streamed-read load test: all 16 R2DBC connections sat idle on the server while their 16 flows never completed (one round in six, and in an earlier attempt). Its pool also makes callers wait twice the configured acquire timeout. The JDBC client did neither, and meets every hard requirement, each proved by a test that fails when the mechanism is removed.
3. **Simpler.** One concurrency model (coroutines over virtual threads) instead of three (coroutines, Reactor, Netty event loops), and one Postgres driver for the application and its migrations.

The one real cost is the owner’s rule that every query streams from a server-side cursor. The driver opens a cursor only inside a transaction, so a query run outside one pays a second round trip, for the COMMIT. Point reads then run at 0.46–0.59× R2DBC’s throughput; plain JDBC without a cursor runs at 1.04–1.16×. Inside a transaction the cursor costs nothing extra, and only three reads in the workspace run outside one.

| Measured (pool of 16, medians of 5 interleaved rounds) | R2DBC | JDBC client | Ratio |
|---|---|---|---|
| Point query, 64 callers: throughput, p99 | 23,052 ops/s, 7.4 ms | 13,509 ops/s, 12.3 ms | 0.59× |
| Same, plain JDBC with no cursor (the ceiling of decision 1) | | 26,813 ops/s, 6.5 ms | 1.16× |
| Insert, 64 callers: throughput, p99 | 22,347 ops/s, 8.4 ms | 24,994 ops/s, 7.6 ms | 1.12× |
| Streamed read of 1,000 rows, 16 callers: throughput, p99 | 1,637 ops/s, 127 ms | 2,960 ops/s, 11.3 ms | 1.81× |
| Rounds in which operations hung (streamed reads) | 1 of 6 | 0 of 6 | |
| Pool of 4 exhausted, acquire timeout 1 s: callers fail after | 2.0 s | 1.0 s | |
| Fresh JVM: start to first result, classes loaded, resident memory | 1,014 ms, 5,099, 181 MiB | 779 ms, 2,860, 106 MiB | |
| Service image libraries | 273 jars, 108.7 MiB | 232 jars, 93.1 MiB | −15.9 MiB |

**Cost.** About eight small changes. The spike already holds first drafts of three: the client, its settings and one of the two repositories. We’d own about 520 lines of client code that Spring’s `DatabaseClient` provides today (named parameters, transactions, cursor streaming and cancellation), against the 310 lines of swissknife SQL utilities it replaces. Element-service’s repository code moves mechanically: 16 files, 58 call sites.

**Decisions for the owner:**

1. \* **How standalone reads stream.** (a) Keep the cursor on every query, accepting 0.46–0.59× on standalone point reads. (b) Add a bounded read for queries outside a transaction: it still returns a `Flow`, runs in one round trip without a cursor, and fails instead of loading a result bigger than a cap the caller states, so memory stays bounded. Its ceiling is plain JDBC’s 1.04–1.16×. I’d suggest (b). I’d rule out a third option, a speculative first fetch that re-runs larger results through a cursor: it would run a query with side effects twice, such as `INSERT … RETURNING` or a `SELECT` calling `nextval`.
2. \* **The connection URL’s query options.** Today the URL may set the connection timeout, pool size and acquire timeout under R2DBC’s names and formats (`connectTimeout=PT5S`). pgjdbc reads `connectTimeout` as whole seconds, so the spike strips those three before handing the URL over. I’d suggest dropping these URL overrides, so the settings alone set them and every other URL option goes to the driver as written. That changes what a configuration may contain.
3. **Do now, whatever is decided:** delete the unused `api(libs.swissknife.sql.postgres.utils)` at /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/domain/build.gradle.kts:9. It takes the migrator image from 121 jars (51.5 MiB) to 77 (35.5 MiB). The same unused dependency sits in three modulith-example test specifications, which have no SQL code. And align Reactor with its BOM until the switch lands, since the hang appeared only with the mismatched Reactor shipped today.

---

## 1. What moves

> Every user of the reactive SQL stack is in swissknife and element-service. Pillar, tools, examples and lattice have none, and modulith-example only declares it.

1. **swissknife** (/Users/msollecito/coding/workspace/swissknife/modules/sql):
   1. `sql-reactive-utils`, 205 lines in 6 files: the client factory (`SqlConnectionConfigurationExtensions.kt:17`), statement and binding helpers (`StatementUtils.kt`), `WithSqlConnectivity` with Spring’s reactive transactions (`WithSqlConnectivity.kt:19-41`), typed nulls, row parsing.
   2. `sql-postgres-utils`, 46 lines: the readiness check (`PostgresReadinessCheck.kt:17`) and pairing (`PostgresClientAndCheck.kt:7`), plus 356 lines of tests.
   3. `sql-postgres-pagination-utils`, 61 lines: `selectPage` in a snapshot transaction (`SqlEntityFilter.kt:31-58`).
   4. `sql-postgres-container`: an R2DBC client with enum codecs (`PostgresConnectionOptionsUtils.kt:11`) and an `api` dependency on `sql-postgres-utils`.
   5. `sql-domain`: the R2DBC URL options (`SqlConnectionConfiguration.kt:114-135`) and `r2dbcURI` (`SqlConnectionOptions.kt:10`).
2. **element-service-example**: 16 files (14 main, 2 test, 1,432 lines) and 58 call sites:
   1. The viewer repository, its bindings and JSON mapper: /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/PostgresCompliancePlansRepository.kt, DataBindings.kt and DbJsonMapper.kt beside it.
   2. The outputs-manager repository, three operation classes, two filters and its JSON mapper under /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/adapters/driven/postgres.
   3. Wiring: /Users/msollecito/coding/workspace/element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt:57 and :87; /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plans-viewer/module/implementation/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/module/implementation/CompliancePlansViewer.kt:33, :57-58 and :93; /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plan-outputs-manager/module/implementation/src/main/kotlin/sollecitom/services/example/modules/compliance_plan_outputs_manager/module/implementation/CompliancePlanOutputsManager.kt:36, :64-65 and :100; /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plans-viewer/module/test/specification/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/module/test/specification/CompliancePlansViewerModuleTestSpecification.kt:171.
   4. Ten build files declare the stack: both repositories, both module implementations, three module test specifications, the service test specification, the starter, and the migrator domain, which uses none of it.
3. **modulith-example**: three test-specification build files declare `sql-postgres-utils` with no SQL code: /Users/msollecito/coding/workspace/modulith-example/content/service/test/specification/build.gradle.kts:14, /Users/msollecito/coding/workspace/modulith-example/content/modules/deposit-event-endpoint/module/test/specification/build.gradle.kts:15 and /Users/msollecito/coding/workspace/modulith-example/content/modules/payment-command-endpoint/module/test/specification/build.gradle.kts:17.
4. **No real user streams rows today.** Every query is collected whole (`toList()`, `single()`), and pages hold at most the page size plus one row. The streaming guarantee is for the template, not for a current need, which is worth weighing against what it costs (decision 1).

## 2. The prototype

> The client lives in /Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike/modules/sql/jdbc/utils, with the same responsibilities as today’s reactive utilities and the shape I’d want for the template.

1. **API** (`SqlClient.kt`): `query(sql, bindings) { row -> … }: Flow<ROW>`, `update`, `updateEach` (one batch), and `inTransaction(definition) { … }`. Statements keep named parameters (`:CUSTOMER_ID`), parsed by our own 90-line parser (`NamedParameterStatement.kt`), which leaves quoted text, comments and `::` casts alone and escapes a literal `?` (a `jsonb` operator). A bare null binds: Postgres infers its type, so the typed-null rule R2DBC needed goes away. `TransactionDefinition` is two enums (isolation, access), with `readWrite` and `snapshotRead` named.
2. **Streaming** (`Cursor.kt`): autocommit off and a fetch size set, which is the only way pgjdbc uses a server-side cursor. The client fetches one batch per call on a virtual thread and emits it in the collector’s own context, so the next fetch starts only after the collector has taken the batch before. A result that fits in its first fetch is read, committed and its connection returned within that one call.
3. **One virtual-thread call per operation** (`JdbcSqlClient.kt`). Outside a transaction, an operation takes, uses and returns its connection within a single call on a virtual thread. A connection is then held only while the database works, never while the calling coroutine waits to be resumed. The first draft made three separate hops (acquire, execute, release), and inserts ran at 0.66× R2DBC. The single call took them to 1.12×.
4. **Cancellation** (`BlockingCall.kt`): a cancelled caller interrupts the virtual thread only while it waits for a pooled connection. While a statement runs, it calls `Statement.cancel()`, because interrupting a virtual thread blocked on a socket closes the connection and leaves the server running the query. A small state machine (idle, waiting, running, cancelled) makes the hand-over race-free. A connection handed over after cancellation goes straight back to the pool. A driver error caused by our own cancel surfaces as the coroutine’s cancellation: kotlinx keeps a failed `withContext` block’s own exception even when the caller was cancelled.
5. **Statement timeout**: a new setting, `<root>.statement.timeout` (default `30s`, a duration with units, declared in /Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike/modules/sql/domain/src/main/kotlin/sollecitom/libs/swissknife/sql/domain/SqlConnectionConfiguration.kt). The server enforces it, through the connection’s `options=-c statement_timeout=…`, on every statement and on every fetch of a streamed query. `<root>.fetch.size` (default 1,000 rows) sits beside it.
6. **Transactions** bind their connection to the coroutine context, so every call inside one, nested `inTransaction` included, uses it. They commit when the block returns and roll back when it throws or is cancelled.
7. **Pool** (`SqlClientFactory.kt`): HikariCP 7.1.0, which fixed a virtual-thread yield spin in its connection bag. It opens no connection at start, as today’s pool does, so a client of a database that’s down still gets created and its readiness check reports the failure. The default size stays 10, and the acquire timeout and connect timeout map from the existing settings.
8. **Readiness and shutdown** (`SqlClientLifecycle.kt`) keep today’s shape: `client.withReadinessCheck()` and `shutdown()` in a `ShutdownScope`. The check is now cancellable, since a cancelled `SELECT 1` is cancelled on the server.

## 3. Evidence for the hard requirements

> Each test was also run against a deliberately broken client (a mutation), and failed. That’s how I know it proves the mechanism and not a coincidence. Tests are in /Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike/modules/sql/jdbc/utils/src/test/kotlin/sollecitom/libs/swissknife/sql/jdbc/utils.

| Requirement | Test | What it shows | With the mechanism removed |
|---|---|---|---|
| Rows stream from a cursor, memory flat | `SqlClientStreamingTests`: 400,000 rows of 1 KB (400 MB) through a 256 MiB test heap, fetch size 1,000 | Heap after collection, sampled every 100 MB read, varies by less than 32 MiB | Autocommit on (no cursor): `OutOfMemoryError` inside `executeQuery` |
| Backpressure | Same class: a 10,000-row table, a `nextval` in the select list, fetch size 100; the collector pauses at row 250 | While paused, the server has produced at most 300 rows | The server had produced all 10,000 |
| Cancelling releases everything | `take(25)` of a million-row stream; cancelling a running query | Pool shows 0 connections in use afterwards | |
| Cancelled on the server | `SqlClientCancellationTests`: `pg_sleep(30)` cancelled once `pg_stat_activity` shows it active, for a query and for an update | Cancellation completes in under 2 s; `pg_stat_activity` no longer shows the query | No `Statement.cancel()`: both tests hit their 20 s timeout |
| Statement timeout | `statementTimeout = 500ms`, `pg_sleep(10)` | Fails with SQLSTATE 57014 in under 2 s and returns its connection | |
| Transactions | `SqlClientTransactionTests` | Commit on return; rollback on a thrown exception; nested calls join; reads see the transaction’s own writes; read-only refuses writes | Autocommit on: the transaction tests fail |
| Real users | /Users/msollecito/coding/workspace-worktrees/element-service-example-jdbc-spike/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres: `JdbcPostgresCompliancePlansRepository` beside the R2DBC one | The same 15 tests pass on both stacks: 13 from the shared repository specification and the two SQL-injection tests | |

The port of one repository found two places where pgjdbc is stricter than R2DBC. Its typed `getObject` refuses to read an `int4` column as `Long` and a `jsonb` column as `String`. The client’s `getValue<…>` now reads through the driver’s typed getters, which convert and check the range, and a test pins both.

## 4. Measurements

> Method: one harness, both stacks interleaved on one machine against one container, reported as ratios, as /Users/msollecito/coding/workspace/programming-principles/code/performance.md asks. The source is /Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike/modules/sql/jdbc/utils/src/test/kotlin/sollecitom/libs/swissknife/sql/jdbc/utils/comparison, and it runs with `./gradlew --no-daemon :sql-jdbc-utils:compareSqlStacks -Pcomparison.args="compare 5 10"`.

1. **Set-up.** Postgres 19 in Docker on an 11-core Apple Silicon Mac with 36 GiB of memory, JDK 25.0.2, a 1 GiB heap. A 100,000-row table. Pool maximum of 16 for every stack, an equal and sensible size for 11 cores, so both queue the same 64 callers on the same number of connections. Callers are coroutines on `Dispatchers.Default`.
2. **Rounds.** One 10 s warm-up round per stack and workload, then 5 rounds of 10 s, with the stack order rotated each round. Throughput is the median of the rounds; latency percentiles pool every operation of every round. A watchdog abandons a round whose operations are still running 30 s after it ends, and recreates that stack.
3. **Not JMH.** The workloads are concurrent coroutines against a pool, which JMH’s per-thread invocation model doesn’t fit. Interleaved rounds with warm-up give the relative comparison performance.md wants. The machine was shared: another agent’s test containers were running, so absolute numbers are indicative and ratios are what to read.

### Throughput and latency

As Reactor ships today (reactor-netty-core 1.1.22 on reactor-core 3.9.1). The run with Reactor aligned to its BOM (reactor-netty-core 1.4.1) follows in item 5.

| Workload | Stack | Ops/s (range) | p50 | p90 | p99 | p99.9 | vs R2DBC |
|---|---|---|---|---|---|---|---|
| Point query, 64 callers | R2DBC | 23,052 (22,048–27,536) | 2.39 ms | 3.79 ms | 7.40 ms | 15.6 ms | 1.00 |
| | JDBC client, virtual threads | 13,509 (12,145–13,571) | 4.47 ms | 6.91 ms | 12.3 ms | 22.5 ms | 0.59 |
| | JDBC client, `Dispatchers.IO` | 12,372 | 1.25 ms | 13.4 ms | 50.5 ms | 109 ms | 0.54 |
| | Plain JDBC, no cursor | 26,813 | 2.15 ms | 3.56 ms | 6.48 ms | 12.1 ms | 1.16 |
| Insert, 64 callers | R2DBC | 22,347 (20,147–23,682) | 2.49 ms | 4.05 ms | 8.44 ms | 17.9 ms | 1.00 |
| | JDBC client, virtual threads | 24,994 (24,075–25,780) | 2.31 ms | 3.79 ms | 7.58 ms | 16.6 ms | 1.12 |
| | JDBC client, `Dispatchers.IO` | 25,531 | 0.60 ms | 6.20 ms | 32.4 ms | 72.2 ms | 1.14 |
| Streamed read, 1,000 rows, 16 callers | R2DBC | 1,637 (1,570–1,671) | 4.57 ms | 16.1 ms | 127 ms | 196 ms | 1.00 |
| | JDBC client, virtual threads | 2,960 (2,801–3,022) | 5.17 ms | 7.22 ms | 11.3 ms | 20.0 ms | 1.81 |
| | JDBC client, `Dispatchers.IO` | 2,927 | 5.11 ms | 7.24 ms | 10.7 ms | 17.2 ms | 1.79 |

1. **Point queries are round-trip bound.** With the pool full, throughput is connections divided by the time each operation holds one. The cursor path takes two round trips (BEGIN with the query, then COMMIT) where R2DBC and plain JDBC take one, and 0.59× sits right at half of plain JDBC’s 1.16×.
2. **Inserts** take one round trip on every stack. JDBC’s p99 is lower too.
3. **Streamed reads** favour JDBC clearly, at a tenth of R2DBC’s p99.
4. **The dispatcher.** `Dispatchers.IO` caps blocked threads at 64, so callers blocked waiting for a connection starve the rest. Its median looks better, but its p99 is four to seven times worse. Virtual threads make a blocked wait for the pool cost nothing, and the pool, not a thread cap, bounds concurrency. I chose a virtual-thread-per-task executor as the client’s own dispatcher, closed with the client.
5. **With Reactor aligned:** R2DBC point queries 26,066 ops/s (JDBC 0.46×; plain JDBC 1.04×), inserts 21,746 (JDBC 1.05×), streamed reads 1,360 (JDBC 2.06×, p99 0.10×). No round hung in six. The log is /Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike/modules/sql/jdbc/utils/comparison-results/comparison-run3-reactor-aligned.log, with the other three runs beside it.

### The R2DBC hang

1. In the first full run, the streamed-read section never finished. `pg_stat_activity` showed all 16 R2DBC connections `idle`, waiting on `ClientRead`, for 16 minutes after their last query: the server had sent every row and the client never completed its flows. No JDBC call was running. With the watchdog in place, it hung again in one round in six, with one of 16 operations stuck.
2. The service image runs the same mismatched pair (reactor-netty-core 1.1.22, built for Netty 4.1 and reactor-core 3.5, beside reactor-core 3.9.1 and Netty 4.2.18), which /Users/msollecito/coding/workspace/analysis/library-feature-adoption/alternatives.md lists as risk 2. With Reactor aligned there was no hang in six rounds. That’s suggestive, not proof.

### Pool exhaustion

A pool of 4, 100 callers at once, each running a 0.5 s statement:

| Acquire timeout | Stack | Succeeded | Failures came after | Failure | Afterwards |
|---|---|---|---|---|---|
| 1 s | R2DBC | 16 | 2.01–2.08 s | `DataAccessResourceFailureException: Failed to obtain R2DBC Connection` | recovers |
| 1 s | JDBC | 8 | 1.005–1.036 s | `SQLTransientConnectionException: … request timed out after 1006ms (total=4, active=4, idle=0, waiting=13)` | recovers |
| 3 s | R2DBC | 48 | 6.01 s | as above | recovers |
| 3 s | JDBC | 24 | 3.00 s | as above | recovers |

R2DBC fails callers at twice the configured bound, which matches r2dbc-pool’s default of retrying an acquisition once. /Users/msollecito/coding/workspace/swissknife/modules/sql/domain/README.md:7 promises the configured bound. JDBC keeps it exactly, and its failure names the pool’s state.

### Footprint and start-up

Each stack alone in a fresh JVM (`-Xmx512m`), first creating its client and running one query, then running 32,000 point queries and 320 streamed reads. Medians of five runs each, alternating:

| | R2DBC | JDBC |
|---|---|---|
| JVM start to first query result | 1,014 ms | 779 ms |
| Client creation and first query | 873 ms | 560 ms |
| Classes loaded | 5,099 | 2,860 |
| Heap used after GC | 15 MiB | 11 MiB |
| Resident memory | 181 MiB | 106 MiB |
| Platform threads | 42 | 36 |

On small machines, the memory a process holds matters most (performance.md, priority 2), and here JDBC holds 75 MiB less.

## 5. Dependency weight

> Measured from Gradle’s resolved runtime classpaths, the ones Jib packs, with a task added in the spike branch: /Users/msollecito/coding/workspace-worktrees/element-service-example-jdbc-spike/content/service/starter/build.gradle.kts.

1. **Service image:** from 273 jars (108.7 MiB) to 232 (93.1 MiB).
   1. Removed, 43 jars (15.9 MiB): Spring core, beans, context, aop, expression, tx, jdbc and r2dbc, plus Spring Data commons, relational and r2dbc (8.4 MiB together); reactor-core, reactor-netty-core and reactor-pool; Netty’s 17 jars (buffer, codecs, handler, resolver and DNS, transports and natives); r2dbc-spi, r2dbc-pool and r2dbc-postgresql; the SCRAM and stringprep jars; commons-logging; kotlinx-coroutines-reactor; and our three SQL modules.
   2. Added, 2 jars (0.24 MiB): HikariCP 7.1.0 and `sql-jdbc-utils`. pgjdbc 42.7.15 is already in the image.
   3. Netty leaves completely: nothing else in the image uses it.
2. **Migrator image:** from 121 jars (51.5 MiB) to 77 (35.5 MiB), by deleting the unused dependency named in decision 3. That needs no switch.

## 6. Virtual threads

1. **No pinning in steady state.** JFR recorded `jdk.VirtualThreadPinned` with a 0 ms threshold. I used JFR because JDK 24 removed `-Djdk.tracePinnedThreads`.
   1. Under load: 19 events in a 94 s recording of about 1.2 million operations. All came in two bursts, each at the first use of a code path (the start of the point-query and insert workloads), lasting at most 2.3 ms, and none came afterwards.
   2. In the test suite: 11 events, all on first use, at most 3.6 ms.
   3. The reasons are JDK 25’s remaining ones, both one-off: “freeze or preempt failed” inside class loading (HikariCP’s proxy classes, pgjdbc’s `prepareStatement`), and waiting for another thread to initialise a class. No pin came from `synchronized` or a lock in pgjdbc or HikariCP. The pgjdbc pinning report I found (issue 3835, a lock in 42.7.8) was fixed in 42.7.9, and we run 42.7.15.
2. **Dispatcher choice:** one virtual-thread-per-task executor per client, as section 4 measured. Blocking JDBC calls run there, and the coroutine resumes on its own dispatcher. The pool bounds database concurrency, and virtual threads make the wait for it cheap.

## 7. Risks, ranked

1. **Standalone reads cost a second round trip** (decision 1): 0.46–0.59× R2DBC on point reads outside a transaction.
2. **A slow collector holds a connection and an open transaction for as long as it’s slow.** That’s what backpressure means with a cursor. The statement timeout bounds each fetch, not the stream. Sixteen slow consumers would block all SQL on a pool of 16, and a long-open snapshot holds back vacuum. I’d suggest a setting for `idle_in_transaction_session_timeout`, and documenting streaming as being for consumers that keep up.
3. **Coroutines launched inside `inTransaction` share one connection.** Two statements in parallel, or a statement while a cursor is open, interleave on it in ways the client doesn’t define. Spring’s reactive transactions share the same hazard today. I’d suggest refusing concurrent use inside a transaction, with a test.
4. **No socket timeout.** A server that vanishes without closing TCP leaves a virtual thread blocked until TCP gives up. `Statement.cancel()` needs a fresh connection to the same server, and the statement timeout runs on the server, so neither helps. I’d suggest pgjdbc’s `socketTimeout` set above the statement timeout, with `tcpKeepAlive`.
5. **The statement timeout rides on a startup parameter** (`options`). A pooler in transaction mode, such as PgBouncer, rejects or ignores startup options, and a URL setting its own `options` would be overwritten. Setting it through HikariCP’s `connectionInitSql` avoids both.
6. **We own about 520 lines that Spring provided.** The named-parameter parser doesn’t understand dollar-quoted bodies, and the cancellation state machine is subtle. The tests and mutations above cover the guarantees; the parser has its own test.
7. **pgjdbc is stricter about types than R2DBC.** Porting one repository surfaced two conversions, now handled in the client. The outputs-manager port will surface its own, and its tests will catch them.
8. **Already true of today’s stack:** the streamed-read hang, the doubled acquire timeout, and R2DBC in the migrator image for nothing.
9. **The architecture check doesn’t classify HikariCP as SQL** (/Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/architecture/ArchitectureConventions.kt:56-57), so it wouldn’t flag HikariCP on an inner layer. It’s one line.
10. **No connection at start.** Like today’s pool, the client opens connections on demand, so the first requests after the pool shrinks pay for connection set-up. That’s the price of letting a service start while its database is down, and its readiness check report it.

## 8. Migration order and cost

Each item is one small change that ends with the workspace’s tests green:

1. Delete the unused SQL dependencies: element-service’s migrator domain and modulith-example’s three test specifications. Align Reactor in /Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/utils/build.gradle.kts as a stopgap.
2. swissknife `sql-domain`: the statement timeout and fetch size settings, and the URL options as decision 2 settles them.
3. swissknife `sql-jdbc-utils`: client, readiness, shutdown and the tests above (the spike’s module, cleaned up). gradle-plugins: HikariCP classified as SQL.
4. swissknife: `selectPage` on the new client, in the pagination module.
5. element-service: the viewer repository, its module and its module test specification. The spike branch has the repository.
6. element-service: the outputs-manager repository (three operation classes, two filters, `withConnection` blocks becoming plain calls inside the transaction), its module and its test specification.
7. element-service: starter wiring and service tests. The JSON mappers return text instead of R2DBC’s `Json`.
8. Removal: `sql-reactive-utils`, `sql-postgres-utils` (its readiness check moved in item 3), the R2DBC client in `sql-postgres-container`, `r2dbcURI`, and the catalog entries. Then the READMEs and CONTEXT.md.

## 9. What’s unverified

1. **Small machines.** I didn’t cap CPU or memory, so per-size behaviour (performance.md, priority 3) is unmeasured.
2. **Absolute numbers.** They come from a shared laptop with Docker’s loopback networking. On a real network a round trip costs more, so the cursor’s extra round trip would likely cost more there too.
3. **Whether aligning Reactor cures the hang:** no hang in six aligned rounds, against hangs in one of six and in one earlier run.
4. **The rest of the port.** I didn’t port the outputs-manager repository, the pagination utility or the service starter, and didn’t run the service tests on JDBC.
5. **Environments I didn’t test:** TLS, PgBouncer, and network partitions.
6. **Allocation per operation** isn’t measured. performance.md ranks it last for small machines.
