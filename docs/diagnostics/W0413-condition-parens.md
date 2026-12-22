# W0413: unnecessary parentheses around a single condition [condition-parens]

## What it means

A lint rule, on only under `./bin/wv2 check --lint`: an `if`, `while` or similar
condition is a single expression wrapped in one pair of parentheses that W does not
need. It shares code W0413 with the `safe:` family by accident of the code table; it
has nothing to do with `--safe`.

## Example

flags: --lint

```w
int main():
	int x = 1
	if (x): return 1
	return 0
```

Reports: `warning: unnecessary parentheses around a single condition [condition-parens]` (line 3)

## Fix

Drop the parentheses, or put `nolint` in a comment on the line to keep them.

```w
int main():
	int x = 1
	if x: return 0
	return 1
```

## Notes

Much of the tree was written before the rule existed and keeps the parentheses, and
the rule is opt-in. `docs/projects/lint.md` lists the lint rules.
