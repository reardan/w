# Division checks (`--div-check`)

Unit K3 of [rattle_gap_plan.md](rattle_gap_plan.md). Integer division by
zero used to do something different on every target: SIGFPE with exit
status 136 and no message on x86 and x64, a silent `0` (and `a % 0 == a`)
on arm64, a host trap on wasm. `INT_MIN / -1` was SIGFPE on the x86
family, a trap on wasm and `INT_MIN` on arm64. The compiler now emits an
explicit check, the way `--bounds=on` does for indexing, so both cases
have one behaviour everywhere.

## Behaviour

| Case | `--div-check=on` (default) | `--div-check=off` |
| --- | --- | --- |
| `a / 0`, `a % 0`, `a /= 0`, `a %= 0`, signed or unsigned | `division by zero` and a stack trace on stderr, exit status 1 | x86, x64: SIGFPE (exit 136). arm64: `0`, and `a % 0 == a`. wasm: host trap |
| `INT_MIN / -1` | `INT_MIN` (the negation wraps) | x86, x64: SIGFPE. arm64: `INT_MIN`. wasm: host trap |
| `INT_MIN % -1` | `0` | x86, x64: SIGFPE. arm64, wasm: `0` |
| Any other operands | Unchanged | Unchanged |
| A divisor that is a constant other than 0 and -1 | No check: the bytes the compiler emitted before the unit | The same bytes |

The report has the shape of the bounds trap's:

```
division by zero
stack trace (most recent call first):
  at __w_div_trap (/…/structures/w_list.w:85)
  at case_div (/…/tests/div_trap_fixture.w:92)
  at main (/…/tests/div_trap_fixture.w:158)
```

The first frame below the helper is the function that divided, at the
line of the division. On wasm the message and the exit status are the
same and there is no trace, as for a bounds trap there. A division
inlined into its caller reports the caller's frame.

`INT_MIN` is the most negative value of the word. A narrower signed
operand is widened to the word before it is divided, so on a 64-bit word
an `int32` holding -2³¹ divided by -1 gives 2147483648, and -2³¹ again
once it is stored back into an `int32`: the same value the 32-bit targets
produce.

A constant zero divisor inside a function body (`x / 0`) still compiles,
as it did, and reaches the trap when it runs. Constant expressions
(global initialisers, `const`, enum values) reject it at compile time as
before.

## The flag

`--div-check=on|off`, default on, listed beside `--bounds` in `w --help`
and the usage lines. It is whole-program: it may stand anywhere on the
command line, the last occurrence wins, and it covers the auto-imported
runtime as well as the inputs (`--bounds` is positional and never reaches
the runtime). That is what makes off exact: `--div-check=off` produces the
bytes the compiler produced before the unit for the same sources, on every
target.

## What is emitted

The four division emitters in `code_generator/x86.w` (`alu_idiv`,
`alu_imod`, `alu_udiv`, `alu_umod`) are the only places integer division
is emitted, for both front ends (`grammar/multiplicative_expr.w` and
`grammar/expression.w` for the streaming one,
`code_generator/expression_ast.w` for the AST one) and for the function
record and tile host emitters. Each asks `div_guard` what the divisor in
the accumulator needs:

- **bit 0, the zero check.** `div_zero_check` opens a control region,
  branches around it when the accumulator is non-zero and calls
  `__w_div_trap` (`div_trap_call`, `grammar/postfix_expr.w`), the same
  structure as the bounds check and so the same on x86, x64, arm64 and
  wasm.
- **bit 1, the divisor -1** of a signed division. x86 and x64:
  `cmp ebx,-1 ; jne +N ; neg eax ; neg ebx` ahead of `cdq ; idiv ebx`, so
  the division that runs is the negated dividend by 1, which cannot
  fault, and the quotient and remainder fall out of the same `idiv`.
  wasm: `$ax == -1 ? 0 - $cx : $cx / $ax` for the quotient
  (`wasm_idiv_guarded`); `i32.rem_s` already yields 0. arm64: nothing,
  `sdiv` and `msub` compute exactly this.

On x64 a checked signed division is

```
test rax,rax
jne  ok
call __w_div_trap
ok:
mov  rbx,rax
pop  rax
cmp  rbx,-1
jne  divide
neg  rax
neg  rbx
divide:
cqo
idiv rbx
```

`div_guard` returns 0 when the divisor was materialized as a constant by
the instruction just emitted and is neither 0 nor -1 (the immediate notes
of the x86 family and arm64, the wide-constant note on x64, and a new
`wasm_const_note_*` pair on wasm), when `--div-check=off` is given, and
for GPU kernel code (`grammar/kernel_decl.w` switches the mode off around
a kernel, as it does `bounds_mode`). The emitters then run their old
paths unchanged.

`__w_div_trap` is in `structures/w_list.w` beside `__w_bounds_trap`, so
every program that links the runtime has it, including ones that define
their own `_main`. Code compiled before the runtime defines the helper
declares it as an undefined global and is patched when the definition
arrives, like the bounds helpers.

### Where the INT_MIN / -1 policy lives (for K2)

`div_minus_one_x86` (the `neg eax ; neg ebx` arm) and the `then` arm in
`wasm_idiv_guarded` are the two places that decide what `INT_MIN / -1`
does. Under K2's `--overflow=trap` each becomes a compare of the dividend
against `INT_MIN` and a trap call; arm64 then needs the guard bit set as
well, which is one condition in `div_guard`. The x86 arm is length-patched
(`jne rel8`), so it can hold any sequence up to 127 bytes.

## The optimizer

- **Inlining.** The inline table decides by a body's code bytes and by
  whether it emitted a call that returns. `div_trap_call` counts its call
  instruction in `inline_noreturn_calls`, and the guard and trap bytes are
  left out of the body's byte count (`inline_exclude_bytes`,
  `compiler/inline_table.w`), so a small function that divides is inlined
  exactly where it was before. Without that, a 30-byte body such as
  `return a % n` grows past the 40-byte default budget and stops being
  inlined in loops.
- **Register promotion.** The trap call is on a path that never returns,
  so `call_noreturn_cold` makes `regalloc_call_spill` and
  `regalloc_call_reload` emit nothing around it. A loop that owns
  registers pays `test ; jne ; call` per division and no moves.
- **Expression parks.** Opening the control region spills a left operand
  parked in a register to the stack (`push` before the check, `pop` in
  place of the `mov` the division did). `--stats` shows it: the
  self-compile's `spilled` count goes from 3742 to 3839, and every
  regalloc, ivopt and inline count is the same with the check on and off.

## Where the check is absent

- `--div-check=off`.
- **GPU kernels** (PTX): off, like bounds checks.
- **REPL and debugger sessions.** `bin/repl`, `bin/wdbg` and the addon
  host compile entries in process without going through the driver's
  option reset, so `div_check_mode` is 0 there, as `bounds_mode` is. A
  division by zero in an entry is still the hardware fault the session
  already catches and rolls back (`runtime fault: SIGFPE`); calling the
  helper would exit the session instead.
- **`--freestanding` objects** (x64) have no runtime to print with. The
  check stays and a zero divisor stops on `ud2`, as a failed bounds check
  does, unless the object defines `__w_div_trap()` above the code that
  divides. The -1 guard is unaffected.
- **`bin/wllvm`**, the LLVM emitter in `tools/wllvm_emit.w`, is a separate
  back end and still models the old x64 behaviour (a zero divisor and
  `INT_MIN / -1` raise SIGFPE). Bringing it in line is a follow-up.

## Cost

The compiler compiling itself for x64, with the base compiler's output
and the `--div-check=off` output of the new one byte-identical, so the
two columns differ by the checks alone:

| Self-compile, x64 (`w.w`) | `--div-check=off` | `--div-check=on` |
| --- | --- | --- |
| Output size | 4,075,528 bytes | 4,079,624 bytes (+0.10%) |
| `.text` | 2,353,642 bytes | 2,355,845 bytes (+2,203) |
| Instructions executed by that compiler compiling `w.w` (callgrind) | 10,330,630 k | 10,332,552 k (+0.019%) |
| CPU time, best of 15 | 1.72 s | 1.72 s |

Against the tree before the unit, `bin/wv3_64` goes from 4,067,288 to
4,079,624 bytes (+0.30%) and `bin/wv3` from 3,459,052 to 3,467,268
(+0.24%); two thirds of that is the unit's own compiler source.

The benchmark corpus (`bin/wbench --programs`, `tests/bench/`) divides
only by constants, in its own code and in the runtime paths it uses, so
no check runs in it: the instruction counts of sum, sieve, sha256_1m,
inflate_corpus, regex_backtrack, matmul_256 and strcmp_sort are
identical to the last digit on x86 and x64, the executables are the same
size, and map_ops and siphash_keys move by their usual run-to-run
±0.1%.

The worst case is a loop that does nothing but divide by a run-time
value (20 million signed and 20 million unsigned `/` and `%` pairs):
3 more instructions per division on x86 and 4.5 on x64 (+17% and +30%
instructions executed), and the same wall time to within noise (160 ms
against 160 ms on x86, 293 ms against 295 ms on x64), because the
division itself is what costs.

## Limits

- On arm64 and wasm a divisor read from a `const` global or an enum
  constant is loaded from memory (only the x86 family folds those reads
  into immediates), so it is checked like a variable: one `cbnz` on the
  path taken. Literals, `sizeof` and folded constant expressions carry
  no check on any target.
- `x / -1` with a literal -1 keeps the run-time compare on the x86 family
  and wasm instead of becoming a plain negation.

## Tests

- `tests/div_trap_fixture.w` owns four targets: `div_trap_test` (x86, in
  `tests`), `div_trap_x64_test`, `div_trap_arm64_test` (qemu) and
  `div_trap_wasm_test`. Each runs every case (`/`, `%`, unsigned `/` and
  `%`, `/=`, `%=`, a literal zero, a callee inlined in a loop, a loop
  with promoted registers) and asserts the message, the frame and exit
  status 1. The x86 and x64 targets also run the streaming front end,
  assert through `inspect --disasm` that a checked division has the check
  and that a constant divisor and the `--div-check=off` build have none,
  and that the off build still dies on the signal.
- `tests/div_check_test.w` (x86, x64, arm64, wasm, and a compile-only
  `arm64_darwin` twin) asserts the values: `INT_MIN / -1` and
  `INT_MIN % -1` for the word, `int32` and `int16`, through `/=` and
  `%=`, with a literal -1, inside a promoted loop and an inlined callee,
  and that constant divisors agree with checked ones.
- `tests/object_file_test.w`: the `--freestanding` stop and a
  program-defined `__w_div_trap`.
- `tests/crash_null_deref_fixture.w.wbuild` builds
  `tests/crash_div_zero_fixture.w` with `--div-check=off`: that fixture
  exists for the crash reporter's SIGFPE path.
