# The always-on 'unused-result' warning fires in an imported file, and
# --lint-closure runs the opt-in semantic rules there too
# (lint_unused_result_test).
import tests.lint_unused_result_closure_part


int main():
	return closure_part_setup()
