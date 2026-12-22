# Safe mode adoption

This is the record of putting existing library code under `--safe`
(issue #933, `docs/projects/rust_gap_plan.md` Workstream A): what was
ported, how many `unsafe:` blocks it took, and every place the checked
subset got in the way. The language rules themselves are in
`docs/projects/safe_mode.md`; the soundness arguments are in
`docs/projects/safe_mode_contracts.md`.

## What is checked

| Module | Checked sources | Lines | `unsafe:` blocks | Still unchecked |
|---|---|---:|---:|---|
| Content-Length framing | `lib/framing_scan.w`, `lib/framing_checked.w` | 163 + 179 | 0 | `lib/framing.w` (230 lines): the raw-pointer API its 7 importers call |
| JSON | `structures/json_scan.w`, `structures/json_checked.w` | 229 + 205 | 0 | `structures/json.w` (716 lines): the value tree, the tree parser and the serializer |
| Process arguments | `tests/safe_args_tool.w` (a checked command-line tool) over the audited `lib/safe_args.w` | 138 | 0 | nothing: `lib/safe_args.w` (36 lines) is audited runtime, pinned in `compiler/safe_runtime.w` |

Lines are file lines, comments included. Before the port `lib/framing.w`
had 262 lines and `structures/json.w` 791.

Both ports follow the same shape, described under "One source, two
instantiations" below: the code that reads untrusted bytes is written
once, is compiled under `--safe` for checked programs, and is the same
code the existing unchecked API runs. Neither existing module changed
behaviour, and no existing test was changed except
`lib/framing_test.w`, which gained one test.

### Framing

- `lib/framing_scan.w` holds the header parsers: finding the blank line
  that ends a header block, matching `Content-Length` without regard to
  case, parsing its value against a size cap, and the header-length cap.
  They are generic over the byte sequence and return scalars only.
- `lib/framing.w` keeps its API and its `frame_reader` struct, and calls
  the parsers with its `char*` buffer.
- `lib/framing_checked.w` is the checked counterpart: `frame_stream`
  owns a `WBuffer[byte]`, reads through `lib/safe_foreign.w`, calls the
  same parsers with a borrowed `ref byte[]` view, and hands each message
  body back as an owned `WByteString`. `frame_send` writes one.

Tests under `--safe`: `safe_framing_runtime_test` checks and compiles
`tests/safe_framing_runtime_fixture.w` (311 lines) with `--safe` for x86
and x64, runs both under the debug allocator, repeats that with
`--ast-required --no-regs --no-inline` and `--ast-required --inline`,
and cross-compiles for win64, arm64_darwin and arm64;
`safe_framing_arm64_runtime_test` runs the arm64 binary under qemu;
`safe_opt_diff_test` compiles the fixture under every optimization
configuration and compares the runs. The fixture covers the parsers,
a three-message round trip over a pipe including a 10,000-byte body,
incremental reads, every error path and the allocation balance.
`lib/framing_test.w` keeps exercising the same parsers through the raw
API in default mode.

The fixture has five `unsafe:` blocks, each with a comment: one holds
the test's string literals (entry 6 below), two create and close the
pipe (entry 10), two read the debug allocator's live count (entry 11).

### JSON

- `structures/json_scan.w` holds the scanner half: whitespace, the
  `true`/`false`/`null` literals, `\uXXXX` escapes with surrogate pairs,
  the simple escapes, UTF-8 encoding of a code point, the number
  grammar, and integer conversion with saturation.
- `structures/json.w` keeps `json_value`, `json_parse`,
  `json_stringify` and the rest of its API, and calls the scanners with
  the parser's `char*` input.
- `structures/json_checked.w` is what a checked program gets today:
  `json_document_valid` (the accept/reject decision of `json_parse`,
  with the same nesting limit), and a cursor over the text
  (`json_value_end`, `json_object_member`, `json_array_element`,
  `json_string_decode`, with `json_number_int` from the scanners). There
  is no checked value tree.

The value tree is not ported. Three constructs block it, and each is
recorded below: an owned type cannot contain itself (entry 14), no
checked map owns its values (entry 15), and `structures/json.w` is part
of the compiler's own import graph, which the seed compiles with the
streaming front end (entry 3).

Tests under `--safe`: `safe_json_runtime_test` checks, compiles and
runs `tests/safe_json_runtime_fixture.w` (185 lines) the same way as
the framing fixture, and `safe_opt_diff_test` includes it. The fixture
validates a 74-document corpus (`tests/safe_json_corpus.w`) against
expected verdicts, and covers the nesting limit, unterminated views,
number conversion, string decoding and cursor navigation.
`tests/safe_json_scan_test.w` runs in default mode and compares the
checked reader with `json_parse` on every corpus document and every
prefix of it, on each document at nesting limits 0 to 6, and on decoded
strings and integer values: 1,245 comparisons.

The fixture has two `unsafe:` blocks (the debug allocator's live count,
entry 11) and the corpus two (its string literals, entry 6).

## How checked and unchecked code mix

These are the rules as the compiler enforces them today, each confirmed
with a small program during the port.

1. Under `--safe` every function in a source the checker does not trust
   is checked. A raw pointer in a signature is rejected: `safe:
   unsupported type or reference-bearing aggregate`.
2. Checked types are checked without the flag too, and the checking
   spreads. A function that calls a callee with checked parameters, or
   holds a local of a struct with a checked field, is checked itself,
   and then its own raw-pointer parameters are rejected with the same
   diagnostic. An unchecked function therefore cannot call a checked
   contract directly, in any mode.
3. Only an audited source bridges the two: a file pinned in
   `compiler/safe_runtime.w`, or a module imported with an attestation
   (`import m unsafe "<sha256>"`). The trust covers that file alone, not
   what it imports.
4. A program that contains any checked type cannot be compiled with
   `--streaming` (`checked pointers require the retained frontend`) or
   `--bounds=off` (`safe: checked pointers require bounds checks`), and
   is rejected for `arm64_android` and `arm64_ios` (`safe: only Linux
   x86, x64 and arm64, win64, arm64_darwin and wasm targets are
   supported`). An attested import also turns on the allocator
   provenance registry for the whole program.
5. A contract-annotated module compiles and behaves the same with and
   without `--safe`: both fixtures above are built and run both ways by
   their test targets, and `safe_opt_diff_test` compares the builds.

Rule 2 is what decides the shape of a port. A module with unchecked
callers cannot simply gain contracts on its existing functions: every
caller would become checked.

### One source, two instantiations

The pattern both ports use, for a library that serves checked and
unchecked programs:

- The code that interprets untrusted bytes is written once, as generic
  functions over the byte sequence: `int frame_header_end[T](T bytes,
  int length, int start)`. It touches `bytes` only by indexing, masks
  each byte with `& 255` (a `byte` and a `char` are signed), and in
  these two ports takes and returns scalars. It declares no raw pointer
  types, globals, named constants or string literals, because checked
  code has none of those (entries 1, 5 and 6).
- The existing module instantiates it with `char*`. Nothing about that
  module's API, targets or front end changes, so it still builds with
  the seed, with `--streaming`, and for `arm64_android`.
- A new `*_checked.w` module instantiates it with `ref byte[]` and
  supplies checked storage and I/O. Under `--safe` each index is
  bounds-checked, so a parser bug that would read past the buffer traps
  instead (exit status 255 in the experiment that confirmed it).

What the pattern buys: the parsing logic exists once, the checked
instantiation is the same text the unchecked API runs, and a
differential test over both is cheap to write. What it costs: a parser
that produces two values encodes them in one integer, is called twice,
or takes its out-parameter as a second type parameter (entry 7); and
storage and I/O are written twice, once per world.

### The attested façade, and why it was not used

The alternative keeps one implementation with checked contracts and
puts an attested module in front of it that offers the old raw API. It
was prototyped for `lib/framing.w` and works, but was rejected for both
modules:

- `tools/wexec_main.w`, the build executor, imports `lib/framing.w`
  through `lib/json_rpc.w` and is compiled for `arm64_android`
  (`wexec_android`, `android_build_tools_compile_test`). Checked types
  are rejected for that target (rule 4).
- `structures/json.w` is compiled by the seed with the streaming front
  end, which rejects checked types (rule 4).
- The attested file cannot import an unchecked helper such as
  `lib/mem.w` (rule 3), and legacy callers that relied on the old
  module's transitive imports stop compiling.

It remains the right tool where a module has no unchecked callers on
unsupported targets and wants a single implementation.

## Arguments for checked programs

A checked program reads its arguments through `lib/safe_args.w`. The
module defines `main`, copies the argument vector into a
`WOwnedBuffer[WByteString]`, and lends it to the function the program
defines, `int safe_main(ref WArgs* args)`. The rules for users are in
`docs/projects/safe_mode.md` ("Command-line arguments") and the
soundness argument in `docs/projects/safe_mode_contracts.md` ("Audited
process entry").

`tests/safe_args_tool.w` is the checked command-line tool
that shows it working: 138 lines, no `unsafe:` block, four subcommands.
`sum` and `echo` use only the arguments, `json` passes each argument to
`structures/json_checked.w`, and `frames` reads Content-Length messages
from standard input through `lib/framing_checked.w`. `safe_args_test`
compiles it with `--safe` and asserts its output for 14 argument
vectors; `safe_args_runtime_test` builds it for every supported target.

The mechanism needed one pin in `compiler/safe_runtime.w` and two rules
in `compiler/safe.w`, both in `safe_check_finish`:

- A function declared in an audited source and defined by the program
  must have the declared contract (`safe: definition disagrees with its
  audited declaration`). Without it, `int safe_main(own WArgs* args)`
  compiled and released the arguments twice.
- `main` cannot take or return a checked pointer (`safe: main cannot
  take or return checked pointers`). This closes a hole that predates
  the unit: `int main(own WByteString* text)` compiled under `--safe`
  with no `unsafe:` and released the address the startup code passed.

Two other designs were tried or considered and not used. An accessor
that checked code calls (`safe_args()`) needs the startup code to save
`argc` and `argv`, which means editing `lib/lib.w` and each target's
startup shim, all pinned, plus an allowlist entry. An attested module
(`import lib.safe_args unsafe "<sha256>"`) needs no pin, but its
`main(int, int)` takes only scalars and is therefore callable from
checked code with any address, and the import turns on the allocator
provenance registry.

## Checked share

`bin/wsafe_share` (`tools/wsafe_share.w`; build it with `./wbuild
wsafe_share`) reports how much of the tree is compiled under `--safe`.
`./wbuild safe_share` runs it, and is part of `tests`. On this tree it
prints, under a `### Checked share` heading:

| Sources | Files | Code lines | `unsafe:` blocks | Per 1000 lines |
|---|---:|---:|---:|---:|
| Libraries and tools | 5 | 483 | 0 | 0.0 |
| Tests and fixtures | 25 | 2056 | 48 | 23.3 |
| All | 30 | 2539 | 48 | 18.9 |

29 build targets compile or check 54 roots under `--safe`. Not counted,
because the checker trusts them: 58 audited runtime files and 2 attested
modules.

`--files` adds a row per counted file with one target that checks it.
The output is Markdown and short enough for a CI job summary: a job
that runs `./wbuild wsafe_share` and then `bin/wsafe_share --files >>
"$GITHUB_STEP_SUMMARY"` publishes it. That workflow step is not in
`.github/workflows/ci.yml` yet.

What the numbers mean:

- A source is counted when some build target has a step that runs the
  compiler with `--safe`, to compile or to `check`, on a root whose
  import closure (`bin/wv2 deps`) contains it. A step marked
  `expect_fail` is a rejection fixture and is skipped.
- Sources the checker trusts are not counted: the audited runtime pinned
  in `compiler/safe_runtime.w`, and modules a program imports with an
  attestation.
- Code lines are lines that are neither blank nor comments. An `unsafe:`
  block is a code line that begins with `unsafe:`.
- "Tests and fixtures" are sources under a `tests/` directory or named
  `*_test.w` or `*_fixture.w`; everything else is "Libraries and tools".

What it does not see: a compile that a test program starts itself (the
`safe_*_test` drivers write and compile several hundred generated
sources, and `safe_opt_diff_test` recompiles every runtime fixture),
because those are not manifest steps; and checked types compiled
without the flag.

The row to move is "Libraries and tools". It holds five files: the
framing and JSON scanners and their checked readers described above,
and `lib/safe.w`. On the tree before this work the same report gave
1 file and 11 code lines for that row (`lib/safe.w` alone), and 22
files, 1512 code lines and 39 `unsafe:` blocks (25.8 per thousand)
overall.

## Friction log

Each entry: what was wanted, the diagnostic, the workaround used, and
the issue that owns it. "new" means none of #697, #698, #699 or #712
covers it.

1. **A raw pointer in a checked signature.** Wanted: keep `char*`
   parameters on a module's existing functions while checking their
   bodies. `safe: unsupported type or reference-bearing aggregate`.
   Workaround: the generic instantiation pattern above. Owner: #698.
2. **Unchecked callers of a checked contract.** Wanted: call
   `int length_of(ref byte[] bytes)` from a function that also takes a
   `char*`. Same diagnostic, reported at the caller's raw parameter,
   with or without `--safe`. Workaround: none inside one function; only
   an audited source can sit between the two. Owner: #698.
3. **Checked types limit the whole program.** Wanted: one framing
   implementation for every importer. `checked pointers require the
   retained frontend` under `--streaming`; `safe: checked pointers
   require bounds checks` under `--bounds=off`; `safe: only Linux x86,
   x64 and arm64, win64, arm64_darwin and wasm targets are supported`
   for `arm64_android` and `arm64_ios`. Workaround: keep the unchecked
   module free of checked types. Owner: #712 for the targets; new for
   the streaming front end, which goes away when the seed stops
   compiling with it.
4. **Trust stops at the audited file.** Wanted: an attested module that
   calls `mem_copy`. Importing `lib/mem.w` from it fails under `--safe`
   with entry 1's diagnostic, reported at `lib/mem.w:39:21`.
   Workaround: copy the loop into the attested file. Owner: #698.
5. **No named constants.** Wanted: `const int
   frame_default_max_body_bytes = 67108864` and an `enum` of error codes
   in checked code. `safe: global
   storage is not supported` for the constant; `safe: global and
   function values are not supported` at a use of an enum member.
   Workaround: a function per constant (`frame_default_body_limit()`).
   Owner: new.
6. **No checked byte-string literal.** Wanted: pass `"Content-Length"`
   to a `ref byte[]` parameter. `function 'first' argument 1 has
   incompatible checked slice types: expected 'ref byte[]', got 'string
   value'`; `b"..."` does not exist (`Cannot find symbol: 'b'`).
   Workaround in library code: compare byte by byte against character
   constants (`frame_length_name_char`, `json_word_char`). Workaround in
   tests: one `unsafe:` block around a function that indexes a literal.
   Owner: #697.
7. **Out-parameters in shared code.** Wanted: a parser that returns a
   position and a value, written once for both instantiations. An
   out-parameter is `int*` in one and `refmut int*` in the other, so it
   needs a type parameter of its own (`int scan[T, O](T bytes, int at,
   O out)`), and the checked caller must bind the reference to a typed
   local first: passing `&value` directly infers a raw pointer and fails
   with `safe: an address must initialize a checked reference`. This was
   found after the two ports, which use scalar encodings and a second
   call instead (`frame_content_length` is called once for the header
   and once for the body length; `json_scan_number` returns `end * 2 +
   is_float`). Owner: new (inference of a checked reference from an
   address argument).
8. **`check --safe` on a library.** Wanted: `bin/wv2 check --safe
   lib/framing_checked.w`. `safe: main requires a checked
   implementation`, reported at `lib/lib.w:1:1` with an excerpt of line
   1 of `lib/framing_checked.w`. `structures/json_checked.w` checks
   clean the same way; the difference is whether the closure imports
   `lib/lib.w` explicitly. Workaround: check a three-line root that
   imports the library and defines `main`. Owner: new (tooling; also in
   `docs/projects/ai_tooling_next_steps.md`).
9. **`unsafe:` cannot fill a checked buffer or return.** Wanted: a test
   helper that copies a literal into a `refmut byte[]`, and an early
   return from inside a block. `safe: unsafe blocks cannot manipulate
   checked pointers`; `safe: unsafe blocks cannot transfer control or
   defer work`. Workaround: a scalar accessor (`wire_char(which,
   index)`) whose `unsafe:` block assigns a local. Owner: #698.
10. **No audited descriptor lifecycle.** Wanted: `pipe`, `open` and
    `close` in a checked test or tool. `safe: runtime call has no
    audited ownership contract`. `lib/safe_foreign.w` reads and writes a
    descriptor but nothing creates or closes one, so `frame_stream`
    takes a descriptor number and leaves closing to the caller.
    Workaround: `unsafe:` blocks in the fixture. Owner: #698.
11. **Diagnostics and assertions are raw runtime calls.** Wanted:
    `lib/assert.w`, `print` and the debug allocator's counters in a
    checked test. `safe: runtime call has no audited ownership contract`
    for `assert_equal`; `safe: unsupported expression operation` for
    `print("...")`. A checked test cannot use `lib/testing.w`; the
    fixtures return a numbered exit status instead. Workaround: exit
    statuses, and `unsafe:` around the allocator counters. Owner: #698
    for the calls; new for a checked test harness.
12. **No bulk operations on audited buffers.** Wanted: read from a
    descriptor into a buffer's spare capacity, drop a consumed prefix,
    append a slice to a `WBuffer[byte]`. `WBuffer` has per-element
    `push`, `pop`, `get` and `set`, `clear`, and whole-buffer views, and
    `foreign_read` needs a `refmut byte[]` of existing elements.
    Workaround: `frame_stream_fill` reads into a 4,096-byte stack array
    and pushes byte by byte, and compacts by copying through
    `buffer_view_mut` and popping the tail. Owner: #697.
13. **`byte` is signed.** Wanted: compare input bytes with values above
    127. A `byte` read through a slice sign-extends (0xC3 reads as -61).
    No diagnostic; the JSON fixture failed until every read was masked.
    Workaround: `& 255` at each read (three places in
    `structures/json_checked.w`, and throughout the scanners). Owner:
    new.
14. **No recursive owned types.** Wanted: a checked `json_value` whose
    array and object variants own child values. A struct with an
    `optown node* next` field of its own type is rejected: `safe:
    checked pointers in aggregates require one named shared-reference
    group`; `docs/projects/safe_mode.md` states that recursive
    ownership type cycles are not supported. Workaround: none; the tree
    stays unchecked and checked programs get a cursor over the text.
    Owner: #697.
15. **No checked map that owns its values.** Wanted: a string-keyed map
    from member name to owned child value, for JSON objects. `WMap`
    and `WKeyedMap` values must be sized and pointer-free (`WKeyedMap`
    can own its keys, `WMap` keys are integral). Workaround: none;
    `json_object_member` scans the text for a key. Owner: #697.
16. **Scanning needs a terminator the type does not carry.** Wanted: run
    the shared scanners, written for NUL-terminated `char*`, on a
    `ref byte[]` whose length is known. The scanners stop at a 0 byte,
    so the checked reader requires one at the end of the view
    (`json_text_terminated`) and a caller copies its text to add it. A
    view without one traps in the bounds check instead of reading on.
    Workaround: the copy. Owner: new (the shared scanners follow the
    unchecked API, which has a terminator and no length).

17. **A checked tool has no text of its own.** Wanted: compare an
    argument with `"sum"` and print a usage line. Entries 6 and 11
    together leave a checked program without literals or `print`: the
    tool compares command names byte by byte (`word_is(command, 's',
    'u', 'm', 0, 0, 0)`), prints with `put_char`, and reports misuse by
    exit status alone. Workaround: as described. Owner: #697 for the
    literal; #698 for output.
18. **The environment is not readable.** Wanted: `getenv` in a checked
    tool. `lib/safe_args.w` lends the arguments only. Workaround: none
    without `unsafe:`. Owner: new (the same module can lend a second
    buffer once the entry contract carries it).
19. **`check --safe` accepts a program with no `safe_main`.** A program
    that imports `lib.safe_args` and defines no `safe_main` checks
    clean and fails only when compiled (`function 'safe_main' is
    declared but never defined`). Owner: new (tooling).

## Findings outside the checker

- **`Content-Length` caps below 10.** The overflow guard in the
  framing parser, `if (value > (limit - digit) / 10)`, accepts a
  one-digit length above a cap smaller than 10: with a body cap of 5,
  `Content-Length: 6` is accepted. The original `lib/framing.w` and the
  shared parser behave identically here (the port preserved it), and no
  caller sets a cap that small. Fixing it is a behaviour change and was
  left alone; the fixtures use caps of 11 and above.
- Tooling friction met during the port (`wtest`'s cached import
  failures, `wtest --available` and qemu, the excerpt of entry 8) is in
  `docs/projects/ai_tooling_next_steps.md`.

## Porting the next module

1. List the module's importers and the targets and front ends they are
   built for (`bin/wtest why`, `build.base.json`). If any is seed-built,
   streaming, `arm64_android` or `arm64_ios`, the existing file must
   stay free of checked types.
2. Move the byte-reading logic into a `*_scan.w` file as generics over
   the sequence, with scalar results or an out-parameter that is a type
   parameter of its own (entry 7). Rewire the existing module onto it
   and run its existing tests unchanged.
3. Write `*_checked.w` with checked storage over the same scanners.
4. Add `tests/safe_<name>_runtime_fixture.w` (a `--safe` program whose
   exit status names the failed check) and
   `tests/safe_<name>_runtime_test.w` (the `# wbuild: step=` lines that
   check, compile and run it; copy `tests/safe_framing_runtime_test.w`).
   List the fixture and the new sources in `tests/safe_opt_diff_test.w`'s
   `deps=`.
5. Add a default-mode differential test where the two instantiations
   can disagree in more than bounds checks.
6. Count the `unsafe:` blocks, justify each in a comment, and add the
   friction met here.
