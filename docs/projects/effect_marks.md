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
| `__w_hash_seed_init` of `structures/hash_table.w` | `alloc` only, although it calls `getrandom` once and caches the seed in globals. It is what the first `map` or `set` of a process runs, so building a table is `alloc` ([the decision](#the-hash-seed)) | `effects_root_bits` |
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
- **Generators are every effect**: the body runs through the context switch.
- **`free` is `alloc`.**
- **An effect on a path that cannot run still counts.** The analysis does not
  evaluate conditions.

- **A generic function marked `@no_io` is `alloc` and `global_write`** to its
  callers. A call of a generic is charged from its marks, and there is no mark for
  "allocates, writes no global".
- **A print on a failure path is I/O** unless the path is a function that never
  returns. Write `if (bad): fail(...)` with a `fail` that ends in `exit`, not
  `if (bad): print_error(...)` followed by an assert.

What the set does not see:

- **A store through a pointer is not a global write**, even when the pointer holds
  a global's address (`int* p = &g; *p = 1`), and neither is a store through a
  parameter. `global_write` means "assigns to a global by name".
- **A call that never returns is not charged** (see [Rules](#rules)).
- **`@assume_pure` and the root tables are taken on trust.** Two rows make
  `@no_io` weaker than "no system call": the allocator reaches `mmap`, and the
  first table built draws the hash seed with `getrandom`. Both are behind `alloc`,
  so a function with an empty set, or with `@no_io` and `@no_alloc` together,
  makes no system call at all.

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

The first marks, all `@pure`, went onto `min`, `max`, `abs`, `sign`, `gcd`, `pow`
(`lib/math.w`); `index_of`, `contains`, `isdigit`, `isalpha`, `isspace`,
`rindex_of`, `count`, `is_ascii` (`lib/str.w`); `load_be16`, `load_be32`,
`load_le16`, `load_le32` (`lib/bytes.w`); `hamming` (`lib/edit_distance.w`). No
file the seed compiles (`bin/wv2 deps w.w`) can carry a mark until the seed knows
the attribute.

## First adoption

The second pass marked 223 functions in 29 library files outside the seed's
graph: 178 `@pure`, 41 `@no_io`, 4 `@no_alloc`. 70 of them are on generic
definitions, where the mark is not a choice (below); the other 153 are promises
made on purpose.

| Where | Marked |
|---|---|
| Generic containers: `structures/deque.w`, `structures/heap.w` | Every deque function; the heap functions that never call the comparator |
| `structures/bitset.w` | Everything: `@pure` apart from construction and `bitset_free` |
| Generic cores: `lib/ndarray.w` (`ndx_*`), `lib/result.w`, `lib/array.w`, `lib/ptr.w`, `pairwise_into`/`batched_into` | Every generic function, so that the non-generic callers are computed exactly |
| Numeric code: `lib/matrix.w`, `lib/stats.w`, `lib/rand.w` | In-place arithmetic, predicates, accessors and reductions `@pure`; allocating arithmetic `@no_io` |
| Calendar and clock: `lib/time.w`, `lib/wclock.w`, `libs/standard/time/datetime.w` | Calendar arithmetic, predicates and comparisons `@pure`; `time_now`, `time_now_parts`, `time_monotonic_ms`, `sleep_ms` `@no_alloc` |
| Search and lookup: `bisect.w`, `lru.w` (`lru_peek`, `lru_contains`), `lib/byte_map.w` | `@pure` |
| Checksums, hashes and comparisons: `adler32_update`, `crc32_update`, `bytes_hash_stable`, `bytes_hash_seeded`, `bytes_compare`, `hmac_equal`, `secrets_compare_digest`, `uuid_compare`, `ip_address_compare`, `checked_add`/`sub`/`mul`, ... | `@pure` (`crc32_*` is `@no_io`: it fills its table on first use) |

`.cursor/skills/w-contracts-effects/SKILL.md` is the working procedure.

### What the computed sets say

`w symbols --json` over every library file that compiles on its own and is
neither in the seed's graph nor a per-target runtime file (x64; a generic
function is counted once per instance the file itself creates):

| Tree | Files | Functions | Empty set | Allocate, no I/O | Do I/O | Only write a global | Every effect through `indirect` | `asm` |
|---|---|---|---|---|---|---|---|---|
| `lib` | 105 | 2484 | 1191 (48%) | 386 (16%) | 428 (17%) | 27 | 452 (18%) | 0 |
| `structures` | 7 | 50 | 24 (48%) | 19 (38%) | 4 (8%) | 0 | 3 (6%) | 0 |
| `libs/standard` | 183 | 5710 | 1872 (33%) | 1650 (29%) | 718 (13%) | 16 | 1454 (25%) | 0 |
| `libs/extras` | 167 | 3230 | 970 (30%) | 1415 (44%) | 541 (17%) | 4 | 300 (9%) | 0 |
| `libs/wgrind` | 18 | 174 | 104 (60%) | 10 (6%) | 50 (29%) | 0 | 10 (6%) | 0 |
| `libs/x` | 3 | 25 | 11 (44%) | 10 (40%) | 2 (8%) | 0 | 2 (8%) | 0 |
| All | 483 | 11673 | 4172 (36%) | 3490 (30%) | 1743 (15%) | 47 | 2221 (19%) | 0 |

A third of the library is pure as written and another third only allocates. One
function in five is "every effect" because a function pointer is somewhere below
it: a callback parameter, a comparator, `println`, a default-factory map read.

On the 11,495 functions that exist both before and after this pass, the number
whose set contains `io` fell from 1,945 to 1,693 and the empty sets rose from
4,065 to 4,154. None of that came from changing what a function does. 109 came
from the hash-seed root, the rest from marks on generic functions and one
failure helper.

### What blocked a mark

| Blocker | What it cost | What to do |
|---|---|---|
| **An unmarked generic function** is charged every effect | The largest single cause. `lib/ndarray.w` had 70 of 113 functions at `io`, `alloc`, `global_write` and 30 at `indirect` only because the `ndx_*` core was unmarked; `lib/ndarray64.w` 38; every function returning `wresult[T]` through `lib/result.w` | Mark every generic function. Done for the files above |
| **Generics in seed-compiled files** cannot be marked yet | `list_free`, `map_free` and `list_remove_at` of `lib/container.w` keep 116 functions at `io`, among them `stats_quantile`, `stats_median`, `stats_mode`, `random_sample` and `matrix`'s decompositions | Mark the three after the seed bump of gate G2. With the hash-seed root in place that clears 241 functions in all |
| **A print on a failure path** | `ndx_check` printed the caller's name and then asserted, so all 30 checked accessors and ops of `lib/ndarray.w` were `indirect` | Moved the print into `ndx_fail`, which never returns |
| **`m[key]` as a read**, **`println`**, **a comparator or callback** | `heap_push`, `heap_pop` and the `*_by`/`*_key` searches of `bisect.w` call a comparator; no mark is possible | Left unmarked. A comparator type that carries a mark would be the fix; it is not designed |
| **A memo table** | `crc32_update` fills a 256-entry table on first use (`alloc`, `global_write`), so it is `@no_io`, not `@pure` | `@assume_pure` on `crc32_table` was considered and not used: the first call does allocate, and a caller that relies on `@no_alloc` would be misled |
| **A target** | `secrets_token_bytes` allocates nothing on Linux and converts a path on win64 | Not marked. Check a mark on every target (`w check win64 file.w`) |

Two things the marks found that reading had not:

- A slice expression allocates. `ndx_sub` is documented as a view "without
  copies", and `a.data[i0 * a.s0 : i1 * a.s0]` shares the buffer but calls
  `malloc` for the `{data, length}` header, which nothing frees. It is marked
  `@no_io` with a comment. Slices of `T[]` values should not need the heap.
- The chain in a message stops at an unmarked generic without saying so:
  `calls 'matrix_free', which performs I/O through 'array_free'`, where
  `array_free` does no I/O. Only a direct call gets the sentence about generic
  instances. [W0500](../diagnostics/W0500.md) now explains how to read that
  ending; the message itself could say `(unmarked generic)`.

### The hash seed

Until this pass, building a map or a set was `io` and `global_write` as well as
`alloc`: the first table of a process calls `__w_hash_seed_init`, which draws
eight bytes with `getrandom` and stores them in two globals.
`__w_hash_seed_init` is now a trusted root that is `alloc` only.

The numbers, from the same 11,495 functions:

| | Functions that lose `io` |
|---|---|
| The root alone, today | 109, in 47 files (69 become `alloc`, 40 `alloc` and `global_write`). `counter.w` 8, `raft.w` 7, `lru.w` 3, the ORM's auth and session layers 30 |
| Marking `lib/container.w`'s three generics alone (possible after the seed bump) | 116 |
| Both | 241 |

In the files marked in this pass the root decided three functions (`lru_new`,
`lru_int_new`, `lru_alloc`) and two more wait on `map_free`
(`stats_mode_int`, `stats_mode`). The case rests less on that count than on what the charge
meant: any function that builds a table to do its work (deduplicate, count,
index) could not be `@no_io`, and neither could anything above it, although the
draw happens once per process, blocks on nothing (`GRND_NONBLOCK`), opens no
descriptor, falls back to address bits when it fails, and cannot be observed:
maps iterate in insertion order. The allocator's row is the precedent, and it
is the larger exception, since `malloc` reaches `mmap` on any call.

What it changes: `@no_io` is "no system call other than the allocator's and
the one-time draw of the hash seed". Both exceptions are behind `alloc`.

What compile-time evaluation (unit S1) should rely on: the **empty set**, which
is what the plan already names ("functions whose effect set is empty"). A
function with an empty set allocates nothing, so it reaches neither exception
and makes no system call. `@no_io` alone was never enough for S1, because an
allocating function reaches `mmap`; an interpreter that wants to run allocating
functions at compile time must supply its own allocator and its own seed, and
should then key on `alloc` being the only member, not on the mark.
