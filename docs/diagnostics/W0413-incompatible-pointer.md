# W0413: safe: incompatible checked pointer types

## What it means

A checked pointer is initialized from something of the wrong kind. The common cases:
an `own T*` from an address (`&x`) or from zero, an owner from a reference, and a
pointer of one pointee type from another. An owner must come from `new` or from
another owner, and a plain `own` is never null.

## Example

flags: --safe

```w
int main():
	int x = 3
	own int* p = &x
	return *p
```

Reports: `error: safe: incompatible checked pointer types` (line 3)

## Fix

Match the qualifier to what the value is. The address of a local is a borrow, so the
variable is a `ref T*` or `refmut T*`. For an owner that may be absent, use
`optown T*`, which accepts zero.

```w
int main():
	int x = 3
	ref int* p = &x
	return *p - 3
```
