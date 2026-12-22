# Content-Length framing compiled under --safe (issue #933, unit A1a;
# docs/projects/safe_mode_adoption.md). The fixture imports
# lib/framing_checked.w and the shared parsers lib/framing_scan.w, so
# each --safe step compiles both as checked code; lib/framing_test.w
# runs the same parsers instantiated with raw pointers.
# wbuild: step="bin/wv2 check --json --safe tests/safe_framing_runtime_fixture.w"
# wbuild: step="bin/wv2 check --json --safe x64 tests/safe_framing_runtime_fixture.w"
# wbuild: step="bin/wv2 x86 --safe --strict tests/safe_framing_runtime_fixture.w -o bin/safe_framing_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_framing_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_framing_runtime_fixture.w -o bin/safe_framing_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_framing_runtime64"
# wbuild: step="bin/wv2 x86 --safe --strict --ast-required --no-regs --no-inline tests/safe_framing_runtime_fixture.w -o bin/safe_framing_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_framing_runtime"
# wbuild: step="bin/wv2 x64 --safe --strict --ast-required --inline tests/safe_framing_runtime_fixture.w -o bin/safe_framing_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_framing_runtime64"
# The checked contracts hold without the flag too.
# wbuild: step="bin/wv2 x86 --strict tests/safe_framing_runtime_fixture.w -o bin/safe_framing_runtime"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_framing_runtime"
# wbuild: step="bin/wv2 x64 --strict tests/safe_framing_runtime_fixture.w -o bin/safe_framing_runtime64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_framing_runtime64"
# wbuild: step="bin/wv2 win64 --safe --strict tests/safe_framing_runtime_fixture.w -o bin/safe_framing_cross.exe"
# wbuild: step="bin/wv2 arm64_darwin --safe --strict tests/safe_framing_runtime_fixture.w -o bin/safe_framing_darwin"
# wbuild: step="bin/wv2 arm64 --safe --strict tests/safe_framing_runtime_fixture.w -o bin/safe_framing_arm64"
# wbuild: target=safe_framing_arm64_runtime_test tag=tests_arm64 dep=safe_framing_runtime_test dep=wrun
# wbuild: step="env W_DEBUG_ALLOC=1 bin/wrun arm64 bin/safe_framing_arm64"
int main():
	return 0
