# wbuild: x64
# wrap_add, wrap_sub and wrap_mul (K2) are built-in helpers like mul_hi:
# a user function of the same name defined before the call replaces the
# intrinsic, under either front end; the others stay intrinsics.
# wbuild: step="bin/wv2 x86 --streaming tests/overflow_wrap_shadow_test.w -o bin/overflow_wrap_shadow_test_streaming"
# wbuild: step="bin/overflow_wrap_shadow_test_streaming" expect_stdout="All tests passed!"
import lib.testing


int wrap_add(int a, int b):
	return 1000 + a + b


void test_user_function_replaces_the_intrinsic():
	assert_equal(1003, wrap_add(1, 2))
	assert_equal(-1, wrap_sub(1, 2))
	assert_equal(6, wrap_mul(3, 2))
