# W0413: safe: buffer metadata cannot be borrowed

## What it means

Code takes the address of a slice's `.length` or `.data`. Those two words are the
slice's descriptor: a reference to the length could be used to change it and defeat
the bounds checks, and the descriptor may be a local copy that dies before the
elements do.

## Example

flags: --safe

```w
int main():
	int[3] values
	ref int[] s = values
	ref int* n = &s.length
	return *n
```

Reports: `error: safe: buffer metadata cannot be borrowed` (line 4)

## Fix

Read `.length` as a value. To refer to the elements, borrow an element or pass the
slice itself.

```w
int main():
	int[3] values
	ref int[] s = values
	int n = s.length
	return n - 3
```

## Notes

An ordinary struct field that happens to be named `length` follows the usual field
rules; this is only about slices and arrays.
