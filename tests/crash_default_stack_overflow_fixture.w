/*
The default crash report (lib/crash_default.w): unbounded recursion on
the main thread exhausts the stack. The default handler runs on its
alternate signal stack, so the process prints the report with the
stack-overflow note, the repeated call site folded into one line, before
dying of SIGSEGV (status 139). Run by the crash_default_test targets in
tests/crash_default_null_fixture.w, which assert the line number below.
*/
import lib.lib


int crash_depth


int crash_recurse(int n):
	crash_depth = n
	return crash_recurse(n + 1) + 1


int main(int argc, int argv):
	return crash_recurse(0)
