# Switching the SQL stack to JDBC on virtual threads: implementation design

> Last updated 29 December 2026, 01:34 GMT. Second revision, after two independent reviews; for their confirmation before any code is written. It builds on the spike (/Users/msollecito/coding/workspace/analysis/jdbc-spike.md) and the owner’s approval: pgjdbc with HikariCP on virtual threads, plus a bounded read for small reads outside a transaction. It’s designed against current main: swissknife 3fab136 (Flyway and change A landed) and element-service edfef00 (on Flyway).

## What changes, and what stays

1. **Two new swissknife modules replace `sql-reactive-utils` and `sql-postgres-utils`:**
   1. `sql-postgres-connection` turns connection options into a pgjdbc data source. It holds the allowlist of URL options and today’s pinned defaults, and both the client and the Flyway migrator use it.
   2. `sql-postgres-access` is the coroutine client. Its **bounded read** works anywhere, takes a cap the caller states, and is one round trip outside a transaction. Its **streamed read** comes from a server-side cursor and can only start inside a transaction. Transactions bind one connection to the coroutines inside them, and every statement runs under a configured statement timeout.
2. **Nothing a user can do today is lost silently.** Each capability is kept, or is strictly better and flagged, or is put to the owner. Every URL option is still settable, in pgjdbc’s documented names or as a typed setting, and anything else is refused at start-up, by name, in one refusal. Today’s defaults are pinned unless a change is strictly better (section 4).
3. **Correctness comes first.** The reviews reproduced three defects on the spike: a cancelled caller leaks a connection, a failed transaction reports itself committed, and a second client joins the first client’s transaction. Each has a fix and a test that fails without it (section 3).
4. **About seven small changes** (section 6). Each leaves every main green and lands with its own docs.

**Decisions** (the coordinator’s, recorded here with their reasoning):

1. **Propagation: only `REQUIRED`** (a nested call joins).
   1. `NEVER`, `NOT_SUPPORTED`, and `SUPPORTS` without an outer transaction would hand the caller an `SqlTransaction` with no transaction behind it.
   2. `REQUIRES_NEW` and `NOT_SUPPORTED` hold two pooled connections per caller, which deadlocks a saturated pool.
   3. Nothing in the workspace uses any of them.

   Removing behaviour that’s unreachable and dangerous is strictly better under the owner’s rule; it’s flagged for the owner. `NESTED`, through savepoints, is the one future addition with a real use: undoing part of a transaction.
2. **URL options in pgjdbc’s documented names, with no hand-written translation layer.**
   1. An explicit allowlist of pgjdbc’s names.
   2. A refusal by name for options that would break the client’s promises.
   3. R2DBC-only names refused with their equivalent named.
   4. Anything else refused in one start-up refusal, with the nearest known name suggested.

   It keeps every capability, loses nothing silently, and drops the roughly 45 mapped names and the custom socket factory of the first revision.
3. **Defaults pinned** unless a change is strictly better, each change flagged (section 4).
4. **No transaction timeout.**
   1. Today’s `TransactionDefinition` timeout is a no-op: Spring 7.1.1 passes it as a lock-wait attribute, and r2dbc-postgresql 1.1.4 ignores it. A no-op carries no capability to keep.
   2. Read-only is enforced today (`BEGIN … READ ONLY`), so it stays enforced.
5. **Rollback-only from a nested call rolls the whole transaction back and fails the commit loudly.** Today an inner joined call’s `setRollbackOnly()` is ignored and its rows commit. That’s strictly better, and flagged.
6. **Each module declares only what it reads.** pgjdbc and HikariCP names stay out of `sql-domain`. pgjdbc option handling lives in `sql-postgres-connection`, used by the client and by the Flyway migrator through a hook on `FlywayDatabase`. The client’s own settings are declared by `sql-postgres-access`, so the migrator doesn’t accept settings it ignores; it reports them as unknown keys under its root.

**Decisions this design takes:**

1. **Module names.** `sql-postgres-access` (package `sollecitom.libs.swissknife.sql.postgres.access`) and `sql-postgres-connection`. `client` is already a folder name in `modules/nats`, and code-style rule 19 wants one folder name per thing.
2. **The connection timeout must be whole seconds.** pgjdbc counts it in whole seconds, and a millisecond value is refused at start-up with a named problem saying so. Keeping the precision would need the custom socket factory decision 2 drops. No configuration in the workspace sets a sub-second value, and the default is `5s`.
3. **A sub-250 ms acquire timeout is kept, not refused.** HikariCP refuses a connection timeout under 250 ms, so the client gives HikariCP at least 250 ms and enforces the configured value around its own wait. Today’s accepted range, 1 ms upwards, stays.
4. **The client takes its dispatcher as a parameter.** kotlinx-coroutines 1.11.0 has no `Dispatchers.VirtualThreads` (checked in the jar), so swissknife’s `kotlin-extensions` adds one process-wide virtual-thread dispatcher. It owns no platform threads and is never closed.
5. **HikariCP gets a pgjdbc `PGSimpleDataSource`** built by `sql-postgres-connection`, not a JDBC URL. HikariCP then sets the login timeout on that data source, not JVM-wide through `DriverManager`, and the migrator gets the same data source.
6. **The architecture check gains a role-based rule** instead of classifying HikariCP. Once pgjdbc and HikariCP are implementation-only, neither is on a consumer’s compile classpath, so classifying HikariCP as SQL would catch nothing. Today the check flags an HTTP adapter depending on the SQL utilities only because R2DBC and Spring leak onto its classpath, and after the switch it would stop. Published modules carry their role (`"sollecitom.architecture.role": "SHARED_DATABASE_ADAPTER"`, verified in the published metadata), so “an HTTP adapter depends on a database adapter” keeps the check as strong as today.
7. **A principle, proposed for /Users/msollecito/coding/workspace/programming-principles/code-style.md:** a blocking call never returns a resource across a cancellable resume. It stores the resource in its owner before returning, and the owner’s `finally` releases it.

**For the owner:**

1. \* **R2DBC options with no equivalent:** `backgroundEvictionInterval`, `validationDepth`, `acquireRetry`, `registerJmx`, `postAllocate`, `preRelease`, `forceBinary`, `compatibilityMode`, `autodetectExtensions`, `extensions`, `loopResources`, `socket`, `sslContextBuilderCustomizer`, `sslSni`, `preferAttachedBuffers`, `maxMessageSize`, `errorResponseLogLevel` and `noticeLogLevel`. Each is refused by name with the reason. Nothing in the workspace sets any. Keeping them would mean writing behaviour no one uses, and I’d suggest letting them go.
2. \* **Propagation narrowed to `REQUIRED`** (decision 1): strictly better by the coordinator’s reasoning, flagged as the owner asked.
3. \* **The connection timeout must be whole seconds** (my decision 2): stricter than today, with no user affected.

---

## 1. The client API

> Goals: a repository reads like SQL with values bound by name, and nothing about threads, pools or cursors. Each read says what it costs: a capped read is one round trip, a stream needs a transaction. Cancelling a caller reaches only its own statement and always returns what it held.

```kotlin
@SubclassOptInRequired(SqlAccessImplementation::class)
interface SqlClient {

    /** At most [limit] rows of [sql]: one round trip, no cursor, outside a transaction; on the transaction's connection inside one. More rows fail with [RowLimitExceeded], having read at most one past the cap. */
    fun <ROW> query(sql: String, bindings: List<Pair<String, Any?>>, limit: RowLimit, parse: RowParser<ROW>): Flow<ROW>

    suspend fun update(sql: String, bindings: List<Pair<String, Any?>> = emptyList()): Long

    suspend fun updateEach(sql: String, bindings: List<List<Pair<String, Any?>>>): List<Long>

    /** Runs [action] in one transaction, committed when it returns; rolled back when it throws, is cancelled, or is marked rollback-only (then the commit fails). A call inside another transaction of this client joins it. */
    suspend fun <RESULT> inTransaction(definition: TransactionDefinition = TransactionDefinition.readWrite, action: suspend SqlTransaction.() -> RESULT): RESULT

    /** Runs [action] on one connection, in autocommit, for every call of this client inside it. Inside a transaction it joins it, and a transaction started inside it uses the held connection. */
    suspend fun <RESULT> withConnection(action: suspend () -> RESULT): RESULT

    companion object
}

@SubclassOptInRequired(SqlAccessImplementation::class)
interface SqlTransaction : SqlClient {

    /** The rows of [sql] from a server-side cursor, one fetch at a time; the next fetch starts once the collector has taken the one before. Collecting it after the transaction ended fails with [TransactionEnded]. */
    fun <ROW> stream(sql: String, bindings: List<Pair<String, Any?>>, parse: RowParser<ROW>): Flow<ROW>

    fun setRollbackOnly()

    val isRollbackOnly: Boolean
}

/** A row of a result: read-only, valid only while its parser runs. */
interface SqlRow {

    val columnNames: List<String>
    // getValue<T>(column), getValueOrNull<T>(column), cast<T>(column), booleanValue(column), as extensions
}

fun interface RowParser<out ROW> {

    fun parse(row: SqlRow): ROW
}
```

1. **Creating one:** `SqlAccessConfiguration(root).newClient(environment, applicationName, dispatcher = Dispatchers.VirtualThreads)`.
   1. `applicationName` is the service’s name. It becomes pgjdbc’s `ApplicationName` and the pool’s name, so the server’s session list shows which service holds each connection.
   2. `clientSettings(environment)` returns the typed, effective settings, printable without secrets. It’s the inspection `newClientOptions` gives today.
   3. HikariCP never appears in the API: no customiser and no `HikariConfig`. The only user of today’s customiser is swissknife’s own test, and typed settings cover what it set.
2. **Bindings.**
   1. Parameters are named (`:CUSTOMER_ID`) or positional in Postgres’s form (`$1`, bound as `"$1" to value`). Mixing the two in one statement is refused, as is a binding name given twice.
   2. A null must be typed (`nullOf<Int>()`), and a bare null is refused naming the parameter, as today.
   3. `SqlJson(text)` binds `jsonb`. Kotlin’s `Instant` and Java’s bind as `timestamptz`, converted to the `OffsetDateTime` pgjdbc accepts, since pgjdbc has no `Instant` setter (r2dbc-postgresql had codecs).
   4. `vararg` overloads sit beside the list forms.
3. **Rows.** `getValue<T>`, `getValueOrNull<T>`, `cast<T>` and `booleanValue` keep today’s names.
   1. A whole number reads at the width asked for, refusing overflow.
   2. `jsonb` reads as text.
   3. `timestamptz` reads as `Instant`.

   These are conversions R2DBC made that pgjdbc’s `getObject(column, type)` refuses.
4. **`RowLimit.of(n)`** refuses `n` below 1 or above `Int.MAX_VALUE - 1`. `RowLimitExceeded` prints as `the query returned more than 100 rows`, without the SQL, which may hold values. For a statement that writes (`INSERT … RETURNING`), it adds that the statement ran, and outside a transaction committed.
5. **`TransactionDefinition(isolation, access)`.** Postgres’s four isolation levels, and `READ_WRITE` or `READ_ONLY`, enforced with `SET TRANSACTION`. `readWrite` and `snapshotRead` are named.
6. **Failures callers see:** `PSQLException` for server errors, where Spring’s `DataAccessException` family appeared before; nothing in the workspace catches those. Our own failures are `RowLimitExceeded`, `TransactionFailed` (the server aborted it), `TransactionRolledBack` (marked rollback-only), `TransactionEnded`, `StatementCancelled` and `SqlClientClosed`, each printing as a sentence.
7. **Readiness and shutdown:** `client.withReadinessCheck()` with `PostgresReadinessCheck(client, name)` and today’s failure wording; `shutdown()` in a `ShutdownScope`.
8. **Convention:** both modules use `sollecitom.kotlin-shared-database-adapter-conventions`. pgjdbc and HikariCP are `implementation` dependencies.

## 2. Settings, URL options and the data source

> Goals: each setting is declared by the module that reads it, with its default and meaning. Every option a user gives is honoured, or refused by name at start-up; none is silently ignored.

### Who declares what

| Module | Settings (under `<root>`) |
|---|---|
| `sql-domain` (unchanged) | `connection.url`, `authentication.username`, `authentication.password` |
| `sql-postgres-connection` | `connection.timeout` (`5s`, whole seconds), and the URL’s query options |
| `sql-postgres-access` | `pool.maximum.size` (derived: 10, or the initial size if larger), `pool.acquire.timeout` (`10s`, 1 ms upwards), `pool.initial.size` (`10`, warmed up after first use), `pool.minimum.idle` (`0`), `pool.idle.timeout` (`30m`, at least `10s`), `pool.maximum.lifetime` (`unlimited`, or at least `30s`), `statement.timeout` (`30s`), `transaction.idle.timeout` (`off`, or a duration), `socket.timeout` (`derived`: the statement timeout plus 10s in whole seconds, or a duration above the statement timeout), `fetch.size` (`1000`) |

1. **Keys keep today’s names**, so moving their declaration changes nothing a user writes.
2. **HikariCP’s floors become named start-up problems.** HikariCP silently resets an `idleTimeout` under 10 s and a `maxLifetime` under 30 s to its defaults, turns keepalive off under 30 s, and throws on a connection timeout under 250 ms (each probed on HikariCP 7.1.0).
3. **`unlimited` is a case, not a zero.** R2DBC’s `maxLifeTime=PT0S` meant “evict at once”, where HikariCP’s 0 means “never”, so a magic number would mislead.
4. **The URL forms of `connectTimeout`, `maxSize` and `maxAcquireTime`**, the three settings the URL carries today, are refused naming their keys. A setting has one source, the capability is kept through the keys, and the refusal says where it moved.

### The URL’s query options

1. **Allowed:** pgjdbc’s documented names (pgjdbc 42.7.15 declares 92 properties), minus those refused below. Each reaches the driver as written. `ssl=true&sslmode=require`, which element’s chart sets (/Users/msollecito/coding/workspace/element-service-example/content/chart/templates/deployment.yaml:42 and :52), works unchanged.
2. **Refused by name, because they’d break a promise of the client:**
   1. `preferQueryMode` (cursor and cancellation behaviour).
   2. `socketTimeout`, `loginTimeout`, `connectTimeout`, `defaultRowFetchSize` (the client’s own settings set them).
   3. `autosave` (changes transaction failure semantics).
   4. `reWriteBatchedInserts` (breaks per-row update counts).
   5. `socketFactory`, `socketFactoryArg`.
   6. `ApplicationName` (derived from the service).
   7. `user`, `password` (credentials have their own settings).
   8. `preparedStatementCacheQueries=-1`, which pgjdbc reads as no cache where R2DBC read unlimited.
3. **R2DBC-only names are refused, naming their equivalent:** `sslMode` and `sslmode` work as is, since the lower-case name is pgjdbc’s; `sslRootCert` becomes `sslrootcert`, `schema` becomes `currentSchema`, and `maxSize` becomes `<root>.pool.maximum.size`. Owner item 1 lists the names with no equivalent.
4. **Anything else is refused** in the same refusal, with the nearest known name suggested.
5. **Credentials in the URL’s user info** (`postgresql://user:pass@host/db`) are refused, because pgjdbc misreads them. Anything that logs uses `SqlConnectionOptions.location`, which leaves out the query and user info (branch `migrator-log-redaction`).

### Flyway

`FlywayDatabase` gains `fun dataSource(connectionOptions: SqlConnectionOptions): DataSource`, and the migrator uses it in place of `dataSource(jdbcURI, …)` (/Users/msollecito/coding/workspace/swissknife/modules/sql/migrator/flyway/src/main/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabaseMigrator.kt). `FlywayDatabase.postgres` builds its data source with `sql-postgres-connection`. That’s strictly better than today, where any URL carrying `connectTimeout=PT5S`, which the configuration accepts, makes the migrator fail: pgjdbc 42.7.15 says `connectTimeout parameter value must be an integer but was: PT5S` (probed).

## 3. How it behaves, and the correctness fixes

> Each fix below has a test that fails without it (section 5). The first three were reproduced by the reviewers on the spike.

1. **A cancelled caller never leaks.** `withContext` discards a finished block’s result when the caller has been cancelled meanwhile, which is how the spike leaked a connection and an idle-in-transaction session, never recovered.
   1. Every blocking step stores what it acquires (a connection, a statement, a cursor) in its owner before returning.
   2. The owner’s `finally`, under `NonCancellable`, releases it.
   3. COMMIT itself runs under `NonCancellable`, so a cancellation never leaves a commit half-reported.
   4. Tests force a cancellation at each hand-over point.
2. **A failed transaction never reports committed.** Before COMMIT, the client reads `BaseConnection.getTransactionState()`. If it’s `FAILED`, it rolls back and throws `TransactionFailed`. The spike’s `runCatching` around a failed insert reported success with 0 rows; today’s stack fails, and a scratch experiment on both pins it.
3. **Transactions are scoped to their client.** The context element’s key is per client instance, so a second client’s calls inside the first client’s transaction use their own connections.
4. **One mutex per connection scope** (a transaction, or `withConnection`), taken by every driver call: statement, fetch, commit and rollback.
   1. Its purpose is that a cancellation reaches only its own statement. pgjdbc marks a statement running before taking its own lock (`PgStatement.startTimer`), and `cancel()` cancels whatever runs on the session. So a call registers for cancellation only once it holds the mutex.
   2. Commit and rollback set an ended flag under the same mutex, and every call checks it. A coroutine that inherited the context then can’t touch a returned connection; it gets `TransactionEnded`.
   3. An open stream doesn’t hold the mutex between fetches, so its collector may write while it reads, which pgjdbc allows.
5. **Cancellation inside a transaction.** `Statement.cancel()` aborts the server’s transaction (where R2DBC just discarded the result), so the client marks the transaction rollback-only. Later statements in it fail with `StatementCancelled` instead of a confusing server error.
6. **Pool acquisition is never interrupted.** Interrupting a virtual thread during HikariCP’s `isValid` closes a healthy socket. The client acquires in a task the caller abandons when cancelled or when its acquire timeout passes, and the task returns any connection that arrives after its caller has gone.
7. **Timeouts and how long a cancelled caller waits.**
   1. The statement and idle-in-transaction timeouts are set by `connectionInitSql`, per physical connection.
   2. The socket timeout is pgjdbc’s `socketTimeout`, derived above the statement timeout, so a healthy server always answers first.
   3. The login timeout is set on each client’s data source.
   4. A caller cancelled during a statement waits until that statement returns: on a healthy server, about one round trip for the cancel request; on an unreachable one, up to the socket timeout, 40 s with the defaults.
   5. SQL that raises `statement_timeout` itself is outside this promise, and the README says so.
8. **Closed means closed.** Calls on a closed client fail with `SqlClientClosed` before any dispatch, instead of ending as silent cancellations.
9. **The parser reuses pgjdbc’s own lexer** (`Parser.parseSingleQuotes`, `parseDoubleQuotes`, `parseDollarQuotes`, `parseLineComment`, `parseBlockComment`, all public in 42.7.15) to skip quoted text, quoted identifiers, dollar quotes and nested comments. It’s also checked differentially against `Parser.parseJdbcSql`.
   1. `a$b$c` stays an identifier, and `::` stays a cast.
   2. Inside array subscripts (`arr[lo:hi]`) a colon is a slice, never a parameter; bind a subscript with `$n`.
10. **The bounded read** runs with autocommit on, `maxRows = n + 1` and no fetch size. It reads and parses on the virtual thread, returns the connection, then emits. Memory holds at most `n + 1` rows.
11. **The streamed read** uses the transaction’s connection and `<root>.fetch.size`: one fetch per call, emitted in the collector’s context.

## 4. Audit: what’s removed or changed

> Goal: nothing lost silently. Every row is kept, strictly better and flagged, or put to the owner.

### Defaults

| Default | Today (R2DBC) | After | Verdict |
|---|---|---|---|
| TLS when the URL sets neither `ssl` nor `sslmode` | `disable` | `sslmode=disable`, pinned (pgjdbc’s own default is `prefer`) | Kept. `prefer` would try TLS without verifying the server, so it isn’t strictly better |
| Application name | `r2dbc-postgresql` | The service’s name | Strictly better, flagged: operators see which service holds a session. Nothing reads the old value |
| Prepared-statement cache | Unlimited (`-1`) | pgjdbc’s 256 queries and 5 MiB per connection | Strictly better, flagged. Our SQL inlines values such as `LIMIT n`, so an unlimited cache grows without bound |
| Pool warm-up | 10 connections opened on first use (`initialSize`) | The same, as `pool.initial.size` | Kept |
| Idle eviction, maximum lifetime | 30 minutes; none | The same | Kept |
| HikariCP keepalive | None | Off (HikariCP 7 would ping idle connections every 2 minutes) | Kept |
| Validation when lending a connection | Local check only | HikariCP checks a connection idle for over 0.5 s with a round trip, which it can’t turn off per pool | Flagged. Dead connections fail the check instead of the caller’s query; the spike’s numbers include the cost |
| Acquire timeout | Callers wait twice the configured value (r2dbc-pool’s hidden `acquireRetry` of 1, measured) | The configured value, as /Users/msollecito/coding/workspace/swissknife/modules/sql/domain/README.md:7 promises | Strictly better, flagged |
| Statement timeout | None | `30s` | The owner required it |
| TCP keepalive | Off | Off (pgjdbc’s default) | Kept |

### Code API

| Today | After | Verdict |
|---|---|---|
| `newClient(environment, customize)`, `newClientOptions` | `newClient(environment, applicationName, dispatcher)`, `clientSettings(environment)` | Kept through typed settings. The customiser has no user outside swissknife’s own test |
| `createR2dbcClient`, `createPooledR2dbcClient` (tests) | `PostgresDockerContainer.newSqlClient()` in the container test kit: pooled and closed by its owner, one per test class | Kept. Element’s tests that create a client in each `beforeEach` use one per class instead |
| `WithSqlConnectivity`, `String.execute(bindings)` | `query`, `update`, `updateEach` | Kept |
| `inTransaction(TransactionDefinition)` with `ReactiveTransaction`, returning `T?` | `inTransaction(definition) { … }` with `SqlTransaction`, returning `RESULT` | Kept. Propagation narrowed (decision 1), the timeout dropped (decision 4), nested rollback-only made to work (decision 5) |
| `Flow.transactional` (no users) | `inTransaction { stream(…).collect { … } }` | Kept, in direct form |
| `withConnection`, `returnWithConnection` (three element-service files) | `withConnection` | Kept |
| `$n` statements, `bindNullable`, `bindIndexed`, `bindEach`, `executeSingle`, `executeMulti`, `asStatement` | `$n` and named bindings in `update` and `updateEach` | Kept |
| `TypedNull`, `nullOf<T>()`, bare null refused, `bindValueOrNull` | Same names | Kept. Typed nulls into `jsonb`, `uuid` and `timestamptz` are pinned by a scratch experiment on today’s stack and by tests |
| `RowParser` over `Readable`, `parseWith`, the getters, `debugPrintRowContent` | Same names over `SqlRow` | Kept |
| `awaitSingleOrNull()` (throws on more than one row) and `flow().singleOrNull()` (null on more than one row) in element’s three standalone reads | A bounded read capped at 1, then `singleOrNull()` | The first is kept. The second is strictly better, flagged: a second row now fails instead of reading as “none” |
| `newTransactionManager`, `newTransactionalOperator`, `asConnectionFactoryOptions`, `pooled`, `ConnectionAccessor.withConnection` | Gone | Strictly better: they expose libraries no longer present, and their capabilities are kept above |
| `SqlConnectionOptions.r2dbcURI` (only its own test uses it) | Gone; `uriWithScheme` stays | Strictly better |
| R2DBC enum codecs (internal, no users) | Gone | No user can reach them |
| Spring’s exception family | `PSQLException` and our named failures | Nothing catches either today |

## 5. The tests that prove each property

> The spike’s tests (/Users/msollecito/coding/workspace-worktrees/swissknife-jdbc-spike/modules/sql/jdbc/utils/src/test/kotlin/sollecitom/libs/swissknife/sql/jdbc/utils) and today’s R2DBC client tests are the starting specification. No test reaches into internals: sessions are counted on the server, in `pg_stat_activity` filtered by the test client’s application name. Where behaviour changes on purpose, the ported test flips its expectation. A test marked “mutation” is run once against a client with the mechanism removed, to show it fails then.

| Property | Test | Mutation |
|---|---|---|
| A cancelled caller leaks nothing | A cancellation forced at each hand-over point (after acquisition, after execution, after the first fetch, before commit) leaves no session on the server and the pool whole | Spike code: a connection and an idle-in-transaction session stay |
| A failed transaction never reports committed | `runCatching` around a failing insert inside `inTransaction`; the call fails with `TransactionFailed` and no rows exist | Spike code: success with 0 rows |
| Transactions belong to their client | Two clients; a write through the second inside the first’s transaction commits even when the first rolls back | Shared key: it rolls back with the first |
| Cancellation reaches only its own statement | B runs `pg_sleep(2)` in a transaction, A queues behind it on the same transaction, A is cancelled, and B completes | Registration before the mutex: B is cancelled |
| A returned connection can’t be used | A coroutine that inherited the transaction’s context calls after commit and gets `TransactionEnded` | |
| Cancellation inside a transaction | After a cancelled statement, the next fails with `StatementCancelled`, and the transaction rolls back | |
| Pool acquisition isn’t interrupted | Cancelling a caller waiting on an exhausted pool leaves every pooled session open on the server | Interrupt: a session closes |
| Calls after close | `SqlClientClosed`, before dispatch | |
| Bounded read is one round trip | Through Toxiproxy with 100 ms latency on a warm pool: a bounded read takes one round trip’s time, a stream in a transaction more | Cursor path: two round trips |
| Bounded read reads at most one row past the cap | `nextval` in the select list over a million rows, cap 10: the sequence stands at 11 | Unbounded: a million |
| The cap and DML | `n` rows pass and `n + 1` fail; an `INSERT … RETURNING` over the cap fails saying it ran and committed | |
| Streams: memory and backpressure | 400 MB through a 256 MiB heap with flat heap; at most three fetches produced while the collector pauses (spike), in a `sql/postgres/access/test/performance` module with its own source set and task | No cursor: out of memory; all rows produced |
| Streams outlive their transaction only to fail | Collecting after the transaction ended fails with `TransactionEnded` | |
| Cancellation reaches the server | `pg_sleep(30)` cancelled in a bounded read, a stream, an update and a batch: under 2 s, gone from `pg_stat_activity` (spike) | No `Statement.cancel()`: 20 s timeout |
| Every new setting, and its URL refusal | Statement timeout (57014 within bound), idle-in-transaction timeout (a stalled stream fails and its session ends), socket timeout (a container paused mid-query fails within bound), fetch size, pool settings and their floors; each URL form refused naming its key | |
| Transactions | Commit; rollback on throw, cancellation and rollback-only; nested join; inner and outer rollback-only both roll back and fail the commit; read-only refuses writes; sees its own writes | |
| Parser | Differential against `Parser.parseJdbcSql` over a corpus: nested comments, `$$…$$`, `$tag$…$tag$`, `E'…\'…'`, `a$b$c`, `arr[lo:hi]`, `::` casts, `?` operators; duplicate and mixed bindings refused | |
| Values | Typed nulls into `jsonb`, `uuid` and `timestamptz`; bare null refused; `int4` as `Long`; `jsonb` as text; `Instant` both ways, Kotlin’s and Java’s | |
| URL options | `ssl=true&sslmode=require` reaches the server as TLS; a pgjdbc option takes effect (`currentSchema`, `options=-c TimeZone=…`); each refused group refused by name; unknown names in one refusal with suggestions; credentials in user info refused; the migrator through the same data source | |
| Pool and readiness | Warm-up, derived maximum, exact acquire timeout (including under 250 ms), and the readiness cases of today’s `PostgresClientAndCheckTests` and `PostgresReadinessCheckTests`, ported. The test for doubled acquire waits flips to exact waits, and the customiser test becomes typed settings | |
| Real users | Element’s two repository specifications pass against the JDBC repositories | |

## 6. The rollout

> Each change is small and single-purpose, leaves every main green, and lands with its docs. There’s no middle state with two stacks in one service: templates don’t need a migration path. The open questions are answered by scratch experiments, not by a two-stack harness.

1. **element-service: drop the migrator’s unused dependency** (/Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/domain/build.gradle.kts:8). This is already decided. The jar count (121 to 77 before Flyway) is re-measured on current main.
2. **modulith-example: drop the three unused `sql-postgres-utils` dependencies:**
   1. /Users/msollecito/coding/workspace/modulith-example/content/service/test/specification/build.gradle.kts:14;
   2. /Users/msollecito/coding/workspace/modulith-example/content/modules/deposit-event-endpoint/module/test/specification/build.gradle.kts:15;
   3. /Users/msollecito/coding/workspace/modulith-example/content/modules/payment-command-endpoint/module/test/specification/build.gradle.kts:17;

   and the catalog entry at /Users/msollecito/coding/workspace/modulith-example/gradle/libs.versions.toml:36.
3. **gradle-plugins: an HTTP adapter may not depend on a database adapter** (my decision 6), with its test, in /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/architecture/ArchitectureConventions.kt. Published.
4. **swissknife: take that plugin, then `sql-postgres-connection`.** Allowlist, refusals, pinned defaults, the connection-timeout setting moved from `sql-domain`, and the `FlywayDatabase.dataSource` hook with the migrator on it. One reviewer.
5. **swissknife: `sql-postgres-access`.**
   1. The client, its settings, `Dispatchers.VirtualThreads` in `kotlin-extensions`, `selectPage` on `SqlClient` in the pagination module (bounded read capped at the page size plus one), the container test kit’s client, and the performance-test module.
   2. Two reviewers, since it’s concurrency. If it’s large, it splits into the core (bounded read, writes, transactions, cancellation, timeouts) and then streams, pagination and the test kit.
   3. Published.
6. **element-service: move both repositories, the two modules, the starter, the test specifications and the catalog in one change.** The files:
   1. Viewer: /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres, including `build.gradle.kts:9`, `:14` and `:25`. The spike’s port is /Users/msollecito/coding/workspace-worktrees/element-service-example-jdbc-spike/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/JdbcPostgresCompliancePlansRepository.kt.
   2. Outputs manager: /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres, including `build.gradle.kts:9`, `:14` and `:27` and `src/test/kotlin/PostgresCompliancePlanOutputsRepositoryTests.kt:5` and `:19`. Its three standalone reads become bounded reads capped at 1.
   3. Modules: `CompliancePlansViewer.kt:7`, `:33`, `:57` and `:93`, and `CompliancePlanOutputsManager.kt:4`, `:36`, `:64` and `:100`, with each `build.gradle.kts:18`.
   4. Test specifications: `CompliancePlansViewerModuleTestSpecification.kt:34` and `:171`; the `build.gradle.kts:13` of the viewer, outputs-manager and http-event-bridge test specifications; and the service test specification’s `build.gradle.kts:15`.
   5. Starter: `Service.kt:32-34`, `:57` and `:87`, and `build.gradle.kts:28`.
   6. Catalog: /Users/msollecito/coding/workspace/element-service-example/gradle/libs.versions.toml:39 and :45. Line :41, the pagination utils, stays.
   7. IMPROVEMENTS.md.
7. **swissknife: delete `sql-reactive-utils`, `sql-postgres-utils`, `r2dbcURI`**, and the catalog entries `r2dbc-spi`, `r2dbc-pool`, `r2dbc-postgres` and `spring-r2dbc` (/Users/msollecito/coding/workspace/swissknife/gradle/libs.versions.toml:30-33 and :94-97). Published, then element-service takes the version.

**Interactions.**

1. Change A has landed, so the catalog entry to delete is `spring-r2dbc`.
2. Change A’s `catchingFailures` is for blocking code that can’t suspend. The client catches only `SQLException` and `CancellationException`, so there’s no conflict.
3. The migrator’s log redaction (`location`) lands first on its own branch. Change 4 uses `location` for anything it logs.

## 7. Risks, each with its fix

1. **Resource leaks on cancellation:** the stored-before-return principle and per-hand-over tests (section 3, item 1).
2. **A slow collector holds a connection and a transaction:** streams start only inside an explicit transaction, and `transaction.idle.timeout` ends a stalled one, its test in section 5. It defaults to `off`, today’s behaviour, and the README recommends it for services that stream to slow consumers.
3. **Concurrent statements in one transaction:** the per-scope mutex (section 3, item 4).
4. **No socket timeout:** a derived `socket.timeout`, and a stated bound on how long a cancelled caller waits (section 3, item 7).
5. **Dollar-quoted text and other lexing:** pgjdbc’s own lexer and a differential test (section 3, item 9).
6. **The architecture check weakening once the SQL libraries stop leaking:** the role-based rule (my decision 6).
7. **pgjdbc’s strictness about types:** the typed getters and binder convert as R2DBC did. Element’s repository specifications catch what’s left.
8. **Owned code (about 700 lines with the fixes):** each subtle part (the cancellation state machine, ownership of resources, the parser) has a test that fails without it, and the client change has two reviewers.

## 8. Open, answered by scratch experiments inside changes 4 and 5

1. Typed nulls into `jsonb`, `uuid` and `timestamptz` on today’s stack, which pins the outcomes the client must match.
2. Today’s stack failing a commit after a failed statement, confirming what the reviewers saw.
3. Measurements on small machines and with TLS, still open from the spike.
