# The imported half of tests/lint_unused_result_closure_fixture.w
# (lint_unused_result_test): 'check --lint' on the importer says nothing
# about the discard below, 'check --lint-closure' reports it.
@must_use("the slot is taken on success")
int closure_part_reserve(int n):
	return n + 1


int closure_part_setup():
	closure_part_reserve(2)
	return 0
