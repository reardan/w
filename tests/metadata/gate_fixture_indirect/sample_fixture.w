# A fixture: it may import lib.testing and the support module.
import lib.testing
import support.testing


void test_sample():
	assert_equal(42, support_answer())
