# The private method rejection on the streaming front end.
# wfixture: --streaming
# expect_fail
# expect_stderr: 'rect_hidden' is private to module 'tests.module_private_shapes'
import tests.module_private_shapes


int main():
	rect r
	r.w = 1
	r.h = 1
	return r.hidden()
# wbuild: fixture_group=module_private_error_test
