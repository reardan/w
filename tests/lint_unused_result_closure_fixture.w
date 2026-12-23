# --lint-closure: the lint rules run in every file the named file
# imports too (lint_unused_result_test).
import tests.lint_unused_result_closure_part


int main():
	return closure_part_setup()
