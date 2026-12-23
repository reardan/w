# SIMD: buffer kernels first, a vector type later

Status: **design with a measured prototype** (unit S2 of
`docs/projects/rattle_gap_plan.md`, December 2026). Nothing here is
built except the prototype and the x86 encodings it needed. The document
asks for two decisions: whether to build stage 1 (`lib/simd.w`, a
library of buffer kernels), and whether stage 2 (a `simd[T, N]` value
type) is go, no-go, or "not before X".

Recommendation in one paragraph: **build stage 1, starting with the
float32 kernels that `lib/tensor.w` and `lib/ndarray.w` need. Do not
build stage 2 now.** On this tree a float dot product costs 3.4 ns per
element; the prototype's SSE2 kernel costs 0.064 to 0.12 ns, and the three
CPU-fallback matrix products of `lib/tensor.w` at 256x256 run 29 to 33
times faster with the kernels swapped in. A library `struct vec4f` with
overloaded operators, the cheap substitute for stage 2, runs the same dot
product 2.4 times *slower* than the plain loop.

## The problem

### What a numeric loop costs today

W has no vector code at all, and its scalar float code is slow in a way
that matters more than the missing lanes. This is the loop the compiler
emits for `sum = sum + a[i] * b[i]` on x64 (`plain_dot_f32` in
`tests/simd_proto_bench.w`, the inner loop of `lib/tensor.w`'s
`tensor_matmul2_nt` fallback):

```
movsxd rax,DWORD PTR [rsp+0x10]   ; sum, from the stack frame
mov    rcx,rax
movsxd rax,DWORD PTR [rsi+r8*4]   ; a[i]
mov    rdx,rax
movsxd rax,DWORD PTR [rdi+r8*4]   ; b[i]
mov    rbx,rdx
movd   xmm0,ebx                   ; integer register -> XMM
movd   xmm1,eax
mulss  xmm0,xmm1
movd   eax,xmm0                   ; XMM -> integer register
mov    rbx,rcx
movd   xmm0,ebx
movd   xmm1,eax
addss  xmm0,xmm1
movd   eax,xmm0
mov    DWORD PTR [rsp+0x10],eax   ; sum, back to the frame
add    r8,0x1
cmp    r8,r10
jl     ...
```

Nineteen instructions per element. The pointers and the index are in
registers (the promotion pass, `compiler/regalloc_scan.w`), but a float
never is: `regalloc_type_ok` accepts pointers, `int` and the 32-bit
integers and nothing else, float values travel
through the expression pipeline as raw IEEE bits in `rax`
(`code_generator/sse.w`, header comment), and every operation moves its
operands into `xmm0`/`xmm1` and its result back out. The accumulator
makes a round trip through memory on every iteration, so the loop runs
at the speed of that dependency chain: **3.4 ns per element**.

### What can emit a vector instruction today

| Mechanism | Vector instructions | Evidence |
| --- | --- | --- |
| `code_generator/sse.w` | None. Scalar `addss`-family, `movd`/`movq`, conversions, `ucomiss`, all register to register with fixed registers | The file's emitters; "XMM registers are used only inside a single operation" |
| arm64 float path | None. Scalar `fadd`/`fmul` on `s0`/`d0`, `fmov` transfers | The `target_isa == 1` branches of `sse.w` |
| wasm float path | None. `f32` opcodes only; no `0xfd`-prefixed (simd128) opcode is emitted anywhere in `code_generator/wasm*.w`; `float64` is a compile error on wasm | `grep 0xfd code_generator/wasm*.w` is empty |
| `asm x64:` / `asm x86:` bodies (`docs/projects/asm_functions.md`) | Before this branch: scalar SSE only (`addss`..`divsd`, `movss`/`movsd`, `movd`/`movq`, `cvt*`, `ucomis*`) and two fixed F16C forms. A packed instruction had to be written as `db` bytes | `libs/asm/x86_encode.w` |
| `asm arm64:` bodies | None. The A64 text assembler has no floating-point or NEON instruction of any kind, scalar included | The mnemonic list of `libs/asm/arm64_encode.w` (63 integer and system mnemonics) |
| `raw_asm("\x..")`, `asm_native:` (`docs/projects/native_inline_asm.md`) | `raw_asm` emits any bytes but runs after the W prologue and has no per-target selection. `asm_native:` declares x87/SSE constraints out of scope | The two documents |

So the only way to run a vector instruction is an `asm` function body,
and the only way to spell one was `db`. Stage 1 fixes the spelling and
ships the bodies.

### No `memchr` either

The tree defines no `memcpy`, `memset`, `memcmp` or `memchr`. Every
byte search, compare and copy is a loop at its call site. `lib/lib.w`
has `strlen`, `strcmp` and `starts_with` over NUL-terminated strings,
`lib/bytes.w` has `bytes_compare`, and that is all. A byte kernel is
therefore the first shared primitive of its kind, not a faster version
of an existing one.

### Who would use it, measured

Profiles are callgrind instruction counts (`Ir`) on x64 binaries built
by this tree, attributed to functions through `nm`.

| Candidate | What the profile says | Stage 1? |
| --- | --- | --- |
| `lib/tensor.w` CPU fallback: `tensor_matmul2`, `_tn`, `_nt`, `tensor_axpy_into`, `tensor_add_into`, `tensor_mul_into`, `tensor_sum`, the scalar forms, `tensor_fill` | Every one is a single loop of the shape a kernel replaces. The three matmuls are 25.1 `Ir` per inner element today and 1.6 to 2.1 with kernels | **Yes, first.** See "Measurements" |
| `lib/ndarray.w` (`ndx_add_into`, `ndx_mul_into`, the scalar forms, `ndx_axpy_into`, `ndx_sum`, `ndx_matmul2`), `lib/ndarray64.w`, `lib/ndarray_par.w` | The same loops, generic over `float`, `float64` and `int`, written against bounds-checked slices | Yes: `float` and `float64` instantiations call the kernels on `&data[0]` after the shape checks |
| `tests/bench/matmul_256.w` | Word-sized integers (`int*`, 8 bytes on x64) masked to 32 bits, a strided column load. Not a float kernel's shape, and SSE2 has no 64-bit multiply | No. It stays the code generator's benchmark |
| Byte search | 0.25 ns per byte in a hand loop, 0.024 with the kernel at 64 KiB; no gain below 16 bytes | Yes, for length-delimited buffers |
| `strlen`, `strcmp` on NUL-terminated strings | 3.4%, 1.6% and 1.3% of a self-compile (`strcmp`, `__w_strcmp`, `__w_strlen`). The strings are identifiers a few bytes long, and a vector version must read past the terminator | No. `asm_functions.md` already plans scalar asm bodies for them |
| JSON parsing (`structures/json.w`) | 265 KiB document: `json_parse_string_raw` 8.0%, `string_append_char` 6.8%, whitespace (`json_is_space` + `json_skip_ws`) 5.5%; the allocator is about 32%. The input is NUL-terminated, with no length | No. A scan kernel touches under 20% and needs a length the parser does not carry |
| inflate (`libs/extras/compress/inflate.w`, bench `inflate_corpus`) | `inf_copy_match` 7.0%; `wh_decode` 24.9% and `inf_get_bit` 23.0% dominate. A match copy may overlap its own output | No. Bit reading is the cost; an overlapping copy is not a buffer kernel |
| SHA-256 (`lib/sha256.w`) | `sha256_block_w` is 66.7% of `sha256_1m` and 5.8% of a self-compile | Not this design. See "What it deliberately does not do" |
| CRC-32 (`libs/extras/compress/crc32.w`), base64 (no shared module in `lib/`), UTF-8 validation (`lib/utf8.w`) | Not profiled: no benchmark in the corpus exercises them | No, except the ASCII-run kernel below, which is a one-instruction variant of byte search |
| The compiler itself | Top of a self-compile: `__w_list_addr` 6.7%, `__w_hash_sip` 6.4%, `sha256_block_w` 5.8%, `type_get_alias_target` 4.8%, `getc` 4.2% | No. Nothing in the compiler is a buffer loop over more than a few bytes |

The honest summary: stage 1 is for numeric code and for scans over long
buffers. It does nothing for the compiler, the containers or short
strings.

`lib/tensor.w` could not be run on the measuring machine: a program that
imports it needs `libcuda.so.1` at load time even when it only takes the
CPU path (the file's own header says so). The fallback loops were copied
verbatim into `tests/simd_proto_bench.w` over the same raw `float*`
buffers, and that is what "the tensor fallback" means below.

## What the hardware guarantees

| Target | Guaranteed | What stage 1 does |
| --- | --- | --- |
| x64 Linux | SSE2 (part of x86-64) | `asm x64:` body, SSE2 only |
| win64 | SSE2 | The same `asm x64:` body: `asm_isa_matches` selects it for any x86 target with 8-byte words, and the internal calling convention is the code generator's own. Compiles here; not run here (no Windows) |
| arm64 Linux, `arm64_darwin`, Android, iOS | NEON (ASIMD is mandatory in ARMv8-A) | `asm arm64:` body, NEON |
| x86 (32-bit) | The compiler already assumes SSE2 for any float: `movd_xmm` emits `66 0f 6e`. An integer-only program needs none | Portable body only. See "Open questions" |
| wasm32 | Nothing: simd128 is a proposal the engine may lack, the back end emits none of it, and an `asm` block cannot name wasm | Portable body |
| AVX2, AVX-512, SSSE3, SSE4, SHA-NI, PCLMUL, ARM CRC/SHA/PMULL | Not guaranteed: each needs run-time detection (`cpuid`, `AT_HWCAP`) | Not used in stage 1 |

## Stage 1: `lib/simd.w`

### What a kernel is

A kernel is an ordinary W function over raw pointers and a length. Its
body opens with one `asm` block per instruction set and ends with a
portable W body, which is the mechanism of `asm_functions.md` used
unchanged: the block is the function on a matching target, the W body is
the function everywhere else and under `--no-asm`.

```
float simd_dot_f32(float* a, float* b, int n):
	asm x64:
		"mov r8,[rsp+24]"         # a
		"mov r9,[rsp+16]"         # b
		"mov rcx,[rsp+8]"         # n
		"xorps xmm0,xmm0"         # s0..s3
		"xorps xmm1,xmm1"         # s4..s7
		...
		"movups xmm2,[r8+rax*4]"
		"movups xmm3,[r9+rax*4]"
		"mulps xmm2,xmm3"
		"addps xmm0,xmm2"
		...
	asm arm64:
		...
	float s0 = 0.0
	...
```

The portable body is not a fallback that happens to be close. It is the
specification: both bodies must return the same bits, and the test holds
each of them to one reference.

### The kernel list

Names are `simd_<operation>_<element>`. `float*` is float32, as
everywhere in W. `n` is a count of elements.

| Kernel | Meaning | Class |
| --- | --- | --- |
| `float simd_sum_f32(float* a, int n)` | Sum of `a[i]` | reduction |
| `float simd_dot_f32(float* a, float* b, int n)` | Sum of `a[i] * b[i]` | reduction. **Prototyped, x64 and arm64** |
| `float simd_min_f32(float* a, int n)`, `simd_max_f32` | Smallest, largest element | reduction |
| `void simd_add_f32(float* out, float* a, float* b, int n)`, `simd_sub_f32`, `simd_mul_f32` | `out[i] = a[i] op b[i]` | elementwise |
| `void simd_add_scalar_f32(float* out, float* a, float s, int n)`, `simd_mul_scalar_f32` | `out[i] = a[i] op s` | elementwise |
| `void simd_axpy_f32(float* y, float s, float* x, int n)` | `y[i] = y[i] + s * x[i]` | elementwise. **Prototyped, x64** |
| `void simd_fill_f32(float* out, float v, int n)` | `out[i] = v` | elementwise |
| The same eleven with `float64*` and the suffix `_f64`, in `lib/simd64.w` | | x64, win64 and arm64 only: `float64` is a compile error on 32-bit targets, which is why `lib/ndarray64.w` is a separate file too |
| `void simd_add_i32(int32* out, int32* a, int32* b, int n)`, `simd_sub_i32` | Wrapping add and subtract | elementwise |
| `int simd_sum_i32(int32* a, int n)` | Wrapping 32-bit sum, sign-extended | reduction |
| `int simd_min_i32(int32* a, int n)`, `simd_max_i32` | | reduction |
| `int simd_find_byte(char* p, int n, int c)` | Index of the first byte equal to the low 8 bits of `c`, or -1 | byte. **Prototyped, x64** |
| `int simd_count_byte(char* p, int n, int c)` | Number of such bytes | byte |
| `int simd_mismatch(char* a, char* b, int n)` | Index of the first differing byte, or `n` | byte |
| `int simd_find_nonascii(char* p, int n)` | Index of the first byte at or above 0x80, or -1 | byte |

That is 11 + 11 + 5 + 4 = 31 kernels. Three are measured. The others
are in the list because a consumer in the tree has the loop (`add`,
`mul`, the scalar forms, `sum`, `fill`: tensor and ndarray), because the
plan's row names them (`min`, `max`), or because they are the same body
with one instruction changed (`sub`, `count_byte`, `find_nonascii`,
`mismatch`). The integer five have **no caller in the tree**: the only
integer array type, `ndi`, holds word-sized `int`, which is 64 bits on
x64. They are specified so the surface is complete and are built last,
when a caller exists.

Not in the list: a 32-bit integer multiply (SSE2 has none; `pmulld` is
SSE4.1), `relu` and the row and column reductions of `lib/tensor.w`
(each is two more kernels once the first ones exist), byte copy and
fill (an open question below).

### Rules every kernel follows

1. **Length.** `n <= 0` means no elements: an elementwise kernel does
   nothing, `sum` and `dot` return `+0.0`, `min` returns `+infinity` and
   `max` returns `-infinity`, `sum_i32` and `count_byte` return 0,
   `find_*` returns -1, `mismatch` returns 0. Kernels are total. They
   cannot carry `requires` clauses in any case: the compiler rejects a
   contract on a function with an asm body ("contract clauses are not
   allowed on asm function").
2. **Range.** A kernel reads and writes only bytes inside the ranges its
   arguments name. No block read runs past the end, so a buffer may end
   at the last byte of a mapped page. The prototype's test maps a
   buffer against an unreadable page and runs every length up to it.
   This is why NUL-terminated scans are not kernels: a vector `strlen`
   must read past the terminator.
3. **Alignment.** None is required. A pointer may have any address,
   including one that is not a multiple of the element size. Every load
   and store is the unaligned form (`movups`, `movdqu`, `ld1`).
4. **Overlap.** Inputs may overlap each other in any way. An output
   must be either exactly one of the inputs (the same pointer, for an
   in-place update) or disjoint from all of them. A partial overlap is
   undefined: the two bodies would give different results.
5. **Tail.** Whole blocks first, then the remaining elements one at a
   time with scalar instructions. No masked or overlapping final block.
6. **Elementwise float kernels are exact.** Each element is the result
   of the scalar W expression: one IEEE operation per source operation,
   operands in source order, no fused multiply-add, on every target. So
   `simd_axpy_f32` is bit-identical to today's loop, and the matrix
   products built from it are bit-identical to today's (checked: 65,536
   of 65,536 elements at 256x256).
7. **Float reductions use one fixed order on every target.** `sum` and
   `dot` over float32 keep 8 partial sums `s0..s7`, where `sj` adds the
   elements with `i % 8 == j` over the first `n - n % 8` elements; then
   `r = ((s0 + s4) + (s2 + s6)) + ((s1 + s5) + (s3 + s7))`; then the
   last `n % 8` elements are added to `r` one at a time. float64 keeps 4
   partial sums and `r = (s0 + s2) + (s1 + s3)`. That is what two SSE2
   or NEON accumulators compute and what the portable body spells out
   with 8 locals, so x64, arm64, x86 and wasm return **the same bits**.
   It is *not* the left-to-right sum: against today's loop the result
   differs in the last bits (59,433 of 65,536 elements of a 256x256
   `matmul2_nt`, largest relative difference 1.6e-4 on a sum that
   nearly cancels).
8. **NaN and zero.** Any NaN equals any NaN: which payload comes back
   is not specified, as `docs/projects/float.md` already says for scalar
   arithmetic. `min` and `max` return NaN when any element is NaN (the
   vector bodies accumulate an unordered-compare mask; `fmin` does it
   natively on NEON). When the result is zero and both signs occur, the
   sign is not specified. The portable body tests for NaN with
   `(x >= x) == 0`, not `x != x`: on the x86 family W's `!=` is false
   for a NaN against itself (`float.md`, "NaN comparisons diverge"),
   and the prototype's first test tripped on exactly that.
9. **Integer kernels wrap** and are bit-exact. Their portable bodies
   carry `# overflow: wrap` so both bodies agree under
   `--overflow=trap`.
10. **No allocation, no I/O, no global state.** Every kernel is marked
    `@assume_pure` (see "Effects").

### Calling convention of a block

A block is the function's whole entry. It sees the internal convention
`asm_functions.md` documents; the float details below were checked by
the prototype (`movss xmm0,[rsp+24]` reads `s` in `simd_axpy_f32`).

| | `asm x64:` (Linux and win64) | `asm arm64:` (Linux and Darwin) |
| --- | --- | --- |
| Argument `k` of `n` | `[rsp + 8*(n-k+1)]` | `[x28 + 8*(n-k)]` |
| A float32 argument | Its raw bits in the low 4 bytes of its slot | The same |
| A float64 argument | Its raw bits, the whole slot | The same |
| Integer or pointer result | `rax` | `x0` |
| Float result | Raw bits in `eax` (`rax` for float64), so `movd eax,xmm0` | Raw bits in `w0`/`x0`, so `fmov w0,s0` |
| Registers a kernel may use | `rax rcx rdx r8 r9 r10 r11`, `xmm0`..`xmm5` | `x0`..`x17`, `v0`..`v7`, `v16`..`v31` |
| Why those | Caller-saved under both System V and the Microsoft convention (`rsi`, `rdi` and `xmm6`..`xmm15` are callee-saved on Windows), and the promotion pass keeps the locals that live across a call in `r12`..`r15` | `x18` is reserved on Darwin, `x19`..`x29` are callee-saved, the low halves of `v8`..`v15` are callee-saved, `x28` is W's stack, `x30` must survive |

One block per instruction set is all there is to write. There is no
second selection mechanism to add: `lib/__arch__/` substitutes a path
segment per target for whole modules, which stage 1 does not need.

### Dispatch

Compile time only: the block that matches the target, else the portable
body. No `cpuid`, no function pointers, no startup code.

Run-time dispatch to AVX2 is **not** part of stage 1, and the
recommendation is not to plan it. Reasons, with numbers from the
prototype:

- Above the L2 cache the SSE2 kernels are already bounded by memory:
  `dot` is 0.064 ns per element at 4,096 elements, 0.12 at 8,192 to
  65,536 and 0.31 at 524,288. Wider registers do not help there.
- It needs things that do not exist: a VEX encoder in `libs/asm` (there
  are two fixed VEX forms today), and a way for a block to read a
  global, which `asm_functions.md` lists as a limit ("blocks cannot yet
  name W symbols"). The dispatch would have to be a W function calling
  one of two kernels.
- With the fixed 8-lane order, an AVX2 `dot` has one accumulator and
  the same dependency chain as two SSE2 accumulators. It would gain
  nothing without changing the order, and the order is the contract.

The 8-lane order is what keeps the door open at no cost: one YMM
register is 8 float32 lanes, so an AVX2 body for the elementwise
kernels could be added later and return the same bits.

### What `libs/asm` needs

`./bin/wv2 deps w.w | grep libs/asm` lists every file of the assembler:
it is in the compiler's import closure, so it is compiled by the pinned
seed, must stay in seed syntax, and a change needs `verify` and
`verify_x64`.

**x86 and x64: done in this branch, encode side.** `asm_enc_packed` in
`libs/asm/x86_encode.w` (237 lines) encodes 127 mnemonics, the whole
regular SSE/SSE2 class over XMM registers:

| Group | Mnemonics |
| --- | --- |
| Float arithmetic, `ps`/`pd`/`ss`/`sd` | `add mul sub div min max sqrt cmp` |
| Float logic and layout, `ps`/`pd` | `and andn or xor unpckl unpckh shuf movu mova movmsk` |
| Other float | `rsqrtps rcpps movhlps movlhps cvtdq2ps cvtps2dq cvttps2dq cvtps2pd cvtpd2ps cvtdq2pd` |
| Integer moves and shuffles | `movdqa movdqu pshufd pshuflw pshufhw pmovmskb` |
| Integer `66 0f xx` (49) | `padd* psub* pcmpeq* pcmpgt* pand pandn por pxor pmin* pmax* pavg* pmul* pmaddwd psadbw punpck* pack*` |
| Shifts (10) | `psllw pslld psllq psrlw psrld psrlq psraw psrad` by register or immediate, `pslldq psrldq` |

It is reached last in `asm_x86_encode`, so no existing mnemonic changes
its bytes or pays for the lookup. `tests/asm_sse2_packed_test.w` checks
171 encodings byte for byte against the GNU assembler and 18 operand
shapes that must be refused. What the three prototype kernels use:

| Kernel | New encodings it needs |
| --- | --- |
| `simd_dot_f32` | `xorps movups mulps addps movhlps movaps shufps` (plus the existing `movss mulss addss movd`) |
| `simd_axpy_f32` | `shufps movaps movups mulps addps` |
| `simd_find_byte` | `punpcklbw punpcklwd pshufd movdqu pcmpeqb pmovmskb` (plus the existing `movd bsf`) |

Still to do on x86 for stage 1: decoder rows and corpus lines for the
same instructions, so `wdbg` and the disassembler show a kernel as text
(about 80 lines in `libs/asm/x86_decode.w`, whose 0f path already
handles the scalar forms the same way); `movq xmm,xmm` and the
`movlps`/`movhps` memory forms if a kernel wants them.

**arm64: not started, and larger.** The A64 text assembler knows 63
integer and system mnemonics and no register but `xN`/`wN`. Stage 1 needs:

| Need | Forms |
| --- | --- |
| Operand model | Vector registers with an arrangement (`v0.4s`, `v0.2d`, `v0.16b`), scalar FP registers (`s0`, `d0`), the `{v0.4s}` list of `ld1`/`st1`, a post-index immediate |
| Load, store | `ld1`/`st1` with post-index, `ldr`/`str` of `sN`/`dN` with post-index and unsigned offset |
| Float | `fadd fsub fmul fmin fmax` vector and scalar, `faddp` (scalar pairwise), `fminv`/`fmaxv`, `fmov` between general and FP registers |
| Integer and byte | `add sub cmeq cmgt and orr bic smin smax addv` vector, `dup` from a general register, `movi #0`, `ext`, `shrn` (the 64-bit match-mask idiom for byte search), `umaxv`, and scalar `rbit`/`clz` |

About 30 instruction forms. From the size of the existing files
(`arm64_text.w` 194 lines, `arm64_encode.w` 369) and of the x86 work
above, the estimate is 400 to 500 lines of parser and encoder plus a
byte-exact test against `llvm-mc`, and about 200 more if the decoder
follows. The prototype shows the fallback until then: its NEON
`simd_dot_f32` writes each vector instruction as a `db` word with the
instruction in a comment.

### How it meets the rest of the tool chain

| Surface | What happens | Action in stage 1 |
| --- | --- | --- |
| Seed | The pinned seed (v0.3.0) rejects an `asm` block (`Cannot find symbol: 'asm'`). No file in `lib/`, `structures/` or `libs/` has one today | `lib/simd.w` must stay out of `w.w`'s import graph. Nothing in the compiler needs it |
| `--no-asm` | Compiles every portable body | Each kernel test has a `--no-asm` step |
| Effects (`docs/projects/effect_marks.md`) | An asm body is every effect: on x64 the prototype kernels report `["io", "alloc", "global_write", "asm"]`, on wasm `[]`. A `@pure` caller is rejected on one target and accepted on another | Mark every kernel `@assume_pure` (checked here: it gives `[]` and lets a `@pure` caller compile). A test asserts that each kernel's set under `--no-asm` without the mark is empty, so the mark claims only that the block matches the portable body, which the differential test covers |
| `--safe` | `safe: assembly function bodies are not supported`; and with `--no-asm` the `float*` parameters are rejected as raw pointers | `lib/simd.w` is not usable from `--safe` code in stage 1. A checked front (`float[]` slices, lengths compared, then the kernel) inside the audited runtime is a follow-up with its own pin |
| Script profile | `script profile: asm blocks are not allowed` applies to script files, not to modules the host loaded into the base session | A host that wants scripts to use kernels imports `lib/simd.w` itself |
| `--kernel-codegen` | `sse.w` refuses to emit float code, but an asm block's instructions are not inspected | Add the same refusal for a block that names an XMM register under the flag. A few lines in `code_generator/asm_body.w` |
| Crash reports | A fault inside the prototype's `simd_find_byte` is reported with the right function and all callers, but the line is stale (`lib/crash.w:545`) and the trace is marked heuristic, because a block has no frame and no line rows | Emit one DWARF line row per block, at the function's line (already listed under "Follow-ups" in `asm_functions.md`) |
| Debugger | Cannot step through a block; the decoder does not know the packed instructions | The decoder rows above |
| Front ends, `tests/parser_generator/w.pg`, `wfmt` | No change: `asm_block_stmt` exists and both front ends and `--ast-required` compile the prototype | None |

### Tests

One generated table drives every kernel, as the prototype does for
three:

- Each kernel against a reference written in the test, **bit for bit**,
  for every length from 0 to 67 and every byte offset 0 to 15 of each
  buffer, on random data from a fixed seed. Float results compare as
  32 or 64 bits with "any NaN equals any NaN" and, for `min`/`max` only,
  "any zero equals any zero".
- Special values at every position of every length up to 19: NaN, both
  infinities, `-0.0`, the smallest subnormal, the largest and the most
  negative finite value.
- One input whose answer differs between the fixed order and the
  left-to-right order, so a kernel that became a plain loop fails.
- For elementwise kernels, the elements past `n` are checked unchanged,
  and the in-place form is checked.
- A buffer that ends at an unreadable page, every length.
- The run that must use the blocks asserts it did (an `asm` probe
  function returns 1), and a second step builds with `--no-asm` and
  holds the portable bodies to the same references.
- Targets: x86 (portable), x64, `--no-asm` x64, arm64 under qemu.
  win64 and `arm64_darwin` run where those suites run.

On the prototype this killed the three kernel mutations tried by hand
(a wrong reduction shuffle, a block read past the end, a dropped bit of
the match mask); a fourth, a shorter vector loop with a longer scalar
tail, is equivalent and passed, as it should.

### Adoption

Adoption is a separate change per consumer, because one of them changes
results:

- `lib/tensor.w`: `tensor_axpy_into`, `tensor_add_into`,
  `tensor_sub_into`, `tensor_mul_into`, the scalar forms and
  `tensor_fill` become one kernel call each on the CPU path.
  `tensor_matmul2` becomes "zero the row, then one `axpy` per `k`" and
  `tensor_matmul2_tn` the same over `p`: both bit-identical to today.
  `tensor_matmul2_nt` becomes one `dot` per element and `tensor_sum` one
  `sum`: **their low bits change**, and any test that compares them
  exactly must move to the new values.
- `lib/ndarray.w`: the generic `ndx_*` bodies stay as they are for
  `int`; `ndf_*` and `ndf64_*` call the kernels. `ndx_sum`'s comment
  promises a left-to-right sum, and `lib/ndarray_par.w` is tested
  against it. Changing `ndf_sum` is a decision of its own; adding
  `ndf_sum_fast` is the conservative form.

## Measurements

Machine: Intel Xeon (AVX-512 and SHA-NI capable, 2.30 GHz nominal),
4 cores shared with other builds (load average 8 to 10 during the runs),
Linux x64. Times are the minimum over 3 runs of the benchmark, each run
itself the best of 5 timings; they move by a few percent. Instruction
counts are callgrind's and are exact. Reproduce with:

```
./bin/wv2 x64 tests/simd_proto_bench.w -o bin/simd_proto_bench
./bin/simd_proto_bench
./bin/wv2 x64 --no-asm tests/simd_proto_bench.w -o bin/simd_proto_bench_noasm
./bin/simd_proto_bench_noasm
valgrind --tool=callgrind bin/simd_proto_bench one matmul2_kernel 256 1
```

### Kernels alone

ns per element. "Plain" is the loop the tree has today, "SSE2" the
kernel's asm body, "portable" the kernel's W body (`--no-asm`).

| Kernel | n | plain | SSE2 | portable | SSE2 speedup | portable speedup |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `dot_f32` | 7 | 1.78 | 1.19 | 2.94 | 1.5 | 0.6 |
| | 16 | 1.92 | 0.34 | 1.78 | 5.6 | 1.1 |
| | 128 | 2.87 | 0.106 | 1.10 | 27 | 2.6 |
| | 1,024 | 3.36 | 0.070 | 1.08 | 48 | 3.1 |
| | 8,192 | 3.39 | 0.116 | 1.27 | 29 | 2.7 |
| | 65,536 | 3.39 | 0.119 | 1.05 | 28 | 3.2 |
| | 524,288 | 3.48 | 0.308 | 1.22 | 11 | 2.8 |
| `axpy_f32` | 16 | 1.28 | 0.36 | 1.75 | 3.6 | 0.7 |
| | 128 | 1.04 | 0.112 | 1.07 | 9.3 | 1.0 |
| | 1,024 | 1.05 | 0.087 | 1.29 | 12 | 0.8 |
| | 8,192 | 1.04 | 0.109 | 1.05 | 9.6 | 1.0 |
| | 65,536 | 1.02 | 0.122 | 1.04 | 8.4 | 1.0 |
| | 524,288 | 1.06 | 0.305 | 1.36 | 3.5 | 0.8 |
| `find_byte` (no match) | 7 | 1.35 | 1.19 | 1.42 | 1.1 | 0.9 |
| | 16 | 0.82 | 0.40 | 0.90 | 2.0 | 0.9 |
| | 128 | 0.39 | 0.066 | 0.40 | 5.9 | 1.0 |
| | 1,024 | 0.26 | 0.040 | 0.28 | 6.6 | 1.0 |
| | 8,192 | 0.26 | 0.026 | 0.26 | 10 | 1.0 |
| | 65,536 | 0.25 | 0.024 | 0.26 | 10 | 1.0 |
| | 524,288 | 0.25 | 0.023 | 0.25 | 11 | 1.0 |

Three things to read from it:

- The reduction's portable body is itself 2.6 to 3.2 times faster than
  today's loop, on every target, because eight accumulators break the
  dependency chain through the stack frame. x86 and wasm get that
  without any asm.
- Elementwise and byte kernels gain nothing from their portable bodies.
  Their speedup is the asm body's alone.
- Nothing regresses at short lengths with an asm body. Byte search does
  not pay below about 16 bytes.

Instructions per element (callgrind, n = 4,096):

| | plain | SSE2 | portable |
| --- | ---: | ---: | ---: |
| `dot_f32` | 19.0 | 1.40 | 16.4 |
| `axpy_f32` | 19.0 | 1.89 | 19.0 |
| `find_byte` | 6.0 | 0.52 | 7.0 |

### Where the factor comes from

The same dot product, 4,096 elements, five ways:

| Version | ns per element | Instructions per element | Against plain |
| --- | ---: | ---: | ---: |
| Plain W loop | 3.33 | 19.0 | 1.0 |
| Portable kernel body (8 partial sums in W) | 1.04 | 16.4 | 3.2 |
| The plain loop as scalar assembly, one accumulator in a register | 0.50 | 6.0 | 6.7 |
| SSE2 kernel | 0.064 | 1.40 | 52 |

Leaving the code generator is worth 6.7 times before a single vector
instruction is used. Four lanes and a second accumulator are worth the
other 7.8.

### The tensor fallback

`lib/tensor.w`'s three matrix products at 256x256x256 (16.8 million
inner elements each), the loops copied verbatim against the same
products built from the kernels:

| Product | Today | With kernels | Speedup | `Ir` today | `Ir` with kernels | Result |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `tensor_matmul2` (`out = a @ b`) | 56.9 ms | 1.90 ms | 30 | 421,203,791 | 34,283,607 | Bit-identical |
| `tensor_matmul2_tn` (`aT @ b`) | 54.5 ms | 1.88 ms | 29 | 421,203,795 | 34,410,349 | Bit-identical |
| `tensor_matmul2_nt` (`a @ bT`) | 53.6 ms | 1.61 ms | 33 | 421,203,799 | 26,087,265 | Rounding differs in 59,433 of 65,536 elements |

With the portable bodies only (`--no-asm`, what x86 and wasm would run)
the same three are 2.7, 2.5 and 3.0 times faster than today.

### arm64

The NEON `simd_dot_f32` passes the whole test under
`qemu-aarch64-static`, including the bit-for-bit comparison with the
reference that the SSE2 body passes: the fixed order holds across the
two instruction sets. There are no arm64 timings: an emulator's times
say nothing about hardware.

### The lane-count question

A second dot product with 16 partial sums (four XMM accumulators) was
measured against the 8-lane one:

| n | 8 lanes | 16 lanes |
| ---: | ---: | ---: |
| 16 | 0.343 | 0.435 |
| 64 | 0.139 | 0.147 |
| 256 | 0.089 | 0.081 |
| 1,024 | 0.070 | 0.065 |
| 4,096 | 0.066 | 0.062 |
| 16,384 and up | equal within 4% | |

On this processor 16 lanes buy at most 9% in the L1 cache and lose at
short lengths. A processor with a slower float add would show more for
16 (the 8-lane loop is bounded by add latency). The choice is permanent
once code depends on the bits, so it is an open question below.

## Costs

- **Results change for reductions.** `sum` and `dot` are not the
  left-to-right sum. Code that adopts them gets different low bits,
  once, and the same bits on every target afterwards.
- **A second body per kernel per instruction set.** 31 kernels on two
  instruction sets is 62 blocks of 30 to 45 lines, about 2,300 lines of
  assembly in strings, plus 31 portable bodies. The prototype's three
  kernels are 247 lines including comments.
- **Compile time for importers.** Importing the three prototype kernels
  adds 11.0 million instructions to a compile (1.3% of an empty
  program's 847 million). The whole library would be about ten times
  that. Programs that do not import it pay nothing.
- **Code size.** 137, 143 and 118 bytes for the three x64 blocks. The
  tree has no dead-function elimination yet, so an importer carries all
  31, about 4 KiB.
- **Effects are asserted, not computed** (`@assume_pure`), and
  `--safe` code cannot call the kernels.
- **Assembly is harder to review than W**, and a kernel bug is silent
  data corruption. The differential test is the mitigation; it is why
  every kernel has a reference and why partial overlap is undefined
  rather than "probably fine".
- **`libs/asm` grows**, in the seed-compiled closure: 237 lines now,
  400 to 500 for NEON.

## What it deliberately does not do

- **No NUL-terminated string kernels.** They must read past the end.
  `strlen`/`strcmp` stay with the scalar asm bodies `asm_functions.md`
  plans.
- **No run-time CPU detection**, so no AVX2, and none of the
  instructions that need it: SHA-NI, CRC32C, `pclmulqdq`, `pshufb`, or
  ARM's SHA, CRC and PMULL extensions. Hash and checksum acceleration
  is the same mechanism (detect once, pick a body) applied to a
  different list. It belongs in a design of its own that settles the
  dispatch question once; `sha256_block_w` at 5.8% of a self-compile is
  its first customer. Vector base64 and full UTF-8 validation need
  `pshufb` (SSSE3) and go with it.
- **No auto-vectorisation.** The compiler does not turn a loop into a
  kernel call. `docs/projects/codegen_gap_plan.md` section 5.3 already
  rules that out for want of an IR.
- **No x86 (32-bit) or wasm blocks.**
- **No matrix-product kernel.** Products are built from `axpy` and
  `dot`. A cache-blocked `matmul` is a later kernel if a profile asks.
- **No strided kernels.** Every kernel walks contiguous elements. That
  is why `tensor_matmul2` is rewritten row-wise instead of getting a
  strided dot product.
- **No `--safe` surface** in stage 1.

## Alternatives considered

| Alternative | Why not |
| --- | --- |
| Kernels as `db` bytes, no assembler work | Works today, and the prototype's NEON body does it. Unreviewable: a kernel is then a table of hex with comments that nothing checks. Acceptable as a bridge for arm64, not as the end state |
| C kernels through `c_import` or `extern` | W's release builds have no C compiler dependency by decision (`rust_gap_plan.md`, 2026-12-16), and a foreign call costs a shim per call |
| The LLVM offload (`bin/wllvm`) for numeric files | A yardstick and oracle by the same decision, not a build mode |
| Let the code generator catch up (Wave B, a float register class) | Worth doing and worth 6.7 times on this loop (the scalar-assembly row). It does not reach the kernel's 52, and it is not scheduled |
| Statement-level `asm_native:` blocks inside W loops | Its design excludes SSE constraints, it turns off register promotion in the function, and it is x64-only |
| A `struct vec4f` with overloaded operators | Measured: slower than the plain loop. See stage 2 |
| GPU only (`gpu for`, `lib/tensor.w`) | That is the fast path already. This is for the machines without one, which is where the fallback runs |

## Stage 2: a `simd[T, N]` value type

Stage 2 would let a user write the loop instead of calling a stock
kernel: `acc = acc + load(a, i) * load(b, i)` with `acc` a four-lane
value.

### What is actually missing

The plan says stage 2 waits for the register allocator of the Rust-gap
plan's unit C5, because `code_generator/sse.w` uses XMM registers only
inside a single operation. The claim about `sse.w` is exact. What stands
behind it is three separate gaps:

1. **A value wider than the accumulator.** Every expression result is
   one word in `rax`; every temporary is one word. A struct value is an
   address. A 128-bit value is neither, so it needs a new value category
   in the type table and in both expression lowerings.
2. **Floats are not register values at all**, scalar ones included (the
   listing at the top).
3. **Promotion covers integers and pointers only** (`regalloc_type_ok`),
   and unit B4 of the codegen plan, which C5 points to,
   is "linear scan over every scalar and pointer local" with register
   arguments. It does not mention a float or vector register class. **So
   C5 as written would not unblock stage 2.** It has to grow an XMM and
   NEON class first.

### Two cheaper forms, measured

Both compute the prototype's dot product in the same fixed order and
return the same bits as the kernel (asserted in the benchmark).

| Form | ns per element | Instructions per element | Against plain (3.33) | Against the kernel (0.064) |
| --- | ---: | ---: | ---: | ---: |
| `struct vec4f` with `operator+` and `operator*` written in W | 8.1 | 72.1 | 0.41 (2.4 times **slower**) | 127 times slower |
| The same operators, each calling an SSE2 body | 8.0 | 57.1 | 0.42 | 125 times slower |
| One fused SSE2 call per four lanes (`acc += a * b` on pointers, no operators) | 0.29 | 4.9 | 11 | 4.5 times slower |
| Model of a compiler vector type **without** register-resident locals: index and pointers in registers as today, the two accumulators in the stack frame | 0.26 | 1.9 | 13 | 4.1 times slower |
| The kernel | 0.064 | 1.40 | 52 | 1.0 |

The operator-overloading route (`docs/projects/operator_overloading.md`:
an operator use is a function call with a return buffer) fails outright:
every lane-wise operation is a call that copies two structs in and one
out, and vector instructions underneath do not change that. A library
type cannot deliver stage 2.

A compiler type without the allocator is not useless (13 times over
today), but it is four times behind a kernel that already exists for
the same loop, and it would be built on the frame-resident path that an
XMM register class then replaces.

### What it would touch

| Area | Work |
| --- | --- |
| Type table | A vector category: element type, lane count, 16-byte size and alignment. `type_float_kind` alone is consulted 64 times in 23 files of `compiler/`, `grammar/`, `code_generator/` and `debugger/`; a vector category meets most of those sites |
| Syntax | `simd[float, 4]` in `grammar/type_name.w`, lane constructors, loads and stores, lane access; `tests/parser_generator/w.pg`; `tools/wfmt_lib.w` |
| Expressions, twice | Lane-wise `+ - * /`, comparisons producing masks, select, in the streaming rules and in `grammar/ast_expression.w` with `code_generator/expression_ast.w`, and `--ast-required` |
| Code generation | Packed emitters beside the scalar ones in `sse.w` for x86/x64, NEON for arm64, and for wasm either simd128 (a new opcode space, and an engine requirement) or lane-by-lane scalar code. x86-32 needs a decision |
| Calling conventions | Passing and returning a 16-byte value between W functions on x86, x64, win64, arm64 Linux and Darwin, and at the C boundary (`code_generator/ffi.w`, `c_abi.w`), where each platform has its own rule for `__m128`-like values |
| Allocation | An XMM and NEON register class in the promotion pass (or in B4), with save and restore around calls |
| Tools | `debugger/locals.w` and `inspect.w`, DWARF vector types, `symbols --layout`, the retained forest and its readers (`compiler/safe.w`, the LLVM yardstick), effect analysis |
| Tests | Every operator, element type and lane count on five targets and two front ends, differential against scalar code |

This is the size of the scalar float feature again, plus the allocator
work: weeks of compiler change across about 30 files, against stage 1's
library and one assembler extension.

### Recommendation: no-go now; not before three things

Do not start stage 2 until all of these hold:

1. **Stage 1 has shipped and been used**, so the question "which loops
   could users not express as kernel calls?" has an answer from real
   code. Today every hot loop found in the tree is on the kernel list.
2. **Scalar floats live in XMM registers**: the allocator (B4/C5) has a
   float class. That is worth 6.7 times on scalar float loops by itself,
   it is the prerequisite the plan meant, and it is not in B4's text
   today. It should be added there.
3. **Checkpoint B of the AST plan has retired the streaming front end**,
   so the expression work is done once, not twice.

Then stage 2 becomes "a second register class and packed emitters" on
top of machinery that exists, instead of a parallel code path that gets
rewritten. Until then the answer to "I need a loop the kernels do not
cover" is a new kernel, which costs one function and one test table
row.

## Build plan

Each stage ends with a test that must pass.

| Stage | Work | Test |
| --- | --- | --- |
| 1a (done here) | Packed SSE/SSE2 encodings in `libs/asm/x86_encode.w`. Prototype kernels, test and benchmark | `asm_sse2_packed_test` (171 encodings against GNU as); `simd_proto_test` on x86, x64, `--no-asm` and arm64; `verify`, `verify_x64` |
| 1b | `lib/simd.w` with the eleven float32 kernels, x64 blocks, portable bodies, `@assume_pure`; the generated test table; one DWARF line row per block; the `--kernel-codegen` refusal | `simd_test` on x86, x64, `--no-asm`, arm64 (portable there until 1d); a fixture for the refusal; the crash-report line is the kernel's |
| 1c | Adoption in `lib/tensor.w` and `ndf_*`; benchmark row in `tests/bench/` | The benchmark's bit-identity checks for the `axpy`-built products; tensor and ndarray tests updated for the `dot` and `sum` values |
| 1d | NEON in the A64 text assembler; `asm arm64:` blocks for the float32 kernels | A byte-exact encoder test against `llvm-mc`; `simd_test_arm64`; `verify_arm64` |
| 1e | `lib/simd64.w` (float64, x64 and arm64) | The same table at 64 bits |
| 1f | Byte kernels (`find_byte`, `count_byte`, `mismatch`, `find_nonascii`) and their first callers (`lib/bytes.w` compare, `lib/utf8.w` ASCII runs) | The table; the page-boundary test |
| 1g | x86 decoder rows for the packed instructions | Corpus lines in `tests/asm/corpus_x64.txt` round-trip |
| Last | Integer kernels | Only when a caller exists |

1b and 1c together are the part that pays: they need nothing from arm64
and deliver the numbers above on x64 and the portable 2.5 to 3 times
elsewhere.

## Open questions, with a recommendation for each

1. **Build stage 1?** Recommended: yes, 1b and 1c first.
2. **Stage 2?** Recommended: no-go now; revisit when the three
   conditions above hold. Ask the Rust-gap plan to add a float register
   class to C5/B4.
3. **The float reduction order: 8 lanes, 16 lanes, or left to right?**
   Recommended: 8 lanes for float32 and 4 for float64, as specified.
   Left to right keeps today's bits and gives up the vector speedup for
   `sum` and `dot` (a reduction in one accumulator cannot use lanes).
   16 lanes measured at most 9% faster here and slower on short
   vectors, and doubles the portable body. This is the one decision
   that cannot be changed later without changing results.
4. **`min`/`max` with NaN: propagate, or leave unspecified?**
   Recommended: propagate (any NaN gives NaN), at the cost of one
   compare and one `or` per block on SSE2. Unspecified is faster and
   means two targets may disagree on the same input.
5. **AVX2 with run-time dispatch?** Recommended: no. Revisit only with
   a profile that shows an L1-resident elementwise kernel dominating.
6. **An `asm x86:` body for 32-bit x86?** Recommended: no. The encoder
   already handles it (the test has 32-bit rows), so it can be added
   per kernel later; x86 is the bootstrap target, not a performance
   target, and a byte kernel there would make SSE2 a requirement for
   integer-only programs.
7. **Byte copy and fill (`memcpy`, `memset`) in this library?**
   Recommended: decide after 1f, with a measurement. The tree has no
   such primitive, so the benefit may be large, but it is a different
   adoption problem (hundreds of hand loops) and `rep movsb` may be the
   right body rather than SSE2. Not measured here.
8. **Change `ndf_sum` and `tensor_sum` to the fixed order, or add
   `_fast` variants?** Recommended: change `tensor_sum` (its GPU path
   already sums in thread order, so it has no order to keep) and add
   `ndf_sum_fast`, leaving `ndf_sum` as the documented left-to-right
   reference that `lib/ndarray_par.w` is tested against.
9. **Hash and checksum acceleration (SHA-NI, CRC, PMULL)?**
   Recommended: a separate design, after stage 1, that owns run-time
   detection.
10. **Keep the committed x86 encodings if stage 1 is declined?**
    Recommended: yes. They are inert for existing programs, tested, and
    make any future hand-written kernel legible.
