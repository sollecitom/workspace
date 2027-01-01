# K9: YAML configuration in its own module, so Jackson 2 leaves the images that don't read YAML

> **In short:** swissknife's `configuration-http4k` reads YAML files through `http4k-format-jackson-yaml`. That brings
> Jackson 2, SnakeYAML and `kotlin-reflect` (about 7.5 MB of jars) into every image that builds its configuration with
> `StandardEnvironment`, although none of the workspace's starters reads a YAML file.
>
> The change:
>
> 1. **YAML reading moves to a new module, `configuration-yaml`,** which only YAML users depend on. It reads the same
>    YAML the same way, with the same parser and mapper.
> 2. **`StandardEnvironment` takes its extra sources as `sources: List<Environment>`,** first wins, with the same
>    precedence as today. The YAML module turns a file, a resource or a stream into such a source.
> 3. **A YAML source that can't be read as configuration is refused as a `ConfigurationRefused`** naming the source and,
>    where SnakeYAML or Jackson locates the problem, its line and column. Today it throws the parser's own exception, or
>    a `NullPointerException`.
> 4. **A build check keeps Jackson, YAML and `kotlin-reflect` off `configuration-http4k`'s runtime classpath.**
>
> **What callers see:** the four starters pass no files, so they change nothing, and their images lose the YAML jars.
> The migrator images lose all 7.5 MB, and the service images only the jars YAML alone needed, since they get Jackson 2
> from other dependencies. A caller that reads YAML adds `configuration-yaml`, an import, and turns its files into
> sources.
>
> **The owner's decisions** (below): an empty YAML document reads as no settings, and two keys in one file that name
> the same setting are refused.

## Decisions taken

The review left two choices to the owner, and both are taken.

1. **An empty file, a comment-only file and a `null` document read as no settings.** Today the first two throw
   Jackson's `MismatchedInputException`, and a document that is just `~` or `null` throws a `NullPointerException`.
   YAML treats an empty stream as a valid document, and a file with every line commented out is a normal state. A
   required setting still fails, as a `MissingValue`, so nothing that matters is silently accepted.
2. **Two keys in one file that name the same setting are refused,** such as `server_port: 1` beside
   `server: {port: 2}`. The refusal is a `ConfigurationRefused` with a new `ConfigurationProblem.SetTwiceInSource`,
   naming the source and both keys as the file spells them (the code's review round: `SetTwice` names no source, and
   adding one would change a published type's constructor). Today the flattened pairs go through `java.util.Properties`, and http4k
   folds them in `Hashtable` order, so the hash decides which one wins, not the file. Refusing an arbitrary result
   costs nobody a working configuration.

## Why

1. **What it costs.** On the element migrator's classpath, `http4k-format-jackson-yaml` brings these jars, and nothing
   else on that classpath needs them:

   | Jar | Bytes |
   |---|---|
   | `kotlin-reflect` 2.5.0 | 3,954,288 |
   | `jackson-databind` 2.22.3 | 1,709,604 |
   | `jackson-core` 2.22.3 | 594,776 |
   | `snakeyaml` 2.7 | 332,460 |
   | `jackson-module-kotlin` 2.22.3 | 254,274 |
   | `http4k-realtime-core` 6.61.0.0 | 246,540 |
   | `http4k-format-core` 6.61.0.0 | 105,452 |
   | `http4k-format-jackson` 6.61.0.0 | 103,304 |
   | `jackson-annotations` 2.22 | 84,211 |
   | `jackson-dataformat-yaml` 2.22.3 | 62,996 |
   | `http4k-format-jackson-yaml` 6.61.0.0 | 59,322 |
   | **Total** | **7,507,227 (about 7.5 MB)** |

2. **`kotlin-reflect` comes only through `jackson-module-kotlin`.** I checked the published metadata of every Kotlin
   library on the migrator's classpath:
   1. `jackson-module-kotlin` 2.22.3 depends on it at compile scope;
   2. no http4k 6.61.0.0 POM does;
   3. no swissknife 1.0.106 POM or Gradle module does, except `test-utils`, which isn't in an image;
   4. `json-sKema` 0.33.0 and `kotlinx-datetime` don't.

   The Java libraries there don't depend on Kotlin, so `kotlin-reflect` leaves with Jackson 2.
3. **The CVE surface.** Jackson 2's `databind` has the longest CVE history of any library here: mostly
   deserialisation gadgets that need polymorphic typing, which we don't enable, plus recurring denial-of-service fixes
   for deep nesting. SnakeYAML had the constructor flaw of 2022 (CVE-2022-1471), which Jackson's YAML module never
   reached, and nesting and size fixes before 2.0. Each finding still costs a triage in every image that carries the
   jar. An image that doesn't read YAML shouldn't carry them.
4. **Who reads YAML today.** Nobody in the workspace. Three starters call `StandardEnvironment()` with no files:
   element's service and migrator, and modulith's service. Modulith's migrator declares the module but has no code yet.
   Only the module's own tests call `fromYaml` or pass files. pillar, examples and lattice don't use the module.

## The change

### 1. `configuration-http4k`: sources instead of files

```kotlin
object StandardEnvironment {
    operator fun invoke(sources: List<Environment> = emptyList(), defaultConfiguration: Environment = Environment.EMPTY): Environment
    operator fun invoke(sources: List<Environment>, defaultConfiguration: Environment, jvmProperties: Properties, variables: Map<String, String>): Environment
}
```

1. **Precedence is unchanged:** `sources`, the earlier winning, then JVM properties, then environment variables, then
   `defaultConfiguration`. Each source joins the same http4k `overrides` chain the files join today, by its keys and
   values, as `defaultConfiguration` already does.
2. **Key conversion is unchanged.** http4k's `convertFromKey` and swissknife's `normalisedConfigurationName` both
   lower-case, locale-independently, and turn `.` and `_` into `-`. So a source's keys name the same settings a file's
   did.
3. **A key a source lists but has no value for is skipped,** instead of failing with a `NullPointerException` on
   `source[it]!!`. Now that a source can be any `Environment` (a store, say), that can happen. Defaults get the same
   treatment.
4. **`sources` is a list of `Environment`s,** not of files. Its role is “where else this process's configuration
   comes from”, so a YAML file, a secrets store or a test's map all fit without changing the signature.
5. **What leaves the module:** `fromYaml`, `fromYamlResource`, the YAML flattening, the file-taking entry point (which
   moves to the YAML module), and the `http4k-format-jackson-yaml` and `resource-utils` dependencies.

### 2. `configuration-yaml`: the same YAML, read the same way

A new module, `modules/configuration/yaml`, package `sollecitom.libs.swissknife.configuration.yaml`. It depends on
`configuration-http4k` (for `StandardEnvironment`), `http4k-format-jackson-yaml` and `resource-utils`. Jackson 2 and
SnakeYAML reach its compile classpath through http4k's POM, at compile scope, so it declares neither: http4k alone
sets their versions, and a comment in the build file says so.

```kotlin
fun StandardEnvironment.fromYamlFile(path: Path): Environment
fun StandardEnvironment.fromYamlResource(resourceName: String): Environment
fun StandardEnvironment.fromYaml(input: InputStream, source: String): Environment
operator fun StandardEnvironment.invoke(additionalExternalConfigFiles: List<File>, defaultConfiguration: Environment = Environment.EMPTY): Environment
```

1. **The same parser, the same mapper and the same flattening.** http4k's `JacksonYaml` reads the text, with its own
   settings (`USE_BIG_DECIMAL_FOR_FLOATS`, `USE_BIG_INTEGER_FOR_INTS`), and the result is flattened as today:
   1. nested keys are joined with `.`;
   2. lists become their items' values joined with `,`;
   3. `null` becomes the empty string;
   4. every scalar becomes its `toString()`.
2. **The document is read as `Any?`,** through the same `JacksonYaml`, and then classified by what comes back:
   1. a map is the settings;
   2. `null` is an empty, comment-only or `null` document, which holds no settings;
   3. anything else is refused: its top level isn't a map of settings.

   It isn't read as a tree (`readTree`), since Jackson 2's node factory can strip trailing zeros from a decimal, which
   would change values.
3. **Two keys that name the same setting are refused,** as `SetTwiceInSource`, once the document is flattened and
   before anything is returned. When the two spellings are equal (`a.b: 1` beside `a: {b: 2}`), it says “'a.b' is set
   twice in 'the source': set it once”. Keys are compared by swissknife's normalised name, the same one every lookup uses.
4. **It returns a swissknife `Environment`,** so the module needs nothing of http4k's `Environment`.
5. **The calls keep their shape:** `StandardEnvironment.fromYaml…` become extensions of the same object, so a caller
   adds the dependency and an import.
6. **The file-taking entry point stays, in the YAML module,** as a convenience over `fromYamlFile`, under the owner's
   rule (below). `StandardEnvironment(files, defaults)` is an extension `invoke`, and it's
   `StandardEnvironment(files.map { StandardEnvironment.fromYamlFile(it.toPath()) }, defaults)`. The reviewer compiled
   the overloads with Kotlin 2.5.0, without warnings:
   1. `StandardEnvironment()`, `StandardEnvironment(emptyList())` and a list of sources resolve to the member;
   2. a list of files, with or without defaults, resolves to the extension;
   3. the member test overload, with `jvmProperties` and `variables`, takes sources, so code passing files there maps
      them with `fromYamlFile` (section 5).
7. **`fromYaml` takes a `source` name,** used only in the refusal below. A stream has no name of its own.
   `fromYamlFile` passes the file's path, and `fromYamlResource` the resource's name.
8. **`fromYamlFile` is new,** and takes a `Path`. Today a file was read only inside `StandardEnvironment`.
9. **Text is read as UTF-8,** not in the platform's charset as today, and `fromYaml` closes the stream it's given, as
   today. Its KDoc says both.

### 3. A source that can't be read is refused as configuration

Today, a malformed file throws whatever the parser throws: a Jackson 2 exception for bad YAML, a mismatch for a
document whose top level isn't a map, or a `NullPointerException` for a `null` document. A missing file throws
`FileNotFoundException`. A missing resource throws `IllegalArgumentException` from `ResourceLoader.resolve`, and a
resource named as a URL fails only when it's opened. None of these is a `ConfigurationRefused`, so a starter's
configuration failure looks unlike every other one.

1. **The problem** is a new case, `ConfigurationProblem.UnreadableSource(source, reason, line, column)`. It isn't
   `NotAccepted`, which names a setting: its “a file that can't be read” means a setting whose value is a file. A
   source isn't a setting, and line and column have no place in `NotAccepted`.
2. **The reason is a closed type,** an enum inside `UnreadableSource`, so the compiler keeps the rule that the
   refusal never carries the parser's text:
   1. `NOT_YAML`: it isn't valid YAML;
   2. `NOT_A_MAP`: its top level isn't a map of settings;
   3. `TOO_LARGE`: it's over the parser's limits: Jackson's on size or nesting (`StreamConstraintsException`), or
      SnakeYAML's 3,145,728 code points, counted before parsing, since SnakeYAML refuses that as if it weren't YAML;
   4. `NOT_FOUND`: there's no file or resource there;
   5. `CANNOT_OPEN`: the file or resource is there but can't be opened or read.
3. **It prints as** `'config/service.yml' can't be read as configuration at line 3, column 1: it isn't valid YAML`.
   Line and column are absent when no one locates the problem.
4. **Line and column come from SnakeYAML's problem mark** when the failure is caused by a `MarkedYAMLException`,
   1-based (the mark is 0-based). Only for other Jackson failures do they come from Jackson's `JsonLocation`. Jackson
   wraps a SnakeYAML error with the parser's current location, which is the end of the last good event, not the
   problem. The reviewer's probe, with each problem on line 3:

   | Problem | Jackson's location | SnakeYAML's problem mark |
   |---|---|---|
   | a tab-indented line | 2:7 | 3:1 |
   | an unclosed flow sequence | 3:11 | 4:1 |
   | “mapping values not allowed” | 3:10 | 3:10 |
   | a bad indent | 3:4 | 3:4 |

   Naming the wrong line is worse than naming none. `MarkedYAMLException` reaches the module's compile classpath with
   SnakeYAML, through http4k.
5. **The parser's message is never printed, and no cause is attached.** The parser's messages quote the file's text: SnakeYAML's include the line's snippet, and
   a top-level scalar's mismatch quotes the value. Any logger prints a cause chain, so a secret in the file would
   reach the logs. The right line and column, and the reason, are enough to find the problem.
6. **Each source is refused on its own.** A caller reading several files, one `fromYamlFile` at a time, learns of the
   first unreadable one only. The configuration rule names every problem at once, so a caller with several files would
   need its own loop to collect them. There is no such caller today, so this is left until there is.
7. **Tests** (in `configuration-yaml`):
   1. bad YAML is refused naming the file, the problem's line and column, and the message doesn't contain that line's
      text, which holds a secret-looking value. The test covers the tab-indented line and the unclosed flow sequence,
      the two cases where Jackson's location is wrong, and one where both agree;
   2. a top-level list and a top-level scalar are each refused as `NOT_A_MAP`, without the scalar's value in the
      message;
   3. an empty file, a comment-only file, a `~` document and a `null` document each read as no settings, and a
      required setting then fails as `MissingValue`;
   4. two keys naming the same setting (`server_port` and `server.port`) are refused as `SetTwiceInSource`, naming the
      source and both keys, and one key written twice says to set it once;
   5. a missing file, a missing resource and a resource named as a URL with nothing there are each refused as
      `NOT_FOUND`, and a directory read as a file as `CANNOT_OPEN`;
   6. a document over Jackson's nesting limit, and one over SnakeYAML's code-point limit, are each refused as
      `TOO_LARGE`;
   7. through the file-taking entry point, a malformed second file is refused naming that file.

### 4. The build check

`configuration-http4k` gets a check, wired into `check`. It refuses, on its runtime classpath (what images get, without
test or `compileOnly` dependencies):

1. any component of `com.fasterxml.jackson` or a group under it, which covers Jackson 2's groups and its BOM;
2. `org.yaml` and `org.snakeyaml`, so YAML parsers are refused wherever they come from;
3. `org.jetbrains.kotlin:kotlin-reflect`, the largest jar in the table above.

Jackson 3's annotations also live in `com.fasterxml.jackson.core`, so the message says “Jackson, YAML or
`kotlin-reflect`”, and to read YAML through `configuration-yaml`. It's built like `sql-migrator-flyway`'s
`verifyNoDatabaseSpecificDependencies`: a walk of the resolved graph, with the offenders as an input property. Its
evidence is one run with `http4k-format-jackson-yaml` added back, the realistic regression, recorded with its failing
output.

### 5. Tests that move, and tests that pin behaviour

1. **`configuration-http4k`:**
   1. precedence: two sources and a variable, with the first source winning;
   2. unknown keys found in a source, a JVM property and a variable;
   3. a source's key and a variable's key name the same setting;
   4. a source listing a key with no value: the key is skipped.
2. **`configuration-yaml`:**
   1. the three file tests in `ConfigurationTests` today move here and call the member test overload with
      `files.map(StandardEnvironment::fromYamlFile)`, with their assertions unchanged;
   2. new tests pin the flattening, so “the same values” is proven, not asserted, checked key by key against the pairs
      today's code gives for the same file: nested maps, a list, a `null`, a boolean, a float with a trailing zero
      (`1.50`), an exponent (`1e3`) and an integer larger than a `Long`. The last three would change silently if the
      mapper were swapped or the document read as a tree;
   3. duplicate keys in one map: the later wins, as today, since the parser keeps the last.

### 6. Docs

1. swissknife's README paragraph on configuration: `StandardEnvironment()` takes sources, earlier first, then JVM
   properties, OS variables and defaults; YAML files become sources through `configuration-yaml`.
2. Both modules' KDoc.
3. **`modules/configuration/utils/README.md` is deleted.** It's the only file left of a module that no longer exists.

## Options considered

| | 1. Jackson 3's YAML module | 2. YAML in its own module (chosen) | 3. No YAML | 4. Java properties files |
|---|---|---|---|---|
| What it is | `configuration-http4k` parses with `tools.jackson.dataformat:jackson-dataformat-yaml` 3.1.10 | this design | `StandardEnvironment` reads no files at all | `StandardEnvironment` reads `.properties` files through http4k's own `Environment.from(File)` |
| Formats and values | YAML 1.2 through SnakeYAML Engine instead of 1.1. Scalars the two versions type differently (`yes`/`no`/`on`/`off`, leading-zero octals, `1:30`) can change form once flattened | unchanged | none | `.properties` only |
| Errors | Jackson 3's unchecked exception, with line and column. Not a `ConfigurationRefused` unless fixed as here | `ConfigurationRefused`, naming the source, the line and the column | none | `Properties.load` hardly ever fails, so a typo becomes an unused setting |
| Precedence | unchanged | unchanged | unchanged | unchanged |
| Migrator image | about −5.1 MB net: −7.5 MB, +2.4 MB of Jackson 3 (`jackson-databind` 3.1.10, 1,970,625 bytes; the YAML module, 64,566; `snakeyaml-engine` 3.0.1, 299,438) | −7.5 MB | −7.5 MB | −7.5 MB |
| Service images | keep Jackson 2 from elsewhere and gain about 2.3 MB of Jackson 3, unless they carry it already. Not checked | lose only the YAML-only jars | as option 2 | as option 2 |
| CVE surface | swaps one surface for a newer one | removed where YAML isn't read | removed | removed |

**Why not option 3.** It removes a useful function because nothing in the workspace calls it. The owner's rule in
`CONTEXT.md` (line 71) rules that out: “In our libraries, an API with no caller in the workspace isn't dead code …
keep a function that is useful even if nothing here calls it, fix it if it's flawed, and report the flaw.” Reading
configuration from YAML files is useful, so it stays, and its flaws (malformed and `null` documents not refused as
configuration) are fixed here.

**Why not option 1.** It changes the parser and so, at the edges, the values, and it grows every service image,
while keeping YAML in an image that reads none. If Jackson 3 ever replaces Jackson 2 in every image, the YAML module
can switch parser then, on its own, with the flattening tests above as its guard.

**Why not option 4.** It changes the format, and its lenient parser hides typos.

**A further option, not proposed now.** `configuration-http4k` could drop http4k too, by building the layering in
`configuration-domain`. That removes `http4k-config` and `http4k-core` (about 0.99 MB) from the migrator. But it means
re-implementing http4k's `overrides` exactly, and renaming the module, for about 1 MB in the migrator alone: the
services carry `http4k-core` anyway. It belongs in the backlog.

## What the change skips or blocks

1. **A caller passing YAML files.** It must add `configuration-yaml`, an import, and map its files to sources. There's
   none in the workspace, and the repositories hold no deployed systems, so no compatibility shim is needed.
2. **A file that failed with an exception now fails with a `ConfigurationRefused`.** Code catching Jackson's, the
   JDK's or `NullPointerException` around `StandardEnvironment` would no longer catch it. There's none.
3. **`ConfigurationProblem` gains a case.** It's a sealed interface. No `when` over it in swissknife or pillar lists
   its cases, so nothing stops compiling.
4. **The refusal holds less than the parser's message,** by design: no parser text, which can quote a secret. The line
   and column point to the place instead.
5. **Rules it now runs before.** The refusal happens while a source is read, before precedence applies. So a
   malformed file is refused even when every setting it holds is also set by a variable. That's right for a file the
   caller asked for, and the same as today, where it throws.
6. **Several files are refused one at a time** (section 3, item 6).
7. **Text in a charset other than UTF-8** reads differently from today on a platform whose default isn't UTF-8. Our
   images default to UTF-8, and YAML is UTF-8 in practice.
8. **Precedence, key conversion and the services' Jackson 2.** Untouched.

## Review

The design was reviewed at `b985273`. Its four required findings are folded in above:

1. SnakeYAML's problem mark for line and column;
2. the moved tests calling the member with `fromYamlFile` sources;
3. the `null` document read as `Any?` and classified;
4. colliding keys, refused by the owner's decision.

The reviewer's recommendations taken:

1. `Path`, UTF-8 and the closed stream stated;
2. the reason as an enum, with its own phrase for size and nesting limits;
3. URL-form resources;
4. no direct Jackson or SnakeYAML declaration;
5. YAML and `kotlin-reflect` refused by the check;
6. values a source lacks skipped;
7. `resource-utils` dropped;
8. the extra flattening cases.

Not taken: dropping the file-taking entry point, which stays under the owner's rule. Not taken now: sources that keep their name, so an unknown key could name the file that set it. That waits for a real
need (principle 7).

## Rollout

One swissknife change, from swissknife main:

1. the new module, the `StandardEnvironment` change, the problem case, the build check, the tests and the docs above;
2. built once at the end: swissknife's `build`, which runs every module's tests and checks, plus the check's one
   failing run.

The element and modulith starters need no change, since they pass no files. They pick the change up with the next
swissknife version, and their migrator images lose the YAML jars then.
