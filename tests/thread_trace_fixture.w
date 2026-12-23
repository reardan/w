# wbuild: target=thread_trace_test tag=tests dep=wv2 dep=wexec dep=wtrace
# wbuild: step="bin/wv2 x86 tests/thread_trace_fixture.w -o bin/thread_trace_fixture"
# wbuild: step="bin/wv2 tests/thread_trace_check.w -o bin/thread_trace_check"
# wbuild: step="bin/thread_trace_check bin/thread_trace_fixture x86" expect_stdout="thread_trace x86: OK" timeout=120000
# wbuild: target=thread_trace_64_test tag=tests_x64 dep=wv2 dep=wexec dep=wtrace
# wbuild: step="bin/wv2 x64 tests/thread_trace_fixture.w -o bin/thread_trace_fixture64"
# wbuild: step="bin/wv2 tests/thread_trace_check.w -o bin/thread_trace_check64"
# wbuild: step="bin/thread_trace_check64 bin/thread_trace_fixture64 x64" expect_stdout="thread_trace x64: OK" timeout=120000
/*
The programs tests/thread_trace_check.w traces (docs/projects/threads.md,
"Tracing"). One mode per run:

  deadlock       two threads take two global mutexes in opposite orders,
                 each holding its first until the other holds its own, so
                 the program always hangs; main is blocked in thread_join
  task_deadlock  the same with two tasks and two task mutexes on one
                 scheduler, plus a task parked on a channel nobody sends
                 to; task_run gives up and the program exits normally
  clean          four threads share a mutex and a condition, two tasks
                 share a task mutex and a channel; every lock is released
  trap           a worker thread fails an assertion while holding a mutex
  crash          a worker thread writes through a null pointer with the
                 crash handler installed

Nothing here knows about tracing: the checker turns it on from outside
with W_TRACE_THREADS, and runs `clean` without it as well to see the
same output.
*/
import lib.lib
import lib.assert
import lib.crash
import lib.thread
import lib.time
import lib.task
import lib.task_sync
import lib.task_chan

wmutex first_lock
wmutex second_lock
int first_taken
int second_taken

wmutex counter_lock
wcond counter_changed
int counter
int workers_done

task_mutex* task_first
task_mutex* task_second
task_chan* task_inbox
int task_total


void wait_until_set(int* flag):
	while (atomic_load(flag) == 0): sleep_ms(1)


void hold_first_then_second(void* unused):
	mutex_lock(&first_lock)
	atomic_store(&first_taken, 1)
	wait_until_set(&second_taken)
	mutex_lock(&second_lock)
	mutex_unlock(&second_lock)
	mutex_unlock(&first_lock)


void hold_second_then_first(void* unused):
	mutex_lock(&second_lock)
	atomic_store(&second_taken, 1)
	wait_until_set(&first_taken)
	mutex_lock(&first_lock)
	mutex_unlock(&first_lock)
	mutex_unlock(&second_lock)


int run_deadlock():
	mutex_init(&first_lock)
	mutex_init(&second_lock)
	wthread* a = thread_spawn(hold_first_then_second, cast(void*, 0))
	wthread* b = thread_spawn(hold_second_then_first, cast(void*, 0))
	thread_join(a)
	thread_join(b)
	println(c"deadlock: not reached")
	return 0


generator int task_first_then_second():
	task_mutex_lock(task_first)
	task_yield_now()
	task_mutex_lock(task_second)
	task_mutex_unlock(task_second)
	task_mutex_unlock(task_first)


generator int task_second_then_first():
	task_mutex_lock(task_second)
	task_yield_now()
	task_mutex_lock(task_first)
	task_mutex_unlock(task_first)
	task_mutex_unlock(task_second)


generator int task_reader():
	int value = 0
	task_chan_recv(task_inbox, &value)


int run_task_deadlock():
	task_first = task_mutex_new()
	task_second = task_mutex_new()
	task_inbox = task_chan_new(0)
	task_scheduler* s = task_scheduler_new()
	task_spawn(s, task_first_then_second())
	task_spawn(s, task_second_then_first())
	task_spawn(s, task_reader())
	print(c"task_deadlock: task_run returned ")
	println(itoa(task_run(s)))
	return 0


void count_up(void* unused):
	for i in range(100):
		mutex_lock(&counter_lock)
		counter = counter + 1
		mutex_unlock(&counter_lock)
	mutex_lock(&counter_lock)
	workers_done = workers_done + 1
	cond_signal(&counter_changed)
	mutex_unlock(&counter_lock)


generator int task_sender():
	for i in range(10):
		task_mutex_lock(task_first)
		task_total = task_total + 1
		task_mutex_unlock(task_first)
		task_chan_send(task_inbox, i)


generator int task_receiver():
	for i in range(10):
		int value = 0
		task_chan_recv(task_inbox, &value)
		task_mutex_lock(task_first)
		task_total = task_total + value
		task_mutex_unlock(task_first)


int run_clean():
	mutex_init(&counter_lock)
	cond_init(&counter_changed)
	wthread*[4] workers
	for i in range(4): workers[i] = thread_spawn(count_up, cast(void*, 0))
	mutex_lock(&counter_lock)
	while (workers_done < 4): cond_wait(&counter_changed, &counter_lock)
	mutex_unlock(&counter_lock)
	for i in range(4): thread_join(workers[i])
	task_first = task_mutex_new()
	task_inbox = task_chan_new(0)
	task_scheduler* s = task_scheduler_new()
	task_spawn(s, task_sender())
	task_spawn(s, task_receiver())
	int result = task_run(s)
	print(c"clean: counter ")
	print(itoa(counter))
	print(c", tasks ")
	print(itoa(task_total))
	print(c", task_run ")
	println(itoa(result))
	return 0


void fail_holding_lock(void* unused):
	mutex_lock(&first_lock)
	asserts(c"trap: the worker's assertion failed", counter == 1)
	mutex_unlock(&first_lock)


void write_through_null(void* unused):
	mutex_lock(&first_lock)
	int* nowhere = cast(int*, counter)
	nowhere[0] = 1
	mutex_unlock(&first_lock)


int run_worker(thread_fn* body):
	mutex_init(&first_lock)
	wthread* worker = thread_spawn(body, cast(void*, 0))
	thread_join(worker)
	println(c"not reached")
	return 0


int main(int argc, char** argv):
	if (argc < 2):
		println2(c"usage: thread_trace_fixture deadlock|task_deadlock|clean|trap|crash")
		return 2
	char* mode = argv[1]
	if (strcmp(mode, c"deadlock") == 0): return run_deadlock()
	if (strcmp(mode, c"task_deadlock") == 0): return run_task_deadlock()
	if (strcmp(mode, c"clean") == 0): return run_clean()
	if (strcmp(mode, c"trap") == 0): return run_worker(fail_holding_lock)
	if (strcmp(mode, c"crash") == 0):
		crash_handler_install()
		return run_worker(write_through_null)
	println2(c"thread_trace_fixture: unknown mode")
	return 2
