# Effect sets and the marks `@no_io`, `@no_alloc`, `@pure`

Unit F1 of [rattle_gap_plan.md](rattle_gap_plan.md). The compiler computes, for
every function, the set of effects its body can have, and checks that set against
the marks the function carries. The analysis emits no code: a program compiles to
the same bytes with or without marks.

```w
@no_io
int checked_add(int a, int b):
	if (a + b < a): log_line(c"overflow\n")
	return a + b
```

```
error: function 'checked_add' is marked @no_io but calls 'log_line', which performs I/O through 'write' -> 'syscall'
```

The implementation is `compiler/effects.w`; its header comment describes the hooks.

## The set

| Member | What puts it in a function's set |
|---|---|
| `io` | The raw system-call built-ins (`syscall`, `syscall7`, the socket and thread stubs, every other asm runtime stub that is not listed under [Roots](#roots)); a call of an `extern`, `c_lib` or `c_import` function; a `wasi_*` import on wasm. |
| `alloc` | `malloc`, `free`, `realloc`, and so everything built on them: `new`, growth of a built-in `list`, `map` or `set`, f-strings, `strjoin`, string builders. |
| `global_write` | An assignment whose target expression begins at a global variable: `g = v`, `g.f = v`, `g[i] = v`, `*g = v`, `g.p.q = v`, `g++`, `g += v`, a parallel assignment, an element store into a global map or ndarray. |
| `asm` | An `asm <isa>:` body chosen for the compile target, `raw_asm(...)`, an `asm_native:` block. Treated as every effect. |
| `indirect` | A call through a function pointer, and the control-transfer stubs (`setjmp`, `longjmp`, `gen_switch`, `function_call`, the context switches). Treated as every effect. |

`asm` and `indirect` say why a set is not known. Each adds `io`, `alloc` and
`global_write` as well, so a function that calls through a pointer reports
`["io", "alloc", "global_write", "indirect"]`.

## Marks

| Mark | Meaning |
|---|---|
| `@no_io` | The set has no `io`. |
| `@no_alloc` | The set has no `alloc`. The function does not touch the heap; `free` counts. |
| `@pure` | Neither, and no `global_write`. |
| `@assume_pure` | The trust escape. The body is not checked and the function's set is recorded as empty. See [Trust](#trust). |

A mark goes on the line before the function, or on the same line. Several may be
stacked. It can sit on a prototype, on the definition, or on both; a prototype's
marks bind the definition.

```w
@pure int is_odd(int n);

@pure
int is_even(int n):
	if (n == 0): return 1
	return is_odd(n - 1)

int is_odd(int n):          # checked as @pure: the prototype said so
	if (n == 0): return 0
	return is_even(n - 1)
```

On a generic function the mark applies to every instance.

A violated mark is a compile error ([W0500](../diagnostics/W0500.md),
[W0501](../diagnostics/W0501.md), [W0502](../diagnostics/W0502.md)). It is
reported at the call or the assignment that brought the effect in, once per
function and effect, and compilation carries on so one run reports every
violation. A mark on a global or on an `extern` declaration is an error
([W0503](../diagnostics/W0503.md)); operators, generators and kernels do not take
marks.

The message follows the effect down to where it starts, at most six calls deep:

| Message tail | Meaning |
|---|---|
| `calls 'g', which performs I/O through 'h' -> 'syscall'` | The chain of direct calls. |
| `calls 'g', which performs I/O (function-pointer call)` | `g` itself contains the construct in brackets. |
| `calls 'g', which writes a global through 'h' (global 'x')` | The chain ends at an assignment to `x`. |
| `calls 'g', which is declared but not yet defined and carries no mark that rules this out` | `g` is known only by an unmarked prototype. |
| `calls generic function 'g', whose instances are compiled later and which carries no mark that rules this out` | See [Generics](#rules). |
| `calls the runtime helper '__w_print_str', which performs I/O` | A helper the compiler emits a call to. |
| `calls through a function pointer, which is treated as every effect` | |
| `has an asm body` / `contains raw_asm` / `contains an asm_native block`, `which is treated as every effect` | |
| `writes global 'x'` | |

## Rules

The compiler is single-pass, and a function must be declared before it is used,
so a set is built while the body compiles.

- **Direct calls.** A call adds the callee's set. Taking a function's address adds
  it too: the address is about to escape, and the later call through it is
  `indirect` wherever it happens.
- **Compiler-emitted calls.** The hooks sit below both front ends, in the symbol
  and call emitters, so the helpers the compiler calls on the program's behalf
  (list growth, map insertion, `new`, string concatenation) are seen exactly like
  calls the source wrote.
- **Prototypes.** A callee known only by a prototype contributes what the
  prototype's marks allow: nothing for `@pure`, `alloc` and `global_write` for
  `@no_io`, and `io`, `alloc` and `global_write` for an unmarked one. The
  definition is checked against the prototype's marks when it arrives.
- **Recursion.** A function calling itself adds nothing. Mutual recursion goes
  through a prototype, so the rule above applies: mark the prototype.
- **Generics.** Instances are compiled after every user file, so a caller cannot
  see an instance's computed set. A call of a generic function is charged from the
  marks on the generic definition, like a prototype, and each instance is checked
  against those marks when it is compiled. A call written before the generic's
  definition is charged the unmarked set.
- **Inlined calls.** An inlined body is charged to the caller as the callee's
  recorded set, the same as a call.
- **Traps and failure paths.** A call of a function that never returns adds
  nothing. That covers `exit`, the bounds and division trap helpers, and every
  helper whose body cannot complete (the compiler's existing no-return analysis,
  `function_is_noreturn` in `grammar/type_check.w`). Without the rule nothing with
  an index or a division could be `@no_io`, because the trap path prints and
  exits. The price: a function that never returns is exempt at its call sites
  whatever it does first.
- **Targets.** A set follows the target where the source does: `lib/__arch__/`
  modules, and an `asm x64:` body that is every effect on x64 and absent on arm64.
  It does not depend on the front end or on optimization flags.
  `tests/effects_test.w` compares the AST and the streaming front end record for
  record.

## Roots

The primitives are decided by tables in `compiler/effects.w`, not by marks,
because every file involved is compiled by the pinned seed and the seed rejects
attributes it does not know.

| Root | Set | Where |
|---|---|---|
| Asm runtime stubs (declared with the `function` pseudo-type): `syscall`, `syscall7`, sockets, threads, ... | `io` | `effects_stub_flags` (the default) |
| `swap_endian`, `swap_endian16`, `__w_tls_size` | none | `effects_stub_flags` |
| `setjmp`, `longjmp`, `repl_setjmp`, `repl_longjmp`, `get_context`, `store_context`, `gen_switch`, `function_call`, `signal_trampoline` | every effect (`indirect`) | `effects_stub_flags` |
| `extern`, `c_lib` and `c_import` functions | `io` | `effects_extern_function` |
| `malloc`, `free`, `realloc` of `lib/memory.w` | `alloc` only, although they reach `mmap` and keep free lists in globals | `effects_root_bits` |
| Every function of `lib/assert.w` | none: the failure path prints and exits, like a trap | `effects_root_bits` |
| `wasi_*` prototypes of `lib/__arch__/wasm/syscalls.w` | `io` | `effects_root_bits` |
| Helpers of the deferred runtimes (f-strings, `print`, `var`, JSON), which are compiled after their callers | per helper: `alloc` for `__w_template*` and `__w_var_*`; none for `__w_max`, `__w_min`, `__w_abs`, `strlen`, `__w_any`, `__w_all`; `alloc` for `__w_split`, `__w_join`, `__w_enum_name`; every effect for `__w_print*` and `__w_json_encode`; `io`, `alloc`, `global_write` for the rest | `effects_lazy_bits` |

To add a root, add a line to the function named in the last column and a row
here. `tests/effects_test.w` recomputes every deferred helper's set from its source
and fails when the table charges less than the body does.

After the seed bump of gate G2 the `lib/memory.w` and `lib/assert.w` rows can
become `@assume_pure`-style marks in the sources.

## Trust

There is one escape, `@assume_pure`. The compiler records the function's set as
empty, does not look at the body, and callers are charged nothing. Use it for a
leaf whose effect a caller cannot observe: a memo table, an audited asm kernel, a
wrapper around a foreign function known to be pure.

```w
int[32] squares

@assume_pure
int square(int n):
	if (squares[n] == 0): squares[n] = n * n
	return squares[n]
```

It is unchecked, so it is reported: `w symbols --json` prints
`"marks": ["assume_pure"]` and `"effects_from": "assume_pure"` for the function,
and a review can list every use with one query.

## Over-approximations and holes

The set is an upper bound with three exceptions, listed last.

- **Function pointers are every effect.** A callback, a method table, the print
  hook: any call through a pointer.
- **Unmarked prototypes are `io`, `alloc`, `global_write`.** Define the callee
  first or mark the prototype.
- **`println`, `print` and `to_json` are every effect.** Their output goes through
  the print hook, a function pointer.
- **`m[key]` as a read is every effect.** A map built with a default factory calls
  the factory on a missing key. `m.get(key, fallback)`, `key in m` and iteration
  have no effect.
- **`new map[...]` and `new set[...]` are `io` and `global_write`**, not only
  `alloc`: the first table created draws the hash seed with `getrandom` and caches
  it in a global.
- **Generators are every effect**: the body runs through the context switch.
- **`free` is `alloc`.**
- **An effect on a path that cannot run still counts.** The analysis does not
  evaluate conditions.

What the set does not see:

- **A store through a pointer is not a global write**, even when the pointer holds
  a global's address (`int* p = &g; *p = 1`), and neither is a store through a
  parameter. `global_write` means "assigns to a global by name".
- **A call that never returns is not charged** (see [Rules](#rules)).
- **`@assume_pure` and the root tables are taken on trust.**

## Querying

`w symbols --json file.w` prints one record per symbol. Every function record
carries the computed set, in the fixed order `io`, `alloc`, `global_write`,
`asm`, `indirect`:

```
{"name": "probe_write", "kind": "function", ..., "effects": ["io"]}
{"name": "probe_marked_no_io", "kind": "function", ..., "effects": ["alloc"], "marks": ["no_io"]}
{"name": "probe_assumed", "kind": "function", ..., "effects": [], "marks": ["assume_pure"], "effects_from": "assume_pure"}
{"name": "abs", "kind": "function", ..., "effects": ["io"], "effects_from": "extern"}
```

- `effects` is always present on a function record.
- `marks` is present when the function has any: `no_io`, `no_alloc`, `pure`,
  `assume_pure`, in that order.
- `effects_from` is present when the set was given and not computed from a body:
  `roots` (a root table row), `built-in` (an asm runtime stub), `extern`,
  `assume_pure`, or `declaration` (a prototype with no definition in this compile;
  the set is what a caller is charged).

The records cover every function the compile saw, imports included, so "which
functions of this module reach the network or allocate" is one `symbols` run and a
filter on `file`. Add the target selector to ask about another target
(`w arm64 symbols --json file.w`); the front-end flags go after the file name.

## Cost

One record of four words per function plus an open-addressing index, and one
flag test in the symbol and call emitters while a body compiles.

Self-compile (`x64 w.w`, an x64 compiler built by the AST front end, both
compiling the same tree), before and after the unit:

| Measure | Before | After | Change |
|---|---|---|---|
| Instructions executed (callgrind) | 10,443,221,070 | 10,479,701,276 | +0.35% |
| Peak resident set | 247,364 KB | 247,844 KB | +480 KB (+0.19%) |
| Wall time, best of 15 interleaved runs on a loaded machine | 3.69 s | 3.33 s | inside the noise |

## Tests

| Target | What it checks |
|---|---|
| `effects_error_test` | The `tests/effects_*_error_fixture.w` group: every violation message, under the default front end. |
| `effects_test` | `tests/effects_probe.w` through `w symbols --json` on x64, x86 and arm64, AST and streaming byte for byte; the violation fixtures give the same messages in five front-end modes; the deferred-helper table covers the helpers' bodies; the fixtures again under `--streaming`. |
| `effects_marks_test`, `effects_marks_64_test` | Marks that hold compile and run on both front ends, `--ast-required`, arm64 and wasm. |

## Adoption

Marked so far, all `@pure`: `min`, `max`, `abs`, `sign`, `gcd`, `pow`
(`lib/math.w`); `index_of`, `contains`, `isdigit`, `isalpha`, `isspace`,
`rindex_of`, `count`, `is_ascii` (`lib/str.w`); `load_be16`, `load_be32`,
`load_le16`, `load_le32` (`lib/bytes.w`); `hamming` (`lib/edit_distance.w`). No
file the seed compiles (`bin/wv2 deps w.w`) can carry a mark until the seed knows
the attribute.
