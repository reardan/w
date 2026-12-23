---
name: w-contracts-effects
description: State what a W function needs, promises and may do, and have the compiler check it — `requires`/`ensures` clauses, the effect marks `@pure`/`@no_alloc`/`@no_io`, `@must_use`, and `--overflow=trap`. Use when adding or changing a library function with a precondition, when a diagnostic is W0480-W0492, W0500-W0503 or W0520-W0526, when a program stops with `requires failed:`, `ensures failed:` or `integer overflow:`, or when choosing a mark for a function.
---

# Contracts, effect marks and checked arithmetic in W

Four checked statements about a function, each with its own doc:

| Statement | Written as | Checked | Doc |
| --- | --- | --- | --- |
| What the caller must supply | `requires <expr>` at the head of the body | At run time, on entry | `docs/projects/contracts.md` |
| What the function promises | `ensures <expr>`, with `result` | At run time, at every exit | `docs/projects/contracts.md` |
| What the function may do | `@pure`, `@no_alloc`, `@no_io` before it | At compile time (W0500-W0503) | `docs/projects/effect_marks.md` |
| That its result matters | `@must_use("reason")` before it | By `check --lint` (W0520-W0524) | `docs/projects/unused_result.md` |

`--overflow=trap` is the fifth: a build mode, not a mark
(`docs/projects/overflow_trap.md`).

## The loop

1. **Read the function's contract and effects before its body.**

   ```sh
   ./bin/wv2 symbols --json lib/window.w
   ```

   One JSON record per function. `requires` and `ensures` are arrays of
   clause texts (absent when the function has none), `effects` is the
   computed set, always present, drawn from `io`, `alloc`,
   `global_write`, `asm`, `indirect`. `marks` lists what the author
   promised. The records cover the imports too: filter on `file`.

   ```
   {"name": "window_extreme", ..., "requires": ["k >= 1"], "ensures": ["(xs.length < k) || (result.length == xs.length - k + 1)"], "effects": ["alloc"]}
   ```

   An empty `effects` means a `@pure` candidate; no `alloc` means a
   `@no_alloc` candidate; no `io` a `@no_io` candidate. `asm` or
   `indirect` means the set is "everything", and no mark can hold.

2. **Write the clauses.** They are the first lines of the body, one
   condition each, before any statement:

   ```w
   int bitset_get(bitset* b, int index):
   	requires index >= 0
   	requires index < b.size
   	return shr(b.data[index >> 5], index & 31) & 1
   ```

   Turn an `asserts(c"...", cond)` or an `if (bad): die(...)` that opens
   the body into a `requires`. Split an `a && b` into two clauses: the
   one that fails is reported with its own text. Add an `ensures` when
   the promise is short, true for every input the `requires` admit, and
   something a caller would otherwise re-check: a result range
   (`ensures result >= 0`), a length (`ensures result.length == k`), a
   shape (`ensures result.rows == a.rows`).

3. **Test a failing clause** from an ordinary test with `expect_trap`
   (it comes with `import lib.testing`). The function under test takes
   no arguments, so pass the bad input through a global or write it in
   the helper:

   ```w
   void bitset_get_out_of_range():
   	bitset* b = bitset_new(40)
   	bitset_get(b, bitset_bad_index)


   void test_bitset_preconditions_are_contracts():
   	bitset_bad_index = 40
   	expect_trap(bitset_get_out_of_range, c"requires failed: index < b.size\n  in bitset_get (")
   ```

   The report is `requires failed: <clause text as written>`, then
   `  in <function> (<file>:<line>)`, then a stack trace; exit status 1.
   A generic function is named with its instantiation,
   `deque_pop_front$int`.

4. **Choose a mark**, the strongest one the computed set allows and the
   function's meaning supports:

   | Mark | Promise | Typical use |
   | --- | --- | --- |
   | `@pure` | No I/O, no heap, no write to a global | Predicates, arithmetic, hash and checksum kernels, comparison callbacks, lookups |
   | `@no_alloc` | Does not touch the heap (`free` counts) | Anything callable from a signal handler, an allocator hook, a lock-held region |
   | `@no_io` | No system call except the allocator's | Constructors, container growth, builders that only compute |

   A mark is a promise to every caller: adding a log line to a `@no_io`
   function later is a breaking change. Mark where the promise is part
   of what the function is for, not everything that happens to be pure
   today. **Generic functions are the exception: mark them all.** A call
   of a generic function is charged from the marks on its definition,
   and an unmarked one is charged every effect, so one unmarked helper
   makes every caller `io`, `alloc` and `global_write`.

5. **Check, and read the error.**

   ```sh
   ./bin/wv2 check --json file.w
   ```

   A broken mark is W0500 (`@no_io`), W0501 (`@no_alloc`) or W0502
   (`@pure`). The message names the call that brought the effect in and
   follows it down, at most six calls:

   ```
   function 'f' is marked @no_io but calls 'log_line', which performs I/O through 'write' -> 'syscall'
   ```

   Go to the **last** name in the chain: that is where the effect
   starts. Then:

   | The chain ends at | What to change |
   | --- | --- |
   | `'syscall'`, an `extern` function, a real write | The effect is real. Move it to the caller, or drop the mark |
   | A function that plainly does none of it | It is a generic function or a prototype with no mark. Mark its definition (or the prototype) |
   | `calls generic function 'g', whose instances are compiled later...` | Same: mark `g` |
   | `'later', which is declared but not yet defined...` | Mark the prototype, or move the definition above the caller |
   | `(function-pointer call)`, `calls through a function pointer` | Every effect. No mark holds on a function that calls a callback |
   | `'__w_map_get' ... '__w_map_default_materialize'` | `m[key]` as a read may run a default factory. Use `m.get(key, fallback)` or `key in m` |
   | `the runtime helper '__w_print_cstr'` | `print`/`println` go through the print hook, a function pointer: every effect. Print in the caller |
   | `'print_error'` or a print on a failure path | Move the print and the `exit` into a helper that never returns; a call that cannot return is not an effect |
   | `'malloc'` on a line with `a[i:j]`, an f-string or a string `+` | A slice expression, an f-string and concatenation allocate |

6. **Look the code up when the message is not enough.**

   ```sh
   ./bin/wv2 explain W0500
   ./bin/wv2 explain "function 'f' is marked @pure but writes global 'hits'"
   ```

   A code or a whole message works. It prints
   `docs/diagnostics/<code>.md`: the meaning, a program that produces
   the message, the corrected program. `requires failed:` and `integer
   overflow:` are run-time reports, not diagnostics: the clause text and
   the stack trace under them say where to look.

7. **Run the importers' tests.** A new `requires` that an existing
   caller violates is a finding, not a nuisance: fix the caller if it is
   a bug, drop the clause if the precondition was wrong. Pick the
   targets with `git diff --name-only HEAD | ./bin/wtest changed`.

## Rules that bite

**Clauses**

- `requires` and `ensures` are contextual words. A line is a clause only
  at the head of the body, on its own line, when nothing named
  `requires`/`ensures` is in scope. Later in the body it is W0480; after
  a one-line body (`int f(): return 1`) it is W0490: give the function
  an indented body first.
- A clause sees the parameters and the globals. It never sees the
  body's locals, at any exit. There is no `old(e)`: an `ensures` reads a
  parameter as it is **at the exit**, so a body that assigns to its
  parameter changes what the clause compares against.
- `result` exists only in `ensures`, at the return type; a struct
  returned by value is read as `result.field`. Not in `requires`
  (W0481), not in a `void` function (W0482), and a parameter named
  `result` makes it ambiguous (W0483).
- Order at an exit: the return value is computed, `defer` statements
  run, then the `ensures` clauses, then the function returns. So a
  function that locks and defers the unlock can promise the lock is
  released.
- The value must be an integer, `bool`, `char`, enum or pointer (null
  fails). Compare a float or a struct's fields; do not pass the value
  itself (W0484).
- Not allowed on prototypes and `extern` functions (W0486), functions
  with `asm` blocks (W0485), GPU kernels (W0487) and generators (W0488).
  Put the clause on a W wrapper.
- `--contracts=off` compiles every clause away: the program is
  byte-identical to one with the clause lines blank. So a clause must
  not have a side effect, and a check that protects memory against
  **untrusted input** (a decoder, a parser, a file loader) stays an
  ordinary `if` in the body. A clause is for a caller's mistake.
- Cost: a clause that passes is a compare and a branch, about a
  nanosecond. Keep clauses cheap next to the function: no O(n) clause on
  an O(1) function, none on the innermost helper of a hot loop.
- Under `--safe` a clause only reads (no move, no write, no `refmut`
  borrow), and `result` must be a plain value, not an owner or a
  reference.

**Marks**

- The mark goes on the line before the function (after its comment), or
  on a prototype; a prototype's marks bind the definition. Marks emit no
  code.
- `@pure` allows reading globals and writing through parameters and
  local pointers. It forbids `g = v` on a global by name.
- A trap is not an effect: an index, a division, a failed clause, and
  any call of a function that never returns are allowed under every
  mark.
- A set follows the target where the sources do (`lib/__arch__/`, an
  `asm x64:` block). A mark must hold on all of them, so check a newly
  marked library file per target: `./bin/wv2 check win64 file.w`, and
  the same with `arm64`, `wasm`, `arm64_darwin` and `x86`. A function
  that opens a file is `@no_alloc` on Linux and not on win64, where the
  path is converted first.
- A generic marked `@no_io` is charged to its callers as `alloc` and
  `global_write`: there is no mark for "allocates but writes no global",
  so a `@pure` function cannot call it.
- `@assume_pure` is the unchecked escape: the body is not looked at and
  callers are charged nothing. It is for a leaf whose effect no caller
  can observe: an audited asm kernel, a foreign function known to be
  pure, a table filled once and never changed. It shows up in `symbols
  --json` as `"effects_from": "assume_pure"`. Do not use it to silence
  an error you have not understood, and not on something that allocates
  on its first call when callers rely on `@no_alloc`.
- The over-approximations, all of which make a set larger than the
  truth: a function-pointer call, an unmarked prototype or generic,
  `print`/`println`/`to_json`, `m[key]` as a read, a generator, an
  effect on a path that cannot run. Building a map or a set is `alloc`
  only.

**The seed rule.** The compiler and everything it imports is compiled by
the pinned seed, which knows none of this syntax. Before adding a
clause, an attribute or a second `_ :=` in one block to a file, check
that it is outside that graph (no output means it is safe to edit):

```sh
./bin/wv2 deps w.w | grep '^lib/window.w$'
```

Files pinned by sha256 in `compiler/safe_runtime.w` must be re-pinned
after any edit.

## `@must_use` and `_ := f()`

```w
@must_use("the lock is held only when this returns 1")
int try_lock(int* lock):
```

`./bin/wv2 check --lint file.w` reports a call statement that drops the
result of a `@must_use` function (W0521), or of any function returning
`wresult[T]`, `result` or `option` (W0520, W0522 through a pointer). Act
on the value, or say the drop is deliberate:

```w
_ := try_lock(&lock)
```

`_` is the one name `:=` may declare again in the same block. Use
`@must_use` for an `int` status, a handle that must be closed, a
try-lock: return types the rule cannot recognize by itself. It is an
error on a `void` function (W0523) or a global (W0524).

## `--overflow=trap`

```sh
./bin/wv2 --overflow=trap file.w -o out && ./out
```

The program stops with `integer overflow: <what>` on signed `+ - *`
overflow, a value that does not fit a narrower integer destination, a
shift count out of range and `INT_MIN / -1`. A constant fold that
overflows is a compile error under the flag (W0525). Say that
wraparound is intended, smallest scope first:

| Spelling | Scope |
| --- | --- |
| `wrap_add(a, b)`, `wrap_sub(a, b)`, `wrap_mul(a, b)` | One operation |
| `@wrapping` before the function | The whole body |
| `# overflow: wrap (reason)` directly after the header's `:` | The whole body; the only form a seed-compiled file may use |

An unsigned type (`uint`, `uint32`, `uint64`) is modular by definition
and never traps, and `cast(T, e)` is how an intended truncation is
written. `@wrapping` on a prototype or a global is W0526. Rebuild
existing test targets under the flag with
`W_FLAGS=--overflow=trap ./wbuild --keep-going <targets>`.

## Files to copy

| For | Copy from |
| --- | --- |
| `requires` replacing an assert, `ensures` on a length | `lib/window.w`, `lib/stats.w` |
| Index and same-size preconditions, a `@pure` data structure | `structures/bitset.w` |
| A generic container: every function marked, `requires` on pop and peek | `structures/deque.w` |
| Shape contracts on struct values, `result.field` | `lib/matrix.w` |
| A failure helper that never returns, so the checked accessors stay `@pure` | `ndx_fail` and `ndx_check` in `lib/ndarray.w` |
| Marks that hold: generics, prototypes, mutual recursion, maps | `tests/effects_marks_test.w` |
| `expect_trap` on a clause | `structures/bitset_test.w`, `tests/deque_test.w` |
| Every clause shape and return type | `tests/contract_test.w` |
| `@must_use` and the discard | `tests/lint_unused_result_fixture.w` |
| The diagnostics, one worked example each | `docs/diagnostics/W0480.md` to `W0492.md`, `W0500.md` to `W0503.md`, `W0520.md` to `W0526.md` |
