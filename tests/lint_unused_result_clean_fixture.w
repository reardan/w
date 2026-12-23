# The shapes the always-on 'unused-result' warning leaves alone
# (docs/projects/unused_result.md): 'check' prints no warning for this
# file under either front end (lint_unused_result_test).
import lib.lib
import lib.result


enum colour:
	red
	green


wresult[int]* parse_port(int x):
	if x < 0: return result_new_error[int](1)
	return result_new_ok[int](x)


@must_use
int try_lock(int* lock):
	if *lock: return 0
	*lock = 1
	return 1


int plain(int x):
	return x + 1


colour pick(int x):
	if x: return red
	return green


void sink(int x):
	x = x + 1


int main():
	int lock = 0
	# a result nobody promised to check
	plain(1)
	pick(1)
	sink(2)
	# the discard spellings: '_ := f()' any number of times, 'T _ = f()'
	_ := parse_port(1)
	_ := try_lock(&lock)
	_ := parse_port(2)
	wresult[int]* _ = parse_port(3)
	wresult[int]* _ = parse_port(4)
	if lock: _ := parse_port(5)
	# the result is used
	wresult[int]* kept = parse_port(6)
	kept = parse_port(7)
	sink(try_lock(&lock))
	sink(parse_port(8).ok)
	parse_port(9).ok = 0
	if try_lock(&lock): sink(1)
	while try_lock(&lock): lock = 0
	lock = try_lock(&lock) + plain(try_lock(&lock))
	# used by a larger expression that is itself discarded: not this
	# rule's business ('check --lint' reports '+' and '==': unused-value)
	try_lock(&lock) + 1
	-try_lock(&lock)
	try_lock(&lock) == 0
	lock && try_lock(&lock)
	lock ? try_lock(&lock) : plain(lock)
	lock ? plain(lock) : try_lock(&lock)
	# a deferred call has no place to write '_ :='
	defer try_lock(&lock)
	# a line marked nolint is exempt from every lint rule, and from this
	# warning, which began as one
	parse_port(10) # nolint
	return kept.ok
