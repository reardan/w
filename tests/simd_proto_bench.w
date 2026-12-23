# wbuild: target=simd_proto_bench_smoke_test tag=tests dep=wv2
# wbuild: step="bin/wv2 x64 tests/simd_proto_bench.w -o bin/simd_proto_bench"
# wbuild: step="bin/simd_proto_bench smoke" expect_stdout="simd_proto_bench: ok"
/*
Measurements for docs/projects/simd.md (unit S2 of the rattle gap plan).
x64 Linux only. Three groups, each "the loop as the tree has it today"
against "the same work through a tests/simd_proto.w kernel":

  kernels   dot product, axpy and byte search, by length, in ns per
            element;
  tensor    the CPU fallback loops of lib/tensor.w's three matmuls,
            copied here because a program that imports lib.tensor does
            not start without libcuda.so.1 (the dynamic linker resolves
            it eagerly), against the same products built from the
            kernels;
  vec4f     the stage 2 question: a library `struct vec4f` with
            overloaded operators (W bodies; W bodies over SSE2 bodies;
            one fused SSE2 call per four lanes), computing the same dot
            product; the plain loop as scalar assembly; and a model of
            a compiler vector type whose locals stay in the stack frame;
            and the dot product with sixteen partial sums instead of
            eight (the lane-count question).

	bin/simd_proto_bench                 the whole table
	bin/simd_proto_bench smoke           every workload once, small (the test)
	bin/simd_proto_bench one NAME N REPS one workload, for callgrind

Build with --no-asm to time the kernels' portable bodies instead. The
numbers in the document are from this program; they are wall time on a
shared machine and move by a few percent between runs.
*/
import lib.lib
import lib.assert
import tests.simd_proto


################################ the loops today ##############################

# The inner loop of lib/tensor.w's tensor_matmul2_nt fallback, and of any
# hand-written float dot product: one accumulator, left to right.
float plain_dot_f32(float* a, float* b, int n):
	float sum = 0.0
	for i in range(n): sum = sum + a[i] * b[i]
	return sum


# lib/tensor.w tensor_axpy_into, CPU fallback.
void plain_axpy_f32(float* py, float s, float* px, int n):
	for j in range(n): py[j] = py[j] + s * px[j]


# The byte search every caller writes by hand today (the tree has no
# memchr).
int plain_find_byte(char* p, int n, int c):
	int i = 0
	while (i < n):
		if (p[i] == c): return i
		i = i + 1
	return -1


# lib/tensor.w tensor_matmul2, CPU fallback: out = a @ b, a (m x kd),
# b (kd x n).
void plain_matmul2(float* po, float* pa, float* pb, int m, int kd, int n):
	for i in range(m):
		for j in range(n):
			float sum = 0.0
			for k2 in range(kd): sum = sum + pa[i * kd + k2] * pb[k2 * n + j]
			po[i * n + j] = sum


# lib/tensor.w tensor_matmul2_tn, CPU fallback: out = aT @ b, a (kd x m),
# b (kd x n).
void plain_matmul2_tn(float* po, float* pa, float* pb, int m, int kd, int n):
	for i in range(m):
		for j in range(n):
			float sum = 0.0
			for p2 in range(kd): sum = sum + pa[p2 * m + i] * pb[p2 * n + j]
			po[i * n + j] = sum


# lib/tensor.w tensor_matmul2_nt, CPU fallback: out = a @ bT, a (m x kd),
# b (n x kd).
void plain_matmul2_nt(float* po, float* pa, float* pb, int m, int kd, int n):
	for i in range(m):
		for j in range(n):
			float sum = 0.0
			for p2 in range(kd): sum = sum + pa[i * kd + p2] * pb[j * kd + p2]
			po[i * n + j] = sum


############################ the same through kernels #########################

# out row i is built up as out[i,:] += a[i,k] * b[k,:] for k = 0, 1, ...
# Each out[i,j] receives its products in the same order as the loop above
# adds them, so the result is bit-identical.
void kernel_matmul2(float* po, float* pa, float* pb, int m, int kd, int n):
	for i in range(m):
		float* row = &po[i * n]
		for j in range(n): row[j] = 0.0
		for k2 in range(kd): simd_axpy_f32(row, pa[i * kd + k2], &pb[k2 * n], n)


# out[i,:] += a[p,i] * b[p,:] for p = 0, 1, ...: bit-identical likewise.
void kernel_matmul2_tn(float* po, float* pa, float* pb, int m, int kd, int n):
	for j in range(m * n): po[j] = 0.0
	for p2 in range(kd):
		for i in range(m): simd_axpy_f32(&po[i * n], pa[p2 * m + i], &pb[p2 * n], n)


# Both operands are rows: one dot product per output element. The sum is
# in the kernel's fixed order, so the last bits differ from the loop above.
void kernel_matmul2_nt(float* po, float* pa, float* pb, int m, int kd, int n):
	for i in range(m):
		for j in range(n): po[i * n + j] = simd_dot_f32(&pa[i * kd], &pb[j * kd], kd)


####################### stage 2 question: a library vec4f #####################

struct vec4f:
	float x0
	float x1
	float x2
	float x3


vec4f operator+(vec4f a, vec4f b):
	return vec4f(a.x0 + b.x0, a.x1 + b.x1, a.x2 + b.x2, a.x3 + b.x3)


vec4f operator*(vec4f a, vec4f b):
	return vec4f(a.x0 * b.x0, a.x1 * b.x1, a.x2 * b.x2, a.x3 * b.x3)


vec4f vec4f_load(float* p):
	return vec4f(p[0], p[1], p[2], p[3])


# The reduction of simd_dot_f32, written with the operators: what a user
# can write today.
float vec4f_dot_f32(float* a, float* b, int n):
	vec4f lo = vec4f(0.0, 0.0, 0.0, 0.0)
	vec4f hi = vec4f(0.0, 0.0, 0.0, 0.0)
	int i = 0
	int n8 = n & -8
	while (i < n8):
		lo = lo + vec4f_load(&a[i]) * vec4f_load(&b[i])
		hi = hi + vec4f_load(&a[i + 4]) * vec4f_load(&b[i + 4])
		i = i + 8
	vec4f t = lo + hi
	float r = (t.x0 + t.x2) + (t.x1 + t.x3)
	while (i < n):
		r = r + a[i] * b[i]
		i = i + 1
	return r


# The best a library type can do without a compiler vector type: every
# lane-wise operation is one call to an SSE2 body that loads its operands
# from memory and stores its result. acc = acc + a * b over four lanes.
void vec4f_mul_add(vec4f* acc, float* a, float* b):
	asm x64:
		"mov r8,[rsp+24]"
		"mov r9,[rsp+16]"
		"mov rdx,[rsp+8]"
		"movups xmm0,[r9]"
		"movups xmm1,[rdx]"
		"mulps xmm0,xmm1"
		"movups xmm2,[r8]"
		"addps xmm2,xmm0"
		"movups [r8],xmm2"
		"ret"
	acc.x0 = acc.x0 + a[0] * b[0]
	acc.x1 = acc.x1 + a[1] * b[1]
	acc.x2 = acc.x2 + a[2] * b[2]
	acc.x3 = acc.x3 + a[3] * b[3]


float vec4f_asm_dot_f32(float* a, float* b, int n):
	vec4f lo = vec4f(0.0, 0.0, 0.0, 0.0)
	vec4f hi = vec4f(0.0, 0.0, 0.0, 0.0)
	int i = 0
	int n8 = n & -8
	while (i < n8):
		vec4f_mul_add(&lo, &a[i], &b[i])
		vec4f_mul_add(&hi, &a[i + 4], &b[i + 4])
		i = i + 8
	float r = ((lo.x0 + hi.x0) + (lo.x2 + hi.x2)) + ((lo.x1 + hi.x1) + (lo.x3 + hi.x3))
	while (i < n):
		r = r + a[i] * b[i]
		i = i + 1
	return r


# The operators again, with W bodies that hand the lanes to SSE2 bodies:
# operator syntax with vector instructions underneath, as a library could
# ship it today. Each use is an operator call (the struct operands and the
# result are copied) plus a kernel call.
struct vec4s:
	float x0
	float x1
	float x2
	float x3


void vec4s_add(vec4s* out, vec4s* a, vec4s* b):
	asm x64:
		"mov r8,[rsp+24]"
		"mov r9,[rsp+16]"
		"mov rdx,[rsp+8]"
		"movups xmm0,[r9]"
		"movups xmm1,[rdx]"
		"addps xmm0,xmm1"
		"movups [r8],xmm0"
		"ret"
	out.x0 = a.x0 + b.x0
	out.x1 = a.x1 + b.x1
	out.x2 = a.x2 + b.x2
	out.x3 = a.x3 + b.x3


void vec4s_mul(vec4s* out, vec4s* a, vec4s* b):
	asm x64:
		"mov r8,[rsp+24]"
		"mov r9,[rsp+16]"
		"mov rdx,[rsp+8]"
		"movups xmm0,[r9]"
		"movups xmm1,[rdx]"
		"mulps xmm0,xmm1"
		"movups [r8],xmm0"
		"ret"
	out.x0 = a.x0 * b.x0
	out.x1 = a.x1 * b.x1
	out.x2 = a.x2 * b.x2
	out.x3 = a.x3 * b.x3


vec4s operator+(vec4s a, vec4s b):
	vec4s r
	vec4s_add(&r, &a, &b)
	return r


vec4s operator*(vec4s a, vec4s b):
	vec4s r
	vec4s_mul(&r, &a, &b)
	return r


vec4s vec4s_load(float* p):
	return vec4s(p[0], p[1], p[2], p[3])


float vec4s_dot_f32(float* a, float* b, int n):
	vec4s lo = vec4s(0.0, 0.0, 0.0, 0.0)
	vec4s hi = vec4s(0.0, 0.0, 0.0, 0.0)
	int i = 0
	int n8 = n & -8
	while (i < n8):
		lo = lo + vec4s_load(&a[i]) * vec4s_load(&b[i])
		hi = hi + vec4s_load(&a[i + 4]) * vec4s_load(&b[i + 4])
		i = i + 8
	vec4s t = lo + hi
	float r = (t.x0 + t.x2) + (t.x1 + t.x3)
	while (i < n):
		r = r + a[i] * b[i]
		i = i + 1
	return r


# plain_dot_f32 as scalar assembly: one accumulator, left to right, the
# same additions in the same order. It separates what the kernel gains by
# leaving the W code generator from what it gains by using four lanes and
# two accumulators.
float scalar_asm_dot_f32(float* a, float* b, int n):
	asm x64:
		"mov r8,[rsp+24]"
		"mov r9,[rsp+16]"
		"mov rcx,[rsp+8]"
		"xorps xmm0,xmm0"
		"xor eax,eax"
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
	return plain_dot_f32(a, b, n)


# A model of what a `simd[float, 4]` value type could emit WITHOUT a
# register allocator for vector locals: the loop index and the pointers
# sit in registers, as the promotion pass arranges today, each expression
# uses scratch XMM registers, and the two accumulator locals live in the
# stack frame, loaded and stored around every statement. Same order, same
# bits as simd_dot_f32; the difference is only where the accumulators
# live.
float frame_vec_dot_f32(float* a, float* b, int n):
	asm x64:
		"mov r8,[rsp+24]"
		"mov r9,[rsp+16]"
		"mov rcx,[rsp+8]"
		"sub rsp,40"              # lo at [rsp], hi at [rsp+16]
		"xorps xmm0,xmm0"
		"movups [rsp],xmm0"
		"movups [rsp+16],xmm0"
		"xor eax,eax"
		"mov rdx,rcx"
		"and rdx,-8"
		"jmp test8"
		"loop8:"
		"movups xmm2,[rsp]"       # lo = lo + a[i..] * b[i..]
		"movups xmm3,[r8+rax*4]"
		"movups xmm0,[r9+rax*4]"
		"mulps xmm3,xmm0"
		"addps xmm2,xmm3"
		"movups [rsp],xmm2"
		"movups xmm2,[rsp+16]"    # hi = hi + a[i+4..] * b[i+4..]
		"movups xmm3,[r8+rax*4+16]"
		"movups xmm0,[r9+rax*4+16]"
		"mulps xmm3,xmm0"
		"addps xmm2,xmm3"
		"movups [rsp+16],xmm2"
		"add rax,8"
		"test8:"
		"cmp rax,rdx"
		"jl loop8"
		"movups xmm0,[rsp]"
		"movups xmm1,[rsp+16]"
		"add rsp,40"
		"addps xmm0,xmm1"
		"movhlps xmm1,xmm0"
		"addps xmm0,xmm1"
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
	return simd_dot_f32(a, b, n)


# The lane-count question: the same dot product with SIXTEEN partial sums
# (four XMM accumulators, or two YMM registers under AVX2) instead of
# simd_dot_f32's eight. The order is s[j] over i % 16 == j, then
# t[j] = (s[j] + s[j+8]) + (s[j+4] + s[j+12]) for j = 0..3,
# r = (t0 + t2) + (t1 + t3), then the tail one element at a time.
float wide_dot_f32(float* a, float* b, int n):
	asm x64:
		"mov r8,[rsp+24]"
		"mov r9,[rsp+16]"
		"mov rcx,[rsp+8]"
		"xorps xmm0,xmm0"
		"xorps xmm1,xmm1"
		"xorps xmm2,xmm2"
		"xorps xmm3,xmm3"
		"xor eax,eax"
		"mov rdx,rcx"
		"and rdx,-16"
		"jmp test16"
		"loop16:"
		"movups xmm4,[r8+rax*4]"
		"movups xmm5,[r9+rax*4]"
		"mulps xmm4,xmm5"
		"addps xmm0,xmm4"
		"movups xmm4,[r8+rax*4+16]"
		"movups xmm5,[r9+rax*4+16]"
		"mulps xmm4,xmm5"
		"addps xmm1,xmm4"
		"movups xmm4,[r8+rax*4+32]"
		"movups xmm5,[r9+rax*4+32]"
		"mulps xmm4,xmm5"
		"addps xmm2,xmm4"
		"movups xmm4,[r8+rax*4+48]"
		"movups xmm5,[r9+rax*4+48]"
		"mulps xmm4,xmm5"
		"addps xmm3,xmm4"
		"add rax,16"
		"test16:"
		"cmp rax,rdx"
		"jl loop16"
		"addps xmm0,xmm2"
		"addps xmm1,xmm3"
		"addps xmm0,xmm1"
		"movhlps xmm1,xmm0"
		"addps xmm0,xmm1"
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
	float[16] s
	for j in range(16): s[j] = 0.0
	int i = 0
	int n16 = n & -16
	while (i < n16):
		s[0] = s[0] + a[i] * b[i]
		s[1] = s[1] + a[i + 1] * b[i + 1]
		s[2] = s[2] + a[i + 2] * b[i + 2]
		s[3] = s[3] + a[i + 3] * b[i + 3]
		s[4] = s[4] + a[i + 4] * b[i + 4]
		s[5] = s[5] + a[i + 5] * b[i + 5]
		s[6] = s[6] + a[i + 6] * b[i + 6]
		s[7] = s[7] + a[i + 7] * b[i + 7]
		s[8] = s[8] + a[i + 8] * b[i + 8]
		s[9] = s[9] + a[i + 9] * b[i + 9]
		s[10] = s[10] + a[i + 10] * b[i + 10]
		s[11] = s[11] + a[i + 11] * b[i + 11]
		s[12] = s[12] + a[i + 12] * b[i + 12]
		s[13] = s[13] + a[i + 13] * b[i + 13]
		s[14] = s[14] + a[i + 14] * b[i + 14]
		s[15] = s[15] + a[i + 15] * b[i + 15]
		i = i + 16
	float t0 = (s[0] + s[8]) + (s[4] + s[12])
	float t1 = (s[1] + s[9]) + (s[5] + s[13])
	float t2 = (s[2] + s[10]) + (s[6] + s[14])
	float t3 = (s[3] + s[11]) + (s[7] + s[15])
	float r = (t0 + t2) + (t1 + t3)
	while (i < n):
		r = r + a[i] * b[i]
		i = i + 1
	return r


# wide_dot_f32's order again, the slow obvious way, to check both of its
# bodies against.
float wide_dot_reference(float* a, float* b, int n):
	float[16] s
	for j in range(16): s[j] = 0.0
	int whole = 0
	if (n > 0): whole = n - n % 16
	int i = 0
	while (i < whole):
		s[i % 16] = s[i % 16] + a[i] * b[i]
		i = i + 1
	float t0 = (s[0] + s[8]) + (s[4] + s[12])
	float t1 = (s[1] + s[9]) + (s[5] + s[13])
	float t2 = (s[2] + s[10]) + (s[6] + s[14])
	float t3 = (s[3] + s[11]) + (s[7] + s[15])
	float r = (t0 + t2) + (t1 + t3)
	while (i < n):
		r = r + a[i] * b[i]
		i = i + 1
	return r


################################### harness ###################################

struct bench_timespec:
	int seconds
	int nanoseconds


int bench_now_ns():
	bench_timespec ts
	sys_clock_gettime(1, cast(int, &ts))
	return ts.seconds * 1000000000 + ts.nanoseconds


int bench_state


int bench_rand():
	# overflow: wrap (pseudo-random step)
	int mask = 0x7fffffff
	bench_state = (bench_state * 1103515245 + 12345) & mask
	return (bench_state >> 8) & 0xffff


float* bench_floats(int n):
	float* p = cast(float*, malloc(n * 4 + 64))
	for i in range(n): p[i] = cast(float, bench_rand() - 32768) / 4096.0
	return p


int bench_bits(float f):
	char* p = cast(char*, &f)
	return (p[0] & 255) | ((p[1] & 255) << 8) | ((p[2] & 255) << 16) | ((p[3] & 255) << 24)


float* bench_a
float* bench_b
float* bench_out
float* bench_out2
char* bench_bytes
int bench_sink


# The workloads, in a fixed order; bench_id gives a name's position so the
# timed loop compares integers, not strings.
char* bench_name(int id):
	if (id == 0): return c"dot_plain"
	if (id == 1): return c"dot_kernel"
	if (id == 2): return c"dot_vec4f"
	if (id == 3): return c"dot_vec4f_asm"
	if (id == 4): return c"dot_vec4f_ops_asm"
	if (id == 5): return c"dot_frame_vec"
	if (id == 6): return c"dot_wide"
	if (id == 7): return c"dot_scalar_asm"
	if (id == 8): return c"axpy_plain"
	if (id == 9): return c"axpy_kernel"
	if (id == 10): return c"find_plain"
	if (id == 11): return c"find_kernel"
	if (id == 12): return c"matmul2_plain"
	if (id == 13): return c"matmul2_kernel"
	if (id == 14): return c"matmul2_tn_plain"
	if (id == 15): return c"matmul2_tn_kernel"
	if (id == 16): return c"matmul2_nt_plain"
	if (id == 17): return c"matmul2_nt_kernel"
	return 0


int bench_id(char* name):
	int id = 0
	while (cast(int, bench_name(id)) != 0):
		if (strcmp(bench_name(id), name) == 0): return id
		id = id + 1
	return -1


# One run of workload id at size n; the result feeds bench_sink so nothing
# is skipped.
void bench_run(int id, int n):
	if (id == 0): bench_sink = bench_sink + bench_bits(plain_dot_f32(bench_a, bench_b, n))
	else if (id == 1): bench_sink = bench_sink + bench_bits(simd_dot_f32(bench_a, bench_b, n))
	else if (id == 2): bench_sink = bench_sink + bench_bits(vec4f_dot_f32(bench_a, bench_b, n))
	else if (id == 3): bench_sink = bench_sink + bench_bits(vec4f_asm_dot_f32(bench_a, bench_b, n))
	else if (id == 4): bench_sink = bench_sink + bench_bits(vec4s_dot_f32(bench_a, bench_b, n))
	else if (id == 5): bench_sink = bench_sink + bench_bits(frame_vec_dot_f32(bench_a, bench_b, n))
	else if (id == 6): bench_sink = bench_sink + bench_bits(wide_dot_f32(bench_a, bench_b, n))
	else if (id == 7): bench_sink = bench_sink + bench_bits(scalar_asm_dot_f32(bench_a, bench_b, n))
	else if (id == 8): plain_axpy_f32(bench_out, bench_a[3], bench_b, n)
	else if (id == 9): simd_axpy_f32(bench_out, bench_a[3], bench_b, n)
	else if (id == 10): bench_sink = bench_sink + plain_find_byte(bench_bytes, n, 0)
	else if (id == 11): bench_sink = bench_sink + simd_find_byte(bench_bytes, n, 0)
	else if (id == 12): plain_matmul2(bench_out, bench_a, bench_b, n, n, n)
	else if (id == 13): kernel_matmul2(bench_out, bench_a, bench_b, n, n, n)
	else if (id == 14): plain_matmul2_tn(bench_out, bench_a, bench_b, n, n, n)
	else if (id == 15): kernel_matmul2_tn(bench_out, bench_a, bench_b, n, n, n)
	else if (id == 16): plain_matmul2_nt(bench_out, bench_a, bench_b, n, n, n)
	else if (id == 17): kernel_matmul2_nt(bench_out, bench_a, bench_b, n, n, n)


# Elements one run of `name` at size n touches.
int bench_elements(char* name, int n):
	if (starts_with(name, c"matmul2")): return n * n * n
	return n


# Best of `rounds` timings of `reps` runs; picoseconds per element.
int bench_time(char* name, int n, int reps, int rounds):
	int id = bench_id(name)
	asserts(name, id >= 0)
	int best = 0
	for r in range(rounds):
		int start = bench_now_ns()
		for k in range(reps): bench_run(id, n)
		int elapsed = bench_now_ns() - start
		if (r == 0 || elapsed < best): best = elapsed
	return best * 1000 / (reps * bench_elements(name, n))


void bench_print_ps(int ps):
	print(itoa(ps / 1000))
	print(c".")
	int frac = ps % 1000
	if (frac < 100): print(c"0")
	if (frac < 10): print(c"0")
	print(itoa(frac))


void bench_row(char* name, int n, int reps):
	int ps = bench_time(name, n, reps, 5)
	print(name)
	print(c" n=")
	print(itoa(n))
	print(c" ns/element=")
	bench_print_ps(ps)
	print(c"\n")


void bench_pair(char* plain, char* kernel, int n, int reps):
	int a = bench_time(plain, n, reps, 5)
	int b = bench_time(kernel, n, reps, 5)
	print(kernel)
	print(c" n=")
	print(itoa(n))
	print(c" plain=")
	bench_print_ps(a)
	print(c" kernel=")
	bench_print_ps(b)
	print(c" ns/element, speedup=")
	if (b > 0): bench_print_ps(a * 1000 / b)
	print(c"\n")


# The kernel-built products against the loops they replace: matmul2 and
# matmul2_tn must match bit for bit; matmul2_nt may differ in rounding
# only, and the largest relative difference is printed.
void bench_check_matmuls(int n):
	plain_matmul2(bench_out, bench_a, bench_b, n, n, n)
	kernel_matmul2(bench_out2, bench_a, bench_b, n, n, n)
	for i in range(n * n): asserts(c"matmul2: kernel result differs", bench_bits(bench_out[i]) == bench_bits(bench_out2[i]))
	plain_matmul2_tn(bench_out, bench_a, bench_b, n, n, n)
	kernel_matmul2_tn(bench_out2, bench_a, bench_b, n, n, n)
	for i in range(n * n): asserts(c"matmul2_tn: kernel result differs", bench_bits(bench_out[i]) == bench_bits(bench_out2[i]))
	plain_matmul2_nt(bench_out, bench_a, bench_b, n, n, n)
	kernel_matmul2_nt(bench_out2, bench_a, bench_b, n, n, n)
	int differing = 0
	float worst = 0.0
	for i in range(n * n):
		if (bench_bits(bench_out[i]) != bench_bits(bench_out2[i])): differing = differing + 1
		float d = bench_out[i] - bench_out2[i]
		if (d < 0.0): d = 0.0 - d
		float size = bench_out[i]
		if (size < 0.0): size = 0.0 - size
		if (size > 1.0): d = d / size
		if (d > worst): worst = d
	asserts(c"matmul2_nt: kernel result is not close", worst < 0.001)
	print(c"matmul check n=")
	print(itoa(n))
	print(c": matmul2 and matmul2_tn bit-identical; matmul2_nt differs in ")
	print(itoa(differing))
	print(c" of ")
	print(itoa(n * n))
	print(c" elements, largest relative difference * 1e9 = ")
	println(itoa(cast(int, worst * 1000000000.0)))
	# The three dot products of the vec4f group use one order.
	int want = bench_bits(simd_dot_f32(bench_a, bench_b, n * n))
	asserts(c"vec4f operators: same bits as the kernel", bench_bits(vec4f_dot_f32(bench_a, bench_b, n * n)) == want)
	asserts(c"vec4f asm: same bits as the kernel", bench_bits(vec4f_asm_dot_f32(bench_a, bench_b, n * n)) == want)
	asserts(c"vec4f operators over asm: same bits as the kernel", bench_bits(vec4s_dot_f32(bench_a, bench_b, n * n)) == want)
	asserts(c"frame-resident vectors: same bits as the kernel", bench_bits(frame_vec_dot_f32(bench_a, bench_b, n * n)) == want)
	for k in range(70): asserts(c"16-lane dot: same bits as its reference", bench_bits(wide_dot_f32(bench_a, bench_b, k)) == bench_bits(wide_dot_reference(bench_a, bench_b, k)))
	asserts(c"scalar asm: same bits as the plain loop", bench_bits(scalar_asm_dot_f32(bench_a, bench_b, n * n)) == bench_bits(plain_dot_f32(bench_a, bench_b, n * n)))


void bench_setup(int elements):
	bench_state = 123456789
	bench_a = bench_floats(elements)
	bench_b = bench_floats(elements)
	bench_out = bench_floats(elements)
	bench_out2 = bench_floats(elements)
	bench_bytes = cast(char*, malloc(elements + 64))
	for i in range(elements): bench_bytes[i] = 1 + bench_rand() % 200


int main(int argc, char** argv):
	if (argc > 1 && strcmp(argv[1], c"one") == 0):
		asserts(c"usage: simd_proto_bench one NAME N REPS", argc == 5)
		int n = atoi(argv[3])
		int reps = atoi(argv[4])
		int elements = n
		if (starts_with(argv[2], c"matmul2")): elements = n * n
		bench_setup(elements)
		int id = bench_id(argv[2])
		asserts(c"unknown workload", id >= 0)
		for k in range(reps): bench_run(id, n)
		return 0
	if (argc > 1):
		bench_setup(24 * 24)
		bench_check_matmuls(24)
		bench_row(c"dot_plain", 100, 1)
		bench_row(c"dot_kernel", 100, 1)
		bench_row(c"dot_vec4f", 100, 1)
		bench_row(c"dot_vec4f_asm", 100, 1)
		bench_row(c"dot_vec4f_ops_asm", 100, 1)
		bench_row(c"dot_scalar_asm", 100, 1)
		bench_row(c"dot_wide", 100, 1)
		bench_row(c"dot_frame_vec", 100, 1)
		bench_row(c"axpy_plain", 100, 1)
		bench_row(c"axpy_kernel", 100, 1)
		bench_row(c"find_plain", 100, 1)
		bench_row(c"find_kernel", 100, 1)
		println(c"simd_proto_bench: ok")
		return 0
	bench_setup(1 << 20)
	bench_check_matmuls(256)
	int length = 16
	while (length <= (1 << 20)):
		int reps = (1 << 24) / length
		bench_pair(c"dot_plain", c"dot_kernel", length, reps)
		bench_pair(c"axpy_plain", c"axpy_kernel", length, reps)
		bench_pair(c"find_plain", c"find_kernel", length, reps)
		length = length * 8
	bench_pair(c"dot_plain", c"dot_kernel", 7, 1 << 20)
	bench_pair(c"find_plain", c"find_kernel", 7, 1 << 20)
	bench_pair(c"matmul2_plain", c"matmul2_kernel", 256, 3)
	bench_pair(c"matmul2_tn_plain", c"matmul2_tn_kernel", 256, 3)
	bench_pair(c"matmul2_nt_plain", c"matmul2_nt_kernel", 256, 3)
	bench_pair(c"dot_plain", c"dot_vec4f", 4096, 2048)
	bench_pair(c"dot_plain", c"dot_vec4f_ops_asm", 4096, 2048)
	bench_pair(c"dot_plain", c"dot_vec4f_asm", 4096, 2048)
	bench_pair(c"dot_plain", c"dot_scalar_asm", 4096, 2048)
	bench_pair(c"dot_plain", c"dot_frame_vec", 4096, 2048)
	bench_pair(c"dot_plain", c"dot_kernel", 4096, 2048)
	length = 16
	while (length <= (1 << 20)):
		bench_pair(c"dot_kernel", c"dot_wide", length, (1 << 24) / length)
		length = length * 4
	bench_pair(c"dot_kernel", c"dot_wide", 7, 1 << 20)
	bench_pair(c"dot_kernel", c"dot_wide", 100, 1 << 17)
	println(c"simd_proto_bench: ok")
	return 0
