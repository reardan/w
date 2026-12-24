# A bounded parameter has no fields: only what its bounds require.
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: it has no field 'x'
# expect_stderr: 'T: ordered' is declared here; a bounded generic's body uses its values only through the bound
interface ordered[T]:
	bool operator<(T a, T b)


int first[T: ordered](T* value):
	return value.x


int main():
	return 0
# wbuild: fixture_group=interface_error_test
