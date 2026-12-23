# W0413: safe: references require initialization

## What it means

A `ref` or `refmut` variable is declared without a value. A reference always refers
to something and cannot be rebound later, so the declaration is the only place to
say what it borrows.

## Example

flags: --safe

```w
int main():
	ref int* r
	return 0
```

Reports: `error: safe: references require initialization` (line 2)

## Fix

Give it the storage it borrows, at the declaration: an owner, another reference, or
the address of a local. For a reference that may be absent, use `optref T* r = 0`.

```w
int main():
	int value = 0
	ref int* r = &value
	return *r
```
