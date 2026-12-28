# Switching the SQL stack to JDBC on virtual threads: implementation design

> Last updated 28 December 2026, 23:51 GMT. For review before any code is written. It builds on the spike (/Users/msollecito/coding/workspace/analysis/jdbc-spike.md) and the owner’s approval: pgjdbc with HikariCP on virtual threads, plus a bounded read for small reads outside a transaction. It’s designed against current main: swissknife with Flyway, element-service still on Liquibase with its Flyway change pending, and swissknife’s change A pending on `library-adoption-a`.

## What changes, and what stays

1. **One new swissknife module, `sql-postgres-client`, replaces `sql-reactive-utils` and `sql-postgres-utils`.** It offers two kinds of query:
   1. A **bounded read** works anywhere and takes a cap the caller states. Outside a transaction it’s one round trip, as fast as R2DBC’s point reads.
   2. A **streamed read** comes from a server-side cursor, and only a transaction can start one, so its cost and its open transaction are visible in the code that asks for it.

   Transactions bind one connection to the coroutines inside them. Every statement runs under a configured statement timeout.
2. **Nothing a user can do today is lost** (the owner’s overnight rule). Every URL option R2DBC accepts today keeps working, translated to pgjdbc, HikariCP or our settings. That includes the three settings the URL can carry. Every capability of the reactive utilities has an equivalent. Section 3 audits each removal or change, and the few changes are either strictly better or flagged.
3. **The rollout is twelve small changes**, each leaving every main branch green. First the migrator’s unused dependency goes, then new code lands beside the old, users move one repository at a time, and the old modules are deleted last.
4. **The spike’s tests become the specification**, together with today’s R2DBC client tests, ported one for one, so behaviour the R2DBC stack has is proved on the JDBC one.

**Decisions this design takes** (object if you disagree):

1. One Postgres-specific module, `sql-postgres-client` (package `sollecitom.libs.swissknife.sql.postgres.client`). Everything in it relies on Postgres: `statement_timeout`, SQLSTATEs, `jsonb`. The spike’s name `sql-jdbc-utils` would suggest a generic JDBC layer.
2. A streamed read is a member of the transaction (`SqlTransaction.stream`), not of the client. Collecting the flow after its transaction has ended fails, naming the cause.
3. The bounded read’s cap is a required parameter (`RowLimit.of(n)`), with no default, since a cap is a choice the caller makes. Exceeding it fails without reading more than one row past the cap.
4. The URL’s options are classified and translated in `sql-domain`, so the Flyway migrator gets pgjdbc’s forms too. Today it fails on a URL carrying `connectTimeout=PT5S`, a form the configuration accepts; that’s verified against pgjdbc 42.7.15.
5. The statement timeout and the idle-in-transaction timeout are set by HikariCP’s `connectionInitSql`, not a startup parameter, so a URL’s own `options` stays the user’s.
6. The pool mirrors r2dbc-pool’s behaviour (sizes, idle time, no maximum lifetime, warm-up on first use) except where the old behaviour contradicts our own documentation (section 3, rows 11 and 12).
7. Concurrent statements in one transaction are serialised, as Spring’s reactive transactions effectively do today, not refused.

**Decisions for the owner:**

1. \* **URL options neither driver knows.** Today R2DBC ignores them silently. I’d suggest refusing them at start-up, naming each, as configuration principle 7 requires. That’s stricter than today: a configuration with a typo stops starting, which I think is strictly better, but it does change behaviour. The alternative is to pass them through, as today.
2. \* **Spring’s seven propagation modes.** Today’s `inTransaction` takes Spring’s full `TransactionDefinition`, so `REQUIRES_NEW`, `NESTED`, `MANDATORY`, `NEVER`, `SUPPORTS` and `NOT_SUPPORTED` are reachable, though nothing uses them. Keeping all seven costs about 40 lines and 7 tests, and I’d keep them under the overnight rule. The alternative is to keep only `REQUIRED`, the one in use, against principle 7’s “behaviour follows a real need”.

---

## 1. The client API

> Goals: a repository reads like SQL with values bound by name, and nothing about threads, pools or cursors. Each kind of read says what it costs: a capped read is one round trip, a stream needs a transaction. Cancelling a caller always reaches the server.

### Types

```kotlin
interface SqlClient : AutoCloseable {

    /** At most [limit] rows of [sql], read in one round trip outside a transaction (no cursor), or on the transaction's connection inside one. Fails with [RowLimitExceeded] when the query has more, having read at most one row past the cap. */
    fun <ROW> query(sql: String, bindings: List<Pair<String, Any?>>, limit: RowLimit, parse: RowParser<ROW>): Flow<ROW>

    suspend fun update(sql: String, bindings: List<Pair<String, Any?>> = emptyList()): Long

    suspend fun updateEach(sql: String, bindings: List<List<Pair<String, Any?>>>): List<Long>

    /** Runs [action] in a transaction as [definition] says, committed when it returns, rolled back when it throws, is cancelled or is marked rollback-only. */
    suspend fun <RESULT> inTransaction(definition: TransactionDefinition = TransactionDefinition.readWrite, action: suspend SqlTransaction.() -> RESULT): RESULT

    /** Runs [action] with one connection, in autocommit, for every call inside it: today's `withConnection`. */
    suspend fun <RESULT> withConnection(action: suspend () -> RESULT): RESULT

    companion object
}

interface SqlTransaction {

    /** The rows of [sql] streamed from a server-side cursor, one fetch at a time, the next fetch starting only once the collector has taken the one before. Collecting it after the transaction ended fails. */
    fun <ROW> stream(sql: String, bindings: List<Pair<String, Any?>>, parse: RowParser<ROW>): Flow<ROW>

    /** Rolls the transaction back when [SqlClient.inTransaction] returns, instead of committing it. */
    fun setRollbackOnly()

    val isRollbackOnly: Boolean
}
```

1. **Bindings.** Parameters are named (`:CUSTOMER_ID`) or positional in Postgres’s own form (`$1`, bound as `"$1" to value`, as today’s statements do). A null must be typed, `nullOf<Int>()`, and a bare null is refused naming the parameter, as today. `SqlJson(text)` binds `jsonb`. `vararg` overloads sit beside the list forms, as today’s `execute(vararg)` does.
2. **Rows.** `RowParser<ROW>` reads a `java.sql.ResultSet`. The typed getters `getValue<T>`, `getValueOrNull<T>`, `cast<T>` and `booleanValue` keep today’s names. A whole number reads at the width asked for, refusing overflow, and `jsonb` reads as text: the spike found pgjdbc’s `getObject(column, type)` refusing both, where R2DBC converted.
3. **`RowLimit.of(n)`** refuses `n` below 1 or above `Int.MAX_VALUE - 1`, because the driver is asked for `n + 1` rows. `RowLimitExceeded` prints as `the query returned more than 100 rows`, without the SQL text, which may hold values.
4. **`TransactionDefinition(isolation, access, propagation, timeout)`.**
   1. Isolation: Postgres’s four levels.
   2. Access: `READ_WRITE` or `READ_ONLY`, enforced with `SET TRANSACTION … READ ONLY`.
   3. Propagation: the seven Spring modes, as decided by the owner’s decision 2.
   4. Timeout: `Timeout.Default` or `Timeout.Of(duration)`, which becomes `SET LOCAL statement_timeout` for the transaction.
   5. `readWrite` and `snapshotRead` are named, as today.
5. **Creating a client:** `SqlConnectionConfiguration.newClient(environment, customize: HikariConfig.() -> Unit = {})`. The customiser runs last and wins, as today’s `ConnectionFactoryOptions.Builder` customiser does. `newClientConfiguration(environment)` returns the `HikariConfig` the client would use, for inspection, as `newClientOptions` does today. `SqlConnectionOptions.newClient(connectTimeout)` serves the tests that build a client from a container’s options today.
6. **Readiness and shutdown:** `client.withReadinessCheck()` gives a `ClientAndCheck<SqlClient>`, with `PostgresReadinessCheck(client, name)` and today’s failure wording. `shutdown()` and `ClientAndCheck<SqlClient>.shutdown()` run in a `ShutdownScope`.

### How it behaves

1. **Threads.** Each client owns a virtual-thread-per-task executor, its dispatcher, closed with the client. Outside a transaction, an operation takes, uses and returns its connection within one call on a virtual thread. The spike measured why: three separate hops left inserts at 0.66× R2DBC, and one call took them to 1.12×.
2. **Bounded read.** Autocommit on, `maxRows = n + 1`, no fetch size, so one round trip. The rows are read and parsed on the virtual thread, the connection is returned, then the rows are emitted. Memory is bounded by `n + 1` rows.
3. **Streamed read.** Autocommit off, which a transaction already has, and `fetchSize` from `<root>.fetch.size`. One fetch per call, emitted in the collector’s context. Driver calls in one transaction take a per-transaction `Mutex`, so two coroutines’ statements never overlap (risk 3).
4. **Cancellation.** A caller cancelled while waiting for a pooled connection interrupts the wait. One cancelled while a statement runs calls `Statement.cancel()`, which reaches the server. A connection handed over after cancellation goes straight back to the pool. A driver error caused by our own cancel surfaces as the caller’s cancellation.
5. **Timeouts** (settings declared in `SqlConnectionConfiguration`, each with its default and meaning):

   | Setting | Default | Set by | Meaning |
   |---|---|---|---|
   | `<root>.statement.timeout` | `30s` | `connectionInitSql`: `SET statement_timeout` | Bounds each statement, and each fetch of a stream |
   | `<root>.transaction.idle.timeout` | `off` | `connectionInitSql`: `SET idle_in_transaction_session_timeout` | Ends a session left idle in a transaction, such as a stalled stream (risk 2) |
   | `<root>.socket.timeout` | `derived`: the statement timeout plus 10s, rounded up to whole seconds | pgjdbc `socketTimeout` | Unblocks a read from a server that vanished without closing TCP (risk 4). A configured value not above the statement timeout is refused |
   | `<root>.fetch.size` | `1000` rows | `Statement.setFetchSize` | Rows per fetch of a stream |
   | `<root>.connection.timeout`, `<root>.pool.maximum.size`, `<root>.pool.acquire.timeout` | as today | pgjdbc and HikariCP (section 3) | As today, but the acquire timeout now holds exactly (section 3, row 12) |

   The idle-in-transaction timeout defaults to `off`, today’s behaviour. A service that streams to slow consumers sets it.

## 2. Every module and user that moves

1. **swissknife** (/Users/msollecito/coding/workspace/swissknife/modules/sql):
   1. New: `postgres/client`, the client and its tests, from /Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike/modules/sql/jdbc/utils.
   2. Changed: `domain`. New settings, URL option classification and translation, and `SqlConnectionOptions.jdbcURI` translated (/Users/msollecito/coding/workspace/swissknife/modules/sql/domain/src/main/kotlin/sollecitom/libs/swissknife/sql/domain/SqlConnectionConfiguration.kt, SqlConnectionOptions.kt, SqlClientSettings.kt).
   3. Changed: `postgres/pagination/utils`. `selectPage` on `SqlClient`, reading the page with a bounded read capped at the page size plus one (/Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/pagination/utils/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/pagination/utils/SqlEntityFilter.kt).
   4. Changed: `postgres/container`. It depends on the client instead of `sql-postgres-utils`. Its internal R2DBC enum client goes (/Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/container/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/container/PostgresConnectionOptionsUtils.kt): it’s internal and nothing uses it.
   5. Unchanged: `migrator/domain`, `migrator/flyway`, `postgres/migrator/flyway` and `postgres/test/utils`. The Flyway migrator gains the URL translation through `jdbcURI`.
   6. Deleted last: `reactive/utils` and `postgres/utils`, with their tests ported to the client first. Also the catalog entries `r2dbc-spi`, `r2dbc-pool`, `r2dbc-postgres` and `spring-data-r2dbc`, or `spring-r2dbc` if change A has landed (/Users/msollecito/coding/workspace/swissknife/gradle/libs.versions.toml:29-32 and :93-96), and the READMEs of the deleted modules.
2. **element-service-example**, the 16 files and 10 build files the spike mapped:
   1. Viewer: /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres (repository, `DataBindings.kt`, `DbJsonMapper.kt`, `build.gradle.kts:9`, `:14` and `:25`, and its test). The spike’s port is /Users/msollecito/coding/workspace-worktrees/element-service-example-jdbc-spike/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/JdbcPostgresCompliancePlansRepository.kt.
   2. Outputs manager: /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres. That’s the repository, `operations/CompliancePlansOperations.kt`, `StandardsOperations.kt`, `RequirementsOperations.kt`, `filters/StandardsFilter.kt`, `RequirementsFilter.kt`, `serialization/DbJsonMapper.kt`, `build.gradle.kts:9`, `:14`, `:21` and `:27`, and `src/test/kotlin/PostgresCompliancePlanOutputsRepositoryTests.kt`. Its three standalone reads become bounded reads with a cap of 1.
   3. Modules: `CompliancePlansViewer.kt:33`, `:57-58` and `:93`, and `CompliancePlanOutputsManager.kt:36`, `:64-65` and `:100`, under /Users/msollecito/coding/workspace/element-service-example/content/modules/*/module/implementation, with their `build.gradle.kts:18`.
   4. Test specifications: /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plans-viewer/module/test/specification/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/module/test/specification/CompliancePlansViewerModuleTestSpecification.kt:171. Also the `build.gradle.kts:13` of the viewer, outputs-manager and http-event-bridge test specifications, and /Users/msollecito/coding/workspace/element-service-example/content/service/test/specification/build.gradle.kts:14.
   5. Starter: /Users/msollecito/coding/workspace/element-service-example/content/service/starter/src/main/kotlin/sollecitom/services/example/service/starter/Service.kt:57 and :87, and `build.gradle.kts:28`.
   6. Migrator domain: /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/domain/build.gradle.kts:9, the unused dependency.
   7. Catalog: /Users/msollecito/coding/workspace/element-service-example/gradle/libs.versions.toml:39, :41 and :45.
   8. /Users/msollecito/coding/workspace/element-service-example/IMPROVEMENTS.md mentions R2DBC; it’s updated last.
3. **modulith-example**: the unused `sql-postgres-utils` in /Users/msollecito/coding/workspace/modulith-example/content/service/test/specification/build.gradle.kts:14, /Users/msollecito/coding/workspace/modulith-example/content/modules/deposit-event-endpoint/module/test/specification/build.gradle.kts:15 and /Users/msollecito/coding/workspace/modulith-example/content/modules/payment-command-endpoint/module/test/specification/build.gradle.kts:17, and the catalog entry at /Users/msollecito/coding/workspace/modulith-example/gradle/libs.versions.toml:36.
4. **gradle-plugins**: HikariCP classified as SQL in /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/architecture/ArchitectureConventions.kt:56-57.
5. **Pillar, tools, examples and lattice:** nothing.

## 3. What the switch removes or changes, audited

> Goal: nothing a user of the templates can do today is lost, and every change of behaviour is either strictly better or put to the owner. “Kept” means a test proves the same outcome on the JDBC client. Where a test exists on the R2DBC stack, it’s ported, and passes on both until the old modules go.

### Settings and the connection URL

The URL’s query options fall into four kinds, classified in `sql-domain`: our settings, pool options, driver options, and names neither driver knows. `jdbcURI` carries the driver options in pgjdbc’s names and forms. The pool options and settings go to the client.

| # | Today (R2DBC) | After | Verdict |
|---|---|---|---|
| 1 | `connectTimeout=PT5S` (ISO-8601) sets the connection timeout; refused if the setting is set too | Same input, same refusal. Applied in milliseconds through a small socket factory passed to pgjdbc (`socketFactory`, `socketFactoryArg`), since pgjdbc’s own `connectTimeout` counts whole seconds | Kept, exactly. Also fixes today’s Flyway migrator, which hands `PT5S` to pgjdbc and fails |
| 2 | `maxSize`, and `maxAcquireTime` (ISO-8601), set the pool’s size and acquire timeout | Same inputs and refusals, applied to HikariCP | Kept (see row 12) |
| 3 | `statementTimeout`, `fetchSize` (r2dbc-postgresql options) | Read as the URL form of `<root>.statement.timeout` and `<root>.fetch.size`, refused when the setting is set too | Kept. They had no setting before, so nothing conflicts |
| 4 | `sslmode`/`sslMode`, `sslCert`, `sslKey`, `sslPassword`, `sslRootCert`, `sslNegotiation`, `channelBinding`/`channel_binding`, `sslHostnameVerifier` | pgjdbc’s `sslmode`, `sslcert`, `sslkey`, `sslpassword`, `sslrootcert`, `sslNegotiation`, `channelBinding`, `sslhostnameverifier`, values unchanged | Kept |
| 5 | `applicationName`, `schema`/`currentSchema`, `targetServerType`, `loadBalanceHosts`, `hostRecheckTime`, `preparedStatementCacheQueries`, `tcpKeepAlive`, `tcpNoDelay` | pgjdbc’s `ApplicationName`, `currentSchema`, `targetServerType`, `loadBalanceHosts`, `hostRecheckSeconds`, `preparedStatementCacheQueries`, `tcpKeepAlive`, `tcpNoDelay` | Kept. Without translation pgjdbc would silently ignore `applicationName` and `schema` (verified) |
| 6 | `options` (a map of server parameters), `lockWaitTimeout`, `timeZone` | pgjdbc `options` with one `-c name=value` each, and `lock_timeout` and `TimeZone` among them. A URL `statement_timeout` or `idle_in_transaction_session_timeout` there is refused as set twice | Kept |
| 7 | Pool: `initialSize`, `minIdle`, `maxIdleTime`, `maxLifeTime`, `poolName`, `registerJmx`, `validationQuery`, `maxValidationTime`, `maxCreateConnectionTime`, `postAllocate`, `preRelease` | HikariCP: warm-up to the initial size after the first acquisition (as reactor-pool does), `minimumIdle`, `idleTimeout`, `maxLifetime`, `poolName`, `registerMbeans`, `connectionTestQuery`, `validationTimeout`, pgjdbc `loginTimeout`. `postAllocate` and `preRelease` run in the client’s own acquire and release | Kept |
| 8 | `acquireRetry` | The acquire timeout multiplied by one plus the retries, which is the wait it gave | Kept, exactly |
| 9 | `backgroundEvictionInterval`, `validationDepth`, `forceBinary`, `compatibilityMode`, `autodetectExtensions`, `extensions`, `loopResources`, `socket`, `sslContextBuilderCustomizer`, `sslSni`, `preferAttachedBuffers`, `maxMessageSize`, `errorResponseLogLevel`, `noticeLogLevel` | No per-client equivalent. Some are Netty or R2DBC internals; HikariCP’s eviction period is JVM-wide; pgjdbc always sends SNI. Refused at start-up, naming the option and why | Can’t be kept. Refusing beats silently not honouring them. No configuration in the workspace sets any |
| 10 | Names neither driver knows: ignored | Refused, naming each, or passed through, as the owner’s decision 1 settles | Owner’s decision 1 |
| 11 | Pool size unset: 10, or the initial size if larger | Same | Kept (today’s test ported) |
| 12 | Acquire timeout: callers actually wait twice the configured value (r2dbc-pool’s hidden `acquireRetry` of 1, measured) | The configured value, as /Users/msollecito/coding/workspace/swissknife/modules/sql/domain/README.md:7 promises | Strictly better: it does what the setting says |
| 13 | No statement timeout | `30s` by default | The owner required it. A service that needs longer sets it |
| 14 | Pool hands out a connection after a local check only | HikariCP checks a connection idle for over 0.5 s with a round trip (`isValid`) before handing it out | Flagged. It catches dead connections before a query fails on one, at the cost of a round trip after idleness. The spike’s measured numbers include it |

### Code API

| Today | After | Verdict |
|---|---|---|
| `newClient(environment, customize: ConnectionFactoryOptions.Builder.() -> Unit)`, `newClientOptions` | `newClient(environment, customize: HikariConfig.() -> Unit)`, `newClientConfiguration` | Capability kept: any pool or driver option set in code, last |
| `createR2dbcClient`, `createPooledR2dbcClient` (tests) | `SqlConnectionOptions.newClient(connectTimeout)`, always pooled and lazy | Kept. The unpooled form opened a connection per call; the pooled one opens at most as many as are used at once |
| `WithSqlConnectivity`, `String.execute(bindings)` returning Spring’s spec | `SqlClient.query`, `update`, `updateEach` | Kept |
| `inTransaction(TransactionDefinition)` with `ReactiveTransaction`, returning `T?` | `inTransaction(definition) { … }` with `SqlTransaction` (rollback-only included), returning `RESULT` | Kept. The non-null result is strictly better. Propagation: owner’s decision 2. Read-only: today’s enforcement is checked by a characterisation test before the change, and if R2DBC doesn’t enforce it, enforcing it is flagged |
| `Flow.transactional(definition)` (no users) | `inTransaction { stream(…).collect … }` | Kept, in the direct form |
| `withConnection`, `returnWithConnection` (three element-service files) | `SqlClient.withConnection` | Kept |
| `bindNullable`, `bindIndexed`, `bindEach`, `executeSingle`, `executeMulti`, `asStatement`, `$n` statements | Named or `$n` bindings in `update` and `updateEach` | Kept |
| `TypedNull`, `nullOf<T>()`, bare null refused, `bindValueOrNull` | Same names; a typed null binds `setNull` with the type’s JDBC type; a bare null is refused | Kept, exactly |
| `RowParser` over `Readable`, `parseWith`, `getValue`, `getValueOrNull`, `cast`, `booleanValue`, `debugPrintRowContent` | Same names over `ResultSet` | Kept |
| `newTransactionManager`, `newTransactionalOperator`, `asConnectionFactoryOptions`, `pooled`, `ConnectionAccessor.withConnection` | Gone | Strictly better: they expose types of libraries no longer present, and the capabilities they served are kept above |
| `SqlConnectionOptions.r2dbcURI` (used only by its own test) | Gone; `uriWithScheme(scheme)` stays | Strictly better: an R2DBC URL with no driver to read it |
| `PostgresReadinessCheck(client, transactionManager, name)` | `PostgresReadinessCheck(client, name)`, same failure wording and logs | Kept |
| Shutdown logs “Stopping” and “Stopped” under `DatabaseClient` | Under `SqlClient` | A logger name only; no reader depends on it |
| Internal R2DBC enum codecs in the container module | Gone | Internal, no users |

## 4. The rollout

> Each change is small and single-purpose, and leaves every main green: new code lands beside the old, users move one repository at a time, the old code goes last. Consumers take swissknife by published version, so a swissknife change is published before the change that uses it.

1. **element-service: drop the migrator’s unused dependency** (`build.gradle.kts:9`). This is already decided. The spike measured 121 jars (51.5 MiB) going to 77 (35.5 MiB) before Flyway; the change re-measures on current main. The pending element-service Flyway change edits the neighbouring lines of the same file, so whichever lands second resolves a one-line conflict.
2. **modulith-example: drop the three unused `sql-postgres-utils` dependencies** and the catalog entry.
3. **gradle-plugins: HikariCP is SQL**, with its architecture test. Each repo takes it with its next plugin update.
4. **swissknife `sql-domain`: URL classification and translation.** This covers rows 1 and 3 to 10 of section 3, plus `jdbcURI`. The R2DBC stack still reads the original URL, so it’s unaffected. The Flyway migrator gains the fix, with a test that migrates through a URL carrying `connectTimeout=PT5S`.
5. **swissknife: characterisation tests on today’s client** for every “Kept” row that has no test yet (typed nulls, `withConnection`, read-only, rollback, nested join). They pass on R2DBC and are written so the next change runs them against both.
6. **swissknife: `sql-postgres-client`**, with its settings in `sql-domain` (a declared setting must reach what it governs, so they land with the client) and every test in section 5. It’s additive. Publish.
7. **swissknife: `selectPage` on `SqlClient`**, beside the R2DBC one, and a container helper that creates a client. Additive. Publish.
8. **element-service: the viewer** repository, module and module test specification. The starter creates an `SqlClient` beside the `DatabaseClient`: two pools of up to 10 connections each, until change 10. Both repository specifications run, as in the spike.
9. **element-service: the outputs manager**, with its operations, filters and test specification. `withConnection` blocks inside transactions become plain calls, and the three standalone reads become bounded reads with a cap of 1.
10. **element-service: the starter drops the `DatabaseClient`**, along with the R2DBC catalog entries and test-specification dependencies. The JSON mappers return text, bound as `SqlJson`.
11. **swissknife: delete `sql-reactive-utils`, `sql-postgres-utils`**, the R2DBC `selectPage`, `r2dbcURI` and the catalog entries. Publish, then have element-service and modulith-example take the version.
12. **Docs:** the client’s README with its settings, `sql-domain`’s README (settings and URL options), the pagination README, element-service’s IMPROVEMENTS.md, and a decision record for the switch.

**Interactions with pending work.**

1. **Change A** (`library-adoption-a`) replaces `spring-data-r2dbc` with `spring-r2dbc` in /Users/msollecito/coding/workspace/swissknife/modules/sql/reactive/utils/build.gradle.kts and the catalog. If A lands first, change 11 deletes `spring-r2dbc` instead. If change 11 lands first, A’s rebase resolves a modify/delete conflict by keeping the deletion.
2. A’s `catchingFailures` is for blocking code that can’t suspend. The client catches only `SQLException` and `CancellationException`, and no root types, so it neither needs it nor conflicts with its check.
3. A’s strict JSON and body limits don’t reach the SQL code: element-service maps database JSON with its own Jackson 2 mapper.
4. **Flyway:** swissknife’s migrator benefits from change 4 without edits. Element-service’s pending Flyway change touches only change 1’s file.

## 5. The tests that prove each property

> The spike’s tests (/Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike/modules/sql/jdbc/utils/src/test/kotlin/sollecitom/libs/swissknife/sql/jdbc/utils) and today’s R2DBC client tests become the specification. A test marked “mutation” was, or will be, run once against a client with the mechanism removed, to show it fails then.

| Property | Test | Mutation |
|---|---|---|
| A stream’s memory stays flat | 400 MB through a 256 MiB heap; heap after GC varies under 32 MiB (spike) | No cursor: `OutOfMemoryError` |
| Backpressure | The server has produced at most three fetches while the collector pauses (spike, `nextval`) | No cursor: all rows produced |
| A stream outlives its transaction only to fail | Collecting a stream after `inTransaction` returned fails, naming the cause, and holds no connection | |
| Bounded read: one round trip, no cursor | `SELECT xact_start = query_start FROM pg_stat_activity WHERE pid = pg_backend_pid()` reads true; an explicit transaction would make it false | Through the cursor path: false |
| Bounded read: the cap | Exactly `n` rows pass; `n + 1` fail with `RowLimitExceeded`; a million-row query capped at 10 fails without reading past row 11 (heap and time bounded) | Unbounded read: test times out or runs out of memory |
| Bounded read inside a transaction | Sees the transaction’s own writes | |
| Cancellation reaches the server | `pg_sleep(30)` cancelled for a bounded read, a stream, an update and a batch; under 2 s; gone from `pg_stat_activity`; no connection in use (spike) | No `Statement.cancel()`: 20 s timeout |
| Cancellation while waiting for the pool | An exhausted pool; the waiting caller is cancelled at once, and the pool lends no connection to it afterwards | |
| Statement timeout, from the setting and from the URL | `500ms`, `pg_sleep(10)` fails with 57014 in under 2 s (spike); the same through `statementTimeout=PT0.5S` in the URL | |
| Idle-in-transaction timeout | A stream stalled past `1s` fails, the server ends the session, and the pool replaces the connection | Setting not applied: stream waits for ever |
| Socket timeout | A container paused mid-query (Testcontainers’ Docker client) fails within the socket timeout | Unset: hangs |
| A socket timeout at or below the statement timeout is refused | A start-up problem naming both settings | |
| Transactions | Commit, rollback on throw, rollback on cancellation, rollback-only, nested join, read-only refuses writes, each propagation mode, `SET LOCAL` timeout (spike plus new) | Autocommit on: these fail |
| Concurrent statements in one transaction | 20 coroutines updating inside one transaction all apply and commit; a stream collected while another coroutine writes completes | No mutex: interleaving surfaces as driver errors or lost rows |
| Named parameters | Quoted text, quoted identifiers, comments, `::` casts, `?` operators, `$$…$$`, `$tag$…$tag$`, `E'…\'…'`, `$1` positional; a missing or unknown name refused | |
| Values | Typed nulls; bare null refused; `int4` as `Long`; `jsonb` as text; `SqlJson` to `jsonb`; arrays (spike plus ported `SelectPageTests`) | |
| URL options | One test per row of section 3: observable on the server where possible (`application_name` in `pg_stat_activity`, `current_schema()`, `current_setting('lock_timeout')`, `TimeZone`); otherwise on the resulting `HikariConfig` and pgjdbc properties; each refused option named in one refusal | |
| Connect timeout in milliseconds | A non-routable address with `connectTimeout=PT0.5S` fails between 0.5 s and 1 s | Seconds only: 1 s or more |
| Pool | Warm-up to the initial size after first use; derived maximum; acquire timeout holds exactly; failure names the pool’s state; the 13 tests of `PostgresClientAndCheckTests` and the 3 of `PooledR2dbcClientTests`, ported | |
| Readiness | Ready; database missing; client closed; database unreachable; pool exhausted (ported from `PostgresReadinessCheckTests`) | |
| Real users | Both element-service repository specifications, run against R2DBC and JDBC repositories side by side until change 10 (the spike shows 15 of 15 on the viewer) | |
| No pinning | Kept as a documented check, not a gate: JFR `jdk.VirtualThreadPinned` at 0 ms under the comparison harness shows only first-use pins | |

The spike’s comparison harness stays as a benchmark that the build compiles but never runs (performance.md, principle 10). After change 11 it compares the bounded read, the stream and plain JDBC.

## 6. Risks, each with its fix

1. **A slow collector holds a connection and a transaction.** Streams can only start inside an explicit transaction, so the open transaction is in the code. `<root>.transaction.idle.timeout` ends a stalled one, and the README recommends setting it for services that stream to slow consumers. Its test is in section 5.
2. **Concurrent statements in one transaction.** A per-transaction `Mutex` around each driver call (statement, fetch, commit) serialises them, as R2DBC queues them on its connection today. An open stream doesn’t hold the mutex between fetches, so a collector may write while it reads, which pgjdbc allows. Section 5 tests both.
3. **No socket timeout.** `<root>.socket.timeout`, derived above the statement timeout so a healthy server always answers first, with a start-up refusal of a value that isn’t above it. A paused container tests it.
4. **Dollar-quoted text in the named-parameter parser.** The parser treats `$$…$$` and `$tag$…$tag$` as verbatim (a tag never starts with a digit, so `$1` stays a parameter), and honours backslash escapes in `E'…'` strings. Parser tests pin each.
5. **The architecture check doesn’t know HikariCP.** gradle-plugins classifies `com.zaxxer:HikariCP` as SQL (change 3), with a test that a domain module depending on it is refused.
6. **The statement timeout and a pooler.** It’s set per connection through `connectionInitSql`, which works through a session-mode pooler and leaves the URL’s `options` alone. A transaction-mode pooler (PgBouncer) can’t keep session settings or pgjdbc’s prepared statements, and the README says so.
7. **pgjdbc is stricter about types.** The typed getters convert as R2DBC did, and the repository specifications run on both stacks catch the rest.
8. **Two pools during the move** (changes 8 to 10): up to 20 connections against the test database’s default of 100. Nothing is deployed.
9. **Validation round trips after idleness** (section 3, row 14): flagged, and included in the measured numbers.
10. **Owned code: about 600 lines** after the audit’s additions, against Spring’s. It’s covered by section 5. Its subtle parts (the cancellation state machine, cursor ownership) get a hostile-input review: the parser reads SQL text, not bytes from outside, so a design review plus its tests suffice.

## 7. What this design doesn’t settle

1. Whether Spring’s R2DBC transaction manager enforces read-only today. Change 5’s characterisation test answers it before anything moves.
2. Where Spring applies a `TransactionDefinition` timeout. The design maps it to `SET LOCAL statement_timeout`, and change 5 checks Spring’s behaviour first.
3. Measurements on small machines, and with TLS, both still open from the spike.
