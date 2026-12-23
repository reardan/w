# A generic a 'module private' file exports cannot be bounded by an
# interface the file keeps to itself: the generic's callers could not
# name what they have to satisfy. Reported at the bound, in the module.
# expect_fail
# expect_stderr: exported generic 'bm_once' is bounded by 'bm_detail', which is private to module 'tests.bounded_generic_module'
# expect_stderr: bounded_generic_module.w:16:23
import tests.bounded_generic_module


int main():
	return 0
# wbuild: fixture_group=interface_error_test
