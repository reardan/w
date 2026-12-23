# W0413: safe: a contract clause is read-only: it cannot move, write or mutably borrow

## What it means

Under `--safe` a `requires` or `ensures` clause may only read. This one passes an
owner to an `own` parameter (a move), assigns, or lends a value as `refmut`. A
contract that changed the program's state would make the program behave differently
with `--contracts=off`, and a move inside a clause would leave the body without the
value it was given.

## Example

flags: --safe

```w
int consume(own int* cell):
	return *cell


int total(own int* cell):
	requires consume(cell) >= 0
	return 1


int main():
	own int* cell = new int
	*cell = 5
	return total(cell) - 1
```

Reports: `error: safe: a contract clause is read-only: it cannot move, write or mutably borrow` (line 6)

## Fix

Read the value in the clause: dereference it, or call a function that takes it as a
shared `ref`.

```w
int peek(ref int* cell):
	return *cell


int total(own int* cell):
	requires peek(cell) >= 0
	return 1


int main():
	own int* cell = new int
	*cell = 5
	return total(cell) - 1
```
