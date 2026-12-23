# W0413: safe: main requires a checked implementation

## What it means

Under `--safe` the program's entry point has to be a function whose body the checker
has seen. Here `main` is only declared, so there is nothing to check.

## Example

flags: --safe

```w
int main();
```

Reports: `error: safe: main requires a checked implementation` (line 1)

## Fix

Define `main` with a body in the files being compiled. A prototype is not enough,
even when another object would supply the function at link time.

```w
int main():
	return 0
```
