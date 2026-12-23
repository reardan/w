# W0413: safe: defer requires the function's outer lexical block

## What it means

A plain `defer expression` appears inside a nested block (an `if` or a loop body) in
checked code. The plain form runs at function exit, so the checker only accepts it at
the top level of the function body, where it is clear on which paths it was
registered.

## Example

flags: --safe

```w
int read_value(ref int* p):
	return *p

int main():
	int x = 0
	ref int* p = &x
	if x:
		defer read_value(p)
	return 0
```

Reports: `error: safe: defer requires the function's outer lexical block` (line 8)

## Fix

Use the scoped form, `defer: expression`, which runs when its enclosing block is left
by any path. Or move the plain `defer` to the top level of the function.

```w
int read_value(ref int* p):
	return *p

int main():
	int x = 0
	ref int* p = &x
	if x:
		defer: read_value(p)
	return 0
```

## Notes

Most cleanup needs no `defer` at all in checked code: owners are destroyed
automatically, in reverse order of declaration, on every exit.
