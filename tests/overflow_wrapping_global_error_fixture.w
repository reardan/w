# '@wrapping' (K2, docs/projects/overflow_trap.md) marks a function
# definition; in front of anything else it is an error, in every build
# mode.
# expect_fail
# expect_stderr: error: '@wrapping' must precede a function definition
@wrapping
int counter


int main():
	return counter
