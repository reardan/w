# wbuild: x64 expect_stdout="own handler ran for signal 11"
/*
The default crash report (lib/crash_default.w) must not get in the way
of a program that handles a fatal signal itself: a handler installed
with lib/signal.w replaces the default one, so the null read below
reaches this program's handler, which exits 0, and nothing is reported
on stderr.
*/
import lib.lib
import lib.signal


void own_handler(int sig, int context):
	print(c"own handler ran for signal ")
	println(itoa(sig))
	exit(0)


# i386 passes the classic frame: one argument, the sigcontext above it.
void own_entry(int sig):
	own_handler(sig, cast(int, &sig) + 4)


int read_null(int depth):
	int* p = cast(int*, 0)
	return p[0] + depth


int main(int argc, int argv):
	int handler = cast(int, own_entry)
	if (__word_size__ == 8): handler = cast(int, own_handler)
	signal_install_handler(11, handler, 0)
	return read_null(argc)
