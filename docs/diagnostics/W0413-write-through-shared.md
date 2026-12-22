# W0413: safe: write through a shared reference

## What it means

An element is assigned through a shared view. `ref T[]` and `ref T*` are read-only:
any number of them may exist at once, so none of them may write.

## Example

flags: --safe

```w
int main():
	int[2] values
	ref int[] view = values
	view[0] = 9
	return 0
```

Reports: `error: safe: write through a shared reference` (line 4)

## Fix

Ask for exclusive access: declare the view as `refmut T[]` (or the pointer as
`refmut T*`). While it is live, nothing else may touch the storage. Or write through
the owner or the array itself.

```w
int main():
	int[2] values
	refmut int[] view = values
	view[0] = 9
	return view[0] - 9
```

## Notes

The same mistake through a `ref T*` pointer (`*p = 0`) is reported by the ordinary
type checker as W0106, "assignment to const", with or without `--safe`.
