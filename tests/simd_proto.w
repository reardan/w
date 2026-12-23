/*
PROTOTYPE for docs/projects/simd.md (unit S2 of the rattle gap plan): three
of the proposed lib/simd.w buffer kernels, written the way stage 1 would
ship them, so the design's numbers are measured and not estimated. This is
not the library: nothing outside tests/ imports it, and it goes away when
lib/simd.w lands.

Each kernel is an `asm x64:` body (SSE2, unaligned loads, no reads or
writes outside the given range) followed by the portable W body that every
other target and every --no-asm build compiles. The portable body is the
specification: tests/simd_proto_test.w checks that both give the same
bits.

Register rule for the x64 blocks: only rax rcx rdx r8-r11 and xmm0-xmm5,
which are caller-saved under both the System V and the Microsoft
convention, so one block serves Linux and win64. Arguments arrive on W's
stack (argument k of n at [rsp + 8*(n-k+1)]), a float as its raw bits in
the low half of its slot; a float result goes back as raw bits in eax.

simd_dot_f32 also carries an `asm arm64:` body (NEON), to show the same
reduction order on a second instruction set. libs/asm has no NEON
encodings, so its vector instructions are `db` words, each with the
instruction it encodes (bytes from llvm-mc); stage 1 replaces them with
text once the A64 assembler learns them.
*/
import lib.lib


/*
Sum of a[i] * b[i] over 0 <= i < n, as float32, in a FIXED order that does
not depend on the target:

	8 partial sums s0..s7, where sj adds the products with i % 8 == j over
	the first n - n % 8 elements, in increasing i;
	r = ((s0 + s4) + (s2 + s6)) + ((s1 + s5) + (s3 + s7));
	then the last n % 8 products are added to r one at a time.

That is what two 4-lane accumulators compute, and one 8-lane register
would. It is not the left-to-right sum: the result differs from a plain
loop in the last bits. n <= 0 gives +0.0. a and b may overlap.
*/
float simd_dot_f32(float* a, float* b, int n):
	asm x64:
		"mov r8,[rsp+24]"         # a
		"mov r9,[rsp+16]"         # b
		"mov rcx,[rsp+8]"         # n
		"xorps xmm0,xmm0"         # s0..s3
		"xorps xmm1,xmm1"         # s4..s7
		"xor eax,eax"             # i
		"mov rdx,rcx"
		"and rdx,-8"              # n - n % 8
		"jmp test8"
		"loop8:"
		"movups xmm2,[r8+rax*4]"
		"movups xmm3,[r9+rax*4]"
		"mulps xmm2,xmm3"
		"addps xmm0,xmm2"
		"movups xmm4,[r8+rax*4+16]"
		"movups xmm5,[r9+rax*4+16]"
		"mulps xmm4,xmm5"
		"addps xmm1,xmm4"
		"add rax,8"
		"test8:"
		"cmp rax,rdx"
		"jl loop8"
		"addps xmm0,xmm1"         # s0+s4, s1+s5, s2+s6, s3+s7
		"movhlps xmm1,xmm0"       # s2+s6, s3+s7
		"addps xmm0,xmm1"         # (s0+s4)+(s2+s6), (s1+s5)+(s3+s7)
		"movaps xmm1,xmm0"
		"shufps xmm1,xmm1,1"
		"addss xmm0,xmm1"
		"jmp test1"
		"loop1:"
		"movss xmm2,[r8+rax*4]"
		"mulss xmm2,[r9+rax*4]"
		"addss xmm0,xmm2"
		"add rax,1"
		"test1:"
		"cmp rax,rcx"
		"jl loop1"
		"movd eax,xmm0"
		"ret"
	asm arm64:
		"ldr x1,[x28,#16]"        # a
		"ldr x2,[x28,#8]"         # b
		"ldr x3,[x28]"            # n
		"db 0x00,0xe4,0x00,0x4f"  # movi v0.16b,#0          s0..s3
		"db 0x01,0xe4,0x00,0x4f"  # movi v1.16b,#0          s4..s7
		"cmp x3,#8"
		"b.lt reduce"
		"loop8:"
		"db 0x22,0x78,0xdf,0x4c"  # ld1 {v2.4s},[x1],#16
		"db 0x43,0x78,0xdf,0x4c"  # ld1 {v3.4s},[x2],#16
		"db 0x24,0x78,0xdf,0x4c"  # ld1 {v4.4s},[x1],#16
		"db 0x45,0x78,0xdf,0x4c"  # ld1 {v5.4s},[x2],#16
		"db 0x42,0xdc,0x23,0x6e"  # fmul v2.4s,v2.4s,v3.4s
		"db 0x84,0xdc,0x25,0x6e"  # fmul v4.4s,v4.4s,v5.4s
		"db 0x00,0xd4,0x22,0x4e"  # fadd v0.4s,v0.4s,v2.4s
		"db 0x21,0xd4,0x24,0x4e"  # fadd v1.4s,v1.4s,v4.4s
		"sub x3,x3,#8"
		"cmp x3,#8"
		"b.ge loop8"
		"reduce:"
		"db 0x00,0xd4,0x21,0x4e"  # fadd v0.4s,v0.4s,v1.4s
		"db 0x01,0x40,0x00,0x6e"  # ext v1.16b,v0.16b,v0.16b,#8
		"db 0x00,0xd4,0x21,0x4e"  # fadd v0.4s,v0.4s,v1.4s
		"db 0x00,0xd8,0x30,0x7e"  # faddp s0,v0.2s
		"cmp x3,#1"
		"b.lt done"
		"loop1:"
		"db 0x22,0x44,0x40,0xbc"  # ldr s2,[x1],#4
		"db 0x43,0x44,0x40,0xbc"  # ldr s3,[x2],#4
		"db 0x42,0x08,0x23,0x1e"  # fmul s2,s2,s3
		"db 0x00,0x28,0x22,0x1e"  # fadd s0,s0,s2
		"sub x3,x3,#1"
		"cbnz x3,loop1"
		"done:"
		"db 0x00,0x00,0x26,0x1e"  # fmov w0,s0
		"ret"
	float s0 = 0.0
	float s1 = 0.0
	float s2 = 0.0
	float s3 = 0.0
	float s4 = 0.0
	float s5 = 0.0
	float s6 = 0.0
	float s7 = 0.0
	int i = 0
	int n8 = n & -8
	while (i < n8):
		s0 = s0 + a[i] * b[i]
		s1 = s1 + a[i + 1] * b[i + 1]
		s2 = s2 + a[i + 2] * b[i + 2]
		s3 = s3 + a[i + 3] * b[i + 3]
		s4 = s4 + a[i + 4] * b[i + 4]
		s5 = s5 + a[i + 5] * b[i + 5]
		s6 = s6 + a[i + 6] * b[i + 6]
		s7 = s7 + a[i + 7] * b[i + 7]
		i = i + 8
	float r = ((s0 + s4) + (s2 + s6)) + ((s1 + s5) + (s3 + s7))
	while (i < n):
		r = r + a[i] * b[i]
		i = i + 1
	return r


/*
y[i] = y[i] + s * x[i] for 0 <= i < n. Each element is computed exactly as
the scalar expression computes it (one multiply, one add, no fused
multiply-add), so the result is bit-identical to the plain loop on every
target. x and y must be the same buffer or not overlap at all.
*/
void simd_axpy_f32(float* y, float s, float* x, int n):
	asm x64:
		"mov r8,[rsp+32]"         # y
		"movss xmm0,[rsp+24]"     # s
		"shufps xmm0,xmm0,0"
		"mov r9,[rsp+16]"         # x
		"mov rcx,[rsp+8]"         # n
		"xor eax,eax"             # i
		"mov rdx,rcx"
		"and rdx,-8"
		"jmp test8"
		"loop8:"
		"movaps xmm1,xmm0"
		"movups xmm2,[r9+rax*4]"
		"mulps xmm1,xmm2"         # s * x
		"movups xmm3,[r8+rax*4]"
		"addps xmm3,xmm1"         # y + s * x
		"movups [r8+rax*4],xmm3"
		"movaps xmm1,xmm0"
		"movups xmm4,[r9+rax*4+16]"
		"mulps xmm1,xmm4"
		"movups xmm5,[r8+rax*4+16]"
		"addps xmm5,xmm1"
		"movups [r8+rax*4+16],xmm5"
		"add rax,8"
		"test8:"
		"cmp rax,rdx"
		"jl loop8"
		"jmp test1"
		"loop1:"
		"movaps xmm1,xmm0"
		"mulss xmm1,[r9+rax*4]"
		"movss xmm3,[r8+rax*4]"
		"addss xmm3,xmm1"
		"movss [r8+rax*4],xmm3"
		"add rax,1"
		"test1:"
		"cmp rax,rcx"
		"jl loop1"
		"ret"
	int i = 0
	while (i < n):
		y[i] = y[i] + s * x[i]
		i = i + 1


/*
Index of the first byte equal to c (its low 8 bits) in p[0 .. n), or -1.
Reads only bytes inside the range, and none past the first match's
16-byte block.
*/
int simd_find_byte(char* p, int n, int c):
	asm x64:
		"mov r8,[rsp+24]"         # p
		"mov rcx,[rsp+16]"        # n
		"mov rdx,[rsp+8]"         # c
		"movd xmm0,edx"
		"punpcklbw xmm0,xmm0"
		"punpcklwd xmm0,xmm0"
		"pshufd xmm0,xmm0,0"      # 16 copies of the byte
		"xor eax,eax"             # i
		"mov r9,rcx"
		"and r9,-16"
		"jmp test16"
		"loop16:"
		"movdqu xmm1,[r8+rax]"
		"pcmpeqb xmm1,xmm0"
		"pmovmskb r10d,xmm1"
		"test r10d,r10d"
		"jne found"
		"add rax,16"
		"test16:"
		"cmp rax,r9"
		"jl loop16"
		"jmp test1"
		"loop1:"
		"cmp [r8+rax],dl"
		"je done"
		"add rax,1"
		"test1:"
		"cmp rax,rcx"
		"jl loop1"
		"mov rax,-1"
		"ret"
		"found:"
		"bsf r10d,r10d"
		"add rax,r10"
		"done:"
		"ret"
	int want = c & 255
	int i = 0
	while (i < n):
		if ((p[i] & 255) == want): return i
		i = i + 1
	return -1
