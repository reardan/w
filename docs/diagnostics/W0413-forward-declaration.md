# W0413: safe: forward declaration disagrees with its definition

## What it means

A prototype and the function's definition give different ownership contracts: a
parameter is `ref` in one and `own` in the other, or the return qualifiers differ.
Callers compiled against the prototype would handle ownership one way while the body
handles it the other way, so the allocation would be freed twice or never.

## Example

flags: --safe

```w
int later(ref int* p);

int main():
	own int* p = new int
	int n = later(p)
	return *p + n

int later(own int* p):
	return *p
```

Reports: `error: safe: forward declaration disagrees with its definition` (line 8)

## Fix

Make the two signatures agree, qualifier for qualifier. Decide from the body: if the
function only reads the value it should borrow (`ref`), and the prototype was right.

```w
int later(ref int* p);

int main():
	own int* p = new int
	int n = later(p)
	return *p + n

int later(ref int* p):
	return *p
```

## Notes

Lifetime labels may be spelled differently in the two places as long as they relate
the same parameters and result. The JSON record's `related` note points at the other
declaration.
