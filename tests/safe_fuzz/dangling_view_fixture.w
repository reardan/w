# A view that outlives its allocation, in unchecked W. '--safe' rejects
# the raw pointers; compiled without it, the read through 'view' is a
# use after free that tools/wsafefuzz.w's runs must report. This is the
# fuzzer's own test that its oracle sees such a program.
import lib.lib


int main():
	int* p = cast(int*, malloc(8))
	*p = 41
	int* view = p
	free(p)
	println(itoa(*view))
	return 0
