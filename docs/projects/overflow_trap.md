# Overflow checks (`--overflow=trap`)

Unit K2 of [rattle_gap_plan.md](rattle_gap_plan.md). W integers wrap: a
signed `+`, `-` or `*` that leaves the word, a store into a narrower
type and a shift by too large a count all produce a value silently, and
a different one on a 32-bit and on a 64-bit word. `--overflow=trap` is a
build mode that stops the program at those points instead, the way
`--bounds=on` stops at a bad index and the division check stops at a
zero divisor. The default, `--overflow=wrap`, is the language as it was:
the compiler emits the bytes it emitted before the unit.

## Behaviour

| Case | `--overflow=wrap` (default) | `--overflow=trap` |
| --- | --- | --- |
| Signed `+ - *`, `+= -= *=`, `++ --` whose result leaves the word | wraps | `integer overflow: add`, `subtract` or `multiply` |
| Unary minus of the word's minimum | the minimum again | `integer overflow: negate` |
| A computed value stored into a narrower integer type that cannot hold it (assignment, initializer, argument, return value, field, element, container element) | truncates | `integer overflow: value does not fit the destination type` |
| A shift (`<< >> <<= >>=`) whose count is negative or not below the word's width | the hardware masks the count | `integer overflow: shift count out of range` |
| The minimum value `/ -1` or `% -1` | the minimum, remainder 0 ([division_check.md](division_check.md)) | `integer overflow: division of the minimum value by -1` |
| Arithmetic on `uint`, `uint32`, `uint64` | wraps | wraps |
| `wrap_add(a, b)`, `wrap_sub(a, b)`, `wrap_mul(a, b)` | wraps | wraps |
| A function marked `@wrapping` or `# overflow: wrap` | wraps | wraps |
| `cast(T, e)` | truncates | truncates |
| Pointer arithmetic, index scaling, the hidden counter of `for i in range(n)` | wraps | wraps |
| `+ - *` or unary minus of constants that the compiler folds and that overflow | folds to the wrapped value | compile error W0525 |

Every trap prints its message and a stack trace on stderr and exits with
status 1, exactly like the bounds and division traps:

```
integer overflow: add
stack trace (most recent call first):
  at __w_overflow_trap_add (/…/structures/w_list.w:99)
  at case_add (/…/tests/overflow_trap_fixture.w:228)
  at main (/…/tests/overflow_trap_fixture.w:361)
```

The first frame below the helper is the function that overflowed, at the
line of the operation. On wasm the message and the exit status are the
same and there is no trace, as for the other traps there. Arithmetic
inlined into its caller reports the caller's frame.

### Arithmetic happens in the word

W widens every operand narrower than the word before it computes
([language_reference.md](../language_reference.md#arithmetic)), so the
arithmetic check is a check of the **word**: 32 bits on x86 and wasm, 64
bits on x64 and arm64. A narrower type is caught where its value is
stored. On a 64-bit word

```w
int32 a = 2147483647
int32 b = a + 1
```

computes 2147483648 exactly and traps at the store into `b` with `value
does not fit the destination type`; on a 32-bit word `int32` is the word
and the add itself traps with `integer overflow: add`. Either way the
program stops at that line. An expression that overflows `int32` on the
way but is stored into a 64-bit `int` (`int c = a + 1`) is 2147483648 on
x64 and a trap on x86, as it was 2147483648 and -2147483648 before: the
flag does not make the word sizes agree, it makes the 32-bit wrap
visible.

An operand is *signed* for this purpose when it is an untyped constant,
`int`, `char`, `byte`, `int8`..`int64`, `bool`, an enum, or `uint8` or
`uint16` (which widen to a non-negative `int`). An operation is checked
when both operands are signed. It wraps when either operand is an
unsigned word type (`uint`; `uint64`; and `uint32`, which is the
unsigned word on the 32-bit targets and therefore wraps on the 64-bit
ones too), a pointer or the untyped `pointer` word, or a float.

### The narrowing store

`coerce()` (grammar/promote.w) is the one place both front ends convert
a value to the type of its destination, so the check is there: every
assignment, initializer, argument, return value, field and element
store, and the element of a built-in `list`/`map`/`set`, whose value is
coerced to the element type where the store is written.

| Destination | Accepts | Notes |
| --- | --- | --- |
| `int8`, `int16`, `int32` (narrower than the word) | its signed range | |
| `uint8`, `uint16` | `0 .. 2^N - 1` | a negative value traps |
| `char`, `byte` | `-128 .. 255` | W's raw byte types take both readings of a byte, as their literals do |
| `uint32` on a 64-bit word | anything (truncates) | it is the wrapping unsigned word of the 32-bit targets |
| `bool`, enums, floats, pointers, word-sized integers | not checked | |

Not checked: an explicit `cast(T, e)`, which is how an intended
truncation is written; a bare literal (the compiler already rejects one
that does not fit its destination);
a source whose type already guarantees the value fits (`int8` into
`int16`, `uint8` into `int16`, a `char` or `byte` into any other 1-byte
type: the same byte); and the arms of a conditional expression, which
are converted to a common type without a store. A float converted to a
narrow integer is checked after the conversion.

One idiom this catches by design: `char` is signed, so `c ^ 128` on a
byte with its top bit set is below -128 and no longer a byte. Write
`cast(char, c ^ 128)` or mask with `& 255`.

### Shifts

Every shift is checked, whatever the type of its left operand: a count
outside `0 .. width-1` is a bug on every target, and the three back ends
mask it differently. A constant count within the word costs nothing. A
constant count outside the word is **not** a compile error, because
`if (__word_size__ == 8): x = y << 40` is how W code selects by target
and that branch is never run on a 32-bit word; it compiles to the check
and traps if it is reached. The shifted value is not checked: `1 << 63`
is the word's minimum, as before.

### Constant expressions

On x86 and x64 the back end folds an operator whose operands are both
constants. Under `--overflow=trap` a fold of `+`, `-`, `*` or unary
minus that overflows the target word is a compile error
([W0525](../diagnostics/W0525.md)): the operation would trap whenever it
ran. The intrinsics, unsigned operands and wrapping functions fold as
before. Two limits: the arm64 and wasm back ends do not fold, so the
same expression compiles there and traps when it runs; and on a 64-bit
word a product with an operand outside 32 bits is not folded under the
flag and is checked at run time instead. Global initialisers, `const`
values and enum values are checked by the front end in 32-bit arithmetic
in every mode, as before.

## The flag

`--overflow=wrap|trap`, default `wrap`, listed beside `--div-check` in
`w --help` and the usage lines. Like `--div-check` it is whole-program:
it may stand anywhere on the command line, the last occurrence wins, and
it covers the auto-imported runtime and every imported module as well as
the inputs. `check` accepts it (W0525 is reported there). REPL and
debugger sessions do not take it.

## Saying that wraparound is intended

Hashes, checksums, random number generators and multi-word arithmetic
wrap on purpose. Four spellings, from the smallest scope to the largest:

1. **`wrap_add(a, b)`, `wrap_sub(a, b)`, `wrap_mul(a, b)`**: one
   operation that wraps at the word in every build mode. They are
   compiler intrinsics like `mul_hi` and `add_carry`
   (grammar/limb_builtin.w): two arguments, an `int` result, no call, the
   same `add`/`sub`/`imul` instruction the operator emits. A user
   function of the same name defined earlier replaces them, as for the
   other built-in helpers.
2. **An unsigned type.** `uint` arithmetic is modular by definition.
   `uint32` is modular at 32 bits on every target, which is what most
   hash functions want (lib/sha256.w, the runtime's SipHash).
3. **`@wrapping`** in front of a function, generic function or generator
   definition: none of the four checks is compiled into its body. In
   front of anything else, or of a prototype, it is an error
   ([W0526](../diagnostics/W0526.md)).
4. **`# overflow: wrap`** as a comment directly after the `:` that ends
   the definition's header, on the same line; anything may follow it, and
   a reason should:

   ```w
   int sha256_mask32(): # overflow: wrap (2^32 - 1 wraps to -1 in a 32-bit word)
   ```

   It means exactly what `@wrapping` means. It exists because the
   compiler's own sources and the runtime are compiled by the pinned
   seed, which does not know the attribute; those sources use only this
   form. The tokenizer recognises it (compiler/tokenizer.w,
   `overflow_comment_scan`); a comment anywhere else, including on the
   line below, marks nothing.

**The inliner.** The mode is a property of the function whose source the
arithmetic is written in, wherever the code ends up. A `@wrapping` callee
inlined into a checked caller still wraps, and a checked callee inlined
into a `@wrapping` caller still traps (compiler/inline_table.w records
the callee's mode with its body; tests/overflow_trap_test.w covers both
directions). A generic function is instantiated with the mode of its
definition.

## What is emitted

One check kind per helper, so a call site passes no argument and the
trace shows which check failed. The helpers are in
structures/w_list.w, beside `__w_bounds_trap` and `__w_div_trap`:
`__w_overflow_trap_add`, `_sub`, `_mul`, `_neg`, `_narrow`, `_shift`,
`_div`. Each check is a short forward branch over a call that never
returns; the call saves no loop-owned register and spills no parked
operand, and its bytes are left out of the inliner's size budget, so the
checks do not change what is inlined.

| Check | x86 / x64 | arm64 | wasm |
| --- | --- | --- | --- |
| `+ -` | the operator, then `jno` | `adds` / `subs`, then `b.vc` | signs of operands and result compared |
| `*` | `imul`, then `jno` | `smulh x10` + `mul`, `cmp x10, x0, asr #63`, `b.eq` | the product in `i64`, compared with its own low half sign-extended |
| unary `-` | `neg`, then `jno` | `negs`, `b.vc` | operand compared with the minimum |
| narrowing, signed | `movsx ebx, al/ax` (`movsxd`), `cmp ebx, eax`, `je` | `sxtb/sxth/sxtw x9`, `cmp`, `b.eq` | shift left and arithmetic right, compare |
| narrowing, unsigned | `cmp eax, 2^N-1`, `jbe` | `lsr x9, x0, #N`, `cbz` | unsigned compare |
| narrowing, `char`/`byte` | `lea ebx, [eax+128]`, `cmp ebx, 383`, `jbe` | `add x9, x0, #128`, `cmp x9, #383`, `b.ls` | add 128, unsigned compare with 383 |
| shift count | `cmp eax, width-1`, `jbe` | `cmp x0, #width-1`, `b.ls` | unsigned compare |
| minimum `/ -1` | `jno` after the `neg` of the division check's -1 arm | `negs x10, x9`, `ccmn x0, #1, #0, vs`, `b.ne` | dividend compared with the minimum in the -1 arm |

All four items are implemented on all four back ends (x86, x64, arm64,
wasm; win64 and `arm64_darwin` share the x64 and arm64 emitters). GPU
kernel code (the PTX back end) is never checked.

On x86 and x64 the check costs 7 bytes and one never-taken branch after
an operation that is otherwise unchanged: the store folds that turn
`i = i + 1` into `add r, 1` and `x += n` into `add [mem], reg` still
apply, with the `jno` behind the folded instruction
(`regalloc_reg_store`, `mem_store_compound`). Register promotion is
unaffected (`--stats` reports the same number of loops owning registers
with and without the flag). The induction-variable rewrite
(compiler/ivopt.w) is switched off under the flag: it replaces `i * k`
by a running sum, which would move the overflow to a different
iteration.

The minimum-division check does not depend on `--div-check`:
`--div-check=off --overflow=trap` still traps on the minimum divided by
-1.

A `--freestanding` object has no runtime: a failed check stops on `ud2`,
as a failed bounds or division check does there, unless the object
defines the check's helper above the code.

## The runtime and the compiler under the flag

The flag is whole-program, so the runtime and the libraries are compiled
with the checks too. Functions whose arithmetic wraps on purpose carry
the comment form. What had to be marked or changed for the compiler to
build and run under the flag, with a 64-bit and a 32-bit host word:

| File | Function | Why |
| --- | --- | --- |
| structures/hash_table.w | `__w_hash_sip`, `__w_hash_word`, `__w_hash_probe`, `__w_hash_table_find`, `__w_hash_table_rehash`, `__w_map_insert_slot` | hash mixing; `hv + hv` exceeds a 32-bit word |
| structures/w_list.w | `__w_size_add` | the wrapped sum is the overflow test |
| structures/w_list.w | `__w_list_store_word` | stores the low bytes of a word (a narrow element, a `float32`'s bits) |
| structures/w_list.w | `__w_word_max`, `__w_size_mul`, the list growth bound | **rewritten**: `(1 << (bits-1)) - 1` became `~(1 << (bits-1))` |
| structures/string.w | `__w_template_fmt` | **rewritten**: the radix mask `(1 << n) - 1` with `n` up to `bits-1` became `~(-1 << n)` |
| code_generator/integer.w | `save_i`, `save_int`, `save_int8`, `save_int16`, `save_int32` | the emitters' "store the low n bytes" primitives |
| code_generator/x86.w | `k64_mask`, `k64_mul` | `(1 << 31) - 1`, and 16x16-bit limb products, in a 32-bit host word |
| compiler/retained_semantic.w | `retained_intern_hash` | string hash |
| compiler/regalloc_scan.w | `rs_take_ident`, `rs_take_ident_slow`, `rs_hash_str` | identifier hashes |
| compiler/inline_table.w | `inline_hash_slot`, `inline_note_lookup` | hashes |
| grammar/int_literal.w | `int_literal_value`, `int_literal_decimal` (new) | literal digits wrap in a 32-bit host word; the constant-expression parsers called `atoi` for this and now call the marked decoder, so `atoi` itself stays checked |
| libs/extras/c_preprocessor/pp_expr.w | `cpp_expr_parse_number` | C literal digits |
| lib/sha256.w | `sha256_mask32`, `sha256_shr` | `2^32 - 1` and `(1 << 31) - 1` in a 32-bit word |

Nothing else in the compiler overflows: built with the flag, the
64-bit and the 32-bit compiler each compile `w.w` for all six targets,
and every file of `tests/` and `lib/`, without a trap, and their output
is byte-identical to the ordinary compiler's. `./wbuild
overflow_self_host_test` (in `tests`) keeps the self-compile true for
both word sizes.

One existing defect showed up on the way and is worked around for this
unit only: a trap helper called from a module that is compiled before
structures/w_list.w defines it (the allocator, lib/stack_trace.w, the
hash table) was declared inside the calling function, and a declaration
made there does not survive the function's scope, so the call was never
patched. The seven overflow helpers are therefore declared before the
runtime is imported (compiler/compiler.w). `__w_bounds_trap` and
`__w_div_trap` still have the defect in those early modules (19 call
sites in the compiler binary).

In the libraries, the `*_mask32()` helpers that build `2^32 - 1` by
squaring 65536 are marked wherever they occur (lib/bytes.w, lib/rand.w,
libs/extras/compress, libs/extras/protobuf, libs/standard/crypto,
libs/standard/distributed, libs/standard/compression,
structures/bitset.w and five tests), and so are the 32-bit round
functions of the hash and cipher modules that the unit's sweep covered:
lib/byte_map.w (`bytes_halfsip_round`, `bytes_hash_stable`),
libs/standard/crypto/sha2.w (`sha2_add64`), chacha20.w
(`chacha20_quarter`, `chacha20_core`), libs/x/unsafe/md5.w and sha1.w
(the block functions), lib/fake_fs.w (`fake_fs_mix`) and lib/fs.w
(`fs_check_range`).

## Building existing targets under the flag

`W_FLAGS` is an environment variable the compiler driver reads for plain
compiles (compiler/cli.w): its words are inserted before the command
line's own arguments, so the command line wins where the last spelling
of an option wins. It lets a whole build be repeated in another mode
without editing a target:

```sh
W_FLAGS=--overflow=trap ./wbuild --keep-going sha256_test map_default_test rand_test
```

`bin/wexec` hashes a set `W_FLAGS` into every cache key, so a build made
under it is never taken for an ordinary one or the reverse; the next
plain `./wbuild` rebuilds what the flagged run replaced. The pinned seed
does not read the variable, so `bin/wv2` itself is always an ordinary
build; the later bootstrap stages would be compiled with the flag, so
name test targets, not `build`. The subcommands (`check`, `deps`,
`symbols`, `inspect`) do not read it.

### A sample of the test suite under the flag

120 conventional test targets, taken at even spacing from the
alphabetical lists of the 32-bit and the 64-bit test targets (60 each),
were built and run twice: plainly, and with `W_FLAGS=--overflow=trap`.
Plainly all 120 pass. Under the flag 114 pass and 6 stop, all six in test
code that wraps on purpose:

| Target | Where | Cause |
| --- | --- | --- |
| `bit_builtin_test` (x86) | tests/bit_builtin_test.w:54 | W0525 at compile time: `(1 << 31) - 1` wraps in a 32-bit word |
| `limb_builtin_test` (x86) | tests/limb_builtin_test.w:63 | `(a * b) & mask32()`: the test compares `mul_wide` with the wrapped product |
| `dns_test` (x86) | libs/standard/net/dns_test.w:725 | `test_dns_cache_monotonic_signed_wrap` wraps a clock on purpose |
| `data_test` (x86) | libs/extras/mermaid/data_test.w:593 | a linear congruential generator written with `*` and a mask |
| `local_load_fold_test` (x86) | tests/local_load_fold_test.w:218 | `y << k33`: the test shifts by 33 to pin the masked count |
| `crypto_ecdsa_p256_test` (x86) | libs/standard/crypto/ecdsa_p256_test.w:108 | `s[0] = s[0] ^ 128` on a signed `char` (see "The narrowing store") |

The first run of the same sample stopped in 23 targets. The causes that
were in library code are fixed or marked in this unit: the `*_mask32()`
helpers (13 targets), `(1 << N) - 1` written for the top bit of the word
(structures/string.w's template formatter, lib/fs_test.w), the list
runtime's narrow element store (`__w_list_store_word`, which converts
the way a cast does), the trace hash of lib/fake_fs.w (`fake_fs_mix`),
and `fs_check_range` in lib/fs.w, which detects an offset plus a length
that passes the word by looking at the wrapped sum.

## Cost

Measured on x86-64 Linux with the compiler as the workload. Two frozen
compilers were built from the same sources, `bin/wv2 x64 w.w` (wrap) and
`bin/wv2 --overflow=trap x64 w.w` (trap), and each compiled `x64 w.w`
under `valgrind --tool=callgrind`; the two outputs are identical.

| x64 self-compile | wrap | trap | change |
| --- | --- | --- | --- |
| compiler size, bytes | 4,120,736 | 4,202,656 | +1.99% |
| `.text`, bytes | 2,383,625 | 2,464,932 | +3.41% |
| instructions (callgrind Ir) | 10,444,950,935 | 10,840,464,118 | +3.79% |
| wall time, best of 8 | 1.35 to 1.40 s | 1.48 to 1.49 s | about +7% |

The trap compiler holds 9,815 check sites: 5,031 additions, 2,396
subtractions, 1,513 multiplications, 507 narrowing stores, 284 shifts,
83 divisions and one negation. A site is a `jno` over a cold call (7
bytes for `+` and `-` on x64); the helpers themselves add about 600 bytes
in either mode.

Hello world, bytes: x64 215,896 before this unit, 219,992 with it in
wrap mode (the helpers crossed a page boundary), 224,088 under trap; x86
181,668, 181,668 and 189,860.

`bin/wbench --programs -n 3`, run plain and again with
`W_FLAGS=--overflow=trap` in the environment (the bench programs are
compiled by `bin/wv2`, which reads it), x64 rows, instructions in
thousands:

| program | wrap | trap | change |
| --- | --- | --- | --- |
| sum | 2,400,128 | 3,600,189 | +50.0% |
| sieve | 852,702 | 1,574,465 | +84.6% |
| sha256_1m | 2,489,985 | 2,822,184 | +13.3% |
| siphash_keys | 1,286,972 | 1,381,016 | +7.3% |
| map_ops | 4,436,464 | 4,705,560 | +6.1% |
| inflate_corpus | 2,415,699 | 2,697,537 | +11.7% |
| regex_backtrack | 3,752,210 | 4,023,176 | +7.2% |
| matmul_256 | 1,707,696 | 3,715,651 | +117.6% |
| strcmp_sort | 1,434,755 | 1,543,003 | +7.5% |

Each binary grows by 8,192 bytes (about 3.7%). The tight counted loops
pay most: `sum` and `sieve` gain a check per iteration, and `matmul_256`
also loses the induction-variable pass, which is off under the flag
because a strength-reduced induction variable would overflow where the
source expression does not. On x86 only `sha256_1m` completes (+9.6%);
the other eight programs fold their result into a checksum that wraps in
a 32-bit word by design (`bench_fold` in tests/bench/bench_lib.w and the
kernels of sum, siphash_keys, map_ops and matmul_256) and stop with the
trap, which is the flag doing what it says. Emitting the checks costs
the compiler itself 2.0% more instructions when it compiles `x86 w.w`
with the flag (the `self.x86` row; the output grows from 3,500,112 to
3,582,032 bytes).

## Tests

- `tests/overflow_trap_test.w` (`overflow_trap_test`, `overflow_trap_64_test`,
  `overflow_trap_test_arm64`): `expect_trap` for each of the four items and
  each exemption, in-range values next to every trapping one, on x86, x64
  and arm64, with the AST front end, `--streaming`, `--ast-required` and
  `-O0`.
- `tests/overflow_trap_float64_test.w` (`overflow_trap_float64_test`): a
  `float64` stored into a narrower integer, x64, both front ends.
- `tests/overflow_wrap_test.w`, `tests/overflow_wrap_shadow_test.w`: the
  wrapping spellings in the default build on x86, x64, arm64 and wasm
  (and unchanged under the flag), and a program that defines its own
  `wrap_add`.
- `tests/overflow_trap_fixture.w`: one case per `argv[1]`, run on x86 and
  x64 (both front ends), arm64 and wasm
  (`overflow_trap_fixture_test`, `_x64_test`, `_arm64_test`, `_wasm_test`),
  including the audit's probe (the largest word value plus one, on three
  back ends); `inspect --disasm` assertions for where a check is and is not
  emitted; the default build wrapping as before and byte-identical with and
  without `--overflow=wrap`; `--div-check=off` keeping the minimum-division
  trap; `--stats` showing ivopt off and loops still owning registers.
- `tests/overflow_const_*_fixture.w`, `tests/overflow_wrapping_*_error_fixture.w`:
  W0525 and W0526, and the constant expressions that must still compile.
- `overflow_self_host_test`: the compiler built with the flag compiles
  itself to the ordinary compiler's bytes, 64-bit and 32-bit.
- `tests/object_file_test.w`, `test_object_freestanding_overflow_trap`.

## Limits

- The check is at the word. Code that relies on a 64-bit intermediate
  (`int32` operands whose sum is stored into an `int`) behaves differently
  on a 32-bit word, as it always has; under the flag the 32-bit build
  traps where the 64-bit one computes.
- `uint8` and `uint16` operands are computed as signed words, so
  `uint8 a = 0; a - 1` is -1 and is caught only when it is stored back
  into an unsigned type.
- A shift is checked for its count, not for bits shifted out.
- arm64 and wasm report a constant overflow at run time, not compile time.
- The compiler-generated counter of `for i in range(n)` is not checked;
  it cannot pass `n`.
- GPU kernels, REPL and debugger sessions are not checked.
- `bin/wllvm` has no `--overflow` option: it lowers `wrap_add`,
  `wrap_sub` and `wrap_mul` to the plain LLVM operations
  (tools/wllvm_emit.w, tests/wllvm_scalar_fixture.w) and checks nothing.
- The seven helpers add about 600 bytes to every program in every mode,
  as `__w_div_trap` did (x64 hello world: one more 4 KiB page).
