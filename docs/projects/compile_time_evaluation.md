# Compile-time function evaluation

**Status:** design, with a prototype. Unit S1 of
[rattle_gap_plan.md](rattle_gap_plan.md). Nothing here is in the
compiler: the prototype is a tool (`tools/wconsteval.w`,
`tools/const_eval_core.w`) and a test target (`const_eval_test`). The
compiler's behaviour for existing programs is unchanged.

**Depends on:** F1, the computed effect sets
([effect_marks.md](effect_marks.md), `compiler/effects.w`), which is
built; and checkpoint B of [ast_completion_plan.md](ast_completion_plan.md)
(C4 in [rust_gap_plan.md](rust_gap_plan.md)), which has started and whose
coverage decides how much of the language can be evaluated.

## Summary

A place that needs a compile-time constant may call a function. The
compiler runs the call with an interpreter and stores the result as if it
had been written as a literal.

```w
int crc32_entry(int n):
	int word = n
	for k in range(8):
		if ((word & 1) != 0): word = shr(word, 1) ^ crc32_poly()
		else: word = shr(word, 1)
	return word & crc32_mask32()


const int crc32_first = crc32_entry(1)       # 0x77073096, in the image
int[bits_to_words(max_bits)] bitmap          # a computed array length
```

The design in one paragraph:

- **Where.** Only where the language already requires a constant: a
  global's initializer (`const` or not), an item of a brace initializer,
  an enum value, a default parameter value, `@align`, and an array
  length. There is no new syntax and no marker at the call. An ordinary
  call inside a function body is never evaluated at compile time by this
  feature.
- **Which functions.** Any function defined earlier whose computed effect
  set is empty. That is 1,634 of the 5,642 functions `symbols --json w.w`
  lists today. `@pure` pins the promise at the definition; there is no
  `@const` mark.
- **What they may do.** Integer arithmetic at the target's word size,
  locals, `if`, loops, calls of other such functions, recursion; later
  fixed arrays and structs held by value. No heap, no addresses, no
  floats, no reads of non-`const` globals. The effect set does not rule
  all of those out, so the interpreter refuses them when it reaches
  them, naming the construct.
- **How.** An interpreter in the compiler walks the function's tree. Its
  values are the target's words held in host-independent limbs, so a
  32-bit compiler building a 64-bit program and the reverse compute the
  same bytes. It counts steps and stops with an error at a limit.
- **Where the tree comes from.** The callee is parsed again on demand,
  from its recorded source span, by the record-only parser that
  checkpoint B already has. Nothing is kept for the purpose. Keeping the
  trees of every effect-free function instead would cost about 32 MB on
  the self-compile, against D2's target of 80 MB for the whole compiler.

The prototype evaluates three 256- and 64-entry tables, including the
CRC-32 table, for an x86 and an x64 target, from a 32-bit and from a
64-bit build of the evaluator. All four results are byte-equal to the
tables the same functions produce at run time on the matching target.

## Why

### What the tree does today

**Tables built at first use.** `libs/extras/compress/crc32.w` says in
its header that the table "is a pure function of the one polynomial
word", and then builds it at run time:

```w
int* crc32_table_cache


int* crc32_build_table():
	int* table = cast(int*, malloc(256 * __word_size__))
	...
	return table


int* crc32_table():
	if (crc32_table_cache == 0): crc32_table_cache = crc32_build_table()
	return crc32_table_cache
```

The costs are written in the same header. Every `crc32_update` call pays
a test and a call. The first-use build "is NOT synchronized", so "a
program that checksums from more than one thread must make one crc32
call ... before starting its workers". And the effect set of every
caller is polluted: `symbols --json` reports `crc32_of` as
`["alloc", "global_write"]`, so nothing that checksums can be `@pure` or
`@no_alloc`, although a checksum is as pure as a function gets.

The pattern `if (x_cache == 0): x_cache = build()` appears 14 times in
11 files, and the tree declares at least 49 file-scope `*_cache`
variables (counting only `int`, `int*` and `char*` ones).
`libs/extras/compress/inflate.w` goes further: its five RFC 1951 tables
are comma-separated numbers in string literals, parsed by
`inf_parse_csv` at first use (`inf_init_tables`), because a fixed-array
global cannot be initialized from an expression and a brace initializer
needs a width on every item.

**Constants that cannot be written as constants.** A hex literal with
bit 31 set means different things on the two word sizes, so the tree
has 19 functions whose names end in `mask32` that compute `0xFFFFFFFF` at run time
(`lib/sha256.w`, `lib/rand.w`, `lib/bytes.w`, `crc32.w`, ...). Each is
called inside inner loops and relies on the inliner. `const int
crc32_mask = crc32_mask32()` is what the author meant; today it is

```
error: initializer for global 'crc32_mask' must be a compile-time constant, got 'crc32_mask32'
```

**Generated data modules.** `tools/generate_grapheme_data.w` and five
other `tools/generate_*.w` programs write `.w` files of literals as
build steps. That is the right tool when the input is a data file
(Unicode tables, a font). It is heavy for a table that is twenty lines
of arithmetic, which is why the CRC and inflate tables did not use it.

**Array lengths.** A fixed array's length is a decimal literal and
nothing else. `type_name_array_suffix` (`grammar/type_name.w`) reads it
with `atoi`. `const int n = 4` followed by `int[n] table` is "array
length must be positive" (W0142, because `atoi("n")` is 0), and
`int[2 + 2]` is "']' expected". So sizes that depend on each other are
repeated as numbers with a comment.

### What the fixture says

`tests/toplevel_init_nonconstant_fixture.w` freezes the current rule
with exactly the program this design accepts:

```w
int compute():
	return 7


int computed = compute()
```

Its comment gives the reason: "nothing runs before main to evaluate a
call". That stays true. This design does not run anything before `main`;
it runs `compute` inside the compiler.

## Constant evaluation today

There are two layers and they do different jobs.

**The front-end folder** is what "compile-time constant" means in the
language. It is written twice, once per front end, with the same
structure: `const_primary` to `const_or` in `grammar/program.w`
(streaming) and `ast_const_primary` to `ast_const_or` in
`grammar/ast_constant.w` (AST). Both are entered through
`parse_constant_literal(what, name)` in `grammar/program.w`, which is the
single door:

| Context | Caller |
| --- | --- |
| Global initializer, `int x = 5` | `global_initializer`, `grammar/program.w`; `grammar/ast_global.w` |
| Brace initializer item, `{int32 5, pad 8, &g + 8}` | `global_brace_initializer`, `grammar/program.w` |
| Enum value | `grammar/enum_declaration.w` |
| Default parameter value | `parse_constant_default`, `grammar/program.w` |
| `@align(n)` | `grammar/object_attributes.w` |

What the folder accepts: decimal, hex, binary and character literals,
`true`, `false`, `sizeof(T)`, `__word_size__`, the name of an enum
constant or of an integer `const` global defined earlier, parentheses,
unary `- + ~`, and binary `* / % + - << >> & ^ |`. Anything else is
W0149, "must be a compile-time constant, got '...'".

Its value model is **int32 on every target**. `const_checked` reports
"constant expression overflows 32 bits" (W0146) for any result outside
int32, using range checks that are right on a 32-bit and on a 64-bit
host (`const_fits32`, and a guard so `r / a` never runs as `MIN / -1`).
A shift count outside 0..31 is W0145; a zero divisor is W0144. A
word-sized global on x64 is stored as that int32 sign-extended. So
`const int big = 1 << 40` is an error on x64 too, and the only way to
put a 64-bit integer in the image is two `uint32` items in a brace
initializer. The folder never evaluates a float: `float half = 1.5` at
file scope is "cannot initialize global 'half' of type 'float' at its
declaration".

**Where the bytes go.** `write_global_initial_value` and
`global_data_store` write the value into the global's reserved bytes: in
`data` when `data_split` is set (every file target), otherwise in `code`
(the REPL and wdbg). There is no start-up code. A later constant
expression that names a `const` global reads the bytes back from the
image (`const_symbol_value`), and on the x86 family a read of a `const`
integer global in ordinary code becomes an immediate
(`const_global_note`). A fixed-array global is a two-word header (data
pointer, length) followed by its elements; the declaration lays out the
header, and a brace initializer fills only the elements.

**The back-end folder** is an optimisation, not a language rule. The
x86 and x64 emitter folds operators whose operands are immediates and
reports W0525 when that would overflow under `--overflow=trap`. The
arm64 and wasm back ends do not fold. Nothing in the language depends on
it, and this design does not touch it.

**Float literals** are converted to bits by integer code:
`float32_bits_from_token` and `float64_bits_from_token`
(`grammar/float_literal.w`) on `compiler/bignum.w`. The compiler
contains no floating-point arithmetic of its own and uses no host
floats. That fact shapes the value model below.

## Options considered

1. **Generators as build steps.** What the tree does for data files, and
   it stays. It costs a tool, a manifest target and a generated file per
   table, which is too much for a constant.
2. **Run the function natively**, as the REPL runs code in the
   compiler's process. Rejected for the plan's reason: W cross-compiles,
   and a constant must have the value the target computes. The
   prototype's tables show it concretely: 31 of the 64 `lcg` entries
   and 60 of the 64 `mix` entries are a different integer on x86 and on
   x64. A natively executed constant would make
   the x86-hosted and x64-hosted compilers disagree, which is what
   `verify_x64` exists to catch. Native execution also cannot be stopped
   safely: a loop that never ends hangs the compiler, and a bad pointer
   kills it.
3. **A coloured subset: `const` functions.** A mark on the definition
   says the function may be used in constants, and the compiler checks
   the body against a restricted language. It gives an early, local
   error. It also splits the library in two, as it did in C++ and Rust:
   every helper a constant wants must be marked, and marking is
   contagious. W already computes the property that matters.
4. **Implicit, gated by the computed effect set (chosen).** Any
   effect-free function is a candidate. The author writes nothing. What
   the effect set cannot see is checked as the function runs.
5. **Keep the lazy caches and add a `once` helper.** Solves the thread
   rule and nothing else. Not a compile-time answer.

## Surface

### Where a call is evaluated

A call is evaluated at compile time only as a primary of a constant
expression, which means only through `parse_constant_literal`:

```w
const int crc32_mask = crc32_mask32()          # global initializer
int table_words = bits_to_words(4096)          # non-const global too
int32[4] seeds = {int32 lcg_entry(0), int32 lcg_entry(1), int32 lcg_entry(2), int32 lcg_entry(3)}
enum sizes:
	small = sq(2)
int f(int a, int b = sq(3)):                   # default parameter value
int[bits_to_words(max_bits)] bitmap            # array length (stage 0)
```

Every one of these lines parses with today's
`tests/parser_generator/w.pg` and today's `bin/wfmt`
(`bin/wfmt --check` accepts a file holding all of them), so the surface
costs the second grammar nothing.

The rule is "where a constant is required", not "wherever the arguments
are constants". A call in a function body is compiled as a call. The
reasons:

- It cannot change an existing program. Every place the feature applies
  is a compile error today.
- Compile time stays predictable. Nobody writes `int x = slow(40)` in a
  loop and gets a ten-second compile.
- The inliner and the back-end folder already handle the small cases in
  function bodies. A function that wants a body-level constant names it:
  `const int k = f(3)` at file scope.

Arguments are constant expressions themselves, so calls nest.

Array lengths need a stage of their own first, because they are not
constant expressions today. Stage 0 moves `type_name_array_suffix` from
`atoi` to `parse_constant_literal(c"array length", 0)`, which gives
`int[n]` and `int[2 * n]` with no evaluator at all.

Generic arguments are not in this design. W's generics take types only.
If value parameters arrive (`ring[int, 64]`), their arguments are one
more constant context and need nothing new from the evaluator; the
mangled name would carry the evaluated value.

### Which functions

A call `f(a, ...)` in a constant expression is accepted when all of
these hold. Each failure has its own message (see Diagnostics).

1. `f` names a function **defined** earlier in the compilation, in this
   file or an import. A prototype without a body is not enough: there is
   nothing to evaluate. This is the order rule constants already have
   (`const int b = a * 3` needs `a` above it).
2. `f`'s effect set is empty: `effects_flags(sym)` has none of io,
   alloc, global_write, asm, indirect. An `@assume_pure` function has an
   empty set by declaration and is refused separately, because its body
   is the thing the mark tells the compiler not to trust.
3. `f` is not generic, not an `extern`, and not variadic (first
   version).
4. Each parameter and the result have a type the value model holds.

Rule 2 is checked once, before anything runs, and reuses
`effects_describe_chain`, so the message is the one the marks give:
"... performs I/O through 'h' -> 'syscall'".

**The effect set is necessary and not sufficient.** `effect_marks.md`
is explicit about what an empty set still allows:

| Allowed by an empty effect set | Why it cannot be evaluated | Who catches it |
| --- | --- | --- |
| Reading a non-`const` global | Its value at run time is not its initial value | Interpreter: error at the read |
| Storing through a pointer parameter | Needs addresses | Parameter type refused (rule 4) |
| Calling a function that never returns (`exit`, the trap helpers) | The run-time program would stop | Interpreter: error at the call |
| A bounds or division trap | Same | Interpreter: error at the operation |
| Float arithmetic | No soft float in the compiler | Interpreter: error at the operation |
| `cast` between pointer and integer, `&local` | Needs addresses | Interpreter: error at the expression |
| Calls into an `@assume_pure` body | Unchecked by definition | Refused at the call |

The other direction also matters. The set is an over-approximation, so
some functions that could be evaluated are refused: a function that
names another function without calling it; mutually recursive functions
(the second is known by its prototype when the first is compiled, and a
prototype is charged io, alloc and global_write unless marked); anything
using `map` or `set`, which are io and global_write because of the hash
seed; anything building a string or a list. Refusing these is
acceptable: the answer to "why not" is always one `symbols --json`
field away, and `@pure` on a prototype fixes the mutual-recursion case.

**The map and hash-seed question does not arise.** A map needs the heap,
`new map` is not effect-free, and the first version has no heap. If a
later version evaluates containers it must use a fixed seed and still
could not expose iteration order to a constant; that is a reason to
keep containers out, not a problem to solve now.

### `@pure` and "const-evaluable"

There is no `@const`. Two properties are in play and only one is worth a
mark:

- **Effect-free** is a property of everything the function reaches. It
  is computed, and `@pure` already states it at the definition and
  checks it there. A library author who wants `crc32_entry` to stay
  usable in constants writes `@pure` on it; a later edit that adds an
  allocation fails at the definition, not in a user's file.
- **Evaluable for these arguments** is a property of one run: does this
  call, with these values, stay inside the value model and the step
  limit. No mark can promise it, because it depends on the arguments.
  It is reported when it fails.

A static "const-evaluable subset" check at the definition was
considered and is not proposed. It would need its own rule list, kept in
step with the interpreter, and would still not promise that a call
terminates.

### The value model

The evaluator computes what the target computes. The target is the
compilation's target, never the host.

**Integers.** A value is the target's word in two's complement, held as
bytes, so no arithmetic depends on the host's `int`
(`tools/const_eval_core.w` uses eight byte-valued ints per value and
keeps every intermediate below 2^31). After every operation the result
is cut to the width of its type and sign- or zero-extended again.

| Operation | Default | Under `--overflow=trap` |
| --- | --- | --- |
| `+ - *`, unary `-` | wrap at the type's width | error "integer overflow in '*'", unless the function is `@wrapping` or the operation is a `wrap_*` builtin, exactly as at run time |
| `/ %` | truncate toward zero; zero divisor is an error | same |
| `INT_MIN / -1` | wraps to `INT_MIN` (`--div-check=on`); `INT_MIN % -1` is 0 | error "integer overflow in '/'" |
| `<<`, `>>`, `shr()` | count masked to the word (`& 31` on a 4-byte word, `& 63` on an 8-byte one), as the target's shift instruction does; `>>` is arithmetic, `shr` logical | count outside the word is an error |
| `&`, `^`, `~` and bitwise or | bitwise at the width | same |
| comparisons, `&&`, `!` and logical or | signed (unsigned for unsigned fixed types), 1 or 0, short-circuit | same |
| store to `int8` ... `uint32`, `char`, `bool` | narrowed to the type, as the store instruction narrows | a value that does not fit the destination is an error, as it traps at run time |
| literals | the value the target's compiler gives the token, including the bit-31 hex rule (`0xffffffff` is -1) | same |

The overflow column is the same policy as W0525: a constant that would
trap at run time is a compile error, not a silent wrap. `@wrapping` and
`# overflow: wrap` functions are evaluated with wrapping, which is what
the mark means.

An evaluated value is a full target word. That is wider than today's
folder allows, and deliberately so: `crc32_entry(1)` is `0x77073096` on
both targets, but `crc32_poly()` is negative on x86 and `0xEDB88320` as
a positive 64-bit integer on x64, which the int32 folder cannot hold.
The rule for mixing the two is:

- A call that is the **whole** initializer stores its full value.
- A call used as an **operand** of a constant operator
  (`f(2) + 1`) must fit int32, like every other operand, or it is W0146
  as today.

Anything wider can be computed inside a function. Widening the operator
folder itself to the target word is open question 5.

**Floats: not in the first version.** The compiler has no float
arithmetic, only literal conversion over `compiler/bignum.w`. Evaluating
floats needs a soft-float implementation that is bit-exact with SSE2,
NEON and wasm for every operation it claims, and there is no context
that could use the result: a float global cannot be initialized at its
declaration at all. A float operation reached during evaluation is an
error. If float initializers are wanted later, the order is: allow
`float x = 1.5`, then add soft-float `+ - * /` and conversions, then
allow them in the evaluator.

**Pointers and addresses: none.** No `&x`, no pointer parameters, no
`cast` to or from a pointer, no `malloc` (already excluded by alloc).
Without addresses there is nothing host-dependent to leak into a value.

**Strings.** A `c"..."` literal is usable as a read-only byte array
with a known length: indexing and `strlen`-style loops work, so a
compile-time hash of a name is possible. A string cannot be a result in
the first version, because a `char*` in the image is an address word.

**Aggregates.** Locals of fixed-array and struct type are held by value
inside the interpreter. Indexing is bounds-checked; an out-of-range
index is an error, as the run-time trap would be. Struct assignment and
struct return copy.

**Control flow.** `if`, `while`, `for ... in range(...)`, `break`,
`continue`, `return`, calls and recursion. A call of a function that
never returns is an error at that call ("reached a call of 'die'"). A
`requires` or `ensures` clause is evaluated and a false one is an error.

**Limits.** Every tree node visited costs one step. The default limit is
10,000,000 steps per constant, set by `--const-steps=N`. The prototype
runs about 55 million steps a second, so the default is under 0.2 s for
one constant, and a loop that never ends is reported in that time. Call
depth is limited to 1,000 frames and total aggregate storage to 16 MB,
each with its own message. The evaluator therefore always ends, and
cannot exhaust the compiler's memory.

### Results

| Result type | Stage | How it reaches the image |
| --- | --- | --- |
| Integer, `bool`, `char`, enum | 1 | `write_global_initial_value`, widened to take a full word from the value's bytes |
| Struct of those | 3 | Field by field at the field offsets, into the global's reserved bytes |
| Struct containing fixed arrays | 3 | Elements after each in-struct header; the header itself is laid out by the declaration, as it is today for an uninitialized global of the type |
| Fixed array | later, see below | Elements after the global's header |
| Pointer, string, float, list, map | not proposed | |

**The CRC table.** The natural spelling is a function that returns the
table:

```w
int32[256] crc32_build():
	int32[256] table
	for n in range(256): table[n] = crc32_entry(n)
	return table


const int32[256] crc32_table = crc32_build()
```

W cannot compile that function today for any use: returning a fixed
array by value is a type error (for a four-element version, "return
type mismatch: expected 'int32[4]', got 'int32[] value'"). Returning a struct by value works, including one with
an array field, so the form available without a language change is:

```w
struct crc32_table_data:
	int32[256] entry


crc32_table_data crc32_build():
	crc32_table_data t
	for n in range(256): t.entry[n] = crc32_entry(n)
	return t


const crc32_table_data crc32 = crc32_build()     # use: crc32.entry[i]
```

The design proposes the struct form for stage 3 and leaves fixed-array
return to the language (open question 4). It does not propose a
function that exists only at compile time, and it does not propose a
loop form inside brace initializers; both add syntax for what a struct
already expresses.

### Diagnostics

An evaluation error is an error at the constant, with the call chain as
related notes, through the same `diag_related_add` path `check --json`
already carries. Proposed texts (codes assigned when built; none exists
yet):

```
error: initializer for global 'crc32_mask' cannot be evaluated: integer overflow in '*' under --overflow=trap
 --> libs/extras/compress/crc32.w:47:11
note: in crc32_mask32()
 --> libs/extras/compress/crc32.w:62:24
```

| Situation | Text after "`<what>` '`<name>`' " |
| --- | --- |
| Callee has effects | `must be a compile-time constant: 'f' allocates through 'g' -> 'malloc'` (the chain text of `effects_describe_chain`) |
| Callee only declared | `must be a compile-time constant: 'f' has no body yet` |
| Callee generic, extern, variadic, `@assume_pure` | `must be a compile-time constant: 'f' is <kind>` |
| Type outside the model | `cannot be evaluated: 'f' takes a 'char*'` |
| Reached a non-`const` global | `cannot be evaluated: reads global 'g'` |
| Reached a float, an address, a trap, a noreturn call | `cannot be evaluated: <construct>` |
| Zero divisor, overflow under trap, bad shift count, index out of range | `cannot be evaluated: division by zero` and so on |
| Step, depth or storage limit | `cannot be evaluated: step limit exceeded (10000000 steps; --const-steps raises it)` |

The first line keeps the `what` and `name` that
`const_error_prefix` prints today, so the messages read like their
neighbours W0144 to W0149. The innermost frame's position is the
primary location; each outer frame is one note, capped at eight with
"... N more" for deep recursion. The prototype prints the same
information on one line: `tests/const_eval/tables.w:60: error: integer
overflow in '*' while evaluating lcg_entry(0) for a 4-byte word`.

W0149 changes meaning for one frozen fixture
(`tests/toplevel_init_nonconstant_fixture.w`), whose `compute()` becomes
legal. The fixture gets a callee with an effect and the new message.

### Determinism

A constant's value is a function of the source text, the target, and
the flags that change arithmetic (`--overflow`, `--div-check`). It does
not depend on the host's word size (the limb arithmetic), on host
floats (none), on addresses (none), on time, on the environment, or on
hash order (no containers). Consequences:

- The self-host fixpoint holds once the compiler uses the feature:
  wv3, wv4 and wv5 compute the same constants, and `verify_x64` compares
  an x86-hosted and an x64-hosted compiler doing so. `const_eval_test`
  is the small form of that check.
- The wexec cache key (inputs' content hashes plus flags) already
  covers everything a constant depends on. The step limit is a flag and
  is in the key; it can turn success into an error but never changes a
  value.
- Profiles (`--profile-use`) do not affect evaluation. The interpreter
  does not consult the inliner or the register allocator.

## The tree: where the evaluator gets a function body

### What is retained today

Under the default AST front end the compiler keeps a forest for the
whole compilation (`ast_retain_mode = 1`, `compiler/retained_ast.w`):
module, function, statement and expression-group records.
`tools/wllvm_emit.w` lowers that forest to LLVM IR as a second consumer,
so it is a complete representation of a program. Measured on the
self-compile (`./bin/wv2 w.w`, this machine, peak resident set):

| Mode | Peak RSS | User time |
| --- | --- | --- |
| Default (AST, retained) | 256,964 KB | 2.18 s |
| `--streaming` | 24,516 KB | 1.22 s |

The plan's other thread measured 242 MB against 23 MB; this is the same
picture on a different day's tree. D2 in the Rust-gap plan exists to bring it under 80 MB by
releasing each declaration's tree once it is lowered. So "the retained
tree is there, walk it" is true today and is exactly what D2 removes.
The streaming front end, which the pinned seed still uses for the first
stage of every bootstrap, retains nothing.

Separately, checkpoint B has a **whole-function record**:
`ast_record_scalar_function()` (`grammar/ast_function_record.w`) parses
one function into `function_ast.owned_body`
(`compiler/function_record_ast.w`) while emitting nothing and declaring
no symbols, and `emit_recorded_scalar_function()` lowers it. Its nodes
carry resolved local slots, which is what an interpreter wants. Its
coverage today is `int` functions with `+ - * / %`, comparisons,
`&& || !`, locals, assignment, `if`, `while`, `for int k in range(...)`
and `return`: no bitwise operators, no calls, decimal literals only.
The prototype interprets exactly this record.

### Which trees an evaluator needs

Only the bodies of functions that are called from a constant, and their
callees. The compiler cannot know which those are when it compiles
them: a constant in a later file may call any earlier function. It does
know which functions are candidates, because the effect set is final
when a definition closes. Measured with `symbols --json w.w` and
`tree --json w.w` (556,812 nodes, 6,433 function records):

| | Functions | Nodes | Share of all nodes in functions |
| --- | --- | --- | --- |
| All (`symbols` lists 5,642 names; `tree` has 6,433 records, which include prototypes) | 5,642 | 546,837 | 100% |
| Empty effect set | 1,634 (29%) | 76,067 | 13.9% |
| ... and at most 400 nodes | 1,631 | | 13.6% |
| ... and at most 200 nodes | 1,593 | | 11.6% |
| ... and at most 100 nodes | 1,484 | | 8.8% |
| ... and at most 50 nodes | 1,168 | | 4.8% |

The median effect-free function is 29 nodes and the largest 666.
Retention costs about 232 MB over streaming (256,964 KB less
24,516 KB), so keeping every effect-free tree is about 13.9% of that:
**32 MB**. This is a proportion, not a measurement of a build that
keeps only those trees.

### Options

| Option | Memory kept | What it needs | Problem |
| --- | --- | --- | --- |
| A. Keep every effect-free tree | about 32 MB on the self-compile (27 MB with a 200-node bound, and then large functions fail for a reason the user cannot see) | A "do not release" bit that D2 respects | 40% of D2's whole budget, paid by every compile, for a feature most compiles do not use. Nothing under `--streaming` |
| B. Re-parse the callee on demand | A source span per function: file, offset, end. 12 bytes × 5,642 functions = 68 KB | The record-only parser; the span | Parse cost per evaluated function, once per compile (cached while the constant is evaluated) |
| C. Keep only marked functions (`@pure` or a new `@const`) | Proportional to marks | A mark on every helper | The colouring problem of option 3 above, reintroduced through memory |
| D. Walk today's forest directly | Nothing extra today | An interpreter over `retained_node` records. They carry bindings and types, but statements are named by their leading token and the only complete consumer, `tools/wllvm_emit.w`, is 6,456 lines | Disappears with D2; does not exist under `--streaming` |

**Recommended: B.** The mechanism is the one generics and the inliner
already rely on. `generic_def_record` stores a span and
`generic_instantiate_function` parses it again under a saved parser
state (`generic_reparse_save`, `generic_reparse_open`,
`generic_reparse_restore`); `compiler/inline_table.w` stores a body's
text and re-parses it at the call. Source text is already retained per
version (`retained_source_begin`), so a span is enough. The parse runs
in a clean scope, as an instantiation does, so the constant's
surroundings cannot capture the callee's names. Parsing is cheap next
to interpreting: the front end does about 54,000 lines a second, the
median candidate is a few lines, and a parsed callee is cached for the
rest of the compile only if it was actually called from a constant.

B also works the same way in both front ends, because the record-only
parser does not care which grammar is compiling the file around it. The
prototype shows the mechanism from the outside: `tools/wconsteval.w`
feeds function text to `ast_record_scalar_function()` in a process that
has compiled nothing else.

Revisit after C4 and D2 land. If C4 makes the function record the form
every function passes through anyway, and D2's release point is per
declaration, then "do not release records under N nodes with an empty
effect set" becomes a one-line policy and the table above says what N
costs.

### What the choice asks of C4

The evaluator's coverage is the function record's coverage. Each of
these is a C4 item whether or not S1 is built, and S1 can only use it
once the record has it: bitwise operators and shifts; hex, binary and
character literals; calls with resolved callee symbols; `break` and
`continue`; fixed-array and struct locals; the fixed-width integer
types and `cast` between them; `requires`/`ensures`. The prototype's
CRC is written with arithmetic only (xor by a 32-step loop of `/` and
`%`) because the record has no `^` yet. That is the honest state of the
dependency: S1 stage 1 is buildable now for arithmetic functions, and
stage 2 follows the record.

## Why an interpreter

The plan gives the reason: cross-compilation. The points the code adds:

- The compiler is routinely a 32-bit program building 64-bit output and
  the reverse (`./wbuild build` goes 64-bit wv2 to x86 wv3;
  `verify_x64` goes back). A constant computed with the host's `int`
  would differ between those compilers for any value that wraps.
- arm64 and wasm outputs cannot run on the build host at all without
  qemu or a wasm runtime.
- The REPL's in-process execution has no step limit and no memory
  safety, and writes into the compiler's own address space.
- An interpreter is small. The prototype's core is 453 lines including
  64-bit multiply and divide on limbs.

The price is speed: about 55 million tree nodes a second, far below
native code. For constants that is the right trade. A
table that needs minutes belongs in a generator with a cached output.

## How the compiler would do it

| Piece | File | Change |
| --- | --- | --- |
| Array lengths as constant expressions (stage 0) | `grammar/type_name.w` | `type_name_array_suffix`: `atoi(token)` becomes `parse_constant_literal`; W0142 keeps its text for a result below 1 |
| Function span | a side table keyed by symbol offset, like the records of `compiler/effects.w` and `compiler/inline_table.w`, filled where `grammar/program.w` opens and closes a definition (beside `effects_definition_begin` and `effects_definition_end`) | source version, offset, end per defined function |
| The hook | `const_primary` (`grammar/program.w`) and `ast_const_primary` (`grammar/ast_constant.w`) | in the final `else`, when the name is a function and `(` follows: check the gate, parse arguments as constants, evaluate |
| The gate | new `compiler/const_eval_gate.w` | `effects_flags`, kind checks, `effects_describe_chain` for the message |
| The evaluator | new `compiler/const_eval.w`, from `tools/const_eval_core.w` | value model and tree walk; no dependency on the code generator |
| Re-parse | `grammar/ast_function_record.w` | entry that takes a span, under `generic_reparse_save`/`restore`; a per-compile cache from symbol to record |
| Wide stores | `grammar/program.w` | `write_global_initial_value` and `global_data_store` take the value's bytes, so a 32-bit host stores an 8-byte word |
| Reading a wide `const` back | `const_symbol_value`, `const_global_note` | the folder errors with W0146 on a value outside int32 (it already refuses to make an immediate of one) |
| Flag | `compiler/` driver | `--const-steps=N` |
| Docs | `docs/language_reference.md`, `docs/diagnostics/` | the rule and one page per new code |

Both front ends get the hook in the same commit, as every language
change does until the streaming grammar is retired; it is the same
dozen lines twice, and everything behind it is shared.

All of it is in `w.w`'s import graph, so it is written in syntax the
pinned seed accepts, as `tools/const_eval_core.w` already is. The
compiler's own sources cannot **use** a computed constant until a
`SEEDS` bump after the release that contains the feature.

`w check` evaluates constants like a compile does, since the constant's
value can decide later errors (an array length). `symbols --json` gains
nothing. The REPL and wdbg evaluate with the same interpreter; they do
not switch to native execution because they can.

## Prototype

`./wbuild const_eval_test` (tagged `tests`).

| File | What it is |
| --- | --- |
| `tools/const_eval_core.w` | The evaluator: limb values, `ce_add`, `ce_multiply`, `ce_divide`, the walk over `function_node_ast` (`ce_expression`, `ce_statements`, `ce_call`), failures with line and operator |
| `tools/wconsteval.w` | Driver. Records a function with the compiler's own `ast_record_scalar_function()` and evaluates it for `--word=4` or `--word=8`; `--overflow=trap`, `--steps=N`, `--call=name:argument` |
| `tests/const_eval/tables.w` | `crc32_half` (CRC-32, polynomial `0xEDB88320`), `lcg_entry` (wraps differently per word size), `mix_entry` (negative division and modulo, comparisons, short-circuit) |
| `tests/const_eval/table_dump.w` | The same functions called at run time, printing the tables |
| `tests/const_eval/errors.w` | Division by zero, an endless loop, `INT_MIN / -1` |

What the target checks:

1. `table_dump` is built for x64 and x86 by `bin/wv2` (64-bit compiler)
   and by `bin/wv3` (32-bit compiler) and run. Per target the two
   compilers' programs print the same table.
2. The x86 and x64 tables differ (`cmp` is expected to fail). The test
   would be worthless if they did not.
3. The evaluator is built twice: `bin/wconsteval_64` by `bin/wv2` for
   x64 and `bin/wconsteval_32` by `bin/wv3` for x86. Each evaluates the
   tables for a 4-byte and for an 8-byte word. All four outputs are
   `cmp`-equal to the run-time table of the matching target.
4. The CRC rows are the standard table (`77073096`, `ee0e612c`,
   `990951ba`, ... `2d02ef8d`).
5. Failure cases, each with its exact message: overflow under
   `--overflow=trap` for both words, division by zero with a passing
   neighbour, the step limit on an endless loop, and `INT_MIN / -1`
   (wraps to `80000000` on a 4-byte word, is the ordinary value
   `0000000080000000` on an 8-byte word, and is an error under trap on
   the 4-byte word).

Measured:

| | Value |
| --- | --- |
| Steps for all three tables | 1,464,829 (8-byte word), 1,464,865 (4-byte) |
| Wall time for that, either host | about 0.2 s, of which about 0.06 s is start-up; 0.08 to 0.09 s user |
| Endless loop to a 20,000,000-step limit | 0.36 s user on both hosts, about 55 million steps a second |
| Evaluator core | 453 lines |

The step count is high because the record has no bitwise operators and
each xor is a 32-iteration loop. With `^` and `shr` in the record, a
256-entry CRC table is about 256 × 8 rounds × a dozen nodes, near 30,000
steps (an estimate, not a measurement).

**What survives into the compiler.**

- `tools/const_eval_core.w`: the value model and the walker. It imports
  only `compiler.function_record_ast`, uses seed-level syntax, and moves
  to `compiler/const_eval.w` with new node kinds added as the record
  grows.
- The test matrix: two host word sizes × two target word sizes against
  run-time output, and the three fixture files. In the real feature the
  hosts are `bin/wv2` and `bin/wv3` themselves and the comparison is the
  compiled program's data section.
- The failure messages' content (operation, function, argument, line).

**What is scaffolding.**

- `tools/wconsteval.w` as a whole: the command line, the pipe that feeds
  text to the parser, the `repl.core` import that links the entire
  compiler into the tool (3.9 MB and 3.3 MB binaries).
- Assembling a table by calling an entry function 256 times from the
  driver. The real feature evaluates one initializer.
- The arithmetic-only CRC and its two 16-bit halves. They exist because
  the record lacks `^` and the driver passes one small argument.
- The `--word` flag. In the compiler the word is the target's.

## Interactions

**F1, effects.** The gate. No change to `compiler/effects.w`. A
function used in a constant gains no effect and loses none; the
evaluation is invisible to the run-time program.

**`--overflow=trap`, `@wrapping`.** The evaluator follows the function's
mode, as in the value model table. This is the one place a flag changes
whether a constant compiles, and it is the same choice W0525 made.

**Contracts.** `requires` and `ensures` are evaluated. A false contract
is an evaluation error, which is strictly better than the run-time
trap.

**Inlining and register allocation.** None. The evaluator reads source,
not code. A function used only in constants is still emitted unless C2
and C3 (dead function removal) drop it, which is their job.

**`--safe`.** A function taking or returning `own`, borrowed or pointer
types is outside the value model, so the safe checker has nothing new
to decide. The audited runtime sources pinned in
`compiler/safe_runtime.w` are not touched.

**S3, field reflection.** Independent. Once both exist, a decided `if`
in a fields loop could call an effect-free function on `f.name`, which
gives skip-by-naming-convention without field attributes.

**B3, bounded generics; value generic arguments.** Not needed and not
blocked. Generic functions are not evaluable in the first version
because instances are compiled after every user file
(`generic_finish_instantiations`), so an instance has no computed effect
set at the constant. Evaluating an instance by re-parsing the
definition's span under the substitution is possible later and is the
same re-parse.

**D2, memory.** Option B asks D2 for nothing. Option A would take 32 of
its 80 MB.

**Incremental and cached builds.** A constant's inputs are source files
already in the importing file's closure, so `bin/wv2 deps`, wtest
selection and the wexec key are unchanged. A definition-hash scheme
that hashes a declaration's own span must also hash the callee spans a
constant evaluated; with re-parse the set is known exactly.

**arm64 and wasm.** Nothing target-specific: the evaluator needs the
word size and the data-section writer, and both back ends use the same
`global_data_store` path. Stage 1 gives those targets constant results
the back-end folder never gave them.

## Costs

- **Compile time.** A program that calls nothing in a constant pays one
  symbol-kind test at the folder's final `else`. An evaluated constant
  pays a parse of each distinct callee (microseconds for the median
  29-node function) and the interpretation, bounded by the step limit:
  at most about 0.2 s per constant by default.
- **Compiler size.** About 450 lines for the evaluator as prototyped,
  growing with node kinds; the gate, hook, span table and wide stores
  are small. No back-end code.
- **Binary size.** Smaller programs: the table is data, and the builder
  function, the cache global and the first-use test go away where
  authors convert them. `crc32_update` loses a call per invocation.
- **`tests/parser_generator/w.pg`, `bin/wfmt`:** no change. Every form
  in "Where a call is evaluated" already parses.
- **`tools/wlsp.w`:** none; diagnostics arrive through `check --json`
  with their related notes.
- **Frozen fixtures.** `tests/toplevel_init_nonconstant_fixture.w`
  changes its example. `tests/diagnostic_sites/arrlen_error_fixture.w`
  and the W0142 text are kept by stage 0, but any fixture relying on
  "']' expected" for a non-literal length changes. W0144 to W0146 keep
  their text and meaning. W0149 has no `docs/diagnostics` page today
  (W0144 and W0145 do); it gets one, and so does each new message
  (`./wbuild diagnostics_test`, `bin/diagnostics_check --write-todo`).
- **Seed.** Implementation is seed-safe. Use inside the compiler waits
  for a `SEEDS` bump.
- **Coverage.** New `compiler/` and `grammar/` code needs tests that
  reach it under `tests`; the staged plan's tests do.

## What it does not do

- It does not evaluate calls in function bodies. It is not an
  optimisation pass.
- It does not run code before `main`, and it adds no start-up code to
  any program.
- It does not allocate. No lists, maps, sets, strings or `new`.
- It does not evaluate floats.
- It does not produce pointers or strings as results.
- It does not read files, the environment or the clock. There is no
  `embed` and no compile-time I/O; generators stay for that.
- It does not make generics accept value arguments.
- It does not add a keyword, a mark or a grammar production.
- It does not promise that a function accepted today stays accepted. A
  library that adds an effect to a function breaks constants that call
  it, unless the function carries `@pure`, in which case the library's
  own build fails first.

## Staged build plan

| Stage | Change | Test that ends it |
| --- | --- | --- |
| 0 | Array lengths are constant expressions (`int[n]`, `int[2 * n]`, `int[sizeof(header) + 4]`), no evaluator | A test declares arrays with each form and checks `.length` on x86, x64, arm64 and wasm; fixtures for a zero, negative and non-constant length |
| 1 | Function spans; the hook in both folders; the gate; the evaluator for what the function record covers today (word-sized integer arithmetic, locals, `if`, loops); wide stores; `--const-steps` | `tests/const_eval/tables.w`'s functions initialize `const` globals and the program compares them with the same calls at run time, built by `bin/wv2` and `bin/wv3` for x86 and x64 (the four-way matrix of `const_eval_test`, now on real data sections); `--streaming` produces the same image; fixtures for every row of the diagnostics table that stage 1 can reach; `tools/wconsteval.w` and its target are deleted |
| 2 | Follows the function record: bitwise operators, shifts, `shr`, all literal forms, calls and recursion, `break`/`continue`, fixed-width integer types and casts, contracts, `@wrapping` | `crc32_entry` as written in the Summary gives `const int` values equal to `crc32_table()[n]`; `const int crc32_mask = crc32_mask32()` replaces one `*mask32()` call site and its test passes on both word sizes; recursion-depth and noreturn fixtures |
| 3 | Aggregates: fixed-array and struct locals, struct results | The struct-wrapped CRC table above is in the data section, byte-equal to the run-time table on four targets; `libs/extras/compress/crc32.w` drops `crc32_table_cache` and `crc32_of` reports an empty effect set |
| 4 | Read-only string literals as arguments | A compile-time FNV hash of a name equals the run-time hash |
| later | Fixed-array results (needs array return in the language); float initializers and soft float; evaluating generic instances; wider operator folding | each its own decision |

Stage 0 is worth doing whether or not the rest is approved. Stage 1 is
buildable now. Stages 2 and 3 are gated on C4 extending the function
record, not on anything in this design.

## Open questions

Each has a recommendation; the build plan assumes them.

1. **Build it?** Recommended: stage 0 now, stage 1 next, stages 2 and 3
   as C4's record grows. The feature removes run-time initialisation,
   the thread rule that goes with it, and effect pollution, and it adds
   no syntax.
2. **Implicit, or only functions with a mark?** Recommended: implicit,
   gated by the computed effect set, with `@pure` as the optional
   promise. A required mark is contagious through every helper and
   repeats what the compiler already computes.
3. **Where the tree comes from.** Recommended: re-parse the callee from
   its span on demand (68 KB of spans). Keeping effect-free trees costs
   about 32 MB of D2's 80 MB. Revisit when C4 and D2 are done.
4. **The shape of a table result.** Recommended: struct results in
   stage 3, which need no language change. Decide separately whether
   functions may return fixed arrays by value; if they may, the
   evaluator supports it with no new design. Do not add a
   compile-time-only function kind or a loop form in brace
   initializers.
5. **Should constant operators widen from int32 to the target word?**
   That would make `const int big = 1 << 40` legal on x64 and an error
   on x86. Recommended: not as part of S1. Calls deliver full words;
   operators outside a function keep W0144 to W0146 unchanged. Widening
   is a separate small change with its own fixtures.
6. **Evaluate non-`const` global initializers too?** `int g = f()` is a
   constant context today. Recommended: yes, the same rule everywhere a
   constant is required. Restricting the feature to `const` would make
   `int g = 5` and `int g = five()` differ for no reason.
7. **Default step limit.** Recommended: 10,000,000 steps per constant
   (about 0.2 s), `--const-steps=N` to change it, and the count printed
   in the error. Not a time limit, which would make success depend on
   the machine.
8. **Floats.** Recommended: no, until float globals can be initialized
   at all and a soft-float implementation is tested bit-exact against
   every back end.
9. **Reading non-`const` globals.** Recommended: an error. Using the
   global's initial value is what C++ does for some cases and is wrong
   whenever the program assigns the global before the run-time call
   would have happened.
10. **Functions marked `@assume_pure`.** Recommended: refused. The mark
    says the body does more than its effect set admits (an asm kernel,
    a memo table), and those are exactly the bodies an interpreter
    cannot run.
