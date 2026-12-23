# An unexported method of an exported struct cannot be called by an
# importer.
# expect_fail
# expect_stderr: 'rect_hidden' is private to module 'tests.module_private_shapes'
import tests.module_private_shapes


int main():
	rect r
	r.w = 1
	r.h = 1
	return r.area() + r.hidden()
# wbuild: fixture_group=module_private_error_test
