# The opt-in 'unused-value' lint rule (docs/projects/unused_result.md,
# "A dropped larger expression"): every statement of reported() ends in
# an operator whose value nothing reads. lint_unused_result_test holds
# the expected lines and compares the two front ends; the statements of
# quiet() are the shapes the rule leaves alone.
import lib.lib


struct counter:
	int n


int ready(int* lock):
	return *lock == 0


int bump(counter* c):
	c.n = c.n + 1
	return c.n


int reported(int a, int b):
	int lock = 0
	counter c
	c.n = 0
	int* p = &a
	ready(&lock) == 0
	a + b
	a - 1
	a* b
	a / (b + 1)
	a % (b + 1)
	a << 2
	a >> 1
	a < b
	a >= b
	a != b
	a & b
	a | b
	a ^ b
	bump(&c) + 1
	c.n == 3
	p + 4
	(a + b)
	if a: a == b
	for i in range(2): i + a
	return c.n


int quiet(int a, int b):
	int lock = 0
	counter c
	c.n = 0
	list[int] xs = new list[int]
	# an assignment uses the value, with any operator
	a = a + b
	a += 1
	a -= b
	a <<= 1
	a++
	c.n = a * b
	xs.push(a + b)
	# a call's value is another rule's business ('unused-result')
	ready(&lock)
	bump(&c)
	# '&&', '||' and '?:' may be written for the effect of one arm
	a && bump(&c)
	a || bump(&c)
	a ? bump(&c) : ready(&lock)
	# a membership test is a runtime call
	(a in xs)
	# a bare read is not reported
	c.n
	xs[0]
	# a value that an assignment inside it stored
	(a = b) + 1
	# a line marked nolint is exempt
	a == b # nolint
	return a + b + c.n


int main():
	return (reported(1, 2) + quiet(1, 2)) * 0
