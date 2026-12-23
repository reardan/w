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

A value that the last instruction loaded as a constant is not checked
where the check cannot fail: a constant that fits the destination of a
narrowing store (code_generator/x86.w, `overflow_narrow_const_fits`), a
constant shift count within the word, a constant divisor other than 0
and -1. The test is made on the emitted instruction and not on the
parse, so the AST front end and the streaming one emit the same bytes
under the flag; tests/overflow_trap_fixture.w compares the two builds on
x86, x64, arm64 and wasm. arm64 and wasm do not fold a negated literal,
so there the checked negation of a constant other than the minimum loads
the negated value instead (`overflow_neg`, `wasm_overflow_neg`): `-1`
costs no check and is still a constant for the store after it.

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

One defect that predates the unit showed up on the way. A trap helper
called from a module that is compiled before structures/w_list.w defines
it (the allocator, lib/stack_trace.w, lib/memory_provenance.w) was
declared inside the calling function. A declaration made there does not
survive the function's scope, so the definition made a fresh record and
the call was never patched: a failed bounds or division check in those
modules did not reach its helper, in every build mode (19 call sites in
the compiler binary). `runtime_helpers_declare()`
(grammar/postfix_expr.w) now declares `__w_bounds_trap`, `__w_div_trap`,
`__w_contract_trap`, `__w_new_object` and the seven overflow helpers at
file scope before the runtime is imported, in `link_impl` and in the
REPL's setup, and `sym_index_pop` (compiler/symbol_table.w,
`sym_scope_drop_check`) reports an internal error if a scope ever drops
an undefined function that still has call sites to patch.
`tests/runtime_helper_link_test.w` reads the machine code of the early
modules and follows each trap call to its helper.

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

## The suite under the flag

`bin/overflow_suite` (tools/overflow_suite.w) rebuilds and runs the test
suite with `W_FLAGS=--overflow=trap` and compares the targets that stop
with a committed list, tools/overflow_suite_stops.txt. `./wbuild
overflow_suite_check` runs it. It takes more than an hour (82 minutes
with two jobs on the machine of this unit), so it is not part of `tests`
(build.base.json lists it under `no_umbrella`); `tests` runs the
comparison logic on recorded lists as `overflow_suite_test`.

### What it runs

- Every member of the `tests` and `tests_x64` umbrellas that does not
  depend on a bootstrap stage: 1,946 of 1,987 targets. Forty of the
  others (`build`, the `verify*` fixpoints, the `asm_*`, `ast_*` and
  `html_*` targets that use a later compiler stage) would have their own
  compile of `w.w` made with the flag; the compiler under the flag is
  what `overflow_self_host_test` checks. The last is
  `overflow_suite_test`, which builds `bin/overflow_suite`: the running
  tool cannot be written over.
- The compiler reads `W_FLAGS` from the environment, so the flag also
  reaches the compiles a tool makes (`bin/wfixture`, `bin/wmutate`,
  `bin/wfuzz`) and the tools themselves, which the same run builds.
- The targets go to `bin/wexec --keep-going` in batches (`--batch=N`,
  default 100). `wexec` keys its cache on `W_FLAGS`, so a run that is cut
  short loses one batch and the next run takes the finished targets from
  the cache.
- A target that `wexec` reports as failed, or skipped because a
  dependency failed, is a stop. A stop that the list does not name is
  checked twice before it counts: it is run again under the flag (one
  that passes then, a timeout or a busy port, is reported as `passed when
  run again`), and what still stops is run once with an empty `W_FLAGS`
  (one that stops there too is reported as `stops in the ordinary mode
  too`: it is broken for another reason, which is the ordinary suite's
  finding).
- Exit status 1 when the stops differ from the list in either direction:
  `new stop: NAME` for a stop the list does not name, `fixed: NAME` for a
  line of the list that passes. The list can only get shorter unnoticed
  by being edited. `--out=FILE` writes the stops found, `--log=FILE` what
  every `wexec` run printed, `--list` the covered targets; a target
  named on the command line restricts the run and the comparison to it.

A target that asserts what the default mode emits has two ways to stay
out of the list. Where one function or one build is concerned it says so
in the source: `@wrapping` on the function, or `--overflow=wrap` on its
own compile steps (the command line wins over `W_FLAGS`). Where the
target is about the default itself it goes on the list with its reason.

### Result

The run of this unit, on x86-64 Linux with the i386 runtime and
qemu-user installed:

| Outcome | Targets |
| --- | --- |
| pass under the flag | 1,937 |
| stop, on the list | 3 |
| stop here with or without the flag (not counted either way) | 6 |
| not run: depend on a bootstrap stage, or on the tool itself | 41 |

The three listed stops are not overflows in code under test:
`compiler_cli_test` runs `bin/wv2` with no arguments and expects the
usage text, and `W_FLAGS` gives every compile an argument;
`overflow_trap_fixture_test` and `overflow_trap_fixture_x64_test` assert
that a build that names no `--overflow` option wraps and has the bytes
of a `--overflow=wrap` build.

Six targets stop on this machine with or without the flag, so the run
says nothing about them: `deps_test` and `script_root_test`
(lib/exit_hook.w is missing from tools/script_modules.txt on the tree
the unit started from), `wllvm_test` (its arm64 case under qemu-user),
`wgrind_compiler_test` and `wgrind_source_test`, which depends on it (a
step runs into its 120-second limit here), and
`javascript_runtime_error_intrinsics_test` (the debug allocator runs
into the container's limit on memory mappings).

Seven sources name `--overflow=wrap` on the command line of a build, so
their targets pass without exercising the flag there: `ivopt_test` and
`narrow_regs_test` with their 64-bit twins (each loop wraps by design;
the subject is the pointer walk and the narrow registers),
`regalloc_arm64_structure_test` (counts the instructions of unchecked
loops), `attach_test` (see Limits), the `--div-check=off` builds of
`div_trap_test`, the reference build of `wllvm_test`, and the toy
program of `wmutate_test` (its hanging mutant must run into the
5-second limit, and its sum leaves a 64-bit word at about that time).

Some passing targets skip their subject on this machine, and so were not
exercised with the flag either: the PostgreSQL targets
(`*_postgres_test` need `W_SQL_POSTGRES`, `*_postgres_local_test` need
`initdb` and a user other than root), the targets that need `/dev/kvm`
(`wvm_*`, `wvmd_*`, `kvm_hello_test`, `wexec_cell_test`), and seven
OpenGL and window targets that need a display (`graphics_gl_*`,
`graphics_effects_gl_test`, `graphics_ui_smoke_test`,
`graphics_ui_image_smoke_test`, `photo_viewer_test`). The CI runner has
KVM and a virtual display, so the nightly job is the first run that
reaches those.

The unit reached this state in three passes. The first, over the 1,568
targets that only compile and run a program, stopped in 181. After the
marks and fixes below the second stopped in 13 of 1,570, and the first
pass over the 377 targets that go through another tool stopped in 17,
six of them with or without the flag.

### What the stops were

Wraparound that is intended, marked where it happens (the appendix lists
every mark with its reason):

| Spelling | Count |
| --- | --- |
| `wrap_add`, `wrap_sub`, `wrap_mul` | 77 uses (33, 13, 31) in 40 functions |
| `@wrapping` | 47 functions |
| `# overflow: wrap` (seed-compiled sources) | 5 functions |
| `cast(...)` on a narrowing store | 43 casts in 20 functions |
| an unsigned type | none |
| `--overflow=wrap` on a target's own builds | 7 sources |

Most of the marks are in tests (77 of the 112 marked functions): linear
congruential generators, checksums, tests of the wrap-safe clock
comparisons, and bytes flipped with `c ^ 0xff` on a signed `char`. In
the libraries the marks are on monotonic clocks whose callers compare
differences (lib/time.w, lib/wclock.w, lib/metrics.w,
libs/standard/distributed/monotime.w), `lib/checked.w` (where the
wrapped result is the overflow test), BLAKE2's modular additions, the
TrueType checksum, the BigInt negation of -2^63 and wgrind's emulation
of machine arithmetic.

Accidental overflow whose wrapped result happened to be right, rewritten
so that nothing overflows (41 functions). 32 are constants: `(1 << 63)
- 1` and `top - 1` for the word maximum became `~(1 << 63)` and `~top`,
`(1 << n) - 1` with `n` up to the word's width became `~(-1 << n)`, and
products written for a 64-bit word inside a `__word_size__ == 8` branch
became shifts. Nine are library code: `malloc_size_invalid` and
`debug_tbl_append` tested for exhaustion by adding and looking for a
negative sum, `file_read_text` added the buffer's capacity to a size
hint that is the word maximum for a directory, `datetime_floor_mod`,
`duration_total_seconds_checked` and `time_unix_from_utc` went through a
product that wraps for the lowest representable day, and wgrind's map
reader built a full-word hexadecimal address with `n * 16 + digit`,
`atoi` added a digit's character code before taking `'0'` away (the
largest value passed through a wrapped intermediate), and
`ttf_color_sbix_record` subtracted two offsets read from a font file
before comparing them.

Defects, six of them:

| Where | What was wrong | In the default build? |
| --- | --- | --- |
| compiler/compiler.w, grammar/postfix_expr.w, compiler/symbol_table.w | the call of a trap helper (`__w_bounds_trap`, `__w_div_trap`, `__w_contract_trap`, `__w_new_object`) from a runtime module compiled before structures/w_list.w was never patched: a failed check there did not reach the helper | yes |
| lib/stack_trace.w, `st_write_dec` | a 16-byte window for a decimal number of up to 19 digits: a value of 17 digits or more was written in front of the buffer | yes, on a 64-bit word |
| libs/extras/mermaid/rough.w, `mm_rough_offset`, `mm_rough_pass` | the 16.16 products of a stroke's jitter left a 32-bit word for a stroke longer than a few hundred pixels and gave a wrong offset; they go through `mul_wide` now | yes, on x86 |
| compiler/ast_opt.w | every x86 `--ast-opt --overflow=trap` compile crashed: a removed dead arm held a link of an undefined helper's call chain | no |
| code_generator/x86.w, code_generator/wasm.w | the AST front end checked a constant stored into a narrower type and the streaming one did not, so the two built different programs under the flag (351 checks that cannot fail in the compiler) | no |
| libs/extras/wasm/runtime.w | W's own WebAssembly interpreter rejected every module built with the flag: the product check uses `i64.ne`, which it did not decode | no |

### Not covered

- The other umbrellas: `tests_arm64` (88 targets), `tests_wasm` (33),
  `tests_win64` (62), `tests_darwin` (12), `tests_gpu` (16),
  `tests_android`, `tests_interop`. The overflow tests of this unit run
  on arm64 and wasm; the rest of those suites has not been built with
  the flag.
- The benchmark programs on x86 (see Cost).
- A program built with the flag under the debugger (see Limits).

### The nightly run

The scheduled job runs `bin/overflow_suite` against the list and fails
when the list differs, with the report in the job summary and the log
as an artifact. The list above was made on one machine: the first
scheduled run shows whether the hosted runner stops anywhere else (a
target that skips its subject here and runs it there), and each such
stop gets either a mark or a line with its reason.

## Cost

Measured on x86-64 Linux with the compiler as the workload. Two frozen
compilers were built from the same sources, `bin/wv2 x64 w.w` (wrap) and
`bin/wv2 --overflow=trap x64 w.w` (trap), and each compiled `x64 w.w`
under `valgrind --tool=callgrind`; the two outputs are identical.

| x64 self-compile | wrap | trap | change |
| --- | --- | --- | --- |
| compiler size, bytes | 4,191,040 | 4,264,768 | +1.76% |
| `.text`, bytes | 2,429,225 | 2,502,284 | +3.01% |
| instructions (callgrind Ir) | 10,682,391,712 | 11,072,324,708 | +3.65% |

The trap compiler holds 9,575 check sites: 5,070 additions, 2,428
subtractions, 1,541 multiplications, 287 shifts, 165 narrowing stores,
83 divisions and one negation. A site is a `jno` over a cold call (7
bytes for `+` and `-` on x64); the helpers themselves add about 600 bytes
in either mode.

The same measurement before the sweep unit, on the tree it started from:
+1.96% bytes (4,186,928 to 4,268,848), +3.39% `.text`, +3.82%
instructions (10,671,811,273 to 11,079,614,639), 9,931 sites. The
difference is the 351 narrowing checks of constants that the AST front
end no longer emits ("What is emitted" above).

Hello world, bytes: x64 219,984 in wrap mode and 224,080 under trap (one
more 4 KiB page); x86 181,672 and 189,864.

`bin/wbench --programs`, run plain and again with
`W_FLAGS=--overflow=trap` in the environment (the bench programs are
compiled by `bin/wv2`, which reads it), x64 rows, instructions in
thousands:

| program | wrap | trap | change |
| --- | --- | --- | --- |
| sum | 2,400,128 | 3,600,187 | +50.0% |
| sieve | 852,701 | 1,034,953 | +21.4% |
| sha256_1m | 2,489,984 | 2,822,182 | +13.3% |
| siphash_keys | 1,286,929 | 1,375,182 | +6.9% |
| map_ops | 4,437,346 | 4,687,749 | +5.6% |
| inflate_corpus | 2,415,698 | 2,639,769 | +9.3% |
| regex_backtrack | 3,752,210 | 4,023,157 | +7.2% |
| matmul_256 | 1,707,695 | 3,715,649 | +117.6% |
| strcmp_sort | 1,434,754 | 1,540,502 | +7.4% |

Each binary grows by 4,096 or 8,192 bytes (one or two pages). The tight
counted loops pay most: `sum` gains a check per iteration, and
`matmul_256` also loses the induction-variable pass, which is off under
the flag because a strength-reduced induction variable would overflow
where the source expression does not. `sieve` was +84.6% before the
sweep unit: its inner loop stores a constant into a `char` element,
which is no longer checked. The programs that spend their time in the
runtime, in a hash or in a matcher pay 6 to 13%.

On x86 only `sha256_1m` completes (+9.6%, 2,703,644 to 2,964,274); the
other eight programs fold their result into a checksum that wraps in a
32-bit word by design (`bench_fold` in tests/bench/bench_lib.w and the
kernels of sum, siphash_keys, map_ops and matmul_256) and stop with the
trap, which is the flag doing what it says. They are left unmarked:
marking a kernel `@wrapping` would take its checks out of the
measurement. Emitting the checks costs the compiler itself 1.9% more
instructions when it compiles `x86 w.w` with the flag (the `self.x86`
row; the output grows from 3,561,888 to 3,631,520 bytes).

A mark costs nothing under the flag. What it costs without the flag
depends on the spelling. `@wrapping` and the comment form change no byte
of the default build. `wrap_add`, `wrap_sub` and `wrap_mul` emit the
operator's instruction, and on x86 a program built with them is
byte-identical to the same program written with the operators. On x64 an
intrinsic nested in a larger expression keeps its left operand with a
`push`/`pop` pair where the operator would use a scratch register
(`wrap_add(wrap_mul(t.sec, 1000), t.nsec / 1000000)` in
`wclock_monotonic_ms` is two instructions longer than the expression it
replaced): the intrinsics do not take part in the expression-register
pass yet. A `cast` is an operation and not only a mark, so it can add
its own instructions.

This was checked on the sweep's files by building a program that imports
each one with and without its marks, with one compiler.
debugger/lines.w, debugger/memory.w, debugger/wdbg.w, lib/process.w,
libs/standard/distributed/monotime.w and libs/wgrind/values.w come out
byte-identical on x86 and x64; libs/standard/crypto/blake2.w,
libs/wgrind/execute_integer.w and lib/fake_fs_async.w have the same code
and differ in the build id and the line table only (a line was added). A
`cast(int32, ...)` on a store into a 32-bit field adds a sign extension
before the store on x64 (`shl rax, 32; sar rax, 32`) and nothing on x86,
and a `cast(char, ...)` adds its truncation on both.

## Should `trap` be the default?

The default is unchanged by this unit: `--overflow=wrap`. What the sweep
says about changing it:

For it:

- The suite runs under the flag. Of 1,946 targets 1,937 pass and three
  stop, each because it tests the default itself.
- The marks are few and local where the code is not about wraparound:
  35 marked functions in `lib/`, `libs/`, `structures/`, `debugger/` and
  `tools/` outside the hash and cipher modules marked earlier, against
  77 in tests that wrap on purpose.
- It found defects the wrapping build hid: an x86-only wrong result in
  the Mermaid renderer, and 41 expressions that were right only because
  the wrapped value happened to be.
- The cost on ordinary code is a few percent: +3.65% instructions and
  +1.76% bytes for the compiler, 6 to 13% for the runtime-bound
  benchmark programs.

Against it, or to settle first:

- Tight arithmetic loops pay 50% (`sum`) to 118% (`matmul_256`). Part of
  the second figure is the induction-variable pass being off under the
  flag; making it prove the absence of overflow instead would recover
  that.
- Every hash, generator and checksum in user code needs a mark, and a
  missing one is a run-time stop, on a path the tests may not reach. In
  this repository's own tests that was 181 of 1,568 targets on the first
  pass.
- A 32-bit word overflows where a 64-bit one does not: eight of the nine
  benchmark programs stop on x86 and none on x64. A program tested on
  x64 only can still stop on x86.
- W0525 makes a constant expression that wraps a compile error, so
  sources that compile today would stop compiling on x86 (`(1 << 31) -
  1`).
- The compiler's own sources can carry only the comment form until
  `SEEDS` moves to a release that knows `@wrapping` and the intrinsics.
- The arm64, wasm, win64 and darwin suites have not been run under the
  flag, the REPL and the debugger do not take it, and `wdbg --attach`
  cannot follow a program built with it.
- On x64 the intrinsics cost a `push`/`pop` pair in nested expressions.

A step that needs none of the above: keep `wrap` as the default for
programs, and run the suite under the flag every night, so that new
accidental overflows are found where the tests reach them.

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
- `tests/overflow_trap_fixture.w`, `constant_stores`: constants stored
  through elements of `char`, `uint8`, `int16` and `int32` hold no check
  with either front end, and the two front ends' trap builds of the
  fixture are byte-identical on x86, x64, arm64 and wasm.
- `tests/runtime_helper_link_test.w` (`runtime_helper_link_test`,
  `runtime_helper_link_64_test`): every trap call in the runtime modules
  compiled before structures/w_list.w reaches its helper, in the default
  build, under the flag, and with `--ast-opt`.
- `tests/wasm_interpreter_test.w`: W's WebAssembly interpreter runs the
  graphics demo built with the flag.
- `overflow_suite_test`: the comparison logic of `bin/overflow_suite` on
  recorded lists (a new stop, a fixed one, a stop that the ordinary mode
  has too, a restricted run). `./wbuild overflow_suite_check` is the run
  itself ("The suite under the flag").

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
- `wdbg --attach` recompiles the program's source with the default
  options to find its addresses, and does not read `W_FLAGS`: it cannot
  follow a program built with `--overflow=trap`, whose code is laid out
  differently. `attach_test` builds its debuggees with `--overflow=wrap`
  for that reason.
- On x64 a `wrap_add`, `wrap_sub` or `wrap_mul` nested in a larger
  expression keeps an operand with a `push`/`pop` pair where the operator
  uses a scratch register (see Cost).
- The sweep covers the `tests` and `tests_x64` umbrellas. The arm64,
  wasm, win64 and darwin suites have not been built with the flag beyond
  this unit's own tests.
- `bin/wllvm` has no `--overflow` option: it lowers `wrap_add`,
  `wrap_sub` and `wrap_mul` to the plain LLVM operations
  (tools/wllvm_emit.w, tests/wllvm_scalar_fixture.w) and checks nothing.
- The seven helpers add about 600 bytes to every program in every mode,
  as `__w_div_trap` did (x64 hello world: one more 4 KiB page).

## Appendix: the marks of the sweep

Every mark and rewrite the sweep made, by file. Kind is the spelling
used (`comment` is `# overflow: wrap`, `rewrite` an expression changed so
that nothing overflows, `--overflow=wrap` a build that names the mode);
Where says whether the code is a library, a test, or a constant
spelling.

| File | Function | Kind | Where | Reason |
| --- | --- | --- | --- | --- |
| debugger/lines.w | `dbg_in_debuggee` | comment | library | the stack scan hands it any word found on the stack; address arithmetic on it may pass the word |
| debugger/memory.w | `dbg_mem_readable_local` | comment | library | the stack scan hands it any word found on the stack; address arithmetic on it may pass the word |
| debugger/wdbg.w | `dbg_looks_like_return` | comment | library | the stack scan hands it any word found on the stack; address arithmetic on it may pass the word |
| debugger/wdbg.w | `dbg_looks_like_wdbg_return` | comment | library | the stack scan hands it any word found on the stack; address arithmetic on it may pass the word |
| graphics/image/jpeg_encode_test.w | `test_jpeg_encode_extremes_and_stuffing` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| graphics/image/png_test.w | `png_test_sample_buffer` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| graphics/ui/font_color.w | `ttf_color_sbix_record` | rewrite | library | offsets read from the file were subtracted and added before they were compared; the bounds are now tested first (the wrapped test rejected the same inputs) |
| graphics/ui/font_color_test.w | `scramble_and_render` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| graphics/ui/font_color_test.w | `scramble_and_render` | `cast` | test | stores a random byte taken from the generator state |
| lib/checked.w | `checked_add` | `wrap_add` | library | the wrapped sum is the overflow test |
| lib/checked.w | `checked_add_u` | `wrap_add` | library | unsigned word arithmetic held in int |
| lib/checked.w | `checked_mul` | `wrap_mul` | library | the wrapped product is the overflow test |
| lib/checked.w | `checked_mul_u` | `wrap_mul`, `wrap_add` | library | unsigned half-word products held in int |
| lib/checked.w | `checked_sub` | `wrap_sub` | library | the wrapped difference is the overflow test |
| lib/checked.w | `checked_sub_u` | `wrap_sub` | library | unsigned word arithmetic held in int |
| lib/checked.w | `unsigned_shr` | rewrite | constant | the mask (1 << n) - 1 with n up to bits-1 became ~(-1 << n) |
| lib/checked_test.w | `test_builtin_narrow_types_truncate` | `@wrapping` | test | shows the silent truncation that checked_narrow_* replaces |
| lib/checked_test.w | `test_word_constants` | `wrap_add` | test | asserts that the maximum plus one is the minimum |
| lib/event_sim_test.w | `sim_test_scenario` | `wrap_mul`, `wrap_add` | test | order-sensitive checksum of the event log |
| lib/fake_fs_async.w | `fake_fs_async_next` | `wrap_sub` | library | difference of two wrapping millisecond timestamps |
| lib/fake_fs_async.w | `fake_fs_async_submit` | `wrap_add` | library | millisecond deadlines wrap with the clock word; only differences are compared |
| lib/file.w | `file_read_text` | rewrite | library | the size hint of a directory is the word maximum, and the buffer's capacity was added to it; a hint of 2^30 or more is now ignored |
| lib/fmath.w | `float_from_bits` | `cast` | library | stores the 32 bits of a float32 pattern held in a word |
| lib/fmath64.w | `f64is_inf` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/fmath64.w | `fabs64` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/fmath64.w | `fatan264` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/fmath64.w | `fcopysign64` | rewrite | constant | sign_bit - 1 became ~sign_bit: the subtraction wrapped at the word minimum |
| lib/fmath64.w | `fcos64` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/fmath64.w | `fldexp64` | rewrite | constant | sign_bit - 1 became ~sign_bit: the subtraction wrapped at the word minimum |
| lib/fmath64.w | `fpow64` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/fmath64.w | `fsin64` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/fmath64.w | `fsqrt64` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/fmath64.w | `ftan64` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/fmath64_test.w | `ulp_key` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| lib/format.w | `parse_float` | `cast` | library | stores the 32 bits of a float32 pattern held in a word |
| lib/fs_test.w | `test_fs_sparse_positional_write_at_large_offset` | rewrite | constant | 5 * 1024 * 1024 * 1024 in a 64-bit-only branch became 5 << 30 |
| lib/lib.w | `atoi` | rewrite | library | result * 10 + s[0] - '0' added the character code before taking '0' away, which wrapped for the largest value; the digit is now subtracted first |
| lib/memory.w | `malloc_size_invalid` | rewrite | library | the "too close to the word maximum" test added 131072 and looked for a negative sum; it now compares with the maximum minus 131072 |
| lib/memory_debug.w | `debug_tbl_append` | rewrite | library | the exhaustion test added 1 and looked for a wrapped sum; it now compares with the word maximum |
| lib/metrics.w | `metrics_elapsed_us` | `wrap_sub` | library | difference of two wrapping microsecond timestamps |
| lib/metrics.w | `metrics_now_us` | `wrap_mul`, `wrap_add` | library | monotonic microseconds wrap a 32-bit word after 35 minutes by contract |
| lib/process.w | `process_monotonic_ms` | comment | library | monotonic milliseconds: only differences are meaningful (seconds * 1000 leaves 32 bits after 24 days of uptime) |
| lib/time.w | `time_monotonic_ms` | `wrap_mul`, `wrap_add` | library | monotonic milliseconds wrap a 32-bit word after 24.8 days by contract |
| lib/time.w | `time_unix_from_utc` | rewrite | library | days * 86400 + seconds for the lowest day of a 32-bit word became (days + 1) * 86400 + (seconds - 86400): the product alone wrapped (the result was right) |
| lib/ttf.w | `ttf_checksum` | `wrap_add` | library | the TrueType table checksum is a sum of 32-bit words modulo 2^32 |
| lib/wclock.w | `wclock_monotonic_ms` | `wrap_mul`, `wrap_add` | library | monotonic milliseconds wrap by contract; callers compare differences |
| lib/window_test.w | `test_window_extremes_match_reference` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| libs/extras/javascript/bigint.w | `js_bigint_parse`, `js_bigint_negate`, `js_bigint_magnitude`, `js_bigint_from_magnitude`, `js_bigint_text` | `wrap_sub` | library | two's complement negation of 64 BigInt bits: -(-2^63) is the same bit pattern |
| libs/extras/mermaid/data_test.w | `data_sankey_stress_source` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| libs/extras/mermaid/rough.w | `mm_rough_next` | `wrap_mul` | library | multiplicative congruential generator: the product wraps by design |
| libs/extras/protobuf/message.w | `pb_decode_scalar_field` | `cast` | library | stores the two 32-bit halves of a varint held in words |
| libs/standard/archive/tar.w | `tar_word_max` | rewrite | constant | the word maximum m - 1 became ~m: the subtraction wrapped at the word minimum |
| libs/standard/archive/zip_test.w | `test_zip_corrupted_fields` | `cast` | test | flips every bit of a signed char: the result can leave -128..255 |
| libs/standard/compression/bzip2_test.w | `bz_random` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| libs/standard/compression/bzip2_test.w | `test_bzip2_every_byte_corrupted` | `cast` | test | flips bits of a signed char: the xor with a constant above 127 leaves the byte range |
| libs/standard/compression/xz_test.w | `fuzz_next` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| libs/standard/compression/xz_test.w | `lcg_fill` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| libs/standard/compression/xz_test.w | test_alone_corruption_stays_in_bounds and three more corruption tests | `cast` | test | flips bits of a signed char: the xor with a value above 127 leaves the byte range |
| libs/standard/crypto/aes_gcm.w | `aes_gcm_key_new` | `cast` | library | xor of a signed char with a round constant above 127 leaves the byte range |
| libs/standard/crypto/blake2.w | `blake2b_add` | `@wrapping` | library | 64-bit and 32-bit modular additions of the BLAKE2 round, emulated in word halves |
| libs/standard/crypto/blake2.w | `blake2s_g` | `@wrapping` | library | 64-bit and 32-bit modular additions of the BLAKE2 round, emulated in word halves |
| libs/standard/crypto/blake2_test.w | `b2t_selftest_seq` | `@wrapping` | test | RFC 7693 appendix E's 32-bit Fibonacci-style input generator |
| libs/standard/crypto/chacha20poly1305_test.w | `test_open_fail_closed` | `cast` | test | flips bits of a signed char: the xor with a constant above 127 leaves the byte range |
| libs/standard/crypto/ecdsa_p256_test.w | `test_verify_known_good` | `cast` | test | flips the top bit of a signed char: the xor leaves the byte range |
| libs/standard/distributed/failure_detector_test.w | `fd_test_feed_three` | `@wrapping` | test | builds timestamps that cross the 32-bit wrap to test the wrap-safe comparison |
| libs/standard/distributed/failure_detector_test.w | `test_wrap_safety` | `@wrapping` | test | builds timestamps that cross the 32-bit wrap to test the wrap-safe comparison |
| libs/standard/distributed/lease_test.w | `test_acquire_across_the_32bit_wrap` | `@wrapping` | test | builds timestamps that cross the 32-bit wrap to test the wrap-safe comparison |
| libs/standard/distributed/monotime.w | `mono_deadline` | `wrap_add` | library | serial-number arithmetic: a deadline may wrap with the clock |
| libs/standard/distributed/monotime.w | `mono_delta_ms` | `wrap_sub` | library | serial-number arithmetic: the difference of two wrapping timestamps |
| libs/standard/distributed/monotime_test.w | `test_deadline_across_the_32bit_wrap` | `@wrapping` | test | builds timestamps that cross the 32-bit wrap to test the wrap-safe comparison |
| libs/standard/distributed/monotime_test.w | `test_delta_across_the_32bit_wrap` | `@wrapping` | test | builds timestamps that cross the 32-bit wrap to test the wrap-safe comparison |
| libs/standard/distributed/raft.w | `raft_config_token_id` | rewrite | constant | 0 - token - 1 became -1 - token: the first form passes through the wrapped minimum |
| libs/standard/distributed/swim_test.w | `test_suspect_deadline_across_32bit_wrap` | `@wrapping` | test | builds timestamps that cross the 32-bit wrap to test the wrap-safe comparison |
| libs/standard/formats/struct.w | `struct_int_fits` | rewrite | constant | the mask (1 << n) - 1 with n = 31 became ~(-1 << n) |
| libs/standard/formats/struct_test.w | `struct_test_decimal` | `@wrapping` | test | parses -2147483648 through its wrapped magnitude on a 32-bit word |
| libs/standard/formats/toml.w | `toml_make_float` | `cast` | library | stores the 32 bits of a float32 pattern held in a word |
| libs/standard/formats/uuid_test.w | `test_fields_v1` | `wrap_mul`, `wrap_add` | test | 2^32 - 1 as the word holds it: -1 on x86 |
| libs/standard/formats/uuid_test.w | `wide` | rewrite | constant | the 32-bit mask ((1 << 30) - 1) * 4 + 3 became ~(-1 << sh) |
| libs/standard/net/dns_test.w | `test_dns_cache_long_idle_does_not_revive_expired_entries` | `@wrapping` | test | builds timestamps that cross the 32-bit wrap to test the wrap-safe comparison |
| libs/standard/net/dns_test.w | `test_dns_cache_monotonic_signed_wrap` | `@wrapping` | test | builds timestamps that cross the 32-bit wrap to test the wrap-safe comparison |
| libs/standard/net/selfsigned_test.w | `test_der_lengths` | `cast` | test | fills 300 bytes with the low byte of the index |
| libs/standard/net/tls.w | `tls_nonce` | `cast` | library | xor of a signed char with a sequence-number byte above 127 leaves the byte range (first reached at record 128) |
| libs/standard/net/tls_test.w | `tlst_build_server_bytes` | `cast` | test | flips every bit of a signed char: the result can leave -128..255 |
| libs/standard/numeric/complex_test.w | `ulp_key` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| libs/standard/time/datetime.w | `datetime_floor_mod` | rewrite | library | a - floor_div(a, b) * b became a remainder with a sign fix: the product wrapped for a near the word minimum (the result was right) |
| libs/standard/time/datetime.w | `duration_total_seconds_checked` | rewrite | library | days * 86400 + seconds for the lowest day became (days + 1) * 86400 + (seconds - 86400): the product alone wrapped (the result was right) |
| libs/standard/time/datetime_test.w | `test_duration_totals`, `test_unix_checked_range` | rewrite | constant | constant day-to-second products in 64-bit-only branches became a run-time product |
| libs/standard/web/grpc_stream_test.w | `test_grpc_take_message` | `cast` | test | flips bits of a signed char: the xor leaves the byte range |
| libs/standard/web/websocket_test.w | `wst_compressed_session` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| libs/wgrind/execute_images.w | `wg_map_number` | rewrite | constant | the word maximum (1 << (bits-1)) - 1 became ~(1 << (bits-1)) |
| libs/wgrind/execute_images.w | `wg_map_number` | rewrite | library | a hexadecimal address fills the whole word: n * 16 + digit became (n << 4) \| digit |
| libs/wgrind/execute_integer.w | `wg_integer_high_product` | `@wrapping` | library | emulates machine integer arithmetic: the operation wraps as the instruction does |
| libs/wgrind/execute_integer.w | `wg_integer_product` | `@wrapping` | library | emulates machine integer arithmetic: the operation wraps as the instruction does |
| libs/wgrind/values.w | `wg_binary` | `wrap_add`, `wrap_sub` | library | emulates the machine add and subtract: the result wraps as the instruction does |
| structures/json.w | `json_parse_number` | `cast` | library | 32 float bits arrive as a non-negative word on x64 and are stored through an int32 pointer |
| tests/addressing_mode_test.w | `test_byte_compares` | `cast` | test | the test data is i * 20 truncated to a byte |
| tests/ast_opt_test.w | `test_fold_edges` | `@wrapping` | test | the unfolded 0x40000000 + 0x40000000 must compute what the add instruction computes |
| tests/attach_target_fixture.w.wbuild | the debuggee builds of attach_test | `--overflow=wrap` | test | wdbg --attach recompiles the source with the default options to find its addresses and does not read W_FLAGS |
| tests/binary_literal_test.w | `test_binary_literal_boundaries` | rewrite | constant | (1 << 31) - 1 became 0x7fffffff: the subtraction wrapped on a 32-bit word |
| tests/bit_builtin_test.w | `test_shr_is_logical_not_arithmetic` | rewrite | constant | (1 << 31) - 1 became 0x7fffffff: the subtraction wrapped on a 32-bit word |
| tests/cast_narrow_test.w | `test_signed_narrowing` | rewrite | constant | 65536 * 65536 and 65536 * 32768 in a 64-bit-only branch became shifts |
| tests/cast_narrow_test.w | `test_unsigned_narrowing` | rewrite | constant | 65536 * 65536 - 1 in a 64-bit-only branch became (1 << 32) - 1 |
| tests/compound_assign_test.w | `test_compound_char_width` | `@wrapping` | test | asserts that a compound assignment keeps only the low byte of a char |
| tests/const_fold_test.w | `test_division` | `@wrapping` | test | compares folded constants with the wrapping run-time arithmetic |
| tests/const_fold_test.w | `test_products` | `@wrapping` | test | compares folded constants with the wrapping run-time arithmetic, out-of-range shift counts included |
| tests/const_fold_test.w | `test_shifts` | `@wrapping` | test | compares folded constants with the wrapping run-time arithmetic, out-of-range shift counts included |
| tests/const_fold_test.w | `test_unsigned_shifts` | `@wrapping` | test | compares folded constants with the wrapping run-time arithmetic |
| tests/const_fold_test.w | `word_max` | rewrite | constant | top - 1 became ~top |
| tests/const_initializer_test.w | `test_arithmetic_folds` | `@wrapping` | test | MIN32 - 1 + 1 goes through the wrapped maximum on a 32-bit word |
| tests/contract_trap_fixture.w | `guarded_add` | `@wrapping` | test | the disassembly steps count the calls in the function; a checked sum would add one |
| tests/div_check_test.w | `bucket` | `@wrapping` | test | the minimum modulo -1 is asserted to give 0 without a trap |
| tests/div_check_test.w | `ratio` | `@wrapping` | test | the minimum divided by -1 is asserted to wrap |
| tests/div_check_test.w | `sdiv` | `@wrapping` | test | the helper also divides the minimum by -1, which wraps by definition |
| tests/div_check_test.w | `smod` | `@wrapping` | test | the helper also takes the minimum modulo -1 |
| tests/div_check_test.w | `test_int32_min_by_minus_one` | `@wrapping` | test | asserts that the minimum divided by -1 wraps |
| tests/div_check_test.w | `test_int_min_by_minus_one_compound` | `@wrapping` | test | asserts that the minimum divided by -1 wraps |
| tests/div_check_test.w | `test_int_min_by_minus_one_wraps` | `@wrapping` | test | asserts that the minimum divided by -1 wraps |
| tests/div_trap_fixture.w | `constant_divisors` | `@wrapping` | test | shifts by 40 on a 32-bit word on purpose; the disassembly steps assert that the function holds no call |
| tests/div_trap_fixture.w | the --div-check=off builds | `--overflow=wrap` | test | their steps assert that no check is left; --overflow=trap keeps the check of the minimum divided by -1 |
| tests/durability_native_fixture.w | `durability_concurrent_positions` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| tests/expr_regs_test.w | `loop_pressure` | `@wrapping` | test | a nested product chain that overflows the word within a few rounds; the test compares it with loop_reference |
| tests/expr_regs_test.w | `loop_reference` | `@wrapping` | test | the same products as loop_pressure, spelled one statement at a time |
| tests/expr_regs_test.w | `rotr32_var` | `@wrapping` | test | a 32-bit rotate spelled with word shifts: on x86 (1 << (32 - n)) - 1 wraps for n = 1 |
| tests/expr_retarget_test.w | `ml` | `@wrapping` | test | called with operands whose product leaves the word; the callers assert the wrapped value |
| tests/integer_accessor_test.w | `next_rand` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| tests/integer_accessor_test.w | `ref_save_i` | `@wrapping` | test | the reference byte loop stores the low byte of each shifted value |
| tests/ivopt_test.w | the whole file | `--overflow=wrap` | test | every loop folds its elements into a multiply-and-add checksum that passes the word by design; the subject is the pointer walk |
| tests/kernel_codegen_test.w | `kc_hex` | `@wrapping` | test | the hex digits of a 64-bit address accumulate in the word |
| tests/limb_builtin_test.w | `test_mul_wide` | `wrap_mul` | test | compares mul_wide with the wrapped product |
| tests/local_load_fold_test.w | `test_shifts` | `@wrapping` | test | pins the hardware masking of shift counts 33 and above |
| tests/malloc_churn_test.w | `lcg_next` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| tests/malloc_mmap_growth_test.w | `lcg_next` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| tests/narrow_regs_test.w | the whole file | `--overflow=wrap` | test | the subject is the wrap-around of narrow locals held in registers |
| tests/regalloc_arm64_structure_test.w | the arm64 builds of tests/regalloc_arm64_test.w | `--overflow=wrap` | test | the test counts the instructions of the unchecked loops |
| tests/regalloc_region_test.w | `leaf_narrow` | `@wrapping` | test | a 32-bit accumulator and an int32 counter that wrap by design: the subject is narrow locals in registers |
| tests/regalloc_region_test.w | `narrow_reference` | `@wrapping` | test | the memory twin of leaf_narrow; must wrap the same way |
| tests/runtime_fast_paths_test.w | `rf_check_placement` | `wrap_mul` | test | mirrors the hash table probe: twice a hash wraps |
| tests/runtime_fast_paths_test.w | `test_sort_words_signed_and_stable` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| tests/runtime_fast_paths_test.w | `test_string_append_int_matches_itoa` | rewrite | constant | the word maximum top - 1 became ~top |
| tests/runtime_fast_paths_test.w | `test_word_hash_seeded` | `wrap_mul`, `wrap_add` | test | hash seeds built from a wrapping product |
| tests/safe_keyed_map_runtime_fixture.w | `name_hash` | `@wrapping` | test | string hash for the keyed map (--safe does not accept wrap_mul) |
| tests/stdlib_complexity_test.w | `test_sort_200k_ints` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| tests/thread_alloc_test.w | `churn_worker` | `wrap_mul`, `wrap_add` | test | linear congruential generator: the product wraps by design |
| tests/unsigned_load_test.w | `test_store_side_wrap_unchanged` | `@wrapping` | test | stores a value outside the unsigned type on purpose: the subject is how it reads back |
| tests/unsigned_load_test.w | `test_uint16_high_bit_reads_unsigned` | `@wrapping` | test | stores a value outside the unsigned type on purpose: the subject is how it reads back |
| tests/unsigned_load_test.w | `test_uint32_high_bit_reads_unsigned` | `wrap_mul`, `wrap_sub` | test | 2^32 - 1 as the word holds it: -1 on x86 |
| tests/unsigned_load_test.w | `test_uint8_high_bit_reads_unsigned` | `@wrapping` | test | stores a value outside the unsigned type on purpose: the subject is how it reads back |
| tests/unsigned_load_test.w | `test_unsigned_pointer_elements` | `@wrapping` | test | stores a value outside the unsigned type on purpose: the subject is how it reads back |
| tests/unsigned_load_test.w | `test_unsigned_struct_fields` | `@wrapping` | test | stores a value outside the unsigned type on purpose: the subject is how it reads back |
| tests/wasm_i32_encoding_test.w | `main` | rewrite | constant | 0x7fffffff + 1 became 1 << 31: bit 31 without an addition that wraps on x86 |
| tests/wgrind_flags_test.w | `check_flags_conditions` | rewrite | constant | the word maximum top - 1 became ~top |
| tests/wgrind_images_test.w | `image_u16`, `image_u64` | `cast` | test | stores the low byte of each shifted value |
| tests/wgrind_report_test.w | `check_report_format` | rewrite | constant | the word maximum minimum - 1 became ~minimum |
| tests/wllvm_test.w | `wllvm_test_differential` | `--overflow=wrap` | test | the reference build of the wllvm differential names the mode: bin/wllvm has no checked mode to compare with |
| tests/wpack_test.w | `test_wpack_reject_corrupt_payload` | `cast` | test | flips every bit of a signed char: the result can leave -128..255 |
| tests/x64_float64_conformance_test.w | `test_float64_int_conversion_edges` | rewrite | constant | (1 << 63) - 1024 became ~(1 << 63) - 1023: the subtraction wrapped at the word minimum |
| tests/x64_fmath64_test.w | `f64_ord` | rewrite | constant | (1 << 63) - 1 became ~(1 << 63): the subtraction wrapped at the word minimum |
| tests/x86_budget_test.w | `budget_pressure` | `@wrapping` | test | masked 31-bit mixing: the sums pass a 32-bit word before the mask |
| tools/wfuzz.w | `wfz_mutate_bytes_once` | `cast` | library | flips one bit of a signed char: flipping bit 7 leaves the byte range |
| tools/wmutate.w | the build of the toy mutant that must hang (wmutate_test) | `--overflow=wrap` | test | the mutant counts down while it sums: the sum leaves a 64-bit word after about four seconds, and the trap would end the run before the 5 s deadline the step asserts |
