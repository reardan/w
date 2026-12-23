# W0413: safe: reference requires a borrowed return contract

## What it means

A reference is taken from a temporary owner: an `own` value returned by a call is
passed straight to a `ref` or `refmut` parameter whose result is then kept. The
temporary would be freed at the end of the statement while the reference lives on.

## Example

flags: --safe

```w
ref int* view(ref int* p):
	return p

own int* make():
	own int* p = new int
	return p

int main():
	ref int* r = view(make())
	return *r
```

Reports: `error: safe: reference requires a borrowed return contract` (line 9)

## Fix

Give the owner a name, so it lives to the end of the block, and borrow from the name.

```w
ref int* view(ref int* p):
	return p

own int* make():
	own int* p = new int
	return p

int main():
	own int* made = make()
	ref int* r = view(made)
	return *r
```
