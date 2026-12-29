# Switching the SQL stack to JDBC on virtual threads: implementation design

> Last updated 29 December 2026, 02:34 GMT. Third revision, after two reviews of the second; for their confirmation before any code is written. It builds on the spike (/Users/msollecito/coding/workspace/analysis/jdbc-spike.md) and the owner’s approval: pgjdbc with HikariCP on virtual threads, plus a bounded read for small reads outside a transaction. It’s designed against current main: swissknife 3fab136 and element-service edfef00.

## What changes, and what stays

1. **Two new swissknife modules replace `sql-reactive-utils` and `sql-postgres-utils`:**
   1. `sql-postgres-connection` resolves and validates how to connect: an exact allowlist of URL options, today’s pinned defaults, and the connection and login timeouts. It builds a pgjdbc data source for the client and for the Flyway migrator.
   2. `sql-postgres-access` is the coroutine client. Its **bounded read** takes a cap the caller states and is one round trip outside a transaction. Its **streamed read** comes from a server-side cursor and exists only on a transaction. Every statement runs under a configured statement timeout.
2. **Nothing is lost silently.** Each change is kept, strictly better and flagged, a trade-off and flagged, or on the owner’s list. The owner’s list includes every configuration that starts today but would be refused afterwards.
3. **Skipping a mechanism fails structurally**, as the owner’s rule 14 asks after a mechanism’s third review round:
   1. URL options pass an exact, hand-written allowlist, and a test fails whenever pgjdbc adds an option the list doesn’t classify.
   2. Every blocking step that returns a resource uses one hand-over slot.
4. **Six changes** (section 6), each leaving every main green and landing with its docs.

**Decisions** (the coordinator’s, from the reviews, each with its reason):

1. **Propagation is `REQUIRED` only.** The other modes either hand over an `SqlTransaction` with no transaction behind it or hold two pooled connections per caller, which deadlocks a saturated pool, and nothing uses them. Removing behaviour that’s unreachable and dangerous is strictly better, flagged for the owner. `NESTED` (savepoints) is the one future addition with a real use.
2. **URL options: an exact allowlist of pgjdbc names, with no translation layer.** It keeps every capability (each option is settable, in pgjdbc’s name or as a typed setting) and loses nothing silently. The URL-option mechanism failed review three times, so the allowlist is hand-written and matched by exact name, and the test in decision 1 of round 3 below makes skipping a classification fail the build.
3. **Defaults are pinned** unless a change is strictly better, each change flagged (section 4).
4. **No transaction timeout.** Today’s is a no-op: Spring 7.1.1 passes it as a lock-wait attribute, which r2dbc-postgresql 1.1.4 ignores. Read-only is enforced today (`BEGIN … READ ONLY`), so it stays enforced.
5. **An explicit `setRollbackOnly()` from a nested call rolls the whole transaction back and fails the commit loudly.** Today it’s ignored and the rows commit. Strictly better, flagged.
6. **Each module declares only what it reads.** pgjdbc names live in `sql-postgres-connection`, and the client’s settings in `sql-postgres-access`.

Round 3:

1. **The allowlist is a hand-written list of accepted pgjdbc names, matched exactly.** A test fails when `PGProperty.values()` holds a name the list neither accepts nor refuses, so a pgjdbc upgrade can’t let an option through unreviewed.
2. **Acquire timeouts under 250 ms are refused** at start-up, naming HikariCP’s floor. Enforcing them around our own wait would leave abandoned acquisitions queued, starving later callers. Nothing in the workspace sets one.
3. **The login timeout is ours.** HikariCP would overwrite it with `max(1 s, 500 ms + connectionTimeout)` (`PoolBase`), so the client wraps the data source so HikariCP’s `setLoginTimeout` has no effect. The value comes from `connection.timeout`.
4. **Cancellation dooms a transaction only when a running statement was cancelled on the server.** `first()` and `take(n)` end a flow with a `CancellationException` subtype between fetches, and that must not doom it.
5. **One hand-over protocol: an atomic slot,** for every blocking step that returns a resource (section 3, item 1).
6. **`withConnection`:** one mutex per connection, one ended flag per scope, and autocommit restored when an inner transaction ends.
7. **One operations supertype for client and transaction.** Lifecycle sits only on the client, and a transaction’s operations always use their own transaction.
8. **`SqlRow` is invalid once `parse` returns.**
9. **`RowLimitExceeded` outside a transaction always says the statement may have changed data**, and that any change is committed.
10. **Six changes.** The R2DBC modules go in the release that adds the client, since consumers pin versions.
11. **The Flyway hook takes a resolved, validated connection configuration.**
12. **Only subscripts are slices** in the parser, so `ARRAY[:a, :b]` keeps its parameters.
13. **Pool warm-up follows a stated model,** tested against today’s behaviour.
14. **The client reuses swissknife’s existing `Dispatchers.VirtualThreads`** (/Users/msollecito/coding/workspace/swissknife/modules/kotlin/extensions/src/main/kotlin/sollecitom/libs/swissknife/kotlin/extensions/concurrency/VirtualThreads.kt:12). The second revision wrongly said it was missing.
15. **The architecture check gets role rules in both directions:** an HTTP adapter may not depend on a database adapter, and a database adapter may not depend on an HTTP adapter. Today’s check catches both only while the SQL and HTTP libraries leak onto compile classpaths; published modules carry their role (`SHARED_DATABASE_ADAPTER`, verified), so the rules keep it as strong.

**Decisions this design takes:**

1. **Module names:** `sql-postgres-access` (package `sollecitom.libs.swissknife.sql.postgres.access`) and `sql-postgres-connection`. `client` is already a folder in `modules/nats`, and code-style rule 19 wants one folder name per thing.
2. **The connection and socket timeouts must be whole seconds,** since pgjdbc counts both that way. Other values are refused.
3. **The principle behind the slot, proposed for /Users/msollecito/coding/workspace/programming-principles/code-style.md:** a blocking call never returns a resource across a cancellable resume.

**The owner’s list.** Each item makes a configuration or a call that works today refuse or behave differently:

1. \* The URL forms `connectTimeout`, `maxSize` and `maxAcquireTime` are refused, naming the keys that replace them.
2. \* R2DBC names that have a pgjdbc or settings equivalent are refused, naming it: `sslMode`, `sslRootCert`, `sslCert`, `sslKey`, `sslPassword`, `schema`, `applicationName`, `hostRecheckTime`, `initialSize`, `minIdle`, `maxIdleTime`, `maxLifeTime`, `statementTimeout`, `fetchSize`, `lockWaitTimeout`, `timeZone`. A camel-case `sslMode=require` is refused because pgjdbc would never see it and would connect in plain text.
3. \* R2DBC names with no equivalent are refused, naming why: `backgroundEvictionInterval`, `validationDepth`, `acquireRetry`, `registerJmx`, `postAllocate`, `preRelease`, `maxCreateConnectionTime`, `maxValidationTime`, `validationQuery`, `poolName`, plus twelve Netty and R2DBC internals (`forceBinary`, `compatibilityMode`, `autodetectExtensions`, `extensions`, `loopResources`, `socket`, `sslContextBuilderCustomizer`, `sslSni`, `preferAttachedBuffers`, `maxMessageSize`, `errorResponseLogLevel`, `noticeLogLevel`).
4. \* Idle timeouts under 10 s and lifetimes under 30 s are refused, and R2DBC’s `maxLifeTime=PT0S` (evict at once) can’t be expressed.
5. \* Acquire timeouts under 250 ms are refused.
6. \* Connection and socket timeouts must be whole seconds.
7. \* The application name is set in code (from the service’s or migrator’s name), not configuration.
8. \* Propagation narrowed to `REQUIRED`, and Spring’s transaction members without users dropped (`isNewTransaction`, `isCompleted`, `isReadOnly`, the name).
9. \* A running statement cancelled inside a transaction now dooms the transaction, where today it doesn’t.

Nothing in the workspace sets any of the options in items 1 to 6. Element’s chart sets only `ssl=true&sslmode=require`, which still works.

---

## 1. The client API

> Goals: a repository reads like SQL with values bound by name, and nothing about threads, pools or cursors. Each read says what it costs. A cancellation reaches only its own statement and always returns what it held.

```kotlin
/** What both a client and a transaction can run. A transaction's operations always run in that transaction, whatever coroutine context calls them. */
@SubclassOptInRequired(SqlAccessImplementation::class)
interface SqlOperations {

    /** At most [limit] rows of [sql]: one round trip with no cursor outside a transaction, the transaction's connection inside one. More rows fail with [RowLimitExceeded] after reading at most one past the cap. */
    fun <ROW> query(sql: String, bindings: List<Pair<String, Any?>>, limit: RowLimit, parse: RowParser<ROW>): Flow<ROW>

    suspend fun update(sql: String, bindings: List<Pair<String, Any?>> = emptyList()): Long

    suspend fun updateEach(sql: String, bindings: List<List<Pair<String, Any?>>>): List<Long>
}

@SubclassOptInRequired(SqlAccessImplementation::class)
interface SqlClient : SqlOperations {

    /** Runs [action] in one transaction: committed when it returns; rolled back when it throws or is cancelled. A call inside another transaction of this client joins it; one with a different [definition] is refused. */
    suspend fun <RESULT> inTransaction(definition: TransactionDefinition = TransactionDefinition.readWrite, action: suspend SqlTransaction.() -> RESULT): RESULT

    /** Runs [action] with one connection, in autocommit, for this client's calls inside it. Inside a transaction it joins it; a transaction inside it uses the held connection, and autocommit is restored when that transaction ends. */
    suspend fun <RESULT> withConnection(action: suspend () -> RESULT): RESULT

    fun close()

    companion object
}

@SubclassOptInRequired(SqlAccessImplementation::class)
interface SqlTransaction : SqlOperations {

    /** The rows of [sql] from a server-side cursor, one fetch at a time; the next fetch starts once the collector has taken the one before. Collecting it after the transaction ended fails with [TransactionEnded]. */
    fun <ROW> stream(sql: String, bindings: List<Pair<String, Any?>>, parse: RowParser<ROW>): Flow<ROW>

    /** Rolls the whole transaction back, and fails its commit with [TransactionRolledBack]. */
    fun setRollbackOnly()

    val isRollbackOnly: Boolean
}

/** A row of a result, readable only while its parser runs; reading it afterwards fails with [RowNoLongerReadable]. */
@SubclassOptInRequired(SqlAccessImplementation::class)
interface SqlRow {

    val columnNames: List<String>
    // getValue<T>, getValueOrNull<T>, cast<T>, booleanValue as extensions
}

fun interface RowParser<out ROW> {

    fun parse(row: SqlRow): ROW
}
```

1. **Creating one:** `SqlAccessConfiguration(root).newClient(environment, applicationName, dispatcher = Dispatchers.VirtualThreads)`.
   1. `applicationName` comes from the caller’s own identity: element’s starter passes its `ServiceInfo` name (“element-example-service”, `Service.kt:51`). It becomes pgjdbc’s `ApplicationName`.
   2. `clientSettings(environment)` returns the effective typed settings, printable without secrets.
   3. HikariCP never appears in the API.
   4. Readiness (`withReadinessCheck()`, `PostgresReadinessCheck`) and `shutdown()` apply to `SqlClient` only.
2. **Bindings.**
   1. Named (`:CUSTOMER_ID`) or positional (`$1`, bound as `"$1" to value`). Mixing the two, or binding a name twice, is refused.
   2. Typed nulls (`nullOf<T>()`); a bare null is refused, as today.
   3. `SqlJson(text)` binds `jsonb`. Kotlin’s and Java’s `Instant` bind as `timestamptz`.
3. **Rows.**
   1. `getValue<T>`, `getValueOrNull<T>`, `cast<T>` and `booleanValue`.
   2. Whole numbers read at the width asked for, refusing overflow; `jsonb` reads as text; `timestamptz` reads as `Instant`.
4. **`RowLimit.of(n)`**, from 1 to `Int.MAX_VALUE - 1`.
   1. Outside a transaction, `RowLimitExceeded` always reads: `the query returned more than 100 rows; the statement may have changed data, and any change is committed`.
   2. Inside a transaction it says any change is part of the open transaction.
5. **`TransactionDefinition(isolation, access)`:** Postgres’s four isolation levels, and `READ_WRITE` or `READ_ONLY`, enforced with `SET TRANSACTION`. `readWrite` and `snapshotRead` are named.
6. **Failures callers see:**
   1. `PSQLException` for server errors, where Spring’s `DataAccessException` family appeared before; nothing in the workspace catches either.
   2. Ours, each printing as a sentence: `RowLimitExceeded`, `TransactionFailed` (the server aborted it), `TransactionRolledBack`, `TransactionEnded`, `TransactionDefinitionConflict`, `StatementCancelled`, `CommitOutcomeUnknown` (`…; it may have committed`, code-style rule 41), `RowNoLongerReadable` and `SqlClientClosed`.
7. **Convention:** both modules use `sollecitom.kotlin-shared-database-adapter-conventions`, with pgjdbc and HikariCP as `implementation` dependencies.

## 2. Settings, URL options and the data source

> Goals: each setting is declared by the module that reads it, once. Every option given is honoured, or refused by name at start-up, all problems at once.

### Who declares what, and how unknown keys are decided

| Declarer (module) | Keys under `<root>` |
|---|---|
| `SqlConnectionConfiguration` (`sql-domain`) | `connection.url`, `authentication.username`, `authentication.password` |
| `PostgresConnectionConfiguration` (`sql-postgres-connection`) | `connection.timeout` (`5s`, whole seconds; also the login timeout), and the URL’s query options |
| `SqlAccessConfiguration` (`sql-postgres-access`) | `pool.maximum.size` (derived: 10, or the initial size if larger), `pool.acquire.timeout` (`10s`, at least `250ms`), `pool.initial.size` (`10`), `pool.minimum.idle` (`0`), `pool.idle.timeout` (`30m`, at least `10s`), `pool.maximum.lifetime` (`unlimited`, or at least `30s`), `statement.timeout` (`30s`), `transaction.idle.timeout` (`off`, or a duration), `socket.timeout` (`derived`: the statement timeout rounded up to whole seconds plus 10s, or whole seconds above the statement timeout), `fetch.size` (`1000`) |

1. **Composition.** `PostgresConnectionConfiguration` holds a `SqlConnectionConfiguration`, and `SqlAccessConfiguration` holds a `PostgresConnectionConfiguration`. Each exposes its own keys.
2. **Unknown keys are decided once, by the outermost declarer,** against the union of all three sets. Inner declarers don’t check. The client therefore accepts all three sets, and the migrator, which uses `PostgresConnectionConfiguration`, accepts the first two and reports the client’s keys as unknown under its root’s policy (`UnknownKeys.Report` by default).
3. **No key is declared twice:** a test checks the union has no duplicate names.
4. **Keys keep today’s names.** HikariCP’s floors are start-up problems, never HikariCP’s silent resets (probed on 7.1.0: an idle timeout under 10 s and a lifetime under 30 s are reset to its defaults, keepalive under 30 s is turned off, and a connection timeout under 250 ms throws).
5. **Lifetime is `unlimited` or a duration**, never 0, since R2DBC’s 0 meant “at once” and HikariCP’s means “never”.

### The URL’s query options

1. **An exact allowlist.** It’s a hand-written list of the pgjdbc names we accept, matched by exact name, with every other name of `PGProperty.values()` listed as refused with its reason. A test fails when pgjdbc gains a name in neither list.
2. **Refused by name**, each saying why:
   1. Options that would break a promise of the client: `preferQueryMode`, `socketTimeout`, `loginTimeout`, `connectTimeout`, `defaultRowFetchSize`, `autosave`, `reWriteBatchedInserts`, `socketFactory`, `socketFactoryArg`, `cancelSignalTimeout`, `maxResultBuffer`, and `adaptiveFetch` with its minimum and maximum.
   2. Options that would redirect the connection while `location` shows the original host: `PGHOST`, `PGPORT`, `PGDBNAME` (reviewer-probed).
   3. `replication`.
   4. `ApplicationName`, which is set in code.
   5. Credentials: `user` and `password` in the query, and credentials in the URL’s user info, which pgjdbc misreads.
   6. A `preparedStatementCacheQueries` of `-1`, which pgjdbc reads as no cache where R2DBC read unlimited.
3. **Values are checked at start-up.**
   1. `sslmode` must be one of `disable`, `allow`, `prefer`, `require`, `verify-ca` or `verify-full`.
   2. `options` must be written as `-c name=value` pairs. A `statement_timeout` or `idle_in_transaction_session_timeout` among them is refused, naming our key.
4. **TLS defaults kept from today.**
   1. With neither `ssl` nor `sslmode`, the client pins `sslmode=disable`.
   2. With `ssl=false` and no `sslmode`, it pins `disable` too; pgjdbc alone would choose `prefer`.
   3. Element’s `ssl=true&sslmode=require` (/Users/msollecito/coding/workspace/element-service-example/content/chart/templates/deployment.yaml:42 and :52) works unchanged.
5. **R2DBC names** are refused, naming the pgjdbc name or key that replaces them (the owner’s list, items 2 and 3).
6. **Anything else** is refused in the same refusal, with the nearest accepted name suggested.
7. **The data source** is built with `PGSimpleDataSource.setURL` from the whole URL, so a multi-host URL keeps every host, then the allowed options and pinned defaults are applied.
8. **Logging** uses `SqlConnectionOptions.location`, which keeps every host and leaves out user info and query (swissknife branch `migrator-log-redaction`, cdcd831).

### Login timeout and Flyway

1. **Login timeout.** The client hands HikariCP a wrapper whose `setLoginTimeout` does nothing, so HikariCP’s own value never applies. pgjdbc’s `loginTimeout` is set per data source from `connection.timeout`, and `DriverManager`‘s JVM-wide value is never touched.
2. **The Flyway hook** is `FlywayDatabase.dataSource(connection: ResolvedConnection): DataSource`. A `ResolvedConnection` comes from `PostgresConnectionConfiguration.resolve(environment, applicationName)`, which refuses every problem at start-up, before Flyway runs.
   1. The migrator (/Users/msollecito/coding/workspace/swissknife/modules/sql/migrator/flyway/src/main/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabaseMigrator.kt) uses the hook instead of `dataSource(jdbcURI, …)`.
   2. Element’s migrator starter passes its own name as the application name.
   3. This also ends today’s failure where a URL carrying `connectTimeout=PT5S`, which the configuration accepts, makes pgjdbc refuse to connect (probed: `connectTimeout parameter value must be an integer but was: PT5S`).

## 3. How it behaves

> The defects the reviewers reproduced on the spike are fixed here, each with a test in section 5 that fails without its fix.

1. **One hand-over protocol, an atomic slot.**
   1. A blocking step that produces a resource (a connection from the pool, a statement, a cursor) runs as a task that puts the resource into a slot by compare-and-set from empty.
   2. If the caller has already marked the slot abandoned, the task closes the resource itself.
   3. A cancelled caller marks the slot abandoned and releases whatever is in it, under `NonCancellable`.
   4. Pool acquisition uses the slot too, and is never interrupted: interrupting a virtual thread during HikariCP’s `isValid` closes a healthy socket.
   5. COMMIT runs under `NonCancellable`. A commit that fails with an I/O error raises `CommitOutcomeUnknown`, saying it may have committed.
2. **A failed transaction never reports committed.** Before COMMIT the client reads `BaseConnection.getTransactionState()`. If it’s `FAILED`, it rolls back and raises `TransactionFailed`.
3. **Transactions are scoped to their client and their object.**
   1. The context element’s key is per client instance, so a second client’s calls use their own connections.
   2. A transaction’s operations always run on that transaction, whatever context calls them.
   3. A joined `inTransaction` with a different definition is refused.
4. **One mutex per connection; one ended flag per scope.**
   1. Every driver call (statement, fetch, commit, rollback) takes the connection’s mutex. A call registers for cancellation only once it holds the mutex: pgjdbc marks a statement running before its own lock (`PgStatement.startTimer`), and `cancel()` cancels whatever runs on the session.
   2. Each scope (a transaction, or `withConnection`) has an ended flag, set under the mutex by commit, rollback or the scope’s end. Every call checks it, so a coroutine that inherited the context gets `TransactionEnded`.
   3. `withConnection` joins an enclosing transaction. A transaction inside `withConnection` reuses the held connection, and autocommit is restored when it ends.
   4. An open stream doesn’t hold the mutex between fetches, so its collector may write while it reads.
5. **Cancellation inside a transaction.** The transaction is marked rollback-only only when `Statement.cancel()` was actually sent for a running statement, since that aborts the server’s transaction. Later statements then fail with `StatementCancelled`. A flow ended by `first()` or `take(n)` between fetches cancels nothing on the server and dooms nothing.
6. **Nested failures.** An exception thrown by a joined inner `inTransaction` and caught by the outer one doesn’t mark rollback-only: the outer commit commits the inner writes, as today. An explicit `setRollbackOnly()` does mark it (decision 5).
7. **Timeouts, and how long a cancelled caller waits.**
   1. Statement and idle-in-transaction timeouts are set by `connectionInitSql`.
   2. The socket timeout is pgjdbc’s `socketTimeout`, in whole seconds, above the statement timeout.
   3. A caller cancelled during a statement waits until the statement returns. That’s about a round trip on a healthy server, and up to the socket timeout on an unreachable one: 40 s with the defaults.
   4. SQL that raises `statement_timeout` itself is outside this promise, and the README says so.
8. **Pool warm-up model, matching r2dbc-pool’s.**
   1. The pool opens nothing at start. On first use it opens `pool.initial.size` connections in the background.
   2. Idle connections beyond `pool.minimum.idle` close after `pool.idle.timeout`.
   3. After that the pool opens connections on demand, one per waiting caller, and doesn’t warm up again.
   4. Section 8 checks this model against today’s stack before the code is written.
9. **Closed means closed:** `SqlClientClosed` before any dispatch.
10. **The parser reuses pgjdbc’s lexer** (`Parser.parseSingleQuotes`, `parseDoubleQuotes`, `parseDollarQuotes`, `parseLineComment`, `parseBlockComment`) for quoted text, identifiers, dollar quotes and nested comments.
    1. A colon is a slice only inside a subscript that follows an expression (`arr[lo:hi]`).
    2. `ARRAY[:a, :b]` keeps its parameters.
    3. `a$b$c` is an identifier, and `::` is a cast.
11. **The bounded read:** autocommit on outside a transaction, `maxRows = n + 1`, no fetch size. It reads and parses on the virtual thread, returns the connection through the slot, then emits.
12. **The streamed read:** the transaction’s connection and `fetch.size`; one fetch per call, emitted in the collector’s context.

## 4. Audit: what’s removed or changed

> Goal: nothing lost silently. Each row is kept, strictly better and flagged, a trade-off and flagged, or on the owner’s list.

### Defaults and behaviour

| What | Today (R2DBC) | After | Verdict |
|---|---|---|---|
| TLS with neither `ssl` nor `sslmode`, or `ssl=false` alone | `disable` | `sslmode=disable`, pinned | Kept |
| Application name | `r2dbc-postgresql` | The service’s or migrator’s name | Owner’s list, item 7: operators see which service holds a session; set in code |
| Prepared-statement cache | Unlimited | 256 queries and 5 MiB per connection (pgjdbc’s) | Trade-off, flagged. It bounds memory under SQL that inlines values (`LIMIT n`), at the cost of re-preparing statements beyond the 256th |
| Pool warm-up, idle eviction, lifetime | Initial 10 on first use; 30 min; none | The same (section 3, item 8) | Kept, and checked against today in section 8 |
| HikariCP keepalive | None | Off | Kept |
| Checking a connection before lending it | Local check | A round trip for a connection idle over 0.5 s (HikariCP can’t turn this off per pool) | Trade-off, flagged. The spike’s load kept connections busy, so its numbers say little about this cost |
| Acquire timeout | Twice the configured value (r2dbc-pool’s hidden `acquireRetry` of 1, measured) | The configured value, as /Users/msollecito/coding/workspace/swissknife/modules/sql/domain/README.md:7 promises | Strictly better, flagged |
| Statement timeout | None | `30s` | The owner required it |
| A transaction inside `withConnection` | Takes a second connection | Reuses the held one | Strictly better, flagged: no two-connection deadlock on a full pool |
| A running statement cancelled in a transaction | The transaction continues | It’s doomed: rollback-only, later statements fail | Owner’s list, item 9. It matches what the server has already done |
| Explicit nested `setRollbackOnly()` | Ignored; rows commit | Whole transaction rolls back, commit fails | Strictly better, flagged (decision 5) |
| Nested exception caught by the outer call | Inner writes commit | The same | Kept, pinned by a test |
| A commit failing with an I/O error | A data-access error | `CommitOutcomeUnknown`, saying it may have committed | Strictly better |

### Code API

| Today | After | Verdict |
|---|---|---|
| `newClient(environment, customize)`, `newClientOptions` | `newClient(environment, applicationName, dispatcher)`, `clientSettings(environment)` | Kept through typed settings. The customiser’s only user is swissknife’s own test |
| `createR2dbcClient`, `createPooledR2dbcClient` | `PostgresDockerContainer.newSqlClient()` in the container test kit, closed by its owner, one per test class | Kept |
| `WithSqlConnectivity`, `String.execute` | `query`, `update`, `updateEach` on `SqlOperations` | Kept |
| `inTransaction(TransactionDefinition)` with `ReactiveTransaction`, returning `T?` | `inTransaction(definition) { … }` with `SqlTransaction`, returning `RESULT` | Kept: rollback-only stays. Propagation and timeout as decisions 1 and 4. `isNewTransaction`, `isCompleted`, `isReadOnly` and the name have no users: owner’s list, item 8 |
| `Flow.transactional` (no users) | `inTransaction { stream(…).collect { … } }` | Kept, in direct form |
| `withConnection`, `returnWithConnection` | `withConnection` | Kept |
| `$n` statements and the binding helpers | `$n` and named bindings | Kept |
| `TypedNull`, `nullOf<T>()`, bare null refused | Same | Kept. Typed nulls into `jsonb`, `uuid` and `timestamptz` are pinned against today (section 8) |
| `RowParser` over `Readable`, the getters, `debugPrintRowContent` | Same names over `SqlRow` | Kept. A row read after `parse` returns now fails by name, where R2DBC’s `Readable` failed unpredictably |
| `awaitSingleOrNull()` (throws on more rows) and `flow().singleOrNull()` (null on more rows) in element’s three standalone reads | Bounded read capped at 1, then `singleOrNull()` | The first is kept. The second is strictly better, flagged: a second row fails instead of reading as none |
| `newTransactionManager`, `newTransactionalOperator`, `asConnectionFactoryOptions`, `pooled`, `ConnectionAccessor.withConnection` | Gone | Strictly better: they expose libraries no longer present, and their capabilities are kept above |
| `SqlConnectionOptions.r2dbcURI`; internal R2DBC enum codecs | Gone | No user |
| Spring’s exception family | `PSQLException` and our named failures | Nothing catches either |

## 5. Tests

> The spike’s tests and today’s client tests are the starting specification. Where behaviour changes on purpose, the expectation flips. No test reaches into internals: sessions are counted on the server through `pg_stat_activity`, filtered by the test client’s application name. A test marked “mutation” is run once against code with its mechanism removed, to show it fails then.

| Property | Test | Mutation |
|---|---|---|
| A cancelled caller leaks nothing | Deterministic cases through the public API: a slow parser holds the first fetch while the caller is cancelled, and a slow collector holds a stream. Plus a stress test that cancels thousands of operations after random delays, then counts leftover and idle-in-transaction sessions on the server, which must be 0 | Spike code: a session stays idle in transaction |
| Cancellation during COMMIT | Toxiproxy delays the COMMIT; cancelling then still commits (or reports `CommitOutcomeUnknown` on a cut connection) and leaves no session | |
| A failed transaction never reports committed | `runCatching` around a failing insert inside `inTransaction` fails with `TransactionFailed`, and no rows exist | Spike code: success with 0 rows |
| Transactions belong to their client and object | Two clients: the second’s write commits even when the first’s transaction rolls back. A `SqlTransaction` used from another coroutine’s context still writes in its own transaction | Shared key: it rolls back |
| Joined definitions must agree | A joined `inTransaction(snapshotRead)` inside a read-write one is refused | |
| Cancellation reaches only its own statement | B runs `pg_sleep(2)` in a transaction, A queues on the same transaction, A is cancelled, and B completes | Registration before the mutex: B is cancelled |
| `first()` and `take(n)` don’t doom a transaction | `tx.stream(…).first()`, then a write and a commit that succeed | Rollback-only on any cancellation: commit fails |
| A cancelled running statement dooms it | The next statement fails with `StatementCancelled`, and the transaction rolls back | |
| Nested failures | A caught inner exception commits the inner writes (today’s behaviour); an inner `setRollbackOnly()` rolls everything back and fails the commit | |
| `withConnection` | Nested in and around `inTransaction`; a sibling write during an inner transaction waits for the mutex and keeps autocommit after it; a coroutine using an ended scope gets `TransactionEnded` | |
| Pool acquisition isn’t interrupted | Toxiproxy adds latency to `isValid` on a connection idle over 0.5 s; cancelling during it leaves that connection’s session open | Interrupt: the session closes |
| Calls after close | `SqlClientClosed` before dispatch | |
| Bounded read is one round trip | Through Toxiproxy with 100 ms latency, on a connection busy less than 0.5 s earlier (no validation round trip): a bounded read takes one round trip’s time, a stream in a transaction more | Cursor path: two round trips |
| At most one row past the cap | `nextval` over a million rows, cap 10: the sequence stands at 11 | Unbounded: a million |
| Writes over the cap | A CTE that inserts and returns 11 rows, cap 10: fails saying the statement may have changed data and any change is committed; the 11 rows exist | |
| `SqlRow` after `parse` | `parse = { it }`, then reading the row fails with `RowNoLongerReadable` | |
| Streams: memory and backpressure | In `sql/postgres/access/test/performance`, its own source set and task: 400 MB through a 256 MiB heap stays flat; at most three fetches produced while the collector pauses (spike) | No cursor: out of memory; all rows produced |
| Cancellation reaches the server | `pg_sleep(30)` cancelled in a bounded read, a stream, an update and a batch: under 2 s, gone from `pg_stat_activity` (spike) | No `Statement.cancel()`: 20 s timeout |
| Settings | Statement timeout (57014 within bound); idle-in-transaction timeout (a stalled stream fails, its session ends); socket timeout (a container paused mid-query fails within bound); fetch size; pool settings and each floor refused; whole seconds enforced; no key declared twice | |
| Login timeout | Toxiproxy delays the login beyond the acquire timeout, and connections still open; `DriverManager.getLoginTimeout()` stays 0 after creating a client | HikariCP’s value applied: logins fail |
| Pool warm-up | First use warms to the initial size; after idle eviction (a 10 s idle timeout) the pool shrinks and opens on demand, matching today’s behaviour as recorded in section 8 | |
| URL options | Every `PGProperty` name classified (fails on an unclassified one); each refused name refused; `sslMode=require` refused naming `sslmode`; `ssl=false` connects without TLS (`pg_stat_ssl`); `ssl=true&sslmode=require` connects with TLS; bad `sslmode` and `options` values refused; `-c statement_timeout` in `options` refused naming our key; a two-host URL connects; unknown names in one refusal with suggestions | Allowlist bypassed: the classification test fails |
| Flyway | A bad option refuses start-up before Flyway runs; `connection.timeout` reaches the migrator’s data source; the client’s keys are reported as unknown by the migrator | |
| Parser | Differential against `Parser.parseJdbcSql`: nested comments, `$$…$$`, `$tag$…$tag$`, `E'…\'…'`, `a$b$c`, `arr[lo:hi]`, `ARRAY[:a, :b]`, `::`, `?`; duplicate and mixed bindings refused | |
| Values | Typed nulls into `jsonb`, `uuid` and `timestamptz`; `int4` as `Long`; `jsonb` as text; `Instant` both ways | |
| Readiness and ported client tests | Today’s `PostgresClientAndCheckTests` and `PostgresReadinessCheckTests`, ported. Doubled acquire waits flip to exact; the customiser test becomes typed settings | |
| Real users | Element’s two repository specifications on the JDBC repositories | |

## 6. The rollout

> Six changes, each small, single-purpose, green on every main and landing with its docs. No two-stack middle state.

1. **element-service: drop the migrator’s unused dependency** (/Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/domain/build.gradle.kts:8). The jar count is re-measured on current main.
2. **modulith-example: drop the three unused `sql-postgres-utils` dependencies:**
   1. /Users/msollecito/coding/workspace/modulith-example/content/service/test/specification/build.gradle.kts:14;
   2. /Users/msollecito/coding/workspace/modulith-example/content/modules/deposit-event-endpoint/module/test/specification/build.gradle.kts:15;
   3. /Users/msollecito/coding/workspace/modulith-example/content/modules/payment-command-endpoint/module/test/specification/build.gradle.kts:17;

   and the catalog entry at /Users/msollecito/coding/workspace/modulith-example/gradle/libs.versions.toml:36.
3. **gradle-plugins: both role rules** (round-3 decision 15), with tests, in /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/architecture/ArchitectureConventions.kt. Published.
4. **swissknife: take that plugin, then `sql-postgres-connection`.**
   1. The allowlist and its classification test, the value checks, the pinned defaults, the login-timeout wrapper, `ResolvedConnection`, and the Flyway hook with the migrator on it.
   2. It reads `connection.timeout` through `sql-domain`‘s existing key, so no key moves yet.
   3. One reviewer.
5. **swissknife: `sql-postgres-access`, and the R2DBC modules deleted, in one release.**
   1. The client and its settings, with `connection.timeout` moved into `PostgresConnectionConfiguration`.
   2. `selectPage` on `SqlClient`, the container test kit’s client, and the performance-test module.
   3. Deleted: `sql-reactive-utils`, `sql-postgres-utils`, `r2dbcURI`, and the catalog entries at /Users/msollecito/coding/workspace/swissknife/gradle/libs.versions.toml:30-33 and :94-97.
   4. Consumers pin versions, so nothing breaks until they move.
   5. Two reviewers, since it’s concurrency. If it’s too large, the client lands in one commit series and the deletion in a follow-up commit of the same release.
6. **element-service: move everything in one change.**
   1. Both repositories:
      1. /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres, including `build.gradle.kts:9`, `:14` and `:25`. The spike’s port is /Users/msollecito/coding/workspace-worktrees/element-service-example-jdbc-spike/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/JdbcPostgresCompliancePlansRepository.kt.
      2. /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres, including `build.gradle.kts:9`, `:14` and `:27` and `src/test/kotlin/PostgresCompliancePlanOutputsRepositoryTests.kt:5` and `:19`. Its three standalone reads are capped at 1.
   2. The modules: `CompliancePlansViewer.kt:7`, `:33`, `:57` and `:93`, and `CompliancePlanOutputsManager.kt:4`, `:36`, `:64` and `:100`, with each `build.gradle.kts:18`.
   3. The test specifications: `CompliancePlansViewerModuleTestSpecification.kt:34` and `:171`; the `build.gradle.kts:13` of three module test specifications; the service test specification’s `build.gradle.kts:15`.
   4. The starter: `Service.kt:32-34`, `:57` and `:87`, and `build.gradle.kts:28`.
   5. Configuration: /Users/msollecito/coding/workspace/element-service-example/content/configuration/src/main/kotlin/sollecitom/services/example/configuration/ServiceProperties.kt:14 (`SqlAccessConfiguration` for the service, `PostgresConnectionConfiguration` for the migrator) and its /Users/msollecito/coding/workspace/element-service-example/content/configuration/build.gradle.kts.
   6. The migrator starter: /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/starter/src/main/kotlin/sollecitom/services/example/database/postgres/migrator/starter/Starter.kt and its `build.gradle.kts`.
   7. The catalog: /Users/msollecito/coding/workspace/element-service-example/gradle/libs.versions.toml:39 and :45; line :41, the pagination utils, stays.
   8. IMPROVEMENTS.md.

**Interactions.** Change A has landed, so the catalog entry to delete is `spring-r2dbc`, and its `catchingFailures` doesn’t conflict, since the client catches only `SQLException` and `CancellationException`. The log redaction (`location`) lands before change 4.

## 7. Risks, each with its fix

1. **Resource leaks on cancellation:** the one-slot hand-over, with deterministic and stress tests.
2. **A slow collector holds a connection and a transaction:** streams exist only on transactions, and `transaction.idle.timeout` ends a stalled one. It defaults to `off`, today’s behaviour, and the README recommends it for services that stream to slow consumers.
3. **Concurrent statements and cancellation crossing statements:** one mutex per connection, with cancellation registered under it.
4. **An unreachable server:** the derived socket timeout, and a stated bound on how long a cancelled caller waits.
5. **A new pgjdbc option slipping through:** the exact allowlist and its classification test.
6. **Lexing mistakes:** pgjdbc’s lexer, and a differential test.
7. **The architecture check weakening once the SQL libraries stop leaking:** the two role rules.
8. **Owned code, about 800 lines with the fixes:** a test that fails without each subtle part, and two reviewers on the client change.

## 8. Settled by scratch experiments on today’s stack, inside change 4

1. Typed nulls into `jsonb`, `uuid` and `timestamptz`.
2. A commit after a failed statement failing.
3. r2dbc-pool’s shrink and re-warm after idle eviction, which the warm-up test pins.
4. What `ssl=true` alone selects in each driver.

Measurements on small machines and with TLS remain open from the spike.
