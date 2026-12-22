# W0413: safe: casts require scalar operands

## What it means

A `cast` in checked code has a checked pointer as its operand or its result. Turning
an owner or a reference into an integer or a raw pointer (or back) would let the
address outlive the checks, so only scalar-to-scalar casts are allowed.

## Example

flags: --safe

```w
int main():
	own int* p = new int
	int address = cast(int, p)
	return address
```

Reports: `error: safe: casts require scalar operands` (line 3)

## Fix

Use the pointer as a pointer: dereference it, borrow it, or pass it on with its
qualifier. To compare identity or to key a table, keep an integer id next to the
value instead of using its address.

```w
int main():
	own int* p = new int
	*p = 5
	int value = *p
	return value - 5
```

## Notes

Audited modules such as `lib/safe_foreign.w` exist for the case where a checked value
must be handed to foreign code.
