# An interface's own parameter takes no bound (an interface that
# includes another is a later unit of docs/projects/bounded_generics.md).
# expect_fail
# expect_stderr: interface 'sortable' takes an unbounded type parameter: 'interface NAME[T]:'
interface ordered[T]:
	bool operator<(T a, T b)


interface sortable[T: ordered]:
	bool operator==(T a, T b)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
