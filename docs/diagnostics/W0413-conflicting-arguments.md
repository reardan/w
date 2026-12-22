# W0413: safe: conflicting call arguments

## What it means

One call passes the same storage in two ways that cannot hold together: an owner
moved twice, a value moved and borrowed, or a `refmut` alongside any other borrow of
the same thing.

## Example

flags: --safe

```w
void copy(refmut int* into, ref int* source):
	*into = *source

int main():
	own int* p = new int
	copy(p, p)
	return *p
```

Reports: `error: safe: conflicting call arguments` (line 6)

## Fix

Pass different storage for each conflicting parameter. When both arguments really are
the same object, read the value into a plain local first and pass that, or give the
function a form that takes the object once.

```w
void set(refmut int* into, int value):
	*into = value

int main():
	own int* p = new int
	int value = *p
	set(p, value)
	return *p
```

## Notes

Two `ref` arguments to the same storage are fine: shared borrows do not conflict
with each other.
