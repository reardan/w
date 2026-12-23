# W0413: safe: conflicting access while a borrow is live

## What it means

Storage is written, moved, replaced or destroyed while a reference to it is still
going to be used. A `ref` allows other readers but no writer; a `refmut` allows
nothing else at all. A borrow lasts from its creation to its last use, not to the end
of the block.

## Example

flags: --safe

```w
int main():
	own int* p = new int
	ref int* r = p
	*p = 4
	return *r
```

Reports: `error: safe: conflicting access while a borrow is live` (line 4)

## Fix

Order the statements so the borrow's last use comes before the conflicting access, or
create the borrow after it. If the borrow only exists to read one value, copy that
value into a plain local and drop the reference.

```w
int main():
	own int* p = new int
	*p = 4
	ref int* r = p
	return *r - 4
```

## Notes

- The JSON record's `related` note points at the statement that created the borrow.
- A field or element borrow usually covers the whole struct or array: the checker
does not prove that two indices differ. Separate `own` children of one record are the
exception.
- The result of a function that returns a reference keeps its argument borrowed until
the result's last use.
