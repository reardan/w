# W0413: safe: checked pointer indexing is not supported; use a bounds-checked array

## What it means

A checked pointer (`own T*`, `ref T*`, `refmut T*`) is indexed like an array. A
checked pointer refers to exactly one `T`; it carries no length, so `p[i]` could not
be bounds-checked.

## Example

flags: --safe

```w
int main():
	own int* p = new int
	return p[0]
```

Reports: `error: safe: checked pointer indexing is not supported; use a bounds-checked array` (line 3)

## Fix

For the one value, dereference: `*p`. For several values, use storage that knows its
length: a fixed array (`int[4] values`) viewed through `ref int[]` or `refmut int[]`,
or a growable `WBuffer[T]` from `lib/safe_vector.w`. Indexing those is checked at run
time.

```w
int main():
	int[4] values
	values[0] = 7
	ref int[] view = values
	return view[0] - 7
```
