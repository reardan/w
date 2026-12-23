# W0413: safe: runtime call has no audited ownership contract

## What it means

Checked code calls a function from the ordinary runtime or library (`lib/lib.w` and
most of `lib/`). Those functions were written for raw pointers and carry no ownership
contract, so the checker cannot tell what they do with memory. Importing a library
does not make its functions callable from checked code.

## Example

flags: --safe

```w
import lib.lib

int main():
	return getpid()
```

Reports: `error: safe: runtime call has no audited ownership contract` (line 4)

## Fix

Use an audited equivalent when there is one: `put_char`, `put_error` and `exit` are
callable directly, `lib/safe.w` prints integers, and `lib/safe_vector.w`,
`lib/safe_buffer.w`, `lib/safe_hash.w`, `lib/safe_foreign.w` and `lib/safe_thread.w`
cover storage, byte I/O and threads.

Otherwise make the call inside an `unsafe:` block, passing and receiving only scalars.

```w
import lib.lib

int main():
	int pid = 0
	unsafe:
		pid = getpid()
	return pid == 0
```

## Notes

`compiler/safe_runtime.w` lists the audited runtime functions with a hash of each
implementation. A function of your own that takes or returns raw pointers is the
neighbouring case, "audited module function has a raw signature".
