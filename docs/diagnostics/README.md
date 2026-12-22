# Diagnostic explanations

One file per diagnostic code: `W0005.md` explains the code `W0005` that
`./bin/wv2 check --json` puts in a record's `code` field. Read one with

```sh
./bin/wv2 explain W0005
./bin/wv2 explain 'safe: use of uninitialized or moved value'
./bin/wv2 explain --list
```

or open the file; each has the message shape, what it means, a minimal program
that produces it, and the fix. A code that covers several messages (W0413,
every `safe:` message) has one file per message as well, named
`W0413-<name>.md` and listed in `W0413.md`.

- `TODO.txt` lists the codes that have no file yet, and `TODO-W0413.txt` the
  `safe:` messages that have no entry. Both may only shrink.
- `bin/diagnostics_check` (`./wbuild diagnostics_test`) runs every example and
  fix through the compiler and checks the two lists.
- `docs/projects/diagnostics_explain.md` describes the format and how to add
  an entry.

`w explain` finds this directory by this file, so keep it.
