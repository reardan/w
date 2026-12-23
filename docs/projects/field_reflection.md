# Field reflection in place of derives

Status: design with a prototype, December 2026. Nothing here is in the
compiler. This is unit S3 of
[rattle_gap_plan.md](rattle_gap_plan.md): a document the maintainer can
say yes or no to, and a prototype that tests the riskiest part.
Prototype: `tools/wreflect.w` (a source-to-source expander),
`tests/field_reflection/derive.w.txt` (seven generic functions written in
the proposed syntax), `tests/field_reflection/shapes.w` (two structs and
the hand-written functions the derived ones are checked against), target
`field_reflection_test` (in `tests`).

## Summary

The proposal is one construct, usable in any function body and useful in
generic ones:

```w
int equals[T](T* a, T* b):
	if (is_struct(T)):
		for f in fields(T):
			if (equals[f.type](&field(a, f), &field(b, f)) == 0): return 0
		return 1
	else:
		return *a == *b
```

`for f in fields(T):` compiles its body once per field of `T`, in
declaration order, when the enclosing generic is instantiated. Inside the
body `f.name` is the field's name as a string constant, `f.type` is its
type, and `field(value, f)` is `value.<that field>`. An `if` whose
condition is built only from questions about types is decided at the same
moment, and the arm not taken is not compiled.

What the document finds:

- The surface needs **no change to the second grammar**. Every line of the
  proposal already parses with `tests/parser_generator/w.pg`, so `bin/wfmt`
  formats it today (the prototype's first test step is `bin/wfmt --check`
  on the template), and `tools/wlsp.w` has no parser of its own.
- The implementation is **a re-parse of the loop body per field**, the
  mechanism `grammar/generic.w` already uses per instantiation and
  `grammar/inline_call.w` already uses per inlined call. No tree, no IR and
  no new back-end code are involved.
- The derived functions are **as good as hand-written ones** when the body
  is written the way a person writes it: `equals_flat[fr_point]` compiles
  to the same 22 instructions as the hand-written `fr_point_equals`.
- `grammar/json_builtin.w` **can be retired, but not for free**. A derived
  codec is about 15% faster and handles fixed arrays, which the builtin
  rejects, but costs about three times the bytes per struct, and
  `from_json(T, v)` would need its 61 call sites rewritten or kept as
  sugar. The recommendation is to build the construct, ship a library
  codec next to the builtin, and decide the retirement from use.
- The boilerplate this removes from today's tree is **smaller than the
  plan assumed** for equality and ordering (about 75 functions, of which
  roughly a third are plain field-by-field), and larger for printing and
  JSON (1,215 `json_object_set` calls, and `print(struct)` is a compile
  error today).

The decisions asked of the maintainer are listed under
[Open questions](#open-questions), each with a recommendation.

## Why

W has no way to write a function once for "every field of this struct".
There are three ways the tree gets by today, and each has a cost.

**By hand.** A scan of the tracked `.w` files for functions whose
signature has the shape of a per-struct helper (two parameters of the
same struct type and a name ending in `equal`, `eq`, `same`, `compare`,
`cmp`; one struct parameter and a name ending in `hash`, `print`, `dump`,
`to_string`, `clone`, `copy`) finds:

| Shape | Functions | Body lines |
| --- | --- | --- |
| equality (`ui_date_equal`, `net_address_equal`, `uuid_equal`, ...) | 46 | 272 |
| ordering (`date_compare`, `index_entry_compare`, `ip_address_compare`, ...) | 29 | 187 |
| copy or clone (`csv_dialect_copy`, `net_address_copy`, ...) | 27 | 200 |
| print, dump, to_string | 12 | 112 |
| hash | 2 | 11 |

Not all of these are derivable. Of nine read in full, three are plain
field-by-field (`ui_date_equal` in `graphics/ui/widgets/calendar.w`,
`date_compare` in `libs/standard/time/datetime.w`, `csv_dialect_copy` in
`libs/standard/formats/csv.w`), and the others encode a rule a derive
could not know: `net_address_equal` compares different fields per
address family, `mm_serialize_style_equal` compares only the fields a
mask selects, `pack_plan_compare` orders by two of the struct's fields
and one of them descending. So the honest estimate for equality and
ordering is 25 to 40 functions, not 75. The larger body of per-field code
is serialisation: the tree has 1,215 `json_object_set` calls, 150 of them
of the exact form `json_object_set(o, c"key", json_x(v.member))`, and 85
where the key repeats the member's name
(`libs/extras/grammars/antlr_to_pg/recursion_diagnostics.w` has 22,
`lib/vmm/scheduler.w` 15).

**By a compiler special case.** `to_json(x)` and `from_json(T, v)` are
built into the compiler (`grammar/json_builtin.w`, 335 lines, with a
63-line mirror in `grammar/ast_expression.w` and its lowering in
`code_generator/expression_ast.w`). It walks the type table at the first
use of a struct and emits a descriptor blob; a run-time interpreter
(`structures/json_codec.w`, 337 lines, 5,901 bytes of x64 code) walks the
descriptor. `grammar/protobuf_builtin.w` (592 lines) does the same for
`message` types. `print(x)` (`grammar/print_builtin.w`, 573 lines)
dispatches on the static type and rejects structs. Each of these is a
piece of the compiler that knows one output format. The JSON one cannot
do fixed arrays, sets, pointers, unions, non-string map keys or recursive
structs, cannot rename or skip a field, and a user cannot add a second
format (CSV, a log line, a hash) without writing another builtin. 132
call sites use it (71 `to_json`, 61 `from_json`).

**By a generator run as a build step.** `tools/proto_to_w.w` turns a
`.proto` file into W `message` declarations and `tools/orm_gen.w` turns a
`.orm` schema into structs, descriptor builders and accessor functions
(`tests/orm/generated/library_orm.w`, 160 lines from a 24-line schema).
These exist because the source of truth is not W, or because the output
declares new names (`Author_f_name()`, `Author_books(row)`). Reflection
replaces neither: it reads a struct, it does not read a schema file and
it does not declare anything. It would shorten the descriptor builders
(the name, offset and kind of each field come from the struct), but only
once fields can carry options such as `max_length=200`, which is the
field-attribute question below.

Other places that walk fields, for orientation: `symbols --json --layout`
(`compiler/compiler.w`, the `fields` array the prototype reads), the
debugger's inspector (`debugger/inspect.w`, which builds a JSON tree of a
value's fields from the type table), the REPL's echo of a struct value
(`repl_echo_json` in `repl/core.w`: the JSON codec's rendering, or
the address in hex when the codec rejects a field), DWARF emission
(`code_generator/dwarf_info.w`), the checked-cleanup pass
(`grammar/safe_cleanup.w`) and the hash and list builtins. All of them run
inside the compiler over `type_num_args`, `type_get_field_name_at`,
`type_get_field_type_at` and `type_get_field_offset_at`
(`compiler/type_table.w`). Reflection exposes those four calls to W code.

## Options considered

1. **Declarative macros and derives** (Rust's `macro_rules!` and
   `#[derive]`). Rejected in the plan ("Why not macros for S3"): a macro
   system needs its own grammar in `w.pg`, formatting rules in `wfmt`, a
   story for diagnostics inside expansions, and fixtures for all of it.
2. **More builtins.** Add `equals`, `hash` and `print` for structs the
   way `to_json` was added. Each is 300 to 600 lines of compiler for one
   fixed behaviour, in both front ends, compiled by the seed. It does not
   let a library add a format, and the JSON builtin's list of rejected
   field types shows how such code ages.
3. **Run-time reflection**: emit a descriptor per struct and let W code
   walk it. This is what `json_builtin.w` does privately. Made public it
   would cost a descriptor for every struct that might be asked about,
   and every access would be an untyped load through an offset, which is
   exactly what `--safe` and `--bounds` cannot check.
4. **A generator tool** in the style of `orm_gen`: run a W program over
   `symbols --layout` and write `*_derive.w`. This is what the prototype
   is. As a product it means generated files, a `generated` build target
   in front of every build, and a second place where "which types need
   which functions" is listed. It is the right shape for schemas and the
   wrong one for `equals`.
5. **Compile-time field iteration** (Zig's `inline for` over
   `@typeInfo`, D's `static foreach` over `tupleof`, Nim's `fieldPairs`).
   One statement, expanded where generics are already expanded, type
   checked by the ordinary checker after expansion.

**Choice: 5.** It is the only option that adds no file format, no second
grammar and no run-time data, and it fits the way this compiler already
instantiates generics.

## Surface

Everything below parses with today's `tests/parser_generator/w.pg`. That
was checked, not assumed: `bin/wfmt --check` accepts
`tests/field_reflection/derive.w.txt` and a file using every form in this
section (`f.type tmp = field(a, f)`, `new f.type`, `cast(f.type, x)`,
`sizeof(f.type)`, `T.element e`, `same_type(f.type, pair[int])`,
`for v in variants(T):`, `int equals[int](int* a, int* b):`). The forms
that were tried and do **not** parse today are listed with the
alternatives.

### The loop

```w
for NAME in fields(TYPE):
	body
```

- `TYPE` is a type expression (below) naming a struct, by value. A union,
  a sum type, a pointer or a scalar is a compile error that names the
  type: `fields() needs a struct type, got 'int'`.
- The body is compiled once per field, in declaration order, with `NAME`
  bound to that field. A struct with no fields compiles the body zero
  times; its tokens are skipped.
- Each copy is its own block scope: a local declared in the body does not
  collide with the next copy's.
- `NAME` is a compile-time name, not a variable. It has no address, no
  run-time value and cannot be assigned, passed or stored. It shadows
  like a local and ends with the loop.
- `break` and `continue` that would bind to the fields loop are errors in
  the first version. There is no run-time loop to leave, and the two
  obvious meanings (stop expanding, or jump past the remaining copies)
  differ. A real loop inside the body takes them as usual.
- The loop is allowed in any function body. Outside a generic it is
  simply expanded when the function is compiled, which is occasionally
  useful (`for f in fields(config):` in a one-off dump function) and
  costs nothing to allow.
- `fields(` is recognised only directly after `in` of a `for`, and only
  when no user symbol is named `fields` (the rule
  `grammar/primary_expr.w` applies to `to_proto`). No tracked `.w` file
  calls a function of that name.

### What the loop variable gives

| Form | Is | Notes |
| --- | --- | --- |
| `f.name` | a `char*` constant, as `c"x"` is | the declared field name |
| `f.type` | a type | usable wherever a type name is: declarations, `cast`, `sizeof`, `new`, a type argument `g[f.type](...)` |
| `f.index` | an integer constant | 0 for the first field |
| `f.offset` | an integer constant | byte offset on the target being compiled (`type_get_field_offset_at`) |
| `field(value, f)` | `value.<f.name>` | an lvalue: assignable, `&field(v, f)` takes its address, `field(v, f)[i]` indexes it |

`field(value, f)` is defined as member access by the field's name. So
`value` may be a struct or a pointer to one (the `.` rule), and it need
not be the struct the loop walks: `field(dst, f) = field(src, f)` copies
same-named fields between two different struct types, and a missing
member is the ordinary `struct field 'x' not found` error.

Alternatives for the accessor:

- `value.[f]` does not parse today (`wfmt: syntax error`); it needs a new
  `postfix_tail` alternative in `w.pg` and a role in `tools/wfmt_lib.w`.
- `value.f`, reusing the loop variable as the member name, parses, but
  silently changes meaning for a struct that has a real field named `f`.
- `f.of(value)` parses and reserves no name at all. It reads worse in
  `&f.of(a)`. It is the fallback if `field` as a contextual builtin is
  unwelcome: no tracked file calls a function named `field`, but many
  have a variable of that name, which the call-position rule leaves alone.

### Type expressions, projections and queries

A type expression is a type name, the generic's type parameter, `f.type`,
or one of those followed by projections:

| Projection | Of | Is |
| --- | --- | --- |
| `T.pointee` | a pointer | the pointed-to type |
| `T.element` | a fixed array, `list[E]`, `set[E]`, a slice | the element type |
| `T.key`, `T.value` | `map[K, V]` | the key and value types |

A projection of a type that has none is "no type": every query on it is
false, and using it as a type is an error. That makes
`is_pointer(T) && same_type(T.pointee, char)` safe to write on one line.

Queries are calls that take type expressions and fold to integer
constants:

| Query | True when |
| --- | --- |
| `is_struct(T)` | a struct by value (not a union, not a sum type) |
| `is_union(T)`, `is_sum(T)` | a union; an `enum` with payload variants |
| `is_integer(T)` | `int`, the fixed-width integers, `char`, `byte`, a plain `enum` |
| `is_bool(T)`, `is_float(T)` | `bool`; `float`, `float64`, the narrow floats |
| `is_pointer(T)` | pointer level 1 or more |
| `is_array(T)` | a fixed array `E[N]` |
| `is_list(T)`, `is_map(T)`, `is_set(T)`, `is_string(T)` | the built-in containers and `string` |
| `same_type(A, B)` | the canonical types are equal |
| `array_length(T)` | not a predicate: the `N` of `E[N]`, else 0 |

The argument is a type expression in call parentheses, so it is limited
to what an expression parses as: a name, a dotted path, a generic
application. `same_type(T, char*)` does not parse today; write
`is_pointer(T) && same_type(T.pointee, char)`. Like `fields`, each query
name yields to a user symbol of the same name.

### Conditions decided at instantiation

An `if` or `else if` whose condition is made only of queries, `f.index`,
`f.offset`, `sizeof`, integer literals, parentheses and the operators
`! && || == != < <= > >=` is decided when the statement is compiled. The
arm taken is compiled in place. The arms not taken are skipped token by
token, the way an uninstantiated generic's body is
(`generic_skip_definition`), so they may contain code that would not type
check for this `T`: that is the whole point of the base case in
`equals[T]`.

This is the minimal compile-time `if` the construct needs, and the rule
is deliberately narrow. Today's `if (__word_size__ == 8): ...` keeps
compiling both arms, because its condition has no query in it; no
existing program changes. A condition that mixes a query with a run-time
value is an ordinary `if` in which the query is the constant 0 or 1, and
both arms compile.

`compile_error(c"text", T)` is a statement that is an error when it is
compiled, with the text and the type's name. In an arm that is skipped it
does nothing. It is how a library says what the JSON builtin says with
`unsupported to_json/from_json field type: 'X'`.

### What a field is, case by case

| Field | `f.type` | What the generic author does |
| --- | --- | --- |
| scalar, pointer | the type | leaf case |
| nested struct by value | the struct | recurse: `equals[f.type](&field(a, f), ...)` |
| fixed array `E[N]` | the array type | W has no pointer-to-array type, so an array is not passed to `g[T](T*)`. Loop in place: `for i in range(array_length(f.type)):` with `f.type.element`, as the prototype's functions do |
| `list`, `map`, `set` | the container type | `is_list` and `.element`, then an ordinary loop |
| union | the union | `is_union`; `fields()` of it is an error, because only the program knows which member is live |
| sum type | the enum | `is_sum`; see [variants](#sum-types) |
| function pointer | the type | leaf case, usually `compile_error` |
| bit-field from `c_import` | the storage type | not addressable: `&field(v, f)` is the existing bit-field error |

### Explicit instances

A generic can be given a hand-written instance for one type:

```w
json_value* to_json[date](date* d):
	return json_string(date_isoformat(*d))
```

A definition whose bracket holds an existing type instead of a new
parameter name declares the instance `to_json$date` directly. Calls of
`to_json[date]`, including the ones a fields loop generates for a `date`
field, find it by the lookup `generic_call_expr` already does first
(`sym_lookup(mangled)`). This is how a user overrides a derived function
for one type, and it is the first answer to "how do I change what a field
does". It parses today. It is stage 3 of the build plan and optional: the
construct works without it.

### Sum types

`for v in variants(T):` belongs to the same design and is deferred to its
own stage. `v.name` is the variant's name and `v.index` its tag. What
makes it more than a rename of `fields` is that the body needs the
payload of the variant that is live at run time, so the useful form is a
`match` with one generated arm per variant:

```w
for v in variants(T):
	case v:                        # one arm per variant
		for f in fields(v.payload):
			...
```

That is new syntax inside `match`, which `grammar/sum_type.w` checks for
exhaustiveness. It should be designed when a second user of it exists.
Until then a sum type field is a leaf with a hand-written instance.

### Excluding or renaming a field

Fields have no attributes today (`@skip` before a field is a syntax error
in `w.pg`, and `grammar/object_attributes.w` handles functions, globals
and externs only). Three answers, in the order they become available:

1. **A hand-written instance for the struct** (above). Always possible,
   costs the per-field code for that one struct.
2. **A convention in the library function**, such as "a field whose name
   starts with `_` is not serialised". With compile-time evaluation (S1,
   [compile_time_evaluation.md](compile_time_evaluation.md)) a test on
   `f.name` can be decided at instantiation. Without it the test runs at
   run time on a constant and both arms must type check, which they do
   for "skip this field".
3. **Field attributes**: `@json(skip)` or `@key("created_at")` on the line
   before a field, read as `has_attr(f, json)` and `attr(f, key)`. This
   needs a `w.pg` production, storage beside the field in
   `compiler/type_table.w` (the protobuf `message` declaration already
   keeps a side table of field numbers, `grammar/protobuf_builtin.w`),
   and a decision about which attribute names are legal. It is what would
   let reflection absorb `message` and the ORM descriptors. It is not in
   this proposal; it is the natural follow-up once the construct is in
   use and should be its own short design.

## The functions

These are the functions in `tests/field_reflection/derive.w.txt`. The
prototype expands them and the test checks each against a hand-written
twin on 48 pairs of values, on x86 and x64 and under both front ends.

```w
# -1, 0 or 1: the first field that differs decides.
int compare[T](T* a, T* b):
	if (is_struct(T)):
		for f in fields(T):
			if (is_array(f.type)):
				for i in range(array_length(f.type)):
					int c = compare[f.type.element](&field(a, f)[i], &field(b, f)[i])
					if (c != 0): return c
			else:
				int c = compare[f.type](&field(a, f), &field(b, f))
				if (c != 0): return c
		return 0
	else if (is_pointer(T) && same_type(T.pointee, char)):
		return fr_int_compare(strcmp(*a, *b), 0)
	else:
		return fr_int_compare(*a, *b)


int hash[T](T* v, int h):
	if (is_struct(T)):
		for f in fields(T):
			if (is_array(f.type)):
				for i in range(array_length(f.type)):
					h = hash[f.type.element](&field(v, f)[i], h)
			else:
				h = hash[f.type](&field(v, f), h)
		return h
	else if (is_pointer(T) && same_type(T.pointee, char)):
		return fr_mix_cstr(h, *v)
	else:
		return fr_mix(h, *v)


# print[T], writing into a string_builder: {name: value, ...}
void describe[T](string_builder* out, T* v):
	if (is_struct(T)):
		string_append(out, c"{")
		for f in fields(T):
			if (f.index > 0): string_append(out, c", ")
			string_append(out, f.name)
			string_append(out, c": ")
			if (is_array(f.type)):
				string_append(out, c"[")
				for i in range(array_length(f.type)):
					if (i > 0): string_append(out, c", ")
					describe[f.type.element](out, &field(v, f)[i])
				string_append(out, c"]")
			else:
				describe[f.type](out, &field(v, f))
		string_append(out, c"}")
	else if (is_pointer(T) && same_type(T.pointee, char)):
		string_append(out, c"\"")
		string_append(out, *v)
		string_append(out, c"\"")
	else:
		string_append_int(out, *v)


json_value* to_json[T](T* v):
	if (is_struct(T)):
		json_value* out = json_object()
		for f in fields(T):
			if (is_array(f.type)):
				json_value* items = json_array()
				for i in range(array_length(f.type)):
					json_array_push(items, to_json[f.type.element](&field(v, f)[i]))
				json_object_set(out, f.name, items)
			else:
				json_object_set(out, f.name, to_json[f.type](&field(v, f)))
		return out
	else if (is_pointer(T) && same_type(T.pointee, char)):
		return json_string(*v)
	else if (is_integer(T)):
		return json_int(*v)
	else:
		compile_error(c"to_json: unsupported type", T)


# 1 when v decoded into *out, 0 when a member is missing or has the
# wrong JSON type.
int from_json[T](json_value* v, T* out):
	if (is_struct(T)):
		if ((v == 0) || (v.type != json_type_object())): return 0
		for f in fields(T):
			if (is_array(f.type)):
				json_value* items = json_object_get(v, f.name)
				if ((items == 0) || (items.type != json_type_array())): return 0
				if (json_array_length(items) != array_length(f.type)): return 0
				for i in range(array_length(f.type)):
					if (from_json[f.type.element](json_array_get(items, i), &field(out, f)[i]) == 0): return 0
			else if (from_json[f.type](json_object_get(v, f.name), &field(out, f)) == 0): return 0
		return 1
	else if (is_pointer(T) && same_type(T.pointee, char)):
		if ((v == 0) || (v.type != json_type_string())): return 0
		*out = strclone(v.string_value)
		return 1
	else if (is_integer(T)):
		if ((v == 0) || (v.type != json_type_int())): return 0
		*out = v.int_value
		return 1
	else:
		compile_error(c"from_json: unsupported type", T)
```

`equals[T]` is in the summary (the file's version also handles arrays and
`char*`). The file has a second equality, written the way a person writes
one, with the leaves compared in place instead of through a call:

```w
int equals_flat[T](T* a, T* b):
	for f in fields(T):
		if (is_struct(f.type)):
			if (equals_flat[f.type](&field(a, f), &field(b, f)) == 0): return 0
		else if (is_array(f.type)):
			for i in range(array_length(f.type)):
				if (field(a, f)[i] != field(b, f)[i]): return 0
		else if (is_pointer(f.type) && same_type(f.type.pointee, char)):
			if (strcmp(field(a, f), field(b, f)) != 0): return 0
		else if (field(a, f) != field(b, f)): return 0
	return 1
```

For `fr_segment` (two nested points, a `char*`, an `int`, an `int[3]`)
the expander writes:

```w
int equals_flat__fr_segment(fr_segment* a, fr_segment* b):
	if (equals_flat__fr_point(&a.a, &b.a) == 0): return 0
	if (equals_flat__fr_point(&a.b, &b.b) == 0): return 0
	if (strcmp(a.label, b.label) != 0): return 0
	if (a.weight != b.weight): return 0
	for i in range(3):
		if (a.tags[i] != b.tags[i]): return 0
	return 1
```

which is the hand-written `fr_segment_equals` line for line.

## How the compiler would do it

### What instantiation is today

`grammar/generic.w` does not compile a generic where it is defined. It
records the definition's source span (`generic_def_record`: file, byte
offset, line, column) and skips its tokens (`generic_skip_definition`). A
use such as `equals[point](...)` interns an instance
(`generic_inst_intern`) and emits a call to be patched. At the end of
compilation `generic_finish_instantiations` compiles each queued
instance: `generic_instantiate_function` saves the lexer
(`generic_reparse_save`), installs a substitution block that binds `T`
(`generic_subst_swap`), reopens the file at the recorded offset
(`generic_reparse_open`, or re-lexes retained source bytes under
`--ast-emit-retained`), and runs the ordinary `function_definition` over
the span. `type_name()` consults `generic_subst_lookup` before the type
table, and that one hook is the whole of substitution. Bodies may request
further instances, which join the queue.

The same save, re-lex and restore is used a second time by
`grammar/inline_call.w`, which re-parses a callee's body from a copy of
its bytes at each inlined call.

### What that makes easy

**The loop is a third use of the same mechanism.** At
`for NAME in fields(TYPE):` the compiler resolves `TYPE` with
`type_name()`, records the lexer position of the body's first token, and
then for each field pushes a binding (name, struct type index, field
index), seeks back to the recorded position and parses one block with the
ordinary statement rules. After the last field it continues after the
block. With no fields it skips the block by indentation. Nothing is
buffered and no tree is kept. Because expansion happens while a statement
list is being parsed, it is the same code under the streaming front end
and the AST front end: `grammar/ast_statement.w` builds and lowers one
statement at a time ("body traversal remains incremental, without
retained child lists"), and both front ends drive the same tokenizer.

**The bindings are leaf-level hooks, and none needs a new node kind or
new code generation:**

| Form | Hook | Becomes |
| --- | --- | --- |
| `f.type`, projections | `type_name()` in `grammar/type_name.w`, beside the `generic_subst_lookup` test; its mirrors in `grammar/ast_expression.w` and `grammar/unary_expression.w`, which make the same `generic_subst_lookup` call | a type index |
| `f.name` | `grammar/primary_expr.w` and the AST primary | the node a `c"..."` literal makes |
| `f.index`, `f.offset`, queries | the same two places | an integer constant (expression type 3) |
| `field(v, f)` | the same two places, then the member path of `grammar/postfix_expr.w` (the code that reports `struct field 'x' not found`) | the node `v.x` makes |
| a decided `if` | `if` in `grammar/statement.w` and `grammar/ast_statement.w` | the taken arm's statements; the others skipped by indentation |

So `--ast-required` holds (every form lowers to a node the AST front end
already has), and the back ends (`code_generator/`, including arm64 and
wasm) see nothing new.

**Type checking is free.** After expansion the body is ordinary W for one
field, checked by the ordinary rules, with the ordinary diagnostics.

**`symbols` and `defhash` need nothing.** An instance is listed by
`symbols --json` under its mangled name (`equals$fr_segment`) as generic
instances are today. `defhash` hashes the generic's definition span,
which reflection does not change, and a struct record's `refs` already
name its field types, so a consumer that follows refs from
`equals[fr_segment]`'s caller reaches `fr_point`.

### What it makes hard

**Diagnostic positions.** An error in an expanded body points at the
line in the generic, which is right, but says nothing about which
instance or which field. That is already true of generics: compiling
`int total[T](T* a): return a.zz` for `point` reports
`struct field 'zz' not found` at the generic's line with an empty
`related` list. A reflective generic makes it worse, because the same
line is compiled once per field and recursion goes through field types.
The fix belongs to generics as a whole: record the first request site on
`generic_inst_record` (only forward calls keep one today, in
`generic_forward_record`), keep a stack of active instantiations and
field bindings, and attach one related note per level through
`diag_related_add`, which `generic_def_add` already uses:

```
error: to_json: unsupported type 'float64'
  --> lib/json_derive.w:41:3
note: while compiling field 'ratio' of 'sample'
note: in 'to_json[sample]', requested at app/report.w:88:23
```

**`w check` probes unused generics with `int`.**
`generic_check_instantiate_all` instantiates every generic no call
reached with `T = int` so that its body is checked. `fields(int)` is an
error, so a reflective generic must be exempt, as a generic with a
borrowed record parameter already is (`generic_check_needs_record`:
"its body is checked when specialized"). `generic_skip_definition` walks
every token of the definition anyway and can note that it saw `fields(`.

**Inlining.** `compiler/inline_table.w` never inlines a body "compiled
under a generic substitution" (`inline_body_begin` clears `rec.ok` when
`generic` is set). So `equals[int]`, a two-instruction leaf, is always a
call, and the recursive style pays a call per scalar field. Either the
author writes the flat style, or that restriction is lifted for instances
whose body mentions no type parameter after substitution. The numbers
below show what is at stake.

**One emitted byte.** `for_statement()` emits `mov eax, 0` for the loop
variable before it reads the `in` clause. A fields loop has no variable,
so the hook has to look ahead (`for NAME in fields (` is four tokens, and
the tokenizer exposes one token and one character) or take that
instruction back. This is small, but it is the kind of thing that breaks
"byte-identical to the hand-written function".

**Whole-function trees (C4).** When checkpoint B of
[ast_completion_plan.md](ast_completion_plan.md) lands, a function is a
tree before any byte is emitted. Expansion then happens while that tree
is built, and the tree simply contains the copies. Nothing in this design
depends on whether C4 has landed.

**The REPL** re-lexes from retained source, not a file descriptor;
`generic_reparse_open` already hides that difference
(`retained_source_reparse_begin`), and the loop should use the same
entry.

## Prototype

An in-compiler prototype was considered and not built. It would touch
`grammar/for_statement.w`, `statement.w`, `type_name.w`,
`primary_expr.w`, `postfix_expr.w`, `ast_statement.w` and
`ast_expression.w`, all compiled by the seed and all needing 80% line
coverage and both fixpoints, to answer a question that does not depend on
any of them. The riskiest assumptions are about the **surface**: that
four properties, one accessor, a handful of type queries and a decided
`if` are enough to write the real functions; that the result reads well;
that the second grammar accepts it unchanged; and that the code it
produces is not worse than hand-written code. A source-to-source expander
tests all four without touching the compiler.

`tools/wreflect.w` reads a template in the proposed syntax and the output
of `bin/wv2 symbols --json --layout` for the module that declares the
structs, expands every generic for every instance the file asks for
(following the instances that bodies ask for in turn), and writes plain
W. Target `field_reflection_test`:

1. `bin/wfmt --check tests/field_reflection/derive.w.txt`: today's
   `w.pg` parses the proposed syntax and `wfmt` has nothing to change.
2. Expand against the x64 layout, check the output is itself formatted,
   compile it with `--strict` under the AST front end and under
   `--streaming`, and run both.
3. The same for x86 from the x86 layout.

The program compares `equals`, `equals_flat`, `compare`, `hash`,
`describe`, `to_json` and `from_json` with the hand-written functions in
`tests/field_reflection/shapes.w` on 48 pairs of `fr_segment` values
(equal, different in the last array element, different in a nested
field) and on two malformed JSON trees. 113 lines of template replace 108
lines of hand-written code for two structs, and would replace the same
again for every further struct.

What the prototype is not: it is line based, handles one type parameter,
needs parenthesised `if` conditions, and wraps a copy that declares a
local in `if (1):` to give it a scope. None of that carries over. What
does carry over is the template file, as the first test of the real
implementation: the compiler must accept it unchanged and produce a
program that prints `field_reflection OK`.

### Code size against hand-written (x64, `bin/wv2 inspect --symbols`)

| Function | Hand-written | Derived | Derived, flat style |
| --- | --- | --- | --- |
| equality, `fr_point` | 62 bytes | 138 + leaf `equals__int` 28 | 62 |
| equality, `fr_segment` | 440 | 421 + leaves 65 | 440 |
| hash, `fr_point` | 86 | 86 + leaf 33 | |
| hash, `fr_segment` | 333 | 267 + leaves 66 | |
| compare, `fr_point` | 128 | 177 + leaf 36 | |
| compare, `fr_segment` | 454 | 530 + leaves 79 | |
| describe, `fr_point` | 183 | 319 + leaf 33 | |
| describe, `fr_segment` | 487 | 794 + leaves 120 | |
| `to_json`, `fr_point` | 167 | 177 + leaf 27 | |
| `to_json`, `fr_segment` | 393 | 435 + leaves 54 | |
| `from_json`, `fr_segment` | 731 | 673 + leaves 159 | |

Reading it:

- Written flat, the derived function is the hand-written one:
  `equals_flat__fr_point` disassembles to the same 22 instructions as
  `fr_point_equals`, and the `fr_segment` pair are both 440 bytes.
- Written recursively, each scalar field costs a call to a leaf instance
  (`equals__int` is 28 bytes) that a person would have written as `==`.
  `equals__fr_point` is 138 bytes against 62. That is the inlining
  restriction above, and it is the main reason to lift it.
- `describe` is larger because the template appends `{`, the name and
  `: ` separately where the hand-written code merges them into one
  literal. Adjacent string constants could be merged; it is not worth a
  language feature.
- The `compare`, `to_json` and `from_json` rows include the prototype's
  `if (1):` wrappers (a scope pop and a 5-byte jump per copy), which the
  compiler would not emit.

### The JSON builtin against a derived codec

Two programs encode and decode the same struct (two nested points, a
`char*`, an `int`) 300,000 times: one with the builtin, one with the
derived `to_json[T]` and `from_json[T]`. x64, best of six runs on a
loaded 4-core machine.

| | Builtin (`grammar/json_builtin.w`) | Derived |
| --- | --- | --- |
| Fixed cost | 5,901 bytes: the interpreter in `structures/json_codec.w` | 213 bytes: the `int` and `char*` leaves |
| Per struct | about 185 bytes of descriptor (370 for the two) | about 590 bytes of code (1,176 for the two) |
| Executable size over a program with neither | 12,288 bytes | 4,096 bytes |
| Round trip | 2.17 µs | 1.85 µs |
| Compiler code | 335 + 63 lines in `grammar/`, lowering in `code_generator/expression_ast.w`, the `be_blob` path on every back end | none specific to JSON |

A derived codec is smaller until a program serialises about 14 structs
and larger after that, by about 400 bytes per struct. It is about 15%
faster; allocation and the object map dominate both.

## Can `grammar/json_builtin.w` be retired?

Technically yes. Everything it accepts can be written with the construct
once `is_list`, `is_map`, `is_float` and the projections exist: its
`json_codec_kind` function is the same case analysis as the `if` chain in
`to_json[T]`. A library version also lifts its limits one by one (fixed
arrays work in the prototype; a recursive struct works through a pointer
case; a hand-written instance renames or skips a field).

What retiring it costs:

- **Call syntax.** `to_json(x)` survives: with the builtin gone it is an
  inferred call of the generic `to_json[T](T* v)`, except that the
  builtin also takes a struct by value. `from_json(T, v)` does not
  survive: a type as a call argument is not a generic call. Either its
  61 call sites become `from_json[T](v)`, or the two-argument spelling
  stays as sugar in the parser.
- **Size**, for programs with many serialised structs (the table above).
- **A decode contract.** The builtin allocates and returns `T*`; the
  derived form above fills a caller's struct. A library wrapper restores
  the old shape in three lines.
- **The users inside the tree**: `repl/embed.w` generates
  `to_json`/`from_json` source text for saved variables,
  `examples/web/json_rpc_server.w` and the tests use the builtin
  directly, and `grammar/type_redefine.w` invalidates its descriptor
  cache when the REPL redefines a struct. A library codec needs none of
  that machinery, but each user has to be moved.

**Recommendation:** do not retire it as part of building the construct.
Ship `structures/json_derive.w` with the derived pair beside the builtin,
use it where the builtin cannot go (arrays, custom instances), and decide
the retirement after a release, with the size numbers for the tree's
largest JSON user in hand. The protobuf builtin stays in any case until
fields can carry their wire numbers.

## Interactions

**B3, bounded generics.** A bound names functions a type must provide and
lets a generic body be checked at its definition. A body containing
`for f in fields(T)` cannot be checked there, because `f.type` is not
known. So reflective generics stay instantiation-checked, like every
generic today, and B3 should say so explicitly: a fields loop body, and
any arm of a decided `if`, is outside definition-time checking. "Every
field of `T` satisfies X" does not need a bound form: it is what
recursion through `g[f.type]` already enforces, and the instantiation
notes above report which field failed. The other direction is useful:
once bounds exist, `satisfies(T, comparable)` is a natural query, so a
derive can prefer a type's own `compare` over field-by-field comparison.
B3 does not give the compile-time `if`; a bound is a check, not a
selection.

**B5, struct comparison.** `p == q` on structs is already an error (the
W0.5 message tells the user to compare the fields). B5 brings it back
through `operator==`. Reflection makes the default body one line:

```w
bool operator==(point a, point b):
	return equals[point](&a, &b)
```

Whether a struct gets `==` automatically, with no such line, is B5's
question. This design recommends no: `net_address_equal` and its kind
show that field-wise equality is wrong often enough that it should be
asked for.

**B2, private namespace members.** A fields loop sees every field,
because it expands to member accesses and privacy is checked on those.
When B2 lands, the access `field(v, f)` is checked where the generic's
body is written, so a library's `to_json[T]` cannot read a private field
of a struct in another namespace. Two workable rules: the loop skips
fields the body's namespace may not access, or it is an error to iterate
a struct with inaccessible fields. The second is safer (a silently
shorter JSON object is a bug) and is recommended; the struct's owner
provides an explicit instance.

**`--safe`.** Reflection adds no access path. `field(v, f)` is the member
access `v.name` and `compiler/safe.w` checks it as if it were written
out: reading an `own` field out of a borrowed struct through it is the
same move-out-of-borrow error. A derived `clone[T]` or `drop[T]` is where
this matters, and it is also where the compiler already walks fields
itself (`grammar/safe_cleanup.w`); those two stay compiler-generated. The
generic check's existing rule applies unchanged: a reflective generic
with a borrowed parameter is checked when specialised.

**Effects, contracts, overflow.** An instance's effect set is computed
from its expanded body like any function's (`compiler/effects.w`);
`effects_generic_instantiate` already carries a generic's marks to its
instances. `requires`/`ensures` clauses on a reflective generic are
copied per instance as today. A derived `hash[T]` that multiplies needs
`@wrapping` on the generic, which `generic_def_record.wrapping` already
carries.

**S1, compile-time evaluation.** Independent. S1 would let a decided
`if` call a pure function on `f.name` (the skip-by-convention case).

## Costs

- **Compile time.** Expansion is parsing. The AST front end compiles the
  compiler's 118,338 lines in 2.2 s of user time on the test machine,
  about 54,000 lines a second. The 26 instances of the prototype's test
  expand to 201 lines, about 4 ms. A program that does not use the
  construct pays one string comparison per `for ... in` statement.
- **Binary size.** Code per instance, as measured above. No run-time
  data, no runtime module.
- **`tests/parser_generator/w.pg`, `bin/wfmt`:** no change for stages 1
  to 3. Field attributes (not proposed here) would add one production.
- **`tools/wlsp.w`:** none; it relays `check --json` and
  `symbols --json`. Hover on `f` or on a query name shows nothing, as for
  any name `symbols` does not list.
- **Frozen fixtures:** new diagnostics only. No existing message changes,
  because no existing program reaches the new code.
- **Seed:** the implementation is ordinary W in `grammar/`. The construct
  itself cannot be used in seed-compiled sources until a `SEEDS` bump,
  which matters only if the compiler wanted to use it on itself.
- **Reserved names:** none. `fields`, `field`, the queries and
  `compile_error` are contextual and yield to user symbols.

## What it does not do

- It does not declare anything. A fields loop cannot create a struct, a
  function per field or a global. Generators stay for that.
- It does not give types run-time identity. There is no `typeof` value,
  no descriptor, nothing to store or pass.
- It does not iterate anything but struct fields: not enum members, not
  function parameters, not a namespace's declarations.
- It does not make a general compile-time `if`. Only conditions built
  from type queries are decided early.
- It does not attach `==`, `<` or `print` to structs. It makes the
  functions those would call cheap to write.
- It does not handle unions, and sum types wait for `variants`.

## Staged build plan

| Stage | Change | Test that ends it |
| --- | --- | --- |
| 0 | Instantiation notes for all generics: request site on the instance record, a note per active instantiation through `diag_related_add` | A fixture: an ill-typed instance reports the generic's line, the type arguments and the call site, in text and in `check --json` |
| 1 | The loop, `f.name`/`f.type`/`f.index`/`f.offset`, `field()`, in both front ends; the `w check` exemption | `tests/field_reflection/derive.w.txt` renamed to a `.w` test compiles unchanged with the queries stubbed by explicit instances; `equals_flat[T]` matches the hand-written function byte for byte; `--ast-required`; error fixtures for a non-struct, `break`, a use of `f` as a value |
| 2 | Type queries, projections, decided `if`, `compile_error` | The whole template compiles and passes on x86, x64, arm64 and wasm; a fixture shows the skipped arm is not compiled and that `if (__word_size__ == 8)` still compiles both arms; `wreflect` and its target are deleted |
| 3 | Explicit instances `g[type](...)` | A test overrides `to_json[date]` and a derived struct containing a `date` uses it |
| 4 | `structures/json_derive.w` beside the builtin, with lists, maps and floats | `tests/json_codec_test.w`'s cases run against both and agree; size and time recorded here |
| 5 | Lift the no-inline rule for instances with no parameter left in the body | `equals[fr_point]` in the recursive style is 62 bytes |
| later | `variants(T)`; field attributes; retiring `grammar/json_builtin.w` | each its own decision |

Stages 1 and 2 are the feature. Stage 0 is worth doing whether or not the
rest is approved.

## Open questions

Each has a recommendation; the build plan assumes them.

1. **Build it?** Recommended: yes, stages 0 to 4. The cost is contained
   (leaf hooks in files that already have the generic hooks, no back-end
   work, no grammar change) and it removes a class of compiler builtins
   from the future.
2. **Accessor spelling: `field(value, f)`, `f.of(value)` or
   `value.[f]`?** Recommended: `field(value, f)`. It parses today and
   reads plainly. `value.[f]` needs a `w.pg` and `wfmt` change for no
   gain in meaning.
3. **Is the decided `if` implicit, or a new keyword such as `when`?**
   Recommended: implicit, keyed on the condition being built only from
   type queries. A keyword costs a reserved word, a `w.pg` rule and a
   `wfmt` role, and the narrow rule cannot change an existing program.
4. **Type queries as a list of `is_*` names, or one `kind(T)` with
   constants?** Recommended: the list. It reads better in conditions and
   each name yields to a user symbol. The price is about fifteen
   contextual names.
5. **`break` and `continue` in a fields loop.** Recommended: errors in
   the first version; revisit with a real use.
6. **Private fields under B2.** Recommended: iterating a struct with a
   field the body may not access is an error, not a silent skip.
7. **Does a struct get `==` from reflection automatically (B5)?**
   Recommended: no. `operator==` stays explicit and its body may be one
   call of a derived `equals`.
8. **Retire `grammar/json_builtin.w`?** Recommended: not now. Ship the
   library codec beside it and decide after a release (the section above
   has the numbers).
9. **Field attributes.** Recommended: a separate short design after
   stage 2, driven by the ORM descriptors and the protobuf `message`
   table, which are the two users that need them.
10. **`variants(T)`.** Recommended: deferred until the `match` arm form
    has a second use.
