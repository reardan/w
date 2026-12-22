# Driven by tests/testing_isolate_test.w: a lib/testing.w program with a
# passing test, a failed assertion and a null dereference. In one process
# the run stops at the failed assertion; under --isolate each test gets
# its own verdict (docs/testing.md, "Process per test").
import lib.testing


void test_passes():
	assert_equal(4, 2 + 2)


void test_fails_an_assertion():
	assert_equal(1, 2)


int isolate_fixture_zero


void test_dereferences_null():
	int* p = cast(int*, isolate_fixture_zero)
	p[0] = 1
