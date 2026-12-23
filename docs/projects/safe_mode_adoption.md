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
| DEFLATE decoding | `libs/extras/compress/inflate_scan.w`, `libs/extras/compress/inflate_checked.w` | 557 + 148 | 0 | `libs/extras/compress/inflate.w` (247 lines): the raw-pointer API and the output buffer it grows. The decoder itself is all in the checked source |

Lines are file lines, comments included. Before the port `lib/framing.w`
had 262 lines, `structures/json.w` 791 and
`libs/extras/compress/inflate.w` 691.

The ports follow the same shape, described under "One source, two
instantiations" below: the code that reads untrusted bytes is written
once, is compiled under `--safe` for checked programs, and is the same
code the existing unchecked API runs. No existing module changed its
API or its results. The existing tests were left alone except
`lib/framing_test.w`, which gained one test, and
`libs/standard/archive/zip_test.w` and `tar_test.w`, whose leak checks
freed the constant-table caches `inflate.w` no longer has.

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

### DEFLATE

- `libs/extras/compress/inflate_scan.w` holds the whole RFC 1951
  decoder: the bit reader, the canonical Huffman construction and
  decode, the stored, fixed and dynamic blocks, and the match copy. It
  is generic over four things and names no pointer type: the input
  bytes, the output bytes, and two pointer-free records passed as type
  parameters (`inflate_state*` or `refmut inflate_state*`), one holding
  the position and limits, one the code tables as fixed arrays. The
  decoder is resumable: `inflate_step` returns when the stream ends,
  when an error is found, or when the caller's output buffer is full,
  and the caller makes room and calls it again.
- `libs/extras/compress/inflate.w` keeps `inflate`, `inflate_ex`,
  `inflate_ex_limit`, `inflate_window`, its result type, its error
  codes and strings, and the table accessors `deflate.w` uses. What is
  left in it is the loop that grows a `string_builder` each time
  `inflate_step` reports a full buffer.
- `libs/extras/compress/inflate_checked.w` is the checked counterpart:
  `inflate_bytes(ref byte[] input, int max_output)` returns an owned
  `WByteString` with the error code and the input length consumed,
  `inflate_bytes_window` decodes one piece of a stream against a preset
  window, and `inflate_into` decodes into a `refmut byte[]` the caller
  owns. Nothing of the decoder was left out of the checked subset.

In the checked build every input byte read, every index into the code
length, count and symbol tables, every byte a match copies from the
window and every output write is bounds checked. In the unchecked
build the tables are bounds checked too, because they are fixed arrays
in a record, which W checks in every mode; before the port they were
`malloc`ed `int*` blocks.

Three things changed shape to fit the checked subset, and the
unchecked decoder runs the new shape as well:

- The constant tables of RFC 1951 (length and distance bases and extra
  bits, the code length order) were parsed from string literals into
  global caches. Checked code has neither (entries 5 and 6), so they
  are computed: `inflate_length_base(symbol)` and its four siblings are
  a few arithmetic lines each, compared with the RFC's tables by
  `tests/safe_inflate_diff_test.w`.
- The fixed block's Huffman tables were built once and cached in a
  global. Its codes are now decoded by arithmetic on the 7, 8 or 9 bits
  read (`inflate_fixed_literal`), and the same test decodes every
  symbol both ways.
- The output was a `string_builder` the decoder appended to and copied
  matches inside. It is now a buffer the caller owns, which is what
  lets one decoder serve a growing unchecked buffer and a fixed checked
  window.

**Error contract.** A malformed, truncated or oversized stream is
reported as one of six codes (`inflate_bad_btype_error()` 1,
`inflate_bad_stored_len_error()` 2, `inflate_bad_huffman_error()` 3,
`inflate_bad_distance_error()` 4, `inflate_truncated_error()` 5,
`inflate_too_large_error()` 6), the same code `inflate.w` reports for
the same bytes, with no output and 0 bytes consumed. No input makes
the checked decoder trap: every length, distance and table size the
stream supplies is validated before it is used as an index, so a
bounds trap would be a decoder bug, and the differential test below
would not reach its last line. `max_output` bounds the output before
it is produced; negative means unbounded.

Tests under `--safe`: `safe_inflate_runtime_test` checks, compiles and
runs `tests/safe_inflate_runtime_fixture.w` (267 lines) the same way as
the framing fixture, and `safe_opt_diff_test` includes it. The fixture
decodes a 37-stream corpus (`tests/safe_inflate_corpus.w`: the six
streams of `tests/compress/deflate_corpus.txt`, 13 more well-formed
ones covering stored, fixed, dynamic and multi-block streams, 13
malformed ones and 5 pieces of longer streams), every prefix of the
well-formed ones, every single-bit flip of the short ones, pieces
against their windows, and three streams it builds itself that are 206
to 207 kilobytes long with matches at distance 300 and 32,768, which
cross the reader's window several times. `tests/safe_inflate_tool.w`
(34 lines, no `unsafe:` block) is a checked filter from standard input
to standard output.

`tests/safe_inflate_diff_test.w` runs in default mode, for x86 and
x64, and holds both decoders: for each input it requires the same
error code, the same number of bytes consumed and the same output
bytes. It covers the corpus at several output caps and into caller
storage, every prefix and every single-bit flip of every corpus
stream, the output of this package's `deflate()` at its three levels
for four kinds of data and eight sizes up to 100,000 bytes with random
corruptions, and pieces compressed against a window: 32,915
comparisons, all equal. It also compiles the checked tool under
`--safe` and pipes a megabyte through it.

The fixture has two `unsafe:` blocks (the debug allocator's live
count, entry 11) and the corpus five (its string literals, entry 6).

**Cost.** Instructions executed (valgrind) by the checked tool and by
the same filter over `inflate.w`, decoding 4,194,304 bytes of this
repository's source text from three kinds of stream, and 1,048,576
random bytes from stored blocks. Both write identical output.

| Stream | x64 unchecked | x64 checked | Ratio | x86 unchecked | x86 checked | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| zlib level 6, dynamic codes (1,430,021 bytes) | 1,055 M | 1,496 M | 1.42 | 1,177 M | 1,516 M | 1.29 |
| zlib level 1 (1,705,762 bytes) | 1,258 M | 1,736 M | 1.38 | 1,399 M | 1,753 M | 1.25 |
| fixed codes only (1,681,511 bytes) | 866 M | 1,339 M | 1.55 | 993 M | 1,343 M | 1.35 |
| stored blocks (1,048,896 bytes) | 6.9 M | 102.9 M | 15.0 | 8.1 M | 107.1 M | 13.2 |

Wall time on a shared machine, best of nine runs, gave the same
picture: 0.111 s against 0.150 s for the first row on x64, 0.137 s
against 0.189 s on x86.

Where the cost is: a bounds-checked slice index is about 17 to 20
instructions in today's code generator against 3 to 5 for a raw
pointer index, and the decoder indexes once per input byte, once or
twice per table step and twice per output byte. Appending the finished
window to the owned result costs 27 instructions a byte
(`byte_string_append`). Stored blocks show the worst case, because
there the unchecked decoder does almost nothing per byte: about 7
instructions a byte against about 98. The first version of the checked
reader was 1.74 times the unchecked one on the first row; it pushed
each output byte onto a `WBuffer` (69 instructions a push) and read
the input slice once per bit. The sliding window and one input read
per byte brought it to the numbers above.

The unchecked decoder did not get slower from sharing its source. The
benchmark `inflate_corpus` (`tests/bench/`) went from 2,983,984 to
1,873,578 thousand instructions on x86 and from 2,415,666 to 1,666,283
on x64, and `tests/bench/baseline.txt` carries the new rows. On the
megabyte streams above it executes 6% (x64) to 16% (x86) fewer
instructions than before on dynamic codes and 31% to 37% fewer on
fixed codes. Stored blocks are the exception: about 1 instruction a
byte more on x64 and 2 on x86, 6.9 M against 5.8 M and 8.1 M against
6.0 M for the megabyte.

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

The pattern the ports use, for a library that serves checked and
unchecked programs:

- The code that interprets untrusted bytes is written once, as generic
  functions over the byte sequence: `int frame_header_end[T](T bytes,
  int length, int start)`. It touches `bytes` only by indexing, masks
  each byte with `& 255` (a `byte` and a `char` are signed), and in
  the framing and JSON ports takes and returns scalars. It declares no raw pointer
  types, globals, named constants or string literals, because checked
  code has none of those (entries 1, 5 and 6).
- The existing module instantiates it with `char*`. Nothing about that
  module's API, targets or front end changes, so it still builds with
  the seed, with `--streaming`, and for `arm64_android`.
- A new `*_checked.w` module instantiates it with `ref byte[]` and
  supplies checked storage and I/O. Under `--safe` each index is
  bounds-checked, so a parser bug that would read past the buffer traps
  instead (exit status 255 in the experiment that confirmed it).

A decoder with state does not have to return scalars only. The DEFLATE
port passes its state as one more type parameter: a record of integers
and fixed arrays, which is `inflate_state*` in the unchecked
instantiation and `refmut inflate_state*` in the checked one. The
shared source reads and writes its fields without naming either type.
The record must be pointer-free, and its tables must be fields of the
record that owns them: a fixed-array field cannot be handed on to a
generic helper in checked code (entry 23).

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
| Libraries and tools | 7 | 900 | 0 | 0.0 |
| Tests and fixtures | 28 | 2368 | 55 | 23.2 |
| All | 35 | 3268 | 55 | 16.8 |

30 build targets compile or check 62 roots under `--safe`. Not counted,
because the checker trusts them: 59 audited runtime files and 2 attested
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

The row to move is "Libraries and tools". It holds seven files: the
framing, JSON and DEFLATE sources and their checked readers described
above, and `lib/safe.w`. With framing and JSON alone it was 5 files and
483 code lines. On the tree before this work the same report gave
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

20. **`check` probes a generic over a record with `int`.** Wanted:
    `bin/wv2 check` clean on a shared source whose generics take a
    record as a type parameter. `check` instantiates every generic that
    nothing in the checked root uses with `int` for each type parameter,
    and reports `member 'byte_pos' on non-struct type 'int'` (W0019) for
    the body. A generic called only from
    another generic's body counted as unused; that part is fixed
    (`compiler/compiler.w` compiles the instantiated bodies before
    probing the rest, `tests/check_generic_nested_fixture.w`). What
    remains: `check` of a `*_scan.w` file on its own, and of any root
    that imports one without instantiating all of its record generics.
    Workaround: every such generic in a shared source is used by the
    unchecked module, and a helper only the checked reader needs lives
    in the checked module (`inflate_slide`). Owner: new (tooling; also
    in `docs/projects/ai_tooling_next_steps.md`).
21. **A field cannot be assigned from a call that borrows its record.**
    Wanted: `s.final = inflate_bits(s, input, length, 1)`, and
    `buffer_set[byte](out, last, cast(byte, buffer_get[byte](out, last)
    | bit))`. `safe: conflicting access during call argument
    evaluation` (W0413). The same diagnostic rejects a slice passed
    with its own length, `fill(out, out.length)`. Workaround: bind the
    call's result, or the length, to a local first. Owner: new (the
    two accesses are sequential, not overlapping).
22. **A view cannot be advanced.** Wanted: `rest = rest[written:]` in a
    write loop, and a view of a stack buffer taken once outside a read
    loop. `safe: references cannot be reassigned`; `safe: conflicting
    access while a borrow is live` at the `foreign_read` that refills
    the buffer. Workaround: keep an index and take the view again
    inside the loop. Owner: #697 (checked iteration and cursors).
23. **A record's array field is not a slice.** Wanted: pass `t.first`,
    an `int[16]` field of a `refmut` record, to a generic helper that
    indexes its parameter, as the unchecked instantiation does. `safe:
    checked pointer/slice representation mismatch`. Workaround: the
    helper takes the record and an offset, and the two Huffman tables
    of a block share one record (`count[which * 16 + ...]`). Owner:
    #697.
24. **No bulk growth, and no mutable view, on an owned byte buffer.**
    Extends entry 12. Wanted: decode into the spare capacity of the
    result, or copy a match inside it. `WBuffer[byte]` grows by one
    `buffer_push` (69 instructions on x64); `WByteString` grows by a
    slice (`byte_string_append`, 27 instructions a byte) but has no
    mutable view, so a match cannot read back what was appended.
    Workaround: the checked reader decodes into a stack array that
    holds 32,768 bytes of history and new bytes after them, appends
    the new bytes each time it fills and slides the history down. The
    array is 65,536 bytes for inputs up to 4,096 bytes and 262,144
    above, because W zeroes a stack array on entry. Owner: #697.
25. **Constant tables.** Extends entry 5. Wanted: the 29-entry and
    30-entry tables of RFC 1951 and the fixed Huffman code as data.
    Checked code has no globals, constants or literals to hold them.
    Workaround: arithmetic (`inflate_length_base` and its siblings,
    `inflate_fixed_literal`), which also turned out faster than the
    cached tables. A table that is not a formula, such as CRC-32's,
    has to be rebuilt by each caller. Owner: new.
26. **`new` zeroes, and nothing else may allocate a record with
    arrays.** Wanted: allocate the 304-word table record without
    clearing it, since every decode fills what it reads.
    `cast(inflate_tables*, malloc(...))` is warning W0415 in unchecked
    code (the fixed-array fields' descriptors are left unset) and
    unavailable in checked code; `new` clears the record, about 1,900
    instructions for this one. Workaround: the unchecked decoder
    allocates the tables only when a stream has a dynamic block
    (`inflate_step` returns 2 to ask for them). Owner: new.
27. **Bounds-checked indexing is expensive where it is the whole
    loop.** No diagnostic. A checked slice index compiles to 17 to 20
    instructions and a call on failure, so a copy loop is several times
    its unchecked cost (the stored-block row of the DEFLATE cost table
    above). Workaround: fewer indexes (one input read per byte, not per
    bit) and bulk appends. Owner: new (code generation for checked
    indexing; hoisting a range check out of a counted loop).

## Findings outside the checker

- **`Content-Length` caps below 10.** The overflow guard in the
  framing parser, `if (value > (limit - digit) / 10)`, accepts a
  one-digit length above a cap smaller than 10: with a body cap of 5,
  `Content-Length: 6` is accepted. The original `lib/framing.w` and the
  shared parser behave identically here (the port preserved it), and no
  caller sets a cap that small. Fixing it is a behaviour change and was
  left alone; the fixtures use caps of 11 and above.
- **`inflate.w` keeps no process-lifetime caches.** Its five parsed
  tables and two fixed Huffman tables were allocated on first use and
  never freed; they are gone, so a leak check no longer has to release
  them, and a first call from two threads no longer races to build
  them.
- **The `inflate_corpus` benchmark's C twin** (`tests/bench/c/
  inflate_corpus.c`) is a port of the decoder as it was before this
  work. It still decodes the same way (canonical codes, a bit at a
  time), but it is no longer a line-for-line twin.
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
   parameter of its own (entry 7). State that outlives one call goes in
   a pointer-free record passed as a type parameter, with any tables as
   its fixed-array fields. Rewire the existing module onto it and run
   its existing tests unchanged. Make sure the existing module uses
   every generic that takes a record, or `check` of its importers
   reports entry 20. Measure the existing module before and after: it
   now runs the shared source.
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
