/*
Compile-time evaluation prototype (docs/projects/compile_time_evaluation.md):
the functions whose tables the prototype computes twice, once by running
them (tests/const_eval/table_dump.w, compiled for x86 and x64 by both the
32-bit and the 64-bit hosted compiler) and once by interpreting their
recorded trees for a named target word size (tools/wconsteval.w).

They are written in the subset grammar/ast_function_record.w records as a
whole-function tree today: int parameters and locals, + - * / %,
comparisons, && || !, if/else, while, 'for int i in range(...)' and
return. That subset has no bitwise operators and no calls, which is why
the CRC keeps its value as two 16-bit halves and does its xor a bit at a
time.
*/


# One 16-bit half of entry n of the CRC-32 table (the reflected polynomial
# 0xEDB88320 that zlib and PNG use): the high half when high is not 0,
# else the low half. Every intermediate value is below 2^17, so the
# result is the same for every word size.
int crc32_half(int n, int high):
	int lo = n
	int hi = 0
	for int k in range(8):
		int carry = lo % 2
		lo = lo / 2 + (hi % 2) * 32768
		hi = hi / 2
		if (carry == 1):
			# lo ^= 0x8320, then hi ^= 0xEDB8
			int a = lo
			int b = 33568
			int bit = 1
			lo = 0
			for int j in range(16):
				if (a % 2 != b % 2): lo += bit
				a = a / 2
				b = b / 2
				bit *= 2
			a = hi
			b = 60856
			bit = 1
			hi = 0
			for int j in range(16):
				if (a % 2 != b % 2): hi += bit
				a = a / 2
				b = b / 2
				bit *= 2
	if (high != 0): return hi
	return lo


# A linear congruential generator stepped four times. It wraps at the
# word size, so the 32-bit and the 64-bit target compute different
# values: an evaluator that used the host's word would get one of them
# wrong.
int lcg_entry(int n):
	# overflow: wrap (the generator wraps at the word size on purpose)
	int h = n + 1
	for int k in range(4):
		h = h * 1103515245 + 12345
	return (h / 65536) % 32768


# Division and remainder of negative values, comparisons and the
# short-circuit operators, on a product that crosses 32 bits.
int mix_entry(int n):
	# overflow: wrap (the product crosses the 32-bit word on purpose)
	int a = (n - 37) * 16777259 * (n + 3)
	int d = n % 7 - 3
	if (d == 0): d = -5
	int q = a / d
	int r = a % d
	int t = 0
	if ((q < r) && !(n % 2 == 0)): t = 1
	if ((q >= r) || (a <= -1)): t += 2
	if (a != q * d + r): t += 100
	return (q - r) * 4 + t
