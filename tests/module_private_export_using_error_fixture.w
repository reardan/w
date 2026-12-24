# 'export' marks a declaration; a 'using' line declares nothing.
# expect_fail
# expect_stderr: 'export' is not supported on 'using'
import tests.namespaces_module
module private


export using ns_lib
# wbuild: fixture_group=module_private_error_test
