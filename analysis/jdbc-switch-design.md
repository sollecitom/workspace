# Switching the SQL stack to JDBC on virtual threads: implementation design

> Last updated 29 December 2026, 04:45 GMT. Fourth revision, after the reviews of the third, for their confirmation before any code is written. It builds on the spike (/Users/msollecito/coding/workspace/analysis/jdbc-spike.md) and the owner’s approval: pgjdbc with HikariCP on virtual threads, plus a bounded read for small reads outside a transaction. It’s designed against current main: swissknife 3fab136 and element-service edfef00. Facts marked “probed” were checked against pgjdbc 42.7.15, HikariCP 7.1.0 and Postgres 19 on 29 December 2026.

## What changes, and what stays

1. **Two new swissknife modules replace `sql-reactive-utils` and `sql-postgres-utils`:**
   1. `sql-postgres-connection` resolves and validates how to connect: the URL options in one classified table (section 2), today’s pinned defaults, and the connection timeouts. It builds a pgjdbc data source for the client and for the Flyway migrator.
   2. `sql-postgres-access` is the coroutine client. Its **bounded read** takes a cap the caller states and is one round trip outside a transaction. Its **streamed read** comes from a server-side cursor and exists only on a transaction. Every statement runs under a configured statement timeout.
2. **Nothing is lost silently.** Each change is kept, strictly better and flagged, a trade-off and flagged, or on the owner’s list. The owner’s list includes every configuration that starts today but would be refused or behave differently afterwards.
3. **Skipping a mechanism fails structurally**, as the owner’s rule 14 asks:
   1. Every pgjdbc option is classified once (section 2). An option is accepted only if nothing downstream overrides it. A test fails whenever pgjdbc adds an option the classification doesn’t cover.
   2. Every blocking step that returns a resource uses one hand-over slot.
4. **Six changes** (section 6), each leaving every main green and landing with its docs.

**Decisions** (the coordinator’s, from the reviews, each with its reason):

1. **Propagation is `REQUIRED` only.** The other modes either hand over an `SqlTransaction` with no transaction behind it or hold two pooled connections per caller, which deadlocks a saturated pool, and nothing uses them. Removing behaviour that’s unreachable and dangerous is strictly better, flagged for the owner. `NESTED` (savepoints) is the one future addition with a real use.
2. **URL options are pgjdbc’s names, with no translation layer.** Every capability stays settable, in pgjdbc’s name or as a typed setting, and nothing is lost silently.
3. **Defaults are pinned** unless a change is strictly better, each change flagged (section 4).
4. **No transaction timeout.** Today’s is a no-op: Spring 7.1.1 passes it as a lock-wait attribute, which r2dbc-postgresql 1.1.4 ignores. Read-only is enforced today (`BEGIN … READ ONLY`), so it stays enforced.
5. **An explicit `setRollbackOnly()` from a nested call rolls the whole transaction back and fails the commit loudly.** Today it’s ignored and the rows commit. Strictly better, flagged.
6. **Each module declares only what it reads.** pgjdbc names live in `sql-postgres-connection`, and the client’s settings in `sql-postgres-access`.

Round 3:

1. **The option classification is hand-written and matched by exact name,** and a test fails when `PGProperty.values()` holds a name it doesn’t classify.
2. Superseded by round 4, decision 9.
3. Superseded by round 4, decision 1.
4. Superseded by round 4, decision 10.
5. **One hand-over protocol: an atomic slot,** for every blocking step that returns a resource (section 3, item 1).
6. **`withConnection`:** one mutex per connection, one ended flag per scope, and autocommit restored when an inner transaction ends (refined by round 4, decision 4).
7. **One operations supertype for client and transaction.** Lifecycle sits only on the client, and a transaction’s operations always use their own transaction.
8. **`SqlRow` is invalid once `parse` returns.**
9. **`RowLimitExceeded` outside a transaction always says the statement may have changed data**, and that any change is committed.
10. **Six changes.** The R2DBC modules go in the release that adds the client, since consumers pin versions.
11. **The Flyway hook takes a resolved, validated connection** (reshaped by round 4, decision 8).
12. **Only subscripts are slices** in the parser, so `ARRAY[:a, :b]` keeps its parameters.
13. **Pool warm-up follows a stated model** (round 4, decision 7, states the mechanism).
14. **The client reuses swissknife’s existing `Dispatchers.VirtualThreads`** (/Users/msollecito/coding/workspace/swissknife/modules/kotlin/extensions/src/main/kotlin/sollecitom/libs/swissknife/kotlin/extensions/concurrency/VirtualThreads.kt:12).
15. **The architecture check gets role rules in both directions:** an HTTP adapter may not depend on a database adapter, and a database adapter may not depend on an HTTP adapter.

Round 4:

1. **Timeouts.**
   1. `connection.timeout` keeps its documented meaning, TCP connect (/Users/msollecito/coding/workspace/swissknife/modules/sql/domain/README.md:5).
   2. The login timeout bounds the whole attempt (every host, TLS and authentication) and comes from the acquire timeout, the caller’s own bound. HikariCP already derives it that way, as `max(1 s, acquire timeout + 500 ms)` in whole seconds (`PoolBase.setLoginTimeout`), so the round-3 wrapper is dropped.
   3. Two probed facts limit what “per host” can mean; this revision’s own decisions 4 and 5 below answer them.
2. **`readOnly` and `readOnlyMode` are refused,** naming the read-only transaction definition. HikariCP’s setup resets read-only (probed: through the pool, a `readOnly=true` connection reports `isReadOnly=false` and accepts writes, with `readOnlyMode=always` too).
3. **Every accepted option’s value is checked in one generic pass at start-up:** `getChoices()` for enumerated options, and parsing for integers and booleans. `ssl` takes only `true` or `false`, because an empty value means `verify-full` in pgjdbc and `disable` in R2DBC.
4. **`withConnection`:** while an inner transaction holds the connection, calls from the outer scope fail at once with `ConnectionHeldByTransaction`. Waiting would deadlock whenever the transaction waits on work that goes through the outer scope. The ended-scope failure is named for a scope: `ConnectionScopeEnded`.
5. **Joined definitions:** a joined `inTransaction` is refused only when it asks for more than the outer transaction gives: a higher isolation level, or a write inside a read-only transaction. A read-only call inside a read-write transaction joins. Today Spring joins any definition silently, so this is on the owner’s list.
6. **Pool settings that contradict each other are named start-up problems:** minimum idle above the maximum, and an initial size above a configured maximum. HikariCP would clamp them silently (probed: a maximum of 5 and a minimum idle of 8 become 5 and 5). Today’s pool refuses both too (`ConnectionPoolConfiguration.validate` and Reactor Pool’s `sizeBetween`), but only once the pool is built, so this is kept, and found earlier.
7. **Warm-up mechanism** (section 3, item 8): the client borrows and returns connections in the background, following today’s rule, never HikariCP’s 30 s housekeeper.
8. **The Flyway hook.**
   1. The generic `sql-migrator-flyway` doesn’t depend on any Postgres module (architecture rule 13). Its hook gains a plain `dataSource(): DataSource`.
   2. `FlywayDatabase.postgres(connection)` carries the connection.
   3. The resolved-connection type is declared in `sql-postgres-connection`.
   4. A container-side factory lets test kits build one without an environment.
   5. Element’s migrator builds its own Postgres connection configuration, so `sql-postgres-access` and HikariCP stay out of the migrator image (section 2, “The Flyway hook”).
9. **Acquire timeouts under 250 ms are allowed again.**
   1. The probe passed. A pool of 2 was held by two holders, with 200 waiters whose callers had already left, each task closing whatever it got; a live caller who arrived after them got the released connection 16 ms after the release. With 2,000 such waiters it took 31 ms, and with HikariCP’s own wait at 250 ms it took 21 ms.
   2. So the client enforces a shorter acquire timeout with its own deadline around the slot, and sets HikariCP’s to at least 250 ms. The refusal leaves the owner’s list, and the test stays.
10. **Dooming a transaction is decided from `getTransactionState()` after the cancelled call returns**, a local read with no round trip. `FAILED` dooms it. `OPEN` doesn’t, which covers a statement that finished before the cancel landed, and a flow ended by `first()` or `take(n)` between fetches.
11. **Change 4 refuses connection timeouts that aren’t whole seconds**, rather than rounding them.
12. **Smaller fixes:**
    1. The slot uses `getAndSet` both to abandon and to take.
    2. The stress test counts both `active` and `idle in transaction` sessions.
    3. The mutation labels are corrected: bypassing enforcement fails the refused-name tests, and dropping a name from the classification fails the classification test.
    4. `arr[:x]` is a slice, so inside a subscript every colon is a slice and parameters there are positional (`$n`).

**Decisions this design takes:**

1. **Module names:** `sql-postgres-access` (package `sollecitom.libs.swissknife.sql.postgres.access`) and `sql-postgres-connection`. `client` is already a folder in `modules/nats`, and code-style rule 19 wants one folder name per thing.
2. **Connection timeouts must be whole seconds,** since pgjdbc counts them that way. The socket timeout no longer needs to be (item 5).
3. **The principle behind the slot, proposed for /Users/msollecito/coding/workspace/programming-principles/code-style.md:** a blocking call never returns a resource across a cancellable resume.
4. **What round 4, decision 1 can promise per host, from the probes.** It’s a challenge to that decision’s wording:
   1. pgjdbc’s connect timeout is one budget for the whole attempt, shared by every host. pgjdbc fixes the start time once, before its host loop (`ConnectionFactoryImpl.openConnectionImpl`). Probed: with two hosts dropping packets and then Postgres, under a 2 s timeout, the attempt took 2.16 s, not 4 s, and the second host got about 1 ms.
   2. So for a multi-host URL, `connection.timeout` bounds TCP connect across the attempt, not per host. A host that drops packets uses up the attempt’s budget. pgjdbc then tries it last for `hostRecheckSeconds`, so the next attempt (HikariCP retries inside the acquire timeout) goes to a working host. Single-host URLs, the only ones in the workspace, keep the per-host meaning exactly. This goes on the owner’s list.
5. **A new setting for a host that accepts TCP and then goes silent:** `connection.response.timeout` (`5s`, whole seconds), declared by `sql-postgres-connection`.
   1. pgjdbc bounds such a host only by its `socketTimeout`, even with `sslmode=prefer` (probed: the attempt failed at the 10 s login timeout without trying the second host). With `socketTimeout=3`, it failed over and connected after 3.06 s.
   2. So the data source’s `socketTimeout` is the response timeout. It bounds each read while a host’s connection is being opened.
   3. The client raises each connection’s network timeout to the statement-phase socket timeout (`socket.timeout`) when it borrows the connection, and HikariCP restores the data source’s value when the connection returns. HikariCP’s own setup and validation run under its validation timeout and then restore that value.
   4. It costs two `setSoTimeout` calls per borrow and no round trip. In return, failover past a silent host takes the response timeout, not the attempt.
   5. `socket.timeout` is applied in milliseconds, so it no longer has to be whole seconds.
6. **pgjdbc’s connect threads run on virtual threads.** pgjdbc opens each physical connection on a new platform thread whenever a login timeout is set (Driver.java:710-714, `DEFAULT_EXECUTOR`), and HikariCP always sets one.
   1. Probed: three attempts against a silent host with the default executor left three platform threads blocked for good. With a virtual-thread executor, none were left, since interrupting a virtual thread closes its socket.
   2. So `sql-postgres-connection` ships a public `VirtualThreadConnectExecutor`, set as the data source’s `connectExecutor`. That removes the platform thread and the leak.
7. **Element’s configuration names only the root.** `ServiceProperties.postgres` becomes `postgresConfigurationRoot = "postgres"`. The service starter builds `SqlAccessConfiguration` from it, and the migrator starter builds `PostgresConnectionConfiguration`. The shared configuration module then depends on neither, and the migrator image gets no HikariCP.

**The owner’s list.** Each item makes a configuration or a call that works today refuse or behave differently:

1. \* The URL forms `connectTimeout`, `maxSize` and `maxAcquireTime` are refused, naming the keys that replace them.
2. \* R2DBC names that have a pgjdbc or settings equivalent are refused, naming it:
   1. `sslMode` (today R2DBC accepts it beside `sslmode`) and `channel_binding`;
   2. `sslRootCert`, `sslCert`, `sslKey` and `sslPassword`;
   3. `schema`, `applicationName` and `hostRecheckTime`;
   4. `initialSize`, `minIdle`, `maxIdleTime` and `maxLifeTime`;
   5. `statementTimeout`, `fetchSize`, and `lockWaitTimeout`, which becomes `options=-c lock_timeout=…` (probed: it survives).
3. \* R2DBC names with no equivalent are refused, naming why:
   1. `timeZone`: probed, pgjdbc always sends the JVM’s zone at start-up, overriding `options`;
   2. pool options: `backgroundEvictionInterval`, `validationDepth`, `acquireRetry`, `registerJmx`, `postAllocate`, `preRelease`, `maxCreateConnectionTime`, `maxValidationTime`, `validationQuery` and `poolName`;
   3. twelve Netty and R2DBC internals: `forceBinary`, `compatibilityMode`, `autodetectExtensions`, `extensions`, `loopResources`, `socket`, `sslContextBuilderCustomizer`, `sslSni`, `preferAttachedBuffers`, `maxMessageSize`, `errorResponseLogLevel` and `noticeLogLevel`.
4. \* `options` entries that the driver, the pool or the client would override are refused (section 2).
5. \* Idle timeouts under 10 s and lifetimes under 30 s are refused, and R2DBC’s `maxLifeTime=PT0S` (evict at once) can’t be expressed.
6. \* Connection timeouts must be whole seconds.
7. \* The application name is set in code (from the service’s or migrator’s name), not configuration.
8. \* Propagation is narrowed to `REQUIRED`, and Spring’s transaction members without users are dropped (`isNewTransaction`, `isCompleted`, `isReadOnly`, the name).
9. \* A cancelled statement that aborted the transaction on the server now dooms it in the client too, where today the client carries on and each later statement fails on the server.
10. \* A joined `inTransaction` that asks for more than the outer transaction gives is refused; today it joins silently.
11. \* For a multi-host URL, `connection.timeout` bounds TCP connect across all hosts of one attempt, not per host (pgjdbc). A silent host fails over after `connection.response.timeout`.

Nothing in the workspace sets any of the options in items 1 to 6, or uses more than one host. Element’s chart sets only `ssl=true&sslmode=require`, which still works.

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

    /** Runs [action] in one transaction: committed when it returns; rolled back when it throws or is cancelled. A call inside another transaction of this client joins it, unless it asks for a higher isolation level or a write inside a read-only transaction. */
    suspend fun <RESULT> inTransaction(definition: TransactionDefinition = TransactionDefinition.readWrite, action: suspend SqlTransaction.() -> RESULT): RESULT

    /** Runs [action] with one connection, in autocommit, for this client's calls inside it. Inside a transaction it joins it. A transaction inside it uses the held connection; while that transaction runs, calls from this scope fail with [ConnectionHeldByTransaction], and autocommit is restored when it ends. */
    suspend fun <RESULT> withConnection(action: suspend () -> RESULT): RESULT

    fun close()

    companion object
}

@SubclassOptInRequired(SqlAccessImplementation::class)
interface SqlTransaction : SqlOperations {

    /** The rows of [sql] from a server-side cursor, one fetch at a time; the next fetch starts once the collector has taken the one before. Collecting it after the transaction ended fails with [ConnectionScopeEnded]. */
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
5. **`TransactionDefinition(isolation, access)`:** Postgres’s four isolation levels, and `READ_WRITE` or `READ_ONLY`, enforced with `SET TRANSACTION` at each `BEGIN`. `readWrite` and `snapshotRead` are named.
   1. For joining, the levels rank `READ_UNCOMMITTED` = `READ_COMMITTED` < `REPEATABLE_READ` < `SERIALIZABLE`, since Postgres runs the first as the second.
   2. `READ_ONLY` asks for less than `READ_WRITE`.
6. **Failures callers see:**
   1. `PSQLException` for server errors, where Spring’s `DataAccessException` family appeared before; nothing in the workspace catches either.
   2. Ours, each printing as a sentence:
      1. `RowLimitExceeded` and `RowNoLongerReadable`;
      2. `TransactionFailed` (the server aborted it), `TransactionRolledBack` and `TransactionDefinitionConflict`;
      3. `StatementCancelled`, and `CommitOutcomeUnknown` (`…; it may have committed`, code-style rule 41);
      4. `ConnectionScopeEnded`, `ConnectionHeldByTransaction` and `SqlClientClosed`.
7. **Convention:** both modules use `sollecitom.kotlin-shared-database-adapter-conventions`, with pgjdbc and HikariCP as `implementation` dependencies.

## 2. Settings, URL options and the data source

> Goals: each setting is declared by the module that reads it, once. Every option given is honoured, or refused by name at start-up, all problems at once.

### Who declares what, and how unknown keys are decided

| Declarer (module) | Keys under `<root>` |
|---|---|
| `SqlConnectionConfiguration` (`sql-domain`) | `connection.url`, `authentication.username`, `authentication.password` |
| `PostgresConnectionConfiguration` (`sql-postgres-connection`) | `connection.timeout` (`5s`, whole seconds: TCP connect), `connection.response.timeout` (`5s`, whole seconds: how long a host may stay silent while a connection is opened), and the URL’s query options |
| `SqlAccessConfiguration` (`sql-postgres-access`) | `pool.maximum.size` (derived: 10, or the initial size if larger), `pool.acquire.timeout` (`10s`), `pool.initial.size` (`10`), `pool.minimum.idle` (`0`), `pool.idle.timeout` (`30m`, at least `10s`), `pool.maximum.lifetime` (`unlimited`, or at least `30s`), `statement.timeout` (`30s`), `transaction.idle.timeout` (`off`, or a duration), `socket.timeout` (`derived`: the statement timeout plus 10s, or a duration above the statement timeout), `fetch.size` (`1000`) |

1. **Composition.** `PostgresConnectionConfiguration` holds a `SqlConnectionConfiguration`, and `SqlAccessConfiguration` holds a `PostgresConnectionConfiguration`. Each exposes its own keys.
2. **Unknown keys are decided once, by the outermost declarer,** against the union of all three sets. Inner declarers don’t check.
   1. The client therefore accepts all three sets.
   2. The migrator uses `PostgresConnectionConfiguration`, so it accepts the first two. It reports the client’s keys as unknown under its root’s policy (`UnknownKeys.Report` by default).
3. **No key is declared twice:** a test checks the union has no duplicate names.
4. **Cross-setting problems are start-up problems:**
   1. minimum idle above the maximum;
   2. an initial size above a configured maximum;
   3. a socket timeout not above the statement timeout.

   HikariCP’s floors are refused too, never left to its silent resets: an idle timeout under 10 s and a lifetime under 30 s are reset to its defaults, and keepalive under 30 s is turned off.
5. **The acquire timeout** may be any duration. HikariCP’s own wait is set to at least 250 ms, its floor, and the client’s deadline ends a shorter wait (round 4, decision 9).
6. **Lifetime is `unlimited` or a duration**, never 0, since R2DBC’s 0 meant “at once” and HikariCP’s means “never”.

### Every pgjdbc option, classified

pgjdbc 42.7.15 has 92 options. The classification below covers each exactly once, checked against `PGProperty.values()`. A test fails on any name it doesn’t cover.

What can override an option downstream, read in each library’s code:

1. **HikariCP’s setup** (`PoolBase.setupConnection`) sets read-only (when the connection’s differs from `false`) and autocommit (when it differs from `true`). It sets isolation, catalog and schema only when its own settings for them are set, which the client never does. It runs `connectionInitSql`, and restores the network timeout it read from the first connection.
2. **HikariCP’s return reset** restores only what was changed through its proxy. The client changes only autocommit and the network timeout.
3. **`connectionInitSql`** sets `statement_timeout` and `idle_in_transaction_session_timeout`.
4. **The client** sets `connectTimeout`, `socketTimeout`, `ApplicationName` and `connectExecutor` on the data source, and HikariCP sets `loginTimeout`. The client pins `sslmode=disable` when neither `sslmode` nor `ssl` is given. It raises the network timeout per borrow, and issues `SET TRANSACTION ISOLATION LEVEL … READ WRITE|READ ONLY` at each `BEGIN`.
5. **pgjdbc’s startup parameters** set `client_encoding`, `DateStyle`, `TimeZone`, `application_name`, and `search_path` (from `currentSchema`), all applied after `options`. It also sets `extra_float_digits` on servers before 12.

The accepted options, with the two refusals the reviewers asked to see first:

| Option | What it controls | Overridden downstream? | Checked at start-up |
|---|---|---|---|
| `readOnly` | Marks each new connection read-only | **Yes**: HikariCP’s setup calls `setReadOnly(false)` (probed: writes succeed through the pool) | **Refused**, naming `TransactionDefinition` with `READ_ONLY` |
| `readOnlyMode` | How pgjdbc enforces `readOnly` | **Yes**, through `readOnly` (probed with `always`) | **Refused**, the same |
| `sslmode` | TLS mode | No. The client’s `disable` applies only when neither `sslmode` nor `ssl` is given | One of `getChoices()`, exactly |
| `ssl` | TLS shorthand: `true` means `verify-full` in both drivers | No. With no `sslmode`, `false` pins `disable`, where pgjdbc alone would choose `prefer`; with `sslmode` given, pgjdbc ignores `ssl` | `true` or `false` |
| `sslrootcert` | The certificate authorities trusted | No | A readable file |
| `sslcert` | The client certificate | No | A readable file |
| `sslkey` | The client key | No | A readable file |
| `sslpassword` | The client key’s password | No | Not empty |
| `channelBinding` | SCRAM channel binding | No | One of `getChoices()` |
| `currentSchema` | `search_path` at start-up | No. HikariCP sets a schema only from its own setting (probed: `search_path` survives the pool) | Not empty |
| `options` | Server settings at start-up, as `-c name=value` pairs | **Some entries are overridden**, and those entries are refused, each naming what replaces it. Overridden by pgjdbc’s startup parameters: `TimeZone`, `application_name`, `DateStyle`, `search_path` (all four probed) and `client_encoding`. By pgjdbc on servers before 12: `extra_float_digits`. By `connectionInitSql`: `statement_timeout`, `idle_in_transaction_session_timeout`. By the client’s `BEGIN`: `default_transaction_isolation`, `default_transaction_read_only`, `default_transaction_deferrable`, `transaction_isolation`, `transaction_read_only`, `transaction_deferrable`. Other entries survive (probed: `lock_timeout`) | Parsed as `-c name=value` pairs; refused names as listed |
| `targetServerType` | Which of several hosts to use | No | One of `getChoices()` |
| `loadBalanceHosts` | Random host order | No | `true` or `false` |
| `hostRecheckSeconds` | How long a host’s status is remembered | No | An integer, at least 0 |
| `tcpKeepAlive` | TCP keepalive | No | `true` or `false` |
| `tcpNoDelay` | Nagle’s algorithm off | No | `true` or `false` |
| `preparedStatementCacheQueries` | Statements cached per connection | No | An integer, at least 0. `-1` is refused, since pgjdbc reads it as no cache where R2DBC read unlimited |
| `preparedStatementCacheSizeMiB` | Memory for that cache | No | An integer, at least 0 |

The other 74 are refused by name, each group’s reason in the refusal:

1. **Set by the client, or overridden downstream (20):**
   1. `connectTimeout`, `socketTimeout`, `loginTimeout`, `connectExecutor`, `connectExecutorArg`, `ApplicationName`;
   2. `readOnly`, `readOnlyMode`, `defaultRowFetchSize`, `adaptiveFetch`, `adaptiveFetchMinimum`, `adaptiveFetchMaximum`, `queryTimeout`, `cancelSignalTimeout`;
   3. `autosave`, `cleanupSavepoints`, `preferQueryMode`, `reWriteBatchedInserts`, `reWriteBatchedInsertsSize`, `maxResultBuffer`.

   Each names the key that replaces it, or the promise it would break (cursors, update counts, cancellation, backpressure).
2. **Redirecting the connection, or carrying credentials (7):** `PGHOST`, `PGPORT`, `PGDBNAME`, `service`, `user`, `password` and `replication`. The first four would redirect while `location` shows the original host.
3. **Loading a class named in configuration (9):** `sslfactory`, `sslfactoryarg`, `sslhostnameverifier`, `sslpasswordcallback`, `socketFactory`, `socketFactoryArg`, `authenticationPluginClassName`, `xmlFactoryFactory` and `classLoaderStrategy`.
4. **Changing how values are encoded or named, which the row API relies on (10):** `allowEncodingChanges`, `binaryTransfer`, `binaryTransferEnable`, `binaryTransferDisable`, `stringtype`, `convertBooleanToNumeric`, `unknownLength`, `disableColumnSanitiser`, `quoteReturningIdentifiers` and `escapeSyntaxCallMode`.
5. **No need found yet (30).** None has an R2DBC equivalent, so nothing that starts today is refused. Each can be accepted later by adding its row above.
   1. Start-up and protocol: `assumeMinServerVersion`, `groupStartupParameters`, `protocolVersion`, `prepareThreshold`, `flushCacheOnDdl`, `databaseMetadataCacheFields`, `databaseMetadataCacheFieldsMiB`, `hideUnprivilegedObjects`;
   2. logging: `logServerErrorDetail`, `logUnclosedConnections`, `loggerFile`, `loggerLevel`;
   3. sockets: `localSocketAddress`, `receiveBufferSize`, `sendBufferSize`, `maxSendBufferSize`;
   4. TLS and authentication: `sslNegotiation`, `sslResponseTimeout`, `pemKeyAlgorithm`, `requireAuth`, `scramMaxIterations`;
   5. GSS and Kerberos: `gssEncMode`, `gsslib`, `gssResponseTimeout`, `gssUseDefaultCreds`, `jaasApplicationName`, `jaasLogin`, `kerberosServerName`, `sspiServiceClass`, `useSpnego`.

R2DBC names are refused, naming the pgjdbc name or key that replaces them (the owner’s list, items 2 and 3). Any other name is refused in the same refusal, with the nearest accepted name suggested.

**The data source** is built with `PGSimpleDataSource.setURL` from the whole URL, so a multi-host URL keeps every host. Then the accepted options, the pinned defaults and the client’s own properties are applied. Logs use `SqlConnectionOptions.location`, which keeps every host and leaves out user info and query (swissknife branch `migrator-log-redaction`, cdcd831).

### Timeouts while connecting

1. **TCP connect:** `connection.timeout`. pgjdbc counts it once per attempt, across hosts (decisions this design takes, item 4).
2. **A silent host:** `connection.response.timeout` bounds each read while a host’s connection is being opened, so the next host is tried (item 5).
3. **The whole attempt:** the login timeout, HikariCP’s `max(1 s, acquire timeout + 500 ms)` in whole seconds. It runs on a virtual thread (item 6), and `DriverManager`‘s JVM-wide value is never touched.

### The Flyway hook

1. **`sql-migrator-flyway`** (/Users/msollecito/coding/workspace/swissknife/modules/sql/migrator/flyway/src/main/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabase.kt) stays free of Postgres.
   1. `FlywayDatabase` keeps `configure(configuration)` and gains `fun dataSource(): DataSource`.
   2. `SqlDatabaseMigrator.flyway(database, locations)` takes no connection options, and logs the database, whose `toString` prints its `location`.
2. **`ResolvedPostgresConnection`** is declared in `sql-postgres-connection` (package `sollecitom.libs.swissknife.sql.postgres.connection`). It holds the validated options and builds the data source. Both of its factories run the same checks and refuse every problem at once:
   1. `PostgresConnectionConfiguration(root).resolve(environment, applicationName)`;
   2. `ResolvedPostgresConnection.of(options, settings, applicationName)`, with no environment.
3. **`FlywayDatabase.postgres(connection: ResolvedPostgresConnection)`** in `sql-postgres-migrator-flyway` replaces today’s `FlywayDatabase.postgres` value. That module gains `sql-postgres-connection`.
4. **Container side:** `PostgresDockerContainer.resolvedConnection(applicationName)` in `sql-postgres-container` uses the second factory. `startAndApplyMigrations` (/Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/test/utils/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/test/utils/PostgresContainerMigrationUtils.kt:15) passes `FlywayDatabase.postgres(resolvedConnection(…))`.
5. **The migrator gets no login timeout:** without HikariCP there’s no acquire timeout to derive one from. Today’s migrator has none either, so that’s kept. A bad option refuses start-up before Flyway runs.
6. **This also ends today’s failure** where a URL carrying `connectTimeout=PT5S`, which the configuration accepts, makes pgjdbc refuse to connect (probed in round 2).

## 3. How it behaves

> The defects the reviewers reproduced on the spike are fixed here, each with a test in section 5 that fails without its fix.

1. **One hand-over protocol, an atomic slot.**
   1. A blocking step that produces a resource (a connection from the pool, a statement, a cursor) runs as a task.
   2. On success the task calls `slot.getAndSet(resource)`. If what it gets back is the abandoned mark, the caller has left, and the task closes the resource itself.
   3. A cancelled caller calls `slot.getAndSet(ABANDONED)` under `NonCancellable`. If what it gets back is a resource, it releases it. Exactly one side sees the other’s value.
   4. Pool acquisition uses the slot too, and is never interrupted: interrupting a virtual thread during HikariCP’s `isValid` closes a healthy socket.
   5. An acquire timeout shorter than HikariCP’s 250 ms floor is the caller’s deadline on the slot; the abandoned task returns whatever it later gets.
   6. COMMIT runs under `NonCancellable`. A commit that fails with an I/O error raises `CommitOutcomeUnknown`, saying it may have committed.
2. **A failed transaction never reports committed.** Before COMMIT the client reads `BaseConnection.getTransactionState()`. If it’s `FAILED`, it rolls back and raises `TransactionFailed`.
3. **Transactions are scoped to their client and their object.**
   1. The context element’s key is per client instance, so a second client’s calls use their own connections.
   2. A transaction’s operations always run on that transaction, whatever context calls them.
   3. A joined `inTransaction` that asks for more than the outer one gives is refused with `TransactionDefinitionConflict`.
4. **One mutex per connection; one ended flag per scope.**
   1. Every driver call (statement, fetch, commit, rollback) takes the connection’s mutex. A call registers for cancellation only once it holds the mutex, because pgjdbc marks a statement running before its own lock (`PgStatement.startTimer`), and `cancel()` cancels whatever runs on the session.
   2. Each scope (a transaction, or `withConnection`) has an ended flag, set under the mutex by commit, rollback or the scope’s end. Every call checks it, so a coroutine that inherited the context gets `ConnectionScopeEnded`.
   3. `withConnection` joins an enclosing transaction. A transaction inside `withConnection` reuses the held connection, and autocommit is restored when it ends.
   4. While that inner transaction runs, a call through the outer scope fails at once with `ConnectionHeldByTransaction`, never waits.
   5. An open stream doesn’t hold the mutex between fetches, so its collector may write in the same transaction while it reads.
5. **Cancellation inside a transaction.** After a cancelled call returns, the client reads `getTransactionState()`.
   1. `FAILED` (the server aborted the transaction) marks it rollback-only, and later statements fail with `StatementCancelled`.
   2. `OPEN` leaves it usable. That covers a statement that finished before the cancel landed, and a flow ended by `first()` or `take(n)` between fetches.
6. **Nested failures.** An exception thrown by a joined inner `inTransaction` and caught by the outer one doesn’t mark rollback-only: the outer commit commits the inner writes, as today. An explicit `setRollbackOnly()` does mark it (decision 5).
7. **Timeouts, and how long a cancelled caller waits.**
   1. Statement and idle-in-transaction timeouts are set by `connectionInitSql`.
   2. The socket timeout is applied to each borrowed connection’s network timeout and must exceed the statement timeout. While connecting, the response timeout applies instead (section 2).
   3. A caller cancelled during a statement waits until the statement returns. That’s about a round trip on a healthy server, and up to the socket timeout on an unreachable one: 40 s with the defaults.
   4. SQL that raises `statement_timeout` itself is outside this promise, and the README says so.
8. **Pool warm-up follows today’s rule.** Reactor Pool 1.0.8 opens connections up to `max(minimum idle, initial size)` whenever a borrower finds no idle connection and fewer than that many are live (`SizeBasedAllocationStrategy.getPermits`, read in its source). That covers first use and the first acquisition after idle eviction.
   1. The pool opens nothing at start.
   2. When an acquisition finds no idle connection and fewer than that target live (read from `HikariPoolMXBean`), the client starts one background warm-up, if none is running.
   3. The warm-up borrows and returns connections on virtual threads, a wave at a time, until the pool holds the target, a wave adds none, or the acquire timeout passes.
   4. Each borrower returns its connection at once, so a caller is never held back by the warm-up. HikariCP opens connections one at a time, so warming 10 takes about 10 logins in sequence.
   5. Idle connections beyond `pool.minimum.idle` close after `pool.idle.timeout`. HikariCP’s housekeeper checks every 30 s, as it does today.
9. **Closed means closed:** `SqlClientClosed` before any dispatch.
10. **The parser reuses pgjdbc’s lexer** (`Parser.parseSingleQuotes`, `parseDoubleQuotes`, `parseDollarQuotes`, `parseLineComment`, `parseBlockComment`) for quoted text, identifiers, dollar quotes and nested comments.
    1. Inside a subscript that follows an expression, every colon is a slice (`arr[lo:hi]`, `arr[:x]`), so parameters there are positional (`$n`).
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
| `ssl=true` alone | `verify-full` (r2dbc-postgresql `enableSsl()`, read in its source) | `verify-full` | Kept |
| Application name | `r2dbc-postgresql` | The service’s or migrator’s name | Owner’s list, item 7: operators see which service holds a session; set in code |
| Session time zone | The JVM’s, unless the URL’s `timeZone` sets another | The JVM’s: pgjdbc always sends it | Owner’s list, item 3 |
| Prepared-statement cache | Unlimited | 256 queries and 5 MiB per connection (pgjdbc’s) | Trade-off, flagged. It bounds memory under SQL that inlines values (`LIMIT n`), at the cost of re-preparing statements beyond the 256th |
| Pool warm-up, idle eviction, lifetime | Up to `max(minimum idle, initial size)` whenever a borrower finds nothing idle; 30 min; none | The same rule (section 3, item 8) | Kept |
| Contradictory pool sizes | Refused once the pool is built | Refused at start-up, named | Kept, found earlier |
| HikariCP keepalive | None | Off | Kept |
| Checking a connection before lending it | Local check | A round trip for a connection idle over 0.5 s (HikariCP can’t turn this off per pool) | Trade-off, flagged. The spike’s load kept connections busy, so its numbers say little about this cost |
| Acquire timeout | Twice the configured value (r2dbc-pool’s hidden `acquireRetry` of 1, measured) | The configured value, as /Users/msollecito/coding/workspace/swissknife/modules/sql/domain/README.md:7 promises, including values under 250 ms | Strictly better, flagged |
| Connecting to a multi-host URL | Not checked for R2DBC | TCP connect shares `connection.timeout` across hosts; a silent host fails over after `connection.response.timeout`; the attempt is bounded by the acquire timeout | Owner’s list, item 11. Nothing in the workspace uses more than one host |
| Connect threads | Netty event loops | Virtual threads (pgjdbc’s default would be a platform thread per connection, leaked while a host is silent) | Strictly better than pgjdbc’s default |
| Statement timeout | None | `30s` | The owner required it |
| A transaction inside `withConnection` | Takes a second connection | Reuses the held one; outer-scope calls fail fast while it runs | Strictly better, flagged: no two-connection deadlock on a full pool |
| A joined transaction with a different definition | Joins silently | Joins unless it asks for more; refused if it does | Owner’s list, item 10 |
| A cancelled statement that aborted the transaction | The client carries on; each later statement fails on the server | Rollback-only at once; later statements fail | Owner’s list, item 9. It matches what the server has already done |
| A cancel that lands after its statement finished | The transaction continues | The same | Kept |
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
| `FlywayDatabase.postgres` (a value) and `flyway(connectionOptions, database, …)` | `FlywayDatabase.postgres(connection)` and `flyway(database, …)` | Kept: the same migrations, with the connection validated first |
| `newTransactionManager`, `newTransactionalOperator`, `asConnectionFactoryOptions`, `pooled`, `ConnectionAccessor.withConnection` | Gone | Strictly better: they expose libraries no longer present, and their capabilities are kept above |
| `SqlConnectionOptions.r2dbcURI`; internal R2DBC enum codecs | Gone | No user |
| Spring’s exception family | `PSQLException` and our named failures | Nothing catches either |

## 5. Tests

> The spike’s tests and today’s client tests are the starting specification. Where behaviour changes on purpose, the expectation flips. No test reaches into internals: sessions are counted on the server through `pg_stat_activity`, filtered by the test client’s application name. A test marked “mutation” is run once against code with its mechanism removed, to show it fails then.

| Property | Test | Mutation |
|---|---|---|
| A cancelled caller leaks nothing | Deterministic cases through the public API: a slow parser holds the first fetch while the caller is cancelled, and a slow collector holds a stream. Plus a stress test that cancels thousands of operations after random delays, then counts the test client’s `active` and `idle in transaction` sessions on the server, which must be 0 | Spike code: a session stays idle in transaction |
| Cancelled waiters don’t starve live callers | Pool of 2, both held; cancel 200 callers waiting to acquire; release one connection; a live caller gets it within 100 ms (probed: 16 ms). With a 100 ms acquire timeout, a caller fails at about 100 ms, not HikariCP’s 250 ms | Abandoned tasks keep what they get: the live caller times out |
| Cancellation during COMMIT | Toxiproxy delays the COMMIT; cancelling then still commits (or reports `CommitOutcomeUnknown` on a cut connection) and leaves no session | |
| A failed transaction never reports committed | `runCatching` around a failing insert inside `inTransaction` fails with `TransactionFailed`, and no rows exist | Spike code: success with 0 rows |
| Transactions belong to their client and object | Two clients: the second’s write commits even when the first’s transaction rolls back. A `SqlTransaction` used from another coroutine’s context still writes in its own transaction | Shared key: it rolls back |
| Joined definitions | A read-only call inside a read-write transaction joins and reads its writes. A serializable call inside a read-committed one, and a read-write call inside a read-only one, are refused with `TransactionDefinitionConflict` | |
| Cancellation reaches only its own statement | B runs `pg_sleep(2)` in a transaction, A queues on the same transaction, A is cancelled, and B completes | Registration before the mutex: B is cancelled |
| Only an aborted transaction is doomed | `tx.stream(…).first()`, then a write and a commit that succeed. A cancel during a slow parser, after the statement finished, leaves the transaction to commit. A cancelled `pg_sleep(30)` dooms it: the next statement fails with `StatementCancelled`, and it rolls back | Doom on any cancellation: the first two commits fail |
| Nested failures | A caught inner exception commits the inner writes (today’s behaviour); an inner `setRollbackOnly()` rolls everything back and fails the commit | |
| `withConnection` | Nested in and around `inTransaction`. A sibling write through the outer scope during an inner transaction fails with `ConnectionHeldByTransaction`, and the transaction’s rows commit unaffected. Autocommit is back after the inner transaction. A coroutine using an ended scope gets `ConnectionScopeEnded` | Waiting instead of failing: the sibling test deadlocks under a timeout |
| Pool acquisition isn’t interrupted | Toxiproxy adds latency to `isValid` on a connection idle over 0.5 s; cancelling during it leaves that connection’s session open | Interrupt: the session closes |
| Calls after close | `SqlClientClosed` before dispatch | |
| Bounded read is one round trip | Through Toxiproxy with 100 ms latency, on a connection busy less than 0.5 s earlier (no validation round trip): a bounded read takes one round trip’s time, a stream in a transaction more | Cursor path: two round trips |
| At most one row past the cap | `nextval` over a million rows, cap 10: the sequence stands at 11 | Unbounded: a million |
| Writes over the cap | A CTE that inserts and returns 11 rows, cap 10: fails saying the statement may have changed data and any change is committed; the 11 rows exist | |
| `SqlRow` after `parse` | `parse = { it }`, then reading the row fails with `RowNoLongerReadable` | |
| Streams: memory and backpressure | In `sql/postgres/access/test/performance`, its own source set and task: 400 MB through a 256 MiB heap stays flat; at most three fetches produced while the collector pauses (spike) | No cursor: out of memory; all rows produced |
| Cancellation reaches the server | `pg_sleep(30)` cancelled in a bounded read, a stream, an update and a batch: under 2 s, gone from `pg_stat_activity` (spike) | No `Statement.cancel()`: 20 s timeout |
| Settings | Statement timeout (57014 within bound); idle-in-transaction timeout (a stalled stream fails, its session ends); socket timeout (a container paused mid-query fails within bound); a statement longer than `connection.response.timeout` succeeds (the per-borrow raise); fetch size; each floor and each cross-setting problem refused; whole seconds enforced; no key declared twice | No per-borrow raise: the long statement fails at the response timeout |
| Connecting | With `connection.timeout` 1 s, `connection.response.timeout` 1 s and an acquire timeout of 5 s: the first host silent (Toxiproxy `timeout` toxic) and the second healthy, a connection opens in about 1 s. The first host refusing connections (proxy disabled), it opens at once. A login slowed by 2 s (Toxiproxy latency) succeeds. After a login timeout against a silent host, no thread named `PostgreSQL JDBC driver connection thread` remains. `DriverManager.getLoginTimeout()` stays 0 | Default connect executor: the thread remains |
| Pool warm-up | First use opens `pool.initial.size` connections within 2 s against the local container, and a caller during warm-up waits no more than one login. With a 10 s idle timeout the pool shrinks to 0 after HikariCP’s housekeeping (within 45 s), and the next acquisition warms it back to the initial size | No warm-up: one connection after first use |
| URL options | Every `PGProperty` name classified; each refused name refused with its group’s reason; each accepted option with a bad value refused (`ssl=`, `ssl=yes`, `sslmode=required`, `hostRecheckSeconds=x`, an unreadable `sslrootcert`); each overridden `options` entry refused naming its replacement; `sslMode=require` refused naming `sslmode`; `ssl=false` connects without TLS (`pg_stat_ssl`); `ssl=true&sslmode=require` connects with TLS; `currentSchema` reaches `search_path` through the pool; a two-host URL connects; unknown names in one refusal with suggestions | Enforcement bypassed: the refused-name tests fail. A name dropped from the classification: the classification test fails |
| Flyway | A bad option refuses start-up before Flyway runs; `connection.timeout` reaches the migrator’s data source; the client’s keys are reported as unknown by the migrator; `startAndApplyMigrations` runs on a container’s resolved connection; the generic Flyway module has no Postgres dependency (the architecture check) | |
| Parser | Differential against `Parser.parseJdbcSql`: nested comments, `$$…$$`, `$tag$…$tag$`, `E'…\'…'`, `a$b$c`, `arr[lo:hi]`, `arr[:x]`, `ARRAY[:a, :b]`, `::`, `?`; duplicate and mixed bindings refused | |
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
3. **gradle-plugins: both role rules** (round 3, decision 15), with tests, in /Users/msollecito/coding/workspace/gradle-plugins/components/base/src/main/kotlin/sollecitom/plugins/conventions/architecture/ArchitectureConventions.kt. Published.
4. **swissknife: take that plugin, then `sql-postgres-connection` and the Flyway reshaping.**
   1. The module contains:
      1. the option classification and its test, with the generic value pass and the pinned defaults;
      2. `connection.response.timeout` and `VirtualThreadConnectExecutor`;
      3. `ResolvedPostgresConnection` with both factories.
   2. `FlywayDatabase.dataSource()`, `FlywayDatabase.postgres(connection)` and the migrator on them.
   3. `PostgresDockerContainer.resolvedConnection(…)`, and `startAndApplyMigrations` on it.
   4. It reads `connection.timeout` through `sql-domain`‘s existing key, refusing values that aren’t whole seconds, so no key moves yet.
   5. One reviewer.
5. **swissknife: `sql-postgres-access`, and the R2DBC modules deleted, in one release.**
   1. The client and its settings, with `connection.timeout` moved into `PostgresConnectionConfiguration`.
   2. `selectPage` on `SqlClient`, and the performance-test module.
   3. The container test kit’s `api(projects.sqlPostgresUtils)` (/Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/container/build.gradle.kts) becomes `sql-postgres-access`, for `newSqlClient()`.
   4. Deleted: `sql-reactive-utils`, `sql-postgres-utils`, `r2dbcURI`, and the catalog entries at /Users/msollecito/coding/workspace/swissknife/gradle/libs.versions.toml:30-33 and :94-97.
   5. Consumers pin versions, so nothing breaks until they move.
   6. Two reviewers, since it’s concurrency. If it’s too large, the client lands in one commit series and the deletion in a follow-up commit of the same release.
6. **element-service: move everything in one change.**
   1. Both repositories:
      1. /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres, including `build.gradle.kts:9`, `:14` and `:25`. The spike’s port is /Users/msollecito/coding/workspace-worktrees/element-service-example-jdbc-spike/content/modules/compliance-plans-viewer/adapters/driven/repository/postgres/src/main/kotlin/sollecitom/services/example/modules/compliance_plans_viewer/adapters/driven/repository/postgres/JdbcPostgresCompliancePlansRepository.kt.
      2. /Users/msollecito/coding/workspace/element-service-example/content/modules/compliance-plan-outputs-manager/adapters/driven/repository/postgres, including `build.gradle.kts:9`, `:14` and `:27` and `src/test/kotlin/PostgresCompliancePlanOutputsRepositoryTests.kt:5` and `:19`. Its three standalone reads are capped at 1.
   2. The modules: `CompliancePlansViewer.kt:7`, `:33`, `:57` and `:93`, and `CompliancePlanOutputsManager.kt:4`, `:36`, `:64` and `:100`, with each `build.gradle.kts:18`.
   3. The test specifications: `CompliancePlansViewerModuleTestSpecification.kt:34` and `:171`; the `build.gradle.kts:13` of three module test specifications; the service test specification’s `build.gradle.kts:15`.
   4. The starter: `Service.kt:32-34`, `:57` and `:87`, and `build.gradle.kts:28`. It builds `SqlAccessConfiguration(root = ServiceProperties.postgresConfigurationRoot)`.
   5. Configuration: /Users/msollecito/coding/workspace/element-service-example/content/configuration/src/main/kotlin/sollecitom/services/example/configuration/ServiceProperties.kt:14 becomes `postgresConfigurationRoot = "postgres"`. /Users/msollecito/coding/workspace/element-service-example/content/configuration/build.gradle.kts keeps only what else it needs.
   6. The migrator starter: /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/starter/src/main/kotlin/sollecitom/services/example/database/postgres/migrator/starter/Starter.kt builds `PostgresConnectionConfiguration(root = ServiceProperties.postgresConfigurationRoot)`, resolves it with its own name, and passes `FlywayDatabase.postgres(connection)`. Its `build.gradle.kts` gains `sql-postgres-connection`, and gets neither `sql-postgres-access` nor HikariCP. A test checks HikariCP isn’t on the migrator’s runtime classpath.
   7. The catalog: /Users/msollecito/coding/workspace/element-service-example/gradle/libs.versions.toml:39 and :45; line :41, the pagination utils, stays.
   8. IMPROVEMENTS.md.

**Interactions.** Change A has landed, so the catalog entry to delete is `spring-r2dbc`. Its `catchingFailures` doesn’t conflict, since the client catches only `SQLException` and `CancellationException`. The log redaction (`location`) lands before change 4.

## 7. Risks, each with its fix

1. **Resource leaks on cancellation:** the one-slot hand-over, with deterministic and stress tests.
2. **A slow collector holds a connection and a transaction:** streams exist only on transactions, and `transaction.idle.timeout` ends a stalled one. It defaults to `off`, today’s behaviour, and the README recommends it for services that stream to slow consumers.
3. **Concurrent statements and cancellation crossing statements:** one mutex per connection, with cancellation registered under it.
4. **An unreachable or silent server:** the response timeout while connecting, the socket timeout afterwards, and a stated bound on how long a cancelled caller waits.
5. **Something downstream silently undoing an option:** the classification table, which accepts an option only when nothing overrides it, and its test.
6. **Lexing mistakes:** pgjdbc’s lexer, and a differential test.
7. **The architecture check weakening once the SQL libraries stop leaking:** the two role rules, and the generic Flyway module kept free of Postgres.
8. **Owned code, about 850 lines with the fixes:** a test that fails without each subtle part, and two reviewers on the client change.

## 8. Settled by scratch experiments on today’s stack, inside change 4

1. Typed nulls into `jsonb`, `uuid` and `timestamptz`.
2. A commit after a failed statement failing.

Pool warm-up and what `ssl=true` selects were settled by reading Reactor Pool’s and r2dbc-postgresql’s source. Measurements on small machines and with TLS remain open from the spike.
