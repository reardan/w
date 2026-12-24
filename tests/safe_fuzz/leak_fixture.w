# An allocation that is never released, in unchecked W: the fuzzer's
# own test that its Memcheck run reports a block still allocated at
# exit (tools/wsafefuzz.w).
import lib.lib


int main():
	int* kept = cast(int*, malloc(8))
	*kept = 7
	println(itoa(*kept))
	return 0
