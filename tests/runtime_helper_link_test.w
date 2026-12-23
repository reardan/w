# wbuild: x64
# The trap helpers are defined in structures/w_list.w, and the modules
# compiled before it (the allocator, lib/valgrind.w, lib/stack_trace.w,
# lib/memory_provenance.w) are checked like any other code: their bounds
# and division checks call __w_bounds_trap and __w_div_trap before those
# exist. The calls used to be linked to a declaration that was dropped
# with the calling function's scope and were never patched, so a failed
# check there jumped to a stale address. No index or divisor in those
# modules can be made to fail from outside, so this reads the machine
# code instead: the trap call of an early function must reach the helper.
# The compiler also refuses to drop such a declaration
# (compiler/symbol_table.w, sym_scope_drop_check).
# wbuild: step="bin/wv2 x86 --overflow=trap tests/runtime_helper_link_test.w -o bin/runtime_helper_link_test_trap"
# wbuild: step="bin/runtime_helper_link_test_trap" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 --overflow=trap tests/runtime_helper_link_test.w -o bin/runtime_helper_link_test_trap64"
# wbuild: step="bin/runtime_helper_link_test_trap64" expect_stdout="All tests passed!"
# With --ast-opt a dead arm of an early module can hold a call to a trap
# helper that is not defined yet. The arm used to be removed with a link
# of the helper's rel32 chain inside it, and every x86 --ast-opt
# --overflow=trap compile crashed when the chain was patched
# (compiler/symbol_table.w, sym_rel_links).
# wbuild: step="bin/wv2 x86 --ast-opt --overflow=trap tests/runtime_helper_link_test.w -o bin/runtime_helper_link_test_ast_opt"
# wbuild: step="bin/runtime_helper_link_test_ast_opt" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 --ast-opt --overflow=trap tests/runtime_helper_link_test.w -o bin/runtime_helper_link_test_ast_opt64"
# wbuild: step="bin/runtime_helper_link_test_ast_opt64" expect_stdout="All tests passed!"
import lib.testing


# The rel32 displacement at p, sign-extended to the word.
int link_rel32(char* p):
	int low = (p[0] & 255) | ((p[1] & 255) << 8) | ((p[2] & 255) << 16)
	int high = p[3] & 255
	if (high >= 128): high = high - 256
	return low + high * 16777216


# The number of 'call rel32' instructions in [from, to) whose target is
# helper. A byte 0xe8 that is not an opcode would have to be followed by
# exactly the helper's displacement to count, which no operand here is.
int link_calls_to(int from, int to, int helper):
	int count = 0
	for at in range(from, to - 4):
		char* p = cast(char*, at)
		if ((p[0] & 255) == 232):
			if (at + 5 + link_rel32(p + 1) == helper): count = count + 1
	return count


# lib/valgrind.w: vg_request indexes a fixed array seven times (six
# stores and the &args[0] it passes on).
void test_early_bounds_trap_calls_are_linked():
	int from = cast(int, vg_request)
	int to = cast(int, vg_init)
	asserts(c"vg_init follows vg_request", to > from)
	assert_equal(7, link_calls_to(from, to, cast(int, __w_bounds_trap)))


# lib/memory_provenance.w: __w_foreign_owner_check tests an alignment
# with two remainders, and is the last function of its module.
void test_early_division_trap_calls_are_linked():
	int from = cast(int, __w_foreign_owner_check)
	assert_equal(2, link_calls_to(from, from + 1024, cast(int, __w_div_trap)))


# A function compiled after the runtime was always linked: the scan
# itself finds a known call.
int link_divide(int a, int b):
	return a / b


void link_after_divide():
	return;


void test_scan_finds_a_late_call():
	assert_equal(2, link_divide(6, 3))
	assert_equal(1, link_calls_to(cast(int, link_divide), cast(int, link_after_divide), cast(int, __w_div_trap)))
