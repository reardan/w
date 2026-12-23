# PIE, ASLR and RELRO for ELF output

Issue #537, following #526's non-executable stack and W^X work.

## Using PIE

```
./bin/wv2 x64 program.w -o program            # position-independent (the default)
./bin/wv2 x64 --no-pie program.w -o program   # fixed-address ET_EXEC
```

An x64 Linux executable is position-independent by default
(docs/projects/rust_gap_plan.md W0.7): an `ET_DYN` image, with or
without shared-library imports, that the kernel loads at a randomized
address on every exec when system ASLR is enabled. `--no-pie` selects
the fixed-address `ET_EXEC` image linked and loaded at `0x08048000`.
Both are whole-program options and can appear before or after the input
files. `--pie` is still accepted and is what the default means; giving
both is an error.

| Target | Image randomization | Dynamic GOT protection |
|---|---|---|
| x64 Linux (default, `--pie`) | PIE / ASLR | GNU RELRO |
| x64 Linux with `--no-pie` | Fixed-address | GNU RELRO |
| x64 Linux `--syscall-abi=vmcall`, `--wgrind` | Fixed-address (see below) | GNU RELRO |
| 32-bit x86 Linux | Fixed-address, deliberate policy below | GNU RELRO |
| arm64 Linux | Fixed-address unless `--pie`; default PIE remains a separate extension | GNU RELRO |
| arm64 Android | PIE (mandatory; `--no-pie` is rejected) | GNU RELRO |
| arm64 Darwin | Existing Mach-O PIE | Separate Mach-O backend |

`--no-pie` is accepted and does nothing on the targets that are
fixed-address anyway (x86, arm64 Linux) and on the non-ELF targets, so
one command line serves every target. It is rejected with `--shared`,
`--static` and `--emit=obj`, whose output is position-independent by
construction. `--pie` still rejects the targets that have no PIE.

Two x64 Linux modes keep the fixed-address image without the flag,
because their consumer needs it: a KVM cell built with
`--syscall-abi=vmcall` (its hypercall-site note records absolute
instruction addresses), and a `--wgrind` native-checker build. Both
still reject an explicit `--pie`.

### What the default changes

* **Size and start-up.** A PIE carries one more program header and a
  rebase table (one word per stored pointer) and runs a short loop over
  that table before `main`. Hello world grows by 48 bytes and makes no
  additional system call.
* **Addresses are per-run.** A function or global address printed by a
  program differs from run to run. Anything that compares addresses
  across runs, or expects code below 4 GB, must be built with
  `--no-pie`. Stack traces, crash reports, `wcore`, profiles and
  coverage are keyed by link addresses or names and need nothing.
* **The compiler itself.** The self-hosted x64 compilers (`bin/wv2_64`,
  `bin/wv3_64`, the fixpoint `./wbuild update` promotes to `./w`) are
  built with the default and so are position-independent too;
  `verify_x64` is the same three-stage byte comparison, now of
  position-independent images. The pinned seed predates the default:
  `bin/wv2` stays a fixed-address image until `SEEDS` moves to a
  release that contains this change.
* **In-process code generation.** The REPL, `wdbg` and the scripting
  engine compile into a `MAP_32BIT` arena and address their own data
  with 32-bit immediates. A position-independent host has its heap
  above 4 GB, so data the generated code must reach is mapped low
  explicitly (`dbg_eval_scratch_alloc` in `debugger/eval.w`) instead of
  relying on `malloc` returning a low address.

## x64 code and data

Address slots use `lea rax,[rip+disp32]`. Their read/write helpers convert
between relative displacements and the compiler's nominal virtual
addresses, including the forward-reference backpatch chains. FFI calls
use `call [rip+disp32]`, and profiling increments also address their
counters relative to RIP. Code needs no load-time relocations and stays
read-execute throughout loading.

The nominal code base remains `0x08048000`, with data 16 MB above it.
These are link addresses, not the runtime addresses of a PIE. Keeping
small nominal addresses lets the 32-bit bootstrap compiler emit exactly
the same image as the 64-bit self-hosted compiler. The relative distances
between code, data and the GOT stay within signed 32-bit reach.

UTF-8 descriptors, global array headers (including arrays nested in
structs), JSON/protobuf descriptor pointers, and the profiler's counter-table pointer are recorded in the
rebase table. x64 file output places UTF-8 descriptors in writable data,
leaving only their string bytes in read-execute text. PIE also places
JSON/protobuf descriptor blobs in writable data and relocates their
pointer fields, while preserving scalar kind/length/offset fields.

* **Static PIE:** no interpreter or libc dependency is added. The entry
  stub computes the load bias with RIP-relative `lea`, then adds it to
  each pointer cell recorded in the rebase table before calling W startup.
* **Dynamic PIE:** each recorded cell gets an `R_X86_64_RELATIVE` RELA
  entry with its linked pointer value as the addend. ld.so handles these
  alongside the existing `GLOB_DAT` and `COPY` relocations. The startup
  rebase table has zero entries, preventing a second adjustment.

PIE headers include `PT_PHDR`; `PT_PHDR` and `PT_INTERP` precede the load
headers. Dynamic PIE advertises `DT_FLAGS_1/DF_1_PIE`. The dynamic table
already resides in the read-only text mapping; `PT_DYNAMIC` now correctly
advertises read-only access so the loader does not try to modify it.
No text relocations are emitted.

## RELRO

All Linux ELF dynamic output already uses eager binding: one GOT slot
and `GLOB_DAT` relocation per imported function, with no lazy PLT.
GOT words grow downward from the data base into dedicated whole pages.
`PT_GNU_RELRO` covers those pages and ld.so makes them read-only after
relocation. Mutable globals and `COPY`-relocated imported objects stay
above that range and remain writable. The dynamic table is itself in
read-only text. PIE preserves this layout and its permissions.

## Runtime and tools

x64 signal thunks use a full-width handler address. Thread-local startup
materializes its block with RIP-relative addressing. Stack traces,
DWARF line lookup and crash reports account for the image's load bias.
`wcore` derives it from the matching dumped ELF/build-id or the kernel
core's `AT_PHDR` auxiliary-vector entry.

Attaching needs no flag: `wdbg64 --attach PID program.w` reads the
`e_type` of `/proc/PID/exe` and recompiles the source the same way
(`--pie` for `ET_DYN`, `--no-pie` for `ET_EXEC`). `--pie` is still
accepted for a target whose executable cannot be read.

```
./bin/wdbg64 --attach PID program.w
```

The debugger still checks the on-disk image against its recompile before
trusting symbols. For a PIE it reads `AT_PHDR` from `/proc/PID/auxv`,
then translates breakpoints, global addresses, disassembly and stepping
through that bias.

A KVM cell (`lib/vmm/elf.w`) accepts a static PIE as well as a static
`ET_EXEC` image. It maps the image at its link addresses, a zero load
bias, where the image's own start-up rebase adds zero; a dynamic image
is still refused.

The REPL uses the same RIP-relative x64 address slots. Its JIT arena stays
`MAP_32BIT` because compiler symbol and chain tables still use 32-bit
nominal addresses. This arena restriction is independent of the ELF
image's load address.

## 32-bit policy

32-bit x86 deliberately stays `ET_EXEC`, with RELRO, W^X and a
non-executable stack. i386 has no RIP-relative data addressing. A GOT
base register would change register allocation and syscall stubs; a
call/pop sequence for each address adds overhead on the bootstrap target.
Text relocations would weaken W^X. i386 PIE is not part of this change.

## Regression coverage

`elf_pie_test` checks that an unflagged x64 compile is a PIE, that
`--no-pie` gives a fixed-address `ET_EXEC` whose addresses repeat across
execs (`tests/elf_no_pie_fixture.w`, also on x86 where the flag is a
no-op), and that `--pie --no-pie`, `--no-pie --shared` and `--no-pie` on
Android are rejected. It checks static and dynamic headers, relocation destinations,
ASLR across separate execs, forward function pointers, UTF-8 descriptors,
arrays, high-address signal handlers, TLS, stack traces, crash-dump
symbolization, profile output, and the PIE compiler's self-host fixpoint.
It also runs `elf_relro_test` as a PIE: libc calls and mutable imported
data work, `/proc/self/maps` shows the GOT read-only, and a GOT write
faults. `attach_test` covers PIE breakpoints, backtraces, global-pointer
evaluation and stepping, on an unflagged PIE target and a `--no-pie` one.
The normal x64 suite (`tests_x64`, `verify_x64`, the x64 debugger and
REPL tests) now runs position-independent images throughout; the x86
suite and the targets that pass `--no-pie` keep the fixed-address image
covered.
