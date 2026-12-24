# Operator Overloading

Design doc for issue #104, deliberately minimal for v1: user code can
define what the **binary arithmetic operators `+ - * / %`** mean for
**struct values**, C++-style. Comparisons followed (issue #937, the
"Comparisons" section below): `operator<` and `operator==` are
definable and the other four comparison spellings derive from them.
Nothing else changes meaning: prefix/postfix forms, other types and
minted spellings are all staged behind this (see Staging and the
extension section). Restricting to operator tokens the language
already has means **no tokenizer changes at all**, and precedence
comes free.

Status: v1 (arithmetic) implemented, tracking issue #104. Comparisons
implemented (rust_gap_plan B5, issue #937).

## Proposed surface

```w
struct vec3:
	float x
	float y
	float z

vec3 operator+(vec3 a, vec3 b):
	return vec3(a.x + b.x, a.y + b.y, a.z + b.z)

float operator*(vec3 a, vec3 b):     # dot product
	return a.x * b.x + a.y * b.y + a.z * b.z

vec3 operator*(vec3 a, float s):     # scaling; same spelling, distinct
	return vec3(a.x * s, a.y * s, a.z * s)   # operand types

vec3 n = a + b * 0.5
```

Definitions look exactly like functions with `operator` + one of
`+ - * / %` in name position, and take exactly two parameters.
Forward declarations (`vec3 operator+(vec3 a, vec3 b);`) follow the
normal prototype rules; single-pass compilation means
define-or-declare before first use, like everything else in W.

**Dispatch rule**: an overload is consulted only when at least one
operand is a struct (and union) **value** (pointer level 0) — the
gate is "the operand's type has fields", so union values are in
scope too. Scalar arithmetic can never change meaning, and struct
*pointers* keep pointer arithmetic exactly as today
(`vec3* p; p + 1` stays pointer math — C++ makes the same cut).
Mixed operands like `vec3 * float` are in scope — scaling is half
the point for the motivating vector case — and cost nothing:
resolution is an exact match on (spelling, left type, right type),
no conversions tried. A struct-value operand with no matching
overload becomes a compile error (see Diagnostics) — before v1 it
silently fell through to word-sized ALU code on the value's address,
which is garbage in the same family as the method-chain
silent-ignore that `docs/projects/struct_methods.md` fixed.

Two mangling details keep the exact-match rule portable. `float`,
`float32`, `float16` and `bfloat16` parameters all mangle to `float`, so
definitions differing only in those spellings collide via the
ordinary symbol-redefinition error — intended, they are one overload.
`float64` mangles apart; because x64 float literals are float64, a
float64-mangled operand that misses on lookup retries as `float`, and
the per-argument coercion narrows the value on the way into the call
— so `v * 0.5` (and `0.5 * v`) resolve to the `float` definition on
every target.

## Comparisons

```w
struct version:
	int major
	int minor

bool operator<(version a, version b):
	if (a.major != b.major): return a.major < b.major
	return a.minor < b.minor

bool operator==(version a, version b):
	return (a.major == b.major) && (a.minor == b.minor)

if (installed >= wanted): ...        # !operator<(installed, wanted)
releases.sort()                      # list[version], ordered by operator<
```

Two comparison operators are definable, `operator<` and `operator==`,
and both must return `bool`. The other four are **derived at the use
site and cannot be defined**:

| Use | Lowers to |
| --- | --- |
| `a < b` | `operator<(a, b)` |
| `a > b` | `operator<(b, a)` |
| `a <= b` | `!operator<(b, a)` |
| `a >= b` | `!operator<(a, b)` |
| `a == b` | `operator==(a, b)` |
| `a != b` | `!operator==(a, b)` |

Decisions, and why:

- **Derive, don't define six.** The staging note used to lean the
  other way for `!=` ("zero magic"). What settled it is generic code:
  `T largest[T](list[T] xs)` is written with `>`, a sort wants `<`,
  a clamp wants `<=`, and a type that had to define each spelling
  separately would satisfy some generic bodies and not others for no
  reason the author intended. One definition that makes all four
  ordered spellings work is also what bounded generics
  (`docs/projects/bounded_generics.md`) can name as a single
  requirement. The cost is that an order where `a <= b` is not
  `!(b < a)` (a partial order, such as one with a NaN-like element)
  cannot be expressed through the operators; such a type keeps named
  functions.
- **Defining a derived spelling is an error**, not a silent
  override: `operator '>' is derived from operator '<' and cannot be
  defined; define 'bool operator<' instead`. One way to say it, and a
  reader never has to check whether `>` and `<` agree.
- **`bool` is required**, not a warning: the derived forms invert the
  result with a `sete`, and `list.sort()` reads it as a truth value.
  `int operator<` is `operator '<' must return bool`.
- **Operands are evaluated left to right in every form.** `f() > g()`
  calls `f` first; only the argument order of the call to `operator<`
  is swapped. (Swapping the operands themselves would have been the
  smaller change and would have made evaluation order depend on the
  spelling.)
- **Resolution is the arithmetic rule**: an exact match on (definition,
  first type, second type) after the swap, with the same `float64` to
  `float` retry. Mixed operand types work and each order is its own
  definition: `p > 5` needs `operator<(int, point)`, `p >= 5` needs
  `operator<(point, int)`.
- **The gate is a struct or union value on either side**, as for
  arithmetic, and the layer runs first. A struct value against a `var`
  still goes to the var layer, which rejects the struct itself.
  Pointers to structs compare as addresses and never consult a
  definition.
- **No definition is an error that names the one to write** (the two
  existing diagnostics, reworded, codes unchanged): W0440
  `'>' on struct values needs 'bool operator<(point a, point b)' (the
  four ordered comparisons derive from operator<); define it, or take
  '&' of both sides to compare addresses`, and W0402 for `==`/`!=`
  with `operator==`. The signature in the message has the operand
  order the derivation needs.

Mangling: `op$<$version$version` and `op$=$version$version` (`==`
mangles as one `=`, keeping the one-character spelling slot of
`operator_build_name`); defhash and diagnostics spell it `==`.

### Lowering

The comparison layer is `operator_overload_compare`
(`grammar/operator_overload.w`), called first in `relational_op` and
`equality_op` exactly as `operator_overload_binary` is in
`additive_op`. It maps the setcc byte the grammar already carries to
(definition, flags): `operator_flag_swap` passes the two saved
operand words to the call in the opposite order, and
`operator_flag_negate` emits `alu_test_set(sete)` on the returned
bool after the stack is compacted. `operator_emit_binary` takes the
flags, so the call path, the stack discipline and every backend are
the arithmetic ones. The AST front end resolves the same way
(`ast_expression_overload_flags`) and keeps the flags in the `'l'`
node's `high` column; the node's children stay in source order, which
is what keeps evaluation order independent of the spelling.
`tools/wllvm_emit.w` reads the same flags.

### `list.sort()` and `list.sorted()`

On a `list[T]` whose element type is a struct with
`operator<(T, T)`, `sort()` and `sorted()` order by it, stably. The
runtime's merge sort already has a by-address comparator mode
(`sort_by` on struct elements); the compiler passes it the instance
for `T` of a generic comparator in `structures/w_list.w`:

```w
int __w_list_after[T](T* a, T* b):
	if (*b < *a): return 1
	return 0
```

It answers the one question the stable merge asks (must `a` come
after `b`?), so a sort costs one `operator<` call per comparison. The
instance is requested like any explicit `name[T]` reference and
compiled at the end-of-file drain; a program that never sorts a
struct list never instantiates it. A struct with no `operator<` is
W0443: `list sort on struct elements needs 'bool operator<(point a,
point b)'; define it, or pass a comparator to sort_by`.

`min()`, `max()`, `index()`, `count()` and `in` on struct lists, and
struct map/set keys through `operator==`, are not part of this step
(see Staging): the hash containers need a hash to go with equality.

### Limits

- `--safe` rejects every operator use on a struct value
  (`safe: unsupported expression operation`), comparisons included,
  exactly as it does for the arithmetic operators; the checker has no
  rule for the `'l'` node yet.
- Generic operator definitions (`bool operator<[T](pair[T] a, pair[T]
  b)`) are still out, as for arithmetic. A generic *body* that uses
  `<` on its type parameter is the supported shape.
- `bin/wllvm` does not lower a reference to a generic function
  instance (`name[T]` as a value), so `sort()`/`sorted()` on struct
  elements is native-only for now; the comparisons themselves lower
  through LLVM and match the native result.
- The REPL limitation of v1 is unchanged: definitions reach it through
  imported files.

## How it fits the compiler

The compiler is single-pass with no AST: each precedence level is a
grammar function that string-matches the operator token, parses the
right operand at the next-tighter level, and lowers immediately —
by which point *both operand types are known*
(e.g. `additive_op` in `grammar/additive_expr.w`: `binary1()` pushes
the promoted left operand, the right side parses, then the var and
float layers are tried before the integer ALU fallback). That makes
overloading a new first layer in the existing lowering chain of just
two grammar files (`additive_expr.w`, `multiplicative_expr.w`), not
a parser change:

```
user-overload layer → var layer → float layer → ALU fallback
```

The layer is one lookup — gated on "either operand is a struct
value", so ordinary code pays one type-table check — and, on a hit,
emits a call instead of ALU ops. Precedence and associativity come
free: existing spellings keep their ladder level.

### Lowering: operator use = function call

The hard part — the left operand was already evaluated before we knew
a call was coming — is precisely what struct method sugar solved, and
the `.method()` branch in `grammar/postfix_expr.w` is the template:
save the already-evaluated operand, `rt_call_begin` the callee (the
callee-first stack layout; since unit A4 of `codegen_gap_plan.md` the
callee is recorded for a direct `call rel32` and no word is parked for
it, so offsets below the base are written as `lea_slot`/`load_slot`),
park a return buffer when the operator
returns a struct by value (`has_return_buffer`), push the operands as
arguments with `check_call_argument`/`coerce`, and emit the call
tail. One refactor is needed: `parse_call_suffix` parses its
arguments *from source* (`arg, arg, ...)`) and an operator has none,
so the "finish a call whose arguments are already pushed" tail gets
extracted into a helper both paths share. Riding this machinery means
struct-by-value arguments and returns (`vec3 + vec3 → vec3`), type
warnings and result chaining all work on every target for free. The
emitter compacts its temporaries: a scalar-returning operator use is
stack-neutral, and a struct-returning one leaks exactly its return
buffer — the same footprint as any struct-returning call — so
operator uses are safe in loop conditions run millions of times.
The compaction reaches down to the stack position from before the
*left* operand was evaluated (`base`, captured by each ladder
function and by the tree emitter's spine walk), so a struct-returning
call on the left (`next() != end`, `make() + v`) has its return
buffer released by the operator call that read it. Until the
comparison step this stopped at the left operand's word, and such a
loop condition grew the stack by the buffer on every iteration (a
stack overflow after a few million iterations natively, a few hundred
on wasm).

### Declarations, mangling, the registry

`program()` (`grammar/program.w`) parses the definition: after
`type_name()`, a token spelled `operator` followed by an arithmetic
operator token enters the operator path; it synthesizes a mangled
symbol and reuses `function_definition`. `operator` stays a
contextual keyword — a global `int operator` or a local
`int operator = 5` still declares a variable (today the word appears
only in comments, so nothing in the tree re-lexes). One cosmetic
edge, accepted for v1: `operator[]`, `operator++` and `operator(`
die with generic parse errors (the declaration scan or the tokenizer
claims them first — `++` lexes as two `+` tokens) rather than the
friendlier cannot-be-overloaded message, which fires for spellings
like `==` that lex as a single operator token.

Mangled names encode the operand types with `$`, the established
internal-mangling character (`max$int` in generics):
`op$+$vec3$vec3`, `op$*$vec3$float`. This is what allows several
definitions of `operator*` to coexist — the "one definition per
name" rule (`docs/projects/generics.md`) is preserved because the
*names* differ. The registry is the symbol table itself: the
lowering layer builds the mangled name from the spelling and the two
unqualified operand type names and does a `sym_lookup`, exactly how
method sugar resolves `Type_method`. Imports carry definitions
across files as usual, and `w check`, `symbols`, `deps` and wdbg
inherit the feature because they share the grammar. The REPL
inherits operator *uses* the same way — definitions reach it through
imported files — but a definition typed at the prompt is not yet
wired into the REPL's own declaration dispatcher (`repl/core.w`);
follow-up work.

Operator functions must be ordinary functions: w-variadic, generator
and generic definitions are rejected (`operator+[T]` composing with
`docs/projects/generics.md` instantiation is future work; bind a
concrete wrapper meanwhile).

## Diagnostics (new messages, frozen by fixtures)

- `no operator '+' for operands 'vec3', 'int'` — struct-value operand
  on an arithmetic operator with no matching definition (replaces
  the old silent address arithmetic),
- `operator '&' cannot be overloaded` — a spelling after `operator`
  that is not definable and still lexes as one operator token (`&`,
  `&&`, `<<=`, ...; see the contextual-keyword note for
  `[]`/`++`/`(`),
- `operator '>' is derived from operator '<' and cannot be defined;
  define 'bool operator<' instead` (W0441; also `<=`, `>=`, and `!=`
  against `operator==`),
- `operator '<' must return bool` (W0442; also `==`),
- the two missing-definition messages and the list one in the
  Comparisons section (W0440, W0402, W0443),
- `operator definition takes 2 parameters`,
- `operator parameters require a struct type`,
- `operator definitions do not support variadic parameters`,
- duplicate definitions fall out of the existing symbol-redefinition
  error via the mangled name.

No existing message text changes (`warning_test` and the
`type_system_*` fixtures stay untouched).

## Gates checklist (all executed)

- **Seed constraint**: the implementation (`grammar/`, the lowering
  layer, `program()`) is inside the seed's import graph, so it may
  not *use* operator definitions — only `tests/` and leaf consumers
  can once `bin/wv2` exists. Library adoption (e.g. `graphics/`)
  waits for a seed promotion per `docs/release.md`.
- **`./wbuild verify`** plus `verify_x64` / `verify_arm64` — the
  lowering rides the call machinery on every target.
- **`tests/parser_generator/w.pg`**: one `operator_def` rule
  (`type_ref KW_OPERATOR operator_token params block`); list `operator` in
  `name_token` like `case`/`default` so it stays usable as an
  identifier. `operator_token` is the arithmetic five plus the
  comparison spellings (the derived four and `&` are parse-only, for
  the rejected-spelling fixtures).
- **Fixtures**: each diagnostic above gets a compile-only fixture
  with `# expect_stderr:` directives (`bin/wfixture`).
- **Tests**: `tests/operator_overload_test.w` with a `# wbuild: x64`
  twin — all five operators on struct values, mixed operand types
  (`vec3 * float`), struct-by-value returns chained into further
  expressions, precedence against built-ins, pointer arithmetic
  unchanged, plus stack-discipline hardening: while conditions over
  millions of iterations, short-circuit and ternary skip paths,
  compound-assignment right sides, W-variadic call elements,
  scalar-left dispatch, container/pointer element positions,
  defer/generator/switch interactions, and `operator` as an ordinary
  identifier; then `./wbuild manifest` (never hand-edit
  `build.json`). Comparisons: `tests/operator_compare_test.w` (x86 and
  x64, plus `--streaming` steps on both), the
  `operator_compare_*_error_fixture.w` and `list_sort*_struct_error_fixture.w`
  fixtures, and the reworded `struct_compare*_error_fixture.w` pair.

## Known limitations (v1)

- **Struct-valued ternary arms crash the compiler** — pre-existing
  for *any* struct-returning expression in a ternary arm (a plain
  struct-returning call reproduces it without operators), so it is
  not operator-specific; worth its own issue. Scalar-returning
  operator uses in ternary arms work.
- **Unary `-v` on a struct value** still compiles to the old silent
  address math — the unary layer has no overload gate yet. Closes
  when prefix `-` lands (staging item 2).
- **`f += v` (scalar LHS, struct-value RHS)** is still silent
  garbage — compound assignment lowers outside the gated binary
  layers. Closes with the compound-assignment stage (staging item
  5). Operator expressions as the *right side* of a scalar compound
  assignment (`acc += a * b`) work today.

## Staging

1. **v1 (this doc): binary `+ - * / %` on struct values.**
   `graphics/` is the proving consumer: `operator+` etc. can delegate
   to the existing `vec3_add` family, so the module migrates without
   churn.
2. **Prefix `-`** — mechanically trivial once the binary layer
   exists (the same lookup in `unary_expression()` before the
   float/int negate lowering; arity 1 distinguishes it), but kept
   out of v1 to keep the first change one hook pattern.
3. **Comparisons `== != < <= > >=`** — done (rust_gap_plan B5, the
   Comparisons section): `operator<` and `operator==` are definable,
   the other four derive, results are `bool`. Every one of the six on
   a struct value was already a compile error (`==`/`!=` since #532,
   the ordered four since rust_gap_plan W0.5), so the step changed no
   program that compiled, with one exception: a struct value compared
   against a float (`p < 1.5`) used to slip past both errors into the
   float layer and compare the struct's address; it is now the
   missing-definition error. Follow-ups, in order of demand:
   `min`/`max`/`index`/`count`/`in` on struct lists, struct keys in
   `map`/`set` (needs a hash requirement next to `operator==`), and a
   `--safe` rule for operator calls.
4. **Postfix `++`/`--`** — blocked on #103 (the tokens don't exist;
   `++` lexes as two `+` today). Two rules recorded now: a spelling
   with any binary meaning can never be postfix (after a left
   operand the parse is ambiguous, and the tokenizer tracks no
   whitespace adjacency to break ties), and token gluing bites
   (`a!=b` lexes `!=` as one token, so postfix `!` is off the
   table).
5. **Compound assignment** (`v += w` as `v = v + w` through the
   overload) — today compound assignment on struct values is an
   error, so this is purely additive.
6. **Minting new spellings** — parked; see below.

## Future extension: new operator spellings

Considered and *parked*, with the analysis kept for when demand
shows up. Three routes, best first:

- **Fixed-inventory extension (Julia model)**: the *language* adds a
  closed set of extra operator tokens (`**`, `|>`, ...) to the
  tokenizer and `w.pg`, and user code overloads them like any
  existing operator. Lexing stays deterministic and the PG grammar
  static; each addition is a small, reviewable language change. This
  subsumes most real demand for "custom operators".
- **Backtick infix**: ``a `f` b`` calls any 2-argument function
  infix. Backtick is unused (lexes as a single-char token today), so
  this costs one grammar branch at a single precedence level and no
  declarations. Cheap, but covers binary only.
- **Sigil-led user spellings** (`@+`, `@dot`): a leading `@` gives
  declaration-order-independent lexing (one `get_token()` branch, one
  generic `CUSTOM_OP` class in `w.pg`) — but it is the syntax tax the
  primary design exists to avoid, and `@` is currently load-bearing
  as the source-illegal generics placeholder marker
  (`grammar/generic.w`). Only worth revisiting if the fixed
  inventory proves too rigid.

**Rejected outright: registry-driven lexing** (user declarations
teaching the tokenizer arbitrary spellings like `<+>`, which today
lexes as three tokens). Token boundaries would depend on which
declarations have been seen — import order changes how a file lexes
(the Prolog `op/3` disease) — and `parser_generator_w_test` parses
every tracked `.w` file against a *static* grammar, which cannot
express registry-dependent lexing.

New binary spellings, whichever route, would share one new
left-associative ladder level between `relational` and `shift`
(operator results compare naturally; all arithmetic binds tighter). A
precedence-climbing rewrite of the ladder was rejected: the level
functions carry per-operator special cases that don't table-ize (the
float and `var` layers, the bool-`|` warning, `in`, the
`*`-on-a-fresh-line rule in `multiplicative_expr.w`), and they are
the most battle-tested code in `grammar/`.

## Open questions

- Whether `operator+` definitions should *also* be callable by their
  mangled name from user code. Lean no — internal names stay
  internal.
- Generic operator definitions (`T operator+[T](T a, T b)`) — needs
  the generics doc's inference machinery; out of scope here.

## Related

- #104 — the tracking issue.
- #103 — `++`/`--` tokens; prerequisite for the postfix stage.
- #101/#102 — other missing built-in operators (`^`, `~`).
- #27 — Matrix class; likely second consumer after `graphics/`.
- `docs/projects/struct_methods.md` — the dispatch/lowering pattern
  this design parallels.
- `docs/projects/graphics.md` — the motivating consumer
  (`vec3_add(a, b)` today, `a + b` after v1).
- `docs/projects/generics.md` — `$`-mangling precedent and the
  instantiation machinery a generic-operator story would need.
