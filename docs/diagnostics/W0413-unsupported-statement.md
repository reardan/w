# W0413: safe: unsupported statement (including defer, goto, assembly, generators and container iteration)

## What it means

Checked code uses a statement the checker has no rule for. The supported control flow
is blocks, `if`/`else`, `while`, `for` over `range(...)`, scalar `switch`, `break`,
`continue` and `return`. `goto` and labels, `yield`, `asm` and `raw_asm`, GPU
statements and loops over legacy containers are outside it.

## Example

flags: --safe

```w
int main():
	int n = 0
	goto done
	n = 1
	done:
	return n
```

Reports: `error: safe: unsupported statement (including defer, goto, assembly, generators and container iteration)` (line 5)

## Fix

Rewrite with structured control flow: a `goto` to a common exit becomes an early
`return` or a flag tested after the loop; a `goto` used for cleanup is unnecessary,
because owners are freed automatically at scope exit.

```w
int main():
	int n = 0
	int skip = 1
	if (skip == 0): n = 1
	return n
```

## Notes

For cleanup that must run on every exit, the checked form is `defer: expression`
(with the colon). Iteration over checked storage has its own entry,
`W0413-iteration`.
