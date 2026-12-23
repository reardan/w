# W0413: safe: unsafe blocks cannot transfer control or defer work

## What it means

An `unsafe:` block contains `return`, `break`, `continue`, `goto` or `defer`. Leaving
the block from the middle would skip the checker's accounting of which owners are
live, so control must enter at the top and leave at the bottom.

## Example

flags: --safe

```w
int main():
	int n = 1
	unsafe:
		if (n): return 1
	return 0
```

Reports: `error: safe: unsafe blocks cannot transfer control or defer work` (line 4)

## Fix

Record the decision in a scalar inside the block and act on it after the block.

```w
int main():
	int n = 1
	int stop = 0
	unsafe:
		if (n): stop = 1
	if (stop): return 0
	return 1
```
