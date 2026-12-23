# wbuild: x64 arch=arm64
# wbuild: step="bin/wv2 x64 --no-asm tests/simd_proto_test.w -o bin/simd_proto_portable_test"
# wbuild: step="bin/simd_proto_portable_test portable" expect_stdout="simd_proto_test: portable bodies"
/*
Test for the SIMD kernel prototype (tests/simd_proto.w,
docs/projects/simd.md). Every kernel is compared with a reference written
here, over every length from 0 to 67 and every byte alignment of its
buffers, on random data from a fixed seed and on the special float
values. The comparison is on bits: an integer result is equal, a float
result has the same 32 bits, except that any NaN equals any NaN.

The default build runs whatever body the target selects (the SSE2 blocks
on x64, the NEON dot product on arm64, the portable bodies on x86); the
extra step builds with --no-asm, so the portable bodies are held to the
same references. That is the stage 1 test rule: one reference, both
bodies, same bits.
*/
import lib.lib
import lib.assert
import tests.simd_proto


# 1 when the asm block of the named target is what ran.
int simd_test_asm_x64():
	asm x64:
		"mov eax,1; ret"
	return 0


int simd_test_asm_arm64():
	asm arm64:
		"movz x0,#1; ret"
	return 0


int simd_test_state


# 31-bit linear congruential generator; the seed is fixed per test.
int simd_test_rand():
	# overflow: wrap (pseudo-random step)
	int mask = 0x7fffffff
	simd_test_state = (simd_test_state * 1103515245 + 12345) & mask
	return (simd_test_state >> 8) & 0xffff


# A float with a random sign, mantissa and one of 16 magnitudes, so sums
# round and cancel.
float simd_test_float():
	float v = cast(float, simd_test_rand() - 32768) / 256.0
	int scale = simd_test_rand() & 15
	while (scale > 8):
		v = v * 16.0
		scale = scale - 1
	while (scale < 8 && scale > 0):
		v = v / 8.0
		scale = scale - 1
	return v


# The 32 bits of a float, as a non-negative int.
int simd_test_bits(float f):
	char* p = cast(char*, &f)
	return (p[0] & 255) | ((p[1] & 255) << 8) | ((p[2] & 255) << 16) | ((p[3] & 255) << 24)


float simd_test_from_bits(int lo16, int hi16):
	float f = 0.0
	char* p = cast(char*, &f)
	p[0] = lo16 & 255
	p[1] = (lo16 >> 8) & 255
	p[2] = hi16 & 255
	p[3] = (hi16 >> 8) & 255
	return f


# From the bits: W's float comparisons do not agree across targets on NaN
# (docs/projects/float.md), so `f != f` is not a NaN test.
int simd_test_is_nan(float f):
	int magnitude = simd_test_bits(f) & 0x7fffffff
	return magnitude > 0x7f800000


# Same bits, or both NaN.
void simd_test_same(char* what, int n, float want, float got):
	if (simd_test_is_nan(want) && simd_test_is_nan(got)): return
	if (simd_test_bits(want) != simd_test_bits(got)):
		print(what)
		print(c": length ")
		print(itoa(n))
		print(c": bits ")
		print(hex(simd_test_bits(got)))
		print(c", want ")
		println(hex(simd_test_bits(want)))
		asserts(what, 0)


# The documented reduction order of simd_dot_f32, written the slow way:
# eight partial sums indexed by i % 8, a fixed tree, then the tail.
float ref_dot_f32(float* a, float* b, int n):
	float[8] s
	for j in range(8): s[j] = 0.0
	int whole = 0
	if (n > 0): whole = n - n % 8
	int i = 0
	while (i < whole):
		s[i % 8] = s[i % 8] + a[i] * b[i]
		i = i + 1
	float left = (s[0] + s[4]) + (s[2] + s[6])
	float right = (s[1] + s[5]) + (s[3] + s[7])
	float r = left + right
	while (i < n):
		r = r + a[i] * b[i]
		i = i + 1
	return r


int ref_find_byte(char* p, int n, int c):
	int i = 0
	while (i < n):
		if ((p[i] & 255) == (c & 255)): return i
		i = i + 1
	return -1


# A float* at byte offset off inside a fresh block with room for count
# elements and 16 spare bytes on each side.
char* simd_test_block(int count):
	return cast(char*, malloc(count * 4 + 64))


float* simd_test_at(char* block, int off):
	return cast(float*, block + 16 + off)


void test_dot_lengths_and_alignments():
	simd_test_state = 20261223
	char* block_a = simd_test_block(68)
	char* block_b = simd_test_block(68)
	for off in range(16):
		float* a = simd_test_at(block_a, off)
		float* b = simd_test_at(block_b, (off * 7 + 3) & 15)
		for i in range(68):
			a[i] = simd_test_float()
			b[i] = simd_test_float()
		for n in range(68):
			simd_test_same(c"simd_dot_f32", n, ref_dot_f32(a, b, n), simd_dot_f32(a, b, n))
		# The same buffer twice (a sum of squares) is allowed.
		simd_test_same(c"simd_dot_f32 aliased", 67, ref_dot_f32(a, a, 67), simd_dot_f32(a, a, 67))
	# No elements: +0.0, whatever the pointers hold.
	float* a = simd_test_at(block_a, 0)
	assert_equal(0, simd_test_bits(simd_dot_f32(a, a, 0)))
	assert_equal(0, simd_test_bits(simd_dot_f32(a, a, -5)))
	free(block_a)
	free(block_b)


# NaN, the infinities, the zeros, the smallest subnormal and the largest
# finite value, placed at every position of every length up to 19.
void test_dot_special_values():
	simd_test_state = 77
	float[8] special
	special[0] = simd_test_from_bits(0, 0x7fc0)        # NaN
	special[1] = simd_test_from_bits(0, 0x7f80)        # +inf
	special[2] = simd_test_from_bits(0, 0xff80)        # -inf
	special[3] = simd_test_from_bits(0, 0x8000)        # -0.0
	special[4] = simd_test_from_bits(1, 0)             # smallest subnormal
	special[5] = simd_test_from_bits(0xffff, 0x7f7f)   # largest finite
	special[6] = simd_test_from_bits(0xffff, 0xff7f)   # most negative finite
	special[7] = 0.0
	asserts(c"NaN constant", simd_test_is_nan(special[0]))
	char* block_a = simd_test_block(20)
	char* block_b = simd_test_block(20)
	float* a = simd_test_at(block_a, 4)
	float* b = simd_test_at(block_b, 8)
	for n in range(20):
		for at in range(n):
			for k in range(8):
				for i in range(n):
					a[i] = simd_test_float()
					b[i] = simd_test_float()
				a[at] = special[k]
				simd_test_same(c"simd_dot_f32 special a", n, ref_dot_f32(a, b, n), simd_dot_f32(a, b, n))
				b[(at + 3) % n] = special[(k + 3) & 7]
				simd_test_same(c"simd_dot_f32 special b", n, ref_dot_f32(a, b, n), simd_dot_f32(a, b, n))
	free(block_a)
	free(block_b)


# The fixed order is observable: this input sums to 2.0 in that order
# and to 0.0 left to right. If simd_dot_f32 ever became a plain loop the
# test would say so.
void test_dot_order_is_the_documented_one():
	float[16] a
	float[16] b
	for i in range(16):
		a[i] = 0.0
		b[i] = 1.0
	a[0] = 100000000.0
	a[1] = 1.0
	a[2] = 1.0
	a[8] = -100000000.0
	float plain = 0.0
	for i in range(16): plain = plain + a[i] * b[i]
	float got = simd_dot_f32(&a[0], &b[0], 16)
	asserts(c"left-to-right sum loses both ones", plain == 0.0)
	asserts(c"lane order keeps them", got == 2.0)


void test_axpy_lengths_and_alignments():
	simd_test_state = 4242
	char* block_x = simd_test_block(68)
	char* block_y = simd_test_block(68)
	char* block_want = simd_test_block(68)
	for off in range(16):
		float* x = simd_test_at(block_x, (off * 5 + 1) & 15)
		for n in range(68):
			float* y = simd_test_at(block_y, off)
			float* want = simd_test_at(block_want, 0)
			float s = simd_test_float()
			for i in range(68):
				x[i] = simd_test_float()
				y[i] = simd_test_float()
				want[i] = y[i]
			if (n > 3 && (n & 3) == 1): x[n / 2] = simd_test_from_bits(0, 0x7fc0)
			if (n > 3 && (n & 3) == 2): y[n / 2] = simd_test_from_bits(0, 0xff80)
			if (n > 3 && (n & 3) == 2): want[n / 2] = simd_test_from_bits(0, 0xff80)
			for i in range(n): want[i] = want[i] + s * x[i]
			simd_axpy_f32(y, s, x, n)
			# Every element, including the ones past n that must not change.
			for i in range(68): simd_test_same(c"simd_axpy_f32", n, want[i], y[i])
	# x and y the same buffer: y = y + s * y.
	float* y = simd_test_at(block_y, 0)
	float* want = simd_test_at(block_want, 0)
	for i in range(68):
		y[i] = simd_test_float()
		want[i] = y[i] + 0.5 * y[i]
	simd_axpy_f32(y, 0.5, y, 68)
	for i in range(68): simd_test_same(c"simd_axpy_f32 in place", 68, want[i], y[i])
	# A negative length does nothing.
	simd_axpy_f32(y, 2.0, y, -1)
	for i in range(68): simd_test_same(c"simd_axpy_f32 negative length", -1, want[i], y[i])
	free(block_x)
	free(block_y)
	free(block_want)


void test_find_byte_every_position():
	simd_test_state = 99
	char* block = cast(char*, malloc(68 + 48))
	for off in range(16):
		char* p = block + 16 + off
		for n in range(68):
			# Bytes 1..250, never the needles 0, 251 or 255.
			for i in range(68): p[i] = 1 + simd_test_rand() % 250
			assert_equal(-1, simd_find_byte(p, n, 0))
			assert_equal(-1, simd_find_byte(p, n, 255))
			assert_equal(ref_find_byte(p, n, p[n / 2]), simd_find_byte(p, n, p[n / 2]))
			for at in range(n):
				int saved = p[at]
				p[at] = 255
				assert_equal(at, simd_find_byte(p, n, 255))
				# Only the low 8 bits of the needle count.
				assert_equal(at, simd_find_byte(p, n, 0x1ff))
				assert_equal(at, simd_find_byte(p, n, -1))
				# A later match does not win, and one outside the range is not seen.
				if (at + 5 < 68): p[at + 5] = 255
				assert_equal(at, simd_find_byte(p, n, 255))
				assert_equal(-1, simd_find_byte(p, at, 255))
				if (at + 5 < 68): p[at + 5] = 1
				p[at] = 0
				assert_equal(at, simd_find_byte(p, n, 0))
				p[at] = saved
	assert_equal(-1, simd_find_byte(block, -3, 1))
	free(block)


# The range rule: a kernel touches no byte outside [p, p + n). The buffer
# ends where an unreadable page begins, so a read past the end faults.
void test_no_read_past_the_end():
	if (__target_isa__ != 0 || __word_size__ != 8): return
	int page = 4096
	int base = mmap(0, 2 * page, 3, 0x22)
	asserts(c"mmap", base > 0)
	assert_equal(0, mprotect(base + page, page, 0))
	char* end = cast(char*, base + page)
	char* first = cast(char*, base)
	for i in range(page): first[i] = 7
	for n in range(68):
		char* p = end - n
		assert_equal(-1, simd_find_byte(p, n, 9))
		if (n > 0):
			p[n - 1] = 9
			assert_equal(n - 1, simd_find_byte(p, n, 9))
			p[n - 1] = 7
	for n in range(40):
		float* a = cast(float*, end - n * 4)
		float want = ref_dot_f32(a, a, n)
		simd_test_same(c"simd_dot_f32 at a page end", n, want, simd_dot_f32(a, a, n))
		simd_axpy_f32(a, 0.0, a, n)
	assert_equal(0, munmap(base, 2 * page))


int main(int argc, char** argv):
	int asm_ran = simd_test_asm_x64() + simd_test_asm_arm64()
	if (argc > 1):
		assert_equal(0, asm_ran)
		println(c"simd_proto_test: portable bodies")
	else if (__word_size__ == 8):
		# x64 and arm64 have blocks: a default build must have used them.
		assert_equal(1, asm_ran)
		println(c"simd_proto_test: asm bodies")
	else: println(c"simd_proto_test: portable bodies (no asm block for this target)")
	test_dot_lengths_and_alignments()
	test_dot_special_values()
	test_dot_order_is_the_documented_one()
	test_axpy_lengths_and_alignments()
	test_find_byte_every_position()
	test_no_read_past_the_end()
	println(c"simd_proto_test: ok")
	return 0
