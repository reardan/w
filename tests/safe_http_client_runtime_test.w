# HTTP/1.1 response reading compiled under --safe (issue #933, unit
# A4g; docs/projects/safe_mode_adoption.md). The fixture imports
# libs/standard/web/http_client_checked.w and the shared reader
# http_client_scan.w with http_scan.w, so each --safe step compiles
# them as checked code; tests/safe_http_client_diff_test.w compares
# them with the unchecked http_client.w, which runs the same reader
# instantiated with raw pointers. tests/safe_http_response_tool.w is a
# checked response reader with no unsafe: block.
# wbuild: step="bin/wv2 check --json --safe tests/safe_http_client_runtime_fixture.w"
# wbuild: step="bin/wv2 check --json --safe x64 tests/safe_http_client_runtime_fixture.w"
# wbuild: step="bin/wv2 x86 --safe --strict tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_client_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_client_runtime64"
# wbuild: step="bin/wv2 x86 --safe --strict --ast-required --no-regs --no-inline tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_client_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict --ast-required --inline tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_client_runtime64"
# The checked contracts hold without the flag too.
# wbuild: step="bin/wv2 x86 --strict tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_client_runtime"
# wbuild: step="bin/wv2 x64 --strict tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_client_runtime64"
# wbuild: step="bin/wv2 win64 --safe --strict tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_cross.exe"
# wbuild: step="bin/wv2 arm64_darwin --safe --strict tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_darwin"
# wbuild: step="bin/wv2 arm64 --safe --strict tests/safe_http_client_runtime_fixture.w -o bin/safe_http_client_arm64"
# wbuild: step="bin/wv2 check --json --safe tests/safe_http_response_tool.w"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_http_response_tool.w -o bin/safe_http_response_tool64"
# No bytes at all is a connection that gave no response, status 0;
# bytes that are no response are response_bad_response_error, 8; a
# body cut short is response_truncated_body_error, 12.
# wbuild: step="bin/safe_http_response_tool64" stdin="" expect_status=0 expect_stdout="C"
# wbuild: step="bin/safe_http_response_tool64" stdin="not http" expect_status=8
# wbuild: step="bin/safe_http_response_tool64 count" stdin="HTTP/1.0 404 Not Found\nContent-Length: 4\n\ngone" expect_status=0 expect_stdout="404 4\n"
# wbuild: step="bin/safe_http_response_tool64 count" stdin="HTTP/1.0 200 OK\nContent-Length: 9\n\ngone" expect_status=12 expect_stdout="200 4\n"
# wbuild: target=safe_http_client_arm64_runtime_test tag=tests_arm64 dep=safe_http_client_runtime_test dep=wrun
# wbuild: step="env W_DEBUG_ALLOC=1 bin/wrun arm64 bin/safe_http_client_arm64"
int main():
	return 0
