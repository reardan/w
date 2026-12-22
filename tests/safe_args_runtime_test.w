# A checked command-line tool reading its arguments (lib/safe_args.w;
# issue #933, unit A3; docs/projects/safe_mode_adoption.md). The tool,
# tests/safe_args_tool.w, contains no unsafe block and is
# compiled with --safe here for every supported target, then run with
# arguments. tests/safe_args_test.w asserts its exact output and the
# entry contract's accepted and rejected forms.
# wbuild: step="bin/wv2 check --json --safe tests/safe_args_tool.w"
# wbuild: step="bin/wv2 check --json --safe x64 tests/safe_args_tool.w"
# wbuild: step="bin/wv2 x86 --safe --strict tests/safe_args_tool.w -o bin/safe_args_tool"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool sum 40 2" expect_stdout="42"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool echo 'two words' '' end" expect_stdout="two words  end"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool json [1,2] {" expect_status=1 expect_stdout="1\n0\n"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool" expect_status=2
# wbuild: step="bin/wv2 x64 --safe --strict tests/safe_args_tool.w -o bin/safe_args_tool64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool64 sum 40 2" expect_stdout="42"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool64 echo 'two words' '' end" expect_stdout="two words  end"
# wbuild: step="sh -c 'printf \"Content-Length: 2\\r\\n\\r\\n{}\" | env W_DEBUG_ALLOC=1 bin/safe_args_tool64 frames'" expect_stdout="2 1\n1\n"
# wbuild: step="bin/wv2 x86 --safe --strict --ast-required --no-regs --no-inline tests/safe_args_tool.w -o bin/safe_args_tool"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool sum 40 2" expect_stdout="42"
# wbuild: step="bin/wv2 x64 --safe --strict --ast-required --inline tests/safe_args_tool.w -o bin/safe_args_tool64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool64 sum 40 2" expect_stdout="42"
# The entry contract holds without the flag too.
# wbuild: step="bin/wv2 x64 --strict tests/safe_args_tool.w -o bin/safe_args_tool64"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/safe_args_tool64 sum 40 2" expect_stdout="42"
# wbuild: step="bin/wv2 win64 --safe --strict tests/safe_args_tool.w -o bin/safe_args_cross.exe"
# wbuild: step="bin/wv2 arm64_darwin --safe --strict tests/safe_args_tool.w -o bin/safe_args_darwin"
# wbuild: step="bin/wv2 arm64 --safe --strict tests/safe_args_tool.w -o bin/safe_args_arm64"
# wbuild: step="bin/wv2 wasm --safe --strict tests/safe_args_tool.w -o bin/safe_args_wasm"
# wbuild: target=safe_args_wasm_runtime_test tag=tests_wasm dep=safe_args_runtime_test dep=wrun
# wbuild: step="bin/wrun wasm bin/safe_args_wasm sum 40 2" expect_stdout="42"
# wbuild: step="bin/wrun wasm bin/safe_args_wasm echo 'two words' '' end" expect_stdout="two words  end"
# wbuild: target=safe_args_arm64_runtime_test tag=tests_arm64 dep=safe_args_runtime_test dep=wrun
# wbuild: step="env W_DEBUG_ALLOC=1 bin/wrun arm64 bin/safe_args_arm64 sum 40 2" expect_stdout="42"
int main():
	return 0
