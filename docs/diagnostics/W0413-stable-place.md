# W0413: safe: reference requires a stable place

## What it means

A reference is initialized from something that has no storage of its own to borrow:
most often `new T` assigned to a `ref` or `refmut`, which would leave the allocation
with no owner to free it.

## Example

flags: --safe

```w
int main():
	ref int* r = new int
	return *r
```

Reports: `error: safe: reference requires a stable place` (line 2)

## Fix

Give the allocation an owner, then borrow from the owner if a reference is needed.

```w
int main():
	own int* p = new int
	ref int* r = p
	return *r
```
