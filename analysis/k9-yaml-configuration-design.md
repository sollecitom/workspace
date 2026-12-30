# K9: YAML configuration in its own module, so Jackson 2 leaves the images that don't read YAML

> **In short:** swissknife's `configuration-http4k` reads YAML files through `http4k-format-jackson-yaml`. That brings
> Jackson 2, SnakeYAML and `kotlin-reflect` (about 7.5 MB of jars) into every image that builds its configuration with
> `StandardEnvironment`, although none of the workspace's starters reads a YAML file.
>
> The change:
>
> 1. **YAML reading moves to a new module, `configuration-yaml`,** which only YAML users depend on. It reads the same
>    YAML the same way, with the same parser.
> 2. **`StandardEnvironment` takes its extra sources as `sources: List<Environment>`,** first wins, with the same
>    precedence as today. The YAML module supplies sources, and keeps the old entry point that takes files.
> 3. **A file that can't be read as configuration is refused as a `ConfigurationRefused`** naming the file and, where
>    the parser says, the line and column. Today it throws the parser's own exception.
> 4. **A build check keeps Jackson 2 off `configuration-http4k`'s runtime classpath.**
>
> **What callers see:** the four starters pass no files, so they change nothing, and their images lose the YAML jars.
> The migrator images lose all 7.5 MB, and the service images only the jars YAML alone needed, since they get Jackson 2
> from other dependencies. A caller that reads YAML adds `configuration-yaml` and an import, and gets the same values.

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
   lower-case and turn `.` and `_` into `-`, so a source's keys name the same settings a file's did.
3. **`sources` is a list of `Environment`s,** not of files. Its role is “where else this process's configuration
   comes from”, so a YAML file, a secrets store or a test's map all fit without changing the signature.
4. **`fromYaml` and `fromYamlResource` leave the object,** along with the YAML flattening and the
   `http4k-format-jackson-yaml` dependency. `configuration-http4k` keeps `http4k-config` and `resource-utils` only if
   it still uses them.

### 2. `configuration-yaml`: the same YAML, read the same way

A new module, `modules/configuration/yaml`, package `sollecitom.libs.swissknife.configuration.yaml`. It depends on
`configuration-http4k` (for `StandardEnvironment`), `http4k-format-jackson-yaml` and `resource-utils`.

```kotlin
fun StandardEnvironment.fromYamlFile(file: File): Environment
fun StandardEnvironment.fromYamlResource(resourceName: String): Environment
fun StandardEnvironment.fromYaml(input: InputStream, source: String): Environment
operator fun StandardEnvironment.invoke(additionalExternalConfigFiles: List<File>, defaultConfiguration: Environment = Environment.EMPTY): Environment
```

1. **The same parser and the same flattening.** http4k's `JacksonYaml` reads the text into a map, which is flattened
   as today:
   1. nested keys are joined with `.`;
   2. lists become their items' values joined with `,`;
   3. `null` becomes the empty string;
   4. every scalar becomes its `toString()`.

   It returns a swissknife `Environment`, so the module needs nothing of http4k's `Environment`.
2. **The calls keep their shape.** `StandardEnvironment.fromYaml…` and `StandardEnvironment(files, defaults)` become
   extensions of the same object, so a caller adds the dependency and an import, nothing else.
3. **The old entry point stays, in the YAML module.** `StandardEnvironment(files, defaults)` is an extension
   `invoke`. A call passing files resolves to it, since the member taking `List<Environment>` doesn't apply. A call
   passing nothing, or sources, resolves to the member, since members win. It's
   `StandardEnvironment(files.map(StandardEnvironment::fromYamlFile), defaults)`.
4. **`fromYaml` takes a `source` name,** used only in the refusal below. A stream has no name of its own, and the
   refusal must say what couldn't be read. `fromYamlFile` passes the file's path, and `fromYamlResource` the
   resource's name.
5. **`fromYamlFile` is new.** Today a file was read only inside `StandardEnvironment`, so there was no way to read
   one alone and pass it as a source.

### 3. A file that can't be read is refused as configuration

Today, a malformed file throws whatever the parser throws: a Jackson 2 exception for bad YAML, or for a document whose
top level isn't a map. A missing file throws `FileNotFoundException`. None of them is a `ConfigurationRefused`, so a
starter's configuration failure looks unlike every other one.

1. **What's refused.** Every input that fails today is refused as a `ConfigurationRefused` with one problem:
   1. text that isn't YAML;
   2. a document whose top level isn't a map of settings (a list, a scalar);
   3. an empty file;
   4. a file or resource that can't be opened.

   What's accepted today is still accepted, with the same values.
2. **The problem** is a new `ConfigurationProblem.UnreadableSource(source, reason, line, column)`, printing as
   `'config/service.yml' can't be read as configuration at line 3, column 7: it isn't valid YAML`. Line and column
   are absent when the parser gives none, or when the source can't be opened.
3. **It never prints the file's content.** The reason is one of a fixed set of phrases (“it isn't valid YAML”, “its
   top level isn't a map of settings”, “it's empty”, “it can't be opened”), never the parser's message, which can quote
   the offending text, a secret included. That follows `ConfigurationProblem`'s rule of never printing a value it was
   given. Line and column come from Jackson's `JsonLocation`.
4. **Tests** (in `configuration-yaml`):
   1. bad YAML on line 3 is refused naming the file, line 3 and its column, and the message doesn't contain that
      line's text, which holds a secret-looking value;
   2. a top-level list, an empty file and a missing file are each refused naming the file;
   3. a missing resource is refused naming the resource;
   4. through the old entry point, a malformed second file is refused naming that file.

### 4. The build check

`configuration-http4k` gets a check, wired into `check`, beside the module's others. It refuses any component of the
group `com.fasterxml.jackson` (or a group under it) on its runtime classpath. It's built like
`sql-migrator-flyway`'s `verifyNoDatabaseSpecificDependencies`: a walk of the resolved graph, the offenders as an input
property, and a message saying to read YAML through `configuration-yaml`. A test of the check shows it failing when
`http4k-format-jackson` is added for one run.

### 5. Tests that move, and tests that pin behaviour

1. **`configuration-http4k`:**
   1. precedence: two sources and a variable, with the first source winning;
   2. unknown keys found in a source, a JVM property and a variable;
   3. a source's key and a variable's key name the same setting.
2. **`configuration-yaml`:**
   1. the two file tests that are in `ConfigurationTests` today move here unchanged, through the old entry point;
   2. new tests pin the flattening, so “the same values” is proven, not asserted: nested maps, a list, a `null`, a
      number and a boolean, each read as the text it was before, checked key by key against the pairs today's code
      gives for the same file.

### 6. Docs

1. swissknife's README paragraph on configuration: `StandardEnvironment()` takes sources, earlier first, then JVM
   properties, OS variables and defaults; YAML files are read by `configuration-yaml`.
2. Both modules' KDoc.
3. **`modules/configuration/utils/README.md` is deleted.** It's the only file left of a module that no longer exists.

## Options considered

| | 1. Jackson 3's YAML module | 2. YAML in its own module (chosen) | 3. No YAML | 4. Java properties files |
|---|---|---|---|---|
| What it is | `configuration-http4k` parses with `tools.jackson.dataformat:jackson-dataformat-yaml` 3.1.10 | this design | `StandardEnvironment` reads no files at all | `StandardEnvironment` reads `.properties` files through http4k's own `Environment.from(File)` |
| Formats and values | YAML 1.2 through SnakeYAML Engine instead of 1.1. Scalars the two versions type differently (`yes`/`no`/`on`/`off`, leading-zero octals, `1:30`) can change form once flattened | unchanged | none | `.properties` only |
| Errors | Jackson 3's unchecked exception, with line and column. Not a `ConfigurationRefused` unless fixed as here | `ConfigurationRefused`, naming the file, the line and the column | none | `Properties.load` hardly ever fails, so a typo becomes an unused setting |
| Precedence | unchanged | unchanged | unchanged | unchanged |
| Migrator image | about −5.1 MB net: −7.5 MB, +2.4 MB of Jackson 3 (`jackson-databind` 3.1.10, 1,970,625 bytes; the YAML module, 64,566; `snakeyaml-engine` 3.0.1, 299,438) | −7.5 MB | −7.5 MB | −7.5 MB |
| Service images | keep Jackson 2 from elsewhere and gain about 2.3 MB of Jackson 3, unless they carry it already. Not checked | lose only the YAML-only jars | as option 2 | as option 2 |
| CVE surface | swaps one surface for a newer one | removed where YAML isn't read | removed | removed |

**Why not option 3.** It removes a useful function because nothing in the workspace calls it. The owner's rule in
`CONTEXT.md` (line 71) rules that out: “In our libraries, an API with no caller in the workspace isn't dead code …
keep a function that is useful even if nothing here calls it, fix it if it's flawed, and report the flaw.” Reading
configuration from YAML files is useful, so it stays, and its flaw (finding 13 in the earlier draft: malformed files
weren't refused as configuration) is fixed here.

**Why not option 1.** It changes the parser and so, at the edges, the values, and it grows every service image,
while keeping YAML in an image that reads none. If Jackson 3 ever replaces Jackson 2 in every image, the YAML module
can switch parser then, on its own, with the flattening tests above as its guard.

**Why not option 4.** It changes the format, and its lenient parser hides typos.

**A further option, not proposed now.** `configuration-http4k` could drop http4k too, by building the layering in
`configuration-domain`. That removes `http4k-config` and `http4k-core` (about 0.99 MB) from the migrator. But it means
re-implementing http4k's `overrides` exactly, and renaming the module, for about 1 MB in the migrator alone: the
services carry `http4k-core` anyway. It belongs in the backlog.

## What the change skips or blocks

1. **A caller passing YAML files.** It must add `configuration-yaml` and an import. There's none in the workspace, and
   the repositories hold no deployed systems, so no compatibility shim is needed beyond the extension `invoke`.
2. **A file that failed with an exception now fails with a `ConfigurationRefused`.** Code catching Jackson's or the
   JDK's exception type around `StandardEnvironment` would no longer catch it. There's none.
3. **`ConfigurationProblem` gains a case.** It's a sealed interface. No `when` over it in swissknife or pillar lists
   its cases, so nothing stops compiling.
4. **The refusal holds less than the parser's message.** By design it drops the parser's text, which can quote a
   secret. The line and column point to the place instead.
5. **Rules it now runs before.** The refusal happens while a source is read, before precedence applies. So a
   malformed file is refused even when every setting it holds is also set by a variable. That's right for a file the
   caller asked for, and the same as today, where it throws.
6. **Precedence, key conversion and the services' Jackson 2.** Untouched.

## Rollout

One swissknife change, from swissknife main:

1. the new module, the `StandardEnvironment` change, the problem case, the build check, the tests and the docs above;
2. built once at the end: swissknife's `build`, which runs every module's tests and checks.

The element and modulith starters need no change, since they pass no files. They pick the change up with the next
swissknife version, and their migrator images lose the YAML jars then.
