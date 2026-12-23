# Two 'using' namespaces that both declare the bound's name.
# expect_fail
# expect_stderr: ambiguous name 'shape': declared in namespaces 'a' and 'b' (qualify it)
namespace a:
	interface shape[T]:
		int area(T* self)


namespace b:
	interface shape[T]:
		int area(T* self)


using a
using b


int total[T: shape](T* x):
	return 1


int main():
	return 0
# wbuild: fixture_group=interface_error_test
