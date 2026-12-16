# Template strings (f-strings)

`f"..."` literals are expressions producing a `string` value (the two-word
`{data_ptr, length}` descriptor, see `docs/projects/arrays_slices_strings.md`):

```
int count = 42
string s = f"total: {count} items"        # "total: 42 items"
string t = f"sum={count + 1} {{literal}}" # "sum=43 {literal}"
```

## Lexing: chunk mode

The compiler is single-pass with no AST, so the embedded expressions must be
compiled by the ordinary `expression()` rule while the literal is being read.
The tokenizer therefore delivers an f-string in *chunks* instead of one token:

- When the identifier scan has consumed a lone `f` and the next character is
  `"`, the tokenizer fuses the quote and calls `take_template_chunk()`
  (`compiler/tokenizer.w`). The resulting token is the raw literal text up to
  and **including** its terminator: the closing `"` (final chunk) or a single
  `{` (an embedded expression follows).
- `grammar/template_string.w` decodes and appends the chunk, then — if the
  chunk ended at `{` — calls `get_token()` and `expression()`, which consume
  tokens normally from the stream inside the braces. After the expression the
  current token must be `}`; the grammar then calls
  `get_token_template_chunk()`, which replaces the current token with the next
  chunk, scanning from the character right after the `}`.

No persistent tokenizer mode flag is needed: chunk scanning happens only when
the tokenizer sees `f"` or when the grammar explicitly asks for the next
chunk. Nested f-strings inside embedded expressions therefore work by plain
recursion (`f"outer {f"inner {x}"}"` is covered by a test).

The braces hold plain W source, so string literals inside them are written
with **unescaped** quotes, as in Python 3.12: `f"{name(d, c"x")}"`. A
C-style escaped quote there (`f"{name(d, c\"x\")}"`, which code generators
tend to emit) is rejected with `unexpected '\' outside a string literal;
inside f-string braces write nested quotes unescaped` (a backslash outside a
literal is never W; it used to surface as `Cannot find symbol: 'c'`).

### Escapes

- `{{` and `}}` are literal braces. The tokenizer keeps them doubled in the
  chunk token (so a chunk-terminating single `{` stays unambiguous) and the
  grammar collapses them while decoding. A single `}` in literal text is a
  compile error (`single '}' in template string; use '}}'`), like Python.
- All `s"..."` escapes work in chunks: `\n`, `\t`, `\r`, `\0`, `\xHH`,
  `\uHHHH`, `\UHHHHHHHH`; a backslash escapes any other character (so `\"`
  and `\{` also work). Decoding is shared with `grammar/string_literal.w`
  (`string_hex_value`, `string_append_utf8`).
- Chunks are UTF-8 validated like `"..."`/`s"..."` literals.
- Reaching end of file inside an f-string reports
  `unterminated template string literal` (unlike the legacy string forms,
  which have no EOF check).

## Lowering

Each literal lowers to calls into `structures/string.w`:

```
b = __w_template_new()                 # string_builder
__w_template_bytes(b, chunk, length)   # literal chunk (length-explicit, so \0 survives)
__w_template_int(b, value)             # int-like expression
__w_template_cstr(b, value)            # char* expression
__w_template_str(b, value)             # string expression
result = __w_template_finish(b)        # -> string descriptor, frees the builder struct
```

Chunk bytes are emitted into the code stream behind a `call` (the same trick
as `c"..."` literals). The `__w_template_*` wrappers keep the compiler out of
the user namespace; they sit on new public helpers `string_append_bytes`,
`string_append_string` and `string_builder_to_string` (the descriptor shares
the builder's data buffer; `__w_template_finish` frees only the builder
struct, the bytes belong to the resulting string).

Everything is plain word-sized function calls, so x86 and x64 work from the
same lowering (`./wbuild template_string_test` / `template_string_64_test`).

## Supported expression types

- **int-like**: `int`, fixed-width ints, `char`, `bool`, enums — appended via
  `itoa`, so `char` and `bool` print numerically (`'A'` → `65`, `true` → `1`;
  `{c:c}` asks for the character, see below).
- **`char*`** — appended as a NUL-terminated C string (`var` values render
  through `__w_var_to_cstr` and append the same way). `&c` of a `char`
  lvalue (`{&e[1]}` with `char* e`) is a `char*` here too, as in `print`;
  it used to render the address as a decimal integer.
- **`string`** — appended by descriptor length (embedded NUL bytes survive).
- **`float32`** — the shortest text that parses back to the same value
  by default (`{f}`: `0.1`, `3.0`, `1e+20`, Python's repr spelling), or
  exactly `.N` fraction digits correctly rounded (ties to even) with a
  precision; both through `lib/float_text.w`. `float64` on the 64-bit-word targets through its own on-demand module
  (`structures/template_float64.w`: `structures/string.w` is compiled on
  every target, including by the seed, so it cannot mention `float64`).

Anything else — structs, non-char pointers, `map`/`set`/`list`,
arrays/slices, `void`, bare function names — is a compile error:
`unsupported template string expression type: 'T'`. The type
classification is shared with `print`, var boxing and the prelude's
int-like checks (`value_class` in `grammar/print_builtin.w`).

## Format specs: `{value:spec}`

After the embedded expression, a `:` starts a format spec running to the
closing `}` — the Python mini-language subset

    [[fill]align][0][width][.precision][type]

- `align`: `<` left, `>` right, `^` center, `=` sign-aware (padding goes
  between a leading `-`/`+` and the digits). Numbers align right by
  default, text left. `fill` is one printable ASCII character before the
  align character (`{n:*>6}`).
- `0` before the width selects `0` fill with `=` alignment (`{n:06}` →
  `-00042`); numeric values only.
- `width` counts UTF-8 codepoints and never truncates.
- `.precision` is float-only: the number of fraction digits (`{f:.3}`).
- `type`: `d` decimal, `x`/`X` hex, `o` octal, `b` binary (int-likes;
  the radix types render the word's bits as unsigned, so `{-1:x}` is
  `ffffffff` on the 32-bit targets, the C `%x` rule rather than
  Python's `-1`), `c` the value as a character (a codepoint, UTF-8
  encoded; a negative `char` is emitted as the raw byte it holds), `s`
  text, `f` float.

Mismatches are compile errors naming the spec:
`invalid template string format spec 'x': a text value takes type s`
(also: `precision needs a float value`, `zero padding and '=' alignment
need a numeric value`, and the grammar summary for anything unparsable).
The spec is read raw (`template_take_spec`): after `expression()` stops at
the `:` token, the characters up to `}` become one token, so specs never
go through the ordinary tokenizer. A ternary inside the braces still
works — `conditional_expr` consumes its own `:` — and an empty spec
(`{n:}`) is the plain rendering.

Spec'd values lower to `__w_template_fmt(b, value, kind, width,
precision, fill << 8 | align)` (int-likes, text), floats to
`__w_template_float` / `__w_template_float64(b, value, width, precision,
flags)`; all of them pad through `__w_template_pad`. The bare `{value}`
of an int-like or text value keeps the original one-argument helpers.

## An f-string where a `char*` is expected

The builder's buffer is always NUL-terminated, so an f-string literal
decays to its data pointer wherever a `char*` is expected (argument,
assignment, return, initializer), exactly like a plain `"..."` literal —
see `docs/projects/arrays_slices_strings.md`. `puts(f"x={x}")` works
without `.data` or `cstr()`.

## On-demand runtime import

`structures/string.w` is not auto-imported. The lowering uses the shared
deferred-runtime facility (`grammar/lazy_runtime.w`, also used by print,
var and the json codec): call sites emitted before the
module exists go through per-helper backpatch chains (same encoding as the
`'U'` symbol chains — the chains live outside the symbol table because
`function_definition`'s scope truncation would drop a forward declaration),
and the drivers call `template_string_finish_import()` at a top-level
boundary: `link_impl` (`compiler/compiler.w`), the REPL (`repl.w`) and wdbg
(`debugger/wdbg.w`). When the program imports `structures.string` itself, the
helpers resolve directly through the symbol table and no chain is created.

## Parser generator

`parser_generator_w_test` parses every tracked `.w` file with a parser
generated from `tests/parser_generator/w.pg`. The shared `string` matcher
(`pg_lexer_matcher_string` in `libs/extras/parser_generator/lexer.w`) now
recognizes `f"` and hands off to `pg_lexer_match_template_string`, which
consumes the **entire** literal (embedded braces, nested strings and char
literals inside expressions, `{{`/`}}` pairs) as one STRING token, keeping
the lex round-trip lossless. Token matching is longest-match, so the STRING
span always beats the `f` identifier. No `w.pg` grammar rule changes were
needed; a comment there records the arrangement.

Limitation: the PG lexer skips quoted runs inside embedded expressions
without brace tracking, so a *nested* f-string that itself embeds `{...}`
(e.g. `f"{f"{x}"}"`) is not lexed as one token. The compiler itself handles
such nesting fine; just don't use it in tracked files, or extend the matcher.

## Seed constraint

All implementation files (`compiler/tokenizer.w`, `grammar/template_string.w`,
`structures/string.w`, ...) are compiled by the committed seed, so they use
only pre-existing syntax. F-string syntax itself appears only under `tests/`.

## Tests

- `tests/template_string_test.w` (`template_string_test`,
  `template_string_64_test`; also in `build.json` and `tools/test_map.w`):
  plain/empty literals, int/char*/string interpolation, operators, calls,
  adjacent expressions, escaped braces, `\x`/`\u`/raw UTF-8 chunks, char,
  bool and enum values, f-string as call argument, nesting, map indexing.
- Error fixtures (x86 target only, arch-independent):
  `template_string_error_fixture.w` (unsupported type),
  `template_string_unterminated_fixture.w` (no closing quote),
  `template_string_unterminated_expr_fixture.w` (unclosed `{`),
  `template_string_stray_brace_fixture.w` (single `}`).
- `tests/template_format_test.w` (x86, x64, arm64 and wasm twins): every
  spec element, float32 values, the spec error fixtures
  (`template_format_*_fixture.w`); `tests/template_format_float64_test.w`
  (x64 only) covers float64.

## string -> char* interop (the #146 seam)

f-strings produce `string` descriptors while much of the ecosystem
(`structures/json.w`, `lib/process.w`, `lib/lib.w`) takes `char*`. The
escape hatch is `cstr(s)` (`lib/utf8.w`): a **borrowing** view — it
asserts the descriptor's data is NUL-terminated with no interior NULs
and returns `s.data` directly, so the pointer lives exactly as long as
the string's buffer and must not be freed independently. For an owned
copy, compose `strclone(cstr(s))`.

Ownership note for f-string results: `__w_template_finish` frees the
builder struct but the returned descriptor (2 words) and its data
buffer belong to the caller. On one-shot CLI exit paths, letting
process exit reclaim them is fine (see `w_toolchain_mcp.w`'s `call`, moved out of this repo in July 2026,
usage); in long-running servers, prefer builders you `string_free`, or
free `cstr(s)`'s result via the data pointer when done.
