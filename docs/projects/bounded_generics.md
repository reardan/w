# Bounded generics by structural matching

Status: being implemented (December 2026, issue #936, unit B3 of
[rust_gap_plan.md](rust_gap_plan.md)).
[Implementation status](#implementation-status) says which units of the
[plan](#implementation-plan) exist, with their tests and diagnostic
codes, and where the code differs from the design below. The design
text itself is kept as written. Every statement in it about what the
compiler did before this work was checked against the tree at the
commit that added this file (after operator comparisons, unit B5, and
module privacy, unit B2) with the probe programs listed under
[Probes](#probes); the claims cite them as P1, P2, ...

Decided before this design:

- A type satisfies a bound **structurally**: by having the required
  functions. Nothing is declared on the type (no `impl`).
- Closures are out of scope (#107 is closed as not planned), so a bound
  is the only way a generic names behaviour it needs from its type
  argument, next to passing a function pointer.

Recommended surface, in short:

```w
interface ordered[T]:
	bool operator<(T a, T b)

interface shape[T]:
	int area(T* self)
	char* name(T* self)

T largest[T: ordered](list[T] xs):
	T best = xs[0]
	for i in range(1, xs.length):
		if (xs[i] > best): best = xs[i]
	return best

int total_area[T: shape](list[T*] xs):
	int total = 0
	for T* x in xs: total = total + x.area()
	return total
```

## Why

Generics are monomorphized by re-parsing the definition for each
instantiation ([generics.md](generics.md)), and a type parameter is
unconstrained: the body may apply any operation to a `T`, and whether
that is valid is discovered when the body is compiled for a concrete
type. Three costs follow, each visible today.

1. **The requirement is not written anywhere.** `structures/heap.w`
   orders its elements with `cast(int, a) < cast(int, b)`, documents a
   "payload policy" in a comment (keep `T` word-sized) and takes a
   `heap_compare*` function pointer for every other ordering.
   `lib/mem.w`'s `mem_eq[T]` needs `!=` on `T`; the list runtime's
   `__w_list_after[T]` (`structures/w_list.w`) needs `<`. A reader, and
   a tool, learns this only from the body.
2. **The error arrives late and points into the library.** P1:
   `largest[point]` for a `point` with no `operator<` reports

   ```
   error: '>' on struct values needs 'bool operator<(point a, point b)' (...)
     --> p1.w:10:9
      = note: p1.w:19:25: in instantiation 'largest[point]', first requested here
   ```

   The primary location is a line of the generic's body. The note added
   for instantiations helps, but the caller still has to read the
   library's body to learn what the type lacks, one error at a time
   (compilation stops at the first).
3. **A generic nothing instantiates is checked against `int`.**
   `w check` instantiates an unused generic with `int` so its body is
   parsed at all (`generic_check_instantiate_all`, `grammar/generic.w`).
   P3: a library whose generic calls `x.area()` on a `T*` gets
   `member 'area' on non-struct type 'int*'` from `w check`, a false
   error, because `int` is the wrong witness and the compiler has no
   better one.

The translators need the same thing from the other side: a Rust
`fn largest<T: Ord>(..)` or a C++20 `template<std::totally_ordered T>`
has a bound to translate, and today it can only be dropped.

## What exists today

The design builds on four mechanisms that are already structural.

| Mechanism | Rule today | Probe |
|---|---|---|
| Method call sugar | `x.name(args)` on a struct or sum type value (or a pointer to one) calls the free function `<type name>_name`, passing the receiver's **address**; a by-value first parameter is a type mismatch. When no prefixed function exists, an unprefixed `name` whose first parameter is the receiver's type is used. A namespaced type finds its namespace's function (`geo.rect` finds `geo.rect_area`). | P6, P7, P10, P11 |
| Operators | `bool operator<(P a, P b)`, `operator==` and the arithmetic operators are free functions found by operand type; `>`, `<=`, `>=`, `!=` are derived ([operator_overloading.md](operator_overloading.md)). They work on struct, union and sum type values, and inside generic bodies. | P8, P12 |
| Iteration protocol | `for T x in h` on a user container resolves `<type>_iter_begin`, `_iter_done`, `_iter_next` and `_iter_value` by name, as generic functions for a generic container, and reports `type 'X' is not iterable: X_iter_begin not found` (`grammar/for_statement.w`). This is the one structurally matched protocol the language already has. | code |
| No overloading | One name is one function: a second `describe` with a different parameter type is `symbol redefined: 'describe'`. | P4 |

Two facts limit what a first version can promise.

- **Built-in types have no methods.** `n.double()` on an `int` is
  `member 'double' on non-struct type 'int'` although `int_double`
  exists (P5); the same for `char*` and for a plain `enum` (P13). Only
  struct, union and sum type receivers take the sugar.
- **Text does not order by `<`.** `c"zebra" < c"apple"` is 1 because
  `char*` compares addresses, and so does `string` (`"zebra" < "apple"`
  is 1 and the reverse 0), while `==` on two `string`s compares contents
  and `list[char*].sort()` orders by contents (P9). So `largest[char*]`
  returns the string at the highest address today.

## Surface syntax

Two things need a spelling: the declaration that names a set of required
functions, and the bound on a type parameter. The candidates are shown
on three generics from the tree: the heap's ordering
(`structures/heap.w`, `heap_less[T]`), `mem_eq[T]` (`lib/mem.w`) and a
method requirement (the `total_area` shape of P2, which is what a
translated Rust trait with methods becomes).

### The declaration

**D1, recommended: `interface NAME[T]:` with prototypes that name `T`.**

```w
interface ordered[T]:
	bool operator<(T a, T b)

interface equatable[T]:
	bool operator==(T a, T b)

interface shape[T]:
	int area(T* self)
	char* name(T* self)
```

Each line of the body is a function prototype without a body, written
exactly as the satisfying function is written, with the type parameter
where the concrete type goes: `bool operator<(T a, T b)` is satisfied by
`bool operator<(money a, money b)`, and `int area(T* self)` by
`int square_area(square* self)`. The header reads like a generic struct
(`struct pair[T]:`). Parameter names are documentation, as in a
prototype.

**D2: implicit receiver.**

```w
interface shape:
	int area(self*)
	char* name(self*)

interface ordered:
	bool operator<(self a, self b)
```

Shorter, but it introduces a `self` type word W does not have, writes
methods differently from how W defines them (a W method is a free
function with an explicit first parameter), and leaves no room for an
interface over two types (`interface converts[A, B]`).

**D3: the keyword.** `interface`, `trait`, `concept` and `protocol` were
considered. `trait` and `concept` are unused in the tree; `interface`
appears as a field name (`m.interface` in the D-Bus and AT-SPI code) and
`protocol` in many identifiers. All four would be contextual words, like
`namespace`, so none breaks a program. `interface` is recommended
because the model is Go's interface (satisfied by having the functions,
no declaration on the type) and because the same declaration later names
a dynamically dispatched value, which is what "interface" means to most
readers. `trait` suggests Rust's nominal `impl`, which this design does
not have, and `concept` suggests C++'s arbitrary predicates, which it
also does not have.

### The bound

**B1, recommended: `[T: interface]`, `+` to combine.**

```w
int heap_less[T: ordered](heap[T]* h, T a, T b):
	return a < b

struct heap[T: ordered]:
	int capacity
	int length
	T* items

int mem_eq[T: equatable](T* a, T* b, int n):

int total_area[T: shape](list[T*] xs):

V lookup[K: hashable + equatable, V](table[K, V]* t, K key):
```

**B2: bound before the name, like a declaration.**

```w
int heap_less[ordered T](heap[T]* h, T a, T b):
struct heap[ordered T]:
V lookup[hashable equatable K, V](table[K, V]* t, K key):
```

**B3: a `where` clause after the parameter list.**

```w
int heap_less[T](heap[T]* h, T a, T b) where T: ordered:
V lookup[K, V](table[K, V]* t, K key) where K: hashable + equatable:
```

| | B1 `[T: ordered]` | B2 `[ordered T]` | B3 `where T: ordered` |
|---|---|---|---|
| Free today | yes: `']' expected, found ':'` (P14) | yes: `']' expected, found 'T'` (P14) | no: `where` already introduces the checked-mode outlives clause (`where a > b`, [safe_mode.md](safe_mode.md)), and the probe is parsed as one: `outlives clause names no borrowed parameter or result lifetime` (P14) |
| Parser change | `generic_parse_param_names` accepts `: name (+ name)*` after a parameter name | needs lookahead to tell a bound from a parameter name | a second clause grammar on every header form (functions, structs, enums), sharing a keyword with lifetimes |
| Reads as | "T is ordered", the `name: value` shape W already uses for named arguments (`rect(w: 2, h: 3)`) | W's `type name` order, but two bounds are juxtaposed identifiers | closest to Rust; the header and the bound are far apart and the line gets long |
| Several bounds | `K: hashable + equatable` | `hashable equatable K` | `K: hashable + equatable` |
| Struct and enum headers | same brackets | same brackets | needs a clause position on `struct` and `enum` lines |

**Recommendation: D1 with B1.** `interface ordered[T]:` plus
`[T: ordered]`. The bound sits next to the parameter it constrains in
the one place every generic form already has (function, struct and sum
type headers share `generic_parse_param_names`), costs one token of
lookahead, and does not overload `where`. `T: ordered` is shorthand for
"`ordered[T]` holds".

Rules of the recommended form:

- `interface` is a contextual word at the start of a top-level
  declaration (or of a namespace member): `interface NAME[T]:` followed
  by an indented body of one prototype per line. A type or symbol named
  `interface` keeps its meaning.
- An interface has exactly one type parameter in the first version.
- A body line is an operator requirement (`RESULT operator OP(T a, T b)`
  for an operator W lets users define: `+ - * / %`, `<`, `==`) or a
  method requirement (`RESULT name(T* self, ...)`), whose first
  parameter is `T*`. Other parameters and the result may mention `T`
  (`T* next(T* self)`, `int distance(T* self, T* other)`).
- An interface with no requirements is allowed and is satisfied by every
  type; it is useful as a marker that makes a generic's body checked at
  its definition (see below).
- A bound is written once, in the definition's header. Explicit
  instantiation (`largest[money](xs)`) and type positions (`heap[int]*`)
  are unchanged.
- A type parameter without a bound means what it means today.

## How a type satisfies a requirement

The rule is deliberately the rule the instantiated body will use to
resolve the same call, so the check and the code cannot disagree.

**Operator requirement** `R operator OP(T a, T b)`, for a concrete type
`C`:

- `C` is a struct, union or sum type value: satisfied when a user
  definition `operator OP(C, C)` exists (`operator_resolve`,
  `grammar/operator_overload.w`) and its result type is `R`. For `<` and
  `==` that is `bool` by construction (W0442). A requirement written
  with a derived spelling (`>`, `<=`, `>=`, `!=`) is rejected in the
  interface: require `<` or `==`, and the body may use the derived
  operators, as everywhere else.
- `C` is a built-in type: satisfied as this table says. The table is
  the specification. It cannot be "whatever expression compiles",
  because the compiler accepts address arithmetic and address ordering
  on every pointer-like type without a diagnostic (P20: `int* + int*`,
  `char* + char*`, `string + string` and `list < list` all compile, and
  printing the `string` sum crashes).

| Type | `<` | `==` | `+ - * /` | `%` |
|---|---|---|---|---|
| `int`, `char`, `bool`, `uint`, sized integers, plain `enum`s | yes | yes | yes | yes |
| `float`, `float64` | yes | yes | yes | no (`float operands do not support %`) |
| pointers other than `char*` (`T*`, `void*`), function pointers | yes, by address | yes, by address | no | no |
| `char*` | **no** | yes, by address | no | no |
| `string` | **no** | yes, by contents | no | no |
| containers (`list[T]`, `map`, `set`), slices | no | yes, by identity | no | no |

  The "no" entries on pointer-like types are deliberate. Ordering
  pointers by address is kept for ordinary pointers, where identity
  order is a legitimate key (a set of nodes), and refused for text,
  where `<` compares addresses (P9) and is never what a caller of
  `largest[T: ordered]` means; the bound is the first point where the
  compiler can say so, and the diagnostic names the reason (below).
  Arithmetic on two addresses is refused for every pointer-like type.
  An unbounded generic keeps today's behaviour for all of these. (The
  container row was probed for `list`; `map`, `set` and slices are
  specified the same way.)

**Method requirement** `R name(T* self, P2, ...)`, for a concrete type
`C`: satisfied when the method call `x.name(...)` on a `C*` receiver
would resolve, by the method sugar's own lookup, to a function whose
signature equals the requirement's with `T` replaced by `C`. That
lookup is, in order:

1. the function `<C's type name>_name` (for a namespaced type, in its
   namespace: `geo.rect_area`);
2. an unprefixed function `name` whose first parameter is `C*` (P6);
3. a generic function `name[U]` whose first parameter shape accepts
   `C*`, which is then instantiated for `C` and must satisfy its own
   bounds.

So **struct methods and free functions are the same case**: a W method
is a free function with a naming convention, and that convention is what
the check looks for. Because W has no overloading (P4), an unprefixed
free function can satisfy a requirement for one type only; the prefixed
form is the general one, and a generic free function (3) is how one
definition covers many types.

Signature match means: the same number of parameters; each parameter
type and the result type identical after substitution, including pointer
depth and checked qualifiers (`ref`, `refmut`, `own`); `int` and `bool`
results are not interchangeable. No conversions are applied: a
requirement is a contract about a signature, and the instantiated body
is compiled against the real function anyway.

**Built-in types and method requirements.** They cannot satisfy one
until the method sugar accepts them (P5, P13). Unit 4 of the plan
extends the sugar: `x.name(...)` on a receiver of a built-in type
resolves `<prefix>_name` with the receiver passed by address like every
other method call, where the prefix is the type's name for `int`,
`char`, `bool`, `float`, `float64`, `uint`, sized integers and plain
enums, `str` for `char*` (the prefix `lib/str.w` already uses) and
`string` for `string`. With that, `int area(T* self)` is satisfied for
`int` by `int int_area(int* self)`. Field access keeps precedence over
methods, so no existing program changes meaning: these receivers have no
fields, and the form is an error today.

**What is not a requirement in the first version** (each is used by a
generic in the tree, which therefore stays unbounded):

- fields: `ndx_sum[A, T]` reads `a.data` of its `A` (`lib/ndarray.w`);
- conversion from a literal: the same function starts from
  `T total = 0.0`;
- indexing: `frame_header_end[T]` indexes its `T bytes`
  (`lib/framing_scan.w`);
- casts: `event_loop_compact[T]` casts its elements to `event_entry*`
  (`lib/event_loop.w`);
- functions with no receiver (`T make()`), which need a type-qualified
  call form (`T.make()`), see unit 9.

## What is checked where

### At an instantiation

When a bounded generic is instantiated, explicitly or by inference, each
bound is checked for its type argument before the instantiation is
queued. The primary location is the **use**; the notes point at the
requirement and at the bound.

```
error: type 'point' does not satisfy 'ordered': no 'bool operator<(point a, point b)'
  --> app.w:19:25
   |
19 | 	point q = largest[point](ps)
   | 	                        ^
   = note: lib/order.w:2:2: 'ordered' requires 'bool operator<(T a, T b)'
   = note: lib/algo.w:7:13: required by 'T: ordered' of generic 'largest'
```

The other forms of the first line, all with the same two notes:

| Case | Message |
|---|---|
| no method | `type 'blob' does not satisfy 'shape': no function 'blob_area' for 'int area(blob* self)'` |
| wrong signature | `type 'blob' does not satisfy 'shape': 'blob_area' is 'int blob_area(blob* self, int scale)', required 'int area(blob* self)'` (plus a note at the function) |
| private function | `type 'geo.rect' does not satisfy 'shape': 'rect_area' is private to namespace 'geo'` |
| built-in without the operator | `type 'float' does not satisfy 'modular': no built-in '%' on 'float'` |
| text ordering | `type 'char*' does not satisfy 'ordered': '<' on 'char*' compares addresses, not text; wrap the text in a struct with operator<, or use a comparator` |
| built-in, method requirement | `type 'int' does not satisfy 'shape': no function 'int_area' for 'int area(int* self)'` |
| a bounded generic struct | the same first line, with `required by 'T: ordered' of generic struct 'heap'` in the note |

A type that fails several requirements gets one error that lists the
first, and `(and N more requirements)` when there are more; `w check
--json` carries all of them in the record's `related` array, so a tool
can generate every missing prototype in one pass.

After a successful check the body is compiled for the concrete type as
today. Errors that can still come from an instantiated body are those
that do not depend on a bound: storage limits of a type argument (a
struct value where a container needs a word-sized element), `--safe`
contracts of the concrete type, and anything in an unbounded parameter.
They keep today's form (primary location in the body, `in instantiation`
note).

### At the definition

A generic with at least one bounded parameter is checked **once, at its
definition, independent of any instantiation**: its body may use a value
of a bounded parameter type only in ways the bounds provide.

Allowed on a value whose type is a bounded parameter `T`:

- declaring, assigning, copying, passing and returning it; `sizeof(T)`;
  `&x` and `*p`; storing it in a field, a slice or a container of `T`;
  `new T` (zeroed);
- the operators of its operator requirements, and the operators W
  derives from them;
- the methods of its method requirements;
- passing it to another generic: to a bounded parameter when `T`'s
  bounds include that parameter's bounds, to an unbounded parameter
  always.

Everything else is an error at the definition, at the offending token,
with a note at the bound:

```
error: 'T' is bounded by 'ordered', which does not provide '+'
  --> lib/algo.w:11:19
   |
11 | 		total = total + xs[i]
   | 		              ^
   = note: lib/algo.w:7:13: 'T: ordered' is declared here; add a requirement to 'ordered' or another bound to 'T'
```

| Use of a bounded `T` value | Message |
|---|---|
| operator not provided | `'T' is bounded by 'ordered', which does not provide '+'` |
| method not provided | `'T' is bounded by 'ordered', which does not provide a method 'area'` |
| field access | `'T' is a bounded type parameter: it has no field 'x'` |
| cast, literal conversion, `T(...)` construction | `'T' is a bounded type parameter: 'cast' needs a concrete type` (and `a literal` / `construction`) |
| passing to a bounded generic | `'T' does not satisfy 'hashable' required by 'K' of generic 'lookup'; add 'hashable' to the bound of 'T'` |

Header errors, also at the definition:

| Case | Message |
|---|---|
| unknown name in a bound | `unknown interface 'orderd'` (with the usual did-you-mean) |
| a bound that is not an interface | `'point' is not an interface` |
| a body line that is not a prototype | `an interface body holds function prototypes (found 'int x')` |
| requirement without the parameter | `requirement 'int count()' does not mention 'T'` |
| method requirement by value | `a method requirement takes 'T*' first: 'int area(T self)' (method calls pass the receiver's address)` |
| derived operator | `operator '>' is derived from operator '<'; require 'bool operator<' instead` |
| duplicate requirement | `interface 'shape' already requires 'area'` |

The guarantee the two checks give together: **if a bounded generic's
definition is accepted and a type argument satisfies its bounds, the
instantiation produces no "missing operator" or "missing method"
error**, so a caller never has to read the body. It does not make
instantiation errors impossible (see the list above), and it says
nothing about unbounded parameters.

The definition check also replaces the `[int]` probe of `w check` for
bounded generics, which removes false errors of the P3 kind: the library
writes `[T: shape]` and is checked against `shape`, not against `int`.

## Interactions

**Inference.** Bounds take no part in inferring type arguments.
Inference binds each parameter from the argument types as today
(`generic_call_infer_expr`); the bounds are then checked on the bound
types, with the instantiation diagnostics above. An untyped literal
still binds `int`; a bound never selects a type and never resolves a
conflict. Today's limits are unchanged and are worth knowing when
writing bounded signatures: `largest(xs)` cannot infer `T` through a
`list[T]` parameter (`cannot infer type argument 'T'`, P8), so the
examples in this document instantiate explicitly.

**Namespaces and privacy** ([namespaces.md](namespaces.md)).

- An interface is a declaration like a struct: it can be a namespace
  member (`geo.shape`), `private`, and, in a `module private` file,
  exported or not. A bound names it by the ordinary rules (qualified,
  through `using`, or unqualified inside its namespace).
- A generic may not be more visible than its bounds: `exported generic
  'f' is bounded by 'detail', which is private to module 'm'`.
- Satisfying functions are found as the body will find them. A generic's
  body is compiled outside every namespace, so it finds a namespaced
  type's method by the type's qualified name (P11 prints 6 for
  `area_of[geo.rect]`), and it cannot call a private one: P11's
  `secret_of[geo.rect]` is `'rect_secret' is private to namespace
  'geo'`. A private function therefore does not satisfy a requirement,
  and the bound check reports that at the use instead of in the body.
  The same holds for an unexported method of an exported struct of a
  `module private` file.
- Operator definitions are always global (`private` is rejected on them
  and they stay global in a `module private` file), so an operator
  requirement cannot be hidden.
- When generics become namespace members (stage 3 of the namespaces
  plan), both checks use the generic's declaring namespace, as its body
  will.

**Sum types** ([sum_types.md](sum_types.md)).

- A sum type satisfies requirements like a struct: methods through
  `<enum>_name(enum* self)` (P10 prints 12 and 24 for `s.area()` and
  `double_area[shape](&s)`) and operators through user definitions
  (P12: `smaller[shape]` with `bool operator<(shape a, shape b)`).
- Generic sum types take bounds in the same brackets
  (`enum option[T: equatable]:`); the bound is checked when the instance
  is created, like a generic struct's.
- A generic type does not satisfy an interface "when its argument does":
  `option[T]` is ordered only if someone defines `operator<` for each
  instance, because operator definitions cannot be generic (P15:
  `bool operator<[T](pair[T] x, pair[T] y)` is `'(' expected, found
  '['`). Generic operator definitions are unit 9.
- A sum type and an interface answer different questions. A sum type is
  a closed set of alternatives, checked by `match` for exhaustiveness.
  An interface is an open set: any type that has the functions. The
  dynamic form below is the open counterpart of a sum type, and it has
  no `match`.

**`--safe` pointer contracts** ([safe_mode.md](safe_mode.md)).

- Requirement prototypes carry checked qualifiers, and satisfaction
  compares them exactly: `int area(ref T* self)` is not satisfied by a
  function that takes `own T*` (it would consume the receiver the body
  only borrowed) nor by one that takes a raw `T*` in checked code.
  Lifetime groups are matched positionally, as for function pointer
  types (`fn[a, b](ref[a, b] X) -> ref[a, b] X`).
- A checked generic already calls methods on a borrowed parameter: P16
  (`int twice[T](ref T* x)` calling `x.area()`) compiles and runs under
  `--safe`. A method requirement adds nothing the checker does not
  already do per instantiation.
- Operator requirements are unusable in checked code until checked code
  can call user operators at all: P17, a plain `a < b` on two struct
  values, is `safe: unsupported expression operation` under `--safe`.
  That is a prerequisite unit (7), not part of bounds.
- The definition check runs in the mode the file is compiled in. In
  checked code the witness type (below) is a record with no
  pointer-bearing fields, so a body that copies a `T` is accepted only
  if every instantiation's copy would be; a bound that admits owning
  types needs the checker's existing per-instantiation move analysis and
  stays per instantiation.

## Unbounded generics

Nothing changes for a generic without bounds: no definition check, the
body is compiled per instantiation, errors carry the `in instantiation`
note, and `w check` keeps its `[int]` probe. Bounded and unbounded
generics call each other freely (a bounded body may pass a `T` to an
unbounded parameter; the reverse is checked at instantiation like any
type argument). Every generic in the tree keeps compiling.

Migration is opt-in, with a lint to drive it
([lint.md](lint.md)): `w check --lint` gains `unbounded-generic`, which
reports, for a generic with an unbounded parameter, the operations its
body applies to values of that parameter:

```
warning: 'T' of generic 'heap_less' is unbounded but its body uses 'cast' and '<' on it
  --> structures/heap.w:77:15
   = help: '<' is provided by 'ordered'; 'cast' has no interface (the parameter must stay unbounded, or the body must change)
```

It is produced by the definition check's own machinery, run with an
empty bound and with its errors collected instead of reported, so it
costs no second implementation. The help line names an interface from
`lib/interfaces.w` when one provides the operation.

`lib/interfaces.w` holds the handful of interfaces everything shares:
`ordered` (`<`), `equatable` (`==`), `additive` (`+`, `-`), `numeric`
(`+ - * /`), `hashable` (`int hash(T* self)`). It is an ordinary
library, not auto-imported: the auto-imported runtime and everything
else in `w.w`'s import graph is compiled by the pinned seed, so
`__w_list_after[T]` and the compiler's own sources can adopt bounds only
after a `SEEDS` bump that contains units 1 to 3.

## Implementation plan

Against the re-parse design of `grammar/generic.w`. Each unit is one
change with its own tests and leaves the tree working.

1. **Interface declarations.** `interface_declaration()` in a new
   `grammar/interface.w`, called from `program_declaration` next to
   `namespace_declaration`: registers the name (through
   `ns_qualify_token`, so namespaces, `private` and `export` apply), the
   parameter name, and one record per requirement holding its kind
   (operator or method), name, file, byte offset and line. A requirement
   is stored as a **source span**, like a generic definition, and is
   never compiled. Header errors of the table above. `w.pg`
   (`interface_decl`, contextual `KW_INTERFACE` in `name_token`),
   `wfmt`, `w symbols` (kind `interface`, with the requirement texts),
   the REPL (an interface entry persists like a generic definition).
2. **Bounds in headers.** `generic_parse_param_names` accepts
   `: name (+ name)*` and stores the bound names with the parameter in
   the definition record (`generic_def_add`). Function, struct and sum
   type headers share that function. Bound names are resolved lazily, at
   the first instantiation or at the end-of-file drain, because an
   interface may be declared after the generic that uses it. `w.pg`'s
   `generic_opt`.
3. **The instantiation check.** One function,
   `interface_check(def, param, type)`, called where a type argument
   becomes final: `generic_inst_intern` for functions (explicit and
   inferred calls both reach it), `generic_instantiate_struct` for
   structs and sum types, `generic_resolve_forward` for forward calls,
   and the struct-sort path of `grammar/list_builtin.w` once the runtime
   is bounded. For each requirement it re-parses the prototype span
   under a substitution `T -> type` (`generic_subst_make`,
   `generic_reparse_start`: a header re-parse emits no code, the same
   property `generic_inst_signature` relies on), which yields the
   concrete signature, then resolves it: operators through
   `operator_resolve` or the built-in table, methods through the method
   lookup of `grammar/postfix_expr.w` factored into a function that
   returns the callee without emitting a call. Results are cached per
   (interface, type). Diagnostics use the instantiation's recorded use
   site (`use_file`, `use_line`, `use_column`) as the primary location
   and `diag_ambient_note`s for the requirement and the bound. This unit
   alone delivers the caller-facing half: errors at the use, naming the
   missing function.
4. **Methods on built-in receivers**, as specified above, in both front
   ends. Independent of 1 to 3 and useful without them.
5. **The definition check.** For each bounded generic, once: synthesize
   a **witness type** per bounded parameter, an opaque record named
   after the parameter (`largest.T`), and declare prototype symbols for
   its requirements (`op$<$largest.T$largest.T`, `largest.T_area`), so
   that the ordinary expression rules accept exactly the provided
   operations and reject the rest with the existing errors (`'+' on
   struct values needs ...`, `struct method ... not found`, `member ...
   on non-struct type`), which the check rewords to the messages above
   by marking the witness in the type table. The body is compiled
   through `generic_instantiate_function` with the witness as its type
   argument and its output discarded: the image, symbol table, type
   table and generic registry are restored to a checkpoint taken before
   it, which is the mechanism the REPL already uses to discard a failed
   entry (`repl_state_capture` / `repl_state_restore`, `repl/core.w`),
   lifted into `compiler/`. Under `w check` nothing is written, so only
   the tables are restored. This unit replaces the `[int]` probe for
   bounded generics in `generic_check_instantiate_all`. Its compile-time
   cost (one extra parse of each bounded generic's body per compile) is
   measured against `tools/wbench_budgets.txt` before it is made
   unconditional; the fallback is to run it under `w check` and
   `--strict` only.
6. **Adoption.** `lib/interfaces.w`; the `unbounded-generic` lint;
   bounds on the generics outside the seed graph that the lint shows can
   take one (`mem_eq[T: equatable]`; `structures/heap.w`'s default
   ordering through `ordered` instead of a cast to `int`, which is a
   behaviour change for `heap[char*]` and is decided with that change).
7. **Checked code.** User operator calls on struct values under
   `--safe`; qualifier matching in `interface_check`; the definition
   check in checked mode.
8. **Dynamic dispatch**, below.
9. **Later, each on its own.** Requirements without a receiver and the
   `T.make()` call form; generic operator definitions, which give
   conditional satisfaction (`option[T]` ordered when `T` is);
   interfaces over several types; an interface that includes another
   (`interface sortable[T]: ordered[T]` lines); field and indexing
   requirements, if the tree's unbounded generics turn out to need them
   more than they need to stay unbounded.

Units 1 to 3 are the minimum that is useful on its own. Unit 5 is the
largest and the only one that needs new compiler infrastructure (the
checkpoint outside the REPL).

## Implementation status

| Unit | State |
|---|---|
| 1. Interface declarations | Implemented (`grammar/interface.w`) |
| 2. Bounds in headers | Implemented (`generic_parse_bounds` in `grammar/generic.w`, `interface_resolve_bounds` in `grammar/interface.w`) |
| 3. The instantiation check | Implemented (`interface_check_bound` in `grammar/interface.w`), without lookup rule 3 (a generic free function), see below |
| 4. Methods on built-in receivers | Not implemented |
| 5. The definition check | Implemented (`interface_definition_check_all` and the `witness_` hooks in `grammar/interface.w`) for functions whose every parameter is bounded; runs under `w check` and in compiles that drop unreached functions, see below |
| 6. Adoption | Partly: `lib/interfaces.w` and the one bound the tree's generics can take today (`ndx_sum`); the `unbounded-generic` lint and the `structures/heap.w` change are not done, see below |
| 7 to 9 | Not implemented |

### Unit 1: interface declarations

`interface NAME[T]:` is parsed by `interface_declaration()`
(`grammar/interface.w`), called from `program_declaration` and from the
REPL's declaration dispatch. An interface is a record of the generics
registry of kind 2 (so the registry's re-parse machinery and the REPL's
rollback cover it) plus one `interface_requirement` per body line: kind,
name or operator, source span and the prototype's text. Nothing is
compiled and no symbol or type is declared. The body is parsed once,
with the parameter bound to a placeholder type, to report what is wrong
with it where it is written.

- The word is contextual by the rule `namespace` uses: `interface`
  followed by a space at the start of a declaration, when no type or
  symbol has that name. Fields, parameters, locals and functions named
  `interface` are unaffected (`lib/dbus.w`, `tests/interface_test.w`).
- A body may be empty, may hold `pass`, and a prototype may end in `;`.
- `w symbols --json` reports kind `interface`, type `NAME[T]`, a
  `requirements` array with the prototypes as written, and `private_to`
  for a private or unexported one. The human form adds one
  `requirement NAME.method: prototype` line each.
- `w defhash` records kind `interface`.
- `tests/parser_generator/w.pg` has `interface_decl`; `wfmt` formats
  prototypes like any other and leaves a body line that is no prototype
  as written.

Decided differently from the design, or left open by it:

- **An operator requirement takes two parameters of type `T`.** The
  design shows only that shape; `T operator*(T a, int k)` is rejected
  (W0456) rather than left undefined, because the built-in table below
  is specified for two values of one type.
- **The requirement's text is the source line with whitespace runs
  collapsed**, not a rendering of the parsed types, so a diagnostic
  quotes what was written.
- **`interface NAME:` with no parameter and `interface NAME[A, B]:`**
  share one message (W0455).

| Diagnostic | Code | Fixture |
|---|---|---|
| `an interface body holds function prototypes (found 'int x')` | W0450 | `interface_body_error_fixture.w` and the other `interface_body_*` fixtures |
| `an interface body starts on a new, indented line` | W0450 | `interface_body_same_line_error_fixture.w` |
| `requirement 'int count()' does not mention 'T'` | W0451 | `interface_mention_error_fixture.w` |
| `a method requirement takes 'T*' first: 'int area(T self)' (method calls pass the receiver's address)` | W0452 | `interface_receiver_error_fixture.w`, `interface_receiver_second_error_fixture.w` |
| `operator '>' is derived from operator '<'; require 'bool operator<' instead` | W0453 | `interface_derived_error_fixture.w`, `interface_derived_equality_error_fixture.w` |
| `interface 'shape' already requires 'area'` | W0454 | `interface_duplicate_error_fixture.w`, `interface_duplicate_operator_error_fixture.w` |
| `interface 'shape' redefined` (note: the first declaration) | W0455 | `interface_redefined_error_fixture.w` |
| `interface name expected after 'interface'` | W0455 | `interface_name_error_fixture.w` |
| `interface 'converts' takes exactly one type parameter: 'interface NAME[T]:'` | W0455 | `interface_parameters_error_fixture.w`, `interface_no_parameter_error_fixture.w` |
| `an operator requirement takes two parameters of type 'T': 'T operator*(T a, int k)'` | W0456 | `interface_operator_operands_error_fixture.w`, `interface_operator_arity_error_fixture.w` |
| `operator '&' cannot be overloaded`, `operator '<' must return bool` (the operator definition's own messages) | W0123, W0442 | `interface_operator_token_error_fixture.w`, `interface_operator_result_error_fixture.w` |

Tests: `interface_test` (x86, x64, `--streaming`, `--ast-required`,
`symbols`, `check`), `interface_error_test` (the fixtures),
`interface_codes_test` (the codes, both front ends),
`repl_interface_test`.

### Unit 2: bounds in headers

`generic_parse_param_names` (shared by function, struct and sum type
headers) accepts `: name (+ name)*` after a parameter name and records
one `generic_bound_record` per name on the definition: the parameter's
index, the name as written, its position, and the scope the header was
in (the namespace of a `module private` file and the `using` namespaces
in effect, the only scopes a generic's header can have while generics
cannot be namespace members). Every re-parse of a header skips its
parameter list token by token, so the instantiation paths needed no
change.

Names are resolved by `interface_resolve_bounds`, at the start of each
drain (`generic_finish_instantiations`), for every definition whether or
not anything instantiates it: an interface may be declared after the
generic, or in a file imported later. The REPL drains per entry, so
there a bound's interface is declared by the end of the entry that names
it. Lookup order is the declaration order of
`compiler/namespace.w`: the header's own namespace, each `using`
namespace (two that declare the name are `ambiguous name`), then the
name as written, which covers a qualified spelling of a namespace
declared before or after the header.

An error is reported at the bound, in the file that holds the header,
with the source excerpt (`interface_site_enter` opens the file for it).

Decided differently from the design, or left open by it:

- **Resolution happens at the drain only**, not "at the first
  instantiation": the instantiation check of unit 3 runs at the drain
  too (see there), so nothing needs a bound earlier.
- **A bound on an interface's own parameter is rejected** (W0455):
  `interface sortable[T: ordered]:` would be the "interface that
  includes another" of unit 9.
- **A private interface cannot bound a generic.** A generic's name is
  global, so the rule "a generic may not be more visible than its
  bounds" also covers a `private` member of a namespace block, with the
  privacy message every other use of the name gets (W0444). The
  `module private` case has the design's own message (W0540).
- **The same interface twice in one bound is an error** (W0541), as a
  duplicate requirement is.

| Diagnostic | Code | Fixture |
|---|---|---|
| `unknown interface 'orderd'` (help: `did you mean 'ordered'?`) | W0458 | `bounded_generic_unknown_error_fixture.w`, `bounded_generic_unknown_struct_error_fixture.w`, `bounded_generic_unknown_enum_error_fixture.w` |
| `'point' is not an interface` | W0459 | `bounded_generic_not_interface_error_fixture.w`, `bounded_generic_not_interface_generic_error_fixture.w` |
| `exported generic 'bm_once' is bounded by 'bm_detail', which is private to module 'tests.bounded_generic_module'` | W0540 | `bounded_generic_module_error_fixture.w` |
| `the bound of 'T' repeats 'ordered'` | W0541 | `bounded_generic_repeat_error_fixture.w` |
| `the bound of 'T' needs an interface name, found ']'`, `the bound of 'T' needs a name after 'geo.'` | W0541 | `interface_codes_test` (the parser-generator grammar, which parses every tracked file, has no rule for a bound without a name) |
| `interface 'sortable' takes an unbounded type parameter: 'interface NAME[T]:'` | W0455 | `bounded_generic_interface_parameter_error_fixture.w` |
| `'hidden' is private to namespace 'geo'` (the existing message) | W0444 | `bounded_generic_private_error_fixture.w`, `bounded_generic_private_using_error_fixture.w`, `bounded_generic_private_later_error_fixture.w` |
| `ambiguous name 'shape': declared in namespaces 'a' and 'b' (qualify it)` (the existing message) | none | `bounded_generic_ambiguous_error_fixture.w` |

`tests/parser_generator/w.pg` has `generic_params_opt` for definition
headers (`generic_opt` stays the instantiation form); `wfmt` spaces a
bound as `[K: hashable + equatable, V]` with no change of its own.
`w symbols` does not list generic definitions, so it has nothing to
show for a bound.

Tests: `bounded_generic_test` (x86, x64, `--streaming`,
`--ast-required`, `check`), the `bounded_generic_*` fixtures of
`interface_error_test`, `interface_codes_test`, `repl_interface_test`.

### Unit 3: the instantiation check

`interface_check_bound(def, bound, type, use site)` checks one bound for
one type argument. For each requirement of the interface it re-parses
the prototype span with the interface's parameter bound to the type
(`interface_requirement_signature`, in the scope the interface was
declared in), which gives the concrete signature, and resolves it:

- an operator requirement on a struct, union or sum type value through
  `operator_resolve` (probing), comparing the definition's result type;
- an operator requirement on any other type through the built-in table
  (`interface_builtin_operator`), which is the table of "How a type
  satisfies a requirement" with one row added (below);
- a method requirement through `interface_method_callee`, the lookup of
  the method sugar's struct branch (`TYPE_name`, then an unprefixed
  `name` whose first parameter is `TYPE*`), then privacy
  (`ns_private_owner` from outside every namespace, as the body is
  compiled) and an exact signature comparison
  (`interface_signature_matches`).

Satisfied (interface, type) pairs are cached until a REPL rollback.

The check runs **at the drain**, not where the type argument becomes
final: `generic_finish_instantiations` calls
`interface_check_instantiation` before it compiles an instantiation's
body, and `interface_check_struct_instances` for the struct and sum
type instances created since the last call
(`generic_struct_instance_note` records their use sites). A failure is
a `type_error` at the recorded use site (file, line, column and token,
with the source excerpt), so one compile reports every type that fails,
and the body is not compiled for it. Forward calls record their call's
column for this (`generic_forward_record.call_column`; before, the
`in instantiation` note of a forward call pointed at the end of the
file).

`w check`'s `[int]` probe (`generic_check_instantiate_all`) asks
`interface_arguments_satisfy` first and leaves a bounded generic alone
when `int` does not satisfy its bounds, which removes the false errors
of probe P3. Unit 5 replaces the probe for bounded generics.

Decided differently from the design, or left open by it:

- **The check is deferred to the drain.** The design calls it "before
  the instantiation is queued". A generic's body may call a function
  defined after the call that instantiates it (bodies compile at the
  drain), so a satisfying method defined later in the file, or in a file
  imported later, has to count; checking at the use would reject
  programs the body compiles. The error still has the use as its primary
  location.
- **Lookup rule 3 (a generic free function `name[U]`) is not
  implemented.** The rule of this section is that the check resolves a
  requirement as the body will, and the method sugar does not resolve
  `x.name()` to a generic function today (`ufcs_callee` looks the name
  up in the symbol table, where a generic has no entry). Accepting it in
  the check alone would pass types whose instantiated body then fails.
  The next step is the sugar itself: `x.name(...)` on a struct receiver
  falling back to a generic `name` with inference on the receiver, in
  both front ends; the check then gains the same branch.
- **A pointer type argument does not satisfy a method requirement**
  (`area_of[node*]`): the requirement reads `int area(node** self)` for
  it and the sugar has no such receiver. The message says so (`no method
  call on 'node*' for 'int area(node** self)'`). Instantiate with the
  struct.
- **`var` has a row in the built-in table**: `<`, `==`, `+ - * /`, not
  `%` (`var operands do not support %`). The design's table omits it.
- **Built-in arithmetic and the requirement's result type.** `T
  operator+(T a, T b)` is satisfied by a built-in type when the result
  is the type itself, or both are integers, or both are floats (`char +
  char` is an `int` in W). Anything else is `'operator+' on 'float' is
  'float', required 'int operator+(float a, float b)'`.
- **A built-in type and a method requirement** read `no method call on
  'int' for 'int area(int* self)'` until unit 4 gives built-in receivers
  the sugar; the design's `no function 'int_area' ...` would claim that
  defining `int_area` helps, which it does not yet.
- **The found function is shown without parameter names**
  (`'blob_area' is 'int blob_area(blob*, int)'`): the symbol table keeps
  parameter types only. A note points at its declaration.
- **Several failing requirements**: one error with the first reason and
  `(and N more requirements)`; each other requirement is a related note
  (`'shape' also requires 'char* label(T* self)': no function
  'blob_label' for ...`), in the human output too. `diag_related_max`
  went from 4 to 8 so a record can carry them.
- **A bounded generic reached from an unbounded generic's body** gets
  the `in instantiation 'outer[money]', first requested here` note.
- **The struct-sort path of `grammar/list_builtin.w`** is unchanged: the
  runtime's `__w_list_after[T]` is compiled by the seed and stays
  unbounded.

| Diagnostic | Code | Fixture |
|---|---|---|
| `type 'point' does not satisfy 'ordered': no 'bool operator<(point a, point b)'` | W0542 | `bounded_generic_operator_error_fixture.w`, `bounded_generic_struct_error_fixture.w`, `bounded_generic_enum_error_fixture.w` |
| `type 'blob' does not satisfy 'shape': no function 'blob_area' for 'int area(blob* self)'` | W0543 | `bounded_generic_method_error_fixture.w`, `bounded_generic_unprefixed_error_fixture.w`, `bounded_generic_nested_error_fixture.w`, `bounded_generic_forward_error_fixture.w`, `bounded_generic_forward_streaming_error_fixture.w`, `bounded_generic_several_error_fixture.w`, `bounded_generic_two_error_fixture.w` |
| `type 'int' does not satisfy 'shape': no method call on 'int' for 'int area(int* self)'` | W0543 | `bounded_generic_builtin_method_error_fixture.w`, `bounded_generic_pointer_argument_error_fixture.w` |
| `type 'blob' does not satisfy 'shape': 'blob_area' is 'int blob_area(blob*, int)', required 'int area(blob* self)'` | W0544 | `bounded_generic_signature_error_fixture.w`, `bounded_generic_result_error_fixture.w`, `bounded_generic_operator_result_error_fixture.w`, `bounded_generic_builtin_result_error_fixture.w` |
| `type 'geo.circle' does not satisfy 'shape': 'circle_area' is private to namespace 'geo'` (or `to module 'm'`) | W0545 | `bounded_generic_private_method_error_fixture.w`, `bounded_generic_module_method_error_fixture.w` |
| `type 'float' does not satisfy 'modular': no built-in '%' on 'float'` | W0546 | `bounded_generic_builtin_operator_error_fixture.w`, `bounded_generic_pointer_arithmetic_error_fixture.w`, `bounded_generic_container_error_fixture.w` |
| `type 'char*' does not satisfy 'ordered': '<' on 'char*' compares addresses, not text; wrap the text in a struct with operator<, or use a comparator` | W0547 | `bounded_generic_text_order_error_fixture.w`, `bounded_generic_string_order_error_fixture.w` |

Tests: `bounded_generic_test` ("satisfying a bound"), the fixtures above
in `interface_error_test`, `interface_codes_test` (codes, the related
notes of a record, the `w check` probe), `repl_interface_test`.

### Unit 5: the definition check

The body of a generic function whose every type parameter is bounded is
compiled once with a witness type in place of each parameter
(`largest::T`: an opaque record with one hidden field). For each
requirement of the parameter's bounds a function is declared for the
witness (`op$<$largest::T$largest::T`, `largest::T_area`) and given an
empty body, so the ordinary expression rules accept what the bounds
provide. Everything else is refused by hooks at the places a record
value would otherwise be rejected under another message, or let through:
all of them sit behind one global (`witness_active`,
`grammar/type_check.w`), which is 0 outside a witness compile.

| Message | Code | Fixtures |
|---|---|---|
| `'T' is bounded by 'ordered', which does not provide '+'` (any binary or unary operator; `... '<' for 'T*' and 'T'` when the operands are not both of the parameter type) | W0548 | `bounded_definition_operator_error_fixture.w`, `_compare_`, `_unary_`, `_two_bounds_`, `_loop_pointer_` |
| `'T' is bounded by 'ordered', which does not provide a method 'area'` | W0548 | `bounded_definition_method_error_fixture.w` |
| `'T' is a bounded type parameter: it has no field 'x'` | W0549 | `bounded_definition_field_error_fixture.w` |
| `'T' is a bounded type parameter: 'cast' needs a concrete type` (also `a literal`, `a condition`, `indexing`, `a call`, `'*'`) | W0549 | `bounded_definition_cast_error_fixture.w`, `_cast_to_`, `_literal_`, `_condition_`, `_index_`, `_deref_` |
| `'T' is a bounded type parameter: it does not convert to 'int'` / `a value of type 'int' does not convert to it` | W0549 | `bounded_definition_convert_out_error_fixture.w`, `_convert_in_` |
| `'T' does not satisfy 'hashable' required by 'K' of generic 'lookup'; add 'hashable' to the bound of 'T'` (`of generic struct 'framed'`) | W0457 | `bounded_definition_callee_error_fixture.w`, `_callee_struct_` |

Each carries a note at the bound (`'T: ordered' is declared here; add a
requirement to 'ordered' or another bound to 'T'`). `interface_codes_test`
pins every form under both front ends, the position of the record, the
scope of the check and its warnings; `bounded_generic_test` ("the
definition check") runs bodies that pass it and compares the program
built with and without it.

**Where it runs, and what it costs.** The witness instantiation and the
requirement functions are compiled like any other code and nothing calls
them. The check therefore runs where such code never reaches the output:

- under `w check`, on every target, where it replaces the `[int]` probe
  for the generics it covers (and reports the body's warnings when no
  instantiation does);
- in a compile that drops unreached functions
  (`docs/projects/dead_functions.md`): an x86 or x64 Linux executable,
  the default, without `--no-dce`, `-O0` or profiling instrumentation.
  The output is byte-identical with and without the check
  (`bounded_generic_test` compares both word sizes); `--dce-report`
  lists the witness functions among the dropped ones
  (`largest$largest::T`, `op$<$largest::T$largest::T`).

It does not run in other compiles (arm64, Mach-O, PE, wasm, libraries
and objects, `-O0`), in the REPL, or under `--safe` (unit 7).
`--no-definition-check` turns it off everywhere.

Measured with `bin/wv2` on x64 (user + system time, best of 7), check on
against `--no-definition-check`:

| Program | Off | On |
|---|---|---|
| `tests/hello.w`-sized program with 4 bounded generics, each instantiated once | 0.100 s | 0.104 s |
| 40 bounded generics of 26 lines each (8 loops, 24 operator and method calls), each instantiated once, 1,300 lines | 0.163 s | 0.199 s |
| 400 of the same, each instantiated once, 13,000 lines | 1.232 s | 1.989 s |
| 400 of the same, none instantiated | 0.111 s | 0.764 s |
| 400 bounded generics with one-line bodies, none instantiated | 0.103 s | 0.144 s |
| the compiler itself (no bounded generics) | 2.117 s | 2.142 s, within noise |

So the cost is one more compile of each covered generic's body, about
what one more instantiation costs, paid also for a generic nothing
instantiates. `wbench_budget_test` passes; its corpus has no bounded
generics, so it measures the hooks, which cost one load each. On that
basis the check is on wherever it can run without changing the output,
rather than only under `w check` and `--strict`.

**Departures from the plan, and limits.**

- *No checkpoint.* The plan discards the witness compile by restoring a
  checkpoint lifted from the REPL. That restore assumes the REPL's image
  (no relocation records, no line tables, no register state across
  functions), so the unit uses what batch compiles already have instead:
  the function-level dead code pass, and `w check`'s unwritten image.
  The price is that a real compile on a target without that pass does
  not run the check. Lifting the checkpoint, or running the witness
  compile after the image is written, would remove the difference.
- *Functions whose every parameter is bounded.* The plan says "at least
  one bounded parameter". A witness for an unbounded parameter would
  have to accept every use, which a type cannot, so a generic with an
  unbounded parameter keeps the per-instantiation behaviour and the
  `[int]` probe. Generic structs and sum types hold no expressions; the
  bounds their fields pass on are checked when a checked body names
  them.
- *The witness is a record.* Where W treats a record value differently
  from a scalar, the check follows the record rule, which can refuse a
  body that would compile for scalar arguments only: a `for x in xs`
  over a `list[T]` yields `T*` for a record, so `x < low` is refused
  (`... '<' for 'T*' and 'T'`) and `xs[i] < low` is the form that works
  for every type; `a += b` is refused although `a = a + b` is accepted.
  Both bodies already fail for a struct argument without the check.
- *The streaming grammar compiles the witness body.* The hooks live
  there, and the tree front end hands every error to it anyway; the
  three mode flags are saved and restored around the compile.
- *An instantiation with a witness argument is not compiled*
  (`helper[T]` inside `largest[T: ordered]`): its bounds are checked
  against the bounds of `T` by name, and the callee's own definition
  check reads its body. An unbounded callee is accepted and not read.
  The bounds must include the callee's interface itself; an interface
  that requires a superset does not count (unit 9, interfaces that
  include others).
- *Positions.* An operator error is reported at the operand after the
  operator (or inside that operand when it holds an operator of its
  own), a comparison at its operator, a literal at the literal, a
  conversion or a condition at the token after the expression, like the
  errors they replace.
- *Other errors name the witness.* A use the hooks do not cover and the
  record rules already refuse (`println(x)`, `x in xs`) is reported
  under its existing message, where the type reads `'largest::T'`.
- *`T(...)`* is `Cannot find symbol: 'T'`, as it is for an unbounded
  parameter: construction through a type parameter does not exist.

### Unit 6: adoption

`lib/interfaces.w` declares `ordered` (`<`), `equatable` (`==`),
`additive` (`+`, `-`), `numeric` (`+ - * /`) and `hashable`
(`int hash(T* self)`). It is an ordinary library (`import
lib.interfaces`), outside the seed graph. `tests/interfaces_test.w` uses
each as the bound of a fully bounded generic over `int`, `char`,
`float`, `char*` (equatable only) and a struct with operator definitions
and a `_hash` method, under both front ends and both word sizes.

Adopted bounds. The generics outside the seed graph were read for
operations on values of a type parameter. Most are containers that only
move their elements (`structures/deque.w`, `lib/result.w`,
`lib/array.w`, `lib/ptr.w`, `lib/safe_*.w`) or read fields and indexes
of a structural parameter (`graphics/image/png_scan.w`, `jpeg_scan.w`,
`lib/ndarray.w`'s `A`), which no interface can state before unit 9. Two
apply an operator:

- `ndx_sum[A, T]` in `lib/ndarray.w` adds elements: now
  `ndx_sum[A, T: additive]`. Its instantiations (`float`, `float64`)
  satisfy the bound; an element type without `+` and `-` is refused at
  the instantiation instead of inside the body. `A` stays unbounded, so
  the definition check does not cover the function.
- `heap_less[T]` in `structures/heap.w` orders by `cast(int, a) <
  cast(int, b)`. Bounding it is **not done here**; it is a behaviour
  change that needs its own decision. With `T: ordered` and `a < b` in
  place of the cast, a heap of a struct with `operator<` would order by
  that operator (today the cast is accepted and compares whatever word
  it yields),
  and a heap of `float` by value instead of by bit pattern; but
  `heap[char*]`, which today orders by address unless `heap_new_by` is
  given a comparator, would stop compiling, because `char*` is not
  `ordered`, and the bound sits on the type, so it would refuse a
  `heap[char*]` built with a comparator too. Keeping that use needs the
  default ordering split from the struct (`heap_new[T: ordered]` next to
  an unbounded `heap_new_by[T]`, with `heap_less` reached through a
  stored comparison), which changes every caller's instantiation path.

**Not done: the `unbounded-generic` lint.** The plan produces it from
the definition check "with its errors collected instead of reported".
The check as built stops at the first refused use (the hooks raise the
compiler's ordinary fatal error, like the errors they replace), so
collecting the operations of a whole body needs each hook to record the
operation and continue with a result type, which is a second mode at
every hook site rather than a flag. Next step: give `witness_binary`,
`witness_compare`, `witness_method`, `witness_field`,
`witness_concrete` and `witness_conversion` a collecting mode that
returns a type for the expression (the witness itself for an operator,
`int` for a method or field), run it under `w check --lint` with a
witness that has no requirement functions for each unbounded parameter,
and report the collected set as one `unbounded-generic` warning with
the interface from `lib/interfaces.w` that provides each operator.

## Dynamic dispatch (unit 8)

A bounded generic is compiled once per type. The same interface can
also describe a value whose type is chosen at run time: a pair of a
data pointer and a pointer to a table of the interface's functions. It
is specified here so that units 1 to 3 leave room for it; it is not part
of them.

**Spelling.** `any shape` in type position: `any shape s`,
`list[any shape] shapes`, `int total(list[any shape] xs)`. It is a value
type of two words, not a pointer to something, which is why it is not
spelled `shape*`. `any` is a contextual word.

**Which interfaces qualify.** Only an interface whose every requirement
is a method requirement that mentions `T` in the receiver position only.
`ordered` does not: `operator<(T a, T b)` takes two values that would
have to be of the same concrete type, which a table cannot check. The
error is at the type: `interface 'ordered' cannot be used as 'any
ordered': 'operator<' takes two values of 'T'`.

**Layout.**

```
any shape                     table for (square, shape), read-only
+----------------+            +---------------------------+
| data  : void*  |            | size    : int             |  sizeof(square)
| table : void*  | ---------> | destroy : fn(void*)       |  0 when square needs none
+----------------+            | area    : fn(void*) -> int|  square_area
                              | name    : fn(void*)->char*|  square_name
                              +---------------------------+
```

- The value is two words: 16 bytes on x64, 8 on x86. P18 builds this
  layout by hand (`struct shape_ref: void* data; shape_table* table`)
  and prints `sizeof` 16 and 8.
- One table exists per (concrete type, interface) pair that is actually
  converted, emitted as static read-only data with the functions'
  addresses, which file-scope address initializers already support
  ([object_files.md](object_files.md), "Static pointer data"). Slots
  follow the interface's declaration order after the two fixed slots, so
  a slot index is a compile-time constant.
- Conversion is implicit where a `C*` is given and an `any shape` is
  expected (assignment, argument, return), and runs the bound check of
  unit 3 for `C` at that point: the same diagnostics, with the
  conversion as the use.
- A call `s.area()` loads the table, loads the slot and calls through
  it with `data` as the receiver.

**Call cost.** P19 measures the two call shapes the current code
generator produces on x64, with instruction counts from `callgrind`
(deterministic, unlike wall time on a shared machine), 2,000,000 calls
each:

| Call | Instructions, whole run | Per iteration |
|---|---|---|
| direct, as a monomorphized generic makes it (`square_area(&s)`) | 30,128,000 | 15.1 |
| through a table slot (`f = table.area; f(data)`) | 54,128,004 | 27.1 |

So a dynamic call costs about 12 instructions more than a direct one in
today's unoptimized code, most of it the slot load and the indirect call
sequence, plus the loss of inlining for small callees. An `any` value is
the right tool for heterogeneous collections and for cutting code size;
a bounded generic stays the default.

**Ownership under `--safe`.** The pair follows the contracts pointers
already have, applied to the pair as a unit:

- `ref[a] any shape` and `refmut[a] any shape` borrow: the pair is
  copied, the data is not owned, the lifetime group is the data
  pointer's. Requirements that take `ref T*` may be called through a
  `ref`; ones that take `refmut T*` need a `refmut`.
- `own any shape` owns the data: it is moved, not copied, and dropping
  it calls the table's `destroy` slot (when not 0) and frees `size`
  bytes, which is why those two slots are in every table. It is created
  from an `own C*`.
- An unqualified `any shape` in checked code is rejected, as a raw
  pointer is.
- In unchecked code the pair is a plain two-word value and the
  programmer frees the data, as with any `void*`.

## Open questions

- **Text ordering.** This design excludes `char*` and `string` from
  operator `<` requirements. The alternative is to make `<` on two
  `string`s compare contents, matching `==` (a behaviour change to the
  language, in the spirit of the struct comparison change of B5), after
  which `string` satisfies `ordered` honestly and only `char*` stays
  excluded.
- **Definition check always, or only under `w check` and `--strict`.**
  Unit 5 measured it and runs it wherever it does not change the output
  (`w check`, and compiles that drop unreached functions); see "Unit 5"
  above for the numbers and for the targets that are left out.
- **Zero-requirement interfaces** as a way to opt a generic into the
  definition check: kept, because it is free, but a dedicated spelling
  (`[T: any]`) may read better.

## Probes

Run with `bin/wv2` built from the commit that adds this file, x64
unless noted. Sources are abbreviated to the lines that matter; outputs
are verbatim.

**P1. A missing operator is reported in the generic's body.**

```w
struct point:
	int x

T largest[T](list[T] xs):
	T best = xs[0]
	for T x in xs:
		if (x > best): best = x      # line 10
	return best
...
	point q = largest[point](ps)     # line 19
```

```
error: '>' on struct values needs 'bool operator<(point a, point b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
  --> p1.w:10:9
   = note: p1.w:19:25: in instantiation 'largest[point]', first requested here
```

Identical under `--streaming`.

**P2. A missing method, likewise.** `int total_area[T](list[T*] xs)`
calling `x.area()`, instantiated for a `blob` with no `blob_area`:

```
error: struct method 'blob.area' not found; expected function 'blob_area'
  --> p2.w:14:40
   = note: p2.w:24:30: in instantiation 'total_area[blob]', first requested here
```

and `int twice_area[T](T x)` with `x.area()`, instantiated for `int`:
`member 'area' on non-struct type 'int'`, with the same kind of note.

**P3. `w check` on a library whose generic nothing instantiates.** The
file holds only `total_area[T]` from P2. `bin/wv2 check --json p3.w`:

```
{"file": "p3.w", "line": 6, "column": 36, "severity": "error", "message": "member 'area' on non-struct type 'int*'", ..., "code": "W0019", ...}
```

**P4. No overloading.** `int describe(int v)` then
`int describe(point* p)`: `symbol redefined: 'describe'`, with a note at
the first definition.

**P5. No methods on built-in types.** `int int_double(int x)` and
`n.double()` on an `int n`: `member 'double' on non-struct type 'int'`.
`str_size(char* s)` and `s.size()` on a `char*`: `member 'size' on
non-struct type 'char*'`.

**P6. An unprefixed function is a method of its first parameter's
type.** `int describe(point* p)` (returns `p.x + 100`) and
`p.describe()` on a `point p` with `x = 1` prints `101`.

**P7. The receiver is passed by address.** `int point_sum(point p)` and
`p.sum()`: `function 'point_sum' argument 1 type mismatch: expected
'point', got 'point'`, on this commit and on the base commit `8a2564e`.
(The second type should read `point*`: the message names a pointer
argument's type wrongly, and in a program that also declares a sum type
it read `got 'shape$square'`. Reported with this unit.)

**P8. Operators inside generics, and inference through `list[T]`.**
With `T largest[T](list[T] xs)` written with an index loop:
`largest[int]` of `{3, 9, 4}` prints `9`; `largest[float]` of
`{1.5, 0.5}` prints `15` (times ten); `largest[money]` with
`bool operator<(money a, money b)` prints the largest `cents`, `50`, and
`count_equal[money]` with `operator==` prints `1`; `ms.sort()` then
`ms[0].cents` prints `5`. `largest(xs)` without type arguments:
`generic function 'largest': cannot infer type argument 'T'; use
explicit type arguments, e.g. 'largest[int](...)'`.

**P9. Text and `<`.**

```w
list[char*] ss = list[char*]{"zebra", "apple", "mango"}
println(largest[char*](ss))          # mango
println(itoa(c"zebra" < c"apple"))   # 1
println(ss.sorted()[0])              # apple
println(itoa(ss.index(c"apple")))    # 1
string a = "zebra"
string b = "apple"
string c = "apple"
println(itoa(a < b))                 # 1
println(itoa(b < a))                 # 0
println(itoa(b == c))                # 1
char* p = c"apple"
char* q = strclone(p)
println(itoa(p == q))                # 0
```

**P10. Sum types take methods through a pointer receiver.**
`int shape_area(shape* s)` with a `match *s`; `s.area()` on
`shape s = circle(2)` prints `12`, and `double_area[shape](&s)` for
`int double_area[T](T* x)` prints `24`.

**P11. Namespaces and privacy in a generic body.** With
`namespace geo:` holding `struct rect`, `int rect_area(rect* r)` and
`private int rect_secret(rect* r)`, and the global generics
`int area_of[T](T* x)` (calls `x.area()`) and `int secret_of[T](T* x)`
(calls `x.secret()`): `area_of[geo.rect](&r)` prints `6`;
`secret_of[geo.rect](&r)` is

```
error: 'rect_secret' is private to namespace 'geo'
  --> q3.w:18:11
   = note: q3.w:25:33: in instantiation 'secret_of[geo.rect]', first requested here
```

**P12. Operators on sum types.** `bool operator<(shape a, shape b)`
comparing `a.rank()` and `b.rank()`; `smaller[shape](circle(5),
square(2))` for `T smaller[T](T a, T b)` returns the square (prints
`2`).

**P13. Plain enums take no methods.** `int color_weight(color c)` and
`c.weight()`: `member 'weight' on non-struct type 'color'`.

**P14. The candidate spellings are free, except `where`.**

| Source line | Error today |
|---|---|
| `T largest[T: ordered](T a, T b):` | `']' expected, found ':'` |
| `T largest[ordered T](T a, T b):` | `']' expected, found 'T'` |
| `interface ordered[T]:` | `'(' expected after the type parameter list of generic 'ordered'` |
| `T largest[T](T a, T b) where T: ordered:` | `outlives clause names no borrowed parameter or result lifetime` |

**P15. Operator definitions cannot be generic.**
`bool operator<[T](pair[T] x, pair[T] y):` is `'(' expected, found '['`.

**P16. A checked generic calls a method on a borrowed parameter.**

```w
struct square:
	int side

int square_area(ref square* s):
	return s.side * s.side

int twice[T](ref T* x):
	return x.area() * 2

int main():
	square s = square(3)
	ref square* view = &s
	int total = twice[square](view)
	return total - 18
```

`bin/wv2 --safe` compiles it and it exits 0.

**P17. Checked code cannot call a user operator.** `money a`, `money b`
with `bool operator<(money a, money b)` and `if (a < b): return 0`
under `--safe`: `safe: unsupported expression operation` at the `<`.

**P18. A table of functions next to a data pointer, by hand.**

```w
type area_fn = fn(void*) -> int
type name_fn = fn(void*) -> char*

struct shape_table:
	area_fn* area
	name_fn* name

struct shape_ref:
	void* data
	shape_table* table
...
	for shape_ref* r in refs:
		area_fn* f = r.table.area
		name_fn* g = r.table.name
		print(g(r.data))
		print(c" ")
		println(itoa(f(r.data)))
	println(itoa(sizeof(shape_ref)))
```

prints `square 9`, `circle 12`, `16` on x64, and `8` for the size on
x86.

**P19. Call cost.** One program, two loops of 2,000,000 iterations
selected by an argument: `total = total + square_area(&s)` and
`area_fn* f = table.area` followed by `total = total + f(data)`, with
`int square_area(square* s): return s.side + 1`. Default options, x64.
`valgrind --tool=callgrind` reports `Collected : 30128000` for the
direct loop and `Collected : 54128004` for the table loop (both print
`8000000`). With `-O0` the counts are 32,405,940 and 58,405,949.

**P20. What the built-in operators accept.** Each line compiled with no
error or warning unless one is shown:

| Expression | Result |
|---|---|
| `float a = 5.5` ... `a % b` | `error: float operands do not support %` |
| `list[int] a = list[int]{1}`, `b` likewise: `a == b`, `a == a` | `0`, `1` |
| the same lists: `(a < b) + (b < a)` | `1` (address order) |
| `color c = green`, `d = green`: `(c + d) * 10 + (c < d) + (c == d)` | `21` |
| `bool a = true`, `b = true`: `a + b` | `2` |
| `int* c = a + b` for two `int*` | compiles |
| `char* c = a + b` for two `char*` | compiles |
| `string c = a + b`, then `println(c)` | compiles; `fatal signal: SIGSEGV` in `__w_print_str` |
| `binop* f = add`, `g = add`: `f == g` | `1` |
