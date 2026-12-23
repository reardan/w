# W0413: safe: dereference requires a named checked pointer

## What it means

`*` is applied directly to the result of a call (or another unnamed value). The
checker tracks ownership and borrows by variable, and a temporary has no name to
track: for an owner there would be nothing to free it, for a reference nothing to
keep its source borrowed.

## Example

flags: --safe

```w
own int* make():
	own int* p = new int
	return p

int main():
	return *make()
```

Reports: `error: safe: dereference requires a named checked pointer` (line 6)

## Fix

Bind the result to a local first, then use the local.

```w
own int* make():
	own int* p = new int
	return p

int main():
	own int* made = make()
	return *made
```

## Notes

The same rule applies to slices: bind a view such as `s[1:3]` to a `ref T[]` local
before indexing it or reading its length.
