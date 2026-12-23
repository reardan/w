# W0413: safe: global storage is not supported

## What it means

A file compiled with `--safe` declares a global variable. Any function can reach a
global at any time, so the checker cannot bound who reads or writes it, and this
release rejects every global in checked code, `const` ones included.

## Example

flags: --safe

```w
int counter = 0

int main():
	counter = counter + 1
	return counter
```

Reports: `error: safe: global storage is not supported` (line 1)

## Fix

Keep the state in a local of the function that owns it (often `main`) and pass it
down: `ref T*` to functions that read it, `refmut T*` to functions that change it. A
named constant becomes a small function that returns the value; enum constants are
globals too and are rejected the same way.

```w
int next(refmut int* counter):
	*counter = *counter + 1
	return *counter

int main():
	int counter = 0
	return next(&counter) - 1
```

## Notes

State shared between threads goes in a `WSafeMutex[T]` or a `WSafeAtomic` from
`lib/safe_thread.w`, owned by the function that starts the threads.
