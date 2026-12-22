# wbuild: target=lock_level_trap_test tag=tests dep=wv2
# wbuild: step="bin/wv2 x86 tests/lock_level_fixture.w -o bin/lock_level_fixture"
# wbuild: step="bin/lock_level_fixture order" expect_status=1 expect_stderr="lock order violation: taking level 2 while holding level 1" expect_stderr="level 1 was acquired at:" expect_stderr="at take_low (" expect_stderr="stack trace (most recent call first):" expect_stderr="at take_high (" expect_stderr="lock_level_fixture.w:" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture same" expect_status=1 expect_stderr="lock order violation: taking level 1 while holding level 1" expect_stderr="at take_low (" expect_stderr="at take_twin (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture relock" expect_status=1 expect_stderr="lock order violation: taking level 2 while holding level 2" expect_stderr="at take_high (" expect_stderr="at run_relock (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture try" expect_status=1 expect_stderr="try-lock out of order is not checked" expect_stderr="lock order violation: taking level 3 while holding level 2" expect_stderr="level 2 was acquired at:" expect_stderr="at mutex_try_lock (" expect_stderr="at take_top (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture unlock" expect_status=1 expect_stderr="lock level violation: unlocking level 2, which this thread does not hold" expect_stderr="at mutex_unlock (" expect_stderr="at run_unlock (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture unlock_other" expect_status=1 expect_stderr="lock level violation: unlocking level 2, which this thread does not hold" expect_stderr="at unlock_worker (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture exit" expect_status=1 expect_stderr="lock level violation: thread exited while holding level 2" expect_stderr="level 2 was acquired at:" expect_stderr="at exit_worker (" expect_stderr="at thread_entry (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture wait" expect_status=1 expect_stderr="lock level violation: waiting on level 2 while holding level 1" expect_stderr="level 1 was acquired at:" expect_stderr="at take_low (" expect_stderr="at cond_wait (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture task_order" expect_status=1 expect_stderr="lock order violation: taking level 2 while holding level 1" expect_stderr="level 1 was acquired at:" expect_stderr="at task_order_body (" expect_stderr="at task_take_high (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture task_unlock" expect_status=1 expect_stderr="lock level violation: unlocking level 1, which this task does not hold" expect_stderr="at task_mutex_unlock (" expect_stderr="at task_thief_body (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture task_exit" expect_status=1 expect_stderr="lock level violation: task finished while holding level 2" expect_stderr="level 2 was acquired at:" expect_stderr="at task_leaker_body (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture unleveled" expect_stdout="unleveled locks are never checked"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/lock_level_fixture leaks" expect_stdout="leveled locks leave no heap block"
# wbuild: target=lock_level_trap_x64_test tag=tests_x64 dep=wv2
# wbuild: step="bin/wv2 x64 tests/lock_level_fixture.w -o bin/lock_level_fixture64"
# wbuild: step="bin/lock_level_fixture64 order" expect_status=1 expect_stderr="lock order violation: taking level 2 while holding level 1" expect_stderr="level 1 was acquired at:" expect_stderr="at take_low (" expect_stderr="stack trace (most recent call first):" expect_stderr="at take_high (" expect_stderr="lock_level_fixture.w:" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 same" expect_status=1 expect_stderr="lock order violation: taking level 1 while holding level 1" expect_stderr="at take_low (" expect_stderr="at take_twin (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 relock" expect_status=1 expect_stderr="lock order violation: taking level 2 while holding level 2" expect_stderr="at take_high (" expect_stderr="at run_relock (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 try" expect_status=1 expect_stderr="try-lock out of order is not checked" expect_stderr="lock order violation: taking level 3 while holding level 2" expect_stderr="level 2 was acquired at:" expect_stderr="at mutex_try_lock (" expect_stderr="at take_top (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 unlock" expect_status=1 expect_stderr="lock level violation: unlocking level 2, which this thread does not hold" expect_stderr="at mutex_unlock (" expect_stderr="at run_unlock (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 unlock_other" expect_status=1 expect_stderr="lock level violation: unlocking level 2, which this thread does not hold" expect_stderr="at unlock_worker (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 exit" expect_status=1 expect_stderr="lock level violation: thread exited while holding level 2" expect_stderr="level 2 was acquired at:" expect_stderr="at exit_worker (" expect_stderr="at thread_entry (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 wait" expect_status=1 expect_stderr="lock level violation: waiting on level 2 while holding level 1" expect_stderr="level 1 was acquired at:" expect_stderr="at take_low (" expect_stderr="at cond_wait (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 task_order" expect_status=1 expect_stderr="lock order violation: taking level 2 while holding level 1" expect_stderr="level 1 was acquired at:" expect_stderr="at task_order_body (" expect_stderr="at task_take_high (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 task_unlock" expect_status=1 expect_stderr="lock level violation: unlocking level 1, which this task does not hold" expect_stderr="at task_mutex_unlock (" expect_stderr="at task_thief_body (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 task_exit" expect_status=1 expect_stderr="lock level violation: task finished while holding level 2" expect_stderr="level 2 was acquired at:" expect_stderr="at task_leaker_body (" reject_stderr="not reached"
# wbuild: step="bin/lock_level_fixture64 unleveled" expect_stdout="unleveled locks are never checked"
# wbuild: step="env W_DEBUG_ALLOC=1 bin/lock_level_fixture64 leaks" expect_stdout="leveled locks leave no heap block"
/*
Lock-level traps (lib/lock_level.w, docs/projects/threads.md "Lock
levels"). Each scenario, chosen by the first argument, breaks one rule
and must die with the report the steps above assert: the message, where
the conflicting lock was acquired, and where the offending call is.
Every order scenario runs on one thread (or one task): the point of the
check is that no second thread and no unlucky schedule is needed. A
line that prints "not reached" follows each trap, so a check that
returns instead of stopping the program fails its step.

The clean cases (correct order, re-lock, try-lock, cond_wait, tasks
handing a lock over) are tests/lock_level_test.w.
*/
import lib.lib
import lib.memory_debug
import lib.thread
import lib.task
import lib.task_sync


wmutex low       # level 1
wmutex twin      # level 1 as well
wmutex high      # level 2
wmutex top       # level 3
wmutex plain_a   # unleveled
wmutex plain_b   # unleveled
wcond signal


void take_low():
	mutex_lock(&low)


void take_twin():
	mutex_lock(&twin)


void take_high():
	mutex_lock(&high)


void take_top():
	mutex_lock(&top)


# Level 1 then level 2: the order a deadlock needs, with nobody to
# deadlock against.
void run_order():
	take_low()
	take_high()


# Two locks at one level have no order between them.
void run_same():
	take_low()
	take_twin()


# Locking a mutex the thread already holds is the same violation: its
# level is not strictly below itself. Without the check this is a
# self-deadlock.
void run_relock():
	take_high()
	take_high()


# A try-lock is recorded but not checked; the blocking lock after it is
# checked against it.
void run_try():
	take_low()
	if (mutex_try_lock(&high) == 0): exit(3)
	print_error("try-lock out of order is not checked\n")
	take_top()


void run_unlock():
	mutex_lock(&high)
	mutex_unlock(&high)
	mutex_unlock(&high)


void unlock_worker(void* arg):
	mutex_unlock(&high)


# Only the locking thread may unlock: another thread has no record.
void run_unlock_other():
	mutex_lock(&high)
	wthread* t = thread_spawn(unlock_worker, cast(void*, 0))
	if (cast(int, t) == 0): exit(3)
	thread_join(t)


void exit_worker(void* arg):
	mutex_lock(&high)


void run_exit():
	wthread* t = thread_spawn(exit_worker, cast(void*, 0))
	if (cast(int, t) == 0): exit(3)
	thread_join(t)


# cond_wait retakes its mutex, here above a held level 1: trapped before
# the wait, so the missing signal does not hide it.
void run_wait():
	mutex_lock(&high)
	take_low()
	cond_wait(&signal, &high)


# Unleveled mutexes in every order, alongside a held leveled one.
void run_unleveled():
	mutex_lock(&low)
	mutex_lock(&plain_a)
	mutex_lock(&plain_b)
	mutex_unlock(&plain_a)
	mutex_unlock(&plain_b)
	mutex_lock(&plain_b)
	mutex_lock(&plain_a)
	mutex_unlock(&plain_b)
	mutex_unlock(&plain_a)
	mutex_unlock(&low)
	println(c"unleveled locks are never checked")


task_mutex* task_low
task_mutex* task_high


void task_take_high():
	task_mutex_lock(task_high)


# The task parks between the two acquisitions: the record is the
# task's, not the thread's.
generator int task_order_body():
	task_mutex_lock(task_low)
	task_sleep_ms(1)
	task_take_high()
	print_error("not reached\n")


generator int task_holder_body():
	task_mutex_lock(task_low)
	task_sleep_ms(50)
	task_mutex_unlock(task_low)


generator int task_thief_body():
	task_sleep_ms(1)
	task_mutex_unlock(task_low)
	print_error("not reached\n")


generator int task_leaker_body():
	task_mutex_lock(task_high)
	task_sleep_ms(1)


void run_tasks(int which):
	task_low = task_mutex_new_level(1)
	task_high = task_mutex_new_level(2)
	task_scheduler* s = task_scheduler_new()
	if (which == 0): task_spawn(s, task_order_body())
	if (which == 1):
		task_spawn(s, task_holder_body())
		task_spawn(s, task_thief_body())
	if (which == 2): task_spawn(s, task_leaker_body())
	task_run(s)


void leaks_worker(void* arg):
	mutex_lock(&high)
	mutex_lock(&low)
	mutex_unlock(&low)
	mutex_unlock(&high)


generator int leaks_body():
	task_mutex_lock(task_high)
	task_sleep_ms(1)
	task_mutex_lock(task_low)
	task_mutex_unlock(task_low)
	task_mutex_unlock(task_high)


# Run under W_DEBUG_ALLOC=1: leveled locks on the main thread, on a
# worker and in a task, then the allocator's count of live blocks. A
# thread's record is its own mapping and a task's is freed with the
# task, so creating and using leveled locks leaves nothing on the heap
# (programs that assert a clean leak report keep passing once the
# executor and the task runtime carry levels).
int run_leaks():
	mutex_lock(&high)
	mutex_lock(&low)
	mutex_unlock(&low)
	mutex_unlock(&high)
	wthread* t = thread_spawn(leaks_worker, cast(void*, 0))
	if (cast(int, t) == 0): exit(3)
	thread_join(t)
	task_low = task_mutex_new_level(1)
	task_high = task_mutex_new_level(2)
	task_scheduler* s = task_scheduler_new()
	task_spawn(s, leaks_body())
	task_run(s)
	task_scheduler_free(s)
	task_mutex_free(task_low)
	task_mutex_free(task_high)
	int leaked = debug_alloc_report_leaks()
	if (leaked == 0): println(c"leveled locks leave no heap block")
	return leaked


int main(int argc, char** argv):
	if (argc < 2): return 2
	char* mode = argv[1]
	mutex_init_level(&low, 1)
	mutex_init_level(&twin, 1)
	mutex_init_level(&high, 2)
	mutex_init_level(&top, 3)
	mutex_init(&plain_a)
	mutex_init(&plain_b)
	cond_init(&signal)
	if (strcmp(mode, c"unleveled") == 0):
		run_unleveled()
		return 0
	if (strcmp(mode, c"leaks") == 0): return run_leaks()
	if (strcmp(mode, c"order") == 0): run_order()
	if (strcmp(mode, c"same") == 0): run_same()
	if (strcmp(mode, c"relock") == 0): run_relock()
	if (strcmp(mode, c"try") == 0): run_try()
	if (strcmp(mode, c"unlock") == 0): run_unlock()
	if (strcmp(mode, c"unlock_other") == 0): run_unlock_other()
	if (strcmp(mode, c"exit") == 0): run_exit()
	if (strcmp(mode, c"wait") == 0): run_wait()
	if (strcmp(mode, c"task_order") == 0): run_tasks(0)
	if (strcmp(mode, c"task_unlock") == 0): run_tasks(1)
	if (strcmp(mode, c"task_exit") == 0): run_tasks(2)
	print_error("not reached\n")
	return 0
