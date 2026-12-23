# W0413: safe: 'result' in an 'ensures' clause must be a plain value, not an owner or a reference

## What it means

An `ensures` clause runs after the `return` has captured its value. When that value is
an owner or a checked reference it already belongs to the caller, and the checker
does not track a second name for it. Under `--safe`, `result` may therefore only be a
plain value: a scalar, or a record made of scalars.

## Example

flags: --safe

```w
own int* make(int v):
	ensures *result == v
	own int* cell = new int
	*cell = v
	return cell


int main():
	own int* cell = make(5)
	return *cell - 5
```

Reports: `error: safe: 'result' in an 'ensures' clause must be a plain value, not an owner or a reference` (line 2)

## Fix

State the property over a plain value: return the scalar from a helper that has the
`ensures`, or check the owner's contents before the `return`.

```w
int checked(int v):
	ensures result == v
	return v


own int* make(int v):
	own int* cell = new int
	*cell = checked(v)
	return cell


int main():
	own int* cell = make(5)
	return *cell - 5
```
