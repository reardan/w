# Relocation records and dead-function elimination

Status: units C2 and C3 of [rust_gap_plan.md](rust_gap_plan.md)
(Workstream C, issue #939), both implemented, and the follow-up units
C3b ([dead-data elimination](#dead-data-elimination-c3b)), C3c
([constants and names](#constants-cells-and-names-without-an-address-c3c)),
C3d ([another target's code](#another-targets-code-c3d)) and C3e
([the page-size probe](#the-page-size-probe-c3e)). With them a default
hello world on x64 Linux is 37,096 bytes, crash report included
([what is left](#what-is-left-of-hello-world)).
x86 and x64 Linux executables only; the other targets are listed under
[Follow-ups](#follow-ups).

W's emitter writes each function into one code buffer as it is parsed and
bakes addresses in as it goes. Until this work a function, once written,
could not be moved or left out: nothing said which of its bytes depended
on where something lived. This document describes the records that say
so (C2) and the pass that uses them to lay the functions out again
without the ones nothing reaches (C3).

Sources: `code_generator/reloc.w` (the records, written by the emitter),
`compiler/relocate.w` (the layout pass, run once after the last function
is compiled).

## Which shape, and why

Two shapes were on the table.

1. **Compact after emission.** Emit everything as today, record where
   every address-dependent byte is, then move the surviving functions
   down and repair the references.
2. **Decide before emission.** Find the reachable functions first and
   never write the others.

Shape 1 was chosen. The evidence against shape 2 in this compiler:

- **Nothing is known before bytes are written.** Both front ends lower a
  root as soon as it is parsed. `function_definition`
  (`grammar/program.w`) defines the symbol and emits the prologue before
  the body's first statement is read; the AST front end builds a tree per
  function (`ast_function_body`) and lowers it at once. A function's
  callers are mostly *later* in the token stream, so "is this function
  reached" is unanswerable at the moment its bytes are written. The
  streaming front end, which the pinned seed still uses for the `bin/wv2`
  stage, has no tree at all.
- **Every function must be compiled anyway.** Type errors, warnings,
  `--strict`, coverage and profile maps, `w check` and the definition
  hashes all come from lowering. Skipping the lowering of an unreached
  function would change which programs are accepted. So shape 2 would
  save the bytes but not the work, unless a whole-program tree existed
  first (unit C4, which is not done).
- **A name-based pre-pass is unsound here.** A token scan that collects
  called names before compiling would have to know every reference the
  compiler itself introduces: the container runtime behind `map`/`list`
  syntax, bounds-trap helpers, lazy runtime helpers, generic
  instantiations, operator overloads, `defer`, string conversions,
  generator drivers, the entry stub and the crash handler. Those are
  decided during lowering. The emitted bytes are the only complete
  statement of what refers to what.
- **Shape 1 reads the truth off the image.** A reference is a recorded
  position whose target is read back from the finished bytes, so the
  reachability graph is exactly the set of references the program
  contains, whoever introduced them.

The cost of shape 1 is that every table keyed by a code position has to
follow the move (symbol values, DWARF line rows, subprograms, frame
descriptions, the debugger's tables, the rebase table). That list is
finite and is checked mechanically, see [The self-check](#the-self-check).

Shape 2 becomes attractive once C4 lands: with a tree for the whole
program, reachability can run before lowering and the compile-time cost
of the unreached functions disappears too. The records stay useful then
(function ordering, incremental links).

## The records (C2)

While `reloc_mode` is set the emitter records three things.

**Extents.** The byte range of each function definition, from
`be_function_define` to `be_function_epilogue` (or the end of an `asm`
block that is the whole function). A definition nested inside another
one belongs to the outer extent and moves with it. Bytes outside every
extent are *gaps*: the ELF header and entry stub, the asm runtime stubs,
import shims, top-level literal bytes. Gaps are never dropped and
everything they refer to is kept.

**Sites.** Every position in the code buffer whose bytes encode an
address, recorded at the funnel that emits it:

| Kind | Funnel | Bytes |
|---|---|---|
| slot | `be_addr_slot_emit` (`code_generator/arm64.w`), the FFI `call [rip+got]` | x86 `mov eax,imm32` (absolute); x64 `lea rax,[rip+disp32]` and the other RIP-relative disp32 fields |
| call | `call_relative32` (`code_generator/x86.w`) | the displacement of `call rel32` |
| abs | the x86 inline string descriptor, `be_blob_pointer` | a word-sized absolute address in the text |

A site holds only its position, two bytes each: the distance from the
previous site and the kind. Its target is read from the finished bytes,
after every backpatch chain has been patched, so the records need no
symbol identities and chains cost nothing extra. A fold that takes
emitted bytes back (`peep_rollback`) pops the sites in the discarded
range. Branches inside a function are relative and are not recorded.

A `call` whose callee was never defined still holds a link of its rel32
backpatch chain (the address of the previous such cell) instead of a
displacement. The pass recognises it because the decoded target falls
outside the text, and maps the link as an address.

**Data cells and data extents.** Pointer cells in the data segment are
already in the rebase table (`rebase_note`), which is filled on x86 as
well. The byte range of each object in the data segment that the
program reaches only through its own address is recorded too
(`reloc_data_reserve`): a global variable's storage and, on x64, the
descriptor of a string literal, which only the slot emitted right after
it reaches. A pointer cell counts as a reference only while the object
it sits in is kept, so a literal's descriptor, which points into its
function's own text, does not keep that function alive. See
[Dead-data elimination](#dead-data-elimination-c3b).

### The layout pass

`reloc_apply` (`compiler/relocate.w`) runs in `link_impl` after the last
function is compiled and the undefined-symbol checks have run, before
anything that describes the image is written:

1. Cut the code buffer into segments: gaps and extents, in order.
2. Choose the segments that stay (see
   [Dead-function elimination](#dead-function-elimination-c3); with
   `--no-dce --reloc-selfcheck`, all but the padding).
3. Assign new positions. Gaps keep their position modulo 16, and so
   does a function that holds bytes placed at an absolute boundary: a
   hot loop head aligned by `--profile-use`, or a label an `asm_native`
   template aligned with `.balign` / `.p2align` (at most 16 there).
   Nothing else the x86 and x64 emitters write depends on where a
   function starts. The self-check pads by multiples of 16, so it cannot
   see a missed alignment; `dead_function_align_test` covers this rule.
4. Move the bytes down and rewrite every site in every surviving
   segment: decode the target at the old position, map it, encode it at
   the new position. Targets in the data segment do not move, but a
   RIP-relative field that points at one still changes when its own
   function moves.
5. Remap what is keyed by a code position: symbol values and register
   entry points, DWARF line rows, the debugger's local and function
   tables, DWARF subprogram, block and epilogue notes, data cells in the
   rebase table, the TLS size patch position, the hypercall site list
   and the `--profile-use` alignment notes.

### The self-check

`--reloc-selfcheck` is the gate for the records. It emits 16 to 64 bytes
of padding in front of every function (the amount varies from one
function to the next), then runs the pass with nothing dropped but the
padding. Every function therefore moves, each by a different distance
from its neighbours, and **the image must be byte-identical to a plain
compile**. A reference or a table row the records missed keeps its
padded address and shows up as a difference.

`./wbuild reloc_selfcheck_test` compares the two images for a program
holding one reference of each kind and for the compiler itself, on x86,
x64 and x64 `--no-pie`, and runs the moved programs. This is the "two
bases, diff only at listed offsets" check that
[incremental_compilation.md](incremental_compilation.md) asked for.

Since the plain compile also drops unreached functions, the same
comparison covers dropping: a reference from kept code into dropped
code, or a table row left behind for a dropped function, would differ
between the two images or fail to run. The `--no-dce` pairs compare
against an image written with no records at all, which shows that
recording changes no emitted byte.

The same comparison was run once by hand over every program under
`tests/`, `examples/` and `tools/` that compiles on its own (December
2026): 1,103 programs on x64 and 1,038 on x86, each with and without
`--no-dce`, no image differed. Worth repeating after a change to an
emitter funnel; `reloc_selfcheck_test` keeps the standing sample.

## Dead-function elimination (C3)

An x86 or x64 Linux executable is laid out again without the functions
nothing reaches. It is on by default; `--no-dce` (and `-O0`) keeps every
compiled function.

Every function is still compiled, so diagnostics, `--strict`, `w check`
and the definition hashes do not change. Only the image does.

### What is kept

The pass starts from the roots and follows the recorded sites:

| Root | How it is found |
|---|---|
| The entry stub, the asm runtime stubs, import shims, constants, top-level literal bytes | They live in gaps. A gap is never dropped and everything it refers to is kept. |
| `main`, `_main`, `__w_crash_install`, `__w_tls_set` | By name: the ELF finish pass looks them up after the layout (`entry_symbol`, the crash and TLS entry thunks). |
| `export` functions and `@used` functions | `reloc_note_root`, from `grammar/program.w` and `grammar/object_attributes.w`. |
| A function whose address is held in the data segment | Every pointer cell in data is in the rebase table. One that points into the text keeps its target while the object it sits in is itself kept (C3b): a global initialiser or a table of function pointers that something reads. Cells outside every recorded object (descriptor blobs, imported objects) always count. |

From there, a kept function keeps whatever its sites refer to: the
functions it calls, the functions whose address it takes (callbacks,
signal handlers, thread entry points, generator bodies) and the helpers
the compiler called on its behalf. `lib/testing.w` needs no special
case: the driver synthesises `__w_test_main`, which refers to every
`test_*` function, and the testing library calls it.

Consequences worth knowing:

- An address taken only in a function that is itself dropped keeps
  nothing. Reachability is transitive, and a cycle nothing enters goes.
- `asm` blocks cannot name W symbols
  ([asm_functions.md](asm_functions.md)), so they add no references.
  Inline-asm templates take their operands from W expressions, which go
  through the recorded slots.
- **A function found only by name at run time must be marked `@used`.**
  `st_symbol_address` (`lib/stack_trace.w`) reads the image's own symbol
  table; a function that nothing else refers to is not in it any more.
  The repository's only such lookup is the Darwin `signal_trampoline`
  stub, which this does not affect.
- A global only dropped functions use goes with them, and so does a
  function whose address only a dropped global holds
  ([Dead-data elimination](#dead-data-elimination-c3b)).

### What describes the image

A dropped function leaves no trace: its symbol gets visibility `'X'`
(neither defined nor a chain to patch) and is left out of `.symtab` and
its string table; its line rows, its DWARF subprogram (and the types
only it used) and its frame description are not written.

| Consumer | With unreached functions dropped |
|---|---|
| `.symtab`, DWARF line, info and frame sections | Describe the compacted layout. |
| Stack traces, the default crash report | Read those sections from the running image, so they agree with it. |
| `wdbg --attach` | Recompiles through the same path and compares its image with the running one, so it sees the compacted layout. A binary built with `--no-dce` needs `wdbg --no-dce --attach`. |
| In-process `wdbg`, the REPL, `wdbg_web` | Do not go through `link_impl`'s image path; nothing is dropped. |
| `--profile-generate`, `--coverage` | Off: the counter map describes every compiled function. `--profile-use` works with it (aligned loop heads keep their alignment). |
| `--wgrind`, `--stack-usage` | Off: both report on every compiled function. |
| `w check`, `deps`, `symbols`, `defhash` | Write no image; nothing to drop. |

### Flags

| Flag | Effect |
|---|---|
| `--no-dce` | Keep every compiled function. `-O0` implies it. |
| `--dce-report` | One line a function on stderr: `dce: kept <bytes> <name> <- <what refers to it>` or `dce: dropped <bytes> <name>`. The referrer is the first one found, or the kind of root. |
| `--stats` | Adds `Functions laid out: kept N, dropped M (B bytes)`. |
| `--reloc-selfcheck` | The gate above; with dropping on it checks dropping and moving together. |

### Measurements

Linux, this tree, December 2026. "Before" is `--no-dce`.

| Program | x86 before | x86 after | x64 before | x64 after | Functions kept (x64) |
|---|---|---|---|---|---|
| hello world (`println`) | 185,776 | 46,512 | 220,048 | 60,304 | 65 of 460 |
| hello world, `--no-crash-handler` | 181,672 | 21,928 | 215,936 | 27,520 | 16 of 457 |
| `tests/bench/map_ops.w` | 185,776 | 99,760 | 224,144 | 121,744 | 191 of 466 |
| `tests/bench/inflate_corpus.w` | 239,180 | 116,300 | 281,800 | 142,536 | 242 of 611 |
| the REPL (`repl.w`) | 3,602,984 | 2,927,144 | 4,249,032 | 3,462,600 | 4,543 of 5,786 |
| the compiler (`w.w`) | 3,525,020 | 3,336,604 | 4,146,352 | 3,929,264 | 5,089 of 5,599 |

The self-compile pays about 1% more instructions for the records and
the pass (`./wbuild wbench_budget_test`, `bin/wv2` compiling `w.w` for
x86): 7,860 lines per 10^9 instructions before, 7,784 after; allocator
high-water mark 43,840 kB before, 44,014 kB after; peak resident set
unchanged within its noise (42.5 MB before, 42.0 MB after). All three
stay inside `tools/wbench_budgets.txt`, which this work did not touch.

Unit C3 on its own did not meet the 40 KB target for hello world on
x64 with the default crash report: 60,304 bytes (the follow-up units
below bring it to 37,096). What was left, from `--dce-report`:

| Bytes of code | Functions | Kept by |
|---|---|---|
| 17.0 K | 43 | `__w_crash_signal`: the stack-trace reader behind the default crash report (`st_init`, `st_line_lookup`, `st_unwind`, the Mach-O reader `st_init_macho`, ...) |
| 0.9 K | 7 | `__w_crash_install` |
| 0.8 K | 9 | `main`: `println` and the write path |
| 0.5 K | 6 | `_main`: start-up |

The rest of the file is what describes that code (16 K of DWARF, 10 K of
symbol and string tables, which also list every global) and 11 K of
data, of which 10.3 K are five zero-filled 2,064-byte `getchar` tables
that only dropped functions use.

## Dead-data elimination (C3b)

The data segment is laid out again by the same pass, with the same
shape: records written while the program compiles, a reachability walk,
compaction, and every address that moved rewritten. It is on wherever
dead-function elimination is on and off wherever that is off.

### The records

`reloc_data_reserve` (`code_generator/reloc.w`) replaces
`emit_data_zeros` at the places that reserve an object the program
reaches only through that object's own address:

| Object | Reserved by |
|---|---|
| A global variable's storage, with the `{data, length}` headers of the arrays in it | `define_global_variable`, `incomplete_global_move` (`grammar/program.w`), `emit_global_declaration_ast` (`code_generator/global_ast.w`) |
| The descriptor of a `"..."` literal on x64 (its bytes are in the text, inside the function) | `emit_utf8_string_descriptor` (`grammar/string_literal.w`) |

Everything else in the data segment is a *gap*, as in the code:
descriptor blobs (`be_blob_begin` under PIE), imported data objects and
their placeholder space, a static library's data, the thread-local
block and the rebase table (both appended after the pass). A gap is
never dropped and what its pointer cells refer to is kept.

The references into the data segment were already recorded for C2: the
sites (an x86 `mov eax,imm32` holds the absolute address, an x64 slot
the RIP-relative one, an `abs` site a word in the text) and the pointer
cells of the rebase table. One more record was needed. A global
initialiser may hold a global's address plus a constant (`&table + 16`,
`&record - 8`), and the sum can point outside the global it names: one
past its end, or into its neighbour. `reloc_note_cell_addend` records
the constant with the cell, so the cell is read as a reference to the
global, wherever the sum points, and is rewritten as the global's new
address plus the same constant.

### The pass

1. The data segment is cut into the recorded objects and the gaps
   between them (`rld_build_segments`), and the entries of the rebase
   table are sorted by the segment their cell is in.
2. Reachability is one walk over both segments' graphs. A kept code
   segment's sites and a kept data segment's pointer cells are followed
   alike; a target in the text keeps a function, a target in the data
   keeps an object. The roots are the code's roots, every gap of the
   data, and `@used` globals.
3. Survivors keep their order. A recorded object keeps its position
   modulo the word size, which is all the emitters ever gave it; a gap
   keeps its position modulo 16.
4. Sites are rewritten as before, now with data targets mapped too.
   Pointer cells of kept data follow what they point at, the rebase
   table follows its cells and loses the cells of dropped objects,
   symbol values follow their globals, and the import registry follows
   the objects the loader fills in (COPY relocations).
5. A dropped global's symbol becomes `'X'`, as a dropped function's
   does: it is left out of `.symtab`, and `wdbg --attach` answers
   `unknown variable` for it.

### The self-check

`--reloc-selfcheck` pads the data segment as it pads the code: 16 to 64
bytes in front of every recorded object, a different amount from one to
the next, taken out again by the pass. Every address into the data
segment therefore differs from the plain compile's while the program is
emitted, and the image must still be byte-identical. That is how the
`&record - 8` case above was found (`tests/static_data_test.w`): the
sum pointed into the padding.

What the self-check cannot see is a reference that is formed without
any record and happens to equal the first byte after an object, since
padding does not change which object that byte belongs to once it is
removed. The emitters produce no such address; a global initialiser
that does is covered by the addend record.

A program that loads a W static library (`.wa`) keeps its data segment
as emitted (`reloc_data_fixed`): the library's text refers to the
library's data through fixups that are applied when it is loaded and
recorded nowhere.

### What changes for a program

- A global nothing kept refers to is not in the image: no storage, no
  symbol. `@used` keeps one, as it keeps a function.
- Globals are no longer adjacent in declaration order when one between
  them is dropped. Nothing in the tree relied on that.
- `--dce-report` adds one line a global after the functions:
  `dce: kept data <bytes> <name> <- <what refers to it>` or
  `dce: dropped data <bytes> <name>`. `--stats` adds
  `Data objects laid out: kept N, dropped M (B bytes)`, which counts
  string-literal descriptors as well.

`./wbuild dead_data_test` checks all of this against the running
image's own symbol table, on x86, x64 and x64 `--no-pie`, with
`--no-dce`, `-O0` and `--coverage` as the builds that must keep
everything, and compares the image with the self-check's.

### Measurements

Linux, this tree, December 2026. "C3" is the tree before this unit.

| Program | x86 C3 | x86 C3b | x64 C3 | x64 C3b | Data objects kept (x64) |
|---|---|---|---|---|---|
| hello world (`println`) | 46,512 | 41,072 | 60,304 | 45,288 | 28 of 103 |
| hello world, `--no-crash-handler` | 21,928 | 12,304 | 27,520 | 12,328 | |
| `tests/bench/map_ops.w` | | | 121,744 | 111,176 | 72 of 103 |
| the REPL (`repl.w`) | 2,943,576 | 2,915,656 | 3,479,080 | 3,443,720 | 1,705 of 2,560 |
| the compiler (`w.w`) | 3,353,036 | 3,342,256 | 3,949,840 | 3,928,280 | 1,858 of 2,525 |

In hello world the five 2,064-byte `getchar` tables go (10.3 K), and
with them and 70 other globals their symbols and names (4.9 K of
`.symtab` and its string table). In the large programs the saving is
mostly symbols: their data segments are small (27 K in the compiler).

Self-compile cost (`./wbuild wbench_budget_test`, `bin/wv2` compiling
`w.w` for x86): 7,742 lines per 10^9 instructions before, 7,715 after;
allocator high-water mark 43,937 kB before, 44,006 kB after; peak
resident set 42.1 MB before, 42.5 MB after. All inside
`tools/wbench_budgets.txt`, which this work did not touch.

The whole-tree comparison described under [The
self-check](#the-self-check) was repeated with the data padding: every
program under `tests/*.w`, `examples/` and `tools/` plus `repl.w` and
`wsh.w` that compiles on its own, plainly and with `--reloc-selfcheck`,
with and without `--no-dce`: 1,153 programs on x64 and 1,090 on x86.
One differed on each target, `tests/static_data_test.w`, which is the
addend case above; with the addend record it is identical too.

## Constants' cells and names without an address (C3c)

Two more kinds of thing nothing refers to were in every image.

**Enum values.** An enum value is an `int32` in the code, between the
functions, with a symbol of its own; code reads it like a global. A
read of its value is folded to an immediate, so the cell is almost
never referenced: hello world carried the 80 `SYS_*` values of
`lib/linux.w`, 320 bytes of code and 80 symbols. Each cell is now an
extent of its own (`reloc_object_begin`, from `grammar/enum_declaration.w`
and `code_generator/linkage_ast.w`), dropped like a function when no
site and no pointer cell refers to it. `--dce-report` lists it with the
data (`dce: dropped data 4 SYS_CREAT`), and `--stats` counts it there.
A use of the value's address (`&VALUE` in a global initialiser) keeps
it.

**Names nothing defined.** `.symtab` listed every name in the
compiler's symbol table, including the ones that never got an address:
a record's or an enum's name, a namespace, a prototype with no body.
They were written as local objects at the image base. An image the
layout pass wrote leaves them out (`sym_symtab_omitted`,
`compiler/symbol_table.w`). `--no-dce` and every target without the
pass write the table as before.

`.symtab` of an x86 or x64 Linux executable therefore holds the
functions that are in the image (asm stubs included) and the globals
and constants that are in the image, and nothing else. Its readers
need no more: stack traces and the crash report read function entries
by address, `st_symbol_address` finds a kept function or global by
name, `wdbg --attach` and the in-process debugger use the compiler's
own tables, and `--reloc-selfcheck` compares whole images. W writes no
DWARF for globals, so there was none to drop. A debugger that reads
`.symtab` (gdb) no longer sees a global that is not in the image.

Hello world x64, bytes: `.text` 20,571 to 20,244, `.symtab` 4,608 to
2,568 (267 entries to 107: 78 functions and 28 objects), its string
table 2,481 to 1,437. The file goes from 45,288 to 41,192 because the
data segment starts on a page boundary in the file and the end of the
code crossed one.

| Program | x86 C3b | x86 C3c | x64 C3b | x64 C3c |
|---|---|---|---|---|
| hello world (`println`) | 41,072 | 36,976 | 45,288 | 41,192 |
| hello world, `--no-crash-handler` | 12,304 | 8,208 | 12,328 | 8,232 |
| `tests/bench/map_ops.w` | | | 111,176 | 107,080 |
| the REPL (`repl.w`) | 2,915,656 | 2,907,464 | 3,443,720 | 3,435,528 |
| the compiler (`w.w`) | 3,342,256 | 3,334,068 | 3,928,280 | 3,920,096 |

## Another target's code (C3d)

The pass drops what nothing refers to. It cannot drop a function that
kept code calls from a branch this target never takes: both arms of an
`if` are compiled, whatever is known about the condition, and the call
in the arm that never runs is a recorded site like any other. The
stack-trace reader was the case that cost every Linux program: `st_init` and `st_func_entry` test at
run time whether the mapped image is ELF or Mach-O, so the Mach-O
reader (`st_init_macho`, `st_macho_func_entry`; 1.9 K of code on x64)
was in every x86 and x64 image, which is never Mach-O.

The reference is made unreachable by the module system instead of by
the pass. `lib/stack_trace.w` imports `lib.__arch__.stack_trace_macho`
at the place the reader was defined. On the Darwin targets
(`arm64_darwin`, `arm64_ios`, `arm64_ios_sim`) that module is the
reader, moved without a change (`lib/darwin/stack_trace_macho.w`). On
every other target it is two stubs that read nothing
(`lib/stack_trace_no_macho.w`): `st_init_macho` returns with the
reader's state still "no image", `st_macho_func_entry` returns "no
function". Nothing names a target or a function in the compiler.

The same shape fits any code one target needs and the others only
mention: put the two definitions in `lib/__arch__/<target>/` modules
and let each target compile its own. The files `lib/stack_trace.w`
imports are part of the `--safe` audited runtime, so each has a pin in
`compiler/safe_runtime.w` and a line in `tools/wfmt_exclude.txt`.

Hello world x64: the code segment ends 2,798 bytes earlier (40,866 to
38,068: the reader, its two symbols, its line and frame records). The
file stays 41,192 bytes, because the end of the code did not cross a
page boundary; `tests/bench/map_ops.w` and the x64 REPL, which were
closer to one, lose a page (107,080 to 102,984 and 3,435,528 to
3,431,432). A program compiled with `--no-crash-handler` grows by 57
bytes: the two new file names in the line table's file list.

The crash report prints what it printed (`crash_default_test`,
`crash_trace_test`, `stack_trace_test` and their x64 twins). The
Darwin images still compile and carry the reader
(`safe_darwin_runtime_compile_test`, `repl_darwin_compile_test`); this
work ran no Mach-O binary, as it was done on Linux.

## The page-size probe (C3e)

The crash report reads the image it runs in a page at a time and asks
`runtime_page_size()` for the size. Only AArch64 has a size to find
out; on the other targets the function answered 4096 after one test of
`__target_isa__`, with the `/proc/self/auxv` read and the `mmap` probe
behind it compiled in but never run, and `_main` called a start-up
read that returns at once except on Android. That was 1.4 K of code
in an x64 hello world (the probe itself, `open`, `read`, `close`,
`mprotect`, `munmap`, the auxv reader), kept by the crash report and
by `_main`.

It is split the way C3d split the Mach-O reader. `lib/page_size.w`
keeps the cached value, `runtime_page_size_valid`,
`runtime_page_size_from_auxv` and `runtime_page_size()`, and imports
`lib.__arch__.page_size` for `runtime_page_size_init` and
`runtime_page_size_probe`: `lib/page_size_probe.w` (the old code) on
the five AArch64 targets, `lib/page_size_fixed.w` (an empty start-up
read, a probe that returns 4096) on x86, x64, win64 and wasm.
`runtime_page_size()` returns what it returned on every target,
a value stored in `runtime_page_size_cached` included
(`android_runtime_layout_test`).

Hello world x64: the code segment ends 2,772 bytes earlier (38,068 to
35,296: the code, seven symbols, their line, frame and type records),
which crosses a page boundary: 41,192 to 37,096 bytes. x86: 36,976 to
32,880.

### What is left of hello world

37,096 bytes on x64, default flags:

| Bytes | What |
|---|---|
| 512 | ELF header and eight program headers |
| 15,902 | code of the 58 functions kept: 14,060 in 39 functions behind `__w_crash_signal` (the report: `st_init` 2.3 K, `st_line_lookup` 1.7 K, `st_unwind` 1.4 K, `__w_crash_signal` 1.4 K, ...), 907 in 7 behind `__w_crash_install`, 793 in 9 behind `main` (`println` and the write path), 142 in 3 behind `_main` |
| 570 | the entry stub, the asm runtime stubs (always kept), the build-id note and alignment |
| 576 | nine section headers |
| 3,766 | `.symtab` (100 entries) and its strings: the function names the report prints |
| 4,113 | `.debug_line`: the file and line the report prints |
| 9,838 | `.debug_info`, `.debug_abbrev` and `.debug_frame`: not read by the report; for gdb and other DWARF readers |
| 19 | alignment |
| 1,568 | padding to the page boundary the data segment starts on |
| 232 | data: 28 objects of one word, 25 of them the report's state |

With `--no-crash-handler` the same program is 8,224 bytes.

The whole-tree comparison of [the self-check](#the-self-check) was
repeated on this tree (units C3b to C3e, December 2026): every program
under `tests/*.w`, `examples/` and `tools/`, plus `repl.w` and `wsh.w`,
that compiles on its own, plainly and with `--reloc-selfcheck`, with
and without `--no-dce`. 1,154 programs on x64 and 1,091 on x86; no
image differed.

What would take more off, and what each costs:

- **The three DWARF sections the report does not read** (9.8 K). The
  report prints the same; a debugger that reads DWARF loses types,
  locals and unwind information unless the program is compiled with a
  flag that asks for them. That is a change of default for debugger
  users and was not made here.
- **The page padding** (0 to 4,095 bytes a program, 1,568 here). The
  data segment's file offset is rounded up to a page. Giving it the
  same offset within the page as its address (`p_offset` congruent to
  `p_vaddr`, as linkers do) removes the padding at the cost of moving
  every data address by the code's length modulo 4,096; nothing a
  program can observe, but a change to `data_offset` in every ELF
  writer.
- **The asm runtime stubs** (about 0.5 K). They are gaps of the code
  segment; `thread_create` calls `stack_create` with a call the
  records do not see, so dropping them needs that site recorded first.
- **File names of files with no code left** in `.debug_line`'s file
  list (a few hundred bytes): the list names every file compiled.

## Follow-ups

In the order they would shrink a small program:

- **Zero-filled live data.** W has no `.bss`: the zeroed storage of a
  global that is kept is bytes in the file. An array's header is not
  zero and sits in front of its elements, so trimming trailing zeros
  gains little; the elements would have to be laid out apart from the
  header, at the end of the segment.
- **Descriptor blobs and imported objects** are gaps of the data
  segment and always kept.
- **Asm runtime stubs and import shims** are gaps and always kept.
- arm64, Mach-O, PE and wasm record nothing. arm64 needs the `adrp`+`add`
  pair and `bl` as site kinds; wasm needs function indices rather than
  addresses.
- `--emit=obj`, `--static` and `--shared` keep their own relocation
  tables (`code_generator/elf_object.w`) and are not laid out again. A
  shared library's roots are its exports.
- `--syscall-abi=vmcall`, `--wgrind`, `--stack-usage`,
  `--profile-generate` and `--coverage` compiles are left as emitted.
- Once a whole-program tree exists (unit C4), reachability can run
  before lowering and save the compile time of unreached functions too.
