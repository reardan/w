# tools/wllvm_oracle.w's own corpus: a program with no main of its own,
# built on lib/testing.w.
import lib.testing


void test_addition():
	assert_equal(4, 2 + 2)
