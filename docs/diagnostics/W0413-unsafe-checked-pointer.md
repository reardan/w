# W0413: safe: unsafe blocks cannot manipulate checked pointers

## What it means

Code inside an `unsafe:` block reads, writes, moves or casts an `own`, `ref` or
`refmut` value. An unsafe block is for raw operations only; letting it touch checked
pointers would let it break the ownership rules the rest of the function relies on.

## Example

flags: --safe

```w
int main():
	own int* p = new int
	unsafe:
		*p = 3
	return *p
```

Reports: `error: safe: unsafe blocks cannot manipulate checked pointers` (line 4)

## Fix

Do the checked work outside the block. Copy scalars out of checked storage before the
block and back in after it, so only plain values cross the edge.

```w
int main():
	own int* p = new int
	int value = 0
	unsafe:
		value = 3
	*p = value
	return *p - 3
```

## Notes

This is also the usual sign that an `unsafe:` block is larger than it needs to be:
shrink it to the lines that touch raw memory or call a raw function.
