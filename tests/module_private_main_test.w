# A 'module private' root file without lib/testing: the entry point is
# exported, everything else stays in the file's namespace
# (docs/projects/namespaces.md, "Module privacy").
# wbuild: x64
# wbuild: step="bin/wv2 x86 --strict --streaming tests/module_private_main_test.w -o bin/module_private_main_streaming_test"
# wbuild: step="bin/module_private_main_streaming_test" expect_stdout="private main ok"
import lib.lib
import tests.module_private_other
module private

int scale = 5

int helper(int x):
	return x * scale

export int main():
	if (helper(2) != 10): return 1
	if (other_total(1) != 102): return 2
	println(c"private main ok")
	return 0
