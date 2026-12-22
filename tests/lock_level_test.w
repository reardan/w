# wbuild: x64
/*
Lock levels, the cases that must run clean (lib/lock_level.w,
docs/projects/threads.md "Lock levels"): locks taken from the highest
level to the lowest, re-locking, releasing in any order, unleveled
mutexes, try-locks, cond_wait, records that are per thread and per
task, and a task_mutex handed from one task to the next. Each test
would die with a lock-level report, not an assertion, if the record
went wrong; the reports themselves are asserted by
tests/lock_level_fixture.w (lock_level_trap_test).
*/
import lib.testing
import lib.thread
import lib.task
import lib.task_sync


wmutex level_one
wmutex level_two
wmutex level_three
wmutex unleveled_a
wmutex unleveled_b


void levels_init():
	mutex_init_level(&level_one, 1)
	mutex_init_level(&level_two, 2)
	mutex_init_level(&level_three, 3)
	mutex_init(&unleveled_a)
	mutex_init(&unleveled_b)


# The calling thread's record: how many leveled mutexes it holds.
int held_count():
	if (cast(int, thread_held_locks) == 0): return 0
	return thread_held_locks.count


void test_high_to_low_runs_clean():
	levels_init()
	mutex_lock(&level_three)
	mutex_lock(&level_two)
	mutex_lock(&level_one)
	assert_equal(3, held_count())
	mutex_unlock(&level_one)
	mutex_unlock(&level_two)
	mutex_unlock(&level_three)
	assert_equal(0, held_count())


void test_relock_after_unlock():
	levels_init()
	for i in range(100):
		mutex_lock(&level_two)
		mutex_lock(&level_one)
		mutex_unlock(&level_one)
		mutex_unlock(&level_two)
	# The lower one alone, then the higher one alone: no order between
	# locks that are not held together.
	mutex_lock(&level_one)
	mutex_unlock(&level_one)
	mutex_lock(&level_two)
	mutex_unlock(&level_two)
	assert_equal(0, held_count())


void test_release_in_any_order():
	levels_init()
	mutex_lock(&level_three)
	mutex_lock(&level_two)
	mutex_lock(&level_one)
	# Outer first: the record drops the entry from the middle.
	mutex_unlock(&level_three)
	assert_equal(2, held_count())
	mutex_unlock(&level_two)
	assert_equal(1, held_count())
	mutex_unlock(&level_one)
	assert_equal(0, held_count())
	mutex_lock(&level_three)
	mutex_lock(&level_one)
	mutex_unlock(&level_three)
	mutex_unlock(&level_one)
	assert_equal(0, held_count())


void test_unleveled_is_never_checked():
	levels_init()
	assert_equal(0, unleveled_a.level)
	mutex_lock(&level_one)
	mutex_lock(&unleveled_a)
	mutex_lock(&unleveled_b)
	# Not recorded: only the leveled one counts.
	assert_equal(1, held_count())
	mutex_unlock(&unleveled_a)
	mutex_unlock(&unleveled_b)
	mutex_lock(&unleveled_b)
	mutex_lock(&unleveled_a)
	mutex_unlock(&unleveled_b)
	mutex_unlock(&unleveled_a)
	mutex_unlock(&level_one)
	# A level of zero or below is unleveled too.
	wmutex zero
	mutex_init_level(&zero, 0)
	assert_equal(0, zero.level)
	mutex_init_level(&zero, -5)
	assert_equal(0, zero.level)
	assert_equal(1, mutex_try_lock(&zero))
	assert_equal(0, mutex_try_lock(&zero))
	mutex_unlock(&zero)
	assert_equal(0, held_count())


void test_try_lock_records_without_checking():
	levels_init()
	mutex_lock(&level_one)
	# Out of order, but a try-lock cannot wait.
	assert_equal(1, mutex_try_lock(&level_three))
	assert_equal(2, held_count())
	# Held: refused, and nothing recorded for the refusal.
	assert_equal(0, mutex_try_lock(&level_three))
	assert_equal(2, held_count())
	mutex_unlock(&level_three)
	mutex_unlock(&level_one)
	assert_equal(0, held_count())
	assert_equal(1, mutex_try_lock(&level_two))
	mutex_lock(&level_one)
	mutex_unlock(&level_one)
	mutex_unlock(&level_two)
	assert_equal(0, held_count())


# More held locks than the record's first allocation holds.
void test_record_grows():
	wmutex* many = cast(wmutex*, malloc(12 * sizeof(wmutex)))
	for i in range(12): mutex_init_level(&many[i], 100 - i)
	for i in range(12): mutex_lock(&many[i])
	assert_equal(12, held_count())
	for i in range(12): mutex_unlock(&many[11 - i])
	assert_equal(0, held_count())
	free(cast(void*, many))


int nested_counter
int nested_bad


void nested_worker(void* arg):
	int rounds = cast(int, arg)
	for i in range(rounds):
		mutex_lock(&level_three)
		mutex_lock(&level_two)
		if (held_count() != 2): nested_bad = nested_bad + 1
		nested_counter = nested_counter + 1
		mutex_unlock(&level_two)
		mutex_unlock(&level_three)
	if (held_count() != 0): nested_bad = nested_bad + 1


# Each thread has its own record: the main thread holds level 1 the
# whole time, which would forbid levels 3 and 2 if the workers saw it.
void test_records_are_per_thread():
	levels_init()
	nested_counter = 0
	nested_bad = 0
	mutex_lock(&level_one)
	wthread*[4] threads
	for i in range(4):
		threads[i] = thread_spawn(nested_worker, cast(void*, 5000))
		asserts(c"thread_spawn failed", cast(int, threads[i]) != 0)
	for i in range(4): assert_equal(0, thread_join(threads[i]))
	assert_equal(20000, nested_counter)
	assert_equal(0, nested_bad)
	assert_equal(1, held_count())
	mutex_unlock(&level_one)
	assert_equal(0, held_count())


wcond wait_cond
int wait_flag
int wait_waiting
int wait_seen


# Waits on level 2 while holding level 3 (above it, so allowed), then
# takes level 1 under the retaken mutex: cond_wait must leave the
# record as it found it.
void wait_worker(void* arg):
	mutex_lock(&level_three)
	mutex_lock(&level_two)
	atomic_store(&wait_waiting, 1)
	while (wait_flag == 0): cond_wait(&wait_cond, &level_two)
	wait_seen = held_count()
	mutex_lock(&level_one)
	mutex_unlock(&level_one)
	mutex_unlock(&level_two)
	mutex_unlock(&level_three)


void test_cond_wait_keeps_the_record():
	levels_init()
	cond_init(&wait_cond)
	wait_flag = 0
	wait_waiting = 0
	wait_seen = 0
	wthread* t = thread_spawn(wait_worker, cast(void*, 0))
	asserts(c"thread_spawn failed", cast(int, t) != 0)
	while (atomic_load(&wait_waiting) == 0): th_yield()
	mutex_lock(&level_two)
	wait_flag = 1
	cond_signal(&wait_cond)
	mutex_unlock(&level_two)
	assert_equal(0, thread_join(t))
	assert_equal(2, wait_seen)
	assert_equal(0, held_count())


void pool_chunk(int start, int end, void* arg):
	for i in range(start, end):
		mutex_lock(&level_two)
		mutex_lock(&level_one)
		nested_counter = nested_counter + 1
		mutex_unlock(&level_one)
		mutex_unlock(&level_two)


# Pool workers outlive the call and keep their record between jobs.
void test_pool_workers_take_leveled_locks():
	levels_init()
	nested_counter = 0
	for round in range(3): parallel_for(0, 4000, 4, pool_chunk, cast(void*, 0))
	assert_equal(12000, nested_counter)
	thread_pool_shutdown()
	assert_equal(0, held_count())


/* task_mutex: the record belongs to the task. */

task_mutex* task_high
task_mutex* task_low
int task_inside
int task_max_inside
int task_total


int task_held_count():
	wlock_set* set = task_current().held_locks
	if (cast(int, set) == 0): return 0
	return set.count


generator int ordered_task(int rounds):
	for i in range(rounds):
		assert_equal(0, task_mutex_lock(task_high))
		task_yield_now()
		assert_equal(0, task_mutex_lock(task_low))
		assert_equal(2, task_held_count())
		task_inside = task_inside + 1
		if (task_inside > task_max_inside): task_max_inside = task_inside
		task_yield_now()
		task_total = task_total + 1
		task_inside = task_inside - 1
		task_mutex_unlock(task_low)
		task_mutex_unlock(task_high)
		assert_equal(0, task_held_count())


# Five tasks contend, so most acquisitions are handovers from the
# unlocking task: the waiter records the lock when it resumes, while
# other tasks on the same thread hold nothing.
void test_tasks_in_order_with_handover():
	task_scheduler* s = task_scheduler_new()
	task_high = task_mutex_new_level(2)
	task_low = task_mutex_new_level(1)
	task_inside = 0
	task_max_inside = 0
	task_total = 0
	for i in range(5): task_spawn(s, ordered_task(20))
	assert_equal(0, task_run(s))
	assert_equal(100, task_total)
	assert_equal(1, task_max_inside)
	assert_equal(0, task_high.locked)
	assert_equal(0, cast(int, task_high.owner))
	assert_equal(0, cast(int, task_low.owner))
	task_mutex_free(task_high)
	task_mutex_free(task_low)
	task_scheduler_free(s)


generator int slow_holder():
	assert_equal(0, task_mutex_lock(task_high))
	task_sleep_ms(40)
	task_mutex_unlock(task_high)


# A wait that times out acquired nothing: the task goes on to take a
# lower lock and finishes holding none.
generator int impatient_task():
	assert_equal(task_err_timed_out(), task_mutex_lock_timeout(task_high, 5))
	assert_equal(0, task_held_count())
	assert_equal(0, task_mutex_lock(task_low))
	assert_equal(1, task_held_count())
	task_mutex_unlock(task_low)


void test_task_timeout_records_nothing():
	task_scheduler* s = task_scheduler_new()
	task_high = task_mutex_new_level(2)
	task_low = task_mutex_new_level(1)
	task_spawn(s, slow_holder())
	task_spawn(s, impatient_task())
	assert_equal(0, task_run(s))
	assert_equal(0, task_high.locked)
	task_mutex_free(task_high)
	task_mutex_free(task_low)
	task_scheduler_free(s)


generator int trying_task():
	assert_equal(0, task_mutex_lock(task_low))
	# Out of order, but it cannot park.
	assert_equal(1, task_mutex_try_lock(task_high))
	assert_equal(0, task_mutex_try_lock(task_high))
	assert_equal(2, task_held_count())
	task_sleep_ms(1)
	task_mutex_unlock(task_low)
	task_mutex_unlock(task_high)
	assert_equal(0, task_held_count())


void test_task_try_lock_and_untracked_use():
	task_scheduler* s = task_scheduler_new()
	task_high = task_mutex_new_level(2)
	task_low = task_mutex_new_level(1)
	assert_equal(2, task_high.level)
	task_mutex* zero = task_mutex_new_level(0)
	assert_equal(0, zero.level)
	task_mutex_free(zero)
	task_spawn(s, trying_task())
	assert_equal(0, task_run(s))
	# Outside any task there is no record: a hold taken and released
	# here is not checked, in either order.
	assert_equal(1, task_mutex_try_lock(task_low))
	assert_equal(0, task_mutex_lock(task_high))
	task_mutex_unlock(task_low)
	task_mutex_unlock(task_high)
	assert_equal(0, task_low.locked)
	task_mutex_free(task_high)
	task_mutex_free(task_low)
	task_scheduler_free(s)


generator int parked_holder():
	assert_equal(0, task_mutex_lock(task_high))
	task_sleep_ms(10000)


# A scheduler freed with a task still parked holding a leveled mutex:
# the task is abandoned, its record freed without a report.
void test_abandoned_task_is_not_reported():
	task_scheduler* s = task_scheduler_new()
	task_high = task_mutex_new_level(2)
	task_spawn(s, parked_holder())
	task_run_once(s, 0)
	assert_equal(1, task_high.locked)
	task_scheduler_free(s)
	task_mutex_free(task_high)
