# W — a self-hosting systems language and toolchain

W is a small, self-hosting compiled language that started as a fork of Edmund
Grimley Evans' `cc500` C compiler and has since diverged into its own language.
The compiler is written in W (`w.w` plus the modules it imports), compiles
itself, and is bootstrapped from a pinned binary seed that `./wbuild`
downloads from GitHub Releases on first build. It targets 32-bit
x86 and 64-bit x86-64 Linux (plus arm64 Linux/macOS, win64 PE, and
wasm32/WASI), emitting executables directly — there is no assembler,
linker, libc, or other external toolchain dependency.

This README is the orientation document for the repository. It is written
primarily for AI agents (and new contributors) who need to understand the
project quickly and make correct changes.

## Quick facts

- **Language style**: C-like semantics with Python-like surface syntax.
  Whitespace-significant, **tabs** for indentation (spaces produce a compiler
  warning), blocks open with `:`, no semicolons, `#` line comments.
- **Compiler architecture**: single-pass, syntax-directed code generation
  (cc500 heritage). By default each expression, statement and executable
  declaration is parsed into a small AST and lowered at once through backend
  visitors; images are byte-identical to the older streaming front end, which
  `--streaming` still selects (until it is retired). `--ast-required` also
  rejects any expression that would fall back to streaming, and
  `./wbuild ast_expression_suite` runs the whole test suite that way. Bodies
  are still visited incrementally; there is no retained whole-module AST or IR
  yet. See the [production AST status](docs/projects/ast_migration.md).
- **Bootstrap seed**: `./w` at the repo root is a statically linked
  **32-bit x86** ELF binary of the compiler. It is not committed: `./wbuild`
  downloads it from the GitHub release pinned in `SEEDS` (sha256-verified)
  when it is missing. It runs on x86-64 Linux hosts without a 32-bit libc
  because it is static. Never hand-edit it; it is only replaced via
  `./wbuild update` locally, or by bumping `SEEDS` to a newer release
  (`docs/release.md`). `./w_darwin` is its Apple Silicon sibling — an
  ad-hoc-signed **arm64 Mach-O** seed that bootstraps the toolchain
  natively on macOS (`./wbuild build_darwin` / `verify_darwin` /
  `update_darwin`).
- **Output**: static ELF executables by default (x86 via
  `code_generator/elf_32.w`, x86-64 via `elf_64.w`, the latter as a
  static PIE unless `--no-pie`), with DWARF line-number info for gdb. Programs declaring `c_lib`/`extern` get PT_INTERP/PT_DYNAMIC
  headers and eager GOT relocations for real dynamic linking against shared
  libraries such as libc (`code_generator/elf_dynamic.w`, `ffi.w`).
- **No package manager, no services**: everything is driven by `./wbuild`,
  a W-native manifest-driven build executor.

x64 Linux executables are position-independent (PIE, loaded at a
randomized address) by default; `./bin/wv2 x64 --no-pie file.w -o out`
gives the fixed-address `ET_EXEC` image instead. Dynamic ELF output also
protects its GOT with GNU RELRO. See
[PIE and RELRO](docs/projects/pie_aslr.md) for scope and debugger usage.

## Build, verify, test

The `bin/` output directory is `.gitignore`d; `./wbuild` creates it,
downloads the pinned seed if it is missing, and bootstraps everything else
it needs from that seed (`rm -rf bin` resets the world).

```sh
./wbuild build    # bootstrap: ./w x64 w.w -> bin/wv2 -> x86 wv3 -> wv4 -> wv5
./wbuild verify   # self-host fixpoint: wv3 == wv4 == wv5 (key regression guard)
./wbuild tests    # full suite: verify, x64 fixpoint, lib/structure/grammar
                  # tests, warnings, REPL, debugger, dynamic linking, hello
./wbuild update   # after verify_x64: archive current seed, promote the bin/wv3_64 fixpoint to ./w
```

Compile and run an arbitrary program:

```sh
./bin/wv2 file.w -o out && ./out          # 64-bit x86-64 (the default)
./bin/wv2 x86 file.w -o out && ./out      # 32-bit x86
./bin/wv2 file.w > out && chmod +x out    # without -o, the ELF goes to stdout
```

CLI shape: `w [x64] <file.w>... [-o output]` (see `compiler/compiler.w`).

Other useful targets:

```sh
./wbuild wsh         # standalone W shell: bin/wsh or bin/wsh -c 'echo hello | wc -c'
./wbuild wdbg        # build the in-process debugger (bin/wdbg)
./wbuild wdbg_web    # browser debugger: bin/wdbg_web file.w prints an https URL
./wbuild wmermaid wmermaid_editor # native Mermaid tools: docs/projects/mermaid.md
./wbuild wgrind      # heap checker: bin/wgrind [--native] bin/program [args...]
./wbuild wgrind_native # experimental Linux x64: bin/wgrind --native-exec bin/program
./wbuild wllvm       # optional LLVM backend: bin/wllvm file.w -o out (needs clang; .ll for IR only)
./wbuild wvm         # Linux x64 KVM cells: bin/wvm run tests/hello.w
./wbuild wvm_init    # Linux guest PID 1; wvm box --kernel FILE --initrd FILE
./wbuild wvmd        # persistent Linux-box session scheduler
./wbuild wvm_pool_bench # cell CoW sharing and reset benchmark
./wbuild verify_x64  # x64 self-host fixpoint (wv2_64 == wv3_64 == wv4_64);
                     # the first cmp also proves output is host-word-size independent
./wbuild verify_pgo  # the same fixpoint with --profile-use=profiles/self.wprof (x86, retained AST, x64);
                     # part of 'tests' (docs/projects/register_allocation_pgo.md)
./wbuild profile_refresh  # regenerate profiles/*.wprof from --profile-generate runs (self-compile + tests/bench)
./wbuild profile_check  # staleness report for the committed profiles (bin/wprof stats); never fails
./wbuild ast_expression_suite  # full suite with --ast-required (no expression fallback)
./wbuild warning_test  # asserts the compiler's type/style warnings
./wbuild lint_test   # asserts 'w check --lint' / '--fix' (docs/projects/lint.md)
./wbuild wfmt        # bin/wfmt, the rewriting formatter (docs/projects/wfmt.md)
./wbuild cuda_smoke  # GPU-only: hand-written PTX vector add through libcuda (not part of 'tests')
./wbuild cuda_test   # GPU-only: W kernels + 'gpu for' end to end (not part of 'tests')
```

The [LLVM offload backend](docs/projects/llvm.md) visits the production
retained AST, emits LLVM IR, and links x86-64 or arm64 Linux executables with
an external Clang; at `-O2` they run 1.1x to 2.2x faster than W's own x64
code. Ordinary W builds do not need LLVM.

Apple Silicon Macs can run static ARM64 W cells through the
[Hypervisor.framework backend](docs/projects/vms_darwin.md). Run
`sh tools/mac/run_vm_tests.sh` for the required native gate, or
`./wbuild wvm_darwin wvmd_darwin` to build the signed CLI and daemon.

The [VM runner](docs/projects/vms.md) executes static x64 W cells with
checked syscall access, explicit filesystem/TCP capabilities, guest threads,
and timeouts. Ready-cell snapshots support CoW clones and RAM pools.
Linux boxes use QEMU/KVM and W PID 1 for repeated commands, separate output,
private workspaces, live RAM/device snapshots and guest exit status. Cell pools
can retain vCPUs across leases. `wvmd` provides optional delegated cgroup-v2
host quotas and bounded concurrent
sessions over local JSON-RPC. Source compilation happens on the host;
execution requires `/dev/kvm` and never falls back to host execution.

Run the foreground daemon directly (not inside a captured build step):

```sh
./bin/wvmd serve --socket bin/wvmd.sock --max-active 4 --max-pending 16
```

See [agent VM usage and limits](docs/projects/vms.md#persistent-commands-and-private-workspaces)
for image assembly, session commands, resource policies and benchmarks.

There is no separate linter binary. The compiler's own warnings (type
mismatches, spaces-instead-of-tabs, missing trailing newline) are always
on and asserted by `./wbuild warning_test`; `w check --lint file.w` adds
opt-in lint rules (unused locals, unreachable code, shadowing,
assignment as a condition, self-assignment, duplicate imports, and
whitespace/line-width rules) for the named files, and `w check --fix
file.w` rewrites their mechanically fixable whitespace issues in place
(docs/projects/lint.md). `bin/wfmt` goes further and rewrites the spacing
inside lines in one canonical style (docs/projects/wfmt.md). Compile-diagnostic fixtures carry
their expected messages as `# expect_stderr:` / `# reject_stderr:` /
`# expect_fail` directive lines in their own header comments;
`bin/wfixture` (`tools/wfixture.w`) compiles each fixture and asserts
the directives against the captured stderr and exit status, so the
frozen message text lives next to the code that provokes it instead of
in `build.base.json`. (A `<fixture>.w.expect` sidecar with the same
directive lines is the fallback for a fixture whose exact bytes are the
test; none needs it today.)

`./wbuild` bootstraps `tools/wexec.w` (a manifest-driven executor written
in W) and runs targets from the build manifest — `./wbuild --list` shows them
all. Targets run in parallel (`-j N` to override the CPU-count default)
and toolchain targets are skipped via content-hash caching when their
sources are unchanged (`--no-cache` forces reruns). The manifest is not
committed: bin/wexec generates it in memory on every run from the
hand-maintained `build.base.json` plus every conventional `*_test.w`
source in the tree (`./wbuild manifest` writes a copy to `bin/build.json`
for reading; `./wbuild manifest_check`, part of `tests`, fails when
generation fails). Design notes in `docs/projects/wexec.md`.

Repository host utilities and regression harnesses are written in W. Build a
utility with `./wbuild <target>`, then invoke `bin/<target>` from this checkout;
for example, `./wbuild android_build android_smoke`, `./wbuild wvm_image`,
`./wbuild storage_bench`, or `./wbuild qualify_native`. The grammar sweep's
existing `sweep_grammars_v4.sh` entry point builds and invokes `bin/antlr_sweep`.
Python remains for independent reference work: PyTorch and Node comparisons,
ANTLR/Valgrind oracles and their contract tests, the QEMU fleet comparison,
foreign-host ABI checks, and Pillow/cryptography/zoneinfo fixture generation.
The native Mac/device gates still require their actual hardware and SDKs.

On x64 Linux, `./wbuild compiler_shared` builds the compiler implementation
as `bin/libwcompiler.so` and its small launcher as `bin/wcompiler_shared`.
`./wbuild compiler_static` links the same implementation from a compiled
archive into the standalone `bin/wcompiler_static`.
Source-owned library targets and `link=` connect separately built shared
libraries or compiled `.wa` static archives;
see [building and linking libraries](docs/projects/build_libraries.md).

wexec captures each step's stdout/stderr to check expectations, so it
cannot host a live prompt, a full-screen debugger, or a
serve-until-Ctrl-C process. Those conveniences are one-liners instead of
targets:

```sh
./bin/wv2 repl.w -o bin/repl && ./bin/repl    # interactive REPL prompt
./bin/wv2 x64 graphics/demo.w -o bin/graphics_demo && ./bin/graphics_demo
                                    # demo window (X11); close it to exit,
                                    # or pass --frames N to auto-exit
./bin/wv2 tests/tcp.w -o bin/tcp && ./bin/tcp       # echo server for hand
./bin/wv2 tests/whttp.w -o bin/whttp && ./bin/whttp # testing; Ctrl-C ends
ddd ./bin/<binary>                  # or gdb: debug any freshly built test
sudo stap -e 'probe syscall.write { printf("%s[%d] -> %s(%s)\n", execname(), pid(), name, argstr) }'
                                    # trace write syscalls (swap in
                                    # syscall.socket / syscall.sendto)
rasm2 -a x86 -b 32 -C "mov eax,[esp+4]; jmp eax"    # encoding lookups
```

Host requirement: `dynamic_test` (part of `./wbuild tests`) produces a 32-bit
dynamically linked binary, so the host needs the i386 loader and libc
(`/lib/ld-linux.so.2`; on Debian/Ubuntu:
`sudo dpkg --add-architecture i386 && sudo apt-get update && sudo apt-get install -y libc6:i386`).
Everything else, including the seed and the 64-bit dynamic test, works on a
stock x86-64 system.

## Repository layout

| Path | Contents |
|---|---|
| `SEEDS` | Pins {release tag, asset, sha256} for each bootstrap seed binary |
| `w` | x86-64 static ELF seed binary (downloaded per `SEEDS`, gitignored) |
| `w_darwin` | arm64 Mach-O seed (ad-hoc signed) for native macOS bootstrap (downloaded per `SEEDS`, gitignored) |
| `w.w` | Thin compiler launcher; command dispatch and the reusable entry point live in `compiler/cli.w` |
| `compiler/` | Driver, tokenizer, symbol table, type table |
| `grammar/` | One module per grammar rule; parsing and code emission are fused |
| `grammar.w`, `codegen.w` | Umbrella modules that import the grammar/ and code_generator/ trees |
| `code_generator/` | Byte emitter, x86/x64 encoders, ELF32/ELF64 writers, dynamic linking, DWARF |
| `lib/` | Standard library: syscalls, memory, strings, math, format, args, env, process (spawn/pipes/wait/timeouts), the generic `wresult[T]` result type, assert/testing. `./wbuild library_reference` generates an API reference for `lib/` and `structures/` in `bin/library_reference.md` (`tools/libref.w`) |
| `lib/__arch__/{x86,x64}/` | Per-architecture modules (syscalls, register context, ELF introspection) selected by the reserved `__arch__` import segment |
| `structures/` | Runtimes for the built-in containers and builtins: `hash_table.w` (`map`/`set`), `w_list.w` (`list[T]`), `string.w` (string builder, f-strings), `prelude.w` (`print`, `input`, ...), `w_dynamic.w` (`var`), `json_codec.w` (`to_json`/`from_json`); plus `json.w` (JSON parser/serializer), `bitset.w`, `deque.w`, `heap.w` and their tests |
| `repl.w` | Interactive REPL: compiles each entry into an mmap buffer and calls it; definitions persist |
| `debugger/` | `wdbg`, an in-process SIGTRAP debugger driven by `debugger` statements |
| `tests/` | End-to-end test programs and compile-only warning fixtures |
| `docs/` | Design notes; `docs/projects/` holds larger design docs |
| `wbuild`, `build.base.json`, `tools/wexec.w`, `tools/wbuildgen_lib.w`, `tools/wbuildgen.w` | The build system: W-native manifest-driven executor; the manifest is generated in memory from `build.base.json` + the tree on every run |
| `tools/promote_seed.w` | Backs up a seed to `old/` and installs the new one for `./wbuild update` / `update_win` / `update_darwin` |

## Language snapshot

The [language reference](docs/language_reference.md) covers types, the integer model, undefined behaviour and reserved names in detail.

Implemented and covered by tests:

- Types: `int`, `char`, explicit-width integers through `int32`/`uint32`
  (including the 1-byte built-in `byte` — a type name, so an identifier
  called `byte` breaks at statement position, where `byte = 5` parses as
  a malformed declaration), x64-only `int64`/`uint64`, `bool`, pointers
  (`int*`, `char**`, ...),
  structs with mixed-width fields, by-value struct parameters and returns,
  `type` aliases, `const`, `enum`, `union`, typed function pointers
  (`fn(T, ...) -> U`), fixed local/global/struct arrays (`T[N]`), slices
  (`T[]`), UTF-8 `string`, built-in `map[K, V]`, `set[K]` and growable
  `list[T]` (struct values stored by value; see
  `docs/projects/typed_containers.md`), `new type(args)` constructor-style
  allocation, and `new T[n]` heap arrays.
- Generics: monomorphized generic functions and structs
  (`T max[T](T a, T b)`, `struct pair[T]`) with explicit instantiation
  (`max[int](3, 5)`, `pair[int]`) and call-site type-argument inference
  for functions defined before the call (`max(3, 5)`); see
  `docs/projects/generics.md`.
- Floating point: `float`/`float32` on every target and `float64` on every
  64-bit-word target (x64, win64, arm64, arm64_darwin, gpu kernels; a
  compile error on the 32-bit x86 and wasm targets), with decimal literals
  with exponent forms, arithmetic/comparisons, int<->float coercions,
  function parameters/returns, fields/pointers, the C float ABI, `ftoa`,
  `f64toa`, and the `lib/fmath.w`/`lib/fmath64.w` math libraries, checked
  by TestFloat-derived conformance vectors on x86 and x64. `float16` and
  `bfloat16` are 2-byte storage types on every backend: loads and W
  function results widen to float32, stores narrow with nearest-even
  rounding in the default FP environment. Float16 on x86/x64/win64
  requires F16C (Ivy Bridge/Zen or newer; no software fallback); ARM64
  and PTX use native conversions and Wasm uses software conversion.
  Bfloat16 uses integer conversions without a special CPU requirement.
  The REPL and debuggers display both formats numerically.
  See `docs/projects/float.md`, including its per-target support table and
  "Known MVP semantic differences" section (NaN comparisons, signed zeros,
  int-conversion overflow, a literal-width cross-target gotcha, and where
  arm64/wasm differ from x86).
- Expressions: full C-style operator set — arithmetic, shifts, relational
  (C-style, not chained: `3 > 2 > 1` is 0), equality, bitwise, `&&`/`||`/`!`, unary `+`/`-`, `&`/`*`
  address/deref, compound assignment (`+=`, `-=`, `*=`, `/=`, `%=`, `&=`,
  `|=`, `^=`, `<<=`, `>>=`; integer, float and pointer scalar targets,
  including map index targets `m[k] += v` with the key evaluated once —
  struct targets are rejected), `[]` indexing, typed buffer slicing (`start:end`), struct
  field access, method-call sugar (`p.move()` -> `point_move(&p, ...)`),
  map/set indexing and membership with `in`, counter-style
  `m.add(key)`/`m.add(key, delta)` accumulating integer map values from
  zero for missing keys, `m.keys()`/`m.values()`/`s.keys()`
  insertion-order list snapshots (compose with `list` methods:
  `m.keys().sort()`), `list[T]` indexing (negative indexes count from
  the end: `l[-1]`) and copying slices (`l[i:j]` with open and negative
  bounds),
  `l.push(v)`/`l.pop()` and container `.length`, container `.free()`
  (releases the container's owned storage — element/value pointers are
  not chased, and post-free use is caller error like `lib/memory.w`'s
  `free()`), explicit `cast(T, expr)`, `sizeof(T)` (a type's size in
  bytes as a compile-time int; W structs are packed, and it always equals the
  `&p[1]` indexing stride),
  postfix `?` error propagation on the generic `wresult[T]` result type
  (unwrap the payload, or return the error to the caller; see
  `docs/error_results.txt`), hex literals (one with bit 31 set
  sign-extends into the word-sized `int` on every target — `0xffffffff`
  is `-1` even on x64, so `x & 0xffffffff` never truncates; build 32-bit
  masks at runtime like `lib/sha256.w`'s `sha256_mask32`), UTF-8 `"..."`
  literals with `\u`/`\U` escapes (a `string` that also decays to its
  NUL-terminated `char*` wherever a `char*` is expected, so `c"..."` is
  optional there), `==`/`!=` on two `string` values comparing contents
  (`char*` comparisons stay pointer comparisons), f-strings with format
  specs (`f"{n:04x} {f:.3} {name:>10} {c:c}"`, float interpolation; see
  `docs/projects/template_strings.md`), `enum_name(e)` reflection, and
  explicit legacy C strings via `c"..."`.
- Compile-time constant expressions in global initializers, parameter
  defaults and enum values: `const int PAGE = 4 * KB`,
  `perm_all = perm_read | perm_write`, `sizeof(T)`, shifts and bit
  operations, folded in 32-bit arithmetic with overflow errors.
- 32-bit limb intrinsics for multi-precision arithmetic (#213):
  `mul_hi(a, b)` (high 32 bits of the unsigned 32×32 product),
  `mul_wide(a, b, &hi)` (low half returned, high half stored to `hi`) and
  `add_carry(a, b, &carry)` ((a+b) mod 2^32, carry-out 0/1 stored to
  `carry`). All three read only the operands' low 32 bits, as unsigned,
  and results follow the masked-32-bit-word convention above
  (zero-extended on the 64-bit targets). They parse as ordinary calls and
  lower to 1–4 instructions per backend (x86/x64 `MUL`/`ADC`, arm64
  `UMULL`); a user symbol with the same name that is defined before the
  call site takes precedence.
- Script ergonomics, wave 5 (`docs/projects/golf_ergonomics.md`):
  `it`-expressions for list methods, compiled as inline loops so the
  enclosing function's locals stay visible (`l.map(it * k)`,
  `l.filter(it % 2 == 0)`, `count`/`any`/`all`/`index`/`sum`/`min`/`max`
  of an expression, key-based `sort_by`/`sorted_by`/`min_by`/`max_by`
  such as `people.sort_by(it.age)`), `l.reversed()`, import-free
  `lines()`, `words()`, `split(s)` (whitespace; `split(s, ch)` too) and
  `join(l, sep)`, named-field construction (`new T(y: 2, x: 1)`,
  `T(x: 1)`; omitted fields are zero), and uniform call syntax
  (`x.f(args)` calls `f(x, args)` where no field, method or built-in
  pseudo-method claims `.f`) — so
  `println(ints().filter(it % 2 == 0).map(it * it).sum())` is a whole
  program.
- Statements: `if`/`else`, `while`, `for int i in range(start, end, step)`
  (1–3 args), `for x in <container>` over built-in lists/maps/sets and any
  struct-pointer type providing the four cursor functions
  `T_iter_begin/done/next/value` (see `tests/for_container_test.w`
  and `docs/projects/iteration.md`), `for int cp in string` codepoint iteration,
  `switch`/`case`/`default` (multi-value `case a, b:` clauses, implicit
  break with no fallthrough, `default` last; `break` exits the switch while
  `continue` targets the enclosing loop; int-like, `string` and `char*`
  scrutinees, the text ones comparing cases by contents), `break`, `continue`, `return`,
  `debugger` (emits `int3`), and Go-style `defer <call>` (function-scoped,
  LIFO at every exit; the deferred expression is re-emitted at each exit
  point, so it is evaluated at exit time — see `docs/projects/defer.md`),
  and C-style `goto name` with function-scoped `name:` labels written at
  the indentation of the statements around them (native targets only;
  jumps out of or into blocks pop or reserve the locals involved — see
  `grammar/goto_statement.w`). `setjmp`/`longjmp` are runtime stubs in
  every native program; `lib/setjmp.w` has the `jmp_buf` type and the
  contract. The x86/x64 and arm64 Linux backends keep the hottest
  word-sized locals and arguments of a function with a loop -- scalars
  and the pointers its subscripts and field accesses go through -- in
  callee-saved registers (`esi`/`edi` on x86, `r12`–`r15` on x64,
  `x19`–`x23` on arm64 Linux; arm64_darwin and Android promote nothing;
  `docs/projects/register_allocation_pgo.md` §2.2 and
  `docs/projects/codegen_gap_plan.md` §8, `--no-regs`/`-O0` turns it
  off): `raw_asm` bodies and hand-written
  stubs must preserve `ebx`/`esi`/`edi`, `rbx`/`r12`–`r15` and
  `x19`–`x28`, and a function containing `raw_asm`, `setjmp`, `yield`
  or an f-string promotes nothing. A call to a known W function is one
  `call rel32` on x86/x64/win64 (`docs/projects/codegen_gap_plan.md`
  §2.4; `--no-direct-calls` restores the callee-through-the-accumulator
  shape); calls through function pointers and C variadic imports stay
  indirect. On the same two targets `&&`, `||`
  and `!` in an `if`/`elif`/`while` condition branch per operand on the
  comparison's flags instead of materializing a boolean
  (`grammar/cond_branch.w`, `docs/projects/codegen_gap_plan.md` §2.6;
  `--no-cond-branch`/`-O0` keeps the value form). `while` and `for`
  loops are bottom-tested on x86/x64/win64 and arm64: entered by a
  jump to the condition, which sits after the body and branches back
  while it holds, one taken branch per iteration
  (`grammar/loop_rotate.w`, `docs/projects/codegen_gap_plan.md` §2.5;
  `--no-loop-rotate`/`-O0` keeps every loop top-tested; wasm and PTX
  keep their structured shape). On x86-32 a loop whose body never
  shifts by a variable, divides or takes a modulo may also keep its
  hottest written locals, subscript bases and indices in `ecx`/`edx`
  for the loop's extent (`docs/projects/codegen_gap_plan.md` §2.7 and
  §8, unit A9; `--no-x86-budget` keeps the two-register budget).
  `int32`/`uint32` locals and arguments
  promote like `int`: the word itself on x86, a 32-bit register on x64
  that stays zero- or sign-extended so wrap-around matches the stack
  word and the code needs no `& mask` (§2.7, unit A8;
  `--no-narrow-regs` keeps them on the stack). On x64 an innermost
  counted loop that walks an array by a linear subscript such as
  `b[k * n + j]` keeps the element's address in a loop-owned register
  and advances it by the scaled stride where the index variable steps
  (`compiler/ivopt.w`; it declines any loop it cannot prove, and
  `--no-ivopts`/`-O0` keeps the subscript arithmetic).
  A tiny leaf callee's body (about as long as the call sequence it
  replaces) is emitted in place of its calls inside loops by default, with a plain
  `int` parameter the body never writes bound to a literal argument
  so the body folds it; `--inline` raises the size budget (§2.4, unit
  A5; also raised for profile-hot sites under `--profile-use`; the
  larger budgets stay opt-in because the re-parse costs compile
  time), and `--no-inline` forces it off: bodies with loops, calls
  that return, `defer`, `goto`, `raw_asm`, f-strings or `yield` stay
  calls, and a breakpoint on an inlined callee is reached only through
  its out-of-line body.
  An x86 or x64 Linux executable holds only the functions something
  reaches: after the last function is compiled the image is laid out
  again from relocation records without the others
  (`docs/projects/dead_functions.md`). `export` and `@used` keep a
  function nothing refers to, `--no-dce`/`-O0` keeps them all, and
  `--dce-report` lists what kept each one.
- Modules: `import dotted.path` maps to `dotted/path.w`; the reserved
  `__arch__` path segment resolves to `x86` or `x64` per target;
  `__word_size__` is a compile-time constant (4 or 8).
- FFI: `c_lib "libc.so.6"` plus `extern int puts(char* s)` declarations link
  against shared libraries, with per-arch calling-convention shims (cdecl
  re-push on x86, System V registers on x64) that also follow the
  floating-point ABI (xmm args/returns on x64, x87 returns on x86). Variadic
  functions (`extern int printf(char* fmt, ...)`) emit the ABI conversion
  inline per call site with C default argument promotions, and data objects
  (`extern void* stdout`) import via COPY relocations. `c_import "libc.so.6"
  c"/usr/include/stdio.h"` preprocesses, parses, and imports broad libc/system
  headers (tested against `stdio.h`, `stdlib.h`, `unistd.h`, `sys/stat.h`, and
  more on both x86 and x64). See `tests/dynamic_test.w`, `tests/varargs_test.w`,
  `tests/float_abi_test.w`, `tests/extern_data_test.w`,
  `tests/c_import_libc_test.w`, and `tests/cuda_smoke.w`.
- SQL connectivity: `libs.standard.sql.client` provides synchronous Linux x64
  adapters for SQLite, PostgreSQL, MySQL, SQL Server (FreeTDS), and Oracle OCI,
  using optional native client libraries. See [SQL connectivity](docs/projects/sql.md)
  for the API, binding support, setup, and current limits.
- Raw syscalls via `syscall(...)`. The ELF entry stub calls `_main`:
  `lib/lib.w` provides a `_main` that forwards to your `main(argc, argv)`,
  or a program can define `_main` itself and skip the library entirely
  (e.g. `tests/hello.w`).
- Diagnostics: type-mismatch warnings for assignments, initialization,
  arguments, and returns; style warnings for space-indentation and missing
  final newline. `int` is a word-sized scalar, not an untyped word:
  `int` <-> pointer conversions and function-value stores warn unless
  written with the explicit `cast(T, expr)` escape hatch (integer
  literals and `&x` addresses remain untyped for now). The compiler's own
  sources compile warning-free (`./wbuild self_host_warning_test`).

Toolchain beyond the compiler:

- **Redis and Memcached clients**: opt-in pure-W modules under
  `libs/extras/cache`, with binary-safe values, persistent TCP connections,
  bounded replies and timeouts. See [cache clients](docs/projects/cache_clients.md)
  for the API, examples, protocol references and supported features.

- **REPL** (`./bin/wv2 repl.w -o bin/repl && ./bin/repl`): each entry
  compiles into an executable mmap buffer
  and runs immediately. Entries span multiple lines Python-style (a line
  ending in `:` opens a block, a blank line ends it), so functions, structs,
  imports and control flow work at the prompt. Interactive sessions
  auto-indent block bodies (`return`/`break`/`continue`/`pass` dedent, a
  blank line dedents one level); piped input keeps its explicit tabs. Top-level declarations become
  persistent globals; redefining a name shadows the old binding; a bare
  expression echoes its value. `./bin/repl file.w [args...]` compiles and
  runs a program first, then attaches the prompt to its live definitions
  (`--no_main` skips running `main`). Compile errors roll back via
  checkpoint instead of killing the process. `:quit` exits, `:help` helps
  (see `docs/projects/repl.md`).
- **W shell** (`./wbuild wsh`, then `./bin/wsh`): shell commands call native
  W tools or session functions, with external-command fallback, pipelines,
  redirection and `&&`/`||`. `./bin/wsh -c 'echo hello | wc -c'` runs a
  command list and returns its exit status. The REPL exposes the same engine
  through `:sh`; see [the shell guide](docs/projects/wsh.md).
- **Debugger** (`./wbuild wdbg`, or `w --debug file.w`): `./bin/wdbg file.w`
  compiles and runs the program in-process, trapping on `debugger` statements,
  patched breakpoints and fatal signals into a gdb-flavored command loop:
  `step`/`next`/`stepi`/`finish`, `break function|line|file:line` (+ `tbreak`,
  `delete`), `print` of locals/args/globals by name or of any compiled-on-the-
  fly W expression, `set`, `x`, `backtrace`, `list`, `info locals|args|...`,
  `registers`, `stack`. SIGSEGV and friends stop for post-mortem inspection.
  See `docs/debugging.txt` and the `debug_test` target.
- **Web debugger** (`./wbuild wdbg_web`): `./bin/wdbg_web file.w` runs
  `wdbg` behind a local https server and prints `https://127.0.0.1:PORT/?code=...`
  to open. The page is a W program (`tools/wdbg_ui.w`, compiled to wasm and
  drawn with graphics/ui) laid out after OllyDbg: a CPU view with
  disassembly, registers, memory dump and stack panes, a source view with
  F2 breakpoints, log, call stack and breakpoint views, F7/F8/F9 stepping
  and a wdbg command line. `--core <core>` shows a `wcore` report instead. See `docs/projects/wdbg_web.md`.
- **Runtime stack traces** (`lib/stack_trace.w`): assertion failures
  (`lib/assert.w`) and container traps (missing map key, list index out of
  range, pop on empty list) print a symbolized stack trace to stderr —
  `at function (file:line)` per frame — before exiting. Programs can call
  `print_stack_trace()` / `stack_trace_collect()` directly. Symbols come
  from the binary's own mapped `.symtab` and DWARF `.debug_line` sections
  (ELF targets emit them unconditionally). On x86/x64 every function
  keeps a frame-pointer chain (`push ebp ; mov ebp,esp`), so unwinding is
  exact; where the chain breaks, and on arm64, it falls back to the
  debugger's return-address scan. On targets without those sections
  (Mach-O, PE) the trace is silently skipped. See `stack_trace_test` and
  `stack_trace_chain_test`.
- **Crash reports by default** (`lib/crash_default.w`): every Linux
  x86/x64 executable installs a small fatal-signal handler before `main`,
  so a null dereference, an integer divide by zero or a runaway
  recursion prints the signal, the faulting address and the same
  symbolized stack trace instead of dying silently:

  ```
  fatal signal: SIGSEGV (invalid memory reference), pc=0x000000000805e8b3, faulting address 0x0000000000000000
  stack trace (most recent call first):
    at crash_deep (tests/crash_default_null_fixture.w:43)
    at crash_mid (tests/crash_default_null_fixture.w:47)
    at main (tests/crash_default_null_fixture.w:51)
  ```

  The handler restores the default disposition and returns, so the
  process still dies of the original signal: the exit status a shell
  sees is unchanged (139 for SIGSEGV, 136 for SIGFPE, 132 for SIGILL,
  135 for SIGBUS) and core dumps still follow `RLIMIT_CORE`. A stack
  overflow is reported from an alternate signal stack, with the repeated
  call site folded into one line. It is what keeps the stack-trace
  reader in a program that does not otherwise use it: about 25 KB of an
  x86 executable and 33 KB of an x64 one, code and the tables that
  describe it (`docs/projects/dead_functions.md`), and six system
  calls at start-up (one `mmap`, one `sigaltstack`, four
  `rt_sigaction`). Compile with `--no-crash-handler` to leave it out, or
  set `W_CRASH_TRACE=0` to switch it off for one run; a program that
  installs its own handlers replaces it. `lib/crash.w`'s
  `crash_handler_install()` is the fuller, opt-in report (registers,
  build-id, `W_CRASH_DUMP` core files) and also covers `arm64_darwin`
  and win64; `--emit=obj`, `--static`, `--shared`, `--no-asm`,
  `--wgrind`, `--syscall-abi=vmcall` and the other targets get no
  default handler. See `crash_default_test`.

## Mobile UI

The shared `graphics/ui` widgets run in a mobile browser through wasm/WebGL2.
On Linux, `./wbuild graphics_ui_mobile_web` builds a responsive form with touch scrolling,
software-keyboard/Unicode input, safe areas and keyboard-aware sizing. Serve the
repository and open `/tools/web/?module=/bin/graphics_ui_mobile.wasm`.
See [the browser host guide](tools/web/README.md) for Mac commands, setup and current limits.

Experimental native iPhone/iPad support uses `arm64_ios` and `arm64_ios_sim`.
On an Apple Silicon Mac with Xcode, run `./wbuild build_darwin`, then
`tools/ios/smoke.sh` to build and run a W app
with native UIKit controls in the simulator. This is a separate controls bridge;
the GL widget renderer is not yet ported to native iOS. Device installation
requires signing and provisioning. See [native iOS](docs/projects/ios.md).

Experimental Android support uses `arm64_android`: native ARM64 ELF/PIE,
shared libraries, a local-seed Termux bootstrap, and a JNI native-controls
demo. `./wbuild android_seed` cross-builds the initial device compiler;
`bin/android_build` packages the demo with an installed SDK/NDK.
See [Android support](docs/projects/android.md) for setup, device probes,
and qualification limits.

## How the bootstrap works

```
./wbuild ...                # downloads ./w per SEEDS if missing (sha256-verified)
./w x64 w.w -o bin/wv2      # seed compiles current sources (64-bit wv2)
bin/wv2 x86 w.w -o bin/wv3  # wv2 recompiles the sources (x86 chain;
bin/wv3 x86 w.w -o bin/wv4  #   verify_x64 runs the x64 chain)
bin/wv4 x86 w.w -o bin/wv5
cmp wv3 wv4 && cmp wv4 wv5  # fixpoint: ./wbuild verify
```

The seed binaries (`w`, `w_darwin`, and `w.exe` on Windows) are not
committed; `SEEDS` pins a release tag and sha256 for each, and
`./wbuild` / `wbuild.cmd` download a missing seed from that GitHub
release before the cold bootstrap.

`./wbuild verify` is the cheapest strong regression guard for compiler
changes: if the compiler still compiles itself to a byte-identical fixpoint,
most codegen regressions are ruled out. `./wbuild verify_x64` does the same
for the 64-bit target, starting from the x86-hosted `wv2` (`bin/wv2 x64 w.w`),
so its first comparison also proves output does not depend on the host word
size. Only run `./wbuild update` (which replaces the local seed) after
`verify` passes; it archives the old seed to `old/` first. Publishing a
promoted seed is a release + `SEEDS` bump — see `docs/release.md`.

## Releases

Releases are SemVer tags (`vX.Y.Z`) published by
`.github/workflows/release.yml` with verified compiler binaries for
x86/x86-64 Linux, arm64 macOS, win64, and wasm32/WASI plus a `SHA256SUMS`
file (arm64 Linux is currently not published — see `docs/release.md`). The same assets serve as the bootstrap seeds pinned by
`SEEDS`. The runbook — cutting a release, bumping versions, promoting
seeds — is `docs/release.md`.

## Guidance for agents making changes

- Run `./wbuild verify` after any compiler/grammar/codegen change and
  `./wbuild tests` before considering work done. A change that breaks
  self-hosting can pass individual tests while corrupting the bootstrap.
- W source is tab-indented. Editing `.w` files with spaces introduces
  warnings that `warning_test` (and the clean-fixture check) will catch.
- To add a plain end-to-end test, create `dir/foo_test.w` (under `tests/`,
  `lib/`, `structures/`, `graphics/`, `libs/`, or `tools/`), optionally put
  a `# wbuild: x64` directive line in it for a 64-bit `foo_64_test` twin,
  and that's it: the generated manifest picks up the conventional
  compile+run target and its `tests`/`tests_x64` membership on the next
  run. Expectations, stdin, timeouts and extra steps are `# wbuild:`
  directives in the source as well (`step="cmd args"` appends a step,
  decorated by the fields after it on its line), and a source can own
  whole extra targets (`# wbuild: target=<name>` or `binary=<name>` on
  its own line, followed by `step=` lines), so `build.base.json` is
  only for targets no single source owns.
  `./wbuild manifest_check` fails CI when generation fails.
- Because codegen is single-pass with no IR, grammar modules both parse and
  emit; changes to expression/statement handling usually live in
  `grammar/*.w`, while instruction encoding and ELF layout live in
  `code_generator/*.w`.
- Pointer arithmetic is a raw, unscaled byte offset for every pointee
  type: `int* p; p + n` advances `p` by `n` *bytes*, not `n` ints. Only
  indexing scales — use `&p[n]`, or multiply the offset by the element
  width by hand, the way `lib/sha256.w`'s `p + i * 4` does. The result
  keeps the pointer's type, so `*(p + n)` and `(p + n)[i]` read and
  write at the element's width (and indexing the result scales by it);
  pointer minus pointer is a plain integer byte distance. `&p[n]` is
  the recommended form in new code; `lib/ptr.w`'s `ptr_add(p, n)` (`&p[n]`
  under the hood, for any `T`) reads better at a call site where writing
  `&p[n]` inline would be awkward.
- Loads of the fixed-width unsigned types (`uint8`/`uint16`/`uint32`)
  zero-extend into the word-sized register, so high-bit values compare,
  divide, shift and widen as unsigned; store-side arithmetic truncates
  to the declared width as before. `uint32` is word-sized on 32-bit
  targets, where — like word-sized `uint` — high-bit values still
  compare signed (`tests/unsigned_load_test.w` gates those assertions
  on `__word_size__`).
- Some conveniences need tools that are not required for build/test and may
  be absent: `gdb`/`ddd` (hand-debugging a built binary), `radare2` (`rasm2`
  encoding lookups), `systemtap` with sudo (syscall-trace one-liners), an
  NVIDIA GPU + driver
  (`cuda_smoke`, `cuda_test`, `tensor_gpu_test`). `threading_test` covers the raw x86 `thread_create`
  builtin; `lib/thread.w` (spawn/join/`parallel_for`, Linux x86/x64,
  docs/projects/threads.md) is covered on both targets by
  `thread_test`/`parallel_for_test` and their `_64` twins. `thread_local`
  globals (per-thread copies via gs on x64 and fs on x86, docs/projects/thread_local.md) are
  covered by `thread_local_test`/`thread_local_64_test`.

## Tooling for agents

- Use `bin/wdrive run --steps '[...]' -- PROGRAM` (`./wbuild wdrive`) to
  drive a native W graphics program: click, type, step frames, assert
  pixels, take PNG screenshots and read the graphics.ui accessibility
  tree, headless under a private Xvfb when there is no display.
  `wdrive serve` keeps a session open over NDJSON on stdin/stdout. See
  [the wdrive guide](docs/projects/wdrive.md).
- Use `./bin/wv2 reduce bug.w -o minimal.w -- ./interesting.sh {}` to
  minimize a failing program. The predicate receives a candidate source path;
  exit 0 keeps a deletion. The reducer removes declarations, indentation
  blocks and line chunks while preserving the original input. Predicates can
  check a compiler crash, a diagnostic or a program's wrong output; see
  [the reducer guide](docs/projects/reduce.md) for examples and limits.
- Use `./bin/wv2 inspect bin/program --sections --symbols` to inspect ELF
  metadata, or `./bin/wv2 inspect bin/program --disasm main` to disassemble
  one function. The in-tree decoders handle x86, x64 and ARM64 binaries
  without binutils or executing the inspected program. See
  [the inspector guide](docs/projects/inspect.md).
- Use `./bin/wv2 check --json file.w` for compile-only diagnostics without
  writing an ELF. Add `x64` after `--json` for the 64-bit target. Output is
  newline-delimited JSON on stdout with `file`, `line`, `column`, `severity`,
  `message`, `token`, and `arch`, plus an optional `help` (a did-you-mean
  suggestion) when the compiler has one; stderr keeps the usual human progress text
  unless `--quiet` is given, which silences the non-diagnostic banners so a
  clean file produces no output at all.
- Human-readable diagnostics follow rustc's layout: a `error:`/`warning:`
  header, a `--> file:line:col` location line, the source line behind a
  line-number gutter with the offending token underlined, a
  `= note: file:line:col: message` line for each related location (the
  declaration a mismatch was checked against, the borrow a `--safe`
  conflict is with; the same entries as the `--json` record's `related`
  array), and an optional
  `= help: did you mean '...'?` line for misspelled symbols, struct fields
  and type names. They are colored when stderr is a terminal; `NO_COLOR`
  turns that off and `FORCE_COLOR` forces it on for a pipe.
- `./bin/wv2 check --lint file.w` adds the lint rules (docs/projects/lint.md)
  for the named files only; each message ends with its rule name in
  brackets, and a line containing `nolint` is exempt. `--fix` rewrites the
  named files' whitespace issues (indentation, trailing space, blank lines,
  CRLF, final newline) in place before checking them.
- `w check` reports all warnings reached before the first error, then stops at
  that first error by default; `w check --all-errors` (#523) recovers and
  reports every error it can reach.
- Use `./bin/wv2 symbols --json file.w` to dump declaration metadata for
  go-to-definition and indexing: one NDJSON record per user-declared symbol
  (functions, globals, enum values) and type (structs, unions, enums, aliases)
  with `name`, `kind`, `type`, `file`, `line`, `column`, and `arch` (structs
  and unions also carry `total_size` and a `fields` array of
  `{name, type, offset, size}`). Omit `--json` for a human-readable
  `file:line:column: kind name: type` listing. Compiler-internal
  declarations without a source location are skipped. With `--all-errors`
  the compile recovers like `w check --all-errors` and the dump still runs
  when the file has errors (their diagnostics come first, and the exit
  status is 1), so an editor keeps the declarations of a file mid-edit.
- Use `./bin/wv2 symbols --layout file.w` to dump the struct layouts the
  compiler computed for the selected target without running a binary: only
  struct/union records print, each with its total size and one line (or,
  with `--json`, one `fields` object) per field carrying the field's byte
  offset and size. Offsets for native structs are the compiler's packed
  layout (fields sum with no alignment padding; union fields all sit at
  offset 0). Structs imported via `c_import` carry real C ABI layout — the
  importer materializes padding and bit-field storage as explicit
  `__ci_pad_`/`__ci_bytes` filler fields — and, having no source location,
  print with the `<c_import>` file marker (the default view skips them).
  Composes with the arch selectors in either spelling
  (`symbols --layout x64 f.w` or `x64 symbols --layout f.w`), so
  word-size-dependent layouts are assertable per target.
- Use `./bin/wv2 deps file.w` to print the transitive import closure of a
  program — the root file, every import, and the auto-imported container
  runtime — one repo-relative path per line, deduplicated. `--json` emits
  `{"file": "..."}` NDJSON records like `check --json`. Like `check`, it
  runs the full front-end (compile errors keep their diagnostics and the
  nonzero exit) and composes with the arch selectors — after the
  subcommand (`deps x64 file.w`) or before it (`./bin/wv2 x64 deps
  file.w`; `check` and `symbols` accept both spellings too) — resolving
  `lib/__arch__/` imports for the selected target.
- Imports resolve from the working directory and its parents, then from
  the compiler binary's directory, then `$W_IMPORT_ROOT` (an absolute
  path; for an installed `wsh` or REPL). `--import-root <dir>` (repeatable,
  earlier roots win; accepted the same way by compile, `check`, `deps`
  and `symbols`) searches explicit roots first. With roots,
  `deps --json` reports shadowed duplicates as `"shadows"`.
  `docs/projects/compilation_model.md` §7 has the details.
- `--profile=script` (compile, `check`, `deps`, `symbols`) gates the input
  files as in-process addon code: `asm` blocks, `raw_asm`, the raw
  built-ins (`syscall*`, `thread_create`, ...), `extern`/`c_lib`/`c_import`,
  `unsafe:` blocks and casts to pointer types are errors, and their imports
  must resolve inside an import root. Imported modules stay unrestricted.
  An embedding engine sets the global `script_profile_mode` instead.
  `docs/projects/scripting.md` §5 has the curated root
  (`tools/script_modules.txt`) and the rules.
- On Apple Silicon macOS, `./wbuild tests` runs the qualified `tests_darwin`
  suite (including the compiler fixpoint) and prints how many targets from the
  cross-platform suite were excluded. This does not claim Linux/Windows/Wasm
  runtime coverage. Source discovery, `./wbuild wtest`, focused selection and
  `bin/wtest archs <file> --check` use the native compiler while preserving
  compilation targets. Use `--available` when selecting runnable targets;
  `test_changed` includes it. See [native planning](docs/projects/wexec.md).
- Use `./wbuild test_changed` to run focused tests for files changed from
  `HEAD`, or call `./bin/wtest changed file...` to list the selected build
  targets without running them. Selection is manifest-driven: `bin/wtest`
  generates the manifest at runtime and emits every target whose steps name a
  changed path (fixtures, grammars, scripts) plus every target one of whose
  compile roots transitively imports a changed `.w` file (per-arch
  closures come from `bin/wv2 deps [selector]`, cached in
  `bin/.wtest_deps_cache`, so `lib/__arch__/` and platform-only modules
  select exactly the targets that compile them). A handful of
  documented residue rules cover what the import graph cannot see —
  compiler-tree paths map to `verify self_host_warning_test`, every
  existing `.w` change adds `parser_generator_w_test`, deleted `.w` files
  and library trees add `metadata_check` — and docs-only changes produce
  no targets; paths nothing knows about still fall back to `tests`. The
  first run after a build computes the closures, which can take several
  minutes with the per-arch twins — a stderr banner and progress lines
  show it is alive, and the cache is checkpointed so an interrupted run
  resumes — later runs validate the cache by content hash and finish in
  well under a second.
- `./bin/wtest changed <rev-range>` selects targets for the files changed
  **between two commits** instead of a path list (issue #251 direction
  4b): a single argument containing `..` is a git revision range instead
  of a changed-file path (no tracked path in this repo ever contains
  `..`, so the two never collide) — `A..B`, `A...B` (three-dot, diffed
  against the real `git merge-base A B`), or an open `A..` for "`A`
  versus the worktree". A bare single revision with no dots is not
  auto-detected (indistinguishable from a path), so `A..` is the
  spelling for that case. The changed-path list comes from
  `git diff --no-renames --name-only`, so a rename shows up as an
  ordinary delete-then-add pair rather than hiding the old path. Compose
  with `--defhash` to compare `git show A:<path>` against `git show
  B:<path>` (or the worktree, for an open range) instead of HEAD versus
  the worktree. Without a range argument, `changed` behaves exactly as
  above; `wtest for` never looks for one.
- A file compiled under more than one arch (`tools/wexec.w`: default
  `x86`, `win64`, `arm64_darwin`) can compile clean under the default
  `w check` yet fail only one of its other targets — e.g. an import with
  no `lib/__arch__/win64/` counterpart. `./bin/wtest archs file...` lists
  every `(arch, root)` pair the file's closure is compiled under, one
  line per pair with the owning target(s), reusing the same manifest
  parsing and `bin/.wtest_deps_cache` closures as `wtest changed`;
  `./bin/wtest archs file... --check` additionally runs
  `bin/wv2 [arch] check <root>` per distinct pair (one per root, not per
  target) and reports pass/fail, so the break is visible before that
  target's next full build.
- `bin/wbuildd` (`tools/wbuildd.w`, `./wbuild wbuildd`; Linux x86/x64
  only) is a persistent daemon for the read-only queries above and for
  builds (issues #231 and #483, `docs/projects/wbuildd.md`). A client
  command starts one when none is running (`bin/wbuildd start` /
  `status` / `stop` manage it by hand; `serve` runs it in the
  foreground; `--no-autostart` or `WBUILDD_AUTOSTART=0` turns auto-start
  off). `bin/wbuildd check|deps|symbols|defhash ARGS` and `bin/wbuildd changed
  ARGS` print exactly what `bin/wv2 check|deps|symbols|defhash ARGS` and
  `bin/wtest changed ARGS` print, answered from the daemon's warm state:
  check/deps/symbols/defhash results stay in memory until inotify sees a file in
  their import closure change, and the daemon keeps
  `bin/.wtest_deps_cache` warm in the background. A `.w` file saved
  outside `bin/` is rehashed (`defhash`) in the background, and
  `bin/wbuildd changed --defhash` uses those hashes instead of
  recompiling the saved file (issue #485). `bin/wbuildd build
  ARGS` is `bin/wexec ARGS` run by the daemon in the caller's own
  terminal, starting from its warm generated manifest and content
  hashes (`WBUILDD=1 ./wbuild ...` routes `./wbuild` through it). With
  `WBUILDD=0` (or when no daemon can be reached) the client simply runs
  the one-shot command. `wbuildd_test` asserts the query paths stay
  byte-identical, including after edits; `verify_warm` does the same
  for builds, down to every output binary.
- Agent-facing guidance is committed alongside the code: `.cursor/skills/`
  holds step-by-step skills (`w-check-diagnostics`, `w-select-tests`,
  `w-debug-wdbg`, `w-repl-explore`) and `.cursor/rules/` holds path-scoped
  rules for W sources, the seed-compiled compiler tree, and tests/fixtures.
- The tooling backlog lives in `docs/projects/ai_tooling_next_steps.md`.
  Agents that hit friction or bugs while using the tooling are expected to
  record them there (`.cursor/rules/ai-tooling-feedback.mdc` makes this an
  always-on rule), and to move entries into `docs/projects/ai_tooling.md`'s
  status section when implemented.
- The editor/agent integration layer built on these surfaces — the LSP
  server (`wlsp`), the `w-toolchain`/`w-index`/`w-debug` MCP servers, the
  semantic index (`windex`/`windexd`), and the post-edit check hook
  (`whook`) — moved out of this repo in July 2026 to keep it focused on
  the core compiler/toolchain. Those tools still consume this repo's
  stable surfaces (`w check --json`, `w symbols --json`, `bin/wtest`,
  `bin/wdbg`, `./wbuild`) and run with cwd = a checkout of this repo.
- `./wbuild verify` remains the required gate for compiler changes, and
  `./wbuild tests` remains the full pre-merge suite when the host has the
  i386 libc needed by `dynamic_test`.

## Current major open areas

- Generics polish — explicit instantiation (`max[int](a, b)`) and
  call-site type-argument inference (`max(a, b)`) are implemented
  (`docs/projects/generics.md`); remaining: inference for forward calls
  and generic struct constructors, binding through container/struct
  shapes (`pair[T]*`, `list[T]`), and struct-by-value returns on
  inferred calls.
- CUDA backend Stage 4 (quality) — Stages 0–3 plus a first Stage 4 slice
  are done: the PTX emitter (`code_generator/ptx.w`), `kernel`
  declarations, `launch` and `gpu for` outlining (`range(start, end)`
  included), gpu atomics, the device limb/bit intrinsics, and the
  `lib/cuda.w` runtime (managed + explicit memory, async launches,
  `gpu_sync()`, `gpu_available()`). `lib/tensor.w` (GPU tensor:
  elementwise ops, atomic sum, naive matmul, CPU fallbacks) landed via
  `docs/projects/torch.md` Stages 1–3. Remaining: A2 virtual-register
  emission, shared memory, recoverable CUresult errors, multi-GPU; see
  `docs/projects/cuda.md` and torch.md Stages 4–6 (async ops, tiled
  matmul, autograd/layers, safetensors interop).
- Debugger: locals inside evaluated expressions, watchpoints, a web UI
  (stepping, breakpoints, variable inspection, expression evaluation at a
  breakpoint and `w --debug` are done).
- Import-scoped type metadata.
- WebAssembly backend polish — the wasm32 + WASI backend self-hosts
  (`w wasm file.w`, `./wbuild verify_wasm` / `wasm_smoke_test`, run via
  `bin/wrun wasm` under wasmtime or Node), and `c_lib`/`extern` now
  compile to typed host imports with a browser WebGL2 backend for
  `graphics/` (`graphics/demo_web.w`, `tools/web/`,
  `./wbuild wasm_extern_test` / `wasm_webgl_test` under Node;
  `docs/projects/wasm_webgl.md`); remaining: json builtins, generators
  (`docs/projects/wasm_backend.md`).

See `docs/todo.txt` for the running working/missing inventory and
`docs/done.txt` for history.

### Native Linux x64 host tools

`WBUILD_HOST=linux-x64 ./wbuild verify` opts into an x64 compiler, executor,
and source generators. The first invocation bootstraps from the pinned x86
seed, so provision it on a host that permits that seed before entering a
sandbox that blocks x86 execution. Warm runs refresh native binaries using
content hashes and verify `wv3_native == wv4_native == wv5_native`.
`bin/wv2_native` and `bin/wexec_native` are separate from the default binaries;
source-generator executables have a `_native` suffix. Explicit architecture
selectors and the default architecture of ordinary programs/tests remain
unchanged. For example, `WBUILD_HOST=linux-x64 ./wbuild --no-cache grapheme_data`
compiles and executes a native generator, while `./wbuild grapheme_data` keeps
the default host path. `WBUILD_HOST=linux-x64 ./wbuild tests_native_host` is the dedicated CI
qualification suite. `./wbuild linux_native_host_test` checks native generators,
fixpoint verification, cache input invalidation and preservation of `bin/wv2`.
