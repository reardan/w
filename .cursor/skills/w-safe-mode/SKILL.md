---
name: w-safe-mode
description: Write or port W code so it passes the ownership and borrowing checker (`--safe`). Use when a diagnostic starts with `safe:` (code W0413), when adding `own`/`ref`/`refmut` qualifiers, or when shrinking an `unsafe:` block.
---

# Writing W code that passes `--safe`

`--safe` checks a bounded subset of W for use after free, double free,
dangling references and conflicting access. With the flag the whole
program must be in that subset. Without it, the ownership and borrow
rules still apply to every value declared with a checked pointer type.
The reference is `docs/projects/safe_mode.md`.

## The loop

1. Check, do not compile:

   ```sh
   ./bin/wv2 check --json --safe file.w
   ```

   Empty stdout and exit 0 mean the program is accepted. The checker
   reports one `safe:` error per run, and not always the one nearest
   the top of the file, so repeat after each fix.
2. Read the record. Every `safe:` message has the code `W0413`, so the
   **message text** identifies the problem, and `line`/`column` the
   place. When `related` is not empty it points at the statement that
   moved the value or created the borrow.
3. Look the message up:

   ```sh
   ./bin/wv2 explain 'safe: conflicting access while a borrow is live'
   ```

   This prints the entry for that message: what it means, a minimal
   program that produces it, and the corrected program. The record's
   `explain` field holds the entry's path. `./bin/wv2 explain W0413`
   prints the overview and the list of entries. For a message with no
   entry yet, search `docs/projects/safe_mode.md` for its words.
4. Apply the fix the entry shows, then go back to step 1.
5. When the check is clean, build and run with the flag:
   `./bin/wv2 --safe file.w -o out && ./out`.

## Qualifiers

| Type | Meaning | Use it for |
| --- | --- | --- |
| `own T*` | The one owner of an allocation, never null. Assigning, passing and returning it move it; it is freed at scope exit. | A value from `new T`; a parameter the function consumes |
| `ref T*` | A shared, read-only borrow, never null. | A parameter the function only reads |
| `refmut T*` | An exclusive borrow that may write. Nothing else may touch the storage while it is in use. | A parameter the function changes |
| `optown T*`, `optref T*`, `optrefmut T*` | The same, but zero means absent. Test before use: `if (!p): return ...`. | "Maybe" results, lookups that can miss |
| `ref T[]`, `refmut T[]` | A bounds-checked slice of an array or buffer. | Anything that was a pointer plus a length |
| `ref[a] T*`, `refmut[a] T*` | A named lifetime: the result borrows from the parameters that carry the same label. | A function with two or more borrowed parameters that returns a reference |
| `T*` | A raw pointer. Checked code cannot declare or dereference one. | Only inside `unsafe:` |

Rules that explain most errors:

- A moved owner is dead. Read what you need before the move, or lend
  with `ref`/`refmut` instead of giving.
- A borrow lasts until its **last use**, not until the end of the
  block. Finish with the reference before writing to, moving or
  freeing what it borrows.
- A function that returns a reference must return something derived
  from its borrowed parameter, never a local.
- No globals, no `goto`, no assembly, no legacy `list`/`map`/`string`
  in checked code. Use the audited modules: `lib/safe_vector.w`
  (`WBuffer[T]`), `lib/safe_buffer.w`, `lib/safe_hash.w`,
  `lib/safe_thread.w`, and `lib/safe.w` for printing integers.

## Shrinking an `unsafe:` block

An `unsafe:` block is where raw pointers and unaudited calls are
allowed. Inside it the checker verifies nothing, so make it as small as
the raw work.

1. Start from the block that works, however large.
2. Move every statement that touches only scalars or checked pointers
   out of the block. The block may not read, write or move an
   `own`/`ref`/`refmut` value, and may not `return`, `break`,
   `continue` or `defer`; the checker reports both.
3. Carry results across the edge in plain locals declared before the
   block:

   ```w
   int pid = 0
   unsafe:
   	pid = getpid()
   ```

4. Replace what the block was doing with checked storage where one
   exists: `malloc`/`free` of one value becomes `own T* p = new T`, a
   buffer becomes a fixed array with a `ref T[]` view or a
   `WBuffer[T]`.
5. Re-run `./bin/wv2 check --json --safe file.w` after each move. Stop
   when the block holds only the raw call or the raw memory access.

A block that cannot shrink further and is used from several places
belongs in its own small module with checked signatures, like
`lib/safe_vector.w`.

## Files to copy

- `tests/safe_owned_buffer_runtime_fixture.w`: a whole program that
  passes `--safe --strict`, with owners, borrows, an owned struct and a
  minimal `unsafe:` block.
- `lib/safe_vector.w`: an audited module, raw storage inside and
  checked contracts outside.
- `tests/safe_mode_test.w`: the accept/reject matrix; each rejected
  program is paired with its message.
- `docs/diagnostics/W0413-*.md`: one worked example per message.
