# Helpers loaded into the REPL by tests/safe_repl_thread_stop_test.w (with
# --no_main) for #878: a checked thread whose body hits a 'debugger' stop.
# The REPL parks the stopped thread (repl/core.w) and the main thread
# inspects it read-only at the prompt (:thread), then resumes it (:resume).
import lib.lib
import lib.safe_thread


struct stop_job:
	int amount


type stop_fn = fn[](own stop_job*) -> int


# Stops at the 'debugger' line with `doubled` live; after the main thread
# resumes it, returns doubled + 1.
int stop_entry(own stop_job* job):
	int doubled = job.amount * 2
	debugger
	return doubled + 1


optown WSafeThread* stop_start(int amount):
	stop_fn* entry = stop_entry
	return safe_thread_spawn(entry, new stop_job(amount))


int stop_finish(optown WSafeThread* thread):
	if (!thread): return -1
	own WSafeThread* started = thread
	return safe_thread_join(started)


int main():
	return 0
