# W0413: safe: checked field replacement requires a stable unique owner path

## What it means

An `own` field is assigned through something that does not hold the record
exclusively, such as a `ref` to it. Replacing an owned field destroys the old child
and installs a new one, which is only sound when nobody else can be looking at the
record.

## Example

flags: --safe

```w
struct Pair:
	own int* first
	own int* second

void replace_first(ref Pair* pair):
	pair.first = new int

int main():
	return 0
```

Reports: `error: safe: checked field replacement requires a stable unique owner path` (line 6)

## Fix

Reach the field through the record's owner (`own Pair*`) or through a `refmut Pair*`
that came from the owner.

```w
struct Pair:
	own int* first
	own int* second

int main():
	own Pair* pair = new Pair(new int, new int)
	pair.first = new int
	return 0
```

## Notes

A live borrow of the field being replaced, or of the whole record, blocks the
replacement too; that case is reported as `W0413-borrow-conflict`.
