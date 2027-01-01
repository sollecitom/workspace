# Switching the SQL stack to JDBC on virtual threads: implementation design

> Last updated 29 December 2026, 08:01 GMT. Fifth revision with the fixes confirming round 5; implementation starts with rollout change 4. It builds on the spike (/Users/msollecito/coding/workspace/analysis/jdbc-spike.md) and the owner’s approval: pgjdbc with HikariCP on virtual threads, plus a bounded read for small reads outside a transaction. It’s designed against current main: swissknife 3fab136 and element-service edfef00. Facts marked “probed” were checked against pgjdbc 42.7.15, HikariCP 7.1.0 and Postgres 19 on 29 December 2026; facts marked “read” come from the named library’s source.

## What changes, and what stays

1. **Two new swissknife modules replace `sql-reactive-utils` and `sql-postgres-utils`:**
   1. `sql-postgres-connection` resolves and validates how to connect: the URL options in one classified table (section 2), today’s pinned defaults, and the connection timeouts (the model below). It builds a pgjdbc data source for the client and for the Flyway migrator.
   2. `sql-postgres-access` is the coroutine client. Its **bounded read** takes a cap the caller states and is one round trip outside a transaction. Its **streamed read** comes from a server-side cursor and exists only on a transaction. Every statement runs under a configured statement timeout.
2. **Nothing is lost silently.** Each change is kept, strictly better and flagged, a trade-off and flagged, or on the owner’s list. The owner’s list includes every configuration that starts today but would be refused or behave differently afterwards.
3. **Skipping a mechanism fails structurally**, as the owner’s rule 14 asks:
   1. Every pgjdbc option is classified once (section 2), and an option is accepted only if nothing downstream overrides it. A test fails whenever pgjdbc adds an option the classification doesn’t cover.
   2. Every blocking step that returns a resource uses one hand-over slot.
   3. Connection timeouts follow one model with start-up checks, set out on paper below. It replaced three rounds of patches.
4. **Six changes** (section 6), each leaving every main green and landing with its docs.

## The connection timeout model, checked on paper

> The connection timeouts failed review three times, so they’re replaced by this model (round 5). Every timeout is declared by `PostgresConnectionConfiguration`, so the client and the migrator share them, except the last two rows, which belong to whoever uses the connection.

| Timeout | Key and default | What it bounds | How it’s applied |
|---|---|---|---|
| TCP connect | `connection.timeout`, `5s`, whole seconds | Every TCP connect of one attempt together. pgjdbc runs it as one budget from the attempt’s start, so time spent waiting on earlier hosts counts too (read: `remainingConnectTimeout` from one `startNanos`; probed below) | pgjdbc’s `connectTimeout` |
| Silence while opening | `connection.response.timeout`, `2s`, whole seconds | Each read while a host’s connection opens: TLS, start-up, authentication. When it fires, pgjdbc tries the next host. It applies only until the connection is open | pgjdbc’s `socketTimeout`, replaced as the connection opens (row 5) |
| The whole opening | `connection.login.timeout`, `15s`, any duration | The whole opening of one connection: every host, TLS and authentication | pgjdbc’s `loginTimeout`, run on a virtual thread (`connectExecutor`). The data source is wrapped so HikariCP’s `setLoginTimeout` has no effect. It never derives from the acquire timeout, because a login serves the pool, not one caller |
| HikariCP’s setup after opening | HikariCP’s `validationTimeout`, left at its `5s` default; the client only, since the migrator has no pool | Each read of HikariCP’s setup on a newly opened connection: the first connection’s checks (`isValid`, the default isolation) and `connectionInitSql`. It runs after the login timeout’s bound ends, on HikariCP’s creator thread. The same value bounds HikariCP’s `isValid` when lending a connection idle over 0.5 s | HikariCP sets it as the network timeout for its setup, then restores the captured value (row 5). The client leaves the default: these are a few round trips on a connection that has just answered, nothing today exposes a setting for them, and a setting would also change borrow-time validation (read: 7.1.0 resets values under 250 ms to 5 s, and doesn’t tie it to the connection timeout) |
| Reads on an open connection | The client: `socket.timeout` (derived: the statement timeout plus 10 s). The migrator: none, as today | Each read once the connection is open | The data-source wrapper sets it as each connection opens, from its user’s choice. HikariCP captures that value from the first connection and restores it after its own validation and setup, and when a connection returns (probed: a 7 s value set at open survived validation, and a 4 s `pg_sleep` succeeded under a 2 s response timeout) |
| Waiting for a connection | `pool.acquire.timeout`, `10s`, the client only | One caller’s wait. Never a login | HikariCP’s `connectionTimeout`, at least its 250 ms floor; below that, the client’s own deadline (rule 7 below) |

**Cross-setting checks at start-up,** with n the number of hosts in the URL, and k the response timeouts a silent host can spend.

k is 2 when `sslmode` is `prefer` or `allow`, and 1 otherwise. Under those two modes pgjdbc tries a failed host a second time, in the other TLS mode, from the same start time and connect budget (read: `ConnectionFactoryImpl.openConnectionImpl`, `tryConnectWithoutSsl` and `tryConnectWithSsl`). `prefer` retries after a read timeout; `allow` retries after any I/O failure. The client’s pinned `disable` and the other modes give k = 1.

1. **`connection.timeout` must exceed (n − 1) × k × `connection.response.timeout`.**
   1. The connect budget runs from the attempt’s start, so each silent host spends up to k response timeouts of it. Without this margin the last host’s TCP connect gets pgjdbc’s 1 ms floor, which fails on any real network.
   2. Probed: a silent host (2 s response timeout), then a host dropping packets, then Postgres, under a 4 s budget, failed after 4.05 s. Postgres was never reached; per host it would have taken about 6 s.
   3. With the defaults (5 s and 2 s), up to three hosts pass when k = 1, the last keeping at least 1 s for its TCP connect. Two hosts pass under `prefer` or `allow`, the second keeping 1 s. Single-host URLs always pass.
2. **`connection.login.timeout` must exceed `connection.timeout` + n × k × `connection.response.timeout`.** It bounds the worst case before the last host’s own handshake. With the defaults that’s 7 s for one host and 11 s for three when k = 1, and 13 s for two hosts under `prefer`, against 15 s.
3. **`socket.timeout` must exceed `statement.timeout`** (the client).
4. **`connection.timeout` and `connection.response.timeout` must be whole seconds,** since pgjdbc counts both in seconds. The login timeout is passed in milliseconds (pgjdbc parses fractional seconds), so it can be any duration.
5. **There’s no check between the acquire timeout and the login timeout:** they bound different things, by design.

**Why these defaults.**

1. **Login, 15 s: strictly better than today, flagged.**
   1. Today nothing bounds opening beyond TCP connect: the sql-domain README says the connection timeout doesn’t bound TLS or authentication, and r2dbc-postgresql has no login timeout.
   2. An opening that never ends holds HikariCP’s only connection-creating thread (read: HikariPool’s `connection-adder` executor has one thread in 7.1.0), so the pool could open no other connection. In the migrator, an endless opening would hang the run instead of failing it for its scheduler to retry.
   3. 15 s clears the floor of check 2 for up to three hosts, leaves room for a slow TLS handshake and authentication, and limits how long a stuck opening can block the pool’s creator.
2. **Response, 2 s: a trade-off, flagged.**
   1. A healthy server answers each opening read in milliseconds. 2 s lets failover past a silent host happen at the defaults, and lets three hosts pass check 1.
   2. The cost: a server so loaded that one opening read takes over 2 s now fails that attempt, where today the opening would wait.
3. **TCP connect, 5 s:** today’s default, kept.

**Walked through, at the defaults:**

1. **A healthy single host.** TCP and the opening reads take milliseconds. The wrapper then sets the user’s network timeout: the client’s `socket.timeout`, or none in the migrator.
2. **A silent first host, two hosts.**
   1. TCP to host 1 succeeds at once, then it stays silent, and after 2 s the response timeout fires.
   2. Host 2 gets the remaining 3 s of the connect budget for its TCP connect, then opens.
   3. Total about 2 s, inside the 15 s login timeout and inside a caller’s 10 s acquire timeout.
   4. Under `sslmode=prefer`, host 1’s TLS request goes unanswered for 2 s, and pgjdbc retries host 1 without TLS: another 2 s of silence. Host 2 then gets the remaining 1 s of the connect budget for its TCP connect, and opens. Total about 4 s, still inside both bounds. Check 1 is what keeps that last second.
3. **A first host dropping packets.** TCP to host 1 uses the whole 5 s budget, and the attempt fails. In the client, pgjdbc then tries host 1 last for `hostRecheckSeconds` (10 s), and HikariCP’s creator tries again at once, reaching host 2, so a caller waiting 10 s gets a connection after about 5 s. The migrator doesn’t retry, as today, so its run fails. On the owner’s list, item 12.
4. **A server that trickles.** It answers each read within 2 s but never finishes opening. The 15 s login timeout ends the attempt and interrupts the virtual connect thread, which closes its socket and frees HikariCP’s creator.
5. **A caller with a 100 ms acquire timeout, and a 1.5 s login.**
   1. The caller fails at 100 ms, naming the pool’s state (rule 7). The login carries on in HikariCP’s creator, and the connection joins the pool for the next caller.
   2. Probed with HikariCP’s 250 ms floor:
      1. With the wrapper, the first caller failed at 254 ms, the pool held 2 connections 3 s later, and a later caller got one in 7 ms.
      2. Without it, HikariCP set a 1 s login timeout, and no connection ever opened.
6. **The migrator.** Opening follows rows 1 to 3 and checks 1, 2 and 4. Once open, the connection has no network timeout, so a long migration survives (probed: a 4 s `pg_sleep` failed under a 2 s `socketTimeout` until the network timeout was cleared on open). There’s no acquire timeout, and Flyway doesn’t retry a failed connection by default, so a failed opening fails the run within 15 s. Today it could hang beyond TCP connect.
7. **Which failure a caller gets when the wait runs out.** Exactly one deadline exists for any configuration, so two never fire together:
   1. **An acquire timeout of 250 ms or more:** HikariCP’s alone, set to the acquire timeout. The caller gets `ConnectionNotAcquired` wrapping HikariCP’s `SQLTransientConnectionException`. Its message names the pool’s state (probed: `request timed out after 254ms (total=0, active=0, idle=0, waiting=0)`), and its cause is the last connection failure.
   2. **Under 250 ms:** HikariCP waits its 250 ms floor, and the client’s deadline at the acquire timeout ends the caller’s wait first. The caller gets `ConnectionNotAcquired` naming the same four counts, read from `HikariPoolMXBean` at the deadline. The abandoned task closes whatever it later gets (section 3, item 1).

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
3. Superseded by round 5, decision 1.
4. Superseded by round 4, decision 10.
5. **One hand-over protocol: an atomic slot,** for every blocking step that returns a resource (section 3, item 1).
6. **`withConnection`:** one mutex per connection, one ended flag per scope, and autocommit restored when an inner transaction ends (refined by round 4, decision 4).
7. **One operations supertype for client and transaction.** Lifecycle sits only on the client, and a transaction’s operations always use their own transaction.
8. **`SqlRow` is invalid once `parse` returns.**
9. **`RowLimitExceeded` outside a transaction always says the statement may have changed data**, and that any change is committed.
10. **Six changes.** The R2DBC modules go in the release that adds the client, since consumers pin versions.
11. **The Flyway hook takes a resolved, validated connection** (reshaped by round 4, decision 8).
12. **Only subscripts are slices** in the parser, so `ARRAY[:a, :b]` keeps its parameters.
13. **Pool warm-up follows a stated model** (round 4, decision 7).
14. **The client reuses swissknife’s existing `Dispatchers.VirtualThreads`** (/Users/msollecito/coding/workspace/swissknife/modules/kotlin/extensions/src/main/kotlin/sollecitom/libs/swissknife/kotlin/extensions/concurrency/VirtualThreads.kt:12).
15. **The architecture check gets role rules in both directions:** an HTTP adapter may not depend on a database adapter, and a database adapter may not depend on an HTTP adapter.

Round 4:

1. Superseded by round 5, decision 1.
2. **`readOnly` and `readOnlyMode` are refused,** naming the read-only transaction definition. HikariCP’s setup resets read-only (probed: through the pool, a `readOnly=true` connection reports `isReadOnly=false` and accepts writes, with `readOnlyMode=always` too).
3. **Every accepted option’s value is checked in one generic pass at start-up:** `getChoices()` for enumerated options, and parsing for integers and booleans. `ssl` takes only `true` or `false`, because an empty value means `verify-full` in pgjdbc and `disable` in R2DBC.
4. **`withConnection`:** while an inner transaction holds the connection, calls from the outer scope fail at once with `ConnectionHeldByTransaction`, since waiting would deadlock whenever the transaction waits on work that goes through the outer scope. The ended-scope failure is `ConnectionScopeEnded`.
5. **Joined definitions:** a joined `inTransaction` is refused only when it asks for more than the outer transaction gives: a higher isolation level, or a write inside a read-only transaction. Today Spring joins any definition silently, so this is on the owner’s list.
6. **Pool settings that contradict each other are named start-up problems:** minimum idle above the maximum, and an initial size above a configured maximum. HikariCP would clamp them silently (probed: a maximum of 5 and a minimum idle of 8 become 5 and 5). Today’s pool refuses both (read: `ConnectionPoolConfiguration.validate` and Reactor Pool’s `sizeBetween`), but only once the pool is built, so this is kept, and found earlier.
7. **Warm-up mechanism** (section 3, item 8): the client borrows and returns connections in the background, following today’s rule, never HikariCP’s 30 s housekeeper.
8. **The Flyway hook:**
   1. the generic `sql-migrator-flyway` stays free of Postgres;
   2. `FlywayDatabase.postgres(connection)` carries the connection;
   3. the resolved-connection type is declared in `sql-postgres-connection`;
   4. a container-side factory serves test kits;
   5. element’s migrator builds its own Postgres connection configuration (section 2).
9. **Acquire timeouts under 250 ms are allowed.**
   1. Probed: a pool of 2 was held, with 200 waiters whose callers had already left, each task closing whatever it got; a live caller got the released connection 16 ms after the release. With 2,000 such waiters it took 31 ms.
   2. The client’s own deadline applies only under HikariCP’s 250 ms floor (rule 7 of the model).
10. **Dooming a transaction is decided from `getTransactionState()` after the cancelled call returns**, a local read with no round trip. `FAILED` dooms it. `OPEN` doesn’t, which covers a statement that finished before the cancel landed, and a flow ended by `first()` or `take(n)` between fetches.
11. **Change 4 refuses connection timeouts that aren’t whole seconds**, rather than rounding them.
12. **Smaller fixes:**
    1. The slot uses `getAndSet` both to abandon and to take.
    2. The stress test counts both `active` and `idle in transaction` sessions.
    3. Bypassing enforcement fails the refused-name tests; dropping a name from the classification fails the classification test.
    4. Inside a subscript every colon is a slice (`arr[:x]`), so parameters there are positional (`$n`).

Round 5:

1. **The connection timeout model above** replaces every earlier timeout decision, after three rounds of review. The round-4 per-borrow raise is replaced by setting the network timeout as each connection opens. HikariCP restores whatever value it captured, so the client needs no per-borrow call.
2. **Isolation has a server-default case, and the default definition uses it for isolation** (superseded for access by the change 5 review: the default is now `TransactionDefinition.default`, `BEGIN READ WRITE`, since Spring sent `READ WRITE` for every default transaction; isolation stays the server’s), named `TransactionDefinition.serverDefault` (round-5 fix 4, code-style rule 17), while `readWrite` names only an explicit `Access.ReadWrite`. It sends no `SET TRANSACTION ISOLATION`, as Spring sent. A role’s or database’s `default_transaction_isolation` then applies, where an explicit read committed would silently weaken it. Probed: for a role defaulting to serializable, a plain `BEGIN` runs serializable, and an explicit read committed runs read committed.
3. **`logServerErrorDetail=false` is pinned,** so the server’s `Detail` line, which can carry row values, stays out of exception messages.
   1. pgjdbc’s message becomes `SEVERITY: message` (read: `getNonSensitiveErrorMessage`), dropping Detail, Hint, Position and Where; `getServerErrorMessage()` still has them.
   2. r2dbc-postgresql’s message today is the server’s message field alone (read: `ExceptionFactory`). Section 8 pins it.
4. **`sslNegotiation` is accepted,** checked against `getChoices()`. R2DBC accepts it today and nothing overrides it.
5. **Owner’s list additions:** `sslHostnameVerifier`; R2DBC’s `options` format; R2DBC’s query options `user`, `password` and `database`.
6. **Unknown keys across declarers** (section 2): `SqlConnectionConfiguration.options()` checks unknown keys against its own set (SqlConnectionConfiguration.kt:51). So the connection module never calls it. It reads `sql-domain`’s keys through a read that skips the check, and runs the check itself over the union. Tested under `UnknownKeys.Refuse`.
7. **The generic Flyway module stays free of Postgres, by a build test:** it fails if `sql-migrator-flyway`’s resolved compile or runtime classpath contains the `org.postgresql` group or any `sql-postgres-*` module. The architecture check can’t catch this, since both modules carry the same role.
8. **`options` wording:**
   1. `search_path` is refused as a duplicate of `currentSchema`, not as overridden.
   2. `extra_float_digits` is described accurately.
   3. With `serverDefault` on a plain `BEGIN`, the `default_transaction_*` entries survive and are accepted.
10. **Fixes confirming round 5:**
    1. Checks 1 and 2 count k response timeouts per silent host: 2 under `sslmode=prefer` or `allow`, which retry a host in the other TLS mode within the same budget, and 1 otherwise.
    2. HikariCP’s setup after opening has its own row in the model, bounded per read by its `validationTimeout`, left at 5 s.
    3. The connect-thread test moved to the trickling server, where the login timeout, not the response timeout, ends the attempt.
    4. `serverDefault` names the default definition.
    5. The migrator gets an audit row for its TCP connect, and owner’s-list item 12’s retry is scoped to the client.
9. **Counts:** 18 accepted and 74 refused, with `readOnly` and `readOnlyMode` counted once. That was 76 refused before `sslNegotiation` moved to accepted.

**Decisions this design takes:**

1. **Module names:** `sql-postgres-access` (package `sollecitom.libs.swissknife.sql.postgres.access`) and `sql-postgres-connection`. `client` is already a folder in `modules/nats`, and code-style rule 19 wants one folder name per thing.
2. **The principle behind the slot, proposed for /Users/msollecito/coding/workspace/programming-principles/code/code-style.md:** a blocking call never returns a resource across a cancellable resume.
3. **Check 1 of the timeout model,** connect timeout above (n − 1) × k response timeouts. Without it, failover past a silent host passes on a laptop, where a loopback connect fits in 1 ms, and fails across a network.
4. **The response timeout’s default is 2 s, not round 4’s 5 s,** so that failover past a silent host works at the defaults with today’s 5 s connect timeout.
5. **pgjdbc’s connect threads run on virtual threads.** pgjdbc opens each physical connection on a new platform thread whenever a login timeout is set (Driver.java:710-714, `DEFAULT_EXECUTOR`). Probed: three attempts against a silent host with the default executor left three platform threads blocked for good, and none with a virtual-thread executor. `sql-postgres-connection` ships a public `VirtualThreadConnectExecutor`, set as `connectExecutor`.
6. **Element’s configuration names only the root.** `ServiceProperties.postgres` becomes `postgresConfigurationRoot = "postgres"`. The service starter builds `SqlAccessConfiguration` from it, and the migrator starter builds `PostgresConnectionConfiguration`, so the migrator image gets no HikariCP.
7. **Joining a server-default transaction.** When a joined call states an explicit isolation or access and the outer transaction uses the server’s default, the client reads the outer one’s actual level once (`SHOW transaction_isolation`, `SHOW transaction_read_only`), one round trip on that kind of join only. A server-default inner call joins anything.

**The owner’s list.** Each item makes a configuration or a call that works today refuse or behave differently:

1. \* The URL forms `connectTimeout`, `maxSize` and `maxAcquireTime` are refused, naming the keys that replace them.
2. \* R2DBC names that have a pgjdbc or settings equivalent are refused, naming it:
   1. `sslMode` (today R2DBC accepts it beside `sslmode`), `sslnegotiation` (beside `sslNegotiation`) and `channel_binding`;
   2. `sslRootCert`, `sslCert`, `sslKey` and `sslPassword`;
   3. `schema`, `applicationName` and `hostRecheckTime`;
   4. `initialSize`, `minIdle`, `maxIdleTime` and `maxLifeTime`;
   5. `statementTimeout`, `fetchSize`, and `lockWaitTimeout`, which becomes `options=-c lock_timeout=…` (probed: it survives);
   6. `user`, `password` and `database` as query options, which belong in the URL’s path and in the credential keys.
3. \* R2DBC’s `options` format, `name=value;name=value` (read: `convertToMap`), is refused, and the refusal shows the `-c name=value` rewrite.
4. \* R2DBC names with no equivalent are refused, naming why:
   1. `timeZone`: probed, pgjdbc always sends the JVM’s zone at start-up, overriding `options`;
   2. `sslHostnameVerifier`: pgjdbc’s counterpart loads a class named in configuration, which is refused;
   3. pool options: `backgroundEvictionInterval`, `validationDepth`, `acquireRetry`, `registerJmx`, `postAllocate`, `preRelease`, `maxCreateConnectionTime`, `maxValidationTime`, `validationQuery` and `poolName`;
   4. twelve Netty and R2DBC internals: `forceBinary`, `compatibilityMode`, `autodetectExtensions`, `extensions`, `loopResources`, `socket`, `sslContextBuilderCustomizer`, `sslSni`, `preferAttachedBuffers`, `maxMessageSize`, `errorResponseLogLevel` and `noticeLogLevel`.
5. \* `options` entries that are overridden, duplicated or have no effect at start-up are refused (section 2).
6. \* Idle timeouts under 10 s and lifetimes under 30 s are refused, and R2DBC’s `maxLifeTime=PT0S` (evict at once) can’t be expressed.
7. \* `connection.timeout` and `connection.response.timeout` must be whole seconds.
8. The application name defaults to the service’s or migrator’s name, set in code; a URL `ApplicationName` overrides it, as R2DBC’s `applicationName` does today, so nothing configurable is lost (owner, 29 December 2026). R2DBC’s spelling is refused, naming `ApplicationName`.
9. \* Propagation is narrowed to `REQUIRED`, and Spring’s transaction members without users are dropped (`isNewTransaction`, `isCompleted`, `isReadOnly`, the name).
10. \* A cancelled statement that aborted the transaction on the server now dooms it in the client too, where today the client carries on and each later statement fails on the server.
11. \* A joined `inTransaction` that asks for more than the outer transaction gives is refused; today it joins silently.
12. \* For a multi-host URL, `connection.timeout` is one TCP budget for the attempt, shared across hosts and spent by silent ones (pgjdbc). Check 1 refuses a configuration that can’t reach its last host. A host that drops packets fails the attempt. In the client, the next attempt tries it last; the migrator doesn’t retry, as today.
13. \* An opening read silent for over 2 s now fails that host’s attempt (the response timeout), where today opening waits.

Nothing in the workspace sets any of the options in items 1 to 7, or uses more than one host. Element’s chart sets only `ssl=true&sslmode=require`, which still works.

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
    suspend fun <RESULT> inTransaction(definition: TransactionDefinition = TransactionDefinition.default, action: suspend SqlTransaction.() -> RESULT): RESULT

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
5. **`TransactionDefinition(isolation, access)`.**
   1. `isolation` is `Isolation.ServerDefault` or one of Postgres’s four levels.
   2. `access` is `Access.ServerDefault`, `Access.ReadWrite`, `Access.ReadOnly` or `Access.ReadWriteUnlessJoining`. The last sends `READ WRITE` like `ReadWrite` and differs only when joining: a call carrying it joins an outer transaction whatever that one's access is, as Spring did.
   3. `default` (the default of `inTransaction`) is `ServerDefault` isolation with `ReadWriteUnlessJoining`: `BEGIN READ WRITE`, as Spring sent for every default transaction. Server-default parts send nothing: `serverDefault` is both server defaults, a plain `BEGIN`. `readWrite` is `ServerDefault` isolation with an explicit `Access.ReadWrite` (`SET TRANSACTION READ WRITE`). Explicit parts are sent with `SET TRANSACTION` at `BEGIN`.
   4. `snapshotRead` is `REPEATABLE_READ` and `ReadOnly`.
   5. For joining, the levels rank `READ_UNCOMMITTED` = `READ_COMMITTED` < `REPEATABLE_READ` < `SERIALIZABLE` (Postgres runs the first as the second), and `ReadOnly` asks for less than `ReadWrite`. A server-default outer part is resolved as in “Decisions this design takes”, item 7.
6. **Failures callers see:**
   1. `PSQLException` for server errors, where Spring’s `DataAccessException` family appeared before; nothing in the workspace catches either. Its message is the server’s severity and message, without the Detail line (round 5, decision 3).
   2. Ours, each printing as a sentence:
      1. `RowLimitExceeded` and `RowNoLongerReadable`;
      2. `TransactionFailed` (the server aborted it), `TransactionRolledBack` and `TransactionDefinitionConflict`;
      3. `StatementCancelled`, and `CommitOutcomeUnknown` (`…; it may have committed`, code-style rule 41);
      4. `ConnectionNotAcquired` (naming the pool’s state), `ConnectionScopeEnded`, `ConnectionHeldByTransaction` and `SqlClientClosed`.
7. **Convention:** both modules use `sollecitom.kotlin-shared-database-adapter-conventions`, with pgjdbc and HikariCP as `implementation` dependencies.

## 2. Settings, URL options and the data source

> Goals: each setting is declared by the module that reads it, once. Every option given is honoured, or refused by name at start-up, all problems at once.

### Who declares what, and how unknown keys are decided

| Declarer (module) | Keys under `<root>` |
|---|---|
| `SqlConnectionConfiguration` (`sql-domain`) | `connection.url`, `authentication.username`, `authentication.password` |
| `PostgresConnectionConfiguration` (`sql-postgres-connection`) | `connection.timeout`, `connection.response.timeout`, `connection.login.timeout` (the timeout model), and the URL’s query options |
| `SqlAccessConfiguration` (`sql-postgres-access`) | `pool.maximum.size` (derived: 10, or the initial size if larger), `pool.acquire.timeout` (`10s`), `pool.initial.size` (`10`), `pool.minimum.idle` (`0`), `pool.idle.timeout` (`30m`, at least `10s`), `pool.maximum.lifetime` (`unlimited`, or at least `30s`), `statement.timeout` (`30s`), `transaction.idle.timeout` (`off`, or a duration), `socket.timeout` (`derived`: the statement timeout plus 10s, or a duration above the statement timeout), `fetch.size` (`1000`) |

1. **Composition.** `PostgresConnectionConfiguration` holds a `SqlConnectionConfiguration`, and `SqlAccessConfiguration` holds a `PostgresConnectionConfiguration`. Each exposes its own keys.
2. **Unknown keys are decided once, by the outermost declarer,** against the union of all three sets.
   1. `SqlConnectionConfiguration.options()` checks unknown keys against its own set (/Users/msollecito/coding/workspace/swissknife/modules/sql/domain/src/main/kotlin/sollecitom/libs/swissknife/sql/domain/SqlConnectionConfiguration.kt:51). Called by a composer, it would refuse the composer’s keys under `UnknownKeys.Refuse`.
   2. So change 4 gives `sql-domain` a read for composers that adds its problems without the unknown-key check, plus its key set. Composers never call `options()`.
   3. The client accepts all three sets. The migrator, on `PostgresConnectionConfiguration`, accepts the first two and treats the client’s keys as unknown under its root’s policy.
   4. Tests: under `UnknownKeys.Refuse`, the migrator’s `resolve` accepts `connection.response.timeout` and refuses a misspelt `connection.timout`. `SqlConnectionConfiguration.options()` keeps refusing keys outside its own set.
3. **No key is declared twice:** a test checks the union has no duplicate names.
4. **Cross-setting problems are start-up problems:**
   1. the timeout model’s checks 1 to 4;
   2. minimum idle above the maximum;
   3. an initial size above a configured maximum.

   HikariCP’s floors are refused too, never left to its silent resets: an idle timeout under 10 s and a lifetime under 30 s are reset to its defaults, and keepalive under 30 s is turned off.
5. **Lifetime is `unlimited` or a duration**, never 0, since R2DBC’s 0 meant “at once” and HikariCP’s means “never”.

### Every pgjdbc option, classified

> **Default transaction (29 December 2026, change 5 review):** `inTransaction {}` defaults to `TransactionDefinition.default` (it begins `READ WRITE`, and a defaulted inner call joins without the access check), because Spring sent `BEGIN READ WRITE` for every default transaction (it passes `isReadOnly()` as a plain boolean and r2dbc-postgresql appends it); `serverDefault` (a plain `BEGIN`) stays an explicit choice. The pool warm-up raises HikariCP’s minimum idle instead of holding connections.

> **Superseded (29 December 2026, owner’s correction: a library’s flaws get a safe default and one line of docs, not mechanisms).** URL options pass through to pgjdbc for every user; the classification below is kept as background only. Every user refuses: `connectTimeout`, `socketTimeout` and `loginTimeout` (the timeout model sets them from the three connection keys); `connectExecutor` and `connectExecutorArg` (connections open on virtual threads); `PGHOST`, `PGPORT`, `PGDBNAME` and `host`, `port`, `dbname` in any spelling (they would override the URL’s host part); and user information in the URL (pgjdbc reads it as part of the host). The client adds its own refusals in change 5: `logServerErrorDetail`, `readOnly` and `readOnlyMode`, and `statement_timeout` and `idle_in_transaction_session_timeout` inside `options`. Accepted as pgjdbc reads them: `user` and `password` in the query (the configured credentials win), an empty `ssl=` (verify-full), an `ApplicationName` over 63 bytes (Postgres keeps the first 63, documented).

pgjdbc 42.7.15 has 92 options: 18 accepted, 74 refused. The classification covers each exactly once, checked against `PGProperty.values()`, and a test fails on any name it doesn’t cover.

What can override an option downstream, read in each library’s code:

1. **HikariCP’s setup** (`PoolBase.setupConnection`) sets read-only (when the connection’s differs from `false`) and autocommit (when it differs from `true`). It sets isolation, catalog and schema only when its own settings for them are set, which the client never does. It runs `connectionInitSql`, and restores the network timeout it captured from the first connection.
2. **HikariCP’s return reset** restores only what was changed through its proxy. The client changes autocommit only.
3. **`connectionInitSql`** sets `statement_timeout` and `idle_in_transaction_session_timeout`.
4. **The client and its wrapper** set:
   1. `connectTimeout`, `socketTimeout`, `loginTimeout`, `connectExecutor` and `logServerErrorDetail=false` on the data source, and `ApplicationName` from code only when the URL doesn’t give one;
   2. the network timeout as each connection opens;
   3. `sslmode=disable` when neither `sslmode` nor `ssl` is given.

   Its `BEGIN` sends `SET TRANSACTION` only for explicit definitions.
5. **pgjdbc’s startup parameters** set `client_encoding`, `DateStyle`, `TimeZone` and `application_name`, all applied after `options`. They also set `search_path`, only when `currentSchema` is given. pgjdbc sets `extra_float_digits` after connecting on servers before 12.

The accepted options, with the two refusals the reviewers asked to see first:

| Option | What it controls | Overridden downstream? | Checked at start-up |
|---|---|---|---|
| `readOnly` | Marks each new connection read-only | **Yes**: HikariCP’s setup calls `setReadOnly(false)` (probed: writes succeed through the pool) | **Refused**, naming `TransactionDefinition` with `Access.ReadOnly` |
| `readOnlyMode` | How pgjdbc enforces `readOnly` | **Yes**, through `readOnly` (probed with `always`) | **Refused**, the same |
| `sslmode` | TLS mode | No. The client’s `disable` applies only when neither `sslmode` nor `ssl` is given | One of `getChoices()`, exactly |
| `ssl` | TLS shorthand: `true` means `verify-full` in both drivers | No. With no `sslmode`, `false` pins `disable`, where pgjdbc alone would choose `prefer`; with `sslmode` given, pgjdbc ignores `ssl` | `true` or `false` |
| `sslNegotiation` | Postgres-style TLS negotiation, or direct TLS | No | One of `getChoices()` |
| `ApplicationName` | The name operators see in `pg_stat_activity` and the server's logs | No: the client sets the service's name only when the URL gives none | Non-blank, at most 63 bytes (Postgres truncates beyond) |
| `sslrootcert` | The certificate authorities trusted | No | A readable file |
| `sslcert` | The client certificate | No | A readable file |
| `sslkey` | The client key | No | A readable file |
| `sslpassword` | The client key’s password | No | Not empty |
| `channelBinding` | SCRAM channel binding | No | One of `getChoices()` |
| `currentSchema` | `search_path` at start-up | No. HikariCP sets a schema only from its own setting (probed: `search_path` survives the pool) | Not empty |
| `options` | Server settings at start-up, as `-c name=value` pairs | **Some entries**, refused as listed below the table. Other entries survive (probed: `lock_timeout`, `default_transaction_isolation`) | Parsed as `-c name=value` pairs; refused names as listed |
| `targetServerType` | Which of several hosts to use | No | One of `getChoices()` |
| `loadBalanceHosts` | Random host order | No | `true` or `false` |
| `hostRecheckSeconds` | How long a host’s status is remembered | No | An integer, at least 0 |
| `tcpKeepAlive` | TCP keepalive | No | `true` or `false` |
| `tcpNoDelay` | Nagle’s algorithm off | No | `true` or `false` |
| `preparedStatementCacheQueries` | Statements cached per connection | No | An integer, at least 0. `-1` is refused, since pgjdbc reads it as no cache where R2DBC read unlimited |
| `preparedStatementCacheSizeMiB` | Memory for that cache | No | An integer, at least 0 |

**`options` entries refused**, each naming what replaces it:

1. **Overridden by pgjdbc’s startup parameters:** `TimeZone`, `application_name` and `DateStyle` (all three probed), and `client_encoding`.
2. **A duplicate:** `search_path` duplicates `currentSchema`. pgjdbc sends `search_path` only when `currentSchema` is set, and it then wins (probed).
3. **Overridden by `connectionInitSql`:** `statement_timeout` and `idle_in_transaction_session_timeout`.
4. **No effect at start-up:** `transaction_isolation`, `transaction_read_only` and `transaction_deferrable`, which apply only inside a transaction (probed: `-c transaction_isolation=serializable` left transactions read committed). The refusal names their `default_transaction_*` forms, which are accepted and apply to every server-default transaction (probed).
5. **`extra_float_digits`:** pgjdbc overrides it on servers before 12. On 12 and later it survives (probed), but a value of 0 or less makes floating-point text output lossy, and that’s the format the row API reads until pgjdbc switches a statement to binary. Refused on both counts.

The 74 refused options, each group’s reason in the refusal (`readOnly` and `readOnlyMode`, in the table above, are counted here once, in group 1):

1. **Set by the client, or overridden downstream (20):**
   1. `connectTimeout`, `socketTimeout`, `loginTimeout`, `connectExecutor`, `connectExecutorArg`, `logServerErrorDetail`;
   2. `readOnly`, `readOnlyMode`, `defaultRowFetchSize`, `adaptiveFetch`, `adaptiveFetchMinimum`, `adaptiveFetchMaximum`, `queryTimeout`, `cancelSignalTimeout`;
   3. `autosave`, `cleanupSavepoints`, `preferQueryMode`, `reWriteBatchedInserts`, `reWriteBatchedInsertsSize`, `maxResultBuffer`.

   Each names the key that replaces it, or the promise it would break (cursors, update counts, cancellation, backpressure, keeping row values out of messages).
2. **Redirecting the connection, or carrying credentials (7):** `PGHOST`, `PGPORT`, `PGDBNAME`, `service`, `user`, `password` and `replication`. The first four would redirect while `location` shows the original host.
3. **Loading a class named in configuration (9):** `sslfactory`, `sslfactoryarg`, `sslhostnameverifier`, `sslpasswordcallback`, `socketFactory`, `socketFactoryArg`, `authenticationPluginClassName`, `xmlFactoryFactory` and `classLoaderStrategy`. R2DBC’s `sslHostnameVerifier` maps to the third, so it’s on the owner’s list.
4. **Changing how values are encoded or named, which the row API relies on (10):** `allowEncodingChanges`, `binaryTransfer`, `binaryTransferEnable`, `binaryTransferDisable`, `stringtype`, `convertBooleanToNumeric`, `unknownLength`, `disableColumnSanitiser`, `quoteReturningIdentifiers` and `escapeSyntaxCallMode`.
5. **No need found yet (28).** No R2DBC option maps to any of them (checked against r2dbc-postgresql 1.1.4’s option names), so nothing that works today is refused. Each can be accepted later by adding its row above.
   1. Start-up and protocol: `assumeMinServerVersion`, `groupStartupParameters`, `protocolVersion`, `prepareThreshold`, `flushCacheOnDdl`, `databaseMetadataCacheFields`, `databaseMetadataCacheFieldsMiB`, `hideUnprivilegedObjects`;
   2. logging: `logUnclosedConnections`, `loggerFile`, `loggerLevel`;
   3. sockets: `localSocketAddress`, `receiveBufferSize`, `sendBufferSize`, `maxSendBufferSize`;
   4. TLS and authentication: `sslResponseTimeout`, `pemKeyAlgorithm`, `requireAuth`, `scramMaxIterations`;
   5. GSS and Kerberos: `gssEncMode`, `gsslib`, `gssResponseTimeout`, `gssUseDefaultCreds`, `jaasApplicationName`, `jaasLogin`, `kerberosServerName`, `sspiServiceClass`, `useSpnego`.

R2DBC names are refused, naming the pgjdbc name or key that replaces them (the owner’s list, items 2 to 4). Any other name is refused in the same refusal, with the nearest accepted name suggested.

**The data source** is built with `PGSimpleDataSource.setURL` from the whole URL, so a multi-host URL keeps every host. Then the accepted options, the pinned defaults and the client’s own properties are applied, and the data source is wrapped as the timeout model describes. Logs use `SqlConnectionOptions.location`, which keeps every host and leaves out user info and query (swissknife branch `migrator-log-redaction`, cdcd831).

### The Flyway hook

1. **`sql-migrator-flyway`** (/Users/msollecito/coding/workspace/swissknife/modules/sql/migrator/flyway/src/main/kotlin/sollecitom/libs/swissknife/sql/migrator/flyway/FlywayDatabase.kt) stays free of Postgres, checked by a build test (round 5, decision 7).
   1. `FlywayDatabase` keeps `configure(configuration)` and gains `fun dataSource(): DataSource`.
   2. `SqlDatabaseMigrator.flyway(database, locations)` takes no connection options, and logs the database, whose `toString` prints its `location`.
2. **`ResolvedPostgresConnection`** is declared in `sql-postgres-connection` (package `sollecitom.libs.swissknife.sql.postgres.connection`). It holds the validated options and timeouts. `dataSource(networkTimeoutOnceOpen)` builds the wrapped data source, where `networkTimeoutOnceOpen` is `None` or a duration. Both of its factories run the same checks and refuse every problem at once:
   1. `PostgresConnectionConfiguration(root).resolve(environment, applicationName)`;
   2. `ResolvedPostgresConnection.of(options, settings, applicationName)`, with no environment.
3. **`FlywayDatabase.postgres(connection: ResolvedPostgresConnection)`** in `sql-postgres-migrator-flyway` replaces today’s `FlywayDatabase.postgres` value. Its data source uses `networkTimeoutOnceOpen = None`, so long migrations survive, as today. That module gains `sql-postgres-connection`.
4. **Container side:** `PostgresDockerContainer.resolvedConnection(applicationName)` in `sql-postgres-container` uses the second factory. `startAndApplyMigrations` (/Users/msollecito/coding/workspace/swissknife/modules/sql/postgres/test/utils/src/main/kotlin/sollecitom/libs/swissknife/sql/postgres/test/utils/PostgresContainerMigrationUtils.kt:15) passes `FlywayDatabase.postgres(resolvedConnection(…))`.
5. **A bad option refuses start-up before Flyway runs.** This also ends today’s failure where a URL carrying `connectTimeout=PT5S`, which the configuration accepts, makes pgjdbc refuse to connect (probed in round 2).

## 3. How it behaves

> The defects the reviewers reproduced on the spike are fixed here, each with a test in section 5 that fails without its fix.

1. **One hand-over protocol, an atomic slot.**
   1. A blocking step that produces a resource (a connection from the pool, a statement, a cursor) runs as a task.
   2. On success the task calls `slot.getAndSet(resource)`. If what it gets back is the abandoned mark, the caller has left, and the task closes the resource itself.
   3. A cancelled caller, or one whose acquire deadline passed, calls `slot.getAndSet(ABANDONED)` under `NonCancellable`. If what it gets back is a resource, it releases it. Exactly one side sees the other’s value.
   4. Pool acquisition uses the slot too, and is never interrupted: interrupting a virtual thread during HikariCP’s `isValid` closes a healthy socket.
   5. COMMIT runs under `NonCancellable`. A commit that fails with an I/O error raises `CommitOutcomeUnknown`, saying it may have committed.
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
7. **Timeouts on an open connection, and how long a cancelled caller waits.**
   1. Statement and idle-in-transaction timeouts are set by `connectionInitSql`.
   2. Reads are bounded by `socket.timeout`, set as the connection opened (the timeout model).
   3. A caller cancelled during a statement waits until the statement returns. That’s about a round trip on a healthy server, and up to the socket timeout on an unreachable one: 40 s with the defaults.
   4. SQL that raises `statement_timeout` itself is outside this promise, and the README says so.
8. **Pool warm-up follows today’s rule.** Reactor Pool 1.0.8 opens connections up to `max(minimum idle, initial size)` whenever a borrower finds no idle connection and fewer than that many are live (read: `SizeBasedAllocationStrategy.getPermits`). That covers first use and the first acquisition after idle eviction.
   1. The pool opens nothing at start.
   2. When an acquisition finds no idle connection and fewer than that target live (read from `HikariPoolMXBean`), the client starts one background warm-up, if none is running.
   3. The warm-up borrows and returns connections on virtual threads, a wave at a time, until the pool holds the target, a wave adds none, or the login timeout passes.
   4. Each borrower returns its connection at once, so a caller is never held back by the warm-up. HikariCP opens connections one at a time, so warming 10 takes about 10 logins in sequence.
   5. Idle connections beyond `pool.minimum.idle` close after `pool.idle.timeout`. HikariCP’s housekeeper checks every 30 s, as today’s pool’s eviction does on its own interval.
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
| TLS with neither `ssl` nor `sslmode`, or `ssl=false` alone | The client: `disable`. The migrator: the driver’s `prefer` | The client: `sslmode=disable` pinned, as R2DBC did. The migrator: the driver’s `prefer`, as before. Each user states its default (`PostgresSslMode`); k is computed from the mode that applies, the default included | Kept |
| `ssl=true` alone | `verify-full` (read: r2dbc-postgresql `enableSsl()`) | `verify-full` | Kept |
| Isolation of a default transaction | Plain `BEGIN`: the role’s or database’s default | Plain `BEGIN` (`Isolation.ServerDefault`) | Kept, pinned by a test with a role defaulting to serializable |
| Server error messages | The server’s message field alone (read; pinned in section 8) | `SEVERITY: message`; Detail, Hint, Position and Where stay in `getServerErrorMessage()` | Kept: no row values from Detail in messages or logs |
| Application name | `r2dbc-postgresql`, or the URL’s `applicationName` | The URL’s `ApplicationName` when given, otherwise the service’s or migrator’s name | Strictly better: operators see which service holds a session by default, and the URL can still set it (owner, 29 December 2026) |
| Session time zone | The JVM’s, unless the URL’s `timeZone` sets another | The JVM’s: pgjdbc always sends it | Owner’s list, item 4 |
| Opening a connection beyond TCP connect | Unbounded | Silence bounded by `connection.response.timeout` (2 s); the whole opening by `connection.login.timeout` (15 s) | The login bound is strictly better, flagged; the response bound is a trade-off, owner’s list item 13 |
| The migrator’s TCP connect | pgjdbc’s default 10 s: the migrator passes the URL to Flyway, and the `connection.timeout` key never reaches pgjdbc, and the URL form `connectTimeout=PT5S` breaks the connection | The configured `connection.timeout`, 5 s by default | Strictly better, flagged: the setting now does what it says |
| Reads on an open connection | Unbounded | The client: `socket.timeout`. The migrator: unbounded | The client’s is new and needed for cancellation; the migrator’s is kept |
| Prepared-statement cache | Unlimited | 256 queries and 5 MiB per connection (pgjdbc’s) | Trade-off, flagged. It bounds memory under SQL that inlines values (`LIMIT n`), at the cost of re-preparing statements beyond the 256th |
| Pool warm-up, idle eviction, lifetime | Up to `max(minimum idle, initial size)` whenever a borrower finds nothing idle; 30 min; none | The same rule (section 3, item 8) | Kept |
| Contradictory pool sizes | Refused once the pool is built | Refused at start-up, named | Kept, found earlier |
| HikariCP keepalive | None | Off | Kept |
| Checking a connection before lending it | Local check | A round trip for a connection idle over 0.5 s (HikariCP can’t turn this off per pool) | Trade-off, flagged. The spike’s load kept connections busy, so its numbers say little about this cost |
| Acquire timeout | Twice the configured value (r2dbc-pool’s hidden `acquireRetry` of 1, measured) | The configured value, as /Users/msollecito/coding/workspace/swissknife/modules/sql/domain/README.md:7 promises, including values under 250 ms; the failure names the pool’s state | Strictly better, flagged |
| A login slower than a caller’s acquire timeout | The caller fails | The caller fails; the login carries on and serves the pool | Kept for the caller, strictly better for the pool |
| Connecting to a multi-host URL | Not checked for R2DBC | The timeout model: a shared TCP budget, check 1, failover after a silent host | Owner’s list, item 12. Nothing in the workspace uses more than one host |
| Connect threads | Netty event loops | Virtual threads (pgjdbc’s default would be a platform thread per connection, leaked while a host is silent) | Strictly better than pgjdbc’s default |
| Statement timeout | None | `30s` | The owner required it |
| A transaction inside `withConnection` | Takes a second connection | Reuses the held one; outer-scope calls fail fast while it runs | Strictly better, flagged: no two-connection deadlock on a full pool |
| A joined transaction with a different definition | Joins silently | Joins unless it asks for more; refused if it does | Owner’s list, item 11 |
| A cancelled statement that aborted the transaction | The client carries on; each later statement fails on the server | Rollback-only at once; later statements fail | Owner’s list, item 10. It matches what the server has already done |
| A cancel that lands after its statement finished | The transaction continues | The same | Kept |
| A commit after a statement failed on the server | Fails: Spring’s `PessimisticLockingFailureException`, “The database returned ROLLBACK” | Fails with `TransactionFailed` | Kept (settled by change 4’s experiment) |
| Explicit nested `setRollbackOnly()` | Ignored; rows commit | Whole transaction rolls back, commit fails | Strictly better, flagged (decision 5) |
| Nested exception caught by the outer call | Inner writes commit | The same | Kept, pinned by a test |
| A commit failing with an I/O error | A data-access error | `CommitOutcomeUnknown`, saying it may have committed | Strictly better |

### Code API

| Today | After | Verdict |
|---|---|---|
| `newClient(environment, customize)`, `newClientOptions` | `newClient(environment, applicationName, dispatcher)`, `clientSettings(environment)` | Kept through typed settings. The customiser’s only user is swissknife’s own test |
| `createR2dbcClient`, `createPooledR2dbcClient` | `PostgresDockerContainer.newSqlClient()` in the container test kit, closed by its owner, one per test class | Kept |
| `WithSqlConnectivity`, `String.execute` | `query`, `update`, `updateEach` on `SqlOperations` | Kept |
| `inTransaction(TransactionDefinition)` with `ReactiveTransaction`, returning `T?` | `inTransaction(definition) { … }` with `SqlTransaction`, returning `RESULT` | Kept: rollback-only stays. Propagation and timeout as decisions 1 and 4. `isNewTransaction`, `isCompleted`, `isReadOnly` and the name have no users: owner’s list, item 9 |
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
| Cancelled waiters don’t starve live callers | Pool of 2, both held; cancel 200 callers waiting to acquire; release one connection; a live caller gets it within 100 ms (probed: 16 ms) | Abandoned tasks keep what they get: the live caller times out |
| The acquire failure names the pool’s state | On an exhausted pool, with acquire timeouts of 100 ms and of 500 ms: each fails with `ConnectionNotAcquired` within 50 ms of its timeout, naming total, active, idle and waiting | |
| A slow login serves the pool | A 100 ms acquire timeout, and the server’s first bytes held 1.5 s (Toxiproxy latency): the first caller fails at about 100 ms; within 3 s the pool holds connections, and a later caller gets one at once. The data source’s login timeout is still 15 s after HikariCP starts | No wrapper: HikariCP’s 1 s login timeout, and no connection ever opens |
| Failover past a silent host, at the defaults | Two hosts, the first silent (Toxiproxy `timeout` toxic), all timeouts at their defaults: a connection opens in about 2 s. The same with `sslmode=prefer`: it opens in about 4 s, 2 × the response timeout, as pgjdbc retries the silent host without TLS | No response timeout: the attempt fails at the login timeout |
| The connect budget’s margin | A three-host URL with `connection.timeout=5s` and `connection.response.timeout=3s` is refused at start-up by check 1, naming both values, and so is a two-host URL with `sslmode=prefer` and `connection.response.timeout=3s` (k = 2). A loopback connect fits in pgjdbc’s 1 ms floor, so the failure the check prevents can’t be shown locally; the probe above shows it with a packet-dropping host | |
| A trickling server, and connect threads | Toxiproxy `slicer` and latency toxics make opening outlast the login timeout without any read exceeding the response timeout: the attempt fails at the login timeout, and the pool opens connections once the toxics go. Afterwards no thread named `PostgreSQL JDBC driver connection thread` remains, and `DriverManager.getLoginTimeout()` stays 0. Only here does the login timeout end an attempt: against a silent host the response timeout always fires first (check 2) | Default connect executor: the platform thread stays blocked on the trickling socket |
| Network timeout once open | Through the client, `pg_sleep(response timeout + 2 s)` succeeds and a statement outlasting `socket.timeout` fails. Through the migrator and through `startAndApplyMigrations`, a migration running `pg_sleep(response timeout + 2 s)` succeeds | Open connections left on the response timeout: both sleeps fail |
| Cancellation during COMMIT | Toxiproxy delays the COMMIT; cancelling then still commits (or reports `CommitOutcomeUnknown` on a cut connection) and leaves no session | |
| A failed transaction never reports committed | `runCatching` around a failing insert inside `inTransaction` fails with `TransactionFailed`, and no rows exist | Spike code: success with 0 rows |
| Transactions belong to their client and object | Two clients: the second’s write commits even when the first’s transaction rolls back. A `SqlTransaction` used from another coroutine’s context still writes in its own transaction | Shared key: it rolls back |
| Isolation | For a role whose `default_transaction_isolation` is serializable, `serverDefault` runs serializable and an explicit `READ_COMMITTED` runs read committed (`SHOW transaction_isolation`) | `serverDefault` as explicit read committed: the first check fails |
| Joined definitions | A read-only call inside a read-write transaction joins and reads its writes. A serializable call inside a read-committed one, and a read-write call inside a read-only one, are refused with `TransactionDefinitionConflict`. An explicit serializable call inside a server-default transaction joins for the serializable role, and is refused for a role defaulting to read committed | |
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
| Error messages | A unique violation’s `PSQLException` message has no `Detail` line and no key values; `getServerErrorMessage().detail` still has them | Detail left on: the values appear |
| Streams: memory and backpressure | In `sql/postgres/access/test/performance`, its own source set and task: 400 MB through a 256 MiB heap stays flat; at most three fetches produced while the collector pauses (spike) | No cursor: out of memory; all rows produced |
| Cancellation reaches the server | `pg_sleep(30)` cancelled in a bounded read, a stream, an update and a batch: under 2 s, gone from `pg_stat_activity` (spike) | No `Statement.cancel()`: 20 s timeout |
| Settings | Statement timeout (57014 within bound); idle-in-transaction timeout (a stalled stream fails, its session ends); socket timeout (a container paused mid-query fails within bound); fetch size; each floor and each cross-setting problem refused, all at once; whole seconds enforced; no key declared twice | |
| Unknown keys | Under `UnknownKeys.Refuse`, the migrator’s `resolve` accepts `connection.response.timeout` and refuses a misspelt key; the client accepts all three key sets; `SqlConnectionConfiguration.options()` still refuses keys outside its own set | Composer calling `options()`: the first check fails |
| Pool warm-up | First use opens `pool.initial.size` connections within 2 s against the local container, and a caller during warm-up waits no more than one login. With a 10 s idle timeout the pool shrinks to 0 after HikariCP’s housekeeping (within 45 s), and the next acquisition warms it back to the initial size | No warm-up: one connection after first use |
| URL options | Every `PGProperty` name classified. Each refused name refused with its group’s reason. Each accepted option with a bad value refused (`ssl=`, `ssl=yes`, `sslmode=required`, `sslNegotiation=tls`, `hostRecheckSeconds=x`, an unreadable `sslrootcert`). Each refused `options` entry refused naming its replacement, and R2DBC’s `options=a=b;c=d` refused showing `-c a=b -c c=d`. `sslMode=require` refused naming `sslmode`. `ssl=false` connects without TLS (`pg_stat_ssl`); `ssl=true&sslmode=require` connects with TLS. `currentSchema` reaches `search_path` through the pool. A two-host URL connects. Unknown names in one refusal with suggestions | Enforcement bypassed: the refused-name tests fail. A name dropped from the classification: the classification test fails |
| Flyway | A bad option refuses start-up before Flyway runs; `connection.timeout` reaches the migrator’s data source; `startAndApplyMigrations` runs on a container’s resolved connection; a build test fails if `sql-migrator-flyway`’s compile or runtime classpath holds `org.postgresql` or any `sql-postgres-*` module | A Postgres dependency added to the generic module: the build test fails |
| Parser | Differential against `Parser.parseJdbcSql`: nested comments, `$$…$$`, `$tag$…$tag$`, `E'…\'…'`, `a$b$c`, `arr[lo:hi]`, `arr[:x]`, `ARRAY[:a, :b]`, `::`, `?`; duplicate and mixed bindings refused | |
| Values | Typed nulls into `jsonb`, `uuid` and `timestamptz`; `int4` as `Long`; `jsonb` as text; `Instant` both ways | |
| Readiness and ported client tests | Today’s `PostgresClientAndCheckTests` and `PostgresReadinessCheckTests`, ported. Doubled acquire waits flip to exact; the customiser test becomes typed settings | |
| Real users | Element’s two repository specifications on the JDBC repositories; HikariCP absent from the migrator’s runtime classpath | |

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
      1. the option classification and its test, with the generic value pass and the pinned defaults (`logServerErrorDetail=false` included);
      2. the three connection timeouts with their checks, the wrapped data source and `VirtualThreadConnectExecutor`;
      3. `ResolvedPostgresConnection` with both factories.
   2. `sql-domain` gains its read for composers and its key set.
   3. `FlywayDatabase.dataSource()`, `FlywayDatabase.postgres(connection)` and the migrator on them, with the generic module’s classpath test.
   4. `PostgresDockerContainer.resolvedConnection(…)`, and `startAndApplyMigrations` on it.
   5. It reads `connection.timeout` through `sql-domain`’s existing key, refusing values that aren’t whole seconds, so no key moves yet.
   6. One reviewer.
5. **swissknife: `sql-postgres-access`, and the R2DBC modules deleted, in one release.**
   1. The client and its settings, with `connection.timeout` moved into `PostgresConnectionConfiguration`.
   2. `TransactionDefinition` with its server-default cases, `selectPage` on `SqlClient`, and the performance-test module.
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
   6. The migrator starter, /Users/msollecito/coding/workspace/element-service-example/content/migrator/postgres/starter/src/main/kotlin/sollecitom/services/example/database/postgres/migrator/starter/Starter.kt:
      1. builds `PostgresConnectionConfiguration(root = ServiceProperties.postgresConfigurationRoot)`;
      2. resolves it with its own name;
      3. passes `FlywayDatabase.postgres(connection)`.

      Its `build.gradle.kts` gains `sql-postgres-connection`, and gets neither `sql-postgres-access` nor HikariCP.
   7. The catalog: /Users/msollecito/coding/workspace/element-service-example/gradle/libs.versions.toml:39 and :45; line :41, the pagination utils, stays.
   8. IMPROVEMENTS.md.

**Interactions.** Change A has landed, so the catalog entry to delete is `spring-r2dbc`. Its `catchingFailures` doesn’t conflict, since the client catches only `SQLException` and `CancellationException`. The log redaction (`location`) lands before change 4.

## 7. Risks, each with its fix

1. **Resource leaks on cancellation:** the one-slot hand-over, with deterministic and stress tests.
2. **A slow collector holds a connection and a transaction:** streams exist only on transactions, and `transaction.idle.timeout` ends a stalled one. It defaults to `off`, today’s behaviour, and the README recommends it for services that stream to slow consumers.
3. **Concurrent statements and cancellation crossing statements:** one mutex per connection, with cancellation registered under it.
4. **An unreachable, silent or trickling server:** the timeout model, with its checks and a walk-through of each case, and a stated bound on how long a cancelled caller waits.
5. **Something downstream silently undoing an option:** the classification table, which accepts an option only when nothing overrides it, and its test.
6. **Lexing mistakes:** pgjdbc’s lexer, and a differential test.
7. **The architecture check weakening once the SQL libraries stop leaking:** the two role rules, and the build test keeping the generic Flyway module free of Postgres.
8. **Owned code, about 900 lines with the fixes:** a test that fails without each subtle part, and two reviewers on the client change.

## 8. Settled by scratch experiments on today’s stack, inside change 4

1. Typed nulls into `jsonb`, `uuid` and `timestamptz`.
2. A commit after a failed statement failing: settled in change 4, today’s stack already fails it (audit table).
3. What today’s R2DBC exception message contains for a unique violation: the server’s message field alone, as `ExceptionFactory` reads, with no Detail line.

Pool warm-up and what `ssl=true` selects were settled by reading Reactor Pool’s and r2dbc-postgresql’s source. Measurements on small machines and with TLS remain open from the spike.
