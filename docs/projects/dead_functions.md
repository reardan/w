# Relocation records and dead-function elimination

Status: units C2 and C3 of [rust_gap_plan.md](rust_gap_plan.md)
(Workstream C, issue #939), both implemented. x86 and x64 Linux
executables only; the other targets are listed under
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

**Private data cells.** Pointer cells in the data segment are already in
the rebase table (`rebase_note`), which is filled on x86 as well. A cell
that belongs to one function (the descriptor of a string literal on x64,
which only the slot emitted right after it reaches) is also listed with
its extent, so that it does not count as a reference that keeps the
function alive. Every other data cell that points into the text is a
root.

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
| A function whose address is held in the data segment | Every pointer cell in data is in the rebase table. One that points into the text keeps its target, unless it is private to one function (a string literal's descriptor). Global initialisers and tables of function pointers are such cells. |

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
- Global data and string literals of dropped functions stay in the
  image, see [Follow-ups](#follow-ups).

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

The 40 KB target for hello world on x64 is not met with the default
crash report: 60,304 bytes. What is left, from `--dce-report`:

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

## Follow-ups

In the order they would shrink a small program:

- **Zero-filled and unreferenced data.** W has no `.bss`: zeroed globals
  are bytes in the file. Dropping the data only dropped functions use
  needs the same records for the data segment (extents per global,
  the sites and cells that point into data are already known). In hello
  world that is 10.3 K of 11 K.
- **Symbols of unreferenced globals.** `.symtab` lists every global; in
  hello world 188 object symbols against 78 functions.
- **The Mach-O reader in a Linux image.** `st_init_macho` and
  `st_macho_func_entry` are reached through a run-time test of the image
  format; 1.9 K of code.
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
