# W0413: safe: checked pointers require initialization

## What it means

An `own` (or other checked pointer) variable is declared without a value. There is no
"empty" state for a plain owner, so it must be initialized where it is declared.

## Example

flags: --safe

```w
int main():
	own int* p
	p = new int
	return *p
```

Reports: `error: safe: checked pointers require initialization` (line 2)

## Fix

Initialize at the declaration. If the value is only known later, move the declaration
down to that point; if it may legitimately be absent, declare `optown T* p = 0` and
test it before use.

```w
int main():
	own int* p = new int
	return *p
```
