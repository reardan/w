# W0413: safe: returned reference must borrow from the function's borrowed parameter

## What it means

A function that returns `ref T*` or `refmut T*` returns something that does not come
from its borrowed parameter: the address of a local or of a by-value parameter, a
fresh allocation, or an owned parameter. All of those die when the function returns,
so the caller would hold a dangling reference.

## Example

flags: --safe

```w
ref int* pick(ref int* p, int n):
	return &n

int main():
	own int* p = new int
	ref int* r = pick(p, 3)
	return *r
```

Reports: `error: safe: returned reference must borrow from the function's borrowed parameter` (line 2)

## Fix

Return a reference derived from the borrowed parameter (the parameter itself, one of
its fields or elements, or the result of another reference-returning call on it). If
the function creates the value, return it by value or as an `own T*` instead of as a
reference.

```w
ref int* pick(ref int* p, int n):
	return p

int main():
	own int* p = new int
	ref int* r = pick(p, 3)
	return *r
```

## Notes

With named lifetimes (`ref[a] T*`), the returned reference must come from a parameter
that carries the result's label, or one that an `where a > b` clause says outlives it.
