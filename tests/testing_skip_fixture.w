# Driven by tests/testing_runner_test.w: tests that skip by capability
# (lib/ci_skip.w), for the runner's "[skipped by capability: N]" count.
# The counted skips go through test_skip_kvm with W_CI_NO_KVM set, the
# one form that returns even when the CI legs set W_CI_NO_SKIP.
import lib.testing
import lib.ci_skip


void test_runs():
	assert_equal(4, 2 + 2)


void test_skips_once():
	test_skip_kvm(c"SKIP: the fixture has no /dev/kvm")


# Two skips in one test are still one skipped test.
void test_skips_twice():
	test_skip_kvm(c"SKIP: the fixture has no /dev/kvm")
	test_skip_kvm(c"SKIP: and still has none")


# Under W_CI_NO_SKIP this is a failure (exit 1), as before.
void test_plain_skip():
	test_skip(c"SKIP: the fixture has no display")


# Last: in one process this ends the run. Under --isolate the skip is
# still counted, because the child reports it when it happens.
void test_skips_then_exits():
	test_skip_kvm(c"SKIP: the fixture has no /dev/kvm")
	exit(0)
