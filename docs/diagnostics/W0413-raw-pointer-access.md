# W0413: safe: raw pointer access requires an unsafe interface

## What it means

Checked code dereferences or indexes a raw pointer value (`T*` with no qualifier, for
example the result of a `cast` or of a legacy function). The checker knows nothing
about where a raw pointer points or who frees it, so it does not let checked code
read or write through one.

## Example

flags: --safe

```w
import lib.lib

int main():
	return *cast(int*, malloc(8))
```

Reports: `error: safe: raw pointer access requires an unsafe interface` (line 4)

## Fix

Prefer checked storage: `own T*` from `new T`, a fixed array with a `ref T[]` view, or
one of the audited containers (`lib/safe_vector.w`, `lib/safe_buffer.w`).

When the raw access is the point (memory-mapped data, a foreign library), put only
that access inside an `unsafe:` block and carry plain scalars across its edge. The
block is then responsible for the pointer being valid and for freeing it.

```w
import lib.lib

int main():
	int value = 0
	unsafe:
		int* raw = cast(int*, malloc(8))
		*raw = 3
		value = *raw
		free(raw)
	return value - 3
```

## Notes

Declaring a raw pointer local or parameter in checked code is rejected earlier, as
`W0413-unsupported-type`; declare it inside the `unsafe:` block.
