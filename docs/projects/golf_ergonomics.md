# Golf Ergonomics

Design and decision record for the "make short programs short" batch:
script mode (implicit main), a prelude with polymorphic print and stdin
helpers, `:=` type-inferred locals, C-style ternary conditionals,
algorithm methods on the built-in `list[T]`, and the small string/math
stdlib fills. The goal is that a stdin-to-stdout puzzle program needs no
entry-point boilerplate, no imports and no manual formatting:

	s := 0
	for int x in ints(): if x % 2 == 0: s += x * x
	println(s)

## Decision: ergonomics that help golf, not golf-only features

Every feature here is ordinary language ergonomics that happens to make
programs shorter. Nothing golf-specific (one-character aliases, implicit
output) enters the core language; those could live in a prelude variant
later without touching the compiler.

The compiler stays single-pass with no AST, so each feature reuses an
established mechanism instead of inventing new machinery:

- span scan-ahead with `generic_reparse_save()` + `seek` + restore
  (grammar/generic.w) for the one-token lookaheads;
- short-circuit forward jumps with `jmp_zero_int32` / `be_branch_patch`
  (grammar/logical_and_expr.w) for the ternary;
- deferred on-demand module import with per-helper backpatch chains
  (grammar/template_string.w) for the prelude runtime;
- the REPL's "compile statements into an anonymous function" model
  (repl.w) for script mode;
- the `list_*_suffix` lowering + `__w_list_*` runtime split
  (grammar/list_builtin.w, structures/w_list.w) for the list methods.

## `name := expression` (grammar/variable_declaration.w)

The tokenizer merges `:` with a directly following `=` into one `:=`
token; a bare `:` (blocks, slices, map literals, ternary else) never has
`=` directly after it. In statement position, an identifier followed by
`:=` declares a local whose type is the initializer's: value pseudo-types
map back to their storage types (the `generic_infer_declarable` rule),
untyped constants default to `int`, bare function names and void
expressions are errors. Unlike `type name = expr` the symbol is declared
after the initializer parses, so the initializer cannot reference the
new name. The lookahead only fires when the identifier is followed by
`:`, space or tab, and rewinds with the generic reparse trick otherwise.

## Ternary `cond ? a : b` (grammar/conditional_expr.w)

A new precedence layer between assignment and `||`, right-associative
like C. The postfix `?` (wresult unwrap/propagate) binds tighter and is
only claimed by postfix_expr when the operand actually is a
`wresult[...]*`, so both meanings coexist; `x?` on a non-wresult operand
is now a syntax error at the missing then-arm rather than a dedicated
diagnostic. The then arm decides the result type (an untyped-constant
arm defers to the else arm); the else arm is coerced on its own branch
before the join. Scalars come back as rvalues so a ternary is never an
assignment target.

## Polymorphic print/println (grammar/print_builtin.w, structures/prelude.w)

`print(` / `println(` intercept in primary_expr (the to_json pattern)
and dispatch on the argument's static type, compile time only: int-likes
as decimals, `char*`/`string` bytes, float32 through lib/float_text.w's
shortest round-trip formatter (ftoa's spelling), `var` through
`__w_var_to_cstr`, and `list[T]` of scalars as `[a, b, c]`. `println()` with no argument emits just the newline.
Unsupported types (maps, sets, structs, non-char pointers, float64) are
compile errors. lib/lib.w keeps its `print(string)` / `println(string)`
functions and call sites behave identically for those types, so existing
programs compile unchanged.

The runtime lives in structures/prelude.w, imported on demand at a
top-level boundary (`prelude_finish_import()` next to the template
string finisher) with per-helper backpatch chains. The prelude
deliberately avoids lib/format.w: that module defines a W `printf`,
which would collide with programs that `c_import` libc's printf.

### Checked output and recoverable print failures

Every built-in print helper, including floats, lists and newlines, now
retries short writes and EINTR. A zero-progress write reports synthetic error 5 (POSIX EIO).
The legacy `void` signatures remain compatible; `print_last_error(1)`
(stdout) and `print_last_error(2)` (stderr) retain the first positive
write-layer error until `print_clear_error(fd)`. A later successful write does
not hide an earlier failure. These process-local convenience records
assume one printing thread.

For concurrent producers or recovery from a partial write, use a
caller-owned `print_result` with `print_checked(string, &r)`,
`print_error_checked(string, &r)` or
`print_write_checked(fd, data, length, &r)` from `lib.lib`.
They return 0 on completion or a negative write-layer error, with
`r.transferred` recording the confirmed prefix and `r.error` the positive
error (zero on success). Linux/Darwin use native errno, WASI uses its
own errno numbering, and the current Win64 write backend reports a
generic error 1 rather than `GetLastError`. These checked calls do not change the sticky
legacy state. An empty request succeeds without touching the descriptor;
a negative length returns synthetic error 22 (POSIX EINVAL). Callers decide whether and when to
resume the unwritten suffix, particularly after EAGAIN. Printing does
not change the process's signal policy; applications writing to pipes
must arrange their desired SIGPIPE policy.

`print_write_using(writer, fd, data, length, &r)` provides the same loop
for an application sink; the callback follows `write`'s byte-count or
negative-error convention (including the target's EINTR code). None of these checked output paths allocates.

## Stdin helpers: input(), read_all(), ints() (structures/prelude.w)

Plain functions in the prelude, reachable without an import: primary
expression parsing resolves the three names to the prelude only when no
user symbol shadows them. `input()` returns one line as a UTF-8
`string` (newline stripped; 0 at EOF — a null descriptor, false in a
condition), `read_all()` the whole stream as a `char*`, `ints()` every
integer in the input (signs included) as a `list[int]`.

## Script mode (grammar/program.w)

A top-level token that cannot start a declaration opens an implicit
`int main():`; every remaining token in the file must belong to a
statement. Declarations therefore must precede the first top-level
statement — mid-file declarations would splice module or function code
into the implicit main's instruction stream, which the REPL solves with
skip-jumps; batch mode v1 keeps the restriction and reports
"declarations must come before the first top-level statement" (function
definitions get the same message via a one-token scan-ahead). The
implicit main returns 0 and plugs into the normal entry chain: lib.lib's
`_main` calls it when the prelude pulled lib.lib in, and elf_finish's
direct `main` fallback covers programs that never imported anything.
A top-level `defer` is now a legal script statement (it runs when the
implicit main exits) instead of the old "'defer' outside of a function"
error.

## list[T] methods (grammar/list_builtin.w, structures/w_list.w)

New pseudo-methods, lowered like push/pop with the runtime split:

- `l.sort()` — in-place stable merge sort (O(n log n), issue #528);
  int-likes compare as signed words, `char*` by contents (the map/set
  key rule). Struct elements are ordered by their type's `operator<`
  (`docs/projects/operator_overloading.md`, "Comparisons"); a struct
  without one, strings and floats are rejected.
- `l.sort_by(f)` — comparator returns negative/zero/positive like
  strcmp. Scalar elements pass values; struct elements pass element
  addresses (`__w_list_sort_by_addr` stages the moved element).
- `l.map(f)` — new list; the element type is f's declared return type
  (from the symbol table for named functions, the signature for
  `fn(...)` alias pointers).
- `l.filter(f)` / `l.reduce(f, init)` — new list of the same element
  type / left fold whose result type is the init expression's type.
- `l.sum()`, `l.min()`, `l.max()` — int-like elements only.
- `l.reverse()` — in-place, any element type.
- `l.count(x)`, `l.index(x)` — scalar and `char*`-content scans;
  index returns -1 when absent.

Callbacks cross the boundary as words and the runtime calls through a
plain int parameter (the `repl_error_jump` precedent), so
structures/w_list.w stays seed-compatible with no `fn` types. W has no
lambdas: callbacks are named functions or `fn` alias pointers, which is
why only `sort`/`sort_by` carry their weight for terseness while
map/filter mostly serve pipeline-style composition.

## Stdlib fills (lib/str.w, lib/math.w)

lib/str.w: `substring` (clamping, half-open), `index_of`, `split`
(non-mutating, unlike `split_string` in structures/list.w; empty pieces
preserved), `replace` (multi-character), `join` over `list[char*]`.
lib/math.w grows `abs`, `sign`, `gcd`, `pow` (integer, by squaring).

## Wave 2 (issue #360)

### Inferred for-loop variables (grammar/for_statement.w)

`for x in ...` drops the loop-variable type when the range or container
already fixes it. The name is consumed and its stack slot reserved up
front, but the symbol is declared only after the iterable expression
parses (the `:=` precedent), so the iterable cannot reference the new
name. The inferred types mirror the typed form's coercion sources:
range and `string` loops bind `int`; maps bind the key type, and the
optional second variable the value type (struct values as stored-value
addresses, the `__w_map_iter_value_addr` rule); sets the key type;
lists and slices the element type (struct list elements as element
pointers); custom cursor-protocol containers their `T_iter_value`
return type, with `for_iter_require` still validating the protocol.
Typed and inferred bindings mix freely in the two-variable map form.
The parser-generator grammar's `for_binding` rule had accepted a bare
`IDENT` binding since #42, so `w.pg` only gained a comment. One known
rough edge: the debugger's local note is recorded at declaration with
the final type, but wdbg's view of a struct-element pointer variable is
only as good as `debug_local_note`'s type rendering.

### Safer ':=' (grammar/variable_declaration.w)

`:=` always declares a new variable, so using it on a name still
visible as a local or parameter is now an error (":=' redeclares 'x';
use '=' to assign, or a typed declaration to shadow"): the silent
inner-scope shadow was the classic bug where `x := 2` inside a block
left the outer `x` untouched. Scope exit truncates the symbol table,
so a name whose previous binding lived in a closed block is free for
reuse, and globals stay silently shadowable exactly like typed
declarations. The REPL's persistent-variable path
(`repl_infer_declaration`) is separate and still allows re-entering
`x := ...` at the prompt. The inference diagnostics now name the
variable ("cannot infer a type for 'x' from a void expression" / "...
from a bare function name"; the list-reduce init reuses the same
helper as "reduce init"), and all four errors are pinned by the
`infer_safety_test` fixture group. The untyped-constant default is
unchanged and now spelled out: constants infer `int`, the word-sized
type, so the same source infers the same storage on every target
(literals wider than 32 significant bits were already tokenizer
errors). Inferred `for` variables deliberately do NOT get the
redeclare error: sequential `for i in range(...)` loops in one
function each declare their own `i`, matching the typed form.

### Prelude math: max/min/abs/len (grammar/print_builtin.w)

`max(a, b)`, `min(a, b)`, `abs(a)` and `len(x)` work with no import
when no user symbol shadows the name -- the input()-helper rule:
primary_expr resolves the bare name to the prelude only when
sym_lookup misses, so imports of lib/math.w (or a user definition,
including forward 'U' prototypes) win unchanged. A user GENERIC
function of the same name also wins (generic_def_lookup): bare calls
of 'T max[T](T a, T b)' keep resolving through generic argument
inference, which tests/generics_inference_test.w pins. Like the stdin
helpers this is single-pass: a call site textually before a
same-file user definition binds the prelude, later sites bind the
user function. max/min/abs are int-only (constants, enums, bool, char
and the fixed-width ints; anything else is "prelude 'max' argument
must be an int-like value: '...'") and lower to __w_max/__w_min/__w_abs
in structures/prelude.w through the existing helper backpatch chains.
len is compile-time polymorphic, not a runtime helper: list/map/set
and the buffers (string, slice, decayed fixed array) read their length
word at container + word_size (exactly the '.length' rule, so string
lengths are byte counts), and char* borrows lib/lib.w's strlen through
the chain (the prelude import always pulls lib.lib in). Unsupported
argument types are "unsupported len argument type: '...'"; both
diagnostics are pinned by the prelude_math_error_test fixture group.
No new syntax: these are ordinary call sites, so the parser-generator
grammar is untouched.

## Wave 3: better strings (issue #360 item 4)

### char print (grammar/print_builtin.w, structures/prelude.w)

print/println render a genuinely char-typed value as the character
itself (one byte, via `__w_print_char`) instead of its numeric code.
The boundary is the static type: character literals are untyped
constants and char arithmetic yields int, so `println('a')` and
`println(c + 1)` keep printing numerically, as do `byte`/`int8`/
`uint8` values. `list[char]` elements and f-string `{c}`
interpolations keep the numeric int-like rendering of the shared
f-string helper-kind table — only the scalar print dispatch changed.
`type_is_char` (compiler/type_table.w) is the level-0 sibling of
`type_is_char_pointer`.

### ASCII character classes (lib/str.w)

`isdigit`, `isupper`, `islower`, `isalpha`, `isalnum`, `isspace`,
`tolower`, `toupper` — the libc ctype names with byte-sized `char` in
and out (predicates return 1/0 ints). ASCII semantics only: `char` is
signed, so the bytes of a multi-byte UTF-8 sequence are negative,
test false in every class and map to themselves. `tolower`/`toupper`
return `char`, so their results print as characters through the new
print dispatch. The names shadow libc's only for programs that import
lib.str AND c_import ctype.h, where W symbols already win by the
c_import skip rule.

### input() returns a UTF-8 string (structures/prelude.w)

`input()` now returns the line as a `string` descriptor instead of a
`char*` (issue #360): `len(line)`, `line[i]` (a char, printing as a
character), f-string interpolation and slicing all work directly, and
the implicit-main echo loop stays one line. The EOF contract is
unchanged — 0, now a null descriptor, still false in a condition.
Tradeoff: the result no longer passes to `char*` consumers
(`split(input(), ',')` was legal before); `cstr()`/`cstr_clone()`
(lib/utf8.w) recover a C string, and `read_all()` deliberately stays
`char*` so the whole-stream path keeps feeding the C-string stdlib.
The compiler-side type lives in prelude_input_expr
(grammar/print_builtin.w), which types `input()` exactly like an
ordinary call to a string-returning function.

## Wave 4 (issue #360 item 9)

### `elif` (grammar/statement.w)

`elif cond:` is pure syntax sugar for `else if cond:`, mirroring
Python's same-line form. The if branch of statement() moved into
`if_statement_tail()`: condition, body, then an `elif`/`else`
continuation bound by the same indent-level rule `else` always had.
Each `elif` recurses into the tail with the same nesting-depth
accounting a spelled-out `else if` chain gets from its statement()
recursion, so the emitted control flow is identical and the depth
guard still bounds pathological chains. A dangling `elif` falls
through to expression parsing and dies with the same "Cannot find
symbol" a dangling `else` produces (elif_error_test). Like the other
statement keywords `elif` is not reserved: it is only claimed directly
after an if branch at the same indent level (w.pg keeps KW_ELIF in
name_token for the same reason).

### Prelude any/all (grammar/print_builtin.w, structures/prelude.w)

`any(l)` / `all(l)` are import-free truthiness scans following the
max/min/abs pattern exactly: primary_expr claims the bare name only
when sym_lookup and generic_def_lookup miss, and the call lowers to
`__w_any`/`__w_all` in structures/prelude.w through the helper
backpatch chains. The argument must be a `list[T]` of int-like
elements (enums, bool, char and the fixed-width ints); maps, sets,
buffers, floats, pointers and aggregates are rejected ("prelude 'any'
argument must be a list of int-like elements: '...'", pinned in the
prelude_math_error_test group). Maps and sets are deliberately out of
v1 scope: their iteration lives in the always-imported hash runtime,
but "any of a map" is ambiguous (keys? values?) and the loop is one
line — revisit only with evidence. `any([])` is false, `all([])` is
true (the Python contract).

### enumerate / two-variable list iteration (grammar/for_statement.w)

Decision: the core mechanism is `for i, x in l` — the second-variable
machinery for_cursor_loop already had for maps binds the element index
to the first variable and the element to the second. The cursor of a
list loop already IS the index, so the first variable reads it through
the trivial `__w_list_iter_index` accessor (structures/w_list.w) and
everything else (struct elements as element addresses, inferred
variable types, typed/inferred mixing) falls out of the existing
paths. `for i, x in enumerate(l)` is accepted as explicit sugar for
the same loop, but only in the for-in iterable position and only under
the prelude resolve rule (a bare `enumerate(` with no user symbol or
generic of that name; user definitions win at later call sites,
single-pass). enumerate is NOT a general expression — W has no tuple
type for it to produce, which is also why the one-variable
`for x in enumerate(l)` is an error rather than a pair. Lists are the
only enumerable shape in v1 (maps iterate key/value directly; slices
and strings can grow the same second-variable treatment later if
wanted). Both diagnostics live in the enumerate_error_test group.

### Non-mutating sorted (grammar/list_builtin.w, structures/w_list.w)

`l.sorted()` / `l.sorted_by(f)` are list methods (the list_methods
convention — sort/sort_by are methods, and a method needs no shadowing
rule), returning a NEW list with the source untouched. Same element
and comparator story as sort: int-like elements compare as signed
words, `char*` by contents, `sorted_by` passes scalar values or
aggregate element addresses to a strcmp-style comparator. The runtime
copies (`__w_list_copy`) and reuses the in-place sorts. Float lists
stay with lib/stats.w's `stats_sorted`; the rejection message is
pinned by list_sorted_error_test.

## Wave 5: it-expressions, script helpers, named fields, UFCS

### Table-driven container methods (grammar/list_builtin.w)

The list/map/set pseudo-methods that lower to one runtime call
(`helper(container, args..., [constant])`) are rows in `list_method` /
`hash_method` driving one engine, `cm_call`: argument kinds (element
value with struct-bytes variant, index, callback, map callback, reduce
init), a trailing constant (sort kind, element slot size) and a result
kind. It replaced a suffix function per method plus a 30-arm dispatch
ladder in grammar/postfix_expr.w; the emitted bytes of every existing
program are unchanged (checked by compiling every method-using test and
the previous compiler sources with the old and new compiler).
`m.get`, `m.add`, map defaults and `l[i]`/slices keep their own
lowerings.

### it-expressions (grammar/list_builtin.w, structures/w_list.w)

Decision: an expression argument, not a closure. W has no lambdas
(issue #107 was closed as not planned), and a closure would need
captured-environment machinery the single-pass compiler does not have. Instead a list method argument
that mentions the identifier `it` is compiled as an INLINE loop in the
current function, so the enclosing function's locals are visible for
free:

	println(ints().filter(it % 2 == 0).map(it * it).sum())
	people.sort_by(it.age)
	m := lines().map(split(it))

- Detection is a token scan-ahead to the matching `)` (the `:=`
  save/seek/restore trick) looking for `it` outside member position
  (`x.it` does not count; f-string embedded expressions do). A user
  variable named `it` in scope keeps the ordinary meaning, so
  `l.count(it)` with a local `it` still counts that value; the hidden
  binding of an outer it-expression does not block an inner one, which
  rebinds `it` for its own argument.
- `it` is a hidden local of the element type (struct elements as
  element pointers, the for-in rule), declared for the argument only.
- One loop shape serves every method: the expression's values are
  pushed into a "keys" list — created lazily, because its element type
  is only known after the expression has been parsed — and one runtime
  helper finishes: `map` returns the keys, `filter` keeps the elements
  with nonzero keys, `count`/`any`/`all`/`index` summarize their
  truthiness (`__w_list_truth`), `sum`/`min`/`max` aggregate them,
  `sort_by`/`sorted_by` sort by them (stable; int-like keys as signed
  words, char* by contents — the `sort` rule), `min_by`/`max_by` return
  the first element with the extreme key as an lvalue like `l[i]`.
- Key-based `sort_by` is the deliberate choice over a two-name
  comparator expression: the comparator form needs two bindings and an
  insertion sort emitted inline around the expression, while keys cover
  the common cases with one loop. Comparator functions keep working
  through the existing callback form.
- Every element is evaluated — no short-circuit in `any`/`all`/`index`.
- The named-function / fn-pointer forms and the `count(x)`/`index(x)`
  value forms are unchanged; `min_by`/`max_by` exist only as
  it-expressions. Diagnostics (struct-valued expressions, non-scalar
  conditions, non-sortable keys) are pinned by `list_it_error_test`.

`l.reversed()` is the non-mutating reverse (a row in the table).

### Script helpers (structures/prelude.w, grammar/print_builtin.w)

`lines()` (stdin lines without newlines; a final newline adds no empty
line), `words()` (whitespace-separated stdin tokens), `split(s)`
(whitespace runs, empty pieces dropped — Python's `s.split()`),
`split(s, ch)` (every occurrence, empties kept) and `join(l, sep)` are
import-free under the input()-helper rule: the bare name resolves to a
private `__w_` prelude helper only when no user symbol shadows it.
`split` accepts a `char*` or `string`; `join` accepts lists of `char*`
or `string` pieces and a `char*` or `string` separator. The helpers
are deliberately private names (`__w_lines`, ...): the public
`input`/`read_all`/`ints` names already collide with same-named user
functions once the prelude is imported ("symbol redefined"), which new
helpers should not repeat. lib/str.w's `split` gained the same
whitespace default (`char delimiter = 0`), so programs that import it
get `split(s)` too.

### Named-field construction (grammar/unary_expression.w)

`new T(y: 2, x: 1)` and the value constructor `T(x: 1)` fill fields by
name in any order. The named form zeroes the object first, so omitted
fields read 0; positional and named arguments do not mix. Detection is
an identifier directly followed by `:` at an argument start, which no
expression can begin with. Both constructors now share one argument
loop (`ctor_field_args`); positional constructors emit identical bytes.
There is no separate stack struct literal syntax — `T(...)` is it.

### Uniform call syntax (grammar/list_builtin.w, postfix_expr.w)

`x.f(args)` calls the free function `f(x, args)`, but only where `.f(`
used to be an error: no struct field or `T_f` method, no built-in
list/map/set pseudo-method, or a receiver that has no members at all
(scalars, pointers, strings, buffers). Existing programs therefore
keep their meaning. Struct receivers pass by address, exactly like the
method sugar, so `f`'s first parameter must be a pointer to the struct;
a by-value parameter keeps the "struct method not found" error. Only
plain functions qualify (not local fn pointers, generators, generic
templates or C variadics), and prelude helpers are not UFCS targets:
`s.split()` needs lib/str.w imported.

### Not done: lambdas

A non-capturing expression lambda (`fn(int a, int b) -> int: a - b`)
would have to be compiled as its own function at the next top-level
boundary (the generic-instantiation deferral: record the span, emit the
address through a backpatch chain, re-parse later), which needs an
expression-bodied variant of `function_definition` and the drivers'
top-level hook. it-expressions cover the single-element cases inline,
so lambdas are not planned: issue #107 was closed as not planned in July
2026, and the compiler has no lambda syntax.

### String comparison and switch (grammar/equality_expr.w, grammar/switch_statement.w)

`==` / `!=` with two `string` operands (variables, `"..."` literals,
f-strings) compare contents through `__w_string_equal` in the
always-imported container runtime (structures/hash_table.w): lengths
first, then bytes; a null descriptor equals only null. A string
against the constant 0 stays a null check, and `char* == char*` keeps
its pointer semantics (null checks and identity are used everywhere).
A repo-wide audit (every tracked `.w` compiled with a temporary
diagnostic on the new path) found no existing `string == string` site,
so no identity comparison changed meaning.

`switch` follows the same rule: a `string` scrutinee compares string
case values by contents, and a `char*` scrutinee compares `char*` and
`"..."` case values with a null-safe strcmp (`__w_cstr_equal`), while a
constant case (`case 0:`) stays a word compare. Scrutinees other than
int-likes, strings and `char*` (non-char pointers, structs, containers,
functions) used to compile and match only by identity; they are now
"switch expression must be an int-like value, a string or a char*, got
'T'" (the float/var/word-size errors are unchanged).

### Constant expressions in initializers (grammar/program.w)

Global initializers, parameter defaults and enum values take a C
integer constant expression instead of a single literal: `+ - * / %`,
`<< >>`, `& ^ |`, unary `- + ~`, parentheses, `sizeof(T)`,
`__word_size__`, `true`/`false`, enum constants and earlier
`const`-qualified int-like globals, folded at compile time (`const int PAGE = 4 * KB`,
`perm_all = perm_read | perm_write`). Folding is 32-bit signed — the
int-literal convention, so a 32- and a 64-bit-hosted compiler emit the
same bytes: a result that does not fit (`1 << 31`), a shift count
outside 0..31 and division by zero are errors ("initializer for global
'X': constant expression overflows 32 bits"). Non-const globals are
still rejected ("... must be a compile-time constant, got 'name'"):
their value can change before the initializer would read it. A
binary operator at the start of a new line ends the expression outside
parentheses, so the next declaration or script statement is never
swallowed. The pinned seed still only accepts literal initializers, so
the compiler's own sources keep literals until SEEDS moves.

### enum_name reflection (grammar/print_builtin.w, structures/prelude.w)

`enum_name(e)` returns the declared name of an enum value as a `char*`
(`enum_name(shade_dark)` → `"shade_dark"`), under the prelude resolve
rule (a user symbol or generic named `enum_name` wins). The enum
declaration records every constant in a compile-time registry; the call
site emits the enum's table inline as NUL-separated value/name pairs
(`be_emit_inline_cstr`, position-independent on every target, so no
absolute-address blob needs rebasing) and `__w_enum_name` scans it. The
first of several names sharing a value wins; a value no constant carries
renders as its decimal digits. The json codec's descriptor tables have
no enum information, so they were not reusable here. Enums that come
from `c_import` are not in the registry and always render as digits.

## Acceptance

- `./wbuild verify` — self-host fixpoint (wv3 == wv4 == wv5) with every
  feature active; the compiler sources themselves now compile through
  the print builtin.
- `./wbuild tests` / `./wbuild tests` — full suite, including the new
  targets: infer_test, ternary_test, print_builtin_test,
  script_mode_test, prelude_test, list_methods_test, str_test,
  math_test.
- `parser_generator_w_test` — tests/parser_generator/w.pg learned
  `:=` (COLON_ASSIGN + infer_decl) and the ternary postfix form, and
  still parses every tracked `.w` file.
- Seed compatibility: all compiler/grammar/structures changes are in
  seed-understood syntax; new syntax appears only in tests/. No
  `./wbuild update` in this batch.
