# Two namespaces in 'using' that both declare a name make it ambiguous.
# expect_fail
# expect_stderr: ambiguous name 'f': declared in namespaces 'a' and 'b' (qualify it)
namespace a:
	int f():
		return 1


namespace b:
	int f():
		return 2


using a
using b


int main():
	return f()
# wbuild: fixture_group=namespace_error_test
