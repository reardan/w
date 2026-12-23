# 'int' and 'bool' results are not interchangeable.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'blob' does not satisfy 'checked': 'blob_valid' is 'int blob_valid(blob*)', required 'bool valid(blob* self)'
interface checked[T]:
	bool valid(T* self)


int valid_count[T: checked](T* value):
	return 1


struct blob:
	int size


int blob_valid(blob* self):
	return self.size > 0


int main():
	blob b
	return valid_count[blob](&b)
# wbuild: fixture_group=interface_error_test
