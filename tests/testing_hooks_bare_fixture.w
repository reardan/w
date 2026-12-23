# Driven by tests/testing_hooks_test.w: a program with its own runner
# (as lib/testing.w was before the per-file hooks existed). It defines
# __w_run_tests but neither __w_test_file_setup nor
# __w_test_file_teardown, so the compiler must hand it the tests alone
# and leave its testing_file_* functions uncalled.
import lib.lib


void __w_test_main();


int bare_order


void __w_run_tests(char* name, int fn):
	println(name)
	int* test_func = cast(int*, fn)
	test_func()


void testing_file_setup():
	bare_order = 900


void test_only():
	bare_order = bare_order * 10 + 4


void testing_file_teardown():
	bare_order = bare_order + 5000


int main():
	__w_test_main()
	print(c"order ")
	println(itoa(bare_order))
	return 0
