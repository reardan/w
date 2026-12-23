# Contracts: `requires` and `ensures`

Unit K1 of [rattle_gap_plan.md](rattle_gap_plan.md). A function can state
what it needs from its caller and what it promises in return, and the
compiler turns both into run-time checks:

```w
int isqrt(int n):
	requires n >= 0
	ensures result * result <= n
	ensures (result + 1) * (result + 1) > n
	int r = 0
	while ((r + 1) * (r + 1) <= n): r = r + 1
	return r
```

`isqrt(-4)` stops the program:

```
requires failed: n >= 0
  in isqrt (/…/roots.w:2)
stack trace (most recent call first):
  at __w_contract_trap (/…/structures/w_list.w:97)
  at isqrt (/…/roots.w:2)
  at main (/…/roots.w:11)
```

The first line is the clause's kind and its source text exactly as
written, the second the function and the file and line of the clause.
The exit status is 1, as for a bounds or division trap. On wasm the
report is the same two lines with no trace, as for those traps.

## The rules

| | |
| --- | --- |
| Where | Clause lines come first in a function body, before any statement. Each clause is one line; lines indented deeper than the clause continue it. In a brace body a `;` or the closing `}` outside any bracket also ends it. |
| What | One expression whose value is an integer, a `bool`, a `char`, an enum or a pointer (null fails). It may call functions. Purity is not enforced: a clause with a side effect makes the program behave differently under `--contracts=off`. |
| `requires e` | Checked once on entry, after the prologue, in the order written. It sees the parameters and the globals. |
| `ensures e` | Checked at every exit: each `return`, each `?` that propagates an error, and the end of the body. It sees the parameters, the globals and `result`. |
| `result` | In an `ensures`, the value being returned, at the function's return type: word, narrower integer, float, pointer or struct value. |
| Several clauses | Checked in source order; the first that fails is reported, with its own text. One condition per clause gives the most precise report. |
| Flag | `--contracts=on` (default) or `--contracts=off`, a whole-program option like `--div-check`; the last one on the command line wins. |

### The words are contextual

`requires` and `ensures` are not reserved. A line at the head of a
function body is a clause when all of these hold:

1. it is on a line of its own and no statement of the body precedes it;
2. its first token is `requires` or `ensures`;
3. no variable, parameter, function, type, generic or import alias with
   that name is in scope at that point;
4. the next token does not begin with `:` or `=`.

Otherwise the line is whatever it was before this unit: a call
(`requires(x)` with a function of that name), a declaration (`ensures e`
with a struct of that name), an assignment, an inferred declaration
(`requires := 1`) or a label. A program that used either word as a name
compiles and runs as before; `tests/contract_names_test.w` holds one of
each.

Rule 3 looks at what is declared *above the function*. So in a file that
defines `int requires(int x)` halfway down, functions above it may have
`requires` clauses and functions below it cannot: there the word is the
function. A generic function is decided at each instantiation, with the
names in scope there. A body that is emitted in place of a call reuses
the decision made at its definition.

The same word at statement position later in the body, or in a nested
block, with nothing of that name in scope, is a clause in the wrong
place and is diagnosed (W0480) instead of being reported as an unknown
symbol.

### `result`

`result` is bound only inside `ensures` clauses.

- It names the returned value when the function returns one. A struct
  returned by value is read through `result.field`; the clause sees the
  value the caller will receive.
- A **parameter** named `result` makes the word ambiguous, and an
  `ensures` that mentions it is rejected (W0483). Rename the parameter.
  A `requires` of the same function reads the parameter as usual.
- A **local** of the body named `result` does not matter: clauses do not
  see the body's locals at all (below).
- A **global** named `result` is hidden by the returned value in the
  `ensures` clauses of a function that returns one. In a `void` function
  there is no returned value, so `result` there is the global.
- `result` in a `requires` (W0481), or in an `ensures` of a `void`
  function (W0482), is an error unless something else of that name is in
  scope.

### What a clause can see

A clause is compiled as if it stood at the head of the body. Parameters
and globals are in scope; the locals the body declares are not, at any
exit, even when one shares a name with a global (the clause then reads
the global). This is what a caller can see, and it makes one clause mean
the same thing at every exit.

Parameters are ordinary variables, so an `ensures` sees the value a
parameter has *at the exit*. A body that assigns to its parameter
changes what the clause compares against. There is no `old(e)`.

### Order at an exit

```
return e
  1. e is evaluated
  2. the cleanups of enclosing for-loops run
  3. deferred statements run, last registered first
  4. the ensures clauses are checked, in source order
  5. under --safe, the owners the function still holds are dropped
  6. the function returns
```

The clause runs after the deferred statements because a contract speaks
about the state the caller gets back, and a deferred statement is part
of producing it: a function that takes a lock and defers the unlock can
promise `ensures lock_depth == 0`. It runs before the owners are dropped
because a clause may read through an owning parameter.

The value of `e` is captured in step 1, so a deferred statement cannot
change `result` (it can change what `result` points to).

### Where clauses are not allowed

| On | Why | Code |
| --- | --- | --- |
| A prototype (`int f(int n);`) or an `extern` function | Clauses belong to the definition, where the checks are compiled. A definition's clauses bind every caller, whether the caller saw the definition or only a prototype; there is nothing for a prototype to agree with. | W0486 |
| A function with `asm` blocks | The clause would be compiled into the portable W body only. | W0485 |
| A GPU `kernel` | No trap and no stack on the device. | W0487 |
| A `generator` | No single entry and exit. | W0488 |
| A body on the signature's line (`int f(): return 1`) | A clause is a line. | W0490 |

The other diagnostics: W0484 (the clause is not a condition), W0489 (no
expression), W0491 (tokens after the expression), W0492 (a continuation
line that is not indented deeper). Each has an entry under
`docs/diagnostics/`.

Clauses work on plain functions, struct methods (`point_move(point* p)`
called as `p.move()`), operator definitions, functions with default and
variadic parameters, generic functions (checked in each instantiation;
the report names it, `largest$int`), and functions with `defer`.

## `--safe`

Under `--safe` the ownership checker (`compiler/safe.w`) reads a clause
at the point where its check runs: a `requires` as the first event of
the body, an `ensures` at each exit after the deferred statements. Two
rules follow.

- **A clause only reads.** Passing an owner to an `own` parameter,
  assigning, incrementing and lending a value as `refmut` are rejected
  (`safe: a contract clause is read-only: it cannot move, write or
  mutably borrow`). Dereferencing an owner or a reference, indexing a
  slice and calling a function that borrows shared are fine.
- **A clause is a use.** An `ensures` that reads a parameter the body
  moved away is `safe: use of uninitialized or moved value`, reported at
  the clause.

`result` must be a plain value under `--safe`: a scalar or a record of
scalars. An owner or a checked reference has been handed to the caller
by the time the clause runs, and the checker does not track a second
name for it (`safe: 'result' in an 'ensures' clause must be a plain
value, not an owner or a reference`).

## Off

`--contracts=off` reads the clause lines and skips them. The clause
lines are still found by the rules above and the structural diagnostics
(W0480, W0481 to W0483, W0485 to W0490) are still raised, so a program
does not start compiling differently when the flag changes. The
expression itself is not parsed, so its type errors are only reported
with the checks on.

An off build is byte-identical to the build of the same source with its
clause lines emptied. `tests/contract_off_test.w` proves it: it compiles
`tests/contract_test.w` and a copy with every clause line blanked, both
with `--contracts=off`, and compares the executables on x86 and x64
under both front ends, with `--inline`, without register promotion, and
for the arm64, wasm, arm64_darwin and win64 images. The clause line is
emptied, not removed, because an executable records the line of every
statement: removing a line moves all later ones and changes bytes that
have nothing to do with contracts.

Sessions that compile and run entries in process (the REPL, `wdbg`) run
with the checks off, like the bounds and division checks.

## How it is compiled

`grammar/contract.w` holds the feature; the hooks are small.

- **Head of the body.** `function_definition` (streaming) and
  `ast_function_body` (retained) set `contract_body_pending`; the block
  that opens next consumes it and calls `contract_body_begin`, which
  reads the clause lines lexically: it skips each clause's tokens and
  records its span, text and whether it mentions `result`.
- **Checks.** A check is compiled by seeking the lexer back to the
  clause's span inside the stream being read (the file, a retained
  window, the copy of a body being inlined), parsing the expression with
  the active front end, and returning the lexer to where it was:
  once for a `requires`, once per exit for an `ensures`. The streaming
  front end emits as it parses; the retained one builds a guard node and
  lowers it (`ast_contract_guard`). `--ast-required` holds.
- **Exits.** `contract_ensures_emit` is called next to
  `defer_emit_returning` in the three exit paths (the streaming `return`,
  the lowered `return`, the `?` suffix) and at the fall-through end of
  the body's block. It saves the accumulator in a slot, declares `result`
  over that slot (a struct or safe slice is copied from the caller's
  buffer first), hides the body's locals (`sym_hide_from`/`sym_hide_to`
  in `compiler/symbol_table.w`), compiles the checks and restores the
  accumulator.
- **The trap.** The whole report is built at compile time and passed to
  the noreturn helper `__w_contract_trap(char* message)` in
  `structures/w_list.w`, next to the bounds and division helpers. Under
  `--freestanding` a failed clause stops on `ud2` unless the object
  defines the helper.

The checks follow the division check's pattern
([division_check.md](division_check.md)) so that a function with clauses
is optimized like one without:

- the trap call is a cold noreturn call: no register spill or reload
  around it, and it is not a call for the inline table, so a leaf with
  clauses is still a leaf;
- a check's bytes and tokens are left out of the body's inline budget,
  so the same functions are emitted in place of their calls with the
  checks on or off (the body carries its checks to the call site);
- the register pre-scan (`compiler/regalloc_scan.w`) recognizes clause
  lines, so a clause's first operand is not mistaken for a declaration.

Compiling a tree that has no clauses produces the same bytes as before
the unit (checked on the compiler's own sources for x86, x64 and arm64),
and `--stats` reports the same inlining and register-promotion counts.

### Cost

A `requires` on a small function is three instructions on the path that
passes: load the operand, compare, and a taken forward branch over the
cold block (the message bytes and the call).

```
mov rax,[rsp+0x10]
cmp rax,0
jge  .+0x47          ; over the message and the call to __w_contract_trap
```

Measured on a 300-million-iteration loop around `int mix(int acc, int
x)` with `requires x >= 0` (x86-64 host, best of 5, CPU time):

| Build | `--contracts=off` | on | per call |
| --- | --- | --- | --- |
| x64, called (`--no-inline`) | 504 ms | 654 ms | 0.5 ns |
| x64, emitted in place (default) | 497 ms | 763 ms | 0.9 ns |
| x86, called (`--no-inline`) | 506 ms | 745 ms | 0.8 ns |
| x86, emitted in place (default) | 499 ms | 923 ms | 1.4 ns |

The cold block is in line, so each check site carries its message
(about 60 bytes plus the file path). Moving the messages out of the hot
path is the obvious follow-up if a profile ever shows it.

The self-compile is unchanged within timing noise (x64, best of 5, CPU
time: 2.79 s before, 2.74 to 2.78 s after). The compiler's sources have
no clauses, so the cost is the head-of-body probe, one word compare per
function. Counted in instructions under cachegrind, the new compiler
compiling the old tree runs 20.426 billion against 20.385 billion for
the old compiler on the same tree, 0.2% more.

## Tooling

| Tool | What it does with clauses |
| --- | --- |
| `w symbols --json` | A function with clauses has `"requires"` and/or `"ensures"` arrays of clause texts in source order. A function without has neither field. |
| Library reference (`./wbuild library_reference`) | Prints `Requires: … Ensures: …` under the signature. |
| `bin/wfmt` | Keeps clauses on their lines and spaces the expression like any other. A `(` straight after the word keeps its spacing, because `requires(x)` may be a call. |
| `bin/wlsp` | Hover shows the clauses under the signature. |
| `tests/parser_generator/w.pg` | `contract_stmt`; both words are also in `name_token`. |
| `bin/wllvm` | Compiles with the clauses skipped (as `--contracts=off`); lowering them to IR is not done. |
| `--stats` | `contracts: checks emitted: N` when a program has any. |

## First adoption

`lib/window.w` was the first file: `window_extreme`, `window_sum` and
`window_sum_float` have `requires k >= 1` (it was an `asserts` call) and an
`ensures` for the documented result length.

The second pass put clauses on 111 functions in 20 library files, 168
`requires` and 39 `ensures`. Nearly every `requires` replaced an `asserts`,
`assert1` or `if (bad): trap` line at the head of the body, so what a caller
may pass did not change. What changed is the report (`requires failed:
<condition>`, the function and the caller's position) and that
`--contracts=off` removes the check.

| File | Functions | What the clauses say |
|---|---|---|
| `lib/matrix.w` | 31 | Shapes: `matrix_same_shape(a, b)`, `a.cols == b.rows`, `matrix_is_square(m)`, row and column indices in range; result shapes of `matrix_new`, `matrix_row`, `matrix_col`, `matrix_mul`, `matrix_block`, `matrix_hcat`, `matrix_vcat`, `matrix_linspace` |
| `structures/bitset.w` | 11 | Index in range, equal sizes for the set operations, bounds on `bitset_count` and `bitset_next_set_bit` |
| `lib/stats.w` | 9 | Non-empty input, more values than `ddof`, `q` between 0 and 1 |
| `libs/standard/time/datetime.w` | 8 | Valid calendar fields |
| `lib/tensor.w` | 7 | Rank, shape and no aliasing between output and inputs |
| `libs/standard/numeric/random.w` | 7 | Non-empty population, `k` within it, result length |
| `lib/wclock.w` | 6 | The clock is a virtual one; a step is not negative |
| `libs/standard/collections/bisect.w` | 5 | `lo` and `hi` within the list; the result lies between them |
| `structures/deque.w`, `structures/heap.w` | 4 each | Pop and peek need an element; `heap_from_list` keeps the length |
| `libs/standard/collections/lru.w` | 4 | The cache was built for this kind of key |
| `lib/time.w` | 4 | `time_utc_from_unix` takes a timestamp from 1970 on; result ranges |
| `lib/rand.w` | 3 | `rand_below(n)` needs `n > 0` and returns `0 <= result < n` |
| `lib/ndarray.w`, `lib/mnist.w`, `lib/result.w`, `libs/standard/collections/itertools.w` | 1 each | Positive extents, rank 3, `result_expect` on an ok value, `n >= 1` |
| `lib/bytes.w`, `lib/edit_distance.w`, `lib/rle.w` | 4 | `ensures` only |

Each of these files' tests has an `expect_trap` test for one of its clauses.

What was left as a check in the body, and why:

| Kept | Why |
|---|---|
| `matrix_at`, `matrix_set`, the `ndx_*` accessors | The innermost accessors. Their checks stay ordinary code, so `--contracts=off` does not turn an out-of-range index into a read of the wrong cell, and their callers' clauses are stated in terms of shapes instead |
| `deque_get`, `deque_set` | The trap prints the index and the length. A clause can only print its own text |
| Parsers and decoders (`inflate`, `json`, `protobuf`, the `formats` tree) | The input is not the caller's to promise. A malformed message is an error return or a trap that must not be switched off |
| Everything in `bin/wv2 deps w.w` | The pinned seed does not parse the clauses |

The rule the pass followed: a `requires` is for what the **caller** controls
(an index, a shape, emptiness, a mode the structure was built with), an
`ensures` for a result property short enough to read as documentation. A
condition that depends on data from outside the program is not a contract.

No existing caller broke a new clause: 707 programs that import the changed
files compile, and the tests of those that run on the build host pass.
## Left out

- **`old(e)`**: the value of an expression on entry, for `ensures`
  clauses such as `ensures result == old(*counter) + 1`. It needs a
  saved copy per `old` and a rule for what may be copied.
- **Struct invariants**: a condition checked whenever a method returns.
- **Compile-time refutation**: `isqrt(-4)` with a literal argument could
  be rejected by the compiler. Today every clause is checked at run time
  only.
- **Purity**: unit F1 adds effect marks; once they exist a clause can be
  required to be free of writes outside `--safe` too.
- **`result` of an owner or reference type under `--safe`**, and clauses
  in the LLVM back end.

## Tests

| Target | Covers |
| --- | --- |
| `contract_test`, `contract_64_test`, `contract_test_arm64`, `contract_test_wasm` | Passing contracts on every function shape and return type; failing ones through `expect_trap`; also built `--streaming`, `--ast-required`, `--inline`, `--no-regs --no-inline`, `--contracts=off`, and compiled for arm64_darwin and win64 |
| `contract_names_test`, `contract_names_64_test`, `contract_names_test_arm64` | The words as function, variable, parameter, field and type names |
| `contract_trap_test`, `contract_trap_x64_test`, `contract_trap_arm64_test`, `contract_trap_wasm_test` | The report, the stack frame and exit status 1 for each kind of failing clause; `inspect --disasm` for the check and its absence |
| `contract_off_test`, `contract_off_64_test` | Byte identity of `--contracts=off` |
| `contract_safe_test`, `contract_safe_x64_test` | Clauses under `--safe`, passing and trapping |
| `contract_error_test` | Every diagnostic, the `--safe` ones included |
| `window_test`, `wfmt_test`, `wlsp_test`, `library_reference_test`, `diagnostics_test` | Adoption and tooling |
