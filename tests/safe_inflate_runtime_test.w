# DEFLATE decoding compiled under --safe (issue #933, unit A4a;
# docs/projects/safe_mode_adoption.md). The fixture imports
# libs/extras/compress/inflate_checked.w and the shared decoder
# libs/extras/compress/inflate_scan.w, so each --safe step compiles both
# as checked code; tests/safe_inflate_diff_test.w compares them with
# the unchecked inflate.w, which runs the same decoder instantiated with
# raw pointers. tests/safe_inflate_tool.w is a checked filter with no
# unsafe: block.
# wbuild: step="bin/wv2 check --json --safe tests/safe_inflate_runtime_fixture.w"
# wbuild: step="bin/wv2 check --json --safe x64 tests/safe_inflate_runtime_fixture.w"
# wbuild: step="bin/wv2 x86 --safe --strict tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_inflate_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_inflate_runtime64"
# wbuild: step="bin/wv2 x86 --safe --strict --ast-required --no-regs --no-inline tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_inflate_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict --ast-required --inline tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_inflate_runtime64"
# The checked contracts hold without the flag too.
# wbuild: step="bin/wv2 x86 --strict tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_inflate_runtime"
# wbuild: step="bin/wv2 x64 --strict tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_inflate_runtime64"
# wbuild: step="bin/wv2 win64 --safe --strict tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_cross.exe"
# wbuild: step="bin/wv2 arm64_darwin --safe --strict tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_darwin"
# wbuild: step="bin/wv2 arm64 --safe --strict tests/safe_inflate_runtime_fixture.w -o bin/safe_inflate_arm64"
# wbuild: step="bin/wv2 check --json --safe tests/safe_inflate_tool.w"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_inflate_tool.w -o bin/safe_inflate_tool64"
# An empty input is a truncated stream: inflate_truncated_error, 5.
# wbuild: step="bin/safe_inflate_tool64" stdin="" expect_status=5
# wbuild: target=safe_inflate_arm64_runtime_test tag=tests_arm64 dep=safe_inflate_runtime_test dep=wrun
# wbuild: step="env W_DEBUG_ALLOC=1 bin/wrun arm64 bin/safe_inflate_arm64"
int main():
	return 0
