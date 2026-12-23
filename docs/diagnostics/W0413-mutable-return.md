# W0413: safe: mutable reference return requires a mutable borrowed parameter

## What it means

A function returns `refmut T*` but the parameter it borrows from is a shared `ref`.
The result would give write access that the function was never given.

## Example

flags: --safe

```w
refmut int* writable(ref int* p):
	return p

int main():
	return 0
```

Reports: `error: safe: mutable reference return requires a mutable borrowed parameter` (line 1)

## Fix

Take the parameter as `refmut T*`, or return `ref T*` if callers only read the
result.

```w
refmut int* writable(refmut int* p):
	return p

int main():
	own int* p = new int
	refmut int* w = writable(p)
	*w = 2
	return *p - 2
```
