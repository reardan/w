# Sum types and `match`

Status: first slice landed (December 2026). Non-generic and generic sum
types, construction, and an exhaustive `match` statement work on both front
ends and every backend (x86, x64, arm64, win64, arm64_darwin, wasm32).
Implementation: `grammar/sum_type.w`, plus hooks in
`grammar/enum_declaration.w`, `grammar/generic.w`, `grammar/primary_expr.w`,
`grammar/unary_expression.w`, `grammar/statement.w` and
`grammar/ast_expression.w`. Tests: `tests/sum_types_test.w` (x86, x64,
`--streaming` and `--ast-required` builds) and the
`tests/sum_type_*_fixture.w` diagnostics (`sum_type_error_test`).

## Why

Before this, W had untagged `union`s and integer `enum`s with global
enumerator names. A translated Rust enum (cpp_to_w / rust_to_w in
reardan/w-private) had to become a hand-built `int tag` plus `union`
struct, with `switch` on the tag and manual field access in every arm.
Nothing checked that an arm read the field of the variant it tested, or
that every variant was handled. Sum types are the top W language gap in
the C++/Rust migration plan, and a generic `option[T]` / `result[T, E]`
is their main use.

## Surface syntax

A sum type extends `enum`. When some variant line is a name followed by
`(`, the enum is a sum type. Otherwise it stays a plain integer enum,
unchanged.

```w
enum shape:
	circle(float r)
	rect(float w, float h)
	empty                      # a unit variant

enum option[T]:                # generic, like 'struct pair[T]:'
	some(T value)
	none

enum result[T, E]:
	ok(T value)
	err(E error)

enum expr:                     # recursion goes through pointers
	lit(int v)
	add(expr* l, expr* r)

enum pair_or_none:
	pair(int, int)             # unnamed fields are _0, _1, ...
	nothing
```

Rules:

- There is one variant per line. A variant is `name`, `name()` (also a
  unit variant) or `name(type field, ...)`. Field types are any type a
  struct field can have except fixed arrays, so they can be pointers,
  structs, strings, other sum types, containers or a generic parameter.
  Field names may be left out. The translators use that for Rust tuple
  variants.
- Variants are numbered 0, 1, 2, ... in declaration order. `= value` is
  rejected because explicit discriminants belong to plain enums.
- A variant field may not hold the enum itself by value (infinite size).
  It may hold a pointer to it.
- A sum type needs at least one variant with fields. Without one it is a
  plain enum.
- Choosing `enum` rather than a new keyword keeps W's small keyword set:
  `enum` already means "one of these named alternatives". The rule that
  `(` marks a sum type makes it a strict extension, so no existing enum
  changes meaning. A plain enum and a sum type also share `match`'s
  future integer-enum extension (see Staging).

### Construction

```w
shape a = shape.circle(1.5)          # qualified, positional
shape b = shape.rect(w: 2, h: 3)     # named fields, any order
shape c = shape.empty                # unit variant: no parentheses
shape d = circle(2.0)                # bare variant name
option[int] o = option[int].some(5)  # generic: the instance, then the variant
option[int] n = option[int].none
```

- `T.variant(...)` takes positional or named arguments, with the same
  rules as the struct value constructor `T(a, b)` / `T(x: 1)`, and gives
  a `T` value. A unit variant is written `T.variant` (or `T.variant()`).
- A bare `variant(...)` / `variant` works when no symbol or type of that
  name is in scope and exactly one non-generic sum type declares the
  variant. If two sum types declare it, the bare name is an error that
  asks for the qualified spelling. A local or parameter named like the
  enum (`shape shape`) keeps its meaning, so `shape.x` is a field access
  then.
- Bare variants of generic enums (`some(5)`) are not inferred yet. Write
  `option[int].some(5)`.

### `match`

```w
float area(shape s):
	match s:
		case circle(r): return 3.14159 * r * r
		case rect(w, h): return w * h
		case empty: return 0.0

int classify(shape* p):
	match p:                         # a pointer to a sum value works too
		case circle, empty: return 1  # several variants, no bindings
		case rect(_, h):              # '_' skips a field
			return h
```

- The scrutinee is any expression of a sum type, or a pointer to one. It
  is evaluated exactly once. Parentheses are optional, as for
  `switch` and `if`.
- `case v(a, b):` tests the variant and binds one fresh local per
  field, in declaration order. The local holds a copy of the field, with
  the field's type. `_` binds nothing. The pattern must bind exactly as
  many names as the variant has fields. `case v:` tests the variant
  without binding, even when it has fields. `case a, b, c:` shares an arm
  among variants and cannot bind.
- Bindings are copies. To change the payload in place, write through
  the value's layout (`p.payload.circle.r = 2.0`, see below) or match on
  a pointer and write `p.payload...`. This is the simplest rule that
  fits W's C-like value semantics. Binding by reference is listed under
  Staging.
- Arms are tested in source order and there is no fallthrough.
  `default:` runs when no case matched and must be the last clause.
- **Exhaustiveness.** A match without `default` must name every
  variant. Otherwise the error lists the missing ones. Each variant may
  be named once. A `default` after every variant is named draws a
  warning, because it is unreachable.
- **Flow.** A match whose arms all end in `return` (or `break`,
  `continue`, a noreturn call, ...) cannot complete normally if it is
  exhaustive or has a `default`. So a function whose body ends in such a
  match needs no trailing `return`.
- **`break` and `continue`** in an arm act on the enclosing loop (or
  switch), as in Rust. A match is not a break target. This is
  deliberate. The retained-walk resolution of `break` under the AST
  front end (`ast_jump_resolve_retained`) walks the control records
  around the statement, and a match has none, so this rule gives
  identical semantics on both front ends. It also matches what the Rust
  translator produces.
- `match` is a contextual keyword. It is a statement only when no
  symbol named `match` is in scope and a space, tab or `(` follows it, so
  existing locals named `match` keep working.

## Layout

The layout is explicit and stable, so translators, FFI shims, the
debugger and hand-written code can rely on it. A sum type `T` is an
ordinary W struct in the type table:

```w
struct T:                   # word-sized storage
	int tag                 # offset 0: the variant's index, 0..n-1
	T$payload payload       # offset __word_size__

union T$payload:            # one member per variant with fields
	T$circle circle         # size: largest member, rounded up to whole words
	T$rect rect

struct T$circle:            # one packed struct per variant with fields
	float r
```

- The tag is a word (`int`): 4 bytes on x86 and wasm32, 8 on the 64-bit
  targets. It is a word rather than an `int32` so that the payload
  starts word-aligned without padding rules. W structs are packed, and a
  word-sized tag gives the payload the alignment a C compiler would give
  it on every W target.
- `sizeof(T) == __word_size__ + round_up(max variant size, __word_size__)`.
  Rounding to whole words keeps every sum value word-sized storage. That
  sidesteps issue #524 (word stores past a struct whose size is not a
  word multiple) and gives FFI a predictable size.
- Variant structs are packed like every W struct. A variant with
  `char c, int16 h` occupies 3 bytes of the payload.
- Generated type names use `$` (`shape$payload`, `shape$circle`,
  `option$int$some`). `$` cannot appear in a source identifier, so they
  never collide with user types. This is the generic mangling's rule.
- Because it is a plain struct, a sum value works everywhere a struct
  does: locals, globals, fields, list elements, parameters, returns,
  assignment, `sizeof`, pointers, and the debuggers' struct display.
  `s.tag` and `s.payload.rect.w` are ordinary field accesses, and
  `shape(tag: 1, payload: ...)` is an ordinary constructor. Code that
  writes the tag by hand is responsible for keeping it consistent with
  the payload.
- A value whose tag is outside `0..n-1`, such as raw memory or a
  hand-written tag, matches no `case`. With a `default` the default
  runs. Without one the match does nothing, and that is undefined if
  the flow rule above let the function skip its trailing `return`.

## Lowering

**Declaration** (`sum_declaration` / `sum_parse_variants`).
`enum_declaration` calls `sum_declaration_ahead`, which scans the body
ahead and rewinds, the save/seek/restore trick
`inferred_declaration` uses. If a variant line has `(`, the enum is a sum
type. The parser pushes the sum's struct record first, so variant
fields can name `T*`. It then pushes one struct per variant with fields,
the payload union, and finally the `tag` and `payload` fields. The
padding to whole words uses `type_set_size` (`compiler/type_table.w`). A
side registry (`sum_types`) records each sum's variant names and variant
struct types. Entries are validated by type name, so a REPL rollback that
reuses a type index cannot confuse them. Declaration emits no code and
no symbols except the type name itself, as `struct` does.

**Construction, streaming** (`sum_ctor_emit`). This follows the struct
value constructor's protocol (`struct_value_ctor_fields`). The parser
reserves a stack temp of `sizeof(T)` words, zeroes it, and stores the
tag. The payload address is parked, and the arguments go through the
struct constructor's own `ctor_field_args` against the variant struct,
so positional and named arguments, type checks and coercions are
shared. The temp stays parked and the result is its address typed as a
`T` value. Every consumer of by-value struct results (assignment,
initializers, argument passing, returns) therefore works unchanged.

**Construction, AST** (`ast_expression_sum_value`). The parser retains
exactly the nested constructor nodes that
`T(tag: v, payload: T$payload(variant: T$variant(args)))` would produce:
an outer named 'D' node with a 'c' tag constant, a named 'D' node for the
union, and the variant struct's ordinary constructor node
(`ast_expression_constructor`). They lower through the existing 'D'
emitter, so retained emission, `--ast-required` and the layout
bookkeeping need no new node kind. Shapes the streaming grammar
diagnoses (unknown variant, wrong arity) decline to the streaming
grammar, which reports them.

**`match`** (`match_statement`). Like `unsafe:` blocks, `match` is a
statement rule shared by both front ends. Its scrutinee goes through
`expression()` and its arm bodies through `statement()`, so under the
AST front end they are AST roots and AST statements. The scrutinee's
address and its tag go to two hidden stack slots. Each `case` compares
the tag with `emit_switch_case_compare` and branches like a `switch`
case. Bindings are stack locals initialized from
`[address + __word_size__ + field offset]`, with the same storage path an
inferred `name := value` declaration uses. They are kept off the
register pre-scan's books (`compiler/regalloc_scan.w` never sees them
as declarations), so they always live on the stack. Arms end with a
jump to the match's end, where the hidden slots are dropped. Under the
AST front end the statement opts out of the retained layout cursor
(`ast_body_layout_suspend`), as an aggregate expression does, because
the binding storage is pushed directly.

## Generics

`enum option[T]:` registers through `generic_register_struct`, the same
path as `struct pair[T]:`. The definition record is marked `sum_type`, and
the field capture for retained type trees is dropped, so instances
always re-parse. `option[int]` in any type position instantiates the
enum through `generic_instantiate_struct`. For a sum definition that
function re-parses the variant lines with `sum_parse_variants` under the
substitution, giving `option$int`, `option$int$payload` and
`option$int$some`. Instances are noted in the generic struct instance
table, so call-site inference works as it does for generic structs:
`T unwrap_or[T](option[T] o, T fallback)` called as `unwrap_or(o, 1)`
infers `T = int`. `option[int].some(5)` constructs through the generic
record application path on both front ends.

## Diagnostics

The fixtures pin these messages (`sum_type_error_test`):

| Situation | Message |
| --- | --- |
| missing variants, no default | `match on 'shape' is not exhaustive: missing 'rect', 'empty'` (at the `match` keyword; not fatal, so `--all-errors` continues) |
| pattern arity | `variant 'rect' of 'shape' has 2 field(s), but the pattern binds 1` |
| binding a unit variant | `variant 'empty' of 'shape' has no fields to bind` |
| unknown variant (case or constructor) | `'shape' has no variant 'square'`, with a did-you-mean help line |
| constructor arity | `variant 'rect' of 'shape' takes 2 field(s), got 1` |
| repeated case | `variant 'empty' is already matched` |
| bindings in a multi-variant case | `a case with several variants cannot bind fields` |
| non-sum scrutinee | `match requires a sum type value, got 'int'` |
| unreachable default (warning) | `'default' is unreachable: every variant of 'shape' is matched` |
| duplicate variant / field | `duplicate variant 'a' in enum 'e'`, `duplicate field 'x' in variant 'p'` |
| `= value` on a variant | `sum type variants cannot have explicit values` |
| by-value self embedding | `recursive sum type: a variant field embeds the enum by value` |
| no variant with fields | `enum 'e' has no variant with fields` |
| ambiguous bare variant | `variant 'none' is ambiguous: qualify it as 'b.none' or 'a.none'` |

## Staging

Landed (slice 1):

- Declaration of non-generic and generic sum types, with named or
  unnamed fields and recursion through pointers.
- Construction: qualified, named-argument, unit, bare-name and generic
  instance spellings, on both front ends (`--ast-required` clean).
- `match` with bindings, `_`, multi-variant cases, `default`, pointer
  scrutinees, exhaustiveness and duplicate checking, flow facts, and
  loop `break`/`continue`.
- `tests/parser_generator/w.pg`: `enum` variant lines, generic enums and
  the `match` statement. `match` is a contextual keyword token there.

Remaining, in rough priority order:

1. **Inferred generic constructors**: `some(5)` / `ok(v)` with the
   instance taken from the expected type (a declaration, assignment,
   argument or return), so `return ok(v)` works in a function returning
   `result[T, E]`.
2. **`?` on sum types**: let the postfix `?` (docs/error_results.txt)
   propagate the error variant of a `result[T, E]`-shaped sum, alongside
   today's `wresult[T]*`.
3. **Match as an expression** (`int a = match s: ...`) and arm guards
   (`case circle(r) if r > 0:`).
4. **Binding by reference** (`case circle(&r):` yielding a `float*` into
   the payload) for in-place updates without spelling the layout.
5. **Nested patterns** (`case some(circle(r)):`) and literal patterns.
6. **`match` on plain integer enums**, with exhaustiveness over their
   enumerators (today that is `switch`, without the check).
7. **Variant metadata at run time**: `enum_name(s)` printing the variant
   name, and `print`/`to_json` of sum values.
8. **A trap on an out-of-range tag** in an exhaustive match without
   `default`, in place of today's silent fall-through.
9. A dedicated retained AST node for `match` (today it is a shared
   statement rule, as described above) once the streaming grammar is
   retired (ast_completion_plan.md P1.5).
