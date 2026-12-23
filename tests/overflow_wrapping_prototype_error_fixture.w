# '@wrapping' (K2) on a prototype would mark nothing: the body is
# compiled where the definition is, and the mark belongs there.
# expect_fail
# expect_stderr: error: '@wrapping' must precede a function definition
@wrapping
int mix(int a, int b);


int mix(int a, int b):
	return a + b


int main():
	return mix(1, 2)
