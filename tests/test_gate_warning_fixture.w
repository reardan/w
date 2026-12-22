# The test hygiene gate (compiler/test_registry.w, docs/testing.md):
# a zero-argument test_* function that the runner registers from a file
# that is neither '*_test.w' nor a fixture is reported at its definition.
# The marker comment accepts one where it stands; a function with
# arguments is not a test; this file is a fixture, so its own test is fine.
# expect_stderr: warning: test function 'test_misplaced' is defined outside a '_test.w' or fixture file [test-outside-test-file]
# expect_stderr: tests/test_gate/misplaced.w:8:6
# expect_stderr: help: move it to a '_test.w' file, rename it, or mark the line '# test-gate: allow'
# reject_stderr: test_allowed_by_marker
# reject_stderr: test_with_an_argument
# reject_stderr: test_in_the_fixture
import lib.testing
import tests.test_gate.misplaced


void test_in_the_fixture():
	assert_equal(3, 3)
# wbuild: fixture_group=warning_test
