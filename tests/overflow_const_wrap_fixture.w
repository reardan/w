# --overflow=trap (K2): what a constant expression may still do. The
# wrap_* intrinsics, unsigned operands, a function marked as wrapping
# and folds that fit compile without a diagnostic; so does a shift
# count outside the word in a branch the target never runs.
# wfixture: x64 --overflow=trap
# reject_stderr: integer overflow
# reject_stderr: warning
int wrapped(): # overflow: wrap (constant folds in a wrapping function)
	return (1 << 62) + (1 << 62)


@wrapping
int attribute_wrapped():
	return -(1 << 63)


int main():
	int a = wrap_add(1 << 62, 1 << 62)
	int b = wrap_mul(1 << 62, 4)
	int c = wrap_sub(1 << 63, 1)
	uint d = cast(uint, 1 << 63) + cast(uint, 1 << 63)
	int e = (1 << 62) + ((1 << 62) - 1)
	int f = 2147483647 * 2147483647 + 2147483647
	int g = 0
	if (__word_size__ == 16): g = 1 << 100
	# a product with an operand outside 32 bits is not folded under the
	# flag: it compiles to the run-time check (this one would trap)
	int h = 0
	if (__word_size__ == 16): h = (2147483647 * 2147483647) * 4
	int i = (0 - (1 << 62)) - (1 << 62)
	int j = -((1 << 63) + 1)
	return (a ^ b ^ c ^ cast(int, d) ^ e ^ f ^ g ^ h ^ i ^ j ^ wrapped() ^ attribute_wrapped()) & 1
