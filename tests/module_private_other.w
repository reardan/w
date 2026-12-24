# Imported by tests/module_private_test.w next to module_private_shapes:
# a second 'module private' file with a helper of the same name.
import lib.lib
module private

int scale = 100

int helper(int x):
	return x + scale


# Repeating the directive changes nothing: it is already in effect
module private

struct cell:
	int a
	int b

export int other_total(int n):
	cell c
	c.a = helper(n)
	c.b = 1
	return c.a + c.b
