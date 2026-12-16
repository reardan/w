# Namespaces and module privacy

Status: first slice landed (December 2026). `namespace NAME:` blocks
(functions, globals, constants, structs, unions, enums, sum types, type
aliases and nested namespaces), qualified names (`geo.area(...)`,
`geo.rect* r`, `geo.shape.circle(2)`, `geo.inner.depth()`), unqualified
lookup inside a namespace, and `using NAME`, on both front ends and every
backend. Module privacy (names a module does not export) is the next
stage; see [Staging](#staging).
Implementation: `compiler/namespace.w` (lookup and qualification) and
`grammar/namespace_declaration.w` (the two statements), with hooks in
`compiler/tokenizer.w`, `compiler/symbol_table.w`, `compiler/type_table.w`
and the declaration rules of `grammar/`. Tests: `tests/namespaces_test.w`
(x86, x64, `--streaming`, `--ast-required`, `--inline`),
`tests/namespace_*_fixture.w` (`namespace_error_test`),
`namespace_diagnostic_test` (`tests/diagnostics_suite.w`) and a REPL step
in `tests/repl_fixture.w.wbuild`.

## Why

W has one global namespace. Every top-level name of every imported
module lands in it, together with the auto-imported runtime (the
reserved-name lists in
[language_reference.md](../language_reference.md#reserved-identifiers-and-prelude-names),
divergence #12), and `import a.b as m` only adds a checked qualified
spelling `m.name` next to the unqualified one. The fundamentals audit
([fundamentals_audit.md](../fundamentals_audit.md), "Module privacy and
namespaces") lists it as missing, and it is the second-ranked W language
gap in the C++/Rust migration plan, after sum types.

The translators show the cost. C++:

```cpp
namespace leveldb {
class DB { public: static Status Open(const Options&, const std::string&, DB**); };
class Status { ... };
namespace log { class Writer; class Reader; }
}
namespace snappy { bool Compress(...); }
```

Rust:

```rust
// crate a                     // crate b
pub struct Config { .. }       pub struct Config { .. }
impl Config { pub fn new() }   impl Config { pub fn new() }
mod util { pub fn init() }     mod util { pub fn init() }
```

Without namespaces a translator has to mangle every name
(`leveldb__DB`, `leveldb__log__Writer`, `a__Config_new`), and every
reference to it, including references a C++ or Rust source wrote
unqualified because the enclosing namespace made them visible. Two
crates' `new` or `init` collide as "symbol redefined", and so does a
translated `free`, `exit`, `input` or `read_all` with the runtime.

## Options considered

1. **Module-private by default**, with `pub`/`export` marking what a
   module exports (Rust, Go's capitalisation, Python's `_name`). This is
   the right long-term answer for privacy, but on its own it does not
   solve the collision: two crates that both export `Config` still
   collide in one global table unless each module also becomes a scope
   that callers name. It also changes the meaning of every existing
   program: about 470 places in the tree rely on transitive re-exports
   (`--imports`, `grammar/import_statement.w`), so it could only be
   opt-in per module, and an opt-in that does not also scope the names
   buys little for the translators.
2. **Qualified access through module scopes**: make `import a.b as m`
   (or every import) a real scope, so `m.name` resolves inside module
   `a/b.w` and unqualified names do not leak. This requires every module
   to be compiled into its own scope, but W compiles each file once into
   the global table (an import seen twice is skipped), so a module
   imported by two files under two aliases, and the auto-imported
   runtime, would need per-module tables the single-pass compiler does
   not have. It is also tied to files: a C++ namespace spans many files
   and a file holds many namespaces, and a Rust crate's modules nest.
3. **Explicit `namespace X:` blocks** (C++, C#). A block scopes the
   declarations in it, any number of files can reopen the same
   namespace, blocks nest, and code outside a block is unchanged. This
   maps one to one onto C++ namespaces and onto Rust crates and `mod`
   trees (a translator wraps each crate in `namespace crate_name:` and
   each `mod` in a nested block), and it is purely additive: a program
   without a `namespace` line compiles exactly as before.

**Choice: 3 now, with privacy layered onto it later** (stage 2 below).
Namespaces solve the collision and the mangling for the translators
today without changing any existing program, and they give privacy a
unit to attach to: a namespace member, not every top-level name of
every file.

## Surface syntax

```w
namespace geo:
	struct rect:
		int w
		int h

	int scale = 2

	enum shape:
		circle(int r)
		square(int side)

	int area(rect* r):
		return r.w * r.h * scale

	# a struct method: r.perimeter() calls geo.rect_perimeter
	int rect_perimeter(rect* r):
		return 2 * (r.w + r.h)

	namespace inner:
		int depth():
			return 3

		int twice_depth():
			return depth() * scale   # inner.depth, then geo.scale


namespace other:
	int area(int x):                 # no collision with geo.area
		return x


int main():
	geo.rect* r = new geo.rect
	r.w = 3
	r.h = 4
	geo.shape s = geo.shape.circle(2)
	return geo.area(r) + r.perimeter() + geo.inner.depth() + other.area(1)
```

- `namespace NAME:` opens a block at any indentation of a file's top
  level or inside another namespace block. Its body is indented
  declarations: functions, globals, `const`s, `thread_local`s, structs,
  unions, enums (plain and sum types), `type` aliases, nested
  `namespace` blocks and `using` lines. Declaring the same namespace
  again, in the same or another file, reopens it.
- A qualified name is the namespace's name, `.`, and the member, with no
  spaces: `geo.area`, `geo.inner.depth`, `geo.rect` in type position,
  `geo.shape.circle(...)` for a sum type's variant. Inside a namespace,
  a nested namespace may be named relative to it (`inner.depth()`
  inside `geo`).
- Inside a block, an unqualified name resolves to the first of: a local
  or parameter; a member of the innermost enclosing namespace, then of
  each enclosing namespace outward; a member of a namespace named by
  `using`; the global name. So a namespace member shadows a global of
  the same name inside its namespace, and a local shadows both.
- `using NAME` (or `using geo.inner`) makes the namespace's members
  visible unqualified for the rest of the file, or of the enclosing
  namespace block when it appears inside one. A `using` name ranks after
  the enclosing namespaces and before the global names. A name that two
  `using` namespaces both declare is an error at the use
  (`ambiguous name 'f': declared in namespaces 'a' and 'b' (qualify it)`).
- `namespace` and `using` are contextual words: a type or symbol of that
  name keeps its meaning, as with `kernel` or `export`.

## Implementation

A namespace adds no table and no new kind of symbol. A declaration
inside `namespace geo:` enters the one global symbol table (and the type
table) under its qualified name `geo.area`. Everything that keys on
names keeps working unchanged: the backpatch chains, the generated ELF
and Mach-O symbol tables and DWARF (`geo.area` is the function's name
there, so `wdbg`, stack traces and profiles show it), struct methods
(the method call `r.perimeter()` looks up `<type name>_perimeter`, and
the type name is `geo.rect`, so it finds `geo.rect_perimeter`), and
type identity, which the checker compares by name (`geo.rect` is a
different type from a global `rect`). Three hooks make the qualified
names usable:

1. **Declaration.** The declaration rules call `ns_qualify_token()`
   (`compiler/namespace.w`) on the declared name, which rewrites the
   current token to `geo.area` inside a namespace block. The sites are
   functions and globals and `thread_local`s (`grammar/program.w`),
   structs, unions, plain enums and their constants, sum types and
   `type` aliases. Declaration sites now look names up exactly
   (`sym_lookup_exact`, `type_lookup_exact`), so a declaration never
   binds to a same-named namespace member found through `using`.
2. **Qualified spelling.** `get_token()` (`compiler/tokenizer.w`) merges
   `geo.area` into one token when `geo` names a namespace (relative to
   the enclosing namespaces, then `using`, then global) and no local or
   parameter of that name shadows it, repeating while the result names a
   nested namespace. Every grammar position of both front ends (calls,
   types, `sizeof`, `new`, sum-type construction, `match`) therefore
   sees one qualified name and needs no change. A `.` token before the
   identifier (member access `x.geo`) never starts a merge.
3. **Unqualified lookup.** `sym_lookup`, `sym_probe` (the AST front
   end's side-effect-free lookup) and `type_lookup` search the
   namespaces in scope while `ns_lookup_active` is set (inside a block,
   or with a `using` in effect), in the order above. Names that already
   contain `.` or a space, and `__`-prefixed runtime names, skip the
   search, as do the runtime helpers the compiler calls by name
   (`malloc`, `str_from_cstr`, `utf8_decode`, ...: `sym_get_global_value`
   and `sym_lookup_exact`), so a namespace that declares `malloc` or
   `free` does not capture `new` or string literals.

Programs without a `namespace` never take any of these paths: the
tokenizer tests `ns_count`, the lookups test `ns_lookup_active`, and
both stay 0. The compiler's own sources do not use the syntax (the seed
constraint), so the self-host fixpoint is unaffected by construction.

Scope boundaries:

- An imported file, a generic body re-parsed at the end-of-file drain
  and a generic struct instantiation start outside every namespace with
  no `using` in effect (`ns_scope_hide`/`ns_scope_restore`, called from
  `compile_save`, `import_scope_hide` and `generic_instantiate_struct`).
  A generic therefore resolves its names where it was declared, which is
  always outside a namespace in this slice.
- Inlining (unit A5, `compiler/inline_table.w`) re-parses a callee's
  body at the call site. Symbol names are safe without help: the inliner
  already requires every name the body resolved to resolve to the same
  record at the site, and `sym_lookup` reports the namespace-resolved
  record. Type names and qualified spellings are not part of that check,
  so resolving one through a namespace counts as an inline hazard (the
  body is not inlined), and a body being inlined resolves type names
  globally, as its capture did.
- The REPL accepts `namespace` blocks and `using` lines as declarations
  (`repl/core.w`); `using` persists across entries.
- `w symbols --json`, `w check`, defhash and the retained AST report the
  qualified names (`{"name": "geo.area", ...}`).

## Diagnostics

| Message | Fixture |
|---|---|
| `'missing' is not declared in namespace 'geo'` | `namespace_unknown_member_error_fixture.w` |
| `ambiguous name 'f': declared in namespaces 'a' and 'b' (qualify it)` | `namespace_ambiguous_error_fixture.w` |
| `symbol redefined: 'geo.f'` (two definitions in one namespace) | `namespace_duplicate_error_fixture.w` |
| `namespace 'geo' conflicts with an existing declaration of the same name` | `namespace_conflict_error_fixture.w` |
| `'geo' is already declared as a namespace` | `namespace_name_taken_error_fixture.w` |
| `generic declarations are not supported inside a namespace` | `namespace_generic_error_fixture.w` |
| `'import' is not supported inside a namespace` (also `extern`, `c_lib`, `c_import`, `generator`, `kernel`, `message`) | `namespace_import_error_fixture.w` |
| `unknown namespace 'nowhere'` | `namespace_unknown_using_error_fixture.w` |
| `identifier expected after namespace 'geo'` | `namespace_member_expected_error_fixture.w` |
| `statements are not allowed inside a namespace (found 'return')` | `namespace_diagnostic_test` |
| `namespace name must be a single identifier, not 'geo.inner'; nest the blocks instead` | `namespace_diagnostic_test` |

## Tooling

- `tests/parser_generator/w.pg` has `namespace_decl` and `using_decl`,
  and qualified types of any depth (`geo.inner.T`). PG blocks are
  line-based and blind to indentation, so the body of a definition
  cannot tell where the next indented definition of the namespace
  starts; the namespace body is therefore parsed as indented lines of
  any tokens, like an `asm` body, and only the compiler checks it.
  `wfmt` leaves namespace bodies as written for the same reason
  (`tools/wfmt_lib.w`). An indentation-aware PG lexer (or a dedent
  re-parse of the body) would remove both limits.

## Staging

1. **This slice.** Blocks, qualified names, nested namespaces, `using`,
   enclosing-scope lookup, the diagnostics above, REPL and tooling
   support.
2. **Privacy.** `private` on a namespace member (or a leading `_`, to be
   decided with the translators' needs) makes it visible only to code
   inside the same namespace (any file that reopens it) and its nested
   namespaces. The check sits in the three lookup hooks: a qualified or
   `using` resolution from outside the namespace that lands on a private
   member is an error. Module-level privacy follows as an opt-in
   directive (`module private`) that wraps a file's declarations in an
   implicit namespace named after the module path, with `export` marking
   the names that stay global, which addresses divergence #12 (a
   module's helpers leaking into its importers' namespace) without
   touching modules that do not opt in.
3. **Generics in namespaces.** Generic functions, generic structs and
   generic sum types inside a block: record the declaring namespace with
   the generic's definition and restore it (instead of hiding it) when
   the body is re-parsed at instantiation.
4. **`import` inside a namespace** (`namespace leveldb: import ...`),
   which would let a translator wrap a whole translated crate without
   editing it. It needs an imported module to be compiled once per
   namespace it is imported into, which the import-once registry does
   not allow today.
5. **Rest of the surface.** `extern`/`c_import` declarations inside a
   namespace (they keep their C names; only the W spelling is
   qualified), generators and kernels, `using` of a single member
   (`using geo.area`), namespace aliases (`namespace g = geo.inner`), and
   letting `enum_name` print the unqualified enumerator. Operator
   overloads stay global (they are found by operand type).
6. **Tooling.** Indentation-aware PG parsing of namespace bodies and
   `wfmt` formatting inside them; `wdbg` expression evaluation of
   qualified names.
