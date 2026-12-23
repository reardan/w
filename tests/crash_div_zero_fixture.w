/*
Crash-report fixture (lib/crash.w, issue #378): an integer division by
zero (SIGFPE), its divisor from argc so no fold sees it. The
crash_trace_test targets build it with --div-check=off, since the default
check stops in __w_div_trap before the hardware faults
(tests/div_trap_fixture.w), and assert the report names crash_divide and main.
*/
import lib.lib
import lib.crash


int crash_divide(int n):
	return 100 / n


int main(int argc, int argv):
	crash_handler_install()
	return crash_divide(argc - 1)
