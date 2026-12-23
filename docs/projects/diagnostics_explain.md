# Diagnostic explanations: `w explain`

Unit V4 of `docs/projects/rattle_gap_plan.md`. Every `check --json` record
has a stable `code` (`docs/projects/lint.md`, "JSON output"). `w explain`
turns a code into something an agent can act on: what the message means,
a minimal program that produces it, and the corrected program.

```sh
./bin/wv2 explain W0005        # also w0005, 0005, 5
./bin/wv2 explain W0413-use-after-move
./bin/wv2 explain 'safe: use of uninitialized or moved value'
./bin/wv2 explain --list
```

## Where the text lives

The explanations are files, `docs/diagnostics/<CODE>.md`, not strings in
the compiler. The seed-compiled tree gains only the lookup
(`compiler/explain.w`), an entry can be read without building anything,
and writing one needs no compiler change.

`w explain` finds `docs/diagnostics/` the way an import is found: the
working directory and each parent, then the compiler binary's directory
and each parent. The directory is recognized by its `README.md`.

| Argument | Result |
| --- | --- |
| A code with a file | The file, verbatim |
| A code with no file | `# CODE: <shape>` for each row of the code in `compiler/diagnostics.w`, and a line saying no explanation is written yet. Exit status 0 |
| An entry name, `W0413-use-after-move` | That file. Exit status 1 if it does not exist |
| A message (an argument with a space in it) | Classified as `check --json` would classify it, after a leading `error: ` or `warning: ` is dropped; then as for the code, preferring the entry whose shape matches the message |
| An unknown code | An error on stderr, exit status 1 |
| `--list` | One line per code and entry in numeric order: name, file or `-`, message shape, separated by tabs |

`W0000` is the code of a message that matches no row. It is accepted and
has an entry that says so.

## One file per code, and entries for a family

A message shape is the frozen message text with `@` for each part that
varies. Most codes have one shape and one file.

`W0413` is different: every `safe:` message shares it (its row is
`safe: @`), and a lint rule was given the same number. Its file,
`W0413.md`, is an overview with a list of entries, one line each:

```
- W0413-use-after-move: safe: use of uninitialized or moved value
```

The name is a file, `W0413-use-after-move.md`, and the text after it is
the shape of the one message that entry explains. A message is matched
against those lines by the rule the code table uses (the match with the
most literal characters wins), so `w explain '<message>'` and the JSON
field below land on the right entry. Any code may grow entries the same
way.

## The file format

```
# W0005: function '@' expects @ arguments, got @

## What it means

Prose. What the compiler saw and the usual causes.

## Example

flags: --lint

```w
a whole W program that produces the diagnostic
```

Reports: `error: function 'add' expects 2 arguments, got 1` (line 6)

## Fix

Prose: what to change.

```w
the corrected whole program
```

## Notes

Optional. Related codes, where to look next.
```

- The first line is `# <CODE>: <shape>`. For a code file the shape is a
  row of that code, exactly as `w explain --list` prints it. For an
  entry it is the shape listed in the code's file.
- `flags:` is optional, in the Example or the Fix section: words added
  to the `check` command line, such as `--safe`, `--lint`,
  `--profile=script` or a target selector (`x86`, `wasm`). The Fix
  uses the Example's flags unless it has its own line.
- `Reports:` is optional and quotes one diagnostic the Example produces,
  as `severity: message`.
- A ```` ```w ```` block in the Fix section is a whole program. A
  fragment, a shell command or a diff goes in a block of another
  language and is not compiled.
- Source in the blocks is indented with tabs, like all W source.

## The checker

`bin/diagnostics_check` (`tools/diagnostics_check.w`, target
`diagnostics_test`, in `tests`) checks every file in `docs/diagnostics/`:

1. the name is a code of the table, or an entry its code's file lists
   with the same shape;
2. the three required sections are present and in order;
3. the Example, run through `bin/wv2 check --json --quiet <flags>`,
   reports that code with a message of that shape, and the `Reports:`
   line, if any, quotes such a record exactly;
4. the Fix program reports neither that code nor any error;
5. every entry a code's file lists has its file.

`bin/diagnostics_check W0005 W0413-use-after-move` checks only the named
files, which is the quick loop while writing one. The programs it
compiles are left in `bin/diagnostics_check_work/`.

## The ratchet

Two lists say what is not written yet. The checker fails when either is
out of step, in both directions, so they can only shrink.

| File | Holds | Fails when |
| --- | --- | --- |
| `docs/diagnostics/TODO.txt` | Every code with no file, sorted | A code has neither a file nor a line here; a code listed here has a file; a line is not a code |
| `docs/diagnostics/TODO-W0413.txt` | Every `"safe: ..."` string literal in `compiler/*.w` and `grammar/*.w` that no `W0413` entry's shape matches, sorted | A `safe:` message has neither an entry nor a line here; a listed message has an entry or is gone from the source |

A literal that ends in a space is the start of a message built in
pieces; an entry covers it when its shape begins with the literal.

`bin/diagnostics_check --write-todo` rewrites both files from the tree.
Run it after adding a diagnostic (a new code row, or a new `safe:`
message) and after writing an entry, and commit the result.

## The `explain` field

A `check --json` record has an `explain` field when its code, or the
entry for its message, has a file: the path relative to the tree that
holds `docs/diagnostics/`.

```json
{"file": "/src/a.w", "line": 4, "column": 11, "severity": "error", "message": "safe: use of uninitialized or moved value", "token": "", "arch": "x64", "code": "W0413", "end_line": 4, "end_column": 11, "explain": "docs/diagnostics/W0413-use-after-move.md", "related": [...]}
```

The field sits after `help` and before `related`. `compiler_main`
installs the lookup as `diag_explain_hook`, so `compiler/diagnostics.w`
stays free of dependencies and an embedder with its own `main` (the
REPL) emits no such field. Because the field depends on which files
exist, `bin/wbuildd` drops its memo when a file in `docs/diagnostics/`
changes.

Human-readable diagnostics are unchanged. They never showed codes, and a
`= help: w explain ...` line on every diagnostic would double the output
of a failing build; a message can be looked up by its text instead.

## Adding an entry

1. Find the code: `./bin/wv2 check --json file.w` on a program that
   produces the message, or `./bin/wv2 explain '<message>'`.
2. Copy `docs/diagnostics/W0005.md` to `docs/diagnostics/<CODE>.md` (or,
   for a `safe:` message, copy `W0413-use-after-move.md` to
   `W0413-<name>.md` and add its line to the list in `W0413.md`).
3. Write the smallest program that produces the diagnostic, and the
   corrected program. Prefer a fix that changes one thing.
4. `./bin/wv2 tools/diagnostics_check.w -o bin/diagnostics_check` once,
   then `bin/diagnostics_check <name>` until it passes.
5. `bin/diagnostics_check --write-todo`, then `./wbuild diagnostics_test`.

What makes an entry useful: it says what to change, not only what is
wrong; the example is small enough to read at a glance; and the notes
name the neighbouring codes someone is likely to have meant.

## Status

At the time of writing: 53 codes have a file (the 40 that occur most
often in the fixture suites' `# expect_stderr:` lines, `W0000`, `W0413`
and eleven other common ones), and 34 `safe:` messages plus the
`condition-parens` lint rule have an entry. `TODO.txt` and
`TODO-W0413.txt` hold the rest.

## Tests

- `tests/explain_test.w`: the subcommand and the JSON field, against a
  scratch `docs/diagnostics/`, from the filesystem root, and with a
  compiler copied outside any checkout.
- `diagnostics_test`: the checker over the real directory.
- `skills_test`: `w explain` and its flags are in the compiler's help.
