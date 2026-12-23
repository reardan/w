/*
Contract clauses under --safe (K1, docs/projects/contracts.md, "--safe").
The checker reads a clause where its check runs -- a 'requires' at the
head of the body, an 'ensures' at each exit after the deferred
statements -- and holds it to reading: dereferencing an owner or a
reference, indexing a slice, calling a function that borrows shared.
With no argument every contract holds and main returns 0; one argument
breaks a 'requires', two an 'ensures', three an 'ensures' that a
deferred statement falsifies. The rejected programs are
tests/contract_safe_*_error_fixture.w.
*/
# wbuild: target=contract_safe_test tag=tests dep=wv2
# wbuild: step="bin/wv2 x86 --ast-required --safe --strict tests/contract_safe_fixture.w -o bin/contract_safe_fixture"
# wbuild: step="bin/contract_safe_fixture"
# wbuild: step="bin/contract_safe_fixture a" expect_status=1 expect_stderr="requires failed: n >= 0\n  in isqrt (" expect_stderr="stack trace (most recent call first):\n  at __w_contract_trap (" expect_stderr="at isqrt ("
# wbuild: step="bin/contract_safe_fixture a b" expect_status=1 expect_stderr="ensures failed: result.low <= s.low\n  in widen (" expect_stderr="at widen ("
# wbuild: step="bin/contract_safe_fixture a b c" expect_status=1 expect_stderr="ensures failed: *log == 12\n  in work (" expect_stderr="at work ("
# wbuild: step="bin/wv2 x86 --safe --contracts=off tests/contract_safe_fixture.w -o bin/contract_safe_fixture_off"
# wbuild: step="bin/contract_safe_fixture_off a" reject_stderr="requires failed"
# wbuild: target=contract_safe_x64_test tag=tests_x64 dep=wv2
# wbuild: step="bin/wv2 x64 --ast-required --safe --strict tests/contract_safe_fixture.w -o bin/contract_safe_fixture64"
# wbuild: step="bin/contract_safe_fixture64"
# wbuild: step="bin/contract_safe_fixture64 a" expect_status=1 expect_stderr="requires failed: n >= 0\n  in isqrt (" expect_stderr="at isqrt ("
# wbuild: step="bin/contract_safe_fixture64 a b" expect_status=1 expect_stderr="ensures failed: result.low <= s.low\n  in widen ("
# wbuild: step="bin/contract_safe_fixture64 a b c" expect_status=1 expect_stderr="ensures failed: *log == 12\n  in work ("
struct span:
	int low
	int high


int isqrt(int n):
	requires n >= 0
	ensures result * result <= n
	ensures (result + 1) * (result + 1) > n
	int r = 0
	while ((r + 1) * (r + 1) <= n): r = r + 1
	return r


# A shared slice: the clause indexes it
int first(ref int[] values):
	requires values.length > 0
	ensures result == values[0]
	return values[0]


int peek(ref int* cell):
	return *cell


# An owner the body does not move is still there at the exit, and a
# clause may lend it shared to a function
int total(own int* cell):
	requires *cell >= 0
	requires peek(cell) >= 0
	ensures result == *cell
	int v = *cell
	return v


# 'result' is a plain record
span widen(span s, int by):
	ensures result.low <= s.low
	ensures result.high >= s.high
	return span(s.low - by, s.high + by)


# No 'result' in a function that returns nothing; the clause reads
# through the mutable reference without borrowing it again
void bump(refmut int* cell):
	requires *cell < 100
	ensures *cell > 0
	*cell = *cell + 1


void note(refmut int* log, int v):
	*log = *log * 10 + v


# The deferred statement has run when the 'ensures' is checked
int work(refmut int* log, int n):
	requires n > 0
	ensures *log == 12
	ensures result == n + 1
	defer note(log, 2)
	note(log, 1)
	return n + 1


int main(int argc, int argv):
	int[3] values
	values[0] = 7
	values[1] = 8
	values[2] = 9
	if first(values) != 7: return 1
	own int* cell = new int
	*cell = 5
	bump(cell)
	if total(cell) != 6: return 2
	span s = span(2, 4)
	span w = widen(s, 3)
	if w.low != 0 - 1: return 3
	own int* log = new int
	*log = 0
	if argc == 4: *log = 5
	if argc == 2: return isqrt(0 - 4)
	if argc == 3:
		span bad = widen(s, 0 - 5)
		return bad.low
	if work(log, 4) != 5: return 4
	if *log != 12: return 5
	if isqrt(17) != 4: return 6
	return 0
