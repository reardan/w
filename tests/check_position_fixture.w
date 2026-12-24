# wbuild: target=check_position_test tag=tests dep=wv2
# wbuild: step="bin/wv2 check --imports --json --quiet tests/check_position_fixture.w" expect_stdout="\"line\": 21, \"column\": 19, \"severity\": \"warning\", \"message\": \"symbol 'transitive_leaf_value' resolves through a transitive import" reject_stdout="\"line\": 20, "
# wbuild: step="bin/wv2 check --stats --quiet tests/check_position_fixture.w" expect_stderr="regalloc: bodies scanned: 0 "
# wbuild: step="bin/wv2 check --stats --quiet --regs tests/check_position_fixture.w" reject_stderr="regalloc: bodies scanned: 0 "
# wbuild: step="bin/wv2 --stats --quiet tests/check_position_fixture.w -o bin/check_position_fixture" reject_stderr="regalloc: bodies scanned: 0 "
#
# `w check` writes no image, so it leaves out the passes that only make
# the image faster (docs/projects/compiler_performance.md §17), but it
# keeps rotated loops: a rotated loop lowers its condition after its
# body, and a warning reported once per symbol (check --imports here)
# is therefore reported at the use in the body, line 21, not at the one
# in the condition, line 20. What check prints must not move when it
# gets cheaper; this fixture is the position that would.
import tests.transitive_import_mid


int main():
	int total = 0
	# x64: the loop below is rotated.
	while (transitive_leaf_value() > total + 100):
		total = total + transitive_leaf_value()
	return total
