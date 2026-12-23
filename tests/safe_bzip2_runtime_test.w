# bzip2 decoding compiled under --safe (issue #933, unit A4d;
# docs/projects/safe_mode_adoption.md). The fixture imports
# libs/standard/compression/bzip2_checked.w and the shared decoder
# bzip2_scan.w, so each --safe step compiles both as checked code;
# tests/safe_bzip2_diff_test.w compares them with the unchecked
# bzip2.w, which runs the same decoder instantiated with raw pointers.
# tests/safe_bzip2_tool.w is a checked decompressor with no unsafe:
# block.
# wbuild: step="bin/wv2 check --json --safe tests/safe_bzip2_runtime_fixture.w"
# wbuild: step="bin/wv2 check --json --safe x64 tests/safe_bzip2_runtime_fixture.w"
# wbuild: step="bin/wv2 x86 --safe --strict tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_bzip2_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_bzip2_runtime64"
# wbuild: step="bin/wv2 x86 --safe --strict --ast-required --no-regs --no-inline tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_bzip2_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict --ast-required --inline tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_bzip2_runtime64"
# The checked contracts hold without the flag too.
# wbuild: step="bin/wv2 x86 --strict tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_bzip2_runtime"
# wbuild: step="bin/wv2 x64 --strict tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_bzip2_runtime64"
# wbuild: step="bin/wv2 win64 --safe --strict tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_cross.exe"
# wbuild: step="bin/wv2 arm64_darwin --safe --strict tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_darwin"
# wbuild: step="bin/wv2 arm64 --safe --strict tests/safe_bzip2_runtime_fixture.w -o bin/safe_bzip2_arm64"
# wbuild: step="bin/wv2 check --json --safe tests/safe_bzip2_tool.w"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_bzip2_tool.w -o bin/safe_bzip2_tool64"
# No input at all decodes to no output; bytes that are no stream are
# bzip2_bad_magic_error, 301.
# wbuild: step="bin/safe_bzip2_tool64" stdin=""
# wbuild: step="bin/safe_bzip2_tool64" stdin="not bzip2" expect_status=1
# wbuild: target=safe_bzip2_arm64_runtime_test tag=tests_arm64 dep=safe_bzip2_runtime_test dep=wrun
# wbuild: step="env W_DEBUG_ALLOC=1 bin/wrun arm64 bin/safe_bzip2_arm64"
int main():
	return 0
