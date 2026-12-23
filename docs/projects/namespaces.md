# Namespaces and module privacy

Status: stages 1 and 2 landed (December 2026). `namespace NAME:` blocks
(functions, globals, constants, structs, unions, enums, sum types, type
aliases and nested namespaces), qualified names (`geo.area(...)`,
`geo.rect* r`, `geo.shape.circle(2)`, `geo.inner.depth()`), unqualified
lookup inside a namespace, and `using NAME`; `private` namespace members;
and the opt-in `module private` file directive with `export`, on both
front ends and every backend. See [Privacy](#privacy) and
[Staging](#staging) for what is left.
Implementation: `compiler/namespace.w` (lookup, qualification and the
privacy check) and `grammar/namespace_declaration.w` (the statements),
with hooks in `compiler/tokenizer.w`, `compiler/symbol_table.w`,
`compiler/type_table.w` and the declaration rules of `grammar/`. Tests:
`tests/namespaces_test.w` (x86, x64, `--streaming`, `--ast-required`,
`--inline`), `tests/namespace_*_fixture.w` (`namespace_error_test`),
`namespace_diagnostic_test` (`tests/diagnostics_suite.w`) and REPL steps
in `tests/repl_fixture.w.wbuild`; for privacy,
`tests/namespace_private_test.w`, `tests/module_private_test.w` and
`tests/module_private_main_test.w` (x86, x64, `--streaming`,
`--ast-required`, plus `symbols` and `check` steps), and the
`namespace_private_error_test` and `module_private_error_test` fixture
groups. `lib/passwd.w` is the first library that opts in.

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
- `namespace` and `using` (and `private` and `module`, below) are
  contextual words: a type or symbol of that name keeps its meaning, as
  with `kernel` or `export`.

## Privacy

Two forms, both built on the namespace of the previous section.

### `private` namespace members

```w
namespace geo:
	private int scale = 3            # only geo and its nested namespaces

	private struct node:
		int v

	struct rect:
		int w
		int h

	private int rect_secret(rect* r):   # a private method of a public struct
		return r.w

	int rect_area(rect* r):
		return r.w * r.h * scale + r.secret()

	private namespace detail:        # everything in it is hidden with it
		int depth():
			return 7

	namespace inner:
		int twice():
			return scale * 2 + detail.depth()   # a nested namespace sees them


int main():
	geo.rect r
	r.w = 2
	r.h = 5
	return r.area()                  # fine
	# geo.scale, geo.node, r.secret(), geo.detail.depth():
	#   error: 'scale' is private to namespace 'geo'
```

- `private` goes before any declaration a namespace block can hold:
  a function, a global, a `const`, a `thread_local`, a struct, a union,
  an enum (its constants are private with it), a sum type, a `type`
  alias, or a nested `namespace` block (which hides every member of the
  nested namespace from code outside the parent).
- A private member is visible to code inside the declaring namespace:
  the block that declares it, every other block that reopens the
  namespace in any file, and every namespace nested in it. Privacy opens
  inward only: a private member of `geo.inner` is hidden from `geo`.
- From anywhere else, naming it is an error, however the name is
  reached: a qualified spelling (`geo.scale`), a name found through
  `using geo`, or a method call whose function is private
  (`r.secret()`). A `using` namespace that declares a private `helper`
  therefore does not fall through to a global `helper`: the name is an
  error at the use, so removing `private` later never changes which
  function an existing call reaches.
- `private` is not allowed on `using`, on `import`, or on an operator
  definition (operators are found by operand type and are always
  global), and it is only allowed inside a namespace block: a top-level
  declaration has no namespace to be private to.

**Why the word `private` and not a leading `_`.** The staging note left
this open. `private` won on three counts. It changes no existing
program: `private` is a contextual word (a type or symbol of that name
keeps its meaning), whereas a naming rule would silently change the
visibility of every existing `_name` the day a file is moved into a
namespace (the tree has 337 top-level functions whose names start with
`_`, most of them the `__w_` runtime, which must stay reachable). It is
what the translators have in hand: C++ `private:` and a Rust item
without `pub` are properties of the declaration, not of its spelling,
so a translator emits the word instead of renaming the identifier and
every reference to it. And visibility can change without a rename, so
exposing a helper is a one-word diff.

### `module private`

```w
# lib/shapes.w
import lib.lib
module private

int scale = 2                        # private to this file

int helper(int x):                   # so is this; another module's
	return x * scale                 # 'helper' does not collide with it

export struct rect:                  # exported: a global name, as before
	int w
	int h

export int rect_area(rect* r):
	return helper(r.w) * r.h
```

```w
import lib.shapes

int helper(int x):                   # a different function
	return 0 - x

int main():
	rect r
	r.w = 3
	r.h = 4
	return r.area() + helper(1)      # helper is this file's
	# scale, lib.shapes.helper(1):
	#   error: 'scale' is private to module 'lib.shapes'
```

- `module private` is a line of its own at the top level of a file. From
  that line to the end of the file, every declaration is compiled inside
  an implicit namespace named after the file's module path (`lib/shapes.w`
  imported as `lib.shapes` is the namespace `lib.shapes`; a root file is
  named by the path it was given on the command line, `tests/a.w` is
  `tests.a`, or by its base name when that path is absolute). Every
  member of that namespace is private to the file.
- `export` before a declaration keeps its name global, exactly as if the
  file had not opted in. It applies to functions, globals, `const`s,
  structs, unions, enums and sum types (with their constants and
  constructors), `type` aliases and generics.
- Inside the file, unqualified names find the file's own declarations
  first, then `using` namespaces, then the global names, so the file can
  declare a `helper`, `init` or `input` that other modules and the
  runtime also declare (divergence #12 of the language reference).
- An importer sees only the exported names. A private name is an error
  to use, with the module named, whether it is written unqualified
  (`helper(1)`), with the module's path (`lib.shapes.helper(1)`),
  through an import alias (`import lib.shapes as sh` then `sh.helper(1)`)
  or as a method (`r.hidden()`). A file that does not opt in is
  unchanged, and may import and be imported by files that do.
- `import` lines may come before or after the directive: an imported
  file is always compiled outside every namespace.
- An exported function may take or return a private type. Importers can
  pass such a value around but cannot name its type.
- A `module private` root file exports its `main`
  (`export int main():`); `'main' is private to module 'm'; the
  program's entry point needs 'export'` otherwise. `test_*` functions of
  a `module private` test file are still collected and run
  (`compiler/test_registry.w`): they are named
  `tests.shapes_test.test_area` in the report.

What a `module private` file cannot hold, each with its own error:

- a `namespace` block (the file is one namespace already; nesting a
  block in a namespace whose dotted name is a path would make `lib` and
  `lib.shapes` look like enclosing namespaces of it);
- an unexported generic function, struct or sum type. A generic body is
  compiled where it is instantiated, outside the file (stage 3), so an
  exported generic's body can name exported and global declarations
  only; a private name in it is reported at the instantiation with the
  usual "in instantiation" note;
- script statements (they build the implicit `main`, a global name);
- `private` (every declaration without `export` is private already);
- `export` on `using`, `import` or another `export`.

Declarations that keep their global names in a `module private` file
without `export`: operator definitions (found by operand type), and
`extern`, `c_lib`, `c_import`, `generator`, `kernel` and `message`
declarations (the same set a namespace block does not hold yet, stage 5).

### `export`: two meanings, kept apart

`export` already marks a function as a host export: a wasm export, a
`--shared` dynamic symbol, or a C-ABI adapter in an object file
([wasm_backend.md](wasm_backend.md) stage 5,
[object_files.md](object_files.md)). The two meanings are reconciled by
the file, not fused:

| File | `export` on a declaration means |
|---|---|
| does not opt in | a host export (functions only), as before; every name is global anyway |
| `module private` | the name stays global for importers; it is **not** a host export |

They are kept apart because a host export carries obligations a module
interface should not: an adapter per function, a restricted set of
signatures (no variadics, limited float and struct forms), and an entry
in the wasm export table or the dynamic symbol table for every function
a library exposes to other W code. Fusing them would make every
exported helper of every opted-in library a host export of the final
image. The cost of the split is that a host export cannot be declared
in a `module private` file: it goes in a file that does not opt in
(typically the root), which calls into the private module. An explicit
spelling for "host export" that works in both kinds of file (an
`@export` attribute next to `@section` and `@weak`) is the natural
follow-up; see stage 7.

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

Privacy adds one set and one check, and no new lookup path:

- `private` records the member's qualified name in `ns_private`
  (`ns_private_note`, called from `ns_qualify_token` while
  `ns_private_pending` is set, so an enum's constants are recorded with
  it). `module private` declares the file's namespace flat, without
  registering its dotted prefixes as namespaces, marks it in
  `ns_modules` (`ns_module_enter`) and makes it the current namespace
  until the file ends (`ns_scope_restore` for an imported file,
  `ns_module_leave` for the root). `export` sets `ns_export_pending`,
  which makes `ns_qualify_token` leave the declared name alone.
- `ns_private_owner(name)` walks the dotted prefixes of a qualified name
  and returns the namespace that hides it from the code being compiled:
  the parent of the first prefix recorded private, or a module namespace
  that a member follows, unless the current namespace is that owner or
  nested in it. `ns_private_check` turns a hit into the error.
- The check runs at the three places a name can reach a namespace
  member from outside: when the tokenizer has merged a qualified
  spelling (`ns_token_absorb`); when a `using` resolution finds the
  member (`ns_resolve`; a probe stays silent and the committed lookup
  reports); and when a method call has built its callee's name from the
  receiver's type (`grammar/postfix_expr.w` for the streaming front end,
  the method event of `ast_expression_replay_event` for the AST one).
  Unqualified lookup through the enclosing namespaces needs no check: it
  only finds members of namespaces the code is inside.
- Two details follow from the tokenizer reading one token ahead. A
  `namespace` block is entered before its `:` is consumed, so the first
  token of the body is resolved inside the namespace; and `ns_leave`
  checks the lookahead token again, because the token after a block was
  merged while the block was still open.
- A name that is simply not found, but that a `module private` file
  declares, gets the privacy message instead of "Cannot find symbol"
  (`ns_module_private_error`, from `ns_not_found_error`, the method-call
  miss and the import-alias member check).

Programs with no `private` and no `module private` skip all of it:
`ns_private_count` and `ns_module_count` stay 0.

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
| `'helper' is private to namespace 'geo'` (W0444) | `namespace_private_*_error_fixture.w` (function, global, type, enum constant, method, nested and sibling namespace, `using`, the token after a block; both front ends) |
| `'helper' is private to module 'tests.module_private_shapes'` (W0445; also `...; the program's entry point needs 'export'` for a private `main`) | `module_private_{name,type,enum,method,qualified,alias,main}*_error_fixture.w` |
| `'private' is only allowed on a declaration inside a namespace block` (W0446) | `namespace_diagnostic_test` |
| `'private' is not supported on 'using'` (W0447; also `'operator'`, `'import'`, and `'export' is not supported on 'using'`) | `namespace_private_using_line_error_fixture.w`, `namespace_private_operator_error_fixture.w`, `module_private_export_using_error_fixture.w` |
| `'module private' is the only module directive, found 'module public'` (W0448) | `module_private_directive_error_fixture.w` |
| `'module private' is a file-level directive; it cannot appear inside a namespace block` (W0448) | `module_private_in_namespace_error_fixture.w` |
| `a 'module private' file cannot hold a namespace block` (W0449) | `module_private_namespace_error_fixture.w` |
| `a 'module private' file cannot hold an unexported generic declaration (write 'export' before it)` (W0449) | `module_private_generic_error_fixture.w`, `module_private_generic_struct_error_fixture.w` |
| `a 'module private' file cannot hold statements (found 'print')` (W0449) | `module_private_statement_error_fixture.w` |
| `a 'module private' file cannot hold a 'private' declaration (every declaration without 'export' is private already)` (W0449) | `module_private_private_error_fixture.w` |
| `a 'module private' file cannot be reopened with a namespace block ('lib.shapes')` (W0449) | `module_private_reopen_error_fixture.w` |
| `a 'module private' file cannot take the name of an existing namespace ('lib.shapes')` (W0449) | `module_private_taken_error_fixture.w` |
| REPL: `'module private' is a file-level directive; the REPL has no file to make private` (W0448) | `repl_test` |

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
- Privacy in the tools. `private` inside a namespace body needs no PG
  rule (the body is free-form). The `module private` line reads as a
  global declaration (type `module`, name `private`), and `export_decl`
  accepts every declaration kind, not only functions. A fixture that
  writes `private` at the top level does not parse under `w.pg`, so it
  lives in `tests/diagnostic_inputs/` like the other unparseable inputs.
  `wfmt` formats a `module private` file like any other file.
- `w symbols` shows a private name under its qualified name and says who
  it is private to: `"private_to": "geo"` (or the module's name) in the
  JSON records, `(private to geo)` in the text listing. Exported names
  of a `module private` file are listed unqualified, as before.
- The REPL accepts `private` inside a `namespace` entry and enforces it
  for later entries. It rejects `module private` (an entry is not a
  file) and a top-level `private`.

## Staging

1. **This slice.** Blocks, qualified names, nested namespaces, `using`,
   enclosing-scope lookup, the diagnostics above, REPL and tooling
   support.
2. **Privacy (landed).** `private` namespace members and the opt-in
   `module private` directive with `export`, as described under
   [Privacy](#privacy). `lib/passwd.w` opted in as the proof: its eight
   lookups are exported, its path constants and line/field helpers are
   private (`lib.passwd.passwd_line_usable`, ...), and its three
   importers (`tools/stat.w`, `lib/shell_commands.w`,
   `lib/passwd_test.w`) compile unchanged. Left for later stages:
   private generics (stage 3), a host-export spelling for `module
   private` files (stage 7), and opting more of `lib/` in. Nothing in
   `w.w`'s import graph can opt in until the pinned seed understands the
   directive (`SEEDS` bump).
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
7. **Host exports in `module private` files.** A spelling for "host
   export" that does not depend on the kind of file (`@export`, next to
   `@section` and `@weak`), after which plain `export` could mean "part
   of the module's interface" everywhere. Also a lint that reports a
   top-level name no other file uses in a module that has not opted in,
   as the migration aid for the rest of `lib/`.
