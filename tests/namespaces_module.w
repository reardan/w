# Imported by tests/namespaces_test.w: a namespace declared in another
# module, reopened there, and a same-named global next to it.
namespace ns_lib:
	int base = 100

	int init():
		return base + 1

	struct counter:
		int n

	int step():
		return 2

	void counter_bump(counter* c):
		c.n = c.n + step()


int init():
	return 7
