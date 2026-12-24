# 'private' is the only module directive.
# expect_fail
# expect_stderr: 'module private' is the only module directive, found 'module public'
module public


int main():
	return 0
# wbuild: fixture_group=module_private_error_test
