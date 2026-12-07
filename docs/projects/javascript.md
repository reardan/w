# JavaScript parsing, ASTs, and embedded execution

The JavaScript integration combines a generated parser with a JavaScript-aware
lexer. It is an initial compatibility implementation, not a claim of complete
ECMAScript conformance. Its grammar is explicitly adapted from pinned upstream
sources; importing the upstream ANTLR grammar directly in strict mode fails
with an actionable semantic audit.

## Try the examples

```sh
./wbuild javascript_inspect javascript_build_example javascript_transform
bin/javascript_inspect --module examples/javascript/sample.mjs
bin/javascript_build_example > bin/greet.mjs
bin/javascript_transform examples/javascript/sample.mjs old-package new-package
```

`inspect.w` reports function/class declarations and static module references;
`--check` performs validation only. `build.w` constructs an owned AST for an
exported greeting function, prints it, reparses it, and verifies structural
agreement. `transform.w` rewrites decoded static import/re-export specifiers,
preserving every other source byte, including comments and whitespace. Dynamic
imports and ordinary strings are unaffected. CLI failures return nonzero and
write diagnostics to stderr.

## Parse and inspect

Generate the parser with `./wbuild javascript_parser`, then import
`libs.extras.javascript.parser`:

```w
pg_parse_result* result = js_parse(source, length, c"input.mjs", 1)
if (result.success):
	# Inspect result.root and its children, tokens, and byte spans.
	println(result.root.name)
else: pg_diagnostics_print(result.diagnostics)
pg_parse_result_free(result)
```

The final argument selects Module (1) or Script (0). The explicit-length API
copies the input and diagnoses embedded NUL bytes. `js_parse_script` and
`js_parse_module` are conveniences for NUL-terminated input. A result owns the
source, token stream, generated concrete syntax tree, and diagnostics; borrowed
nodes and tokens remain valid until `pg_parse_result_free`. Lines and columns
are one-based; offsets, lengths, and columns count UTF-8 bytes. Trivia remains
available in `result.stream.all_tokens`. `success` requires complete parsing,
clean lexer diagnostics, and the implemented early-error checks.

The lexer distinguishes regular expressions from division using parser-selected
lexical goals. A mode stack and interpolation brace context handle nested
templates. Unicode 12.1 identifier tables are vendored and reproducibly generated
by `bin/javascript_unicode --check`. Comments retain line-break
information for automatic semicolon insertion and restricted productions.

The grammar handles expressions and precedence, optional chaining and nullish
coalescing, templates, declarations and destructuring, control flow, functions,
arrows, generators, async functions, classes, and static/dynamic module syntax.
Contextual validation covers strict directives, binding conflicts, restricted
productions, assignment targets, and several function/class/module early errors.
These families describe implemented syntax, not exhaustive coverage of each
ECMAScript static-semantics rule.

## Build and lower ASTs

Import `libs.extras.javascript.ast`, `printer`, and optionally `lower`.
`js_node_new(kind, text)` creates an owned node. Add children with `js_node_add`;
each child must have exactly one parent. `js_node_replace` returns the detached
old child, which the caller must free. `js_node_walk` visits nodes and
`js_node_equal` compares structure without spans. `js_node_free` recursively
frees the tree. Constructed nodes have offset -1; lowered nodes carry source
byte spans.

`js_lower(result)` returns an independent semantic AST for the supported facade
or reports an unsupported shape. `js_print(root, diagnostics)` accepts a program
or statement root and returns owned text; unsupported/invalid node shapes return
null with diagnostics. Its output is deterministic, with explicit expression
parentheses. Reparse printed output when a validated JavaScript program is
required: node-shape validation is not a full contextual validator.

Lowering and printing cover every construct the grammar accepts: variables
and binding patterns, all function forms (async, generator, async generator,
arrows and async arrows) with default/rest parameters, classes and class
expressions with static/accessor/async/generator/computed methods, `super`,
`new.target`, `await`/`yield`, blocks and every statement (including `switch`,
`with`, `debugger`, `for-in`, `var`/assignment-target `for-of`, `for await`
and destructured `catch`), expressions with optional chains, spread, holes,
destructuring assignment, tagged templates, computed/numeric object keys,
accessors, `import.meta`/`import()`, and every import/export form. Lowering
preserves escaped non-directive strings so printing cannot accidentally
introduce a strict-mode directive. `tests/javascript/roundtrip_test.w`
lowers, prints, reparses and compares programs covering every node kind
`js_lower` produces, and fails if a kind is not reached. Ordinary object
methods keep their historical `property` + `function_expression` shape; numeric
literal keys and string keys that need UTF-16 storage lower as computed keys,
which is semantically equivalent. Node shapes are documented in
`libs/extras/javascript/printer.w`. Additional shapes are:

| Kind | Text | Ordered children |
| --- | --- | --- |
| `while`, `do_while` | empty | condition, body |
| `for` | empty | initializer, condition, update, body |
| `label` | decoded label name | statement |
| `break`, `continue` | optional decoded target label | none |
| `function_expression` | optional name | parameters, block |
| `arrow` | empty | parameters, expression or block |
| `for_of` | `let` or `const` | binding pattern, iterable expression, body |
| `object_pattern`, `array_pattern` | empty | binding entries |
| `pattern_property` | decoded property name | binding pattern |
| `default_pattern` | empty | binding pattern, initializer |
| `rest`, `spread` | empty | binding pattern or expression |
| `optional_chain` | empty | complete chain expression |
| `optional_member`, `optional_computed_member`, `optional_call` | empty | same children as ordinary operation |
| `bigint` | integer spelling without `n` | none |
| `try` | empty | block, catch or empty, finally block or empty |
| `catch` | optional identifier | block |
| `string_utf16` | empty | none; value in `string_units` |
| `async_function`, `generator_function`, `async_generator_function` and their `_expression` forms | optional name | parameters, block |
| `async_arrow` | empty | parameters, expression or block |
| `await` | empty | expression |
| `yield` | empty or `*` | optional expression |
| `class`, `class_expression` | optional name | heritage or `empty`, then `method`/`static_method` |
| `method`, `static_method` | `method`, `get` or `set` | key, unnamed function expression |
| `property_key` / `computed_key` | decoded name / empty | none / key expression |
| `computed_property` | empty | key expression, value |
| `property_shorthand` | name | optional initializer (assignment patterns only) |
| `computed_pattern_property` | empty | key expression, binding pattern |
| `super`, `new_target`, `import_meta` | empty | none |
| `import_call` | empty | specifier expression |
| `tagged_template` | empty | tag, template |
| `switch` | empty | discriminant, `case`/`default` clauses |
| `case` / `default` | empty | test then statements / statements |
| `with` | empty | object, body |
| `debugger` | empty | none |
| `for_in`, `for_of`, `for_await_of` | `var`, `let`, `const` or empty (assignment target) | binding or target (`for_in(var)` may bind `default_pattern(identifier, initializer)`, Annex B.3.6), expression, body |
| `catch` | empty | binding pattern, block (destructured parameter) |
| `import` | specifier | optional default `identifier`, then `import_namespace` (identifier) or `import_named` (`import_specifier(imported)` = local identifier) |
| `export` | empty | declaration |
| `export_default` | empty | function/class declaration (optional name) or expression |
| `export_named` / `export_from` | empty / specifier | `export_specifier(local)` = `property_key(exported)` |
| `export_all` | specifier | optional `property_key` alias |

Array holes and pattern elisions use `empty` children. Destructuring
assignment keeps array/object literal targets (`assignment` with an `array` or
`object` left side). The printer parenthesizes construct callees, keeps the
parts of an optional chain unparenthesized (so `(a?.b).c` and `a?.b.c` stay
distinct), and prints anonymous declarations only under `export default`.

An omitted for clause/catch/finally uses an `empty` node with offset -1;
source-backed nodes preserve byte spans. The printer handles loop, `with` and
label wrappers when protecting against a dangling `else`. The interpreter's
preflight rejects the lowered shapes it does not execute (`super` outside
class methods, compound assignment to a pattern, modules through the script
API) with status 6.

`libs.extras.javascript.text` supplies owned `js_text` values, with explicit
UTF-16 code units in `units`. `js_text_decode(bytes, byte_length)` decodes a
complete quoted token, retaining embedded NUL and unpaired surrogates.
`js_text_from_utf8(bytes, byte_length)` strictly validates UTF-8 and accepts NUL;
`js_text_to_utf8(value, &byte_length)` returns an owned terminated buffer and
explicit byte count, or null for an unpaired surrogate/invalid code unit. It
never substitutes U+FFFD. Free buffers with `free` and texts with `js_text_free`.
Do not use `strlen` for the UTF-8 result's content length.

`js_string_utf16` copies this representation into the AST. Scalar, non-NUL
values keep the existing `string` kind and `text` field for compatibility;
other values use `string_utf16` and owned `string_units`. The printer escapes
every code unit of those nodes, permitting lossless parse/print round trips.
The older `js_string_decode` char-pointer API still rejects unrepresentable
strings; module-specifier edits and literal object property names retain that
contract. Runtime computed property keys use UTF-16 and can contain NUL.

`js_parse_with_limits(source, length, filename, module, limits)` exposes
`js_parse_limits_new()` defaults: one million cumulative token and AST
allocations and 4096 nested checkpoints. Change the three fields before
parsing and free the limits independently. Speculative allocations count and
resource errors remain sticky across rollback. `js_parse` uses the same defaults.
Null limits select defaults; nonpositive limits, negative lengths and a null
buffer with positive length produce an owned failed result with diagnostics.
A null buffer of length zero is an empty program.

## Embed the interpreter

Import `libs.extras.javascript.runtime` after generating the parser. The
interpreter requires a 64-bit W target because its number representation is
IEEE-754 binary64; the parser, AST and UTF-16 APIs still support x86.

```sh
./wbuild javascript_embed_example javascript_runtime_test
bin/javascript_embed_example
```

[`examples/javascript/embed.w`](../../examples/javascript/embed.w) binds a
native `doubleNumber` callback and evaluates a script producing 42. It imports
only reusable library APIs, with no DOM, renderer, timers or browser policy.
Pinned consumers must generate `bin/generated_javascript_parser.w` in the W
dependency checkout (`./wbuild javascript_parser`) before compiling the example
or their runtime consumer. No Node installation is required for execution.

Create an independent instance with `js_runtime_new`, call
`js_runtime_eval(rt, source, byte_length, step_budget)`, and destroy it with
`js_runtime_free`. Instances have separate heaps, global lexical environments,
script storage and roots. Do not share an instance concurrently. Distinct
instances share no mutable runtime state. The returned `js_completion` is
instance-owned and overwritten by the next evaluation or host invocation:

| Status | Meaning |
| --- | --- |
| 0 | normal; last nonempty statement value (declarations preserve an earlier value) |
| 2 | thrown value or runtime error; diagnostic in `message` |
| 5 | execution, parser or allocation limit; terminal for this evaluation |
| 6 | syntax/operation outside the implemented subset |

Statuses 1, 3 and 4 are internal return/break/continue completions. User-thrown
values and host exceptions are catchable. Runtime errors carry an object with
`name` and `message` properties (ReferenceError,
TypeError or SyntaxError); full Error intrinsics/prototypes remain unimplemented.
Runtime-created error values also carry a host-visible `intrinsic_error_name`
brand, a borrowed static string independent of mutable JavaScript `name`
properties. Ordinary values have an empty brand. The Test262 driver uses this
identity for negative error checks, so a user-created object with a matching
`name` cannot imitate an engine exception.
If the configured heap/property limits cannot accommodate that object, the
thrown value is undefined and the diagnostic remains in `message`.
Resource/unsupported failures cannot be caught and do not execute finalizers.
Normal return/throw/break/continue completions do execute `finally`, and an
abrupt finalizer overrides the earlier completion.

Labelled break exits its enclosing labelled statement; labelled continue targets
the loop wrapped by one or more labels. Targets survive `finally` unless its
abrupt completion overrides them, and labels cannot cross a function boundary.
Sloppy labelled function declarations (Annex B.3.2) declare like unlabelled ones.

The initial semantic subset is deliberately explicit:

- Undefined, null, booleans, binary64 decimal/hex/binary/octal numbers, UTF-16 strings; truthiness,
  strict equality (including NaN), numeric `+ - * /` and comparisons, string
  concatenation, `!`, numeric unary `+ -`, `void`, `typeof`, `&& || ??`, comma and ternary.
  Bitwise `& | ^ ~ << >> >>>` use 32-bit JavaScript integer semantics.
  `typeof` returns `undefined` for missing names while preserving TDZ failures.
- Function/global `var` hoisting and redeclaration, parameter/var sharing, and
  duplicate body function declarations with the last declaration winning.
  Nested block functions are block lexical; in sloppy code they also follow
  Annex B.3.3/B.3.4 (see "Static semantics, modules and Annex B" below).
- `let`/`const` with temporal dead zones and immutable bindings, lexical blocks,
  hoisted ordinary function declarations within each block, named/anonymous
  function expressions, synchronous arrows with expression or block bodies,
  object/array binding patterns (array patterns take arrays and strings by
  index and other iterables through the iterator protocol, closing an
  unfinished iterator) and default/rest parameters, recursive calls, captured mutable environments and
  per-iteration `for (let ...)` environments, including a separate initializer
  environment for captured bindings.
- Array literals with holes (an elision extends `length` without creating the
  index), bounded index writes and writable `length`; plain data
  objects, shorthand properties and methods, dot/computed property access,
  optional chains and mutation. Array/call spread accepts arrays and strings;
  object spread copies enumerable own properties. Shared non-enumerable array
  methods include `push`, `shift`, `slice`, `splice`, and `includes`; string
  methods include `slice`, `codePointAt`, `startsWith`, and `indexOf`.
  String length/indexing use UTF-16 code units. Host-installed prototypes, data
  descriptors and accessors participate in property reads/writes; inherited
  accessors receive the original receiver. Read-only writes are ignored in
  sloppy code and throw in strict code. Function values expose `name`/`length`.
  Method calls pass `this`; arrows retain their enclosing receiver.
- `for (let/const/var pattern of value)` and `for (target of value)` over arrays
  and strings. Arrays read their live length each iteration; holes yield
  undefined. Strings iterate Unicode code points, preserving lone surrogates.
  Each `let`/`const` iteration creates a fresh binding for captured closures;
  the iterable expression sees the binding in its TDZ. `var` heads bind the
  hoisted variable, and an assignment target (identifier, member, or array or
  object destructuring target) is evaluated and assigned on each iteration.
- `for-in` (reardan/w#907, `runtime_global.w`) with the same heads, plus the
  Annex B.3.6 `for (var x = init in o)` initializer. It enumerates own keys
  (integer indices ascending, then string keys in creation order; never
  symbols), then each prototype's, skipping keys already seen on a nearer
  object whether or not they were enumerable, and skips a key whose property is
  deleted before it is reached. Keys are collected when the loop starts, so
  properties added during enumeration are not visited. `null`/`undefined`
  produce no iterations; strings and String wrappers enumerate their indices.
- The `in` operator (HasProperty through the prototype chain with
  ToPropertyKey, a TypeError for a non-object right operand) and `delete`:
  member deletion honours `configurable` (array `length` and String wrapper
  indices are not deletable; a strict failure throws a TypeError), deleting a
  sloppy identifier removes a configurable global property or an
  eval-created variable and returns false for other bindings, and other
  operands are evaluated and yield true.
- Destructuring assignment `[a, , b = 1, ...rest] = v` and
  `({a, b: t.x, [k]: c = 2, ...rest} = v)`, nested patterns, and
  destructured `catch ({a, b})` / `catch ([x])` parameters. Targets are
  evaluated before the value they receive, defaults name anonymous
  functions, array targets use the array/string fast path or the iterator
  protocol (closing an unfinished iterator), and object rest copies the
  remaining enumerable own string and symbol keys.
- The global object (reardan/w#907): global `this`, `globalThis`, built-ins
  as non-enumerable properties, and global `var`/function declarations as
  non-configurable enumerable properties visible through `this`. Global
  `let`/`const`/`class` live in a separate declarative record and do not
  become properties; a lexical declaration conflicting with a global
  `var`/function or a non-configurable global property (`undefined`, `NaN`,
  `Infinity`) is a SyntaxError, and a global function over a non-writable
  property a TypeError. Global accessor properties run for identifier reads
  and writes; assignment to a non-writable global is ignored in sloppy code
  and throws in strict code. Sloppy assignment to an unresolvable name creates
  a global property; strict code throws a ReferenceError. Sloppy functions
  receive the global object for an undefined/null `this` and a wrapper object
  for other primitives.
- Primitive wrappers (`runtime_wrappers.w`): `Number(value)`/`new Number`,
  `Boolean(value)`/`new Boolean`, `new String` and `Object(value)` (ToObject
  for every primitive except BigInt; a new object for undefined/null).
  `Number.prototype` (`valueOf`, `toString(radix)`, `toLocaleString`) and
  `Boolean.prototype` (`valueOf`, `toString`) are themselves wrappers of `+0`
  and `false`, `String.prototype` wraps `""`, and number/boolean property
  reads go through these prototypes. `Number.MAX_VALUE`/`MIN_VALUE` and the
  global `isNaN`/`isFinite` (with ToNumber) are installed.
- Direct and indirect `eval` (`runtime_eval.w`) reuse `js_parse`, `js_lower`
  and preflight. A parse or early error throws a catchable SyntaxError;
  unsupported eval code stops with status 6. Indirect eval (`(0, eval)(s)`,
  `var e = eval; e(s)`) runs as global code; direct eval runs in a new
  declarative environment inside the caller's, with its `this`. Sloppy eval
  code declares `var` and function names in the caller's variable
  environment (or as configurable global properties), where they are
  deletable; a name lexically declared in between is a SyntaxError, except a
  simple catch parameter (Annex B.3.5), and Annex B.3.3 block functions apply.
  Strict eval code, and every direct eval from strict code, keeps its
  declarations in its own environment. Non-string arguments are returned
  unchanged.
- Cooked templates normalize raw CR/CRLF, decode escapes into UTF-16, and
  interpolate undefined, null, booleans, numbers and strings. Number spelling uses
  JavaScript decimal/exponent thresholds, including negative zero, NaN and infinity.
  Substitutions execute once in source order; objects convert with ToString
  (ToPrimitive with `Symbol.toPrimitive`, then `toString`/`valueOf`).
- `= += -= *= /= &= |= ^= <<= >>= >>>=`, prefix/postfix `++ --`, if/while/do/for, labelled statements,
  labelled/unlabelled break/continue, return, throw, try/catch/finally and
  `switch` (strict-equality matching, one clause scope, fallthrough, default
  after unmatched cases).
- `new F(...)` for ordinary functions: `F.prototype` is created on first
  observation (with a `constructor` link), the new object inherits from it, and
  an object result replaces it. `instanceof` walks the prototype chain.
  `Error`, `TypeError`, `ReferenceError`, `SyntaxError`, `RangeError`,
  `EvalError` and `URIError` construct objects inheriting their prototypes
  (`name`, `message`, `constructor`; `Error.prototype.toString`), and
  engine-issued errors inherit the same prototypes, so `e.constructor ===
  TypeError` holds. Only engine-issued errors carry the host intrinsic brand.
  `String(value)` converts any value (a symbol gives its descriptive string)
  and `new String(value)` creates a String wrapper.
- Symbols (reardan/w#902): `Symbol([description])`, the ES2020 well-known
  symbols, `description`/`toString`, symbol-keyed properties, `typeof`.
  Object literals accept computed keys and `get`/`set` accessors; computed
  member keys use ToPropertyKey. `Function.prototype.call`/`apply` exist,
  and for-of and spread use the iterator protocol for objects with
  `Symbol.iterator` (closing the iterator on early exit). The runtime installs
  no `Object.prototype`: a minimal `Object` (`Object(value)`,
  `defineProperty`, `getOwnPropertyDescriptor`, `getPrototypeOf`) and
  `Array.isArray` are provided, and an object whose prototype chain has no
  `toString` converts as `Object.prototype.toString` (or, for arrays,
  `Array.prototype.join`) would. Function source text is not retained, so
  converting a function to a string reports unsupported.
- String.prototype `match`, `matchAll`, `replace`, `search` and `split`
  (see "String and RegExp Symbol methods" below).
- Classes (reardan/w#905, `runtime_classes.w`): declarations (TDZ lexical
  bindings) and expressions with constructors, methods, getters/setters,
  static members and computed/numeric keys; class code is strict and methods
  are non-enumerable and not constructible. `extends` takes any constructor
  expression or `null`; `super(...)` constructs through the parent with the
  current `new.target`, `super.x`/`super[x]` read and write through the
  method's [[HomeObject]] with `this` as receiver, and a derived
  constructor's `this` is in its TDZ until `super()` (ReferenceError; a second
  `super()` or an uninitialized `this` at return also throws one). `new.target`
  is the constructor (or `undefined` for a call). Calling a class constructor
  without `new` and assigning the inner class-name binding are TypeErrors.
  Anonymous functions, arrows and classes take their binding's name
  (NamedEvaluation) and `length` counts parameters before the first default or
  rest. The realm has no `Object.prototype` intrinsic, so a class without
  heritage has a null-prototype prototype object; constructors inherit
  `Function.prototype`. Class fields, private
  names and static blocks remain unsupported; generator, async and async
  generator methods (class and object-literal) run as described in
  "Generators and async functions" below.
- RegExp literals and `RegExp(pattern, flags)` / `new RegExp(...)` with string
  or RegExp arguments create objects with own `lastIndex` and the shared
  `exec`, `test`, `toString`, `source`, `flags` and flag accessors (see
  "RegExp patterns" below).

Unsupported syntax is rejected before execution, including module declarations
through the script API, tagged templates,
prototype-literal `__proto__`, loose equality and additional numeric
operators. Implicit operator coercions (`+`, relational and unary operators on
non-numbers) remain outside this subset. Computed binding-pattern keys remain
unsupported. `super` outside class methods and ordinary functions' implicit
`arguments` object are not implemented; accessing them reports unsupported
status. Explicit `arguments` parameters remain ordinary bindings. The global
object has no `Object.prototype` (no intrinsic exists), so it and every plain
object inherit nothing; `with` and BigInt wrapper objects are outside the
subset.

Native Promise, binary buffers/views and text-codec constructors are supported;
other constructor capabilities depend on installed host hooks. The runtime also
installs bounded Number, Math and Date operations; this is not a complete standard
library. BigInt literals lower to a distinct node for the bounded binary-boundary
implementation; arbitrary-precision arithmetic is not implemented. No DOM, timer
task queue or browser authority is installed by the runtime. The separate
[module API](javascript_modules.md) links and evaluates ES2020 module graphs,
cyclic ones included, on `module_graph.w`'s records. It supports default,
namespace and named imports, `export *` and `export * as ns` live bindings,
and TDZ for bindings that are not initialized yet. Browser module loading does
not yet support top-level await.

Scope conflicts are checked before installing bindings, so a rejected script
does not leave its otherwise fresh declarations in the temporal dead zone.
Named function-expression bindings ignore assignment in sloppy code and throw
in strict code. Strictness propagates into nested closures. The global environment
still combines lexical and variable bindings rather than implementing the full
ECMAScript Global Environment Record. These boundaries are not claims of complete
ECMAScript semantics; #492 remains the broader syntax/conformance track.

`js_runtime_bind(rt, name, callback)` installs a host function. Its W signature
is `fn(void*, list[js_value*]) -> js_value*`; cast the context to `js_runtime*`.
Arguments and their list are borrowed for the callback, and the callback must
return a value owned by this same instance. Use `js_runtime_number`,
`js_runtime_boolean`, `js_runtime_string` or the instance's `undefined_value`.
`js_runtime_throw` supplies a thrown value. `js_runtime_get/set` provide UTF-8
host property names; `js_runtime_member_read/write` accept explicit UTF-16 keys
and honor descriptors, prototypes and host hooks. `js_runtime_property/put` are
low-level own-property/binding operations, not descriptor-aware object access.
Foreign-instance values are rejected. Host code must cooperate with its own
cancellation/deadlines; the interpreter cannot preempt native code. Recursive
evaluation or invocation of the same instance returns null without changing the
active completion.

Use `js_runtime_invoke(rt, callable, arguments, step_budget)` to call a retained
JavaScript closure from a native event loop or another host entry point. Pass a
non-null borrowed `list[js_value*]` (an empty list means no arguments); the
callable and every argument must belong to the instance. The argument count is
bounded by `max_properties`. Foreign/null values or
non-callables return a thrown runtime error. The result uses the same completion
statuses and ownership as `js_runtime_eval`. Invocation consumes one dispatch
step plus the usual AST-visit steps, enforces depth/value limits, and propagates
JavaScript or host exceptions. Native callbacks remain cooperatively bounded.
It does not parse or retain a new script, so invoking a closure still works at
the retained-script cap. Register roots for any callable or arguments held by
host code across collection; the latest returned/thrown value is automatically
rooted by its completion. This entry point implements execution only: the host
owns event queues, timers and scheduling.

[`examples/javascript/events.w`](../../examples/javascript/events.w) retains an
arrow handler, performs collection, and dispatches a plain event object whose
result is formatted by a template. Run `./wbuild javascript_events_example`.
The host owns scheduling, event schemas and the exposed capabilities.

Host object integration uses fully specified descriptors, not partial ECMAScript
descriptor records. `js_runtime_define_data` takes a value and writable,
enumerable, configurable flags; `js_runtime_define_accessor` takes optional
same-instance getter/setter callables and enumerable/configurable flags.
`js_runtime_delete` respects configurability, and `js_runtime_set_prototype`
rejects foreign values, cycles and excessive chain depth. Prototype/accessor
edges participate in collection.

`js_runtime_set_host_hooks(rt, object, context, getter, setter)` installs
synchronous property callbacks. Both receive `(runtime, context, receiver, key)`;
the setter additionally receives the value. A null getter result or zero setter
result delegates to ordinary property lookup; a negative setter result rejects
the write. Returned values must belong to the instance. Callback contexts and
keys are borrowed; values retained only by native contexts need explicit roots.
Callbacks cannot collect or reenter evaluation and share depth/execution limits.

`js_runtime_host_callable` creates a callback with context, receiver and argument
list. `js_runtime_invoke_receiver` supplies an explicit receiver when invoking a
retained function; its ownership and budget contract matches `js_runtime_invoke`.
This supports browser event receivers without putting event scheduling in W.

Every AST visit consumes a step. Depth defaults to 256, live heap values to
100000, properties per object and UTF-16 units per string/key to 10000, retained
scripts to 1000, and source bytes per evaluation to 1048576. Configure
`max_depth`, `max_values`, `max_properties`, `max_scripts`, `max_source_bytes`
and `parse_limits` before evaluation. Parser limits include speculative work.
Value/property/string caps bound allocations independently of execution steps.
A limit abort returns control synchronously to an embedding event loop and
leaves prior side effects visible; it is not a resumable continuation.

Heap values are borrowed. The global environment and latest completion are
roots; retain additional host values with `js_runtime_root` and release them
with `js_runtime_unroot`. Root registration is idempotent, not reference-counted.
`js_runtime_collect` traces environments, closures and object edges iteratively
and reclaims unreachable cycles. Collection is permitted between evaluations
only; attempts from a callback return -1. The interpreter does not collect
mid-evaluation, so a heap limit can abort a long script even when intermediate
values are unreachable. Script ASTs stay owned until instance destruction,
bounded by `max_scripts`, ensuring closure bodies remain valid. The tests cover
cyclic collection, closure survival, realm isolation, host exceptions, execution
limits, and zero outstanding allocations after teardown.

## Promises and microtask checkpoints

`js_runtime_new` installs `Promise`, `Promise.resolve`, `Promise.reject`,
`Promise.prototype.then/catch`, and `queueMicrotask`. `new Promise(executor)`
calls its executor synchronously with resolve/reject functions. Settlement is
first-call-wins, including adoption of a pending native promise. Reactions run
as FIFO microtasks, propagate missing handlers, adopt returned native promises,
reject direct self-resolution, and turn handler/executor throws into rejections.

Hosts create pending promises with `js_runtime_promise_new(rt)` and settle them
with `js_runtime_promise_settle(rt, promise, value, rejected)`, where `rejected`
is zero for resolution and nonzero for rejection. Both values must belong to
that runtime. Host-retained pending promises need ordinary roots. Settlement
never invokes JavaScript. Pending reactions, queued jobs, captured resolvers,
and settlement values participate in collection.

Call `js_runtime_drain_microtasks(rt, budget)` at a host checkpoint, such as after
a script, event, or timer callback. Evaluation does not drain automatically.
The returned instance-owned completion replaces the prior completion, so inspect
or retain its value first. Reentry returns null. Draining charges one step per
job plus normal AST work and shares one budget across recursively queued jobs.
A thrown `queueMicrotask` callback stops the checkpoint with status 2; Promise
handler throws are converted to rejection. Resource limits remain status 5.
Unstarted jobs stay queued and rooted; a started job is not replayed after an
abort. As elsewhere, a limit abort can leave prior effects or promises pending.
`max_microtasks` defaults to 10000 queued jobs; `max_properties` also caps each
pending promise's reactions. Queue storage compacts consumed entries.
`js_runtime_clear_microtasks(rt)` cancels queued jobs between executions; it does
not remove reactions attached to still-pending promises.

During evaluation (including microtask jobs), resolving a promise with an
object reads its `then` property, which may run a getter (a throw rejects), and
assimilates a callable `then` through a queued NewPromiseResolveThenableJob with
fresh first-call-wins resolving functions. Host settlement through
`js_runtime_promise_settle` between evaluations still invokes no JavaScript and
fulfills with the object itself. `Promise.prototype.constructor` is `Promise`.

This is a native-promise subset: Promise combinators/finally, subclass/species
behavior, unhandled-rejection reporting and general constructor semantics are
not implemented. Async functions await on this queue (next section).
Constructor syntax is lowered and printed as `construct` AST nodes, with tests
for member callees and trailing method calls.

## Generators and async functions

reardan/w#906 adds generator functions, async functions and async arrows, async
generators, `yield`/`yield*`, `await` and `for await (let/const x of ...)`, in
declarations, expressions and class/object-literal methods
(`runtime_coroutines.w`).

**Design: a resumable evaluator, not a CPS transform.** The interpreter stays a
recursive tree walker. A `yield` or `await` returns the internal completion
status 7 (suspension); while it unwinds, every construct with local progress
(blocks and programs, `var`/`let` declarators, `if`, loops including for-in
(the remaining keys are kept in the frame), for-of and
for-await, `switch`, `try`/`catch`/`finally`, calls and `new` with their
evaluated callee, receiver and arguments, member reads, assignments, binary and
conditional operators, array/object literals including spreads and computed
keys, templates, class heritage and computed member keys, and `return`/`throw`)
saves a small heap frame: its node, a phase and the values and scope it already
computed. Frames are pushed innermost-first onto the activation record. On
resume the body is evaluated again from the top; each construct pops its frame
(`js_frame_resume`, which checks it belongs to that node), skips the work it
already did and descends into the suspended child, and the innermost `yield` or
`await` receives the resumption (`next` value, `throw`, or `return`). A CPS or
state-machine lowering was rejected because every evaluator path would need a
second form and the AST would have to be rewritten per function; the resumable
approach keeps a single evaluator with only local save/restore code in the
constructs above. Preflight (`js_coroutine_supported`) rejects, with status 6,
a coroutine body that uses a construct without resume support where a
suspension could occur (for example `super` member forms, optional-call chains,
a `yield` inside a for-in/for-of head or inside a destructuring-assignment
pattern; the right operand of a destructuring assignment may suspend), so a
missing frame is never discovered mid-execution.

Generator objects implement `next`/`return`/`throw` on %GeneratorPrototype%
(states suspended-start, suspended-yield, executing and completed; a reentrant
call throws a TypeError, and `return`/`throw` run pending `finally` blocks).
`yield*` delegates to any iterable through the iterator protocol, forwarding
`throw`/`return` and closing the inner iterator as the specification requires;
arrays and strings get built-in iterators, and %IteratorPrototype% provides
`[Symbol.iterator]`. Async functions return a native promise and suspend on
`await` with PromiseResolve plus a reaction on the existing microtask queue, so
await order matches engines (a native promise is awaited in one tick).
Async generators keep the specification's request queue (AsyncGeneratorEnqueue,
drain, AwaitReturn, `return` resumption awaiting its value) and `yield` awaits
its operand. `for await` uses `Symbol.asyncIterator` or wraps a sync iterator
with %AsyncFromSyncIteratorPrototype%, awaits each result and closes the
iterator on early exit. Array binding patterns over non-array iterables (and
arrays whose `Symbol.iterator` was replaced) step the iterator protocol and
close an iterator they leave open. A `Function` global (`Function.prototype`
and its `constructor`) makes `f instanceof Function` hold for every function
kind; calling it with source text reports unsupported.

**Budget and limits for suspended frames.** A suspended activation holds no
native stack: it is a heap record (function node, environment, frames, request
queue, promise) traced by collection from the generator object or from pending
promise reactions, so suspended generators survive `js_runtime_collect` and
are reclaimed once unreachable. Frames are ordinary heap values counted
against `max_values`; if the heap is full while a suspension saves its frames,
the evaluation ends with status 5 instead. Steps are charged per host entry
(each `js_runtime_eval`, host invocation or `js_runtime_drain_microtasks`
checkpoint has its own budget), and a resume charges the normal per-node steps
for the descent back to the suspension point, so deeply nested suspensions
cost proportionally to their depth on every resume. A limit (status 5) or an
unsupported operation (status 6) while a coroutine runs completes it: the
generator is closed (later `next` calls return `{value: undefined, done: true}`)
or the async function's promise stays pending, and the status propagates to
the host. Status 5/6 never run `finally` blocks, as elsewhere.

## Preserve source during edits

`js_rewrite_module_specifiers(result, from, to, &length)` returns an owned edited
buffer. It matches decoded static specifiers and escapes replacement strings.
For general edits, use `js_source_edit_new(offset, length, replacement,
replacement_length)` and `js_source_edits_apply`. Overlapping, ambiguous
same-offset, and out-of-range edits fail explicitly. Free edits and output when
done. The original parse result is unchanged; reparse edited text for new spans.
The AST printer produces fresh formatting; source edits preserve untouched
comments and formatting.

## Built-in library

The runtime ships a bounded standard library in leaf modules installed by
`js_runtime_new` (the `runtime_port_*.w` files, one install function per
cluster). Every native method charges the active evaluation budget and the
runtime quotas (`max_properties`, string length, microtasks); exhaustion
reports status 5.

- **Object, Reflect, JSON:** `Object.prototype` and the `Object` statics
  (`create`, `defineProperty`, `keys`, `freeze`/`seal`/`preventExtensions` and
  their predicates, `hasOwn`, ...), `Reflect` (including `construct`/`apply`),
  `JSON.parse`/`JSON.stringify` (no replacer, reviver or indent: status 6) and
  array `length` descriptors.
- **Array:** a callable `Array` with `@@species`, and generic prototype methods
  (`push`/`pop`/`shift`/`unshift`/`slice`/`concat`/`join`/`indexOf`/
  `lastIndexOf`/`every`/`some`/`forEach`/`map`/`filter`/`find*`/`reduce*`).
- **String:** `charAt`, `charCodeAt`, `fromCharCode`, `substring`, `trim*`,
  full-mapping `toLowerCase`/`toUpperCase` (Unicode 12.1 data in
  `unicode_case_12_1.txt`, regenerated by `tools/javascript_unicode_case.py`).
- **Number, Math, globals:** `Math.pow`, `parseInt`/`parseFloat` (also on
  `Number`), shaped global `isNaN`/`isFinite`.
- **Function, Error:** callable `Function.prototype` with bounded `call`,
  `apply`, `bind`, `toString` (native/bound only), branded Error constructors
  with `cause`, `Error.isError` and `AggregateError`.
- **Promise:** `finally`, `all`, `race`, `allSettled` over arrays, strings and
  iterators (an abandoned iterator is closed).
- **Evaluator:** implicit coercion for `+`, bitwise operators, `==` and
  property keys; the `arguments` object (unmapped and mapped); `%` for Number
  and BigInt; deep `&&`/`+`/`?:` chains evaluated with a bounded work list;
  eval var/function declarations are rejected on a non-extensible global.

Known gaps: relational operators do not coerce non-numbers, BigInt bitwise
operators are outside the subset, `Function.prototype.toString` fails for
ordinary functions (the AST keeps no source text), and `Promise.any` is absent.
`bin/port_probe` (`tests/javascript/port_probe.w`) is the progress probe for
these builtins.

## Qualification and current boundaries

```sh
./wbuild javascript_lexical_test javascript_parser_test javascript_validation_test \
  javascript_bindings_test javascript_restrictions_test javascript_ast_test \
  javascript_roundtrip_test javascript_transform_test javascript_text_test \
  javascript_runtime_test javascript_runtime_string_regexp_test javascript_runtime_invoke_test javascript_runtime_promises_test javascript_browser_runtime_test \
  javascript_runtime_objects_test javascript_runtime_environments_test \
  javascript_standards_early_test javascript_conformance javascript_test262
./wbuild javascript_compatibility
# Native Apple Silicon equivalent, including generic runtime/importer gates:
tools/mac/run_javascript_tests.sh
```

The ordinary test targets require no Node installation. The explicit compatibility
target requires Node v20.19.3 and fails visibly if it is missing or differs. It
runs pinned Test262 syntax variants (respecting test metadata), a pinned real
source fixture, bounded growth cases, and controlled execution comparisons. Thirty-one additional cases compare actual W runtime
completion values with fresh Node realms, covering arrows, per-iteration capture,
Unicode iteration, template cooking/number spelling, abrupt completions, TDZ and
RegExp matching (captures, lookaround, Annex B escapes, case folding, `u` mode,
`lastIndex`, the constructor and `\p{...}` property escapes in and outside
classes, with and without `u`, on characters whose properties are the same in
Unicode 12.1 and Node's Unicode) and the String/RegExp Symbol methods
(`match`, `matchAll`, `replace` substitutions and replacers, `search`, `split`,
Symbol dispatch, coercion order, sticky/global `lastIndex`, user `exec` and
species).
It also executes the actual builder and transformer, checks their output with
both parsers, and compares original/transformed behavior and untouched bytes.
`bin/javascript-compatibility.json` records results. This small corpus is a
regression gate, not a Test262 pass-rate claim. It does not execute arbitrary
Test262 runtime tests or resolve their module graphs.

Vendored upstream grammars/base helpers and their hashes, license, 188-site
adaptation ledger, and strict-import blockers live under
`libs/extras/grammars/antlr_to_pg/testdata/antlr/javascript/`. Compatibility
fixtures and provenance live under `tests/javascript/corpus/`.

The [native execution ledger](../../tests/javascript/conformance/README.md)
executes pinned local fixtures in W with exact expected-failure accounting and
separate parse, early-error, lowering and execution observations. It is not a
standards pass-rate claim. The separate [bounded Test262 runtime profile](../../tests/javascript/test262/README.md)
executes pinned upstream tests with native W assertion overrides and explicit
PASS/FAIL/UNSUPPORTED/ERROR results. Run `./wbuild javascript_test262` to save its
report to `bin/test262-conformance.json`. Its reviewed per-variant baseline fails
on unexpected support changes. Use
`bin/test262_conformance --require-all` to fail on every unsupported
variant as well. The same run then executes the `upstream-harness-v1` profile:
the pinned `sta.js`, `assert.js` and declared includes run unmodified in each
realm before the test, module tests load their pinned `_FIXTURE.js` graphs
through the module loader, and the report's `full_harness` object records its
counts and `pass_rate`. Full-suite execution remains deferred.

Early-error checks include async/generator parameter expressions and duplicate
parameters, duplicate module export names, missing local exports, chained labels,
complete RegExp pattern validation (below), contextual `yield`/`await`,
cross-module export resolution and the Annex B syntax described in
[Static semantics, modules and Annex B](#static-semantics-modules-and-annex-b).
#### Syntax profile: ES2021 (partial)

The base profile is ES2020. reardan/w#904 advanced it to **ES2021** for two
low-risk, self-contained candidates, now implemented end to end (lexer,
grammar/AST, lowering, printing and the bounded runtime):

- **Numeric separators** — `1_000`, `0xDE_AD_BE_EF`, `1_000.000_1`, `1_000n`,
  `0b1010_0001`, `0o7_7`. A `_` is accepted only between two digits of the same
  run; leading, trailing, doubled, radix-prefix/dot/exponent/`n`-adjacent and
  leading-zero (legacy-octal / non-octal-decimal) placements are rejected as the
  SyntaxError V8 gives. Value and BigInt parsing ignore the separators.
  (`libs/extras/javascript/lexical.w` `js_number_run`,
  `runtime_compat.w` `js_runtime_numeric_literal`, `bigint.w` `js_bigint_literal`.)
- **Logical assignment** — `&&=`, `||=`, `??=`, with correct short-circuit
  semantics (the right operand is evaluated and stored only when the operator
  does not short-circuit on the current value).
  (`libs/extras/javascript/runtime.w` `js_runtime_logical_assignment` /
  `js_runtime_logical_skip`.)

The corresponding Test262 feature tags (`numeric-separator-literal`,
`logical-assignment-operators`) are enabled in
`tools/test262_conformance_lib.w`.

Deferred to follow-up issues (heavier, not in this profile step): the RegExp
`v` (unicodeSets) flag, import attributes (`import ... with { ... }` / the older
assertions), class fields / private names / static blocks, and string
import/export names. Those remain rejected.

Remaining static-semantics work beyond that profile: other syntax newer than
ES2020 (string export names, import attributes), which Node accepts. Label
names have their own contextual checks, so
strict `eval`/`arguments` labels are valid while generator `yield`, async `await`,
and module-reserved labels are rejected. This integration does not support TypeScript, JSX, or post-ES2020 syntax
as a compatibility contract. Full-edition acceptance requires expanding the
pinned corpus and eliminating these exclusions before closing #492 as complete
ECMAScript compatibility.

### Static semantics, modules and Annex B

reardan/w#840 audited the parser against the ES2020 "Static Semantics: Early
Errors" clauses with a differential oracle (each snippet checked with Node's
`vm.Script` for scripts and `node --check` for modules). That audit used Node
v22; the compatibility gate pins v20.19.3. `javascript_compatibility` also
passes when its version pin is bypassed under v22.

- **Contextual keywords.** The grammar has no `[Yield]`/`[Await]` parameters, so
  pure predicates in `predicates.w` recover them from the consumed tokens: the
  innermost enclosing function (arrows included) decides whether `yield` starts
  a YieldExpression and `await` an AwaitExpression. Anywhere else both are
  identifiers, checked against strict mode, the module goal and the context:
  `var yield`, `function f(await)`, `yield => 1` and `() => yield` inside a
  generator parse in sloppy code. A FunctionDeclaration's name follows the
  enclosing context (`function* yield() {}` is valid sloppy code), a
  FunctionExpression's its own (`(function* yield() {})` is not). The scan
  to the enclosing function is memoized per token in the stream
  (`pg_token_stream_memo_get`/`_set`, dropped when rollback rescans a
  token), so n contextual keywords cost O(n) overall; template `${` counts
  as a bracket and template text is never one. Inside a still-open
  `name(`, the predicate looks past the balanced list for a method body's
  `{` (memoized on the opener), so `m(a = yield) {}` in a generator takes
  the method's context; a line break before that `{` reads as a call and a
  block unless the name follows an object literal's `,`. Method computed
  keys are validated in the enclosing context. A parenthesized class
  heritage (`class C extends (B) {`) is never a function head, so the class
  body keeps the enclosing context.
- **`[~In]` and `let` substatements (reardan/w#903).** `js_relational_in`
  rejects a relational `in` at the top level of a for head's first clause,
  which gives both `for (var x = a in b;;)` its early error and Annex B.3.6
  `for (var x = 1 in o)` its parse; the initializer is valid only for a
  sloppy `var` name with `in` and lowers to `for_in(var)` over
  `default_pattern(identifier, initializer)`. In a single-statement position
  (if/else/loop/with bodies and labels) `let` followed by a line break is an
  identifier expression statement, as in Node: `if (x) let\ny` is
  `if (x) let; y;`.
- **Early errors added:** duplicate `__proto__: value` in object literals (not
  in assignment patterns), `let` as a let/const bound name, comma expressions
  after `for (... of`, `for (let.x of ...)`, labelled functions as if/loop/with
  bodies (IsLabelledFunction), tagged templates in optional chains, and
  `new a?.b()`. A nested destructuring rest element is no longer reported
  against the outer pattern.
- **Cross-module export resolution.** `module_graph.w` builds ES2020 source
  text module records (ParseModule's import, local, indirect and star export
  entries, with re-exported imports rewritten to indirect entries) for a graph
  loaded through a caller-supplied loader, then runs ResolveExport for every
  import and indirect export: `export * from` star exports, ambiguous star
  bindings (the same binding reached twice is not ambiguous), `export * as ns`,
  "default is never star-exported" and indirect re-export cycles. Failures are
  SyntaxErrors at the "resolution" phase (unloadable specifiers are
  ReferenceErrors). `js_module_namespace_names` lists a namespace's keys without
  ambiguous names. The runtime loader (`modules.w`) links and evaluates
  graphs on these records (see [javascript_modules.md](javascript_modules.md)),
  and the Test262 adapter also runs this static linker for every module test.
- **Annex B.1.1 and B.1.3.** Sloppy legacy octal literals (`010` is 8) and
  NonOctalDecimal literals (`08`, `019.5`) evaluate; a legacy octal literal
  takes no fraction, exponent or BigInt suffix (`07.5` is an error). Strict
  code still rejects both, and legacy string escapes. `<!--` comments and
  line-leading `-->` comments (also after a multi-line comment containing a
  line break) are comments in scripts and SyntaxErrors in modules.
- **Annex B.3.2-B.3.5 functions.** Sloppy blocks and switch clauses may repeat
  a plain function name. In sloppy function and script bodies a block-level
  function also gets a var binding initialized to `undefined`, updated when its
  declaration is evaluated, unless a parameter, an enclosing let/const/class or
  an enclosing block function of that name would make `var f` an early error;
  `if (x) function f() {}` acts as a braced block (`runtime_annexb.w`). Strict
  code keeps block functions block-scoped.
- **Function-call assignment targets.** Decision: follow the Annex B web-compat
  rule for non-strict code. `f() = 1`, `f() += 1`, `f()++`, `--f()` and
  `for (f() in/of o)` parse in sloppy scripts and evaluate the call, then throw
  a ReferenceError (the for-in/of form on its first iteration). Strict
  code and modules keep the ES2020 early SyntaxError; V8 defers those too, so
  this is a deliberate difference from Node. Optional calls, `new`, tagged
  templates, `import()` and destructuring targets stay early errors, as in Node.

Tests: `javascript_early_errors_test`, `javascript_module_graph_test`,
`javascript_runtime_annexb_test`, and the pinned Test262 variants listed in the
[Test262 profile](../../tests/javascript/test262/README.md).

### RegExp patterns

`libs/extras/javascript/regexp_syntax.w` parses every RegExp literal with the
ES2020 Pattern grammar (sec-patterns), including Annex B.1.4 for patterns
without `u`, and reports each early error as a SyntaxError diagnostic:

- Escape values: `\u{...}` above U+10FFFF or malformed, incomplete `\x`/`\u`,
  `\c` without a control letter, decimal escapes beyond the capture count, `\0`
  followed by a digit and identity escapes other than syntax characters and `/`
  are errors with `u`. Without `u`, Annex B reinterprets them as legacy octal,
  identity or literal-backslash escapes (`/\8/`, `/\101/`, `/\c/`, `/\u{2}/`).
- Class ranges: out-of-order ranges are always errors; a class escape
  (`\d`, `\p{...}`) at either end of a range is an error with `u` and makes
  the `-` literal without it.
- Named groups: names follow RegExpIdentifierName (Unicode 12.1 ID_Start/
  ID_Continue, `\u` escapes including surrogate pairs), duplicates are errors,
  and `\k<name>` must name a group anywhere in the pattern whenever the pattern
  has a group name or `u`. Without either, `\k` is an identity escape.
- Unicode property escapes (`u` only): `General_Category`/`gc`, `Script`/`sc`
  and `Script_Extensions`/`scx` values, lone General_Category values and the
  ES2020 binary properties, with exact (non-loose) names, pinned to Unicode 12.1
  PropertyValueAliases. Values added after 12.1 (for example `Script=Kawi`) and
  the Unicode 13 emoji aliases (`EPres`, ...) are rejected, where Node v20
  (Unicode 15.1) accepts them. `tools/javascript_regexp_property.py` fails if
  these name tables drift from the vendored 12.1 PropertyValueAliases.
- Structure: unbalanced groups/classes, invalid group syntax, quantifiers
  without an atom, reversed or lone braced quantifiers, quantified lookbehind and
  (with `u`) quantified lookahead and lone `{`, `}` or `]`.

The `v` flag and later RegExp syntax (modifiers, duplicate names in separate
alternatives) are outside the ES2020 lexer profile.

The interpreter compiles the same parse tree into a backtracking matcher
(`regexp_runtime.w`) with the ECMAScript semantics for greedy/lazy and counted
quantifiers (per-iteration capture reset and empty-iteration checks),
backreferences (including forward and case-insensitive references), lookahead,
lookbehind (matched right to left), word boundaries, `m`/`s` line handling,
`u` code point matching, and `g`/`y` `lastIndex` handling (a `lastIndex` inside a
surrogate pair starts at the pair, as in V8). `exec` results carry `index`,
`input` and `groups`. Case-insensitive Canonicalize uses simple case folding
with `u` and single-unit uppercase mapping without it; both tables are generated
by `tools/javascript_regexp_case.py` from the vendored Unicode 18.0 UCD files in
`tools/unicode/` into `regexp_case.w`. Every matcher instruction charges the
evaluation step budget, so catastrophic backtracking ends with a limit
completion. A greedy quantifier over a single character, class or `.` runs as
one `REPEAT` instruction that charges a step per character and gives characters
back from a single backtracking record, so `^\p{L}+$` over a long input needs
constant stack. Counted quantifiers over larger atoms expand to a bounded
program; patterns that exceed it are unsupported. Patterns, flags, inputs and
`lastIndex` convert with ToString/ToLength (`new RegExp(1)`, `r.lastIndex = '1'`).

Unicode property escapes (reardan/w#901) match every property the parser
accepts: General_Category values and groups, Script, Script_Extensions and the
53 ES2020 binary properties, `\p` and `\P`, inside and outside classes and
combined with `i` (through Canonicalize, like any class). Without `u`, `\p{L}`
is the Annex B identity escape `p{L}`. `regexp_property.w` holds the tables,
generated by `tools/javascript_regexp_property.py` from the Unicode 12.1.0 UCD
files vendored in `tools/unicode/12.1.0/` (provenance and SHA-256 pins in its
`PROVENANCE.txt`; `--check` reports a stale table, `--verify` compares the
compiled tables with the UCD for every code point). General_Category and
Script are run partitions, Script_Extensions the runs whose set differs from
Script, and each binary property is stored as ranges XORed with the cheapest
other property (for example Lowercase relative to Changes_When_Titlecased);
the data is about 45 KB. Lookups report an interval with the same answer, and
the matcher caches it, so consecutive characters in one block cost a compare.

**Unicode version pin.** Property names and property data come from one
version, Unicode 12.1, the version current for ES2020 and the one the
identifier tables (`unicode.w`) use. The two must not be split: with newer data
behind 12.1 names, `\p{Script=Unknown}` would exclude Kawi letters whose script
`\p{Script=Kawi}` cannot name, `\p{Assigned}` would include characters that
`\p{Script=...}` cannot place, and `\p{ID_Start}` would disagree with what
the lexer accepts in identifiers. The cost is visible against newer engines:
characters assigned or reclassified after 12.1 (for example U+1FAD0, assigned
in 13.0) keep their 12.1 properties (`\p{Cn}` matches U+1FAD0; Node 20 and
Test262's Unicode 17 data say So). Case-insensitive Canonicalize is not part of
the pin: it uses the vendored latest UCD, because its tables are not reachable
by name and Unicode's case-folding stability keeps them equal to 12.1 for
nearly every 12.1 character. The known exceptions on characters assigned in
12.1 are three foldings added in 15.0 (U+1FD3 to U+0390, U+1FE3 to U+03B0,
U+FB05 to U+FB06) and six non-`u` uppercase mappings to capitals encoded in
16.0 (U+019B, U+0264, U+0277, U+027C, U+AB4B, U+AB4C).

Test262's `built-ins/RegExp/property-escapes/generated/` files at the pinned
revision encode Unicode 17.0. 226 of the 441 code-point files pass and are
pinned (116 Script, 82 Script_Extensions, 12 General_Category and 16 binary
properties, each in sloppy and strict mode). Of the other 215, 44 name one of
the 22 scripts added after 12.1 and 5 use the Unicode 13 emoji aliases
(`EComp`, `EPres`, ...), so validation rejects them; the rest expect characters
that their property gained, lost or changed after 12.1. An independent
comparison of the vendored 12.1 data with each test's expected code points
predicts exactly this split. The
`strings/` files need the `v` flag. The native Test262 profile overrides
`regExpUtils.js`'s `buildString`/`testPropertyEscapes` (see the
[Test262 profile](../../tests/javascript/test262/README.md)).

### String and RegExp Symbol methods

`regexp_methods.w` implements ES2020 sec-string.prototype.match through
sec-regexp.prototype-@@split (reardan/w#902):

- `String.prototype.match`, `matchAll`, `replace`, `search` and `split` call
  the argument's `Symbol.match`/`matchAll`/`replace`/`search`/`split` method
  whenever the argument is not undefined or null (so a user object can supply
  its own); otherwise they coerce it and create a RegExp (`matchAll` with
  `g`). `replace` and `split` with a non-RegExp separator use string search.
- `RegExp.prototype[Symbol.match/matchAll/replace/search/split]` read
  `global`, `unicode`, `flags`, `lastIndex` and `exec` through ordinary
  property access and call `exec` when it is callable (RegExpExec), so they
  work on RegExp-like objects. Global and sticky matching follow the `lastIndex`
  rules, empty matches advance by code point with `u`, `search` restores
  `lastIndex`, and `split` and `matchAll` copy the RegExp through
  `constructor[Symbol.species]` (`RegExp[Symbol.species]` is a getter returning
  `this`). `matchAll` returns a RegExp String Iterator.
- `replace` implements GetSubstitution: `$$`, `$&`, `` $` ``, `$'`, `$n`/`$nn`
  (two digits when they name a group) and `$<name>`. Function replacers get
  the match, captures, position, input and (when present) the groups object.
- `RegExp.prototype.test`, `toString` and the `flags` getter are generic, and
  `RegExp(pattern)` returns a RegExp-like pattern whose `constructor` is
  `RegExp` unchanged (IsRegExp honours `Symbol.match`).
- Budget: each exec, loop iteration and copied or substituted code unit is
  charged to the evaluation step budget, in addition to the matcher's own
  instruction charges; results obey the instance's string length limit.

The ES2020 algorithms are followed where later editions differ, so a few
behaviours differ from Node v20 and the current Test262: `matchAll` accepts a
non-global RegExp, `Symbol.match`/`replace` read `global`/`unicode` rather than
`flags`, and String methods look up `Symbol.*` methods on primitive arguments.
Those Test262 files are not pinned.

Generic infrastructure and restrictions are documented in
[ParserGenerator](parser_generator.md): stateful mode is opt-in, lexer guards and
AST predicates must be pure, custom host state must participate in snapshots,
and stateful recovery/streaming and ANTLR `more` remain unsupported. Existing
eager grammars retain their generation behavior.
