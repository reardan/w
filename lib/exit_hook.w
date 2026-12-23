/*
One function to run when the process is about to go away.

exit() on Linux x86/x64 (lib/syscalls_linux_x86.w) calls the hook before
its exit_group, and so does the fatal-signal reporter (lib/crash.w)
after it has printed its report. That covers a normal return from main,
every trap helper (they all end in exit(1)), a failed assertion and a
reported crash. A process killed by a signal nobody handles, or one
that ends through a raw exit_group, never reaches it.

The only user is lib/thread_trace.w, which writes its event rings to
the trace file here. The hook is 0 until tracing is switched on, so a
program that does not trace pays one load and one branch per exit.

reason is 0 from exit() and the signal number from the crash reporter.
The hook can run on any thread, on a task stack or on a signal stack,
while other threads are still running, and more than once: it must not
allocate, and it must not call exit().

This file is in the seed's import graph (lib/syscalls_linux_x86.w and
lib/crash.w import it): seed-era syntax only.
*/

type exit_hook_fn = fn(int) -> void


exit_hook_fn* exit_hook


void exit_hook_run(int reason):
	if (cast(int, exit_hook) != 0): exit_hook(reason)
