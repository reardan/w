# A generic function takes '@must_use' and no other attribute.
# expect_fail
# expect_stderr: error: attributes must precede a function, global or extern declaration
import lib.lib


@must_use @weak
T same[T](T x):
	return x


int main():
	return same(0)
