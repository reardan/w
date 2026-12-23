# wbuild: x64 arch=arm64 arch=wasm
# The wrapping spellings of --overflow=trap (K2,
# docs/projects/overflow_trap.md) in the default build: wrap_add,
# wrap_sub and wrap_mul are the plain word operators, and '@wrapping'
# and the '# overflow: wrap' comment change nothing. Also built with
# --streaming, and with --overflow=trap, where the same file must give
# the same results (nothing in it is checked arithmetic that overflows).
# wbuild: step="bin/wv2 x86 --streaming tests/overflow_wrap_test.w -o bin/overflow_wrap_test_streaming"
# wbuild: step="bin/overflow_wrap_test_streaming" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x86 --overflow=trap tests/overflow_wrap_test.w -o bin/overflow_wrap_test_trap"
# wbuild: step="bin/overflow_wrap_test_trap" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x86 --ast-required --overflow=trap tests/overflow_wrap_test.w -o bin/overflow_wrap_test_trap_ast"
# wbuild: step="bin/overflow_wrap_test_trap_ast" expect_stdout="All tests passed!"
import lib.testing


int word_max():
	return ~(1 << (__word_size__ * 8 - 1))


int word_min():
	return 1 << (__word_size__ * 8 - 1)


@wrapping
int attribute_mix(int h, int c):
	return (h ^ c) * 16777619 + h


int comment_mix(int h, int c): # overflow: wrap (hash mixing)
	return (h ^ c) * 16777619 + h


int intrinsic_mix(int h, int c):
	return wrap_add(wrap_mul(h ^ c, 16777619), h)


void test_wrap_intrinsics():
	assert_equal(7, wrap_add(3, 4))
	assert_equal(-1, wrap_sub(3, 4))
	assert_equal(12, wrap_mul(3, 4))
	assert_equal(word_min(), wrap_add(word_max(), 1))
	assert_equal(word_max(), wrap_sub(word_min(), 1))
	assert_equal(-2, wrap_mul(word_max(), 2))
	assert_equal(word_min(), wrap_mul(word_min(), -1))
	assert_equal(0, wrap_mul(word_min(), 2))
	int a = word_max()
	int b = 5
	# operands that are expressions, locals and calls
	assert_equal(word_min() + 5, wrap_add(a, b + 1))
	assert_equal(wrap_sub(0, a), wrap_add(word_min(), 1))
	assert_equal(wrap_mul(wrap_add(a, a), b), -10)
	assert_equal(word_min() + 4, wrap_add(wrap_add(a, b), wrap_sub(b, b)))


void test_wrapping_functions_agree():
	int h = word_max() - 12345
	for c in range(64):
		int expected = intrinsic_mix(h, c)
		assert_equal(expected, attribute_mix(h, c))
		assert_equal(expected, comment_mix(h, c))
		h = expected


void test_unsigned_wraps():
	uint a = cast(uint, word_max())
	uint b = a + a + 2
	assert_equal(0, cast(int, b))
	uint32 c = cast(uint32, -1)
	uint32 d = c + 1
	assert_equal(0, cast(int, d))
	uint32 e = c * c
	assert_equal(1, cast(int, e))
