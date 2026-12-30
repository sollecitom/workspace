# A fatal error during validation can be replaced by an `IllegalStateException`

> Issue for json-sKema (com.github.erosb:json-sKema), version 0.33.0. Posted by the owner on 30 December 2026: https://github.com/erosb/json-sKema/issues/250.

## Summary

When a `StackOverflowError` or an `OutOfMemoryError` is thrown while a schema is being validated, the validator can
throw a bare `IllegalStateException` instead, and the original error is lost. Callers that treat a
`VirtualMachineError` as fatal (stopping the process, say) then see an ordinary exception and carry on, in a state
they can't trust.

## Where

`SchemaVisitor.internallyVisitCompositeSchema` (`SchemaVisitor.kt`, around lines 34-62):

```kotlin
internal fun internallyVisitCompositeSchema(schema: CompositeSchema): P? {
    dynamicScope.add(schema)
    try {
        // … visits the schema and its subschemas, recursively …
    } finally {
        val popped = dynamicScope.removeLast()
        if (popped !== schema) {
            throw IllegalStateException()
        }
    }
}
```

Each frame pushes its schema before the `try` and pops in the `finally`, checking that it popped its own schema.

## How the error is lost

1. Validation recurses deeply enough that the stack is nearly full (or the heap nearly exhausted).
2. In some inner frame, the error is thrown at the call to `dynamicScope.removeLast()` in the `finally` itself. That
   frame's schema stays on `dynamicScope`.
3. The error unwinds to the next frame's `finally`, which pops the inner frame's schema, not its own.
4. `popped !== schema`, so that `finally` throws `IllegalStateException()`, which replaces the `StackOverflowError`
   (or `OutOfMemoryError`). Every frame further out then pops the wrong schema too and throws a new
   `IllegalStateException`.

The caller receives `java.lang.IllegalStateException` with no message and no cause.

## Reproduction

A schema that refers to itself, and instances nested deeper than a small thread stack can validate, so that the
overflow lands at different points inside the visitor (JDK 25, json-sKema 0.33.0):

```java
import com.github.erosb.jsonsKema.*;
import java.util.*;

public class Repro {
    public static void main(String[] args) throws Exception {
        Schema schema = new SchemaLoader(new JsonParser("{\"type\": \"object\", \"additionalProperties\": {\"$ref\": \"#\"}}").parse()).load();
        Map<String, Integer> results = new TreeMap<>();
        for (int depth = 200; depth <= 3000; depth += 7) {
            IJsonValue instance = new JsonParser("{\"a\":".repeat(depth) + "{}" + "}".repeat(depth)).parse();
            String[] outcome = {"?"};
            Thread thread = new Thread(null, () -> {
                try {
                    Validator.forSchema(schema).validate(instance);
                    outcome[0] = "completed";
                } catch (Throwable error) {
                    outcome[0] = error.getClass().getSimpleName();
                }
            }, "small-stack", 256L * 1024);
            thread.start();
            thread.join();
            results.merge(outcome[0], 1, Integer::sum);
        }
        System.out.println(results);
    }
}
```

Observed: `{IllegalStateException=32, StackOverflowError=369}`. In 32 of 401 runs the `StackOverflowError` was
replaced by a bare `IllegalStateException`: the runs where the overflow struck inside a `finally`.

## Suggested fix

Either of these keeps a fatal error intact:

1. **Pop by position, so a skipped pop can't misalign the frames above.** Record the scope's size before pushing,
   and in the `finally` truncate back to it, without throwing:

   ```kotlin
   val depth = dynamicScope.size
   dynamicScope.add(schema)
   try {
       // …
   } finally {
       while (dynamicScope.size > depth) dynamicScope.removeLast()
   }
   ```

   A frame whose own pop was skipped is then cleaned up by the frame below it, and nothing replaces the original error.

2. **Never let the consistency check replace an error in flight.** Keep the check, but only throw when the `try`
   block completed normally, for example by catching the failure, popping, and rethrowing it:

   ```kotlin
   dynamicScope.add(schema)
   val result = try {
       // …
   } catch (failure: Throwable) {
       dynamicScope.removeLastOrNull()
       throw failure
   }
   val popped = dynamicScope.removeLast()
   check(popped === schema)
   return result
   ```

The first is simpler and also tolerates any future early exit.
