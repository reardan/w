# W0413: safe: optional reference requires a presence check

## What it means

An `optref`, `optrefmut` or `optown` value is dereferenced (or converted to its
non-optional form) on a path where it may be absent. Zero is the absent value, and
the checker requires a test before every use.

## Example

flags: --safe

```w
optref int* find(ref int* p, int want):
	if (*p == want): return p
	return 0

int main():
	own int* p = new int
	optref int* r = find(p, 0)
	return *r
```

Reports: `error: safe: optional reference requires a presence check` (line 8)

## Fix

Test the named optional first, and leave or branch when it is absent. `if (!r)`,
`if (r)` and a comparison with zero are all recognized.

```w
optref int* find(ref int* p, int want):
	if (*p == want): return p
	return 0

int main():
	own int* p = new int
	optref int* r = find(p, 0)
	if (!r): return 1
	return *r
```

## Notes

The proof belongs to the named variable and is lost when the variable is reassigned,
at a loop back edge, or where two paths join with different answers. Test again
after any of those. A field that holds an optional has to be copied into a named
local before it is tested.
