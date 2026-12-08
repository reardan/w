# 'using' names a declared namespace.
# expect_fail
# expect_stderr: unknown namespace 'nowhere'
using nowhere
# wbuild: fixture_group=namespace_error_test
