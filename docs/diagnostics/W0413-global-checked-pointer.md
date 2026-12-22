# W0413: safe: checked pointers require local storage or a function contract

## What it means

A checked pointer type (`own`, `ref`, `refmut` and the optional forms) appears where
the checker cannot follow it: in a global variable. Ownership and borrows are tracked
per function, through locals, parameters, return values and struct fields.

## Example

flags: --safe

```w
own int* shared = 0

int main():
	return 0
```

Reports: `error: safe: checked pointers require local storage or a function contract` (line 1)

## Fix

Create the owner in a function and pass it to whoever needs it, by `ref`/`refmut` for
a loan or by `own` to hand it over. To keep several allocations together, put them in
an owned struct (`own Record*` with `own` fields).

```w
int value_of(ref int* shared):
	return *shared

int main():
	own int* shared = new int
	return value_of(shared)
```

## Notes

This applies with or without `--safe`: a declaration that uses a checked type is
always analyzed.
