# wlsp: an in-tree LSP adapter over wbuildd

Issue #484. `tools/wlsp.w`, built as `bin/wlsp`.

## Decision

Bring a thin Language Server Protocol server back in-tree as an adapter
over `wbuildd`, reversing the July 2026 move-out of the LSP integration.

The rationale is that the analysis the move-out took with it no longer
needs to live in the LSP. `wbuildd` (issue #231, PR #467) already serves
`check` and `symbols` answers warm over JSON-RPC: `check --json w.w` is
~1.2s cold and ~2ms warm once the daemon has the import closure hashed.
So the LSP has no analysis of its own to own — it is a protocol
translator between LSP on stdio and the compiler's existing `--json`
answers, and it gets those answers warm from the daemon for free.

Only the LSP comes back. The MCP servers and `windex` stay external
(issue #484 scopes them out): they are not thin translators of an
existing daemon answer, so the same rationale does not apply.

## Architecture

```
  editor <--LSP/stdio--> bin/wlsp --exec--> bin/wbuildd check/symbols
                                              |            |
                                   (daemon up)|            |(no daemon)
                                              v            v
                                      warm JSON-RPC    one-shot bin/wv2
```

`wlsp` owns no module graph, no cache, no inotify watch. For each request
it needs a compiler answer for, it runs `bin/wbuildd <cmd> --json
--quiet <path>`. That is the ordinary `wbuildd` client path: it connects
to a listening daemon when one is up (warm answer) and otherwise runs the
one-shot compiler itself and prints byte-identical output (the wbuildd
§2.6 invariant — deleting the socket is equivalent to the daemon never
having existed). When `bin/wbuildd` is not built at all, `wlsp` runs
`bin/wv2 <cmd> ...` directly, so it always has a path to an answer.
`--backend <path>` overrides the choice. This mirrors exactly how every
other wbuildd client discovers the daemon and falls back; `wlsp` adds no
discovery logic of its own.

### Document sync and the scratch file

`wlsp` advertises `TextDocumentSyncKind.Full` (1): every `didChange`
carries the whole document, which `wlsp` keeps in memory. Editors analyze
unsaved buffers, but `check`/`symbols` read a path on disk, so `wlsp`
writes the live buffer to a per-document scratch file under `bin/`
(`bin/wlsp_<pid>_<n>.w`, one stable path per open document, reused across
edits so a warm daemon can memoize it) and analyzes that path. W resolves
`import` statements by dotted module path from the working directory, not
relative to the file, so the scratch location does not change import
resolution. Diagnostics and definitions whose `file` is the scratch path
are mapped back to the document's own URI.

## Supported LSP methods (first slice)

| Method | Backed by | Notes |
|---|---|---|
| `initialize` / `initialized` | — | advertises full sync, hover, definition |
| `shutdown` / `exit` | — | `exit` returns 0 after `shutdown`, else 1 |
| `textDocument/didOpen` | `check --json` | stores buffer, publishes diagnostics |
| `textDocument/didChange` | `check --json` | full-text sync, republishes diagnostics |
| `textDocument/didClose` | — | drops buffer, clears diagnostics, unlinks scratch |
| `textDocument/publishDiagnostics` | `check --json` | 1-based compiler positions → 0-based LSP |
| `textDocument/hover` | `symbols --json` | identifier under cursor → `kind name: type` |
| `textDocument/definition` | `symbols --json` | identifier under cursor → declaration location |

`check --json --quiet` emits pure NDJSON diagnostics on stdout (one
record per finding: `file`, `line`, `column`, `end_line`, `end_column`,
`severity`, `message`, `code`). `symbols --json --quiet` dumps the global
symbol table for the whole import closure (`name`, `kind`, `type`,
`file`, `line`, `column`). Hover and definition find the identifier under
the cursor in the buffer and look it up by name, preferring a declaration
in the document's own file over an imported one of the same name.

## Deferred (follow-ups)

`symbols --json` reports global declarations only, so these are out of
this slice and want either new compiler query surface or a resident index
in the daemon:

- locals and parameters, and scope-aware resolution (name lookup is
  currently global and first-match);
- completion, references, document/workspace symbols, signatureHelp,
  rename, formatting (`wfmt` could back formatting);
- incremental sync (`TextDocumentSyncKind.Incremental`);
- diagnostics for files other than the active document (an error in an
  imported file is not currently fanned out to that file's URI);
- UTF-16 column counting (columns are byte offsets today — correct for
  ASCII identifiers, which W source is);
- a position → symbol query in the compiler/daemon so hover and
  definition need not re-scan the whole `symbols` dump per request.

## Tests

`tests/wlsp_test.w` (+ `wlsp_64_test` twin) drives `bin/wlsp` over a pipe
with framed JSON-RPC: the `initialize` handshake and capabilities, a
clean `didOpen` producing no diagnostics, a `didOpen` with an unknown
symbol producing one error diagnostic at the right 0-based range, and
hover/definition over a declared function. It spawns the server with
`WBUILDD_AUTOSTART=0`, exercising the one-shot fallback with no daemon
left behind; the warm-daemon path is the same `bin/wbuildd` client and is
covered by `tests/wbuildd_test.w`.
