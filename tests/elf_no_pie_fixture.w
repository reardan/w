# The --no-pie counterpart of tests/elf_pie_fixture.w, run by
# elf_pie_test: a fixed-address image is not slid, its code sits at its
# link address below 4GB on x64 as on x86, and stored pointers, forward
# function addresses and stack traces work as they do in a PIE.
import lib.lib
import lib.assert
import lib.stack_trace

int[3] fixed_items

int fixed_forward(int n);
type fixed_callback = fn(int) -> int

int main():
	fixed_items[2] = 73
	assert_equal(73, fixed_items[2])
	fixed_callback* callback = fixed_forward
	assert_equal(42, callback(41))
	st_init(cast(int, main))
	assert_equal(1, st_state)
	assert_strings_equal(c"main", stack_trace_symbol(cast(int, main)))
	asserts(c"a fixed-address image is not slid", st_slide == 0)
	asserts(c"code at its link address", (cast(int, main) >> 24) == 8)
	print(c"fixed-address image, main at ")
	println(hex_fixed(cast(int, main), 16))
	return 0

int fixed_forward(int n):
	return n + 1
