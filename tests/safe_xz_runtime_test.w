# .xz and .lzma decoding compiled under --safe (issue #933, unit A4e;
# docs/projects/safe_mode_adoption.md). The fixture imports
# libs/standard/compression/xz_checked.w and the shared decoder
# xz_scan.w with libs/standard/crypto/sha256_scan.w, so each --safe
# step compiles them as checked code; tests/safe_xz_diff_test.w
# compares them with the unchecked xz.w, which runs the same decoder
# instantiated with raw pointers. tests/safe_xz_tool.w is a checked
# decompressor with no unsafe: block.
# wbuild: step="bin/wv2 check --json --safe tests/safe_xz_runtime_fixture.w"
# wbuild: step="bin/wv2 check --json --safe x64 tests/safe_xz_runtime_fixture.w"
# wbuild: step="bin/wv2 x86 --safe --strict tests/safe_xz_runtime_fixture.w -o bin/safe_xz_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_xz_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_xz_runtime_fixture.w -o bin/safe_xz_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_xz_runtime64"
# wbuild: step="bin/wv2 x86 --safe --strict --ast-required --no-regs --no-inline tests/safe_xz_runtime_fixture.w -o bin/safe_xz_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_xz_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict --ast-required --inline tests/safe_xz_runtime_fixture.w -o bin/safe_xz_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_xz_runtime64"
# The checked contracts hold without the flag too.
# wbuild: step="bin/wv2 x86 --strict tests/safe_xz_runtime_fixture.w -o bin/safe_xz_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_xz_runtime"
# wbuild: step="bin/wv2 x64 --strict tests/safe_xz_runtime_fixture.w -o bin/safe_xz_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_xz_runtime64"
# wbuild: step="bin/wv2 win64 --safe --strict tests/safe_xz_runtime_fixture.w -o bin/safe_xz_cross.exe"
# wbuild: step="bin/wv2 arm64_darwin --safe --strict tests/safe_xz_runtime_fixture.w -o bin/safe_xz_darwin"
# wbuild: step="bin/wv2 arm64 --safe --strict tests/safe_xz_runtime_fixture.w -o bin/safe_xz_arm64"
# wbuild: step="bin/wv2 check --json --safe tests/safe_xz_tool.w"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_xz_tool.w -o bin/safe_xz_tool64"
# No input at all is xz_truncated_error, 5; bytes that are no stream
# are xz_format_error, 1.
# wbuild: step="bin/safe_xz_tool64" stdin="" expect_status=5
# wbuild: step="bin/safe_xz_tool64" stdin="not xz" expect_status=1
# wbuild: target=safe_xz_arm64_runtime_test tag=tests_arm64 dep=safe_xz_runtime_test dep=wrun
# wbuild: step="env W_DEBUG_ALLOC=1 bin/wrun arm64 bin/safe_xz_arm64"
int main():
	return 0
