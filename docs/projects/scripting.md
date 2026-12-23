# W as an embedded scripting language: the addon engine plan

Status: **Phase E (E1-E6), Phase S (S1, S2), Phase A1/A2 (arm64 Linux and macOS),
Phase P (P1, P2, P2b) and Phase R1 (the `map` runtime) implemented**
(A2 added 2026-11-01): the engine API is `repl/embed.w` (documented at its top),
saved variables are `lib/saved_vars.w`, `examples/scripting/addon_host.w`
runs on the API, and `tests/addon_host_test.w` / `tests/saved_vars_test.w`
(with x64 twins) cover them; the script profile is `--profile=script` /
`script_profile_mode` with the curated root in `tools/script_modules.txt`
(§5); the in-process engine and the whole engine API run on arm64 Linux
(`repl/jit_arm64.w`; `repl_test_arm64`, `addon_host_test_arm64`,
`addon_profile_test_arm64` under qemu); `map[int,int]` is 4.2x faster
(2.0x C, ahead of V8); in-process x86/x64 globals no longer trigger
self-modifying-code flushes (x86 `strings(1M)` 4.6 s -> 0.30 s). A3
(blocked on arm64 threads in the language runtime), P3, the compiler
side of R3 and W are tracked below. Companion study with the
full inventory, three tier prototypes and benchmark sources: the project
folder `scripting/w_as_scripting_language.md` (not in this repository).

## 0. Goal

Use W on both sides of the "engine + scripts" split that World of Warcraft
gets from C++ plus Lua: a W host program loads W *source* addons at run
time, exposes a host API to them, calls into them every frame, reloads
them when they change, and survives their mistakes. No second language,
no bytecode, no interpreter: the compiler runs inside the host and emits
native code into an executable buffer, which is what `repl/core.w`
already does for the REPL and wdbg.

Non-goals: Erlang-style live state migration (reload resets addon state,
see §3), and a memory sandbox for untrusted in-process code (the wasm
interpreter and `wvm` cells remain the answer for untrusted scripts, §4).

## 1. What exists and what was measured

`repl/core.w` is an in-process W JIT: `repl_init()` maps an 8 MB RWX
buffer and compiles the prelude into it; `repl_eval(text)` compiles one
entry (any mix of imports, structs, globals, functions and statements)
as persistent session symbols, with a checkpoint that rolls back on a
compile error and a signal handler that long-jumps out of a runtime
fault; the #114 late-binding registry repatches every compiled call site
when a function is redefined. `examples/scripting/addon_host.w` uses only
that engine and the symbol table:

| Measured (x64 Linux cloud container, `66a8121`) | |
|---|---|
| `repl_init` (compiles `lib/lib.w` + container runtime) | 53-79 ms, 100 KB of buffer |
| Load a 3-function addon from source (`repl_eval`) | ~1 ms; 24 ms with `import structures.json` |
| Hot reload of one function, older call sites repatched | <1 ms |
| Host -> addon call through a `fn` pointer | 5 ns |
| Compile error in a reload | rejected, previous definitions stay live |
| Null dereference in addon code | caught inside the fault window, host continues |
| Stack overflow in addon code | **killed the process** (no `sigaltstack`); recovered since E1 |
| Host binary | 3.4 MB (the compiler is inside) |

Speed of the generated code is native W: the same four micro-benchmarks
in C (`gcc -O2`), W AOT, W loaded through the engine, node 22, LuaJIT
2.1 and Lua 5.4 gave (ms, best of two):

| benchmark | C | W AOT | W engine | V8 | LuaJIT | Lua 5.4 |
|---|---:|---:|---:|---:|---:|---:|
| `fib(32)` | 5 | 19 | 20 | 29 | 24 | 158 |
| `sieve(10M)` | 54 | 83 | 104 | 74 | 364 | 1073 |
| `map(2M)` int keys | 189 | 2631 | 2775 | 755 | 15 | 70 |
| `strings(1M)` f-strings | 88 | 499 | 719 (3257 with provenance on) | 255 | 373 | 1556 |

Re-measured after Phase R1 on another x64 cloud
container, every column on the same machine, best of 5 (LuaJIT and Lua
were not installed there; the W engine column was not re-run):

| benchmark | C | W AOT before | W AOT after | V8 |
|---|---:|---:|---:|---:|
| `map(2M)` int keys | 114 | 975 | 233 | 283 |
| `strings(1M)` f-strings (R3 `string_append_int` only) | 58 | 272 | 186 | 133 |

So the compiler is not the problem: calls and loops are already ahead of
V8 and LuaJIT and within 1.4-4x of gcc (the single-pass codegen gap,
`docs/projects/codegen_gap_plan.md`). The script-shaped weaknesses are
in the runtime: the `map` implementation and the session's allocation
provenance tracking (§4).

The other two tiers also work today and keep their roles: `--shared` +
`lib/dlcall.w` for precompiled engine modules (native, no isolation,
x64 Linux), and `libs/extras/wasm/runtime.w` for sandboxed untrusted
code (fuel-limited, ~1000x slower than native).

## 2. Gaps

Ranked by how much they block a real host, with the evidence from the
prototype:

| # | Gap | Evidence |
|---|---|---|
| G1 | No in-process engine on arm64 or macOS | `repl_inprocess_setup` wires only `define_asm_functions_x64()`/x86; the fault thunks are x86 bytes; the buffer needs `MAP_32BIT` because tables hold 32-bit addresses |
| G2 | The host needs the W source tree at run time | `repl_init` compiles the runtime from disk; outside a checkout: `cannot locate structures/hash_table.w` |
| G3 | No embedding API | the prototype reaches into `sym_address`, `codepos`, `repl_fault_active`, `repl_fault_jump_buffer`, `repl_setjmp`; diagnostics go to stderr |
| G4 | No capability gating for in-process addons | native code with raw pointers, `syscall`, `asm`, `c_lib`, every `lib/` module; `--safe` is rejected in process |
| G5 | Isolation edge cases | stack overflow is fatal; faults on addon-started threads are fatal by design; no preemption of a runaway loop |
| G6 | Code is never unloaded | shadowed definitions stay in a fixed 8 MB buffer; rollback is LIFO (`repl_state`) |
| G7 | Reload is function-granular | globals and struct layouts are not migrated; old code keeps old globals |
| G8 | Runtime speed for script shapes | `map[int,int]` 14x slower than C and superlinear (fixed by R1: 2x C, linear); provenance tracking costs 5x on allocation-heavy code |
| G9 | Two heaps | addon code uses the session's `lib/lib.w` allocator, the host its own |

## 3. Plan

Sizes: S = hours, M = a focused day or two, L = multi-day. Each unit is
one PR unless noted. Every compiler-touching unit runs `./wbuild verify`
(and `verify_x64`), `./wbuild test_changed`, `wfmt_check`, and the
coverage gate for `compiler/`, `grammar/`, `code_generator/` lines.

### Phase E: the engine API (G3, G2, G5 part, G6, G8 part) — first

**Implemented** (E1-E6, `repl/embed.w`). Measured on the x64 Linux cloud
container with the API (best of a few runs, a loaded 4-core machine):
`engine_init` 58 ms; loading the benchmark addon from source 6 ms
(17 ms with `import structures.json`); `engine_reload` of it with one
later unit replayed 22 ms; `engine_call1` 6 ns per call against 2 ns
through a raw function pointer; `strings(1M)` 292 ms with provenance off
(the engine default) against 2312 ms with `engine_checked` (since the
inline-global padding of §3 R3, ~300 and ~500 ms on x86 and x64 alike); 20 reloads of
an addon grow the buffer by 0 bytes. Notes on how the units landed:

- E1: `repl/core.w` only gained embedder parameters, all 0 for the REPL
  and wdbg (`repl_buffer_size`, `repl_provenance_off`, `repl_fault_flags`,
  `repl_fault_hook`). The 64 MB buffer stays `MAP_32BIT` on x64 (the
  symbol and chain tables hold 32-bit addresses). The alternate signal
  stack is the calling thread's (the host's main thread). Roots are one
  `:`-separated string. The flag `engine_script` compiles every addon
  source (loads and the reload compile check) under `--profile=script`
  (P2) by setting `script_profile_mode` around it; binds and the
  engine's helper entries stay unprofiled. `tests/addon_profile_test.w`
  (+ x64 twin) covers it.
- E2: binds are units too, so a reload replays them in order.
- E3: the sink is `diag_sink` in `compiler/diagnostics.w`; the engine
  turns `diag_json` on around each compile, so results carry the
  `w check --json` records with "file" naming the addon.
- E4: `engine_call0..3(address, args..., &ok)`; the fault is recorded by
  `repl_fault_hook` inside the handler without allocating (innermost
  session function at the pc, plus the innermost addon frame from a
  stack scan bounded by the arming frame), and `engine_fault_text` reads
  `SIGSEGV in addon 'a' function lib_crash (in strlen) (pc ..., address
  0x0)`. Calls must run on the thread that called `engine_init`.
- E5: rollback also re-points late-bind sites below the rollback point
  that had been repatched into released code, and removes the released
  entries' staged files. `engine_reload` compile-checks the new text at
  the end of the session first, so a rejected reload keeps the running
  version and its state; a top-level fault in the new text reloads the
  previous text.

Everything else builds on a frozen surface, so this is the only phase
that must come first. Module: `repl/embed.w`, importing `repl.core`;
the REPL and wdbg keep using `repl/core.w` directly and are unaffected.

- **E1 `engine_init(roots)`** (S). Wraps `repl_init`; takes import roots
  (`import_root_add`, `compiler/compiler.w`) so a host can ship `lib/`
  and `structures/` next to itself instead of running inside a checkout
  (G2, the Lua-ships-its-stdlib answer); turns
  `malloc_provenance_enabled` off in the session unless the host asks
  for checked addons (G8: `strings(1M)` 3257 -> 719 ms); reserves a
  larger buffer (64-256 MB, `MAP_NORESERVE`) in place of the fixed 8 MB
  (G6). Also installs `sigaltstack` + `SA_ONSTACK` for the fault
  handlers so a stack overflow in addon code recovers like a segfault
  (G5; `repl_fault_install` passes only `SA_NODEFER` today).
- **E2 `engine_bind(name, signature, address)`** (S). Declares a typed
  function-pointer global in the session and stores the host address,
  which is what the prototype does with a prelude entry plus
  `sym_address`. The signature is W source text (`fn(char*) -> void`).
  Also `engine_symbol(name)` (= `sym_defined_address`).
- **E3 `engine_load(addon, text) -> engine_result`** (M). `repl_eval`
  on the whole file with diagnostics captured instead of printed: a
  sink hook in `compiler/diagnostics.w` (the `diag_json` NDJSON
  formatter exists; it lacks a destination), so the host gets
  `{status, diagnostics}` per load and can show them in its own UI.
  Records which symbols the addon defined (table range) for E5 and for
  naming frames in fault reports.
- **E4 `engine_call(address, args...)`** (S). The fault window from
  `repl_eval` (`repl_fault_active`, `repl_setjmp(repl_fault_jump_buffer)`)
  as a helper that reports the addon's name and the faulting JIT
  function (the session knows every function's address range; today the
  trace names only host frames and says "entry rolled back").
- **E5 generations** (S). `engine_checkpoint()`/`engine_rollback(cp)`
  over `repl_state_capture`/`repl_state_restore`, with the documented
  rule that reload rolls back to the addon's checkpoint and reloads it
  and everything after it in order (WoW's `/reload` does the same), so
  LIFO rollback suffices and the dead-code leak disappears (G6).
- **E6 example + test** (S). Move `examples/scripting/addon_host.w`
  onto the API and add `tests/addon_host_test.w` (x64 twin) covering
  bind, load, reload with repatching, rejected reload, segfault and
  stack-overflow recovery, generation rollback.

### Phase S: reload semantics and saved state (G7)

**Implemented**: S1 below and in `docs/projects/repl.md`; S2 in
`lib/saved_vars.w` plus `engine_saved_vars` in `repl/embed.w`.

- **S1 policy** (S, doc): reload = reset addon state; functions
  repatch, data does not migrate. Concretely, `engine_reload` rolls the
  session back to the addon's checkpoint and compiles the addon and every
  unit loaded after it again, in order:
  - every function of those units is the new code, and late-bound call
    sites below the rollback point are repatched to it;
  - every global of those units starts over from its initializer; old
    values, old struct layouts and heap objects reachable only from them
    are not carried over (the old heap blocks leak: the session heap is
    not rolled back);
  - the replaced code is released, not shadowed;
  - addresses a host looked up for those units are stale afterwards.
  Units loaded before the reloaded addon keep their state. What must
  survive goes through saved variables (S2).
- **S2 `lib/saved_vars.w`** (M). SavedVariables for addons on top of
  `to_json`/`from_json` (`structures/json_codec.w`): a host calls
  `saved_vars_store(addon, value)` before rollback and
  `saved_vars_restore` after reload. Struct layout changes are handled
  by JSON's field-name matching, which is the Lua behaviour addon
  authors expect.
  As landed: the store keeps JSON *text* in the host's heap (only text
  crosses between the host and session heaps), and
  `saved_vars_restore(key, defaults_json)` reshapes the stored value to
  the layout of the freshly loaded default (`saved_vars_merge`: members
  by name, a type change keeps the default, int/float convert, arrays
  and strings whole), because `from_json` is strict and would reject an
  added or removed member. `saved_vars_write_file`/`_read_file` persist
  the whole store as one JSON object. On the engine side
  `engine_saved_vars(addon, global)` registers a struct or struct-pointer
  global; `engine_reload` stores it before the rollback and restores it
  after the reload through two bound functions and short helper entries
  (`to_json`/`from_json` compiled in the session, rolled back after they
  run). Landing it exposed two rollback gaps: a struct/union/enum
  redefinition resets its type record in place, which a count-based
  type-table rollback does not undo, and the `to_json` descriptor cache
  (`grammar/json_builtin.w`) kept entries pointing into released code or
  at the old layout. The engine first closed them with a text scan of
  each unit; both are now closed in the compiler for every rollback, the
  REPL's per-entry rollback and `:reset` included: `type_redefine`
  (`grammar/type_redefine.w`) journals the layout before the in-place
  reset and drops the type's cached descriptors, and `repl_state_restore`
  undoes the journal (layout, enum constants, descriptors) back to the
  checkpoint (`tests/repl_type_rollback_test.w`).

### Phase A: arm64 Linux, then macOS (G1) — the long pole for a Mac game

Independent of E and S; can start in parallel. `repl_improvements.md`
Q7 already lists this ("arm64, then darwin REPL, M-L").

- **A1 arm64 Linux engine** (L). `repl_inprocess_setup` selects
  `define_asm_functions_arm64()`; a low-address buffer strategy without
  `MAP_32BIT` (either `mmap` with a hint below 4 GB and `MAP_FIXED_NOREPLACE`,
  or widening the 32-bit address fields in the symbol/chain tables,
  which is the cleaner fix and also removes the x64 `MAP_32BIT`
  dependency); arm64 `ucontext` layout for the fault handler
  (`debugger/sigcontext.w` has the AOT side); instruction-cache flush
  after every entry (`__builtin___clear_cache` equivalent: `ic ivau` /
  `dc cvau` sequence or the `cacheflush` syscall); the REPL's `repl_test`
  under qemu as the gate.
- **A2 arm64 Darwin engine** (L). `MAP_JIT` plus
  `pthread_jit_write_protect_np` toggling around emission (the W^X
  rule the Mach-O writer already follows for files), no signing for
  JIT pages, BSD signal delivery for the fault window,
  `tools/mac/run_darwin_tests.sh` gate. Native execution is covered by
  `repl_test_darwin` and the addon tests in the macOS suite.
- **A3 threads in the engine on arm64** (M, optional): today the
  session thread rules (`repl_threads_enable`) are x86/x64 only.
  Blocked below the engine (checked 2026-11 with qemu-user-static):
  arm64 Linux has no threads or `thread_local` in AOT programs either.
  `thread_local` is a compile error there
  (`tests/thread_local_target_error_fixture.w`, `be_tls_address` emits
  only the fs/gs forms), `lib/thread.w` has no arm64 `thread_create`
  stub, and the host `atomic_add`/`atomic_cas` it needs have no A64
  emitter (`docs/projects/threads.md` "Per-target support", staging
  step 1). Once those land, A3 is the session part: map the 64 KB
  per-thread block and point TPIDR_EL0 at it (the `__w_tls_set` stub),
  let `repl_threads_enable` accept `target_isa == 1`, and run
  `repl_test_arm64`'s thread cases under qemu.

**Status (A1 and A2 implemented).** The engine runs on arm64 Linux:
`bin/wv2 arm64 repl.w` builds a working REPL, and `repl_test_arm64`
(tag `tests_arm64`, run under qemu by the CI arm64 job) covers entries,
persistence, echo (ints, floats, strings, structs), imports, generics,
containers, late binding (#114), compile-error and runtime-fault
recovery, file mode, `:load`/`:reset`/`:save`/`:type`/`:time`, `-e`,
`--json` and shell mode. The arm64 pieces live in `repl/jit_arm64.w`
behind `__target_isa__ == 1` branches in `repl/core.w`; the x86/x64
paths are unchanged. How each A1 bullet was met:

- *Buffer*: A1 retained low hints; A2 later widened symbol values for
  macOS. On Linux, `repl_a64_map_code` maps from 1 GB in 64 MB
  steps with `MAP_FIXED_NOREPLACE` (the range x64's `MAP_32BIT` uses)
  and keeps the first that lands exactly there. The A64 back end puts
  string descriptors in the data segment even with `data_split` 0, so
  the top eighth of the mapping is a fixed data arena (`data ==
  data_offset`); `ensure_data` now stops an in-process session instead
  of reallocating it (`data_fixed_exhausted`, same W0412 message as the
  code side), and rollback restores `datapos`. Inline globals are
  word-aligned on arm64 (atomics fault on a misaligned word):
  `grammar/program.w`, `code_generator/global_ast.w` and the REPL's
  persistent variables.
- *Entry ABI*: an entry function pushes x30 into the return slot
  `ret()` pops (x86's `call` pushes it itself); `repl_skip_end` patches
  its jump with `be_align_code` + `be_branch_patch` (byte-identical on
  x86).
- *Faults*: an alternate signal stack is mandatory (the W stack x28
  grows down from the initial sp, so a frame built below sp lands on
  live W frames). Per-handler thunks on a W^X stub page switch x28 to a
  128 KB region of that stack and call `repl_fault(sig, &uc_mcontext)`;
  `debugger/sigcontext.w` has the AArch64 offsets (esp reads x28).
  Recovery rewrites the context (pc = `repl_fault_resumed`, x28 = the
  checkpoint's saved W stack) and returns through `rt_sigreturn`, so sp
  and the signal mask come back too, and a W stack overflow recovers
  like any segfault. A `debugger` statement (brk, SIGTRAP) rolls the
  entry back; wdbg's breakpoint machinery is still x86-only. Integer
  division by zero does not trap on AArch64 (`1 / 0` is 0), so the
  SIGFPE cases have no arm64 twin.
- *Instruction cache*: one helper, `repl_jit_commit`, cleans and
  invalidates the whole used code range (`dc cvau` / `ic ivau` / `dsb
  ish` / `isb` with CTR_EL0 line sizes and the IDC/DIC shortcuts) after
  setup, every compile (also a failed one), `:load`, the echo's codec
  descriptors and every late-binding repatch. Whole-range on purpose:
  older code is rewritten too (repatches, prototype backpatch chains,
  rollback reusing offsets), and qemu cannot catch a missing flush.
  `repl_jit_open` marks the start of each write window (a no-op on
  Linux).

A2 (macOS) uses the same API and A64 emitter, with native host support:

1. **Native addresses.** Keep Mach-O's 4 GB `__PAGEZERO`: a smaller
   guard was rejected by XNU on the Apple Silicon validation host.
   The packed symbol table preserves a high address word through
   `sym_value_at` / `sym_set_value_at`; JSON descriptor caches and
   temporary address arrays use host-sized pointers. A64 address slots
   and backpatch chains preserve addresses within their ±4 GB range.
2. **Separate writable data.** `MAP_JIT` holds code, and an ordinary RW
   arena holds mutable globals and A64 string descriptors. Read-only
   JSON/protobuf descriptor blobs remain in code. Persistent REPL
   variables use `define_global_variable`; checkpoints restore
   `datapos`. The arena placement is checked against ADRP's reach.
3. **Write windows and recovery.** `pthread_jit_write_protect_np` gates
   emission and rollback repatching; `sys_icache_invalidate` publishes
   code and signal stubs. Hosts without per-thread JIT protection use
   ordinary pages switched RW/RX with `mprotect`; a forced-path native
   fixture checks both write and execution protection. The Darwin
   trampoline runs on the alternate
   stack and returns through `sigreturn(uc, infostyle, token)` after
   rewriting pc/x28. SIGBUS uses Darwin's signal number 10. Repeated
   faults and stack overflow recover without leaving the signal stack
   active. Engine threads remain the separate A3 work item.
4. **Gates.** `./wbuild tests` on a Mac includes `repl_test_darwin`,
   `addon_host_darwin_test`, `addon_profile_darwin_test` and
   `saved_vars_darwin_test`.
   Linux retains their Darwin compile gates. The native REPL cases cover
   expressions, persistent values, containers, imports, late binding,
   reset, file mode, JSON output and compile/runtime recovery. Addon
   cases cover host callbacks, reload and rejected reload, saved state,
   high addresses, separate data storage and repeated SIGBUS recovery.
   `tools/mac/run_darwin_tests.sh` also runs the addon binaries and
   a REPL expression/persistent-variable smoke test.

### Phase P: script profile (G4)

- **P1 import allowlist** (S). **Done**, §5.1: an addon import root
  holding only the curated modules (`tools/script_modules.txt`, built
  and checked by `bin/script_root`), passed to E1, wins over the upward
  search (`--import-root` precedence, `compilation_model.md` §7).
- **P2 `--profile=script`** (M). **Done**, §5.2 (P2b, the runtime's
  syscall wrappers and per-addon allowlists, done too): a compiler flag (the
  engine sets the global `script_profile_mode`) that rejects `asm`,
  `raw_asm`, the raw built-ins (`syscall*`, `thread_create`, ...),
  `c_lib`/`extern`/`c_import`, `unsafe:`, `cast` to pointer types and
  imports outside the import roots in addon sources, with frozen
  diagnostics and fixtures. This is API gating in the WoW sense; it
  does not make the code memory-safe.
- **P3 checked addons** (L). Extend `compiler/safe_session.w`'s session
  rules so a whole addon file can be required to use checked pointers
  only (today a requested `--safe` is rejected in process). With
  bounds checks this gives memory safety at compile time, with the
  compiler itself as the trust boundary. What it needs on top of P2,
  and what blocks it: §5.3.

### Phase R: runtime speed for script shapes (G8)

- **R1 `map` runtime** (M) — **done** (2026-10-31). The old
  `structures/hash_table.w` SipHashed every key, word keys included, and
  kept five parallel arrays per table (keys, values, states, order_next,
  order_prev), so each probe touched five cache lines. The superlinear
  scaling was the layout, not the probe sequence or resizing: per-op
  instruction counts were flat (HalfSipHash was 55% of them; linear
  probing at <= 3/4 load averaged short probes; rehashing was ~9%), but
  at 2M entries the five arrays spanned 132 MB on x64 and every insert
  and lookup took five random cache misses plus TLB misses. Swapping in
  a cheap hash alone (old layout) cut 250k from ~60 to ~45 ms but left
  2M at 620-960 ms. The runtime is now a compact dict (CPython 3.6+
  style): entries `[hash][key][value]` interleaved in one array in
  insertion order, plus an open-addressing index of `(entry + 1, hash)`
  int32 pairs at <= 1/2 load, so probing compares hashes inside the
  index and reads one entry per hit; insertion order is free (iteration
  walks the entries and skips dead ones, which also makes removing the
  current key inside a `for` loop safe); growth reallocs the entries in
  place and rebuilds only the index, and add/remove churn compacts at
  the same size. Word keys hash with a keyed murmur3-style finalizer
  (`__w_hash_word`); string keys keep seeded HalfSipHash (issue #528).
  A Lua-style dense array part was not added: it would break insertion
  order for keys not inserted ascending, and sequential int keys already
  touch consecutive entries. Measured on an x64 container (best of 5,
  same machine; ms):

  | workload | C | before | after |
  |---|---:|---:|---:|
  | `map(2M)` int keys, insert + lookup (study's bench) | 114 | 975 | 233 |
  | `map_scale` 250k insert + lookup | | 58 | 22 |
  | `map_scale` 2M insert + lookup | | 913 | 223 |
  | `map_keys` 1M keys, strides 1 / 7 / 1000003 / 2654435761 | | 325-344 | 99-104 |
  | 500k `char*` keys: insert / lookup | | 174 / 50 | 68 / 32 |
  | 500k `string` keys: insert | | 227 | 83 |
  | `tests/bench/siphash_keys.w` x86 / x64 (C twin 99) | 99 | 259 / 290 | 135 / 139 |
  | `tests/bench/map_ops.w` x86 / x64 (C twin 534) | 534 | 1532 / 2222 | 854 / 703 |
  | self-compile `w.w`, x86 / x64 compiler | | 1222 / 1236 | 1195 / 1209 |

  Scaling 250k -> 2M is now 10x time for 8x entries (was 16x), and the
  `map(2M)` row is 2.0x C (target 3x) and ahead of V8 (283 ms). Under
  callgrind the 250k insert + lookup loop fell from 411 M to 112 M
  instructions. Consumers that read the table layout directly were
  `lib/safe_hash.w` (`map_find`; its pin and `hash_table.w`'s in
  `compiler/safe_runtime.w` were re-audited) and two white-box tests
  (`tests/runtime_fast_paths_test.w`, `tests/stdlib_complexity_test.w`);
  the compiler, the wasm/LLVM backends, the json codec and the REPL only
  call the `__w_map_*`/`__w_set_*` entry points, whose signatures are
  unchanged. The new allocation pattern exposed a pre-existing heap
  overflow in `repl/core.w` (`repl_hook_words` allocated 3 words, wrote
  5), fixed alongside. Benchmark: `tests/bench/map_ops.w` (int keys,
  `m.add` counting, churn, ordered iteration, string keys) with the C
  twin `tests/bench/c/map_ops.c` on a port of the new table
  (`tests/bench/c/w_hash_table.h`, shared with `siphash_keys.c`).
- **R2 provenance default** (S, folded into E1; done: the engine
  leaves provenance off unless `engine_checked`).
- **R3 string building** (M, later). `strings(1M)` is 2x behind V8 in
  AOT. Profiled (callgrind, x64, 200k iterations of the study's
  `f"item-{i}-{i * 7}"` loop): about 3600 instructions per
  f-string, half of them in the allocator. Each f-string did a
  `string_new()` builder struct plus a 16-byte buffer, one `itoa`
  malloc + free per interpolated int (plus `strlen`, `strcpy` and the
  digit reversal, another ~20%), a `realloc` to 32 bytes once the text
  passes 16, and the result descriptor; every one of those goes through
  `malloc -> malloc_init_mode -> malloc_size_invalid -> malloc_backend
  -> freelist_malloc -> size_bin`. The one small win is done:
  `string_append_int` now formats on the stack and appends the digits
  directly (no `itoa` allocation, `strlen` or copy), 717 M -> ~495 M
  instructions and 272 -> 186 ms on x64 (x86 unchanged within noise,
  221 vs 223 ms, where the 32-bit `idiv` per digit dominates). What
  would close the rest of the V8 gap (133 ms): (1) the compiler passes
  `__w_template_new` a capacity hint (literal bytes + 21 per
  interpolated int), removing the `realloc`; prototyped with a fixed
  32 it gives 161 ms; (2) a small-size fast path at the top of `malloc`
  /`free` in `lib/memory.w` (audited runtime, so it needs a re-pin)
  that skips the mode/validity checks for a bin hit, which is where
  most of the remaining allocator time is; (3) digit formatting without
  one division per digit (reciprocal multiply or a two-digit table).
  Reusing the builder block as the result descriptor was also tried and
  saved only 3.5% of instructions, so it was not kept.

  **R3 follow-up (2026-11).** Done: (3) `string_append_int` takes two
  digits per division from a `00`..`99` pair table, and
  `__w_template_new` starts the builder at 32 bytes instead of 16, which
  is the measured part of (1): `strings(200k)` AOT fell from 588 M to
  435 M instructions on x86 and from 479 M to 403 M on x64 (callgrind,
  same tree otherwise). Not done: (1) as a compiler-computed exact
  capacity. The default AST front end could size it, but the streaming
  front end emits the `__w_template_new` call before it has read the
  rest of the template, and `ast_expression_verify` requires the two to
  produce byte-identical images on all six targets; it becomes a local
  change once the streaming grammar is retired
  (`ast_completion_plan.md` P1.5). (2) still needs a re-pin of the
  audited `lib/memory.w`.

  **x86 engine `strings(1M)`: self-modifying-code flushes, fixed.** The
  ~2.2 s x86 figure (4-4.7 s on the loaded container this was measured
  on, against 0.45-0.52 s on x64) was not the generated code: callgrind
  counted ~400 instructions per malloc/free pair on x86 and ~370 on x64,
  yet the pair took ~1.2 us on x86 and ~50 ns on x64 in the engine,
  while x86 AOT was fast. Linux in-process sessions keep globals inline
  in the RWX code buffer (no `data_split`), so the session allocator's
  bump pointer and bin heads sat in cache lines that also held fetched
  code, and every store to them was a self-modifying-code pipeline
  clear; which globals shared a line with hot code depended on the
  layout, which is why x64 escaped it with provenance off but not with
  it on (5.6-6.2 s). Padding inline globals to whole cache lines
  (`inline_global_line = 64`, set by the x86/x64 `repl_jit_configure`)
  removes it: malloc/free 1184 -> 55 ms per million on x86, and
  `strings(1M)` through the engine (best of 3, same container):

  | | x86 before | x86 after | x64 before | x64 after |
  |---|---:|---:|---:|---:|
  | provenance off (engine default) | 3720 | 301 | 453 | 293 |
  | provenance on (`engine_checked`) | 5291 | 460 | 5581 | 499 |

  (the "after" columns include the R3 runtime change above; without it
  327/438 and 319/553). File targets are unaffected (their globals are
  in the data segment).

### Phase W: wasm tier JIT (optional, only if untrusted scripts matter)

- **W1 wasm -> x64 baseline compiler** (L, its own project). Translate
  validated wasm functions to x64 through `code_generator/x64.w`, keeping
  the interpreter's fuel and bounds model. Not planned until a product
  need appears; the interpreter stays the sandbox.

### Order and dependencies

```
E1 -> E2 -> E3 -> E4 -> E5 -> E6        (one thread, sequential, ~1 week)
S1 -> S2                                 (after E5)
A1 -> A2 (-> A3)                         (parallel to E; needs qemu, then a Mac)
P1 (after E1) -> P2 -> P3                (P3 after the safe-mode roadmap allows it)
R1, R3                                   (independent of everything)
W1                                       (only on demand)
```

Suggested issue breakdown: one tracking issue per phase (E, S, A, P, R),
units as sub-issues; R1 can be filed on its own as a performance bug
today.

## 4. Decisions

Open (they change later phases, not Phase E):

- **Trust model.** Community addons in process (WoW's reality: P1+P2 are
  enough) or untrusted user scripts (P3 or the wasm tier)?
- **Reload keeps or resets addon state?** This plan assumes reset (S1).

Made by this plan:

- Mac first: done. A2 (#885) runs the in-process engine natively on
  Apple Silicon; only engine threads (A3) remain in Phase A.
- The in-process JIT is the addon tier; `--shared` libraries are for
  engine modules; wasm is for untrusted code.
- Reload semantics follow WoW: roll back and reload in order.
- The host owns the API surface by binding named functions (E2); addons
  never link against host symbols directly.

## 5. Script profile (Phase P)

### 5.1 P1: the curated import root

An addon sees exactly the modules its import roots hold. The curated set
is `tools/script_modules.txt`; `bin/script_root <wv2> <manifest> <dir>`
copies it into `<dir>` and proves the directory closed, and
`script_root_test` (in `tests`) does that into `bin/addon_root/`.

**What is curated** (`module` lines, 35 modules): pure computation, text,
containers and codecs, the things a WoW addon gets from Lua's string,
table and math libraries.

| Area | Modules |
|---|---|
| Text | `lib/str`, `lib/utf8`, `lib/format`, `lib/float_text`, `lib/hex`, `lib/edit_distance`, `lib/emoji`, `lib/unicode_text` (+ `_data`), `lib/bidi`, `lib/linebreak` (+ `_data`), `lib/regex` + `libs/standard/text/re`, `structures/string` |
| Bytes | `lib/bytes`, `lib/byte_buf`, `lib/byte_map`, `lib/checked`, `lib/result`, `lib/sha256`, `lib/rle` |
| Numerics | `lib/math`, `lib/fmath`, `lib/stats`, `lib/rand` (seeded xorshift, no entropy source), `lib/array` |
| Containers, codecs | `lib/assert`, `lib/container`, `lib/generator`, `structures/bitset`, `structures/deque`, `structures/heap`, `structures/json`, `structures/json_codec` |

**What is not**, and why: everything that reaches an ambient capability
the host should hand out through `engine_bind` instead: files and
directories (`lib/file`, `lib/dir`, `lib/fs*`, `lib/io*`, `lib/stream`,
`lib/path`, which reads `$HOME` through `lib/env`), the environment and
arguments (`lib/env`, `lib/args`), clocks (`lib/time`, `lib/wclock`;
the host binds a frame time), processes, shells and terminals
(`lib/process`, `lib/shell*`, `lib/pty`, `lib/termios`), the network
(`lib/net`, `lib/socket*`, `lib/http`, `lib/transport*`), threads and
tasks (`lib/thread*`, `lib/task*`, `lib/executor`, `lib/event_loop`),
signals and non-local control (`lib/signal`, `lib/setjmp`), dynamic
loading and native interop (`lib/dlcall`, `lib/cuda`, `lib/kvm`, `lib/vmm`),
allocator and raw-memory helpers (`lib/memory*`, `lib/mem`, `lib/ptr`,
`lib/arena`), and the float64-only modules (`lib/fmath64`,
`lib/float64_format`), which do not compile on the 32-bit target. A
module joins only when its whole import closure stays inside the set;
`bin/script_root` names any file a new module drags in.

**Runtime lines.** The root also holds the files the compiler compiles
into every program (`structures/hash_table.w`, `structures/w_list.w`
and their imports: `lib/memory*`, `lib/linux.w`, the
`lib/__arch__/{x86,x64}` syscall shims, ...), `lib/lib.w` (the engine's
prelude) and the on-demand runtimes (print, f-strings with `float` and
`float64`, `to_json`, `var`). They must ship so an engine can start
outside a checkout (G2), and the engine compiles all of them before the
first addon. Importing one from an addon is a no-op (a module path
compiles once per program), so they are not addon API, but their
functions are already in the session's global namespace; §5.2 "Limits"
says what that means.

**How a root interacts with the runtime.** Import roots apply to every
import, the runtime included (`compilation_model.md` §7.1). A host that
passes the curated root alone therefore compiles the runtime from the
root's copies, which are byte-identical to the checkout's. A host that
also passes a full `lib/` root for its own preloaded modules must put the
curated root first, and must remember that a module found in *any* root
is importable under the profile (§5.2): the allowlist is the union of
the roots the session has when the addon compiles.

`lib/unicode_text_data.w` and `lib/linebreak_data.w` are generated files
(issue #323); `./wbuild` builds them before any target, and a host that
packages a root copies the generated files like the rest.

### 5.2 P2: `--profile=script`

**Turning it on.** On the command line, `--profile=script` (compile,
`check`, `deps`, `symbols`; whole-program like `--safe`, so its position
does not matter): `./bin/wv2 check --profile=script
--import-root=bin/addon_root addon.w`. In process, the engine sets the
global `int script_profile_mode` (`compiler/script_profile.w`) to 1
before it compiles an addon and back to 0 afterwards:

```w
script_profile_mode = 1
repl_result r = repl_eval(addon_text)     # or E3's engine_load
script_profile_mode = 0
```

The flag is read at every check, so toggling it between compiles is the
whole API; nothing else needs resetting. `link_impl` clears it for every
command-line compile. `engine_init` adds the curated root with
`import_root_add` (§5.1), or addon imports cannot resolve at all.

**Scope.** While the flag is set, a source is profiled unless it was
opened as an import:

- profiled: the command-line input files, and every REPL/engine entry
  (each `repl_eval` text compiles from its own staged file);
- trusted: everything compiled through an import, wherever it resolved:
  the auto-imported container runtime, `lib/lib.w` and the other modules
  `repl_init` preloads, the on-demand runtimes (print, f-strings,
  `to_json`, `var`), and the curated modules an addon imports from an
  import root. Their own casts, `asm` bodies and built-in calls are
  theirs, not the addon's.

Trust follows the file path, not the compile order: a generic or
`inline` body replayed from a trusted module stays trusted when it is
instantiated inside an addon, and an addon's own generic is checked
when anything instantiates it. Compare `--safe`, which trusts the
runtime by retained source index (`safe_trust_sources`) and audited
modules by digest; the profile needs neither, because it has no proof
obligations to discharge, only constructs to refuse.

**Imports.** An `import` written in a profiled source resolves only
inside the import roots; the default upward search and the compiler
directory fallback are closed to it. A module path that is already
compiled (the runtime, a preloaded module, a module another addon
imported) is a no-op import and is always allowed. With no import roots
at all, an addon can import nothing new.

**Rejected constructs.** Each is a compile error in a profiled source,
on both front ends; the texts are frozen by the fixtures and have codes:

| Construct | Diagnostic | Code |
|---|---|---|
| `asm <isa>:` function blocks | `script profile: asm blocks are not allowed` | W0417 |
| `raw_asm(...)` | `script profile: raw_asm is not allowed` | W0418 |
| a raw built-in: every asm runtime stub the compiler declares (`syscall`, `syscall7`, `thread_create`, `stack_create`, `get_context`/`store_context`, `repl_setjmp`/`repl_longjmp`, `gen_switch`, `function_call`, the socket stubs, `__w_tls_set`, ...) except the pure `swap_endian`/`swap_endian16` | `script profile: built-in 'syscall' is not allowed` | W0419 |
| `extern` declarations | `script profile: extern declarations are not allowed` | W0420 |
| `c_lib "..."` | `script profile: c_lib is not allowed` | W0421 |
| `c_import "..." "..."` | `script profile: c_import is not allowed` | W0422 |
| `unsafe:` blocks | `script profile: unsafe blocks are not allowed` | W0423 |
| `cast(T, x)` with a pointer or function-pointer `T` | `script profile: cast to a pointer type is not allowed` | W0424 |
| an import outside the import roots | `script profile: import 'lib.file' is not in an import root` | W0425 |
| naming a runtime system-layer function or global (P2b, below) | `script profile: runtime function 'open' is not visible to addon code` | W0437 |
| the `debugger` statement (`int3`, which the fault window does not catch) | `script profile: debugger statements are not allowed` | W0438 |
| naming a module compiled after the engine's base session from outside the addon's own allowlist | `script profile: 'ap_beta_value' is declared in a module outside this addon's import roots` | W0439 |

A built-in is matched by what the name resolves to, so a local named
`bind` or `connect` is fine; only a use that reaches the compiler's stub
is refused. Compiler-generated calls to stubs (generator lowering calls
`gen_switch`) are not spelled by the addon and are not affected.

**Pointer casts: one rule for both directions.** `cast(int*, n)` from an
integer forges an address. `cast(int*, p)` from another pointer
reinterprets memory at a different width, and `cast(char*, f)` from a
function address hands out writable bytes inside the Linux engine's RWX
code buffer (macOS enforces write protection while addon code runs). Telling the cases apart buys nothing, so every cast whose target
is a pointer or function-pointer type is rejected, whatever the operand.
Casts to integers, floats and other scalars stay legal (`cast(int, p)`,
`cast(float, n)`), as do `new`, `&x` and typed function pointers (the
form the host's bound API takes, E2).

**Where the checks sit.** One shared choke point per construct, so the
AST and streaming front ends cannot drift (the fixtures run under both):
program items (`extern_statement`, `c_import_statement`) and statements
(`unsafe:`, `raw_asm_literal`, `asm_function_body`) are parsed by the
same rules for both front ends; every `cast` of either front end ends in
`coerce_explicit`; both identifier paths call `script_profile_identifier`
next to their `import_warn_transitive` call; imports are gated in
`import_statement` and `compile_relative_path`. No syntax was added, so
`tests/parser_generator/w.pg` is unchanged.

**Tests.** The `script_profile_error_test` fixture group
(`tests/script_profile_*_fixture.w`, `# wfixture: --profile=script`)
pins every diagnostic on the default front end, plus a positive fixture
(structs, `new`, lists, maps, generics, f-strings, function pointers,
scalar casts, a local shadowing a built-in's name). `script_root_test`
builds `bin/addon_root`, compiles an addon that imports curated modules
from it and one that tries `lib.file` with the root present, then reruns
every fixture with `wfixture --streaming`. `script_profile_repl_test`
(and its x64 twin) toggles `script_profile_mode` between `repl_eval`
entries: addon entries are rejected and rolled back, host entries with
the flag off compile the same constructs, and an addon may call a host
function that uses them.

**Limits** (P2 is API gating, not a sandbox):

- **Raw pointers stay raw.** Pointer arithmetic, indexing and field
  access through `T*` are unchanged, so an addon can still read or write
  any address it can compute from a pointer it holds. Memory safety is
  P3's job.
- **Denial of service.** Runaway loops and deep recursion (G5) are not
  refused (`debugger` is, W0438).
- **The flat namespace stays flat.** P2b hides the system layer and
  other allowlists' modules by name, but an addon still shares one
  global namespace with the host's binds, the other addons' own
  definitions and the pure runtime; it can call another addon's
  functions and read its globals. Isolation between addons is P3's (or
  the wasm tier's) job.

**P2b: runtime visibility and per-addon allowlists.** Done (2026-11).

- *System layer.* Every session compiles `lib/lib.w` and the container
  runtime into the addon's namespace, and their ordinary W functions wrap
  system calls. `script_profile_identifier` (both identifier paths, and
  `alias.member` in `import_alias_member`) resolves the name and reads
  the declaring file of the symbol it reaches; a symbol a trusted runtime
  file declares is refused (W0437) when that file is in the system
  layer: anything under `lib/__arch__/`, `lib/arm64/` or `lib/darwin/`
  (the syscall wrappers: `open`, `write`, `unlink`, `mmap`, `kill`,
  `exit`, sockets, ...), `lib/linux.w`, `lib/syscalls_linux_x86.w`,
  `lib/win32_stubs.w`, `lib/not_android.w`, `lib/context_x86_64.w`,
  `lib/stack_trace.w`, `lib/valgrind.w`, `lib/crash_default.w` and the
  allocator internals
  (`lib/memory_freelist.w`, `lib/memory_debug.w`,
  `lib/memory_provenance.w`, and every `lib/memory.w` name except
  `malloc`, `free` and `realloc`), plus `lib/lib.w`'s file-descriptor
  I/O, startup and exit names (`_main`, `exit`, `open_or_create`,
  `file_size`, `write_string`, the `getchar*` readers, `print_write*`,
  `putc`, `translate_syscall_failure`, ...). The deny list is keyed by
  declaring file and name (`script_profile_system_symbol`), so the pure
  runtime (strings, `print`/`println` to stdout and stderr, `itoa`,
  lists, maps, f-strings, json) stays visible, a local may reuse a hidden
  name, and the files match wherever they resolved (the checkout or the
  curated root's copies). Taking the address (`cast(int, open)`) is a use
  like a call.
- *Per-addon allowlists.* `engine_addon_roots(addon, roots)` gives one
  addon its own ':'-separated root list (`""`: nothing new may be
  imported); an addon without one uses the roots `engine_init` was given,
  not whatever import roots the host adds later. Around every compile of
  an addon (load, the reload compile check, a reload replay) the engine
  passes that list to the compiler (`script_profile_roots_begin`/`_add`/
  `_end`): a gated import resolves only in those roots, and the imports
  of the trusted modules it pulls in search them first. Since a module
  another addon (or a host entry) already compiled is a no-op import,
  modules are also tracked by when they were opened: after `engine_init`
  seals the base session (`script_profile_seal`), every newly opened
  module is visible to an addon with an allowlist only when its file lies
  inside one of that addon's roots (W0439). The base session (the runtime
  and the preloaded modules) stays visible to all, minus the system
  layer. On the command line the same rules apply with the
  `--import-root` list as the allowlist and the auto-imported runtime as
  the base session (`link_impl` seals it after the runtime closure), so
  `tests/script_profile_foreign_error_fixture.w` pins W0439 without an
  engine.
- Tests: `addon_profile_test` (and its x64/arm64 twins: wrappers,
  `alias.member`, address-of, a local shadowing `open`, `debugger`, two
  roots with one addon restricted to the first), the
  `script_profile_runtime_error_fixture`/`_debugger_error_fixture`
  fixtures in `script_profile_error_test` (both front ends via
  `script_root_test`) and `script_profile_root_runtime_error_fixture`
  (lib/lib.w compiled from the curated root).

### 5.3 P3: checked addons (not started)

On top of P2, P3 would require every profiled source to be checked code:
no raw pointer types, raw indexing or pointer arithmetic in the addon,
only the checked forms of `safe_mode.md` (owners, `ref`/`refmut`,
checked slices and views, the audited containers). What it needs:

1. **A per-source checked requirement.** `--safe` today means "check
   every untrusted source", and in-process entry points reject it
   (`safe_mode.md` "Entry points, diagnostics and costs";
   `repl_compile_entry`'s `target_option_error`). P3 needs P2's split:
   check exactly the profiled sources and trust every import. The pieces
   exist (`safe_trust_sources` marks runtime sources, `safe_trusted()`
   reads them per retained source); P3 would mark every import trusted
   and reject any raw pointer use in the profiled files.
2. **Checked sessions for whole addon files.** The #713 session rules
   (transcript replay, generations, rollback) check prompt entries that
   mention checked bindings. An addon is a whole file loaded once and
   reloaded by rollback (E5); its top-level checked state needs the same
   transcript treatment, and E5's rollback must truncate the checker's
   records with the code (the session already truncates trusted-runtime
   records on rollback).
3. **A checked curated API.** The P1 modules have raw signatures
   (`char*` everywhere), and checked code may call an audited module only
   through checked signatures (`safe: audited module function has a raw
   signature; call it inside an unsafe block`, and P2 bans `unsafe:`).
   P3's curated set would be the checked library (`lib/safe_vector.w`,
   `lib/safe_hash.w`, `lib/safe_keyed_map.w`, `lib/safe_buffer.w`, ...)
   plus checked string helpers that do not exist yet, each pinned or
   attested.
4. **A checked host binding.** `engine_bind` signatures would have to be
   checked contracts (slices and views instead of `char*`), which the
   quantified function contracts allow for function pointers.
5. **Bounds checks stay on** (`--bounds=off` conflicts with checked
   pointers). The REPL's provenance tracking is not needed for
   compile-time checking, so E1 can still turn it off.

What blocks it in the safe-mode roadmap (`safe_mode_roadmap.md`):
milestone 3 (containers, strings and audited library interfaces, #697)
is the big one, since without checked strings an addon cannot do the
text work addons mostly do; #713 admits checked bindings in sessions but
keeps a requested `--safe` rejected in process, which is the switch P3
flips; and the checked targets (Linux x86/x64/arm64, win64,
arm64_darwin, wasm) cover the engine's x86/x64 today but must follow
Phase A to arm64 and darwin. Until then untrusted code belongs in the
wasm tier.

## 6. References

- `repl/core.w` (engine), `repl/incremental.w` (prefix-reuse API),
  `debugger/eval.w` (the other embedder), `compiler/safe_session.w`.
- `docs/projects/repl.md`, `repl_improvements.md` (Q1 library split, Q7
  arm64/darwin), `incremental_compilation.md`, `safe_mode.md` ("Persistent
  REPL and debugger sessions"), `build_libraries.md`, `wasm_backend.md`,
  `vms.md`, `codegen_gap_plan.md`.
- Issues: #114 (late binding), #277 (fault recovery), #713 (checked
  sessions), #625 (libraries), #644 (safe mode).
