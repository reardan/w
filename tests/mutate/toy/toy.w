# The code under test in bin/wmutate's own test (wmutate_test, declared
# in tools/wmutate.w). Each function is here for one outcome; the line
# numbers are part of that target's expectations.


# toy-killed flips the comparison and the "max" case notices.
int toy_max(int a, int b):
	if (a > b): return a
	return b


# toy_check.w only ever clamps from above, so nothing notices an edit
# to the lower bound: toy-survives, and a survivor of the automatic
# mode (as is toy_max's "a >= b", which is the same function as "a > b").
int toy_clamp(int v, int lo, int hi):
	if (v < lo): return lo
	if (v > hi): return hi
	return v


# toy-hangs stops the counter, so its check runs into the deadline.
int toy_sum_below(int n):
	int sum = 0
	int i = 0
	while (i < n):
		sum = sum + i
		i = i + 1
	return sum


# No case calls this: its lines are not covered, and the automatic
# mode must not edit them.
int toy_unused(int a):
	if (a == 0): return 1
	return a + 1
