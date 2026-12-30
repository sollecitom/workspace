# K9: YAML configuration without Jackson 2 in every image

> **In short:** swissknife's `configuration-http4k` reads YAML files through `http4k-format-jackson-yaml`. That brings
> Jackson 2, SnakeYAML and `kotlin-reflect` (about 7.5 MB of jars) into every image that builds its configuration with
> `StandardEnvironment`. **No caller reads a YAML file:** all four starters in the workspace call `StandardEnvironment()`
> with no files, and nothing calls `fromYaml` or `fromYamlResource` outside the module's own tests.
>
> I recommend **removing YAML reading** (option 3 below). `StandardEnvironment` keeps its precedence, and takes the
> process's extra sources as a list of `Environment`s, first wins, instead of a list of YAML files. So a module that
> reads files can plug in the day a caller needs one (option 2's shape), with no change to `StandardEnvironment`.
>
> **What callers see:** nothing in the four starters. The migrator images lose about 7.5 MB of jars and the CVE surface
> of Jackson 2 and SnakeYAML. The service images keep Jackson 2, which other dependencies bring.

## What reads YAML today

1. **The API.** `StandardEnvironment(additionalExternalConfigFiles: List<File>, defaultConfiguration)`, `fromYaml(InputStream)`
   and `fromYamlResource(name)`. Each file is parsed by http4k's `JacksonYaml` into a map, then flattened:
   1. nested keys are joined with `.`;
   2. lists become their items' values joined with `,`;
   3. `null` becomes the empty string;
   4. every scalar becomes its `toString()`.
2. **Precedence.** Files first, the earlier winning, then JVM properties, then environment variables, then
   `defaultConfiguration`. Keys from every source go through http4k's `convertFromKey` (lower case, `_` and `.` turned
   into `-`), so `service.port` in a file and `SERVICE_PORT` in the environment are the same setting.
3. **Who calls it** (all four repositories' tracked sources, searched):

   | Caller | Call |
   |---|---|
   | element: the service's starter | `StandardEnvironment()` |
   | element: the migrator's starter | `StandardEnvironment()` |
   | modulith: the service's starter | `StandardEnvironment()` |
   | modulith: the migrator's starter (it declares the module; its starter has no code yet) | none |
   | swissknife: `ConfigurationTests` | files, to test precedence and unknown keys |

   pillar, examples and lattice don't use the module.
4. **What it costs.** On the element migrator's classpath, `http4k-format-jackson-yaml` brings these jars, and nothing
   else on that classpath needs them:

   | Jar | Size |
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
   | **Total** | **7,507,227 bytes (about 7.5 MB)** |

**`kotlin-reflect` comes only through `jackson-module-kotlin`.** I checked the published metadata of every Kotlin
library on the migrator's classpath:

1. `jackson-module-kotlin` 2.22.3 depends on it at compile scope;
2. no http4k 6.61.0.0 POM does;
3. no swissknife 1.0.106 POM or Gradle module does, except `test-utils`, which isn't in an image;
4. `json-sKema` 0.33.0 and `kotlinx-datetime` don't.

The Java libraries on that classpath don't depend on Kotlin. So `kotlin-reflect` leaves the migrator with Jackson 2.

## The options

| | 1. Jackson 3's YAML module | 2. YAML in its own module | 3. No YAML (recommended) | 4. Java properties files |
|---|---|---|---|---|
| What it is | `configuration-http4k` parses with `tools.jackson.dataformat:jackson-dataformat-yaml` 3.1.10 instead of http4k's `JacksonYaml` | a new `configuration-yaml` module reads YAML files into an `Environment`; `StandardEnvironment` takes `Environment` sources | `StandardEnvironment` reads no files; it takes `Environment` sources, so option 2 can be added when a caller needs it | `StandardEnvironment` reads `.properties` files through http4k's own `Environment.from(File)`, which needs no dependency |
| File formats accepted | YAML, parsed as YAML 1.2 by SnakeYAML Engine (today: YAML 1.1, through SnakeYAML) | YAML, for the callers of the new module | none: callers pass `Environment`s | `.properties` only |
| Values | scalars are still flattened to text, but the parsers type some scalars differently (YAML 1.1's `yes`/`no`/`on`/`off`, leading-zero octals, sexagesimals such as `1:30`), so such a value can come out in a different form. Tests would pin each case before switching | as today, or as option 1 if the module uses Jackson 3 | not applicable | text as written. Lists are written already joined with `,`, and nested keys as `a.b.c` |
| Error messages | a malformed file throws Jackson 3's exception, which is unchecked, instead of Jackson 2's checked one, both naming the line and column. Neither is a `ConfigurationRefused` | as today, or as option 1 | none | `Properties.load` hardly ever fails, so a malformed line becomes an odd key and value: a typo turns into a silently unused setting, unless `UnknownKeys.Refuse` catches it under a root |
| Ordering and precedence | unchanged | unchanged: sources first, the earlier winning, then JVM properties, variables and defaults | unchanged | unchanged |
| Migrator image | −7.5 MB, +2.4 MB of Jackson 3 (`jackson-databind` 3.1.10, 1,970,625; `jackson-dataformat-yaml` 3.1.10, 64,566; `snakeyaml-engine` 3.0.1, 299,438; `jackson-annotations` stays): net about −5.1 MB | −7.5 MB for every caller that doesn't depend on the new module, which is every caller today | −7.5 MB | −7.5 MB |
| Service images | they keep Jackson 2 from other dependencies, and **gain** Jackson 3's `databind`, YAML module and SnakeYAML Engine (about 2.3 MB), unless they carry them already. I didn't check | unchanged, apart from the YAML jars only `configuration-http4k` needed | the same as option 2 | the same as option 2 |
| CVE surface | swaps Jackson 2 for Jackson 3, and SnakeYAML for SnakeYAML Engine: a newer, smaller, less-scanned surface, but a surface | removed for callers that don't read YAML | removed | removed |
| Code to keep | the flattening, on a new parser API | a new module, its tests and its docs, with no caller | less than today: the YAML code and its tests go | a file reader no caller uses |

### CVE surface, in more detail

1. **Jackson 2 `databind`** has the longest CVE history of any library here. Most of it is deserialisation gadgets
   that need polymorphic typing, which we don't enable, plus recurring denial-of-service fixes for deep nesting. Each
   one costs a scanner finding to triage in every image that carries it, even when the code path is never reached.
2. **SnakeYAML** had the constructor flaw of 2022 (CVE-2022-1471) and several nesting and size denial-of-service
   fixes before 2.0. Jackson's YAML module never used the vulnerable constructor, but scanners flagged every image
   anyway.
3. **`kotlin-reflect`** has no history of note. It's simply the largest jar here.
4. **What's left after option 3** on the YAML side: nothing. The migrator's remaining Jackson is Jackson 3's
   `jackson-core`, which swissknife's `json-parsing` needs for its strict JSON checks.

### Why not each of the others

1. **Option 1 keeps a parser no caller uses,** and makes the service images bigger. It's the right move only if YAML
   files are wanted and Jackson 3 is already in every image.
2. **Option 2 is the right shape for a future YAML caller.** Built now, it's a module with no caller: code to read,
   test and keep in step with Jackson for nothing (principle 7). Option 3 keeps its door open: the `Environment` source
   slot is exactly what such a module would plug into.
3. **Option 4 changes the format and adds behaviour no caller asked for,** and its lenient parser hides typos.

### A further option, not proposed now

`configuration-http4k` could drop http4k too, by building the layering in `configuration-domain`. That would remove
`http4k-config` and `http4k-core` (about 0.99 MB) from the migrator. But it means re-implementing http4k's key
conversion (`convertFromKey`) and `overrides` exactly, and renaming the module, for about 1 MB in the migrator alone:
the services carry `http4k-core` anyway. I'd keep it in the backlog, not in K9.

## Recommendation: option 3

1. **`StandardEnvironment`'s inputs:** `StandardEnvironment(sources: List<Environment> = emptyList(), defaultConfiguration: Environment = Environment.EMPTY)`.
   1. `sources` comes first, the earlier winning, then JVM properties, environment variables and
      `defaultConfiguration`, as today.
   2. The test overload keeps passing `jvmProperties` and `variables` explicitly.
   3. `sources` is a list (principle 3). Its role is “where else this process's configuration comes from”, so a file
      reader, a secrets store or a test's map all fit without changing the signature (principle 5).
2. **Removed:** `fromYaml`, `fromYamlResource`, the YAML flattening, and the `http4k-format-jackson-yaml` dependency.
   That's a published API change. No caller uses it, and the workspace's repositories hold no deployed systems, so no
   compatibility shim is needed.
3. **Tests.** `ConfigurationTests`' file tests become source tests:
   1. precedence: two sources and a variable, the first source winning;
   2. unknown keys found in a source, a JVM property and a variable.

   A new test pins that a source's key and a variable's key name the same setting through key conversion, which today
   only the YAML test shows indirectly.
4. **A build check,** beside the others in `configuration-http4k`, refuses any Jackson 2 component
   (`com.fasterxml.jackson`) on its runtime classpath. So the module can't bring Jackson 2 back to every image without a
   deliberate change to the check.
5. **Docs:**
   1. swissknife's README line on `configuration-http4k` (“Earlier YAML files take priority”) becomes “earlier sources
      take priority”;
   2. `StandardEnvironment`'s KDoc likewise;
   3. the stale `modules/configuration/utils/README.md`, the only file left of a module that no longer exists, is
      deleted in the same change.
6. **Evidence, once built:** the element migrator's recorded image classpath without the eleven jars above, and its
   container test (L2's) still green. The service images' classpaths change only by `http4k-format-jackson-yaml`,
   `jackson-dataformat-yaml` and `snakeyaml`, if nothing else brings them.

**When a caller needs configuration files:** add option 2 then, as its own change. A `configuration-yaml` module
returns an `Environment` from a file, built on Jackson 3 if the images carry it by then. The caller passes it in
`sources`. Its errors should be reported as a `ConfigurationRefused` naming the file and the line, which today's code
doesn't do (a malformed file throws the parser's own exception).

## What the change skips or blocks

1. **A deployment that mounts a YAML file and passes its path.** There's none: no starter passes files today. One added
   later would have to pass an `Environment` built by a file module.
2. **Precedence and key conversion.** Untouched: the same http4k `overrides` chain and `convertFromKey`.
3. **Jackson 2 in the service images.** Untouched: pillar's and the repositories' serialisation bring it. K9 removes it
   only from images that don't need it otherwise, today the migrators.
4. **`kotlin-reflect` in the service images.** Untouched where `jackson-module-kotlin` arrives by another path.
