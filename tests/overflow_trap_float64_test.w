# --overflow=trap (K2, docs/projects/overflow_trap.md): a float64 stored
# into a narrower integer is checked after the conversion, like a float32
# (tests/overflow_trap_test.w). float64 needs a 64-bit target, so both
# front ends compile it for x64.
# wbuild: target=overflow_trap_float64_test tag=tests dep=wv2
# wbuild: step="bin/wv2 x64 --overflow=trap tests/overflow_trap_float64_test.w -o bin/overflow_trap_float64_test"
# wbuild: step="bin/overflow_trap_float64_test" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 --streaming --overflow=trap tests/overflow_trap_float64_test.w -o bin/overflow_trap_float64_streaming"
# wbuild: step="bin/overflow_trap_float64_streaming" expect_stdout="All tests passed!"
import lib.testing


float64 g_d
int g_r


void t_narrow_from_float64():
	int8 c = g_d
	g_r = c


void t_narrow_from_float64_wide():
	int32 c = g_d
	g_r = c


void test_float64_narrowing_store():
	g_d = 100.0
	t_narrow_from_float64()
	assert_equal(100, g_r)
	g_d = -128.0
	t_narrow_from_float64()
	assert_equal(-128, g_r)
	g_d = 70000.0
	t_narrow_from_float64_wide()
	assert_equal(70000, g_r)
	g_d = 300.0
	expect_trap(t_narrow_from_float64, c"does not fit")
	g_d = 3000000000.0
	expect_trap(t_narrow_from_float64_wide, c"does not fit")
