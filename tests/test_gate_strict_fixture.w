# The test hygiene gate is an ordinary warning: --strict, which the
# self-host stages build with, turns it into a failed compile.
# wfixture: --strict
# expect_fail
# expect_stderr: warning: test function 'test_misplaced' is defined outside a '_test.w' or fixture file [test-outside-test-file]
# expect_stderr: 1 warning(s) treated as errors (--strict)
import lib.testing
import tests.test_gate.misplaced
# wbuild: fixture_group=warning_test
