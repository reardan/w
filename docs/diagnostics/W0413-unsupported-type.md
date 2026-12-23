# W0413: safe: unsupported type or reference-bearing aggregate

## What it means

A declaration in checked code uses a type the checker cannot track: a raw pointer
(`int*`, `char*`), a legacy container (`list`, `map`, `set`, `string`), a union, or a
struct that contains one of those. Checked code may only hold scalars, fixed arrays
of scalars, checked pointers and slices, and the struct forms `docs/projects/
safe_mode.md` lists.

## Example

flags: --safe

```w
import lib.lib

int main():
	int* raw = cast(int*, malloc(8))
	*raw = 3
	return *raw
```

Reports: `error: safe: unsupported type or reference-bearing aggregate` (line 4)

## Fix

Replace the type with its checked counterpart:

- `T*` from `malloc` becomes `own T*` from `new T` (freed automatically);
- a pointer parameter becomes `ref T*` (read) or `refmut T*` (write);
- `T[]` and pointer-plus-length pairs become `ref T[]` or `refmut T[]`;
- `list[T]` becomes `own WBuffer[T]*` from `lib/safe_vector.w`.

If the raw type has to stay, declare and use it inside an `unsafe:` block.

```w
int main():
	own int* value = new int
	*value = 3
	return *value - 3
```

## Notes

The record points at the declaration. A `c"..."` literal is a raw `char*`, so code
that uses one goes inside `unsafe:` as well.
