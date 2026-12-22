# W0413: safe: use of uninitialized or moved value

## What it means

An owner (`own T*`, `optown T*`) or a plain local is read on a path where it holds no
value. Either it was never assigned, or its value was moved out: assigning an owner
to another owner, passing it to an `own` parameter, and returning it all transfer the
allocation, and the old name is dead afterwards.

The check is per path. A move inside one branch of an `if`, or inside a loop body
that runs again, leaves the name unusable after the branch or on the next iteration.

## Example

flags: --safe

```w
int main():
	own int* p = new int
	*p = 7
	own int* q = p
	return *p + *q
```

Reports: `error: safe: use of uninitialized or moved value` (line 5)

## Fix

Decide which name owns the allocation and use only that one after the move. Three
ways out, in order of preference:

- read what you need before the move;
- lend instead of giving: declare the receiver as `ref T*` (read) or `refmut T*`
(write), so the caller keeps the owner;
- have the callee hand the owner back as its return value.

```w
int main():
	own int* p = new int
	*p = 7
	int before = *p
	own int* q = p
	return before + *q - 14
```

## Notes

The JSON record's `related` note points at the statement that moved the value, when
there is one. For a move in a loop, move a fresh owner each iteration or pass a
borrow.
