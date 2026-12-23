# PNG decoding compiled under --safe (issue #933, unit A4b;
# docs/projects/safe_mode_adoption.md). The fixture imports
# graphics/image/png_checked.w, the shared decoder
# graphics/image/png_scan.w and, under them, the checked zlib and
# DEFLATE readers and the shared CRC-32 and Adler-32 loops, so each
# --safe step compiles all of them as checked code;
# tests/safe_png_diff_test.w compares them with the unchecked png.w,
# which runs the same decoder instantiated with raw pointers.
# tests/safe_png_tool.w is a checked decoder with no unsafe: block.
# wbuild: step="bin/wv2 check --json --safe tests/safe_png_runtime_fixture.w"
# wbuild: step="bin/wv2 check --json --safe x64 tests/safe_png_runtime_fixture.w"
# wbuild: step="bin/wv2 x86 --safe --strict tests/safe_png_runtime_fixture.w -o bin/safe_png_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_png_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_png_runtime_fixture.w -o bin/safe_png_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_png_runtime64"
# wbuild: step="bin/wv2 x86 --safe --strict --ast-required --no-regs --no-inline tests/safe_png_runtime_fixture.w -o bin/safe_png_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_png_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict --ast-required --inline tests/safe_png_runtime_fixture.w -o bin/safe_png_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_png_runtime64"
# The checked contracts hold without the flag too.
# wbuild: step="bin/wv2 x86 --strict tests/safe_png_runtime_fixture.w -o bin/safe_png_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_png_runtime"
# wbuild: step="bin/wv2 x64 --strict tests/safe_png_runtime_fixture.w -o bin/safe_png_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_png_runtime64"
# wbuild: step="bin/wv2 win64 --safe --strict tests/safe_png_runtime_fixture.w -o bin/safe_png_cross.exe"
# wbuild: step="bin/wv2 arm64_darwin --safe --strict tests/safe_png_runtime_fixture.w -o bin/safe_png_darwin"
# wbuild: step="bin/wv2 arm64 --safe --strict tests/safe_png_runtime_fixture.w -o bin/safe_png_arm64"
# wbuild: step="bin/wv2 check --json --safe tests/safe_png_tool.w"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_png_tool.w -o bin/safe_png_tool64"
# An empty input is a truncated file: image_truncated_error, 702.
# wbuild: step="bin/safe_png_tool64" stdin="" expect_status=2
# wbuild: target=safe_png_arm64_runtime_test tag=tests_arm64 dep=safe_png_runtime_test dep=wrun
# wbuild: step="env W_DEBUG_ALLOC=1 bin/wrun arm64 bin/safe_png_arm64"
int main():
	return 0
