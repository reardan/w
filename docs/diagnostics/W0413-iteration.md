# W0413: safe: iteration requires a checked shared slice or owned storage

## What it means

A `for ... in` loop in checked code iterates something the checker cannot lend
elements from, such as a legacy `list`, `map` or `set`. Checked loops run over
`range(...)`, a `ref T[]` or `refmut T[]` slice, or one of the audited containers.

## Example

flags: --safe

```w
int main():
	list[int] values = new list[int]
	for v in values:
		return v
	return 0
```

Reports: `error: safe: iteration requires a checked shared slice or owned storage` (line 3)

## Fix

Store the elements in checked storage. For a growable sequence use `WBuffer[T]` from
`lib/safe_vector.w` and loop over `buffer_view[T](values)`; for a fixed number of
elements use an array and a `ref T[]` view of it.

```w
import lib.safe_vector

int main():
	own WBuffer[int]* values = buffer_new[int]()
	buffer_push[int](values, 3)
	int total = 0
	for item in buffer_view[int](values):
		total = total + item
	return total - 3
```

## Notes

The container stays borrowed for the whole loop, so pushing to it or freeing it
inside the body is a borrow conflict. Collect changes in a second buffer and apply
them after the loop.
