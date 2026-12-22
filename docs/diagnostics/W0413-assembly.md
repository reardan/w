# W0413: safe: assembly function bodies are not supported

## What it means

A function with `asm <isa>:` blocks is part of the checked program. The checker
cannot see what machine code does with its arguments, so a function with an assembly
body cannot be checked.

## Example

flags: --safe

```w
int seven(own int* p):
	asm x64:
		"mov eax, 7"
		"ret"
	return *p

int main():
	own int* p = new int
	return seven(p)
```

Reports: `error: safe: assembly function bodies are not supported` (line 1)

## Fix

Write the function in portable W. If the assembly is needed for speed, keep it in a
separate legacy module with a scalar or raw signature, and call it from an `unsafe:`
block.

```w
int seven(own int* p):
	return *p + 7

int main():
	own int* p = new int
	return seven(p) - 7
```
