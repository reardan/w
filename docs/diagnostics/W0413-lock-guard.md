# W0413: safe: lock guard outlives the mutex it borrows

## What it means

A `WSafeGuard[T]` (the result of `safe_mutex_lock` or `safe_mutex_try_lock`) is
stored in a variable that is destroyed after the mutex it locks. Owners are destroyed
in reverse order of declaration, so a guard declared before its mutex would unlock a
mutex that is already gone.

## Example

flags: --safe

```w
import lib.safe_thread

own int* boxed(int value):
	own int* item = new int
	*item = value
	return item

int main():
	optown[a] WSafeGuard[int]* g = 0
	own WSafeMutex[int]* m = safe_mutex_new(boxed(5))
	g = safe_mutex_try_lock(m)
	return 0
```

Reports: `error: safe: lock guard outlives the mutex it borrows` (line 12)

## Fix

Declare the guard after the mutex, in the same or an inner block. In practice:
declare the guard on the line that takes the lock.

```w
import lib.safe_thread

own int* boxed(int value):
	own int* item = new int
	*item = value
	return item

int main():
	own WSafeMutex[int]* m = safe_mutex_new(boxed(5))
	optown[a] WSafeGuard[int]* g = safe_mutex_try_lock(m)
	return 0
```

## Notes

`safe_guard_unlock(guard)` releases early. The guard's type names the mutex's
lifetime (`own[a] WSafeGuard[T]*`); without the label the declaration is rejected
with "a lock guard owner must name its mutex lifetime".
