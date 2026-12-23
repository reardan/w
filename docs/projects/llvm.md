# LLVM offload (#337)

`bin/wllvm` is an opt-in LLVM backend over the production compiler's
retained AST. A visitor walks the semantic forest the normal front end
already builds and emits LLVM IR text; for an executable it hands that IR
to clang, which produces a freestanding x86-64 or AArch64 Linux binary. The production
parser and semantic analyzer remain the source of truth: the tool adds no
second W parser or type checker and does not use the parser-generator
grammar. The original proposal and dependency tradeoffs are recorded in
[compilation_model.md §3](compilation_model.md#3-337-llvm-offload).

`bin/wllvm` is a test oracle and a codegen yardstick, not a build mode.
No release, seed or shipped binary is built with it, nothing in the
toolchain needs LLVM installed, and it is not on the way to becoming an
`-O2` switch for W programs. It exists for two measurements, both
described under [Oracle and yardstick](#oracle-and-yardstick): every
test program compiled by a second, independent code generator and
compared with the native build, and the native x64 code measured
against LLVM's on the same source.

## Build and run

```sh
./wbuild wllvm
bin/wllvm program.w -o bin/program          # executable, clang -O2
bin/wllvm -O3 program.w -o bin/program      # any of -O0 -O1 -O2 -O3 -Os
bin/wllvm program.w -o bin/program.ll       # IR text only (or --emit-llvm)
clang -O2 -static -nostdlib bin/program.ll -o bin/program
bin/wllvm arm64 program.w -o bin/program    # AArch64 Linux (or --target arm64)
```

`arm64` runs the front end for AArch64, so the standard library resolves
its `lib/__arch__/arm64` modules (the generic-table syscall numbers of
`lib/arm64/syscalls.w`). The module targets `aarch64-unknown-linux-gnu`;
`syscall`/`syscall7` become `svc #0` with the number in `x8` and arguments
in `x0`-`x5`, `_start` passes `[sp]` and `sp + 8` as argc and argv, and the
exit is `exit_group` (94). Clang links it with `--target=aarch64-linux-gnu
-fuse-ld=lld`, so ld.lld must be installed; run the result on AArch64
Linux or under `qemu-aarch64`.

Clang is needed only to turn IR into an executable: `--cc PATH`, else
`$WLLVM_CC`, else `clang` on `PATH`. Emitting `.ll`, bootstrapping W and the
existing backends need no LLVM installation. The output uses the textual
format of the [LLVM language reference](https://llvm.org/docs/LangRef.html)
and was developed against Clang 18.

The executable keeps W's no-C-runtime model. The module defines `_start`
(module-level assembly) and calls the program's real entry, `lib.lib`'s
`_main`, when the program imports it, else `main`; it exits with
`exit_group`. W's `syscall`/`syscall7` stubs become inline `syscall`
(x86-64) or `svc #0` (AArch64) instructions, so the standard library's own I/O and `malloc`
(mmap-based) lower like any other W code. The module also defines
`memset`, `memcpy` and `memmove`, which LLVM may call for large copies,
as loops marked `"no-builtins"`, with hidden visibility. A program
without C imports links statically against nothing. The runtime
functions the native backends write in assembly
(`code_generator/x64_asm.w`) are module-asm twins with the SysV argument
registers and the same memory layouts: `repl_setjmp`/`setjmp` (declared
`returns_twice`), `repl_longjmp`/`longjmp`, `thread_create`,
`stack_create` and `__w_tls_set`; `__w_tls_size()` reads the block size
the module settles once every function is emitted. On AArch64,
`repl_setjmp`/`repl_longjmp` are AAPCS64 module asm instead: the eight-word
`jmp_buf` keeps the native layout (`x30`, `sp`, `x29` in words 0-2, which
`lib/stack_trace.w` reads), and its word 3 points at an 18-word area in
the calling function's entry block that holds `x19`-`x28` and `d8`-`d15`,
so a `longjmp` restores every callee-saved register LLVM may have live.
`thread_create`, `stack_create`, `__w_tls_*` and `thread_local` globals
(`gs:[0]`) stay x86-64 only and AArch64 rejects them, as `bin/wv2 arm64`
does: the native arm64 backend has no such stubs either (`lib/thread.w`
is x86-only, and an arm64 ELF fails with "no __w_tls_size stub").

### C imports

`extern` functions and objects without a W body, whether declared by hand
(`c_lib "libc.so.6"`, `extern int printf(char* fmt, ...)`, `= "symbol"`
aliases) or by `c_import`, lower to LLVM declarations of the library
symbol, and such a program links dynamically. The front end binds each
extern symbol to a dynamic-registry import: a function through its GOT
slot (`sym_got_vaddr`, which the front end now records for every import,
not only variadic ones), an object through the address it reserved. Calls
use the C ABI while W functions keep the i64 ABI: each fixed parameter and
the result take the LLVM type of their W type (`ptr`, `i8` to `i64` with
`signext`/`zeroext` below 32 bits, `float`, `double`), so a W `int` is an
`i64` and an `int32` an `i32` whose result sign-extends. A variadic call
spells its function type (`call i64 (ptr, i64, ptr, ...) @"snprintf"(...)`)
and passes the tail as words, a `float32` promoted to `double` and a
fixed array or slice decayed to its data pointer, as the native inline
call does. `c_import`'s weak imports become `extern_weak`; its integer
macros and enumerators (`SEEK_END`, `ENOENT`) are constants, and its
layout padding fields are skipped.

Linking keeps W's own `_start` (`-nostartfiles`) rather than crt1 and
`__libc_start_main`, the model the native backends use: the dynamic
loader initializes libc before `_start` runs, and the program still exits
with `exit_group`, so C `atexit` handlers do not run and buffered stdio
must be flushed explicitly (`fflush(0)`), exactly as natively. The link
names every `c_lib` the program declares (`-l:libc.so.6 -l:libm.so.6`),
since the native image lists each as `DT_NEEDED` and the loader resolves
an import in any of them; the IR's header comment repeats that command
for `--emit-llvm` output. A `c_lib` the linker cannot find (`libcuda.so.1`
on a machine without CUDA, a path to a library not built yet) still gets
its `DT_NEEDED` entry, as natively: wllvm links an empty stand-in shared
object with that soname, leaves the imports unresolved, and deletes it,
so the program fails at load with status 127 naming the library instead
of failing to link. A W function named like a library symbol it imports
(`extern int raw(int c) = "tolower"` beside `int tolower(int c)`) keeps a
`.<linkage>` suffix, so the W definition and the import stay separate
symbols.

An imported object is the library's own storage rather than a COPY of it
sized by its W type, so its W type must match the C object: `extern int
optind` (8 bytes) reads past libc's 4-byte `int` under wllvm, while the
native COPY space zero-fills the rest. AArch64 dynamic links (which need
an AArch64 sysroot) are not covered.

An import used as a value (`call_text(puts, s)`, a function-typed
argument or global) is the address of a per-binding W-ABI thunk,
`@wllvm.cthunk.<binding>`, which takes and returns words and makes the C
call, as the native symbol names the import's ABI shim; a variadic
import's thunk passes the fixed parameters only, like that shim.

C bit-fields: c_import gives each bit-field member an access type whose
side table holds the storage unit's size and the field's bit offset,
width and signedness. A member access names the unit, a read loads it
zero-extended and sign-extends (shift left, arithmetic shift right) or
shifts and masks, and a write is the read-modify-write of
`grammar/promote.w`'s `bit_field_assign_store`.

This is not a switch on `wv2` and does not replace a production backend.

## Architecture

The CLI runs the production compiler for the x64 target in a
semantic-retaining session (`--ast-required`, so every expression has a
tree), then hands the retained forest to `tools/wllvm_emit.w`. The front end
still performs its native lowering to the null device during analysis; this
does not establish independent whole-module AST compilation or a
compile-time speedup. See [AST migration](ast_migration.md) for that work.

Emission starts at the entry point and follows calls, function values and
global references across every imported module, so only reachable library
code is lowered. Every function of the input module is lowered whether or
not it is called. Locals, calls and globals resolve through retained
binding identities, so equal spellings in different scopes stay distinct.

Value model: every W word is an `i64`, including pointers. W pointer
arithmetic is unscaled bytes, so `add`/`sub` on the words keep W
semantics exactly; only subscripts scale. Places (locals, globals,
dereferences, fields, subscripts) are LLVM `ptr` operands, so a local whose
address is never taken stays an `alloca` that LLVM promotes to registers.
Loads and stores use the width and signedness of the place's W type
(`int8` and `char` sign-extend, `uint8`/`uint16`/`uint32` zero-extend), as
the native backend's `promote` does. Functions use one internal ABI: every
parameter and result is an `i64`, which also makes indirect calls through W
function values line up.

Global initializers are retained by the front end for this purpose: each
global declaration record carries its constant, C string bytes, or the
binding whose address it holds (`retained_initializer`, also printed by
`bin/wv2 tree` as `initializer_*` fields).

### Library functions outside the subset

When a reachable function from an imported module falls outside the
subset, wllvm replaces its body with `llvm.trap` and prints a note:

```
wllvm: note: print_registers traps if called: .../lib/context_x86_64.w:36:2: wllvm: unsupported call to a function without a W body 'get_context'
```

The program still builds; it traps only if that function actually runs,
and a trace through the trap names the function at its own line.
Functions of the input module never degrade:
anything unsupported there is an error, with the call path from the entry
point, and the output file is left untouched.

## Supported subset

- Types: `int`, `uint`, the fixed-width integers, `char`, `byte`, `bool`,
  enums, `float32` (`float`) and `float64`, the storage-only `float16` and
  `bfloat16`, pointers of any level, function values and aliases of them,
  `string` handles, records (structs whose fields are all of these,
  fixed-array fields included), fixed arrays `T[N]`, slices `T[]` and
  slice values, generator handles, the built-in `list[T]`, `map[K, V]` and
  `set[T]` containers of any of these, generic records (`pair[int]`), and
  checked pointers (`own`, `optown`, `ref`, `refmut`, `optref`,
  `optrefmut`) with checked slices (`ref T[]`) and borrowed records as
  locals, fields, parameters and results. Natively these cross calls by
  the ordinary aggregate convention (`docs/projects/safe_mode_contracts.md`):
  the inline `{data, length}` descriptor or record is copied into the
  parameter, and a caller-owned result buffer is the hidden first
  argument; a range of a checked slice is a two-word stack temporary,
  not the legacy malloc'd descriptor. All 44 `safe_*_runtime_fixture`
  programs match native under `W_DEBUG_ALLOC=1`.
- Locals with or without initializers (storage is zeroed at the
  declaration, as are fixed-array headers; a record's fixed-array fields
  get their inline headers wherever a record comes into being: its
  declaration, `new`, a record copy and a global's initializer),
  parameters, globals with constant, C string, `&global` or function
  initializers, `const` globals, and `thread_local` globals (offsets in
  one per-thread block reached through `gs:[0]`, the main thread's block
  in `.data` and installed before the entry runs, as natively).
- Records by value: record parameters (the caller passes the address of
  its own copy), record results (written to a caller buffer passed as a
  hidden first argument), assignment from calls, fields of a call's result
  (a record or a pointer: `json_object_get(v, c"x").type`),
  `T(field: value, ...)` literals, method calls and record operator
  overloads (`a + b` calls `operator+`) taking or returning records, and
  functions with more parameters than the symbol table's ten type slots
  (the definition's own parameter locals give the rest).
- Expressions: integer arithmetic and comparisons (unsigned where W uses
  unsigned word operations), bitwise operations and shifts (counts masked
  to six bits), short-circuit `&&`/`||`, `?:`, casts, assignments and
  compound assignments (`<<=` and `>>=` included), `++`/`--`, address-of,
  dereference, field access,
  pointer subscripts, bounds-checked array, slice and string subscripts,
  ranges `a[i:j]`/`a[i:]`/`a[:j]` over arrays, slices and strings (a
  bounds-checked, freshly allocated `{data, length}` descriptor, as the
  native legacy range ABI builds it), array-to-slice decay and decay of
  arrays and slices to their data pointer, record copies,
  `new T`, `new T()` and `new T(field: value, ...)`, C and UTF-8 string
  literals, string equality, direct, indirect and `syscall` calls, the
  `print`/`println` builtins, `enum_name` and the `max`/`min`/`abs`/
  `strlen`/`len`
  helpers, the limb
  and bit intrinsics (`mul_hi`, `mul_wide`, `add_carry`, `shr`, `rotl`,
  `rotr`, `popcount`, `clz`, `ctz`) and the host atomics.
- Generic functions with explicit (`max[int](a, b)`) or inferred type
  arguments, including generic methods: each instantiation is retained as
  an ordinary function under its mangled name (`max$int`), and a generic
  call names it, as does a generic referenced before its declaration
  (the front end retains that reference's mangled instance name).
- Checked owners, with the drops the tree leaves implicit reproduced from
  types as `grammar/safe_cleanup.w` does: moving an owner into an owner
  destination (argument, return, initializer, assignment, `new T(...)`
  field) clears a named source local, parameter or owned field; assigning
  to an owner drops the value it replaces; and owners still in scope are
  dropped, newest first, at block ends, `break`/`continue`, and returns
  (then the function's owner parameters). A drop runs the audited
  destructor for `lib/safe_buffer.w` and `lib/safe_thread.w` records,
  else drops owned fields in reverse order and frees the allocation.
- Floats: literals, arithmetic, comparisons, unary minus, compound
  assignment and `++`/`--`, implicit and `cast` conversions between
  integers, `float32` and `float64`, and mixed integer/float operands, all
  with the native backend's SSE semantics (see below). A `float16` or
  `bfloat16` value is a `float32` rounded to the type: loads widen and
  stores narrow, `float16` with `vcvtph2ps`/`vcvtps2ph` on x86-64 (F16C)
  and `fpext`/`fptrunc` of `half` (`fcvt`) on AArch64, nearest-even like
  the native backends, and `bfloat16` with
  `code_generator/bfloat.w`'s integer rounding.
- C math calls: `sqrt`, `fabs`, `floor`, `ceil`, `trunc`, `fmin`, `fmax`,
  `copysign` and their `float32` `...f` forms, declared `extern` or
  through `c_import`. On x86-64 they are ordinary C imports (libm, linked
  dynamically, below); on AArch64, whose dynamic links are not covered,
  and for a declaration with no import behind it, they lower inline with
  libm's bits:
  `llvm.sqrt`, `llvm.minnum`/`llvm.maxnum`, sign-mask arithmetic, and a
  `cvtt` round trip below 2^52 (2^23) for the roundings, so neither SSE4.1
  nor libm is needed. Other libm functions (`pow`, `fmod`, `fma`, ...)
  stay unsupported.
- f-strings, with every value type the native lowering accepts except
  `var` (integers, `char`, `bool`, enums, `char*`, `string`, `float32`,
  `float64`) and the `{value:spec}` format mini-language, through the same
  `__w_template_*` runtime calls; a string literal or f-string passed
  where a `char*` is wanted decays to its data pointer.
- `lib/testing.w` programs: wllvm builds `__w_test_main` from the retained
  forest the way the native driver synthesizes it (compiler/test_registry.w),
  as a private symbol like native's zero-sized one, and their crash
  handler installs normally.
- `setjmp`/`longjmp`, threads (`lib/thread.w`, raw `thread_create`) and
  `lib/stack_trace.w` / `lib/crash.w` traces (below).
- Statements: `if`/`elif`/`else`, `while`, `for i in range(...)` with one
  to three arguments, cursor loops (`for x in l`, `for i, x in l`,
  `enumerate`, `for k, v in m`, `for k in s`, fixed arrays and slices,
  strings through `lib.utf8`, and `T*` iterables with `T_iter_*`
  functions, generators included), `switch` (int-like, `string` and
  `char*` scrutinees, multi-value cases, `default`), `break`, `continue`,
  `goto` and labels, `pass`, `return`, `yield`, legacy `defer` and checked
  `defer:`, `unsafe:` blocks, `name := value`, parallel assignment
  (`a, b = b, a + b`: every target address, then every value, then the
  stores) and expression statements, including ones through an import
  alias (`deep.x = 42`); a generic container iterates through its
  iterator functions' instantiations (`heap$int` through
  `heap_iter_begin$int`, as `for_iter_generic_require` names them). The
  front end already expands each
  exit's deferred statements into its retained tree (`deferred exit`
  children of `return`, `break`, `continue` and block ends), so they lower
  in order: a record result is copied to the caller's buffer before they
  run, and they run before the exit's owner drops (and before a
  generator's `return` finishes it), as natively.
- Containers: `new list[T]`/`new map[K, V]`/`new set[T]`, map defaults
  (`new map[K, V](value)`, a factory, or an empty inner container),
  `list[T]{...}`/`map[K, V]{k: v}`/`set[T]{...}` literals, `l[i]` as a
  place, `l[a:b]` slices, `m[k]` reads, stores and compound stores,
  `.length`, `in`, every list, map and set method, and the `it` forms
  (`l.map(it * 2)`, `l.filter(...)`, `l.min_by(...)`, ...), and the
  prelude's `print(list)`, `len`, `any`/`all`, `split`/`join`,
  `input`/`read_all`/`ints`/`lines`/`words`. Each lowers
  to the same `structures/` runtime call the native front end makes, with
  the element slot size and key kind taken from the retained types.
- Other forms: method calls (`p.move(1, 2)`, a record receiver passing its
  address), `new T[n]` (`__w_alloc_trap`, then an inline `{data, length}`
  header), `?` on a `wresult[T]*` (an error frees the enclosing generator
  loops, runs the deferred statements in scope and returns the operand, as
  `result_propagate_suffix` does; the front end records those statements
  as `deferred exit` children of the statement holding the `?`, one run per
  `?` in node order, which wllvm keeps off the statement's own child list), W variadic calls (the tail in
  an entry-block array behind a `{data, length}` descriptor, as
  `finish_w_variadic_arguments` lays it out), `var` values through
  `structures/w_dynamic.w`'s box, unbox, operator and text helpers, the
  `debugger` statement (`llvm.debugtrap`, the native `int3`), and
  `raw_asm(c"...")` (its bytes as an inline-assembly `.byte` directive
  clobbering the caller-saved registers).
- Assembly function bodies (docs/projects/asm_functions.md): a block that
  falls through to `portable` is only a fast path, so its W body lowers.
  A block that is the whole function leaves no retained body; the front
  end keeps its assembled x64 bytes (`asm_retained_*`,
  grammar/asm_function.w), and wllvm emits them as module assembly behind
  a SysV shim, `__wllvm_asmfn_<linkage>`, that pushes the arguments in the
  native order (the first deepest, past the sixth from the caller's
  stack), calls the block and pops them. The block's `ret` returns to the
  shim and its saved registers are SysV's, so the shim is an ordinary
  function value too. AArch64 blocks run on the W stack in x28, so an
  arm64 build compiles every function from its portable W body
  (`--no-asm`; `grammar/asm_function.w` requires the two to agree).
- A called prototype that no module defines fails with the native
  link's `declared but never defined` diagnostic.
- The json and protobuf codecs (`to_json`/`from_json`,
  `to_proto`/`from_proto`/`proto_descriptor`): the retained node keeps the
  compiler type index, so wllvm walks the same type table as
  `json_codec_descriptor` and `protobuf_descriptor` and writes the same
  descriptor words as private `i64` array constants (one global per
  value, map, field-array and message descriptor, pointers as `ptrtoint`
  constant expressions; struct and message descriptors shared per
  canonical type, so self-referencing messages resolve), then calls
  `__w_json_encode`/`__w_json_decode` or `pb_to_bytes`/`pb_from_bytes`/
  `pb_from_data`.
- Operator overloads (`a + b` on a record value calls the resolved
  `op$+$T$U` function, a record result through a caller buffer), ndarray
  comma indexing (`m[i, j]` reads through `T_at<n>`, writes and `op=`
  through `T_set<n>`, every operand evaluated once).
- GPU host code: `launch k[grid, block](args)` calls
  `__w_gpu_launch_raw` and `gpu for` calls `__w_gpu_launch` with the
  native argument cells (last argument first) and kernel names, and a
  tile program (`gpu[W] for tile in range(bound)`, grammar/ast_tile.w)
  calls `__w_gpu_launch_tiles` with the name, the bound, the plan's
  logical width and threads, and the bound and captures as cells: the
  retained statement carries the analyzed `tile_program`, whose integer
  header (`&&`/`||` short-circuiting) lowers like the native one. The
  kernels' PTX is the text the in-process front end already produced
  (`code_generator/ptx.w`), and a call of `__w_ptx_module` returns it as a
  constant, byte-identical to the native embedding. As natively, running
  needs `libcuda.so.1`: `lib/cuda.w` has no CPU fallback.

Division and remainder guard zero divisors and signed minimum divided by
minus one and then divide by zero, raising SIGFPE as the native `idiv`
does; an out-of-range array subscript traps with SIGILL (`llvm.trap`).
Calls and operands preserve evaluation order.

Two native memory behaviors are kept explicitly. In a function that calls
`setjmp`, every load and store is volatile, so a `longjmp` back sees each
local's latest value (native locals always live in memory). In a program
that starts threads, every load and store of a global is volatile, so a
thread spinning on a flag another thread sets rereads it.

### Stack traces and crash reports

`lib/stack_trace.w` symbolizes from the running image: it walks the
frame-pointer chain, finds functions in the mapped `.symtab` and lines in
a DWARF 2 `.debug_line`, and stops at the frame named `main`. wllvm
produces that image:

- Functions keep their W names as ELF symbols (`@"name"`); a name defined
  twice, or `memset`/`memcpy`/`memmove`/`_start`, gets a `.<linkage>`
  suffix.
- Every function has `"frame-pointer"="all"`, `"disable-tail-calls"` and
  `null_pointer_is_valid` (a null read faults as natively instead of
  becoming LLVM undefined behavior); clang runs with shrink wrapping off,
  so each prologue starts its function. Once a program reaches
  `lib/stack_trace.w` (every `lib/testing.w` program does, through the
  crash handler), every function is also `noinline`, so `-O2` keeps the
  frames a trace shows.
- Statements leave line markers that become `!dbg` locations in a
  line-tables-only compile unit with `"Dwarf Version"` 2.
- Globals live in `.data` (no `.bss`), and after linking `tools/wllvm.w`
  extends the last `PT_LOAD` to the end of the file, so the section
  headers, `.symtab` and `.debug_line` are mapped at the image base plus
  their file offset, where the reader looks. It does so only when every
  `PT_LOAD` shares one address-to-offset delta and the first maps the ELF
  header: GNU ld's default static layout (clang's default linker here),
  and the AArch64 ld.lld link, which runs with `-z max-page-size=4096 -z
  separate-loadable-segments` (lld's 64KB default leaves an unmapped gap
  after the header that the reader's walk down to it cannot cross).
  Other layouts and IR linked by hand are left alone, and traces then
  print nothing, like a native binary without symbols.
- The lib/signal.w handler thunk passes `(sig, &uc_mcontext)` in rdi/rsi
  on an aligned stack as well as on the W stack, and `st_call_site` also
  accepts LLVM's indirect call forms (`call *%reg`, `call *rel32(%rip)`).

With that, `print_stack_trace`, `stack_trace_collect` and the
`lib/crash.w` report match native frame for frame and line for line
(`stack_trace_test`, `stack_trace_chain_test`, `crash_install_test` and
the `crash_*_fixture` programs compare equal). What differs: a frame's
file is the base name (`crash_deep_chain_fixture.w:29`), since LLVM's
DWARF 2 file table splits the directory off and the reader prints only
the entry's name; register values, addresses and the build-id differ as
they do between any two builds. `__w_test_main` is private and
`alwaysinline`, so a `lib/testing.w` trace goes from `__w_run_tests`
straight to `execute_tests`, as native's zero-sized symbol makes it.

On AArch64 traces print (symbols and lines resolve), but the walk is
`st_scan`'s heuristic one, which can add stale frames: `lib/stack_trace.w`
recognizes only the native prologue (`stp x29, x30, [x28, #-16]!`) as a
frame-pointer image, while LLVM keeps its `x29` frame records on `sp`.
Teaching the reader the AAPCS64 prologue (and the DWARF include
directory) is a change to an audited runtime file whose digest
`compiler/safe_runtime.w` pins, so it is left for review. There is no
AArch64 Linux crash report, natively or here: `lib/crash.w` has no arm64
Linux sigcontext accessors and installs no handler.

A float value travels in its 64-bit word as its bit pattern (a `float32`
in the low 32 bits) and is bitcast around each LLVM `float`/`double`
operation, so it uses the same internal ABI as every other word. The
native semantics are spelled out where LLVM's differ: float `==` is true
and `!=` false on NaN operands (`ucomisd` + `sete`), the ordered
comparisons are false; float-to-integer conversion is the saturating
`llvm.fptosi.sat` (LLVM's `fptosi` is poison out of range), and on x86 a
NaN or a value at or above 2^63 selects `cvttss2si`/`cvttsd2si`'s integer
indefinite `0x8000000000000000` instead; a float cast to a narrow integer
keeps that whole word as natively; integer-to-float takes the whole signed
word. LLVM leaves a NaN result's sign and payload open and folds `0.0 /
0.0` to `0x7ff8...`, so each arithmetic result selects the SSE answer
explicitly: the first NaN operand quieted, else the second, else the
default NaN `0xfff8...` (`0xffc00000` for `float32`).

On AArch64 the same IR follows `bin/wv2 arm64`'s instructions: `fcvtzs`
saturates (NaN gives 0), which is `llvm.fptosi.sat` exactly; `fcmp` with
`cset eq`/`ne` makes `==` false and `!=` true on NaN (the ordered
comparisons stay false, since `<` and `<=` swap into `gt`/`ge`); and with
FPCR.DN clear a signaling NaN operand wins over a quiet one, the first
operand before the second, and the default NaN is positive (`0x7ff8...`,
`0x7fc00000`). `tests/wllvm_float_fixture.w` runs under qemu against the
native arm64 build, as do the container, slice and generator fixtures,
`setjmp_test` and `stack_trace_test`.

### Calls into natively generated code

A function value may point at code the native backend generated at run
time: the in-process REPL (`repl/core.w`), the incremental compiler and
`tests/ast_function_record_test.w` run functions they compiled into their
code buffer, and `lib/dlcall.w`'s trampolines take W's native stack
arguments. Native x86-64 W code takes its arguments on the stack (the
first at the highest offset, the caller popping them) and uses `rbx` as
scratch. So on x86-64 an indirect call of up to six words is inline asm
that loads them into the System V registers (for wllvm's own functions)
and also pushes them in native order, padded to keep the call 16-byte
aligned, with `rbx` and every caller-saved register clobbered. A wider
indirect call pushes its words from an entry-block array, unless some W
function of more than six parameters is used as a value in the program,
in which case it stays an ordinary System V call. The callee is
evaluated after the arguments, as the native call loads it. A runtime
stub used as a value (`repl_error_jump = repl_longjmp`) is its module-asm
twin's address. The symbol table keeps the first `sym_max_param_slots`
parameter types only; later ones come from the definition's parameter
locals.

Not yet supported, and rejected with a diagnostic: records returned
through function values (the native backend does not support them
either), arrays of
records holding fixed arrays (the native backend leaves their element
headers zeroed), an array field of a call's record result (natively its
header's data word is read as a descriptor), `\u` escapes in `raw_asm`, and the `get_context`/`store_context`
stubs. A container trap (out-of-range
index, missing key) prints its message and then the stack trace.

Generators are stackful coroutines (`lib/generator.w`) and lower with the
native runtime unchanged. The body is an ordinary function whose last
parameter is the hidden `__w_gen_self`; `yield v` calls
`__w_gen_yield(self, v)`, and `return` or falling off the end calls
`__w_gen_return(self)`. A call `counter(a, b)` stores its arguments into
an entry-block argv (last argument first) and calls
`__w_gen_create(@wg<n>, argv, argc)`. `__w_gen_create` seeds the new
stack for the native stack-argument convention (a zero return address,
then self, then the arguments), so `@wg<n>` is a per-generator entry
thunk: it reads those words relative to
`llvm.addressofreturnaddress` and calls the body with register
arguments. `"stackrealign"` covers the stack, which is not call-aligned
there. `gen_switch` is module assembly with the native stub's protocol:
push rbx, rbp and r12-r15, store rsp through the first argument, load the
second, pop and return.

AArch64 follows `lib/__arch__/arm64`'s generator ABI
(`__w_gen_switch_regs()` = 1): `__w_gen_create` lays the new stack out
top down as the arguments, self, a zero return slot, the function and a
zero `x29`, with the resume point at the `x29` slot. `gen_switch` is
`stp x29, x30, [sp, #-16]!`, store `sp` through `x0`, `sp = x1`, `ldp
x29, x30, [sp], #16`, `ret`, so the first switch into a new generator
returns to the function word. That is `__wllvm_genentry_<n>`, a module-asm
stub that passes the old `sp` (the frame) in `x0`, aligns `sp` and calls
`__wllvm_genbody_<n>(frame)`, which loads self at frame + 8 and argument
i at frame + 16 + 8 * (count - 1 - i) and calls the body. Each switch is
an inline-asm `bl __wllvm_gen_switch` that clobbers every register but
`x18`, `x29` and `sp` (`x2`-`x28`, `x30`, `q0`-`q31`, flags, memory),
so nothing LLVM holds in a register crosses the switch. A cursor loop over a generator calls `gen_free`
on its exit edges, and a `return` inside such loops frees each enclosing
generator first, as `for_cleanup_emit_all` does.

## Oracle and yardstick

`bin/wllvm_oracle` (`tools/wllvm_oracle.w`, issue #938) runs both
measurements. Neither target is in `tests`: both need clang, and the
differential builds every test program twice. The scheduled workflow
`.github/workflows/wllvm-oracle.yml` runs them.

```sh
./wbuild wllvm_differential   # fails on a difference that is not listed
./wbuild wllvm_bench          # prints the comparison table
bin/wllvm_oracle diff --only <program> --out bin/wo   # one program
```

**Differential.** Every `tests/*.w` that defines `main` or imports
`lib/testing.w` is built by `bin/wv2 x64` and by `bin/wllvm` (clang
-O2). A program the native compiler rejects is an expected-failure
fixture and is only counted. Both executables run from the repository
root under the same path, with no arguments and an empty standard
input, and their standard output and exit status are compared.
Standard error is not compared: a stack trace names files and
addresses differently in the two builds. The comparison ignores two
things and nothing else:

- `0x` followed by hexadecimal digits compares equal to any other such
  number. The native x64 executable is position independent and the
  LLVM one is a fixed-address static executable, and the two lay out
  code and data differently, so a printed address never matches. The
  native build keeps its PIE default: building it `--no-pie` would
  compare something other than what the tests run.
- A program whose native build does not print the same thing twice
  cannot be compared with anything. When the two builds differ, the
  native executable runs once more, and if that run differs from its
  own first run the program is reported as "not comparable" instead of
  as a difference between the backends.

A crash is compared like any other ending. Both builds carry
`lib/crash.w`'s handler, which reports a fatal signal on standard
error and ends the process the same way under either backend, so the
exit status and the lines printed before the crash are still compared.

`tools/wllvm_known_differences.txt` is the checked-in list of expected
results, one program per line with its reason: `differs` for a program
whose two builds are known to differ (or that `bin/wllvm` cannot build,
or that is not comparable), `skip` for a program that is not run at all
(a server, a sweep that outlasts the time limit). The run fails on any
difference, rejection by `bin/wllvm` alone, time-out or "not
comparable" program that is not in the list. A listed program that now
compares equal is reported as "no longer different" without failing
the run, because a few listed programs differ only on some runs. The
report is `bin/wllvm_differential/report.txt`, and
`bin/wllvm_differential/differences/` holds each differing program's
two outputs.

Run of 2026-12-23 (`./wbuild wllvm_differential`, x86-64 Linux, Clang
18.1.3, the tree at 8a2564e, 74 minutes with four workers on a shared
four-core machine):

| | Programs |
| --- | --- |
| `tests/*.w` | 1,359 |
| Not programs (no `main`, not built on `lib/testing.w`) | 130 |
| Rejected by the native compiler (expected-failure fixtures) | 240 |
| Listed `skip` | 6 |
| Built both ways and run | 983 |
| Identical | 945 |
| Known differences, each listed with its reason | 38 |
| New differences | 0 |

The 38, by cause (the list has the reason for each program):

| Cause | Programs |
| --- | --- |
| `bin/wllvm` rejects a construct newer than its emitter: `match`, `for` over a checked container or slice, a generic function instance used as a value, a cast at the start of a statement, a static data block, four smaller ones | 18 |
| `bin/wllvm` builds the program but replaces a function it cannot lower by a trap, which the program then calls (the checked containers' constructors) | 4 |
| `bin/wllvm` frees a generic checked container's descriptor without its audited destructor, or a foreign owner without its release function; the fixture's own leak count fails | 3 |
| A fixed-array bounds trap ends in `llvm.trap` (SIGILL) under wllvm and in the runtime's trap (status 1) natively | 2 |
| The test is about the native executable: in-process addon compilation, PIE and RELRO layout, decoding its own machine code, allocation call sites, an `extern` C variable | 6 |
| `bin/wllvm` does not keep the native guarantee that every memory access the source names is performed: LLVM hoists a load out of a spin loop | 1 |
| The result is not a function of the source: a sum of stack addresses, a process id in a printed path | 3 |
| A defect of wllvm's own `thread_create` stub (it writes through a failed stack `mmap`) | 1 |

None of the 38 is a miscompilation by the native back end. The first
three rows, 25 programs, are places where `bin/wllvm` has not followed
the front end since October (then it rejected nothing the native
compiler accepted, and 795 of 801 programs compared equal); they are
its backlog, and the list is where it is kept. The six `skip` entries are two servers, a program
that spins until a debugger kills it, and three sweeps that outlast the
ten-minute limit the target gives each run.

The count of natively rejected programs depends on the checkout: about
twenty test programs import a module that another target generates
into `bin/`, so they build only where `./wbuild tests` has run. On a
fresh checkout they are counted as rejected and not compared.

**Benchmarks.** `./wbuild wllvm_bench` builds every `tests/bench`
program both ways, checks that the two builds print the same checksum,
and prints the best wall time of three runs and the callgrind
instruction count of one run. The instruction counts are exact and
comparable between machines; the times are not.

Run of 2026-12-23 (`./wbuild wllvm_bench`, the same machine and tree;
every program printed the same checksum under both builds):

| program | native x64 ms | wllvm ms | native / wllvm | native x64 Ir (millions) | wllvm Ir (millions) | native / wllvm |
|---|---|---|---|---|---|---|
| inflate_corpus | 208 | 102 | 2.04x | 2415.7 | 1604.9 | 1.51x |
| map_ops | 979 | 652 | 1.50x | 4435.6 | 2996.8 | 1.48x |
| matmul_256 | 207 | 163 | 1.27x | 1707.7 | 849.1 | 2.01x |
| regex_backtrack | 283 | 177 | 1.60x | 3752.2 | 2989.3 | 1.26x |
| regex_pathological | 444 | 258 | 1.72x | 6252.2 | 3759.1 | 1.66x |
| sha256_1m | 153 | 99 | 1.55x | 2490.0 | 1507.4 | 1.65x |
| sieve | 305 | 305 | 1.00x | 852.7 | 771.3 | 1.11x |
| siphash_keys | 197 | 150 | 1.31x | 1287.0 | 860.2 | 1.50x |
| strcmp_sort | 370 | 215 | 1.72x | 1434.8 | 679.1 | 2.11x |
| sum | 185 | 1 | | 2400.1 | 0.1 | |

LLVM folds `sum` to a constant, so it has no ratio. Over the other nine
the native x64 code executes 1.56 times the instructions of the LLVM
build (geometric mean; 1.11 to 2.11) and takes 1.50 times the wall time
on this loaded machine. That instruction ratio is the distance a
native optimisation unit (C5 of `rust_gap_plan.md`) reports against:
rerun `./wbuild wllvm_bench` and quote the column.

`./wbuild wllvm_oracle_test` (in `tests`) checks the tool itself on
the small corpus under `tests/wllvm_oracle/`, with the 32-bit compiler
standing in for the oracle, so it needs no clang.

## Evidence (2026-10-25)

Differential corpus: every `tests/*.w` program with a `main` or built on
`lib/testing.w` (1035 programs) was built by `bin/wllvm` (clang -O2) and by
`bin/wv2 x64`, and both executables were run with no input; stdout and
exit status were compared with `0x` addresses masked. 234 programs are
rejected by the production front end itself (expected-failure fixtures),
and wllvm rejects none of the rest. Of the remaining 801, 795 behave
identically. The six that differ:

- `cli_types_probe` and `array_cast_warning_fixture`: their native
  binaries return a different exit status on every run (they exist to be
  compiled for warnings or read by `w symbols`).
- `elf_relro_test`: inspects the native ELF layout at fixed addresses.
- `extern_data_test`: `extern int optind` is a word in W but 4 bytes in
  libc; natively the GOT copy is zero-extended, under wllvm the read goes
  past libc's object.
- `repl_retained_emit_test` and `regalloc_diff_test`: harness artifacts
  (a SIGPIPE race in the REPL child, and a 25-minute sweep whose orphaned
  native shards shared output paths with the wllvm run). Both pass when
  run alone.

Of the programs that need hardware or libraries this machine lacks
(`libcuda.so.1`, macOS frameworks, wasm hosts, the 32-bit loader), wllvm
builds the same binaries, which fail at load exactly as the native ones.

Benchmarks: all nine `tests/bench` programs, best of five wall times on
the development container (x86-64, Clang 18.1.3). W x64 is `bin/wv2 x64`
with its default register promotion; the C column is the `tests/bench/c/`
twin at `clang -O2`. Every build prints the same checksum.

| program | W x64 | wllvm -O0 | wllvm -O2 | C clang -O2 | W x64 / wllvm -O2 |
|---|---|---|---|---|---|
| sum | 0.245s | 1.399s | folded | folded | |
| sieve | 0.547s | 0.910s | 0.511s | 0.502s | 1.07x |
| sha256_1m | 0.279s | 0.449s | 0.134s | 0.122s | 2.09x |
| regex_backtrack | 0.343s | 0.882s | 0.239s | 0.198s | 1.43x |
| matmul_256 | 0.218s | 0.608s | 0.165s | 0.167s | 1.32x |
| siphash_keys | 0.811s | 1.429s | 0.627s | 0.604s | 1.29x |
| strcmp_sort | 0.433s | 0.721s | 0.296s | 0.239s | 1.46x |
| inflate_corpus | 0.279s | 0.486s | 0.132s | 0.071s | 2.11x |
| regex_pathological | 0.563s | 0.888s | 0.255s | (no twin) | 2.21x |

At `-O2` the LLVM build of the W source runs 1.07x to 2.2x faster than
W's own x64 code and within about 20% of the hand-written C twins, except
`inflate_corpus`, which is still 1.9x behind its C twin. `-O0` is
slower than W x64 because every local stays in memory.

## Tests

```sh
./wbuild wllvm_test
./wbuild tests
```

`wllvm_test` always checks deterministic IR, its memory and library
lowering, unsupported-program diagnostics, CLI errors and input/output
identity protection, including preservation of existing output on
rejected input. When `clang` is on `PATH`, it also builds
`tests/wllvm_scalar_fixture.w`, `tests/wllvm_memory_fixture.w`,
`tests/wllvm_container_fixture.w`, `tests/wllvm_slice_fixture.w`,
`tests/wllvm_generator_fixture.w`, `tests/wllvm_forms_fixture.w`
(methods, `new T[n]`, `?`, `var`, variadics, a generic iterable,
`raw_asm`, an alias statement and GPU-free launch stand-ins),
`tests/wllvm_asm_fixture.w` (whole-body x64 asm functions: eight
arguments, labels, a function value, a `portable` fall-through),
`tests/tile_ptx.w` (tile launches and the embedded PTX module),
`tests/wllvm_codec_fixture.w` (json and protobuf round trips),
`tests/wllvm_operator_fixture.w` (operator overloads, ndarray indexing,
an asm function),
`tests/wllvm_generic_fixture.w` (generics and checked owners),
`tests/wllvm_extern_fixture.w` (libc and libm calls through the C ABI,
variadic, float and narrow-integer signatures, an alias, an imported
object and a `c_import` constant; linked dynamically),
`tests/wllvm_float_fixture.w` (floats, NaN and conversion edge cases,
f-strings), `tests/wllvm_registry_fixture.w` (the synthesized test
registry), `tests/wllvm_runtime_fixture.w` (`setjmp`/`longjmp`, a thread,
`stack_trace_collect` frames and lines, compound shifts, `float16` and
`bfloat16` storage) and `tests/wllvm_math_fixture.w` (the C math calls,
bit for bit against libm) and `tests/wllvm_half_fixture.w` (`float16` and
`bfloat16` rounding, overflow and NaN payloads; also run on AArch64) and
`tests/wllvm_control_fixture.w` (`switch`, `defer`, `goto`, records by
value) with W's x64 backend and with wllvm at `-O0` and `-O2` and
compares exit status
and both output streams, builds hand-linked IR with the documented flags,
checks the division and bounds traps, checks that the crash reporter
prints the native frames and lines for `tests/crash_deep_chain_fixture.w`
(without the heuristic-scan note) and SIGFPE for
`tests/crash_div_zero_fixture.w`, and checks that a library trap stub
leaves the rest of the program working. Without Clang it reports the
native comparison as skipped; the structural and rejection checks still
run. No LLVM dependency is added to the seed or the production compiler's
import graph.

## Next steps

1. Device code through LLVM's NVPTX backend: feasible as a follow-up.
   wllvm would outline each `kernel` and `gpu for` body into its own
   module with the `nvptx64-nvidia-cuda` triple, map the thread and block
   builtins to `llvm.nvvm.read.ptx.sreg.*` intrinsics, put kernel pointer
   parameters in the global address space (`addrspace(1)`) and mark the
   entries with `ptx_kernel`, then embed `llc`'s PTX where the native PTX
   text goes today. The host side would not change.
2. Other targets: AArch64 Darwin (Mach-O, `svc #0x80` with BSD numbers
   and code signing) and win64 would need their own entry and system-call
   layers.
