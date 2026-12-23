# expect_fail
# wfixture: --strict
# 'unused-result' is an always-on warning (docs/projects/unused_result.md):
# no --lint, and it fires in an imported file too. The warning_test
# target compiles this file with bin/wfixture. --strict turns the count
# into the last line of stderr, which pins "once per site": the generic
# body below is instantiated three times and the small function is
# inlined at three call sites, and each is reported once. The two
# silenced discards ('_ :=' and '# nolint') are not counted.
# expect_stderr: warning: result of 'closure_part_reserve' is discarded; 'closure_part_reserve' is marked @must_use: the slot is taken on success [unused-result]
# expect_stderr: tests/lint_unused_result_closure_part.w:13:2
# expect_stderr: warning: result of 'warn_reserve' is discarded; 'warn_reserve' is marked @must_use [unused-result]
# expect_stderr: tests/unused_result_warning_fixture.w:31:2
# expect_stderr: help: write '_ := warn_reserve(...)' to discard it on purpose
# expect_stderr: warning: result of 'warn_parse' is discarded; it returns wresult[int]* [unused-result]
# expect_stderr: tests/unused_result_warning_fixture.w:45:2
# expect_stderr: tests/unused_result_warning_fixture.w:36:2
# expect_stderr: error: 4 warning(s) treated as errors (--strict)
import lib.lib
import lib.result
import tests.lint_unused_result_closure_part


@must_use
int warn_reserve(int n):
	return n + 1


# small enough to be inlined at each of its call sites
int warn_twice(int n):
	warn_reserve(n)
	return n * 2


T warn_keep[T](T a):
	warn_reserve(1)
	return a


wresult[int]* warn_parse(int n):
	return result_new_ok[int](n)


int main():
	warn_parse(7)
	_ := warn_parse(8)
	warn_parse(9) # nolint
	int total = warn_twice(1) + warn_twice(2) + warn_twice(3)
	total = total + warn_keep[int](1)
	char* s = warn_keep[char*](c"x")
	total = total + strlen(s) + warn_keep(4) + closure_part_setup()
	return total - 18
# wbuild: fixture_group=warning_test
