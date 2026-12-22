# W0413: safe: references cannot be reassigned

## What it means

A `ref` or `refmut` variable is assigned a second time. A non-optional reference is
bound once, at its declaration, and stands for that one borrow until its last use.

## Example

flags: --safe

```w
int main():
	int a = 1
	int b = 2
	ref int* r = &a
	r = &b
	return *r
```

Reports: `error: safe: references cannot be reassigned` (line 5)

## Fix

Declare a new reference for the second target. In a loop that walks from one item to
the next, declare the reference inside the loop body so each iteration gets its own,
or use an `optref`, which can be replaced.

```w
int main():
	int a = 1
	int b = 2
	ref int* first = &a
	ref int* second = &b
	return *first + *second - 3
```
