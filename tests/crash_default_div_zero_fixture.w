/*
The default crash report (lib/crash_default.w): an integer division by
zero (SIGFPE, status 136). The divisor comes from argc so the division
cannot be folded away at compile time. Run by the crash_default_test
targets in tests/crash_default_null_fixture.w, which assert the line
numbers below.
*/
import lib.lib


int crash_divide(int n):
	return 100 / n


int main(int argc, int argv):
	return crash_divide(argc - 1)
