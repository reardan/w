# For lint_unused_result_test: a marked function to call from a REPL
# prompt, a wsh entry and a wdbg session, and from the script beside it
# (tests/unused_result_script_fixture.w).
@must_use("the slot is taken on success")
int interactive_reserve(int n):
	return n + 40
