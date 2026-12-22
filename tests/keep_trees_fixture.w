# tests/keep_trees_test.w: a program whose first checked construct (the
# refmut parameter of keep_add) comes after a function that warns, so a
# compile that had been releasing function bodies has both something to
# repeat and something that must not print twice.
import lib.lib


int* keep_early(char* text):
	int* words = text
	return words


void keep_add(refmut int* value, int amount):
	*value = *value + amount


int keep_sum(refmut int* total):
	for i in range(4):
		defer: keep_add(total, i)
	return *total


int main():
	int total = 0
	int early = 0
	unsafe:
		if (keep_early(c"abcd") != 0): early = 1
	if early != 1: return 1
	if keep_sum(&total) != 6: return 2
	return 0
