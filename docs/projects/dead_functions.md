# Relocation records and dead-function elimination

Status: units C2 and C3 of [rust_gap_plan.md](rust_gap_plan.md)
(Workstream C, issue #939). x86 and x64 Linux executables only; the other
targets are listed under [Follow-ups](#follow-ups).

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
2. Choose the segments that stay (C3; under C2 alone, all but padding).
3. Assign new positions. Gaps, and functions that hold a hot loop head
   aligned by `--profile-use`, keep their position modulo 16.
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

`--stats` prints `Functions laid out: kept N, dropped M (B bytes)` when
the pass ran.

## Follow-ups

- arm64, Mach-O, PE and wasm record nothing. arm64 needs the `adrp`+`add`
  pair and `bl` as site kinds; wasm needs function indices rather than
  addresses.
- `--emit=obj`, `--static` and `--shared` keep their own relocation
  tables (`code_generator/elf_object.w`) and are not laid out again.
- `--syscall-abi=vmcall`, `--wgrind`, `--profile-generate` and
  `--coverage` compiles are left as emitted.
