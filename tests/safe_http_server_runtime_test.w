# HTTP/1.1 request reading compiled under --safe (issue #933, unit
# A4f; docs/projects/safe_mode_adoption.md). The fixture imports
# libs/standard/web/http_server_checked.w and the shared reader
# http_server_scan.w with http_scan.w, so each --safe step compiles
# them as checked code; tests/safe_http_server_diff_test.w compares
# them with the unchecked http_server.w, which runs the same reader
# instantiated with raw pointers. tests/safe_http_request_tool.w is a
# checked request reader with no unsafe: block.
# wbuild: step="bin/wv2 check --json --safe tests/safe_http_server_runtime_fixture.w"
# wbuild: step="bin/wv2 check --json --safe x64 tests/safe_http_server_runtime_fixture.w"
# wbuild: step="bin/wv2 x86 --safe --strict tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_server_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_server_runtime64"
# wbuild: step="bin/wv2 x86 --safe --strict --ast-required --no-regs --no-inline tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_server_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict --ast-required --inline tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_server_runtime64"
# The checked contracts hold without the flag too.
# wbuild: step="bin/wv2 x86 --strict tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_server_runtime"
# wbuild: step="bin/wv2 x64 --strict tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_http_server_runtime64"
# wbuild: step="bin/wv2 win64 --safe --strict tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_cross.exe"
# wbuild: step="bin/wv2 arm64_darwin --safe --strict tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_darwin"
# wbuild: step="bin/wv2 arm64 --safe --strict tests/safe_http_server_runtime_fixture.w -o bin/safe_http_server_arm64"
# wbuild: step="bin/wv2 check --json --safe tests/safe_http_request_tool.w"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_http_request_tool.w -o bin/safe_http_request_tool64"
# No bytes at all is the end of a connection, status 0; bytes that are
# no request are request_bad_request_error, 102, reported as 2.
# wbuild: step="bin/safe_http_request_tool64" stdin="" expect_status=0 expect_stdout="C0|"
# wbuild: step="bin/safe_http_request_tool64" stdin="not http" expect_status=2
# wbuild: step="bin/safe_http_request_tool64 count" stdin="GET / HTTP/1.0\n\nGET / HTTP/1.0\n\n" expect_status=0 expect_stdout="2 0\n"
# wbuild: target=safe_http_server_arm64_runtime_test tag=tests_arm64 dep=safe_http_server_runtime_test dep=wrun
# wbuild: step="env W_DEBUG_ALLOC=1 bin/wrun arm64 bin/safe_http_server_arm64"
int main():
	return 0
