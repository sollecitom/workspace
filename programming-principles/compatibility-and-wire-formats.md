# Compatibility and wire formats

> **Goals:** customers never meet a change nobody reviewed: any change they'd notice shows in review, before anyone
> ships it. Old and new versions of each message and value run side by side, and each retires on its own. Code
> compiled against a published type keeps compiling and running as the type grows.

## Versions

1. **Version each value and message on its own,** implicitly at version 1, so one can evolve, be served old and new side
   by side, and retire, without the rest. Each component defines and versions its own messages; the protocol module
   only frames them ([architecture-and-modules.md](architecture-and-modules.md)). Each message type carries its own
   name and version.

2. **Readers tolerate other versions.** A field a later version added is skipped; a field an earlier version lacks reads
   as its default case; a reason or case a newer version sent that this one doesn't know is kept by name, as text, in an
   `Unrecognised` case. Only what this version can't type stays as text.

3. **Names you don't control are translated at the edge.** Names already out in the world (deployed clients on the
   wire, customers' code and configuration naming classes) are mapped at the boundary, as a failure table maps codes
   for clients, never preserved by freezing internal names. Inside, rename and change freely.

## Formats

4. **A format lives apart from its values.** A value never encodes itself. An encoder and a decoder do, and a codec is
   both; the codec is handed to whatever writes or reads the value, so a test can use one codec instance both ways and
   a format can evolve apart from the values it carries. Each wire message type offers its codec from its companion
   (`PlaceOrderRequest.codec`). The subject still leads: beside the codec, the message's module offers
   `fun PlaceOrderRequest.encode(): ByteArray` and `fun PlaceOrderRequest.Companion.decode(bytes: ByteArray)`, each one
   line calling the codec, so a call site reads `request.encode()` while the message class knows nothing of its format.
   Only the codec's own specification calls the codec directly.

5. **Every message codec runs the message codec specification,** with one codec instance both ways: a message reads back
   as written; a later version's field is skipped; an earlier version's missing field reads as its default case; bytes
   that aren't a message are refused; and the bytes are pinned, case by case. A fuzz target in the same specification
   decodes arbitrary bytes, expecting a refusal or a message that re-encodes to bytes decoding to the same data, so
   every codec is fuzzed with no line of its own.

## Published types

6. **What customers compile against keeps a record of its API, checked by every build,** so a change shows in review.
   Each published module has a binary API record and a source API record (what compiled code relies on beyond the
   binary API, such as parameter names and each type parameter's declared variance), all under one folder at the
   repository root mirroring the source tree. The build writes the current records to the same layout under its
   output, never committed, so one `diff -r` shows every change, and an explicit update task accepts one. No module
   holds its own records.

7. **Data classes only for types nothing outside compiles against.** Published types are plain classes, or sealed
   hierarchies, with equality written by hand, so adding a property never breaks a compiled caller. A data object has
   no property to add, so it may stay one.

8. **Each module calls only the platform API of its minimum supported version,** checked by the build, since customers
   run older runtimes than the one we build with.

9. **Time crosses processes as remaining durations, never as instants from the sender's clock.** A retention, lease
   or deadline handed to another process travels as the time left, measured at the moment of sending, and the
   receiver applies it from its own clock, so two clocks never meet. State handed over keeps the deadlines it already
   had: a transfer never restarts them, or an expired result comes back on the new owner.

10. **Proving compatibility with another product:** run the same specifications against both, with one runner each, and
   run that product's own test suite unchanged against ours, judged against a known-failures ratchet
   ([test-strategy.md](test-strategy.md)).
