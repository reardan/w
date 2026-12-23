/*
Task-aware synchronization (docs/projects/async.md): a mutex, a
counting semaphore and a one-shot/resettable event for tasks on one
scheduler. Waiting parks only the calling task, never the thread --
unlike lib/thread.w's futex mutex and condvar, which would stall every
task on the loop.

Every blocking call takes a timeout_ms (-1 waits forever) and follows
the runtime's error convention: 0 on success, task_err_timed_out(),
task_err_cancelled(), or the task's deadline. Waiters are served FIFO
and ownership is handed over directly, so a released lock cannot be
stolen by a task that was not waiting.

Lock levels (lib/lock_level.w, docs/projects/threads.md "Lock
levels"): task_mutex_new_level(level) gives a mutex a place in the lock
order. A task_mutex is held by a task, not a thread, and a task can
park while holding one, so the record of held levels lives in the task
(task.held_locks). A task may take a leveled mutex only while every
leveled task_mutex it already holds has a strictly higher level;
breaking that traps before the task would park, with both
acquisitions. A leveled mutex is unlocked by the task that holds it
(anything else traps), and a task whose body finishes while holding
one traps. task_mutex_try_lock records the hold without checking the
order, since it never waits. Code outside any task has no record: a
leveled mutex it takes and releases itself is not checked. Semaphores
and events have no holder and no levels. Levels of task_mutexes and of
lib/thread.w mutexes are two separate orders.
*/
import lib.lib
import lib.task
import lib.lock_level
import lib.thread_trace


/* Mutex. */

struct task_mutex:
	int locked
	task_wait_queue waiters
	int level          # place in the lock order, 0 = unleveled
	task* owner        # leveled only: the task whose record holds it, 0 outside tasks


task_mutex* task_mutex_new():
	task_mutex* m = new task_mutex()
	m.locked = 0
	task_wait_queue_init(&m.waiters)
	m.level = 0
	m.owner = 0
	return m


# A mutex with a place in the lock order: a task takes its leveled
# mutexes from the highest level to the lowest. level <= 0 is unleveled.
task_mutex* task_mutex_new_level(int level):
	task_mutex* m = task_mutex_new()
	if (level > 0):
		lock_level_prepare()
		m.level = level
	return m


void task_mutex_free(task_mutex* m):
	free(cast(void*, m))


# The running task now holds the leveled mutex m: record it in the
# task, with the caller's frames. Outside a task there is no record.
void task_mutex_level_hold(task_mutex* m):
	task* t = task_active_get()
	m.owner = t
	if (cast(int, t) != 0): lock_level_push(&t.held_locks, cast(void*, m), m.level, 0)


# The leveled mutex m is being unlocked. Its holder must be the caller:
# the same task, or code outside any task for a hold taken there.
void task_mutex_level_drop(task_mutex* m):
	task* t = task_active_get()
	task* owner = m.owner
	m.owner = 0
	if ((cast(int, t) == 0) && (cast(int, owner) == 0)): return
	# Any other caller has no record of m, so the release traps.
	wlock_set* set = 0
	if ((cast(int, t) != 0) && (t == owner)): set = t.held_locks
	lock_level_release(set, cast(void*, m), m.level, 1)


# Tracing (lib/thread_trace.w): the running task, or code outside any
# task (id 0), now holds m.
void task_mutex_trace_locked(task_mutex* m):
	task* t = task_active_get()
	int id = 0
	if (cast(int, t) != 0): id = t.id
	thread_trace_task_locked(id, cast(int, m))


void task_mutex_trace_unlock(task_mutex* m):
	task* t = task_active_get()
	int id = 0
	if (cast(int, t) != 0): id = t.id
	thread_trace_task_note(thread_trace_task_unlock, id, cast(int, m), 0)


# 1 when the lock was free and is now held, 0 otherwise. Never parks.
# A leveled mutex is recorded but its order is not checked: a try-lock
# cannot wait, so it cannot deadlock.
@must_use("the lock is held only when this returns 1")
int task_mutex_try_lock(task_mutex* m):
	if (m.locked): return 0
	m.locked = 1
	if (m.level != 0): task_mutex_level_hold(m)
	if (thread_trace_off == 0): task_mutex_trace_locked(m)
	return 1


int task_mutex_lock_timeout(task_mutex* m, int timeout_ms):
	# Leveled: the order is checked before the free test, so the wrong
	# order traps whether or not this call would have parked.
	if ((m.level != 0) && task_in_task()): lock_level_check(task_active_get().held_locks, m.level)
	if (m.locked == 0):
		m.locked = 1
		if (m.level != 0): task_mutex_level_hold(m)
		if (thread_trace_off == 0): task_mutex_trace_locked(m)
		return 0
	task* t = task_current()
	int err = task_park_check(t)
	if (err < 0):
		return err
	task_waiter w
	task_waiter_init(&w, t)
	if (thread_trace_off == 0): thread_trace_park_hint(thread_trace_park_mutex, cast(int, m))
	int r = task_park_on(&m.waiters, &w, timeout_ms)
	if (w.status == task_waiter_completed):
		# Handed over by the unlocking task: this task holds it now.
		if (m.level != 0): task_mutex_level_hold(m)
		if (thread_trace_off == 0): task_mutex_trace_locked(m)
		return 0
	return r


int task_mutex_lock(task_mutex* m):
	return task_mutex_lock_timeout(m, -1)


# Hand the lock to the longest waiter, or free it.
void task_mutex_unlock(task_mutex* m):
	if (m.level != 0): task_mutex_level_drop(m)
	if (thread_trace_off == 0): task_mutex_trace_unlock(m)
	task_waiter* w = task_wait_queue_first(&m.waiters)
	if (cast(int, w) != 0):
		task_waiter_fire(w, task_waiter_completed, 0)
		return
	m.locked = 0


/* Counting semaphore. */

struct task_semaphore:
	int permits
	task_wait_queue waiters


task_semaphore* task_semaphore_new(int permits):
	task_semaphore* sem = new task_semaphore()
	sem.permits = permits
	task_wait_queue_init(&sem.waiters)
	return sem


void task_semaphore_free(task_semaphore* sem):
	free(cast(void*, sem))


@must_use("a permit is held only when this returns 1")
int task_semaphore_try_acquire(task_semaphore* sem):
	if (sem.permits > 0):
		sem.permits = sem.permits - 1
		return 1
	return 0


int task_semaphore_acquire_timeout(task_semaphore* sem, int timeout_ms):
	if (task_wait_queue_empty(&sem.waiters) && (sem.permits > 0)):
		sem.permits = sem.permits - 1
		return 0
	task* t = task_current()
	int err = task_park_check(t)
	if (err < 0):
		return err
	task_waiter w
	task_waiter_init(&w, t)
	int r = task_park_on(&sem.waiters, &w, timeout_ms)
	if (w.status == task_waiter_completed): return 0
	return r


int task_semaphore_acquire(task_semaphore* sem):
	return task_semaphore_acquire_timeout(sem, -1)


# Return one permit: straight to the longest waiter when there is one.
void task_semaphore_release(task_semaphore* sem):
	task_waiter* w = task_wait_queue_first(&sem.waiters)
	if (cast(int, w) != 0):
		task_waiter_fire(w, task_waiter_completed, 0)
		return
	sem.permits = sem.permits + 1


/* Event: a flag tasks can wait for. */

struct task_event:
	int set
	task_wait_queue waiters


task_event* task_event_new():
	task_event* e = new task_event()
	e.set = 0
	task_wait_queue_init(&e.waiters)
	return e


void task_event_free(task_event* e):
	free(cast(void*, e))


# Set the flag and wake every waiter. Stays set until task_event_clear.
void task_event_set(task_event* e):
	e.set = 1
	task_wait_queue_fire_all(&e.waiters, task_waiter_completed, 0)


void task_event_clear(task_event* e):
	e.set = 0


int task_event_is_set(task_event* e):
	return e.set


# Wait until the flag is set. Returns 0 or an error.
int task_event_wait_timeout(task_event* e, int timeout_ms):
	if (e.set): return 0
	task* t = task_current()
	int err = task_park_check(t)
	if (err < 0):
		return err
	task_waiter w
	task_waiter_init(&w, t)
	int r = task_park_on(&e.waiters, &w, timeout_ms)
	if (w.status == task_waiter_completed): return 0
	return r


int task_event_wait(task_event* e):
	return task_event_wait_timeout(e, -1)
