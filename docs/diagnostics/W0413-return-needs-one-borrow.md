# W0413: safe: returning references requires exactly one borrowed parameter

## What it means

A function returns an unlabelled `ref T*` or `refmut T*`. The compiler has to know
which argument the result borrows from, and the rule without labels is: the one
borrowed parameter (`ref`, `refmut` or a slice). This function has none, or more than
one.

## Example

flags: --safe

```w
ref int* first(ref int* a, ref int* b):
	return a

int main():
	return 0
```

Reports: `error: safe: returning references requires exactly one borrowed parameter` (line 1)

## Fix

Name the relationship. Put the same lifetime label on the result and on every
parameter it may borrow from; parameters with other labels (or none) do not
contribute. The caller then keeps exactly the labelled arguments borrowed while the
result is in use.

```w
ref[a] int* first(ref[a] int* left, ref[b] int* right):
	return left

int main():
	own int* x = new int
	own int* y = new int
	ref int* r = first(x, y)
	return *r
```

## Notes

A function with no borrowed parameter at all cannot return a reference: return the
value itself, or an `own T*`.
