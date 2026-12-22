# W0413: safe: cannot make a mutable borrow from a shared reference

## What it means

A `refmut` is created from a `ref`. A shared reference promises that other readers
may exist, so it cannot be upgraded to exclusive access.

## Example

flags: --safe

```w
int main():
	own int* p = new int
	ref int* r = p
	refmut int* w = r
	*w = 1
	return 0
```

Reports: `error: safe: cannot make a mutable borrow from a shared reference` (line 4)

## Fix

Take the `refmut` from the owner (or from another `refmut`), and make sure no shared
borrow of the same storage is still in use. In a function signature, this means the
parameter must be `refmut T*`, and every caller up the chain must hold exclusive
access too.

```w
int main():
	own int* p = new int
	refmut int* w = p
	*w = 1
	return *p - 1
```
