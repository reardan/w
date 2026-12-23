# The imported half of tests/lint_unused_result_closure_fixture.w
# (lint_unused_result_test). The discard below is reported whenever this
# file is compiled, as an import too: 'unused-result' is an always-on
# warning. The unused local is an opt-in rule: 'check --lint' on the
# importer says nothing about it, 'check --lint-closure' reports it.
@must_use("the slot is taken on success")
int closure_part_reserve(int n):
	return n + 1


int closure_part_setup():
	int spare = 4
	closure_part_reserve(2)
	return 0
