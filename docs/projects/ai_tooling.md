# AI Tooling MVP

Status: **MVP implemented** for the first implementation milestone of
[reardan/w#25](https://github.com/reardan/w/issues/25) (AI Tooling).

> **July 2026 update**: the integration layer this doc describes beyond
> the compiler surfaces — the MCP servers (`wmcp`/`wimcp`/`wdmcp`), the
> LSP server (`wlsp`), the semantic index (`windex`/`windexd`) and the
> edit-check hook (`whook`) — moved out of this repo, along with their
> design docs (`lsp.md`, `semantic_index.md`, `index_daemon.md`,
> `debug_mcp.md`) and their backlog. `w check --json`, `w symbols --json`
> and `bin/wtest` remain here. Sections below covering the moved tools
> are kept as the historical design record; their paths refer to this
> repo's layout at the time.

Issue #25 proposes a broad surface: structured diagnostics, a formatter, a
target mapper, a semantic indexer, a reducer, an inspector, an LSP server,
and four MCP servers. This document scopes the MVP: the smallest slice that
lets an AI agent check W code, get machine-readable diagnostics, pick the
right tests for a change, and drive the toolchain through MCP — plus the
documentation that tells it which tool to use when.

## MVP scope

In scope, in implementation order:

1. **`w check [--json]`** — compile-only mode with structured NDJSON
   diagnostics (file, line, column, severity, message, token, arch).
2. **`wtest changed`** — map changed files to the smallest useful build
   targets, with `./wbuild tests` as the fallback.
3. **`w-toolchain-mcp`** — a dependency-free stdio MCP server exposing
   build / verify / check / compile / run / run_tests / repl_eval /
   test_changed.
4. **Docs** — a "Tooling for agents" section in the README mapping
   workflows to tools.

Deferred (section "Out of scope" below, each with rationale): LSP server,
`wfmt` (writing mode), semantic indexer + `w-index-mcp`, `w reduce`,
`w inspect`, Tree-sitter grammar, `w-debug-mcp`/DAP, `w-parsergen-mcp`.

## Implementation status

- **Failing-program reduction and ELF inspection (#717):** `w reduce`
  minimizes a source file against an external interestingness predicate,
  deleting indentation blocks and line chunks with bounded predicate runs.
  `w inspect` lists ELF sections and symbols and disassembles named functions
  using the in-tree x86, x64 and ARM64 decoders. See [reduce](reduce.md) and
  [inspect](inspect.md). AST-suite manifest rewriting preserves these commands'
  argument lists, including compiler flags passed to reduction predicates.
  MCP adapters remain in the external integration repo.

- **Library dependency discovery (#625):** `w deps` skips executable
  finalization so an extern-only consumer can report its source import
  closure before its linked libraries exist. This keeps `wtest` selection
  and `wexec` cache invalidation sensitive to imported consumer helpers;
  the library build/cache regression covers that case.

Shipped from the next-steps backlog:

- **Native macOS discovery and focused selection** (2026-10-09, #620):
  Darwin directory decoding and recursive cache invalidation are qualified by
  `mac_build_test`; the executor now discovers source-owned targets. Shared host
  compiler selection uses `bin/wv2_darwin` for deps, checks and compilation while
  retaining target selectors. Failure caches validate against that compiler.
  `wbuild tests` dispatches to `tests_darwin` with an explicit excluded-target
  count; `test_changed` uses the native selector/executor and reports unsupported
  targets. The native gate proves transitive selection and checks six targets.

- **64-bit-host wasm cross-compilation** (2026-10-09, #464): dynamic
  library/import names now retain host-width pointers when targeting wasm32.
  Signed i32 constants are normalized before LEB emission, including positive
  folded values with bit 31 set. This fixes a Darwin-host crash in
  `ast_extern_function` and invalid wasm in the UI demo's `fexp2` function.
  Registry/encoding tests run at both host widths, and the dynamic-import
  cross-host test now compares wasm output too.

- **Deterministic allocator churn diagnostics** (2026-10-09, #613):
  `malloc_churn_test` reports scan counts without wall-clock timings, keeping
  it in the optimization differential sweep without false stderr mismatches.
  Scan-cost bounds, mixed-allocation content checks and realloc checks remain.

- **Atomic bootstrap publication** (2026-10-07, #548): `wv2`, `build`
  and `build_x64` stage each compiler in a worker-private file and rename
  it into place after success. Concurrent checks and nested-manifest cache
  misses no longer truncate an executable that a sibling is using. The
  AST suite runs in parallel again; executor regressions force a nested
  rebuild against a live sibling and check failure preservation/cleanup.

- **`w check` now type-checks uninstantiated generic bodies**
  (2026-07-29, `grammar/generic.w` `generic_check_instantiate_all`,
  armed only by `check_main`). A generic definition nothing
  instantiates used to be captured but never parsed past its header, so
  `w check structures/heap.w` exited clean even with an ill-typed body
  (this let real bugs through twice during the heap/deque work). In
  check mode every definition with no instantiation — explicit,
  inferred, or pending-forward — is self-instantiated once with each
  type parameter bound to `int` (the documented word-sized payload
  policy) and its body compiled at the normal drain into the discarded
  check output; diagnostics carry the definition's real source
  locations via the existing span re-parse. Definitions the program
  does instantiate are skipped, so a body that is only meaningful for
  its real arguments (e.g. `strlen(a)` on a `T` always bound to
  `char*`) produces no false diagnostics. Ordinary compilation and the
  `deps`/`symbols`/`defhash` subcommands are unchanged. Asserted by
  `check_generic_test` (`build.base.json`) over four
  `tests/check_generic_*_fixture.w` files.
- **`wtest`'s seed-graph `verify` residue is derived from
  `bin/wv2 deps w.w`** (2026-07-28, wave 4) instead of the hard-coded
  prefix list — three independently-logged gaps (seed-graph
  `libs/extras/` edits, `lib/__arch__/<arch>/` runtime edits, and
  `debugger/`/`repl/` edits never selected the self-host gate) closed at
  once. `tools/test_map.w`'s `wtest_seed_graph` consults the closure
  snapshot (cached in `bin/.wtest_deps_cache`) and fails OPEN to the old
  prefix floor when `deps` is unavailable — never narrower than the
  historical behavior. `lib/__arch__/<arch>/` files found in that arch's
  own `bin/wv2 <arch> deps w.w` closure additionally select the arch's
  fixpoint (`verify_x64`/`verify_arm64`/`verify_wasm`/`verify_win`;
  `verify_darwin` stays never-emit). The derivation is file-accurate,
  not tree-sloppy: `libs/extras/parser_generator/runtime.w` (in the
  closure) gets the gate, `generator.w` (pg-tool code the compiler never
  links) does not — `tests/wtest/map_expectations.expect` pins both
  directions plus a non-closure `lib/stats.w` negative. One residue (a
  failed `deps w.w` run cached against w.w's own content hash) remains
  in `ai_tooling_next_steps.md`.
- **wbuildgen `wasm` arch value, `flags=`, and `group=`/`group_only`
  aggregate directives** (2026-07-28, wave plan P1.3). `arch=wasm` /
  `arch_only=wasm` generate the wasm compile+run shape (run via
  `sh tools/run_wasm.sh`, since 2026-09 `bin/wrun wasm`), with the `wasm` selector word also taught to
  `bin/wexec`'s compile-root scan (deps-driven cache keys compute the
  *wasm* closure for wasm roots), its direct-file mode, and `bin/wtest`'s
  rule (b) closures + `--available` — `lib/__arch__/wasm/` edits used to
  fall through to the full `tests` fallback and now select exactly the
  wasm targets. `flags=<args>` injects extra compiler arguments;
  `group=<target>@<arch>` collects several sources' compile+run pairs
  into one aggregate target, `group_only` suppresses a member's
  standalone targets. Migrated out of `build.base.json`:
  `arm64_smoke_test`, `wasm_smoke_test`, `wasm_json_test`,
  `float_abi_test_x64`, `pac_full_test_arm64`, `net_darwin` — all six
  also gained cache `"inputs"`/`"outputs"`. Residue (deliberate
  deferral): the arm64_darwin multi-source bundles
  (`arm64_darwin_smoke_test`, `graphics_darwin`, `pac_darwin`) stay
  hand-written — `graphics_darwin` is structurally blocked (compiles
  non-`_test.w` sources the scan never sees), the other two are now
  expressible but their run leg executes only on a Mac, so that
  migration waits for a session that can run `run_darwin_tests.sh`.
- **The compiler no longer conflates a genuine `read()` error with EOF**
  (first half 2026-07-25, second half 2026-07-28).
  `getchar_checked`/`getchar_unbuffered_checked` in `lib/lib.w` return
  `GETCHAR_EOF()` (-1) at end of file and `GETCHAR_READ_ERROR()` (-2)
  when `read()` fails (pinned by `tests/getchar_checked_test.w`), and
  `compiler/tokenizer.w`'s `getc()` — the single choke point every
  compiler source read flows through — reports
  `read error while reading '<file>'` through the normal `error()` path
  instead of silently truncating the source into a clean-looking parse.
  Exercised for real by `read_error_test` (`tests/diagnostics_suite.w`): on Linux,
  compiling a directory path — `open()` succeeds, `read()` fails with
  `EISDIR` — previously exited 0 parsing the failed read as an empty
  file, and now fails with the diagnostic (root file, `--json`, and
  import cases).
- **`T[N]` array fields' hidden runtime header: accessor + cast
  warning** (2026-07-28). A fixed-size array field is not flat inline
  storage — `type_push_array()` (`compiler/type_table.w`) sizes it as
  `(2 * word_size) + (length * element_size)`, so a reflection-style
  codec computing a field's byte range via `type_get_size`/offset
  arithmetic silently reads the header instead of the data (cost a
  multi-step bisect during the protobuf work). Now
  `type_array_element_offset()` returns the 2-word data offset, the
  header layout is documented next to the size formula, and the sibling
  trap — casting an array/slice expression to a pointer type the decay
  does not cover — warns at the cast (`grammar/unary_expression.w`,
  frozen by `tests/array_cast_warning_fixture.w`). The third trap, a
  record with array fields allocated by `cast(T*, malloc(...))` (only
  `new` writes the headers), warns too since 2026-10 (W0415
  `[malloc-array-fields]`, `grammar/type_check.w`, frozen by
  `tests/malloc_array_fields_warning_fixture.w` and its `--streaming`
  twin; #459).
- **A top-level declaration may carry a compile-time constant
  initializer** (2026-07-28, wave 4), so a typical `:save`d REPL session
  round-trips. `grammar/program.w`'s `global_initializer` stores the
  constant straight into the bytes `define_global_variable` reserved —
  the C model, no init code before main. Integer/char/enum constants and
  the fixed-width int types are supported; a value needing code to
  materialize (list, map, string, float, ...) is refused by name, as is
  a non-constant initializer — both an improvement on the bare parse
  error. `tests/toplevel_init_test.w` + the `toplevel_init_error_test`
  fixtures. Float initializers are the obvious next step and are
  deliberately not in this pass.
- **ParserGenerator streaming: all three 2026-07 review findings
  resolved, and a nullable non-empty factored suffix now compiles as the
  choice's final fallback branch** (last piece 2026-07-28,
  `pg_choice_unit_is_nullable_fallback` in
  `libs/extras/parser_generator/analysis.w`). A nullable suffix ahead of
  a *live* sibling — the shape whose emission used to segfault — stays a
  generation-time rejection, re-pinned by
  `tests/parser_generator/streaming_guard_reject.pg`; the accepted
  shapes are pinned by `streaming_fallback_sample.pg` /
  `generated_streaming_fallback_test.w`. Details in
  `docs/projects/parser_generator.md`.
- **`tools/pty_drive.w` reusable pty harness** (2026-07-28 as
  `tools/pty_test.py`; ported to W for issue #323, which bans Python
  and shell scripts, with `--fresh-home DIR` replacing the target's
  `sh -c` HOME setup; the pty itself is `lib/pty.w`): spawns a
  command under a real pty and waits for a marker (e.g. the `w> ` prompt,
  proof `term_raw_mode()` already ran) before writing each keystroke
  chunk, driven by a simple expect/send script with `\xHH` escapes. This
  closes the "`script -qc` cannot deliver canonical-mode special
  characters (Ctrl-R, Ctrl-C, ...) through a plain pipe" gap: `script`
  delivers piped stdin in one burst while the pty is still in canonical
  mode, where the driver consumes Ctrl-R as `VREPRINT` before raw mode
  ever starts. `tests/repl_pty_ctrl_r.pty` scripts a Ctrl-R history
  search end to end (`repl_pty_test`, owned by `tools/pty_drive.w`).
- **line_edit paste/search gaps — all closed** (2026-07-25, last three
  2026-07-28; `lib/line_edit.w`, unit-tested by
  `tests/line_edit_paste_test.w`): partial ESC-sequence mismatches push
  probed bytes back through an editor-local pushback stack
  (`le_pushback`/`le_getchar`, which doubles as the unit-test input seam
  for tty-only paths); pasted CRLF no longer injects a blank line per
  line; mid-paste fragments stay out of history; completion candidates
  no longer truncate at 64; the auto-indent-seed drop is byte-exact; a
  pasted embedded newline renders the completed line before accepting it
  (`le_paste_finish`); an ESC during Ctrl-R probes for a following
  `[`/`O` so an arrow key cleanly ends the search; and
  `le_render_search` climbs `le_prev_rows` before clearing so a search
  on a wrapped line repaints its stale rows.
- **REPL shell-mode translator divergences, including `wc`'s
  strlen-derived counts** (2026-07-25; `repl/shell_translate.w` +
  `lib/shell_commands.w`, pinned by `tests/shell_commands_test.w`):
  `echo` honors `-n` only as a leading run; `head`/`tail` no longer
  accept the inline `-n=5`/`--lines=5` spellings (fail closed to native
  so the real tool's own behavior applies); `mkdir`/`rm` free their
  `list[char*]` structs on every path. `wc` stopped deriving its counts
  via `strlen`, which truncated all three figures at an embedded NUL
  byte — it now reads through a stream and uses the true byte length
  (see the ownership-transfer comment block above `wc()` in
  `lib/shell_commands.w`).
- **`repl_read_plain` giant-line truncation** (2026-07-25): the
  piped/non-tty reader's fixed 4096-byte buffer consumed the whole
  physical line but kept only the first 4095 characters — a truncated
  deep-paren line left `repl_scan_depth` permanently positive, so every
  later entry was swallowed as a continuation until EOF and the process
  exited 0. It now appends straight into the `repl_line` string_builder
  with no length cap; a 5000-deep 10001-char one-liner gets the normal
  per-entry "expression nesting too deep" rollback and the next entry
  runs, pinned by `tests/repl_giant_entry_fixture.txt` in
  `repl_test`/`repl_test_x64`. The interactive raw-mode editor keeps its
  own 4096 buffer, deliberately.
- **`process_run_bytes`/`process_run_windows_bytes`** (2026-07-25): take
  an explicit `stdin_length`, so a subprocess input containing an
  embedded NUL byte is written in full instead of silently truncating at
  the first `0x00` (`process_run`'s `strlen` measurement — the legacy
  functions are unchanged delegates). Pinned by
  `tests/process_bytes_test.w` (embedded-NUL and >4KB payloads
  round-tripped through `/bin/cat`).
- **attach-mode polish — all four 2026-07-19 review notes** (2026-07-25):
  `at_hold_signal` stores a non-SIGTRAP stop during the
  step-over-breakpoint single step for redelivery on the next resume (in
  both `at_continue` and `at_finish`); the step bail-out messages say
  "stopped" and print the stop location; `frame <non-number>` errors
  with `frame: not a number`; `tools/attach_test.sh` wraps every wdbg
  run in `timeout 30`, counts two distinct breakpoint stops on both
  arches, and the fixture's fixed +7000000 call-site offset lets the
  frame-selection cases assert the caller's `n` differs from frame 0's.
- **protobuf stage-1 hardening — all five 2026-07-19 review notes**
  (2026-07-25): `PB_MAX_DECODE_DEPTH()`/`PB_ERR_DEPTH_EXCEEDED` depth
  cap (attacker input could previously overflow the stack), proto3
  last-one-wins for duplicate strings/bytes + recursive MERGE for
  duplicate submessages, `pb_free_decoded` error-path sweep (decode
  errors no longer leak allocations already stored into `out`), varint
  10-continuation-byte reclassification (provably malformed, not
  TRUNCATED), and `pb_skip_or_error` error-kind propagation. Asserted by
  `tests/protobuf_test.w`'s hardening section and
  `tests/protobuf_leak_test.w`'s debug-allocator leak checks.
- **Recursion-depth guards close the silent-`SIGSEGV` parser gaps**
  (2026-07-19 wave plan C task 2h, extended 2026-07-25). Two counters in
  `compiler/tokenizer.w` — `expr_nesting_depth` (limit 1000) and
  `stmt_nesting_depth` (limit 200) — error `expression/statement nesting
  too deep` through the normal `error()` path (works under `--json`,
  REPL recovery unwinds it) and reset at the start of every compile and
  REPL entry. The expression counter later moved to the entry of
  `grammar/unary_expression.w`'s `unary_expression()` — the one function
  every operand-position recursion descends through — plus two
  increments for cycles that recurse *above* the operand level
  (`grammar/conditional_expr.w`'s ternary arms and
  `grammar/expression.w`'s `=`/compound right-hand sides, both measured
  SIGSEGVs before). Fixtures: the `*_nesting_{error,clean}_fixture.w`
  family in `recursion_depth_test`. Relatedly,
  `code_generator/x86.w`'s `ctrl_kind_stack`/`ctrl_val_stack` — fixed
  `int[256]` arrays that genuinely nested control flow could exhaust
  short of any call-stack limit — are now malloc'd growable buffers
  (`ctrl_stack_reserve()`, doubled on push, byte sizes computed with
  `__word_size__`); `deep_nesting_test` (generated by `tools/gen_nesting_fixtures.w`) pins 95 nested fors and
  an 88-for/9-if mix that trapped at `index 256, length 256` on the
  pre-fix compiler.
- **`lib/generator.w`'s coroutine-stack `mmap()` is checked** (2026-07-19,
  wave plan C task 1c): `__w_gen_mmap_failed()` prints
  `generator: out of memory (coroutine stack mmap failed)` and exits 1
  instead of faulting on the unchecked mapping. No fixture (needs real
  memory exhaustion, same precedent as 35ed0f5).
- **`wtest changed A..B` commit-ranged selection** (2026-07-19, wave plan
  C task 4b; issue #251 direction 4b). `changed` treats a single
  positional argument containing `..` as a git revision range: `A..B`,
  three-dot `A...B` (wtest resolves the real merge-base itself), and
  open `A..` ("A versus the worktree" — `wtest_range_expand` builds its
  own `git diff --no-renames --name-only` invocation from the resolved
  endpoints, since git resolves an omitted side to HEAD, never the
  working tree). `--defhash` compares `git show <left>:<path>` against
  `<right>`/worktree, and the deleted-file residue check evaluates
  against the range's right endpoint. An invalid revision is a hard
  error, not a silent fallback. Deliberately not attempted: per-commit
  historical closures (the import graph stays keyed to the current
  worktree — exact for the common case, can only over-select). Tested by
  `tools/wtest_range_e2e.w` (`wtest_range_test`).
- **`wtest --defhash` opt-in selection refinement** (2026-07-19, wave
  plan C task 2g): per changed `.w` path, rule (b) shells out to
  `bin/wv2 defhash` on the worktree copy and on `git show HEAD:<path>`,
  and skips that path's import-closure additions when the recorded
  definition-name set and every hash come back identical — a
  comment/formatting-only edit stops recommending every importer.
  Fails open in every other case (new path, git/defhash error, real
  definition change); rule (a) literals and rule (c) residue mappings
  still apply. Selection without the flag is byte-identical. Tested by
  `tools/wtest_defhash_e2e.w` (`wtest_defhash_test`).
- **Generic/operator defhash coverage + `--closure` map lookup**
  (2026-07-19, wave plan C task 4f): `grammar/generic.w`'s three
  registration points call `defhash_note` over the exact
  `[offset, end)` span already recorded for instantiation re-parsing
  (kinds `generic_function`/`generic_struct`);
  `grammar/operator_overload.w` returns a synthetic
  `"operator<spelling>(<left>, <right>)"` name for `grammar/program.w`
  to note (kind `operator`). The 2g textual pre-check
  (`wtest_defhash_risky_text`) that covered the gap is retired;
  `wtest_defhash_test` gained comment-only/real-edit/rename cases per
  kind. `--closure`'s `defhash_is_known_definition` also moved off its
  linear scan to a `map[char*, int]` existence index populated by
  `defhash_note`. (The direct-return segfault first seen here was the
  `dwarf.w` realloc bug — see the codegen-trio entry below.)
- **wbuildgen path-based target deps: `tool=` and `fixture_group=`**
  (2026-07-19, wave plan C task 2d): `# wbuild: tool=<path>` resolves a
  tool's own `.w` source to the `build.base.json` target that compiles
  it and adds it to a generated target's `"deps"`;
  `# wbuild: fixture_group=<name>` groups several `tests/*_fixture.w`
  files into one generated `bin/wfixture` invocation. Migrated 11 of
  `build_system_next.md`'s bucket K: the 9 wfixture-driven targets
  (`warning_test`, `type_system_error_test`, ...) via `fixture_group=`,
  plus `wvc_e2e_test`/`wexec_remote_cache_test` via bare `tool=`.
  Fixture-group member order is alphabetical by path; verified
  behavior-preserving by diffing generated vs. committed JSON.
- **wexec `PATH` resolution requires the executable bit, and exit-127
  names the unusable candidate** (2026-07-25; diagnostic 2026-07-28).
  `wexec_resolve_program` used to resolve a bare command name to the
  first *readable* file on `PATH` (a non-executable `~/.local/bin/env`
  config file shadowed `/usr/bin/env`, failing with a bare "exit status
  127"). `wexec_candidate_is_executable` (lib/stat.w statx, `mode &
  0111`; a failed stat degrades to the old readable-only answer so the
  darwin/win64 stubs are unchanged) now filters the loop, and
  `wexec_status_127_message` names the readable-but-non-executable
  candidate it skipped and/or the plain nothing-found case. Regression
  steps in `wexec_test` (`tests/wexec/path_xok.json`, driven by
  `tests/wexec/wexec_e2e.w xok`, which puts pid-scoped shadow/real
  directories on `PATH`).
- **`w check --bool-ops` position/chain bugs — all three fixed, including
  the imported-file line-number off-by-one** (2026-07-17, wave 2f; the
  line bug 2026-07-19, wave 1b). (1) A diagnostic inside an imported
  file reported its line +1 high: `compiler/compiler.w`'s `compile_save`
  saved `line_number + 1`, and a paired defect meant the naive fix
  undercounted — `compile_attempt`'s priming read consumed the
  importer's still-pending lookahead newline; fixed by resetting
  `nextc = 0` before the priming read and saving/restoring `nextc` in
  `compile_save` (135/135 imported-file sites shifted by exactly one
  line; pinned by `tests/imported_diagnostic_line_fixture.w` +
  `tests/imported_diagnostic_line_leaf.w`). (2) The reported position
  was wherever the tokenizer's lookahead sat after the whole condition
  parsed, not the `&`/`|` itself — `warn_bool_bitwise_at`
  (`grammar/binary_op.w`) snapshots position when `accept()`'s peek
  recognizes the operator. (3) A same-precedence chain of 3+ terms only
  flagged the first pairing — `bitwise_and_expr`/`bitwise_or_expr` track
  `chain_is_bool`/`chain_is_pure` alongside the running fold, so every
  qualifying pairing gets its own diagnostic
  (`tests/bool_bitwise_chain_fixture.w`).
- **Cross-line call-tail absorption warns** (2026-07-17):
  `postfix_expr`'s call tail warns `call arguments continue from the
  previous line` when its `(` opens on a different line than the
  expression it attaches to (`int b = 2` / `(a + b)++` no longer
  silently merges into `2(a + b)` with no diagnostic; still non-breaking
  — a same-line-only hard rule stays a future decision). Fixtures:
  `tests/cross_line_call_warning_fixture.w`,
  `tests/cross_line_call_increment_fixture.w`. **Decided** (2026-12):
  a `(` that opens its line at the statement's own indentation (or left
  of it) now starts the next statement in both front ends
  (`newline_starts_statement`, `compiler/tokenizer.w`), so `(*p).x = 1`
  after any line is its own statement; only a deeper-indented `(` line
  is still absorbed, with the warning (`tests/expression_statement_paren_test.w`).
- **The `string_free(b); free(b)` "REPL heap corruption" root-caused as
  a plain double free** (workaround 2026-07-16, root cause 2026-07-18,
  `docs/projects/repl_allocator_interaction.md`): `string_free(b)`
  already frees `b` itself, and `lib/memory_freelist.w` has no
  double-free detection, so the second `free()` corrupts that size
  class's free list into a permanent self-loop — no REPL/JIT dependency
  at all (reproduced standalone with raw `malloc`/`free`). The doc
  covers why the earlier ~40-program bisection looked REPL-specific and
  recommends `W_DEBUG_ALLOC=1` for catching this class of bug rather
  than hardening the production allocator under a timebox. `repl.w`'s
  call sites use the `b.data`-ownership-transfer idiom.
- **`-v -v` debug-trace caveat** (2026-07-25 residue of the `-v` flag
  work, recorded here for future flag design): the `verbosity >= 1`
  internal traces run to completion but are a ~45k-line developer-only
  firehose for a hello-world; nothing distinguishes trace lines from
  real diagnostics, and several print to stdout. Fine for level >= 1; do
  not move anything user-facing onto those levels without a sweep.
- **wbuildgen directive gaps: arch-only targets, `.w` data deps, cache
  inputs, ambiguity errors** (2026-07-25, `tools/wbuildgen.w`). Four
  logged gaps closed at once. (1) `# wbuild: arch_only=<arch>` (x64,
  arm64, win64, arm64_darwin) marks a source as existing for one
  non-default arch only: the single generated target keeps the
  basename-derived (or `name=`-overridden) name but compiles with
  `<arch>`, and no default 32-bit twin is generated at all — combining
  it with the `x64`/`arch=` twin flags, `name=`/`argv=` variant pairs,
  or `extra_compile=` (all default-arch shapes) is an error. Migrated
  from `build.base.json`: `x64_test`, `x64_float_test`,
  `x64_fmath64_test`, `x64_ndarray64_test`, `x64_int64_test`,
  `x64_map_float64_test` (plain `arch_only=x64`), plus
  `graphics_gl_smoke_test` and `extern_alias_test_x64` (`name=` +
  `arch_only=x64`, their sources dropped from `generate.exclude`);
  `float_abi_test_x64` stays hand-written — it bundles three sources'
  compile+run pairs, the still-open aggregate gap. (2) `deps=` now
  accepts a `.w` value: a W file the test reads as run-time text
  rather than importing (`asm_stubs_test.w`'s
  `code_generator/{x86,x64,arm64}_asm.w` via `asm_stub_check`), which
  the import closure cannot see; `asm_stubs_test` migrated on the
  spot. (3) Every generated compile+run target (variants included) now
  declares wexec cache `"inputs"` (source + `deps=` data) and, when
  the compile is expected to succeed, `"outputs"` (the binary) — the
  exact shape wexec's direct-file mode synthesizes, so `bin/wexec`'s
  deps-driven keys supply the per-arch import closure at build time
  and nothing about the closure is baked into `build.json`. Before,
  all ~430 generated targets were silent FORCE targets
  (`--explain-cache` on the old manifest: "not cacheable: FORCE-style
  target"); now a second `./wbuild <generated_test>` with nothing
  changed is a cache hit. Fixture-group targets stay FORCE by design
  (their members' closures are invisible to wexec's compile-root
  scan). (4) Two silent no-ops are hard generator errors: a source
  carrying inline `# wbuild:` lines alongside a `.w.wbuild` sidecar
  (the sidecar used to silently win), and a `*_fixture.w` carrying
  non-`fixture_group` directives without `fixture_group=` (the
  directives used to be silently unhonored). Coverage:
  `tests/wbuild_arch_only_test.w` end-to-end through the real
  manifest, and `tests/wbuildgen_directive_errors_test.w` driving
  `bin/wbuildgen` over throwaway scratch trees (the `wvc_e2e_test.w`
  pattern) for the error paths and generated-JSON shape.
- **Same-file forward-call prototype hint** (2026-07-25): `Cannot find
  symbol: 'callee'` on a call to a function defined further down the
  same file now appends `: declared later in this file -- forward-
  declare it with a prototype ('type callee(params);') before this
  point`. The single-pass architecture has no pre-registered
  signatures, so `sym_not_found_error` (`compiler/symbol_table.w`,
  shared with the device-mode lookup in `grammar/kernel_decl.w`) runs a
  cheap lookahead scan over the rest of the current input file for the
  name as a whole word followed by `(` on a column-0 line — function
  bodies are tab-indented, so only a top-level definition or prototype
  can match, and a genuinely missing name (typo, missing import) keeps
  the bare message. The scan consumes the remaining input, which is
  safe because `error()` exits right after; under REPL recovery
  (`error()` longjmps back to the prompt) the scan is skipped and the
  plain message kept. A later *generic* definition (`name[T](...)`)
  deliberately does not match: a prototype would not fix that call —
  explicit `name[type](...)` instantiation is required. Fixtures:
  `tests/forward_call_hint_fixture.w` /
  `tests/forward_call_no_hint_fixture.w` (`forward_call_hint_test`,
  `bin/wfixture`).
- **Called-but-bodiless prototypes are a compile error** (2026-10-15):
  a prototype that is called or address-taken but never given a body
  used to compile silently and segfault at the call; a full compile
  (any target) now fails with `function 'name' is declared but never
  defined` at the prototype (`undefined_function_check`,
  `compiler/compiler.w`). Unreferenced prototypes stay legal, and
  `w check`/`symbols`/`deps` stay lenient on purpose: they analyze one
  file at a time, where a module may prototype functions only the
  program's entry file imports. Every offender is reported before the
  compile fails. `_main` is exempt: the win64/wasm runtime entries call
  it, but `entry_symbol` only selects them when it is defined. Fixtures:
  `tests/undefined_prototype_{call,addr}_fixture.w`
  (`undefined_prototype_test`) and `tests/prototype_unused_test.w`.
- **`-v`/`--verbose` driver flag, and the c_import skip notice it
  surfaces** (2026-07-25): `w [-v|--verbose] file.w` (also accepted by
  `w check` among its leading flags, and anywhere in the argument list
  — a pre-scan in `link_impl` applies it before any root compiles)
  raises `verbosity` from its quiet `-1` default to 0: the per-import
  `compiling`/`back to` banners plus the previously-unreachable
  `ci_skip_extern_function` notice (`libs/extras/c_import/importer.w`),
  which now prints `note: c_import skipped '<name>': <reason>` for
  every extern declaration the FFI cannot represent. Severity decision:
  the notice is a plain informational note on stderr, deliberately NOT
  `warning()` (its pre-flag dead-code form) — skipping is expected
  behavior, and a warning would make `-v --strict` fail every build
  whose headers contain any unrepresentable declaration; it also stays
  out of the `--json` NDJSON stream for the same reason. Repeated flags
  (`-v -v`, ...) reach the developer debug-trace levels (1, 2). The
  misplaced per-declaration trace in `grammar/variable_declaration.w`
  moved from level 0 to level 1 with its siblings, and `compile_save`'s
  cold-start "back to" banner no longer faults on the null `filename`
  of the auto-import closure. Test: `c_import_verbose_note_test`
  (`tests/c_import_skip_note_fixture.{w,h}`) asserts the note appears
  under `-v`, is silent without it, and that `-v --strict` still
  succeeds.
- **Unrecognized options: detected up front, and a real NDJSON record
  under `--json`** (2026-07-25): `link_impl` now validates the whole
  argument list before compiling any root (`w huge.w --nope` used to
  report the typo only after `huge.w` fully compiled), sharing one
  recognizer (`link_option_recognized`) with the positional flag loop.
  Under `check --json`, `unrecognized_option_error` emits the standard
  diagnostic record shape — `{"file": "<command-line>", "line": 0,
  "column": 0, "severity": "error", "message": "unrecognized option:
  '<arg>'", "token": "<arg>", "arch": ...}` — instead of raw stderr, so
  NDJSON consumers see the failure as data. `unrecognized_option_test`
  pins both (a `reject_stderr: "compiling ..."` step proves the
  pre-scan fires first).

- **The "context-dependent codegen bug" trio: root-caused, fixed, and
  closed** (closed 2026-07-25; fix landed 2026-07-19 in f13ab7f, swept
  in 956660d). Three separately-logged HIGH-care sightings — wave 4a's
  "a local cached across a conditional in `debugger/attach.w`'s
  `at_step_prepare` corrupts the x64-executing compiler's heap during
  `verify_x64`'s `build_x64` step", wave 4f's "`return name in
  defhash_name_index` as a direct return-expression segfaults
  `bin/wv2_64` self-hosting w.w", and the arm64 self-host stage-2
  "Failed to find a _main() function" regression — were one bug, and
  never a codegen/register-allocation defect at all:
  `code_generator/dwarf.w`'s `debug_local_note` grew
  `debug_local_names` (word-sized pointer slots) with the parallel
  4-byte-int arrays' realloc sizes, so on a 64-bit-pointer host the
  doubled buffer was half the needed length and `save_ptr` corrupted
  the freelist heap once a single compile recorded more than 4096
  locals. The trigger was that global locals-count threshold — which is
  why the crashes tracked total source growth rather than local code
  shape, why every isolated repro failed to reproduce, and why the
  symptom was ASLR-sensitive. Found with `W_DEBUG_ALLOC=1` (reports the
  realloc oldlen mismatch directly — the tool to reach for on any
  future crash of this shape); 956660d swept the same width bug in
  `code_generator/wasm.w`'s `wasm_func_names`. Both source workarounds
  are now removed (2026-07-25): `at_step_prepare` caches
  `int pcv = dbg_reg_pc()` again, and `defhash_is_known_definition`
  (`compiler/compiler.w`) returns `name in defhash_name_index`
  directly — gated by `./wbuild verify` plus five consecutive fresh
  `./wbuild verify_x64` runs. The arm64 sighting is expected-fixed but
  unconfirmed pending a qemu-aarch64 host.
- **`wtest changed`: a second revision-range argument is an argument
  error** (2026-07-25): it used to be silently treated as a
  changed-file path, match nothing, and fall to the `tests`-umbrella
  catch-all. Now `wtest: error: only one revision range argument is
  allowed, got a second: <arg>` and exit 1, pinned by a
  `tools/wtest_range_e2e.w` case. `tools/test_map.w`.
- **`lib/args.w` boolean flags no longer swallow the next positional**
  (2026-07-19, wave plan C task 1e): `args_declare_bool(name)` marks a
  flag presence-only so `args_is_positional`/`args_value` stop treating
  its bare form as consuming the following token, and
  `args_has_bool_flag(name)` declares-and-tests in one call;
  `tools/stat.w` (`-f`/`--nofollow`) and `tools/readlink.w` (`-n`) use
  it instead of their previous hand-rolled argv walks. `lib/args.w`.
- **`bin/wfixture` arch-selector directive** (2026-07-19): a
  `# wfixture: <selector>` header line (e.g. `# wfixture: x64`) inserts
  `<selector>` into the compiler argv between the compiler path and the
  fixture path, so a fixture that only reproduces under a non-default
  target (`bin/wv2 x64 ...`) can single-source its expectations again
  instead of falling back to a hand-written `expect_fail`/`expect_stderr`
  `build.base.json` step. Does not itself count toward a fixture's
  required directive count — an expect_stderr/reject_stderr/expect_fail
  is still needed to assert anything. Payoff: `cuda_diagnostics_test`'s
  13 hand-written x64-gated gpu/atomics/launch diagnostic steps all
  migrated into their fixtures' own headers (`tests/gpu_call_error_fixture.w`
  and 12 siblings), leaving one `bin/wfixture` invocation over 15
  fixtures; `tests/gpu_x64_required_fixture.w` (no selector — it asserts
  the *default* 32-bit target's gate error) and the migrated fixtures
  together exercise both directions of the mechanism.
  `tools/wfixture.w`.
- **`wexec` single-writer lock on its managed `bin/` directory**
  (2026-07-19, wave 1f): fixes "Two `./wbuild`/`wexec` invocations
  racing in the same worktree corrupt each other's build with no useful
  diagnostic" (a backgrounded `./wbuild test_changed` still compiling
  when a foreground `./wbuild verify` starts in the same worktree used
  to die with a bare "could not open output file" — both processes
  writing/executing the same `bin/wv2`). `main()` now takes an advisory
  lock (`bin/.wexec_lock`, `O_CREAT|O_EXCL`, own pid written inside)
  before running any requested target's steps; a losing invocation reads
  the pid back, and if `kill(pid, 0)` says it's dead (crash, SIGKILL, or
  a direct `exit()` that bypassed `defer`) reclaims the stale lock and
  retries once, otherwise prints `wexec: another build is running in
  this directory (pid N); remove bin/.wexec_lock if stale` and exits 1.
  Scoped per `bin/` directory (relative to cwd), not global. wexec's own
  test harness (`wexec_test` and friends) runs nested `bin/wexec`
  invocations against that same `bin/` as steps of an outer,
  already-locked wexec; the outer process marks `WEXEC_LOCK_HELD=1` in
  the environment on acquire (inherited through `execve`, transitively,
  even through intermediate programs like `bin/wtest`'s own `--run`), so
  a nested wexec sees the marker and skips locking, trusting the
  ancestor. `--list`/`--explain-cache`/`--trace` return before the lock
  is ever taken (out of scope: no steps run, or, for `--trace`, a
  separate manual audit path). Covered by `wexec_lock_test`
  (`tests/wexec/wexec_e2e.w.wbuild`; `tests/wexec/lock_scratch.json`),
  which plants a manually-created live/stale pid lock file to stand in
  for a real second concurrent process rather than racing a real
  backgrounded build (which would be flaky to assert against). Its W
  driver (`tests/wexec/wexec_e2e.w lock`, replacing the old
  `sh -c "unset WEXEC_LOCK_HELD; ..."` steps, issue #323) spawns each
  nested `bin/wexec` with `WEXEC_LOCK_HELD` removed from a copied
  environment and `WEXEC_LOCK_FILE` pointed at a pid-scoped scratch
  path, so they exercise a fresh, non-reentrant acquire instead of
  inheriting the outer test-runner's own lock marker. Design:
  `docs/projects/wexec.md`'s "Locking" section; block comment above `wexec_lock_file` in
  `tools/wexec.w`.
- Portable `lib/stat.w` + Linux `statx`/`chmod`/`utimensat`/`readlink`/
  `symlink` wrappers in `lib/__arch__/{x86,x64,arm64}/syscalls.w`
  (2026-07-19): `file_stat_path` / `file_lstat_path`, mode predicates,
  and thin `file_chmod` / `file_touch` / `file_readlink` helpers.
  `libs/extras/vcs/index.w` now uses `file_stat_path` instead of the
  VCS-scoped `vcs_statx`. Dogfooded by `tools/{stat,chmod,touch,readlink}.w`
  and `stat_test` / `unix_tools_test`. Darwin/win64/wasm stubs return -1.
- Unix metadata/process primitives for wunix (2026-07-19): explicit
  `file_utimens`, `file_chown`/`file_lchown` (`fchownat`),
  `lib/passwd.w` (`/etc/passwd`+`/etc/group`, no NSS), and
  `process_wait_any` for `xargs -P`-style pools. Design:
  `docs/projects/unix_primitives.md`.
- **`wv2 defhash [--closure] <file.w>...`** (2026-07-18, issue #251
  D4a): emits one NDJSON record per top-level definition (function,
  global, struct/union/enum, type alias, generic function, generic
  struct, operator overload) declared directly in the root file(s) —
  `{"file", "name", "kind", "hash", "refs"}` — with `hash` a sha256 over
  the definition's own token stream (whitespace/comments excluded, so
  reformatting leaves it unchanged) and `refs` the other recorded
  definitions it references; `--closure` widens scope to the whole
  compiled program (matching `deps`'s closure). Generic and operator
  coverage shipped 2026-07-19 (wave plan C task 4f) — see the
  generic/operator defhash status entry above for the full writeup,
  including the `--closure` name lookup's map-based rewrite and the
  coverage-completion cleanup in `bin/wtest`'s `--defhash` consumer.
  Known limitations:
  `refs` is a token-text match against the definition-name set, not real
  scope resolution (a field/enum-constant name collision or a shadowing
  local reads as a false positive — documented in `defhash_main`'s doc
  comment, accepted as out of D4a's scope); an operator overload's
  synthetic name is never itself a `refs` target (operators are invoked
  through their token, `a + b`, not by name). See `ai_tooling_next_steps.md`
  for the remaining open items.
- **Compiler-wide silent-exit-1 audit (2026-07-18).** Every
  `error(...)` call site funnels through `warning()`/`error()` in
  `compiler/tokenizer.w`, which always prints before exiting; a
  systematic review confirmed all 312 sites (not the ~95 this doc's
  "Current state" section originally estimated) are safe by
  construction, along with every direct `exit()`/`asserts()` call and
  driver-path syscall (`open`/`read`/`write`/`getcwd`/`mmap`) in the
  compile/link/deps/symbols paths. One new gap found and fixed:
  `lib/memory_debug.w`'s `debug_tbl_ensure_capacity()` had 5 unchecked
  bookkeeping-table `mmap()` calls (opt-in debug allocator only), now
  guarded by `debug_tbl_mmap_failed()` with a clear message before
  `exit(1)`. Remaining residue (`getchar()`'s read-error/EOF
  conflation, `lib/generator.w`'s unchecked coroutine-stack `mmap()`,
  unbounded parser recursion, an unrecognized-CLI-flag UX nit, and the
  c_import/preprocessor `diag_part` migration gap) is tracked in
  `ai_tooling_next_steps.md`/the active wave plan. The original
  2026-07-09 darwin-seed silent-exit report itself remains
  unreproduced — most likely explained by the seed-generation skew the
  single-tag `SEEDS` pin (`CLAUDE.md` "Seed promotion") was written to
  eliminate — but confirming it needs the specific stale, unarchived
  `w_darwin` seed from that date, which no longer exists in any
  accessible form.
- **c_import/preprocessor `diag_part` migration (2026-07-19, wave plan
  C task 3d)**, closing the gap the audit above tracked. All 6 sites
  that composed a diagnostic from raw `print_error(...)` fragments
  before calling `error(c"")`/`error(c"'")` — `libs/extras/c_import/
  importer.w`'s `ci_lookup_type` (unsupported C type) and
  `ci_skip_extern_function` (skipped-extern warning), and
  `libs/extras/c_preprocessor/{pp_directives,pp_macro}.w`'s
  include-not-found, `#error`, could-not-read, and invalid-token-paste
  errors — bypassed the JSON funnel: `print_error` always writes
  straight to stderr, so `--json` mode's NDJSON `message` field only
  ever got the final fragment passed to `error()`/`warning()` (verified
  against the pre-migration binary: `""` for three sites, `"'"` for
  `ci_lookup_type`) while the human-readable text landed on stderr
  as before. Migrated every fragment to `diag_part(...)`, which routes
  through the same accumulator `warning()`/`error()` already flush; a
  differential run of the pre- and post-migration compiler over
  crafted repro headers confirms human-mode stderr is byte-identical
  and the JSON `message` now carries the full composed text. Two
  residues logged in `ai_tooling_next_steps.md` rather than fixed here:
  `ci_skip_extern_function`'s warning is gated on `verbosity >= 1`,
  which nothing in the compiler/REPL/`wdbg` ever raises above the `-1`
  every entry point sets it to (dead code pending a `-v` flag), and
  `cpp_preprocess_file_into`'s could-not-read path is a TOCTOU window
  between an existence check and the real read that this sandbox
  cannot trigger deterministically (root bypasses permission bits).
- **`itoa(INT_MIN)`/`intstrlen(INT_MIN)` fixes (2026-07-17).** Both
  pre-negated their input before extracting digits, which overflows
  back to the same negative value for `INT_MIN` in two's complement, so
  the digit loop never ran; fixed by extracting digits from the
  (possibly negative) value directly. `itoa`'s buffer also grew from 16
  to 24 bytes (a 64-bit `INT_MIN` string is 21 bytes with the NUL).
  Covered by `test_itoa_int_min`/`test_intstrlen_int_min` in
  `lib/lib_test.w` (both word sizes via the file's `# wbuild: x64`
  twin).
- **`stream_peek_byte` 0xFF masking (2026-07-17).** `lib/stream.w`'s
  `stream_peek_byte` sign-extended raw bytes, so 0xFF collided with the
  `-1` EOF sentinel and truncated `stream_read_byte`/`stream_read_line`/
  `file_read_text`/`file_read_lines` at the first 0xFF byte; fixed by
  masking (`& 255`). Covered by `stream_binary_test`.
- **`wexec --explain-cache <target>`** and **`wexec --list --json`**
  (2026-07-17): two read-only introspection surfaces on `tools/wexec.w`.
  `--explain-cache` states, without running anything, whether a target
  can ever get a cache key — does it declare `"inputs"`, and does every
  dependency, transitively, also declare `"inputs"` (the same
  `wexec_keys` gate `wexec_cache_key` checks one dependency layer at a
  time)? — and names the specific dependency, and the chain down to it,
  that breaks caching for everything downstream: the documented
  silent-permanent-miss trap where a `deps: [...]` entry without its
  own `"inputs"` disables caching with no diagnostic. `--list --json`
  prints one NDJSON object per target — `name`, `step_count`, `deps`,
  `compile_roots`, `shells_out`, `generate_exclude` — instead of bare
  `--list`'s newline-separated names, which is unchanged. Covered by
  new `wexec_test` cases (`tests/wexec/explain_cache.json`,
  `tests/wexec/list_json.json`).
- `w check` usability triple (2026-07-16): command-line roots dedupe
  against the import registry (multi-root `check w.w
  compiler/compiler.w` and auto-imported-runtime roots like
  `lib/stack_trace.w` no longer report bogus `symbol redefined`);
  check mode drops the `_main` requirement on every backend, so
  main-less library modules check standalone; compiler-internal roots
  (compiler/, grammar/, code_generator/, debugger/) substitute `w.w`
  with a `check: <file> is compiler-internal; checking w.w` stderr
  note. Covered by `check_roots_test`.
- `wexec --keep-going` + early-stop visibility (2026-07-16): failures
  no longer silently cancel umbrella runs — independent subgraphs keep
  running, dependents report as skipped with a summary, and default
  fail-fast mode prints `wexec: stopped early after failure: N of M
  targets not attempted`. Covered by `wexec_keep_going_test`.
- `wtest` empty-selection visibility + focused leaf selection
  (2026-07-16): empty selections print `wtest: 0 targets selected` on
  stderr; `./wbuild test_changed` falls back to the origin/main
  merge-base diff on a clean tree.
  Covered by `wtest_map_test`/`wtest_run_test`.
- `lib.assert` standalone import fix (2026-07-16): lib/assert.w
  imports lib.lib for the printers it calls; pinned by
  `assert_standalone_test`.
- Import lines accept trailing `#` comments; mid-line tabs are owned by
  the w.pg surface via an opt-in `inline_tabs` skip token (2026-07-16):
  pinned by `import_test`, `midline_tab_test`, and the PG parser tests.
- Literal width guards (2026-07-13, extended 2026-07-16): a hex or
  binary literal with more than 32 significant bits (leading zeros
  don't count) is a compile error instead of silently wrapping
  (`int_literal_width_check()`, `grammar/int_literal.w`) — previously
  the tokenizer kept only a rolling 32-bit window of a literal's
  digits, so on x64 `0x7ff0000000000000` parsed to `0` and
  `0x000fffffffffffff` parsed to `0xffffffffffffffff` with no
  diagnostic. Decimal literals get the same guard
  (`int_literal_decimal_check()`: more than 10 significant digits, or
  exactly 10 comparing above 4294967295, is the same compile error).
  The sweep for newly-rejected literals caught a real casualty: the
  win64 FILETIME epoch offset `11644473600` in
  `lib/__arch__/win64/syscalls.w` had been silently wrapping — win64
  `linux_time()` returned garbage — and is now computed at runtime.
  Covered by `int_literal_width_test`, `tests/int_literal_bounds_test.w`,
  and `tests/warning_clean_fixture.w` (pins the still-legal wide
  spellings).
- `wtest changed --run` (2026-07-16): after printing the selection,
  `wtest` can spawn `bin/wexec` itself with that target list
  (inheriting stdio so build output streams live) and exit with its
  status, instead of a caller piping through `./wbuild test_changed`'s
  `xargs -r ./wbuild`. A companion `-f manifest.json` flag overrides
  the manifest for both selection and, under `--run`, execution — used
  to test `--run` in isolation (`wtest_run_test`,
  `tests/wtest/run_fixture.json`) without recursing through the live
  manifest. `tools/test_map.w`.
- `.txt` doc-only filter no longer swallows runtime fixture data
  (2026-07-16, issue #171): `wtest_doc_only` in `tools/test_map.w`
  treated every `*.txt` path as documentation, so
  `tests/asm/corpus_{x86,x64,arm64}.txt` never reached the `tests/asm/`
  residue rule and `wtest changed` selected nothing for a corpus-only
  change; fixed by excluding `tests/asm/` before the extension check,
  pinned by a `wtest_map_test` case.
- Direct-file UX (2026-07-16, issue #323 stage 1): `./wbuild [selector]
  path/to/file.w` and `bin/wtest for path/... [--run]` now work without
  a `build.json` entry — `wexec` resolves the file to the manifest
  target that already compiles it, or synthesizes a throwaway
  compile(+run, for `*_test.w`) target with the same content-hash
  caching every other cacheable target gets; `wtest for` mirrors
  `changed`'s selection with paths as required positional args instead
  of an optional stdin list. See `tools/wexec.w`'s "Direct-file UX"
  section and `docs/projects/build_system_next.md`'s stage-1 inventory
  for the remaining shell-script/hand-written-target migration roadmap
  (stage 2, not yet scheduled).
- `parser_generator_w_test` batching (2026-07-12, extended 2026-07-16):
  `test_parse_all_tracked_w_files` parsed every tracked `.w` file in
  one process, retaining every AST, so the 32-bit gate segfaulted once
  tracked source crossed ~3.7MB; `tools/parser_generator_w_batches.sh`
  reruns the test binary once per 150-file slice of the manifest,
  bounding memory at batch size (~21s total) rather than freeing
  per-file (which was correct but turned the gate into a 90-CPU-minute
  crawl under the first-fit allocator's quadratic free/malloc
  behavior). That allocator residual is itself fixed by issue #322
  (2026-07-16): `lib/memory_freelist.w` now uses 41 segregated
  size-class bins with O(1) free, so the batching is a memory bound
  only, no longer a speed workaround.
- **`wtest changed` cold-cache progress note** (2026-07-16): the first
  `changed` invocation to touch an import closure after a build (or a
  large merge) prints a `wtest: building import-closure cache...` line
  to stderr before the `bin/wv2 deps` shell-outs that can otherwise
  take minutes on a big tree with nothing printed — previously
  indistinguishable from a hang. A warm cache stays silent.
  `tools/test_map.w`. Extended (2026-07-28): the banner now carries the
  outstanding root count and says "several minutes" (the old "~35s"/"a
  minute" figures were stale for this tree — callers killed the build
  at the default 2-minute tool timeout), one
  `wtest: import-closure cache: K/N roots computed` progress line
  follows every 20 roots, and `bin/.wtest_deps_cache` is checkpointed
  at each progress line so an interrupted first run resumes from the
  last checkpoint instead of restarting (cache entries validate
  individually). Same date: `--defhash` on a stdin-piped path list now
  warns on stderr when piped paths are committed-clean vs HEAD — the
  `git diff --name-only main..HEAD | wtest changed --defhash`
  after-committing footgun, where every path reads unchanged against
  the worktree and closure selection silently skips — suggesting the
  ranged form `wtest changed A..B --defhash`; stdout selection is
  byte-identical, positional paths and ranged runs never warn.
- **`./wbuild test_changed` flag forwarding + `wtest --available`**
  (2026-07-16): flags after `test_changed` (e.g. `--keep-going`) now
  reach the final `./wbuild` invocation instead of being swallowed by
  the hard-coded `xargs -r ./wbuild` pipeline. `bin/wtest` also gained
  an opt-in `--available` flag that drops selected targets whose runner
  (`qemu-aarch64-static`, `wine`/`wine64`, a `tools/mac/` script) is not
  present on the host, printing a `wtest: dropped N unavailable
  target(s) (<reason>)` line per reason; `./wbuild test_changed` passes
  `--available` by default, so a printed selection is runnable as-is.
  `tools/test_map.w`, `wbuild`; pinned by `wtest_map_test` cases.
- **`wtest_map_check` `noorder` opt-out** (2026-07-16): a `-f`
  fixture-manifest case can add a `noorder` line to skip the checker's
  implicit "selected names are real `build.json` targets, in
  `build.json`'s relative order" properties, so a fixture-only case can
  use self-descriptive target names instead of being forced to reuse
  real ones. `tools/wtest_map_check.w`.
- **`wexec --ordered-output`** (2026-07-16): under `-j` > 1, buffers
  each target's whole captured stdout/stderr and prints it as one
  atomic block headed by `wexec: --- <target> ---` in completion order,
  instead of the default start-order live streaming that could
  interleave a finished target's output next to an unrelated target's
  failure and misattribute the failure during fixture debugging.
  Default (streaming) output is unchanged; composes with
  `--keep-going`. `tools/wexec.w`.
- **`w check --imports`** (2026-07-16): opt-in warning for the
  transitive-import-reliance failure class (#145, #147) — an
  unqualified identifier that resolves to a global symbol whose
  declaring module is neither the referencing file itself, one of its
  direct imports, nor the auto-imported container-runtime closure now
  warns `symbol 'X' resolves through a transitive import (defined in
  '<module>'); import it directly`. Off by default, so plain
  `check`/build output is unchanged. `compiler/compiler.w`,
  `grammar/import_statement.w`, `compiler/symbol_table.w`; covered by
  `check_imports_test`.
- `--quiet` flag (2026-07-10): `w check --json --quiet file.w` (and any
  other invocation carrying `--quiet`) suppresses the non-diagnostic
  stderr chatter — the per-file `compiling '...'` banner, the
  `Compiling in <target> mode` banner, and the
  `using filename as path directly:` notice — so hook/LSP/MCP consumers
  get pure NDJSON on stdout and an empty stderr on clean files.
  Diagnostics are never suppressed. Covered by `check_json_test`.
- Bit-31 literal warning (2026-07-10, #249 stage 5): a hex or binary
  literal with bit 31 set warns
  (`integer literal has bit 31 set and sign-extends to a negative int
  on every target; use cast(int, ...) if the bit pattern is intended`)
  at the literal, since it sign-extends into the word-sized `int` on
  every target (`0xffffffff` is `-1` even on x64). `cast(T, ...)`
  operands are exempt — `cast(int, 0xd503201f)` is the idiom for an
  intentional 32-bit pattern (used by `libs/asm/arm64_*.w` and the
  float-bits tests). Covered by `warning_test`
  (`tests/bit31_literal_warning_fixture.w`).
- Bool-bitwise condition hint (2026-07-10, widened default 2026-07-17):
  `|`/`&` joining two bool-typed or comparison-result operands inside an
  if/while condition warns by default
  (`bitwise '|' on bool operands in a condition does not short-circuit;
  did you mean '||'?`, same shape for `&`/`&&`) whenever both operands
  are call-free — that is exactly the subset where converting to
  `&&`/`||` is semantics-preserving, since short-circuiting a
  call-containing operand could skip a call the current `&`/`|` code
  always executes. Call purity is tracked with a global call counter
  (`emitted_call_count`, bumped by `code_generator/x86.w`'s `call_eax`
  and `code_generator/ffi.w`'s `emit_ffi_call_inline`) snapshotted
  around each operand's parse (`grammar/binary_op.w`'s
  `operand_is_pure`). `w check --bool-ops` is now the narrower
  "also report call-containing joins" superset (2026-07-10 through
  2026-07-17 it gated the comparison-result widening itself; the
  wave-2 mechanical sweep converted every side-effect-free site
  tree-wide, so that gate became the unconditional default). A
  same-precedence chain of 3+ terms now gets a diagnostic per
  qualifying pairing, and every diagnostic's line/column point at the
  `&`/`|` operator itself rather than wherever the tokenizer's
  lookahead lands once the whole condition finishes parsing. Covered by
  `warning_test` (`tests/bool_bitwise_warning_fixture.w`,
  `tests/bool_bitwise_chain_fixture.w`) and `check_bool_ops_test`
  (`tests/bool_ops_warn_fixture.w`, `tests/bool_ops_clean_fixture.w`).
- Missing-file diagnostics (2026-07-10, #190): the compiler's
  file-not-found path no longer serializes a freed path buffer — the
  garbled `check --json` `file` field and the garbled
  "abandoning search in" stderr are gone. Top-level inputs (command
  line, REPL/wdbg targets) fail fast with `no such file: '<path>'`
  and no upward directory walk; a failed import search reports one
  `cannot locate '<module path>'` line pointing at the importing
  file's import statement, with the per-directory retry spam moved
  behind `verbosity >= 1`. Covered by `missing_file_test`.
- Manifest generation for conventional test targets (2026-07-10):
  `build.json` is now generated (still committed) by `tools/wbuildgen.w`
  from the hand-maintained `build.base.json` plus every `*_test.w`
  source under tests/, lib/, structures/, graphics/, libs/ and tools/
  (a `# wbuild: x64` directive in the source adds the 64-bit twin), so
  adding a plain test is creating one file and running
  `./wbuild manifest` instead of hand-editing a 3000-line manifest.
  `./wbuild manifest_check` (a `tests` member, following
  `metadata_check`) fails on drift, and `bin/wtest` maps
  `build.base.json`, `tools/wbuildgen.w` and every `*_test.w` change to
  that gate. Design: the "Manifest generation" section of
  `docs/projects/wexec.md`.
- Array-to-pointer decay (2026-07-10): passing a fixed array or slice
  where a `T*` (or `void*`) parameter, assignment, initializer, return,
  container key/element, membership key, or switch case expects a pointer
  now passes the descriptor's data pointer, matching C decay semantics
  (`type_decays_to_pointer` in `compiler/type_table.w`, decay emission in
  `coerce()`), instead of warning and emitting the descriptor's own
  address — which let callees overwrite the {data-pointer, length} header
  (the #113 corruption). Covered by `array_decay_test` /
  `array_decay_64_test`. Three narrower edge cases were consciously left
  out (C-variadic tails, `cast(int, arr)` vs `cast(char*, arr)`, and one
  arm of a conditional expression) — none corrupt memory, tracked in
  issue #229.

The MVP described here has landed:

- `w check [--json]` compiles to `/dev/null` and emits NDJSON diagnostics
  in JSON mode while keeping default human diagnostics byte-compatible.
- `tools/test_map.w` builds to `bin/wtest`; `wtest changed` and
  `./wbuild test_changed` map changed paths to focused build targets.
- `bin/wtest`'s target registry is parsed from `build.json` at startup
  (manifest order, catch-all `tests` forced last), replacing the
  hand-maintained list in `wtest_init_targets()` that silently drifted
  when a target was added only to the manifest (July 2026).
- `tools/mcp/w_toolchain_mcp.w` builds to `bin/wmcp`, a W-native stdio MCP
  server registered by `.cursor/mcp.json`. (It began life as stdlib-only
  Python and was ported to W once `lib/process.w` landed.)
- README agent tooling guidance and regression targets (`check_json_test`,
  `wtest_map_test`, `mcp_test`) are wired into `./wbuild tests`.
- `tools/wfixture.w` builds to `bin/wfixture` (2026-07): pure
  compile-diagnostic fixture targets (`warning_test`,
  `type_system_error_test`, `type_system_warning_test`,
  `array_error_test`, `buffer_field_assign_test`) single-source their
  frozen message text as `# expect_stderr:` / `# reject_stderr:` /
  `# expect_fail` directives in the fixture headers, LLVM-lit style,
  instead of `expect_stderr` fields on `build.json` steps; substring
  semantics match wexec's exactly. Targets that also run the produced
  binary keep their step-field expectations.
- `lib/testing.w` test discovery is a compiler-synthesized static
  registry (`compiler/test_registry.w`, issue #147): `__w_test_main`
  calls each defined zero-argument `test_*` function in definition
  order, so discovery works on ELF, Mach-O, and PE alike and survives
  stripped binaries. It replaced the ELF section-header walk that
  aborted natively on arm64_darwin ("No symbol table addr") and the
  per-arch `lib/__arch__/*/elf_introspect.w` modules.
- **`w deps [--json]`** (2026-07-10): prints a program's transitive
  import closure — root, imports, auto-imported container runtime —
  one repo-relative path per line (NDJSON `{"file": ...}` records with
  `--json`), by running the `check` front-end and recording every file
  the compiler opens. Asserted by `deps_test`. Default target only,
  like `check`.
- **`wtest changed` selection is manifest-driven** (2026-07-10):
  building on the manifest-parsed registry above, the per-path mapping
  rules themselves now come from `build.json`, which resolved three
  more backlog entries.  *Unmapped paths*: any target whose steps name a
  changed path (fixtures, scripts, data) or whose compile roots'
  import closures (via `bin/wv2 deps`, content-hash-cached in
  `bin/.wtest_deps_cache`) contain a changed `.w` file is selected, so
  e.g. `tools/test_map.w` now maps to `wtest_map_test` instead of the
  full suite. *`.w` diffs → `parser_generator_w_test`* (the PR #151
  escape) and *deleted modules → `metadata_check`* (the #145 escape)
  are blanket residue rules; the remaining residue rules (compiler
  tree → `verify`, `lib/__arch__/`, `graphics/`, c_import machinery,
  run-time fixture data) are documented at the top of
  `tools/test_map.w`.
- **`wtest archs <file>... [--check]`** (2026-07-19, wave plan C task
  3e): closes the "import breaks a different compile target" gap —
  `tools/wexec.w` is compiled three ways (default `x86`, `win64`,
  `arm64_darwin`), and an import that resolves for one arch's `lib/
  __arch__/` tree but not another's (e.g. a `lib.net` call with no
  `lib/__arch__/win64/syscalls.w` counterpart, "Cannot find symbol:
  'sys_socket'") used to compile clean under a plain `w check` and only
  fail at that target's next full build. `wtest archs` enumerates every
  distinct `(arch, root)` pair whose manifest-recorded compile root is
  the file itself or whose `bin/wv2 deps`-computed closure (shared
  cache, `bin/.wtest_deps_cache`) contains it, one line per pair with
  the owning target(s) for context; `--check` additionally runs
  `bin/wv2 [arch] check <root>` per distinct pair (root-deduped, not
  per target) and reports pass/fail, so the break is visible pre-build.
  Root discovery does not filter `wtest_never_emit` targets the way
  `changed`/`for` selection does (that filter is about which targets
  this host can *run*, not which archs exist) and recognizes
  `bin/wv2_darwin` as a compiler program alongside `bin/wv2`/`./w`, so
  `wexec_darwin`'s `arm64_darwin` root — otherwise invisible, since it
  is the only target that compiles a non-`w.w` root with that selector
  through a program other than plain `bin/wv2` — is included.
  `tools/test_map.w`; `wtest_archs_test` (synthetic manifest + a tiny
  `__arch__`-dispatched fixture with no `win64` implementation,
  modeling the incident above at unit-test scale).

The out-of-scope items at the end of this document remain deferred; the
living backlog (deferred items plus friction found while dogfooding) is
`docs/projects/ai_tooling_next_steps.md`, kept current by agents per
`.cursor/rules/ai-tooling-feedback.mdc`.

## Post-MVP: agent-side configuration (implemented)

The MVP built the tools; a follow-up made agents actually reach for them
by committing the agent-facing configuration Cursor reads from the repo:

- **Edit hook**: `.cursor/hooks.json` registers a `postToolUse` command
  hook (`.cursor/hooks/check_after_edit.sh`) that bootstraps
  `tools/hooks/w_check_hook.w` → `bin/whook` and pipes the payload
  through. After any agent edit to a `.w` file the hook runs
  `./bin/wv2 check --json` and emits
  `{"additional_context": "<diagnostics>"}`, so the agent sees compiler
  feedback without being asked. Compiler-tree modules are checked through
  `w.w` (they do not compile standalone), `*fixture*` paths are skipped
  (their diagnostics are intentional), non-edit tools and non-`.w` paths
  produce `{}`, and every failure path fails open. `postToolUse` is used
  rather than `afterFileEdit` because only the former has a documented
  context-injection output field, and both run in Cloud Agents.
  Asserted by `hook_test` (`build.json`, in the `tests`
  umbrella; `tools/hooks/`, `.cursor/hooks*` map to it in `wtest`).
- **Skills**: `.cursor/skills/{w-check-diagnostics,w-select-tests,
  w-debug-wdbg,w-repl-explore}/SKILL.md` — task-scoped SOPs for
  structured diagnostics, focused test selection, scripted `wdbg`
  debugging, and scripted REPL exploration.
- **Rules**: `.cursor/rules/{w-source,compiler-core,tests-and-fixtures}.mdc`
  — glob-scoped guardrails that auto-attach when the agent touches W
  sources, the seed-compiled compiler tree, or tests/fixtures.
- **AGENTS.md**: gained a directive "Tooling for agents" edit loop
  (check → wtest → full suite; symbols/repl/wdbg instead of
  grep/throwaway files/print debugging), since AGENTS.md is the one file
  injected into every agent session.
- **Bootstrap friction**: `./wbuild` creates `bin/` and self-bootstraps
  `wv2` for every target, so the documented commands work from a fresh
  clone without ceremony.
- **MCP caveat**: the committed `.cursor/mcp.json` works in the Cursor
  IDE, but Cloud Agents only load MCP servers registered in the Cloud
  Agents dashboard — documented in the README, with the shell commands
  as the cloud-side equivalent.

## Current state (verified against source at head)

- **Every diagnostic funnels through two functions**: `warning(char* s)`
  and `error(char* s)` in `compiler/tokenizer.w`. They print
  `<message> in <filename>:<line+1>` to stderr (since #377 a rustc-style
  `error: <message>` header, `--> <filename>:<line>:<col>` location, gutter,
  underline and optional `= help:` line); `error()` then exits 1
  (or long-jumps back to the REPL prompt when `repl_recovery` is set).
- **Composed messages are assembled from fragments.** Sites like
  `expect()` (`'X' expected, found 'Y'`), `sym_get_value()`
  (`Cannot find symbol: 'x'`), and `warn_type_mismatch()` in
  `grammar/promote.w` print the message head with `print_error(...)`
  calls and pass only the tail to `warning()`/`error()`. There are ~95
  `error()` call sites across `grammar/`, `compiler/`,
  `code_generator/`, and `libs/extras/`; roughly a third have fragment
  prefixes.
- **Line is tracked, column is not.** `line_number` lives in the
  tokenizer; there is no `column_number` and no record of where the
  current token started.
- **There is no compile-only mode.** The ELF goes to stdout or `-o`;
  `output_fd` lives in `code_generator/code_emitter.w`.
- **The compiler stops at the first error** (single-pass, `exit(1)`), but
  accumulates any number of warnings before that.
- **Reusable pieces already exist**: `lib/args.w` (CLI flags),
  `structures/json.w` (JSON parse/serialize with escaping),
  `lib/testing.w`, and Makefile grep-based fixture tests
  (`warning_test` et al.).
- **Human output is frozen.** `warning_test`, `type_system_error_test`,
  and friends grep exact message text from stderr, and
  `self_host_warning_test` requires a warning-free self-compile. Any
  diagnostics work must keep default output byte-identical.
- **The test API is Makefile targets.** There is no mapping from a
  changed file to its targets; agents run `./wbuild tests` (~all targets) or
  guess.
- **Python 3 is available** and was used for offline codegen in `tools/`
  when this was written, but nothing at build or test time depends on it.
  (All `tools/` programs have since been ported to W; the toolchain is
  seed + make only.)

## A. Structured diagnostics: `w check [--json]`

### CLI

```sh
w check [x64] file.w            # compile-only, human diagnostics, no ELF
w check --json [x64] file.w     # same, NDJSON diagnostics on stdout
```

`w.w`'s `main()` already dispatches `--debug` to `wdbg_main`; `check`
becomes the second dispatch: recognize `check` as the first argument and
call a `check_main(argc, argv)` in `compiler/compiler.w` that sets the
check flags and reuses `link()`. To suppress the ELF with zero codegen
changes, `check_main` opens `/dev/null` as `output_fd` — the compile runs
in full (single-pass parsing and emission cannot be separated), the bytes
just go nowhere.

Exit codes: `0` = compiled clean or warnings only, `1` = error. This is
what `error()` already does; agents distinguish "clean" from "warnings
only" by the presence of records, not the exit code. With `--strict`
(accepted by `w`, `w check`, and `w symbols`), warnings are promoted to
a failing exit: after the compile the driver prints
`error: N warning(s) treated as errors (--strict)` and exits 1 before
any output is written. The self-host build stages (`./wbuild build`,
`./wbuild build`) compile with `--strict`.

### Output format

One JSON object per line (NDJSON) on **stdout**, emitted as each
diagnostic fires. NDJSON rather than a JSON array because `error()`
terminates the process at the first error: every record already written
is complete and parseable, no closing bracket needed.

```json
{"file": "tests/warning_fixture.w", "line": 12, "column": 9, "severity": "warning", "message": "assignment type mismatch: expected 'char*', got 'int*'", "token": "=", "arch": "x86"}
```

- `line`, `column`: 1-based, from the current token's start position.
  `column` counts codepoints, not bytes: a multi-byte UTF-8 character
  earlier on the line advances it by one (#287 stage 1, 2026-07-16).
  All-ASCII lines are unaffected. The tokenizer's `byte_offset` /
  `token_start_offset` stay byte-exact (`grammar/generic.w` re-seeks by
  them); human output has no column and is unchanged.
- `severity`: `"warning"` or `"error"`, derived from which funnel fired.
  The literal `warning: ` prefix that call sites bake into their message
  strings is stripped in the funnel (one `strncmp`), so the field and the
  text do not duplicate each other.
- `token`: the tokenizer's current `token` text — the issue's
  "token/context" field, free to include.
- `arch`: `"x86"` or `"x64"` from `word_size`.
- `code`, `end_line`, `end_column`, `related` (AST completion plan unit
  C3.2, 2026-10-06): a stable `W0001`-style code per message shape, the
  exclusive end of the reported token's span, and the declarations the
  diagnostic refers to. Specified in `docs/projects/lint.md` "JSON
  output"; the code table lives in `compiler/diagnostics.w`. The
  optional `help` field now sits between `end_column` and `related`.
- The issue also asks for a `phase` field; dropped. The compiler is
  single-pass with no AST or IR — tokenizing, parsing, type checking, and
  emission are one interleaved pass, so there is no meaningful phase to
  report.

### Implementation: a fragment buffer behind the existing funnel

New module `compiler/diagnostics.w`, imported at the top of
`compiler/tokenizer.w` (before `warning()`/`error()` are defined):

- Globals: `int diag_json` (0 = human, 1 = NDJSON), a growable
  `char* diag_buffer` (same realloc pattern as the tokenizer's `token`
  buffer), and `int diag_token_line` / `int diag_token_column` captured
  at token start.
- `void diag_part(char* s)`: in human mode, `print_error` immediately —
  byte-identical to today. In JSON mode, append to `diag_buffer`.
- `void diag_part_type(int type_index)`: the existing
  `print_error_type()` logic from `grammar/promote.w` (type name plus
  pointer stars) rerouted through `diag_part`.
- A local JSON string escaper (`\"`, `\\`, control characters as
  `\u00XX`). Deliberately **not** `structures/json.w`: that would pull
  hash_map and array_list into the compiler binary to escape one string,
  and the diagnostics module should stay dependency-free so `repl.w` and
  `wdbg` inherit it trivially. Since #287 stage 1 it also guarantees the
  emitted NDJSON is always valid UTF-8 (and therefore valid JSON): bytes
  >= 0x80 pass through raw only as part of a well-formed UTF-8 sequence;
  any stray byte reflected into `message`/`token`/`file` from invalid
  source input is escaped as `\u00XX` (its byte value). Guarded by the
  `check_json_utf8_test` target via `tests/ndjson_utf8_validator.w`.

`warning(s)` and `error(s)` keep their signatures and their human path
untouched. In JSON mode they emit one record — message = accumulated
buffer + `s`, prefix stripped — then clear the buffer; `error()` keeps
its existing `repl_recovery` long-jump and `exit(1)` behavior.

Call-site migration is mechanical: replace the `print_error(...)`
fragments that precede a `warning()`/`error()` call with `diag_part(...)`.
The MVP migrates the sites whose messages are asserted by existing tests
(and are the ones agents hit constantly):

- `compiler/tokenizer.w`: `expect()`, `expect_or_newline()`
- `compiler/symbol_table.w`: `sym_get_value()`, `sym_define_global()`,
  the unknown-visibility error
- `grammar/promote.w`: `warn_type_mismatch()` + `print_error_type()`
- `grammar/postfix_expr.w`: function argument count/type checks
- `compiler/compiler.w`: `file_not_found_error()`

The long tail (`grammar/unary_expression.w`, `for_statement.w`,
`string_literal.w`, `type_name.w`, `code_generator/*`, `libs/extras/*`)
follows as mechanical follow-up commits; until then those sites still
print their fragment heads to stderr while the JSON record carries the
tail — degraded but not wrong, and each migration commit is
independently `verify`-gated.

### Column tracking

Small tokenizer addition: `column_number` incremented in
`get_character()` and reset on newline; `get_token()` records
`diag_token_line`/`diag_token_column` after skipping whitespace. Human
output keeps printing only `file:line` (frozen by tests); the JSON records
carry the column. Pure addition, so the self-host fixpoint only needs the
recompile to converge as usual.

### REPL interplay

`repl_compile_entry` checkpoints and rolls back compiler globals on a
failed entry; the rollback (and `error()`'s long-jump path) must also
clear `diag_buffer` so a half-assembled message from a failed entry
cannot prefix the next diagnostic. One line in the checkpoint, one in the
funnel.

### Known MVP limitation

At most one `error` record per run (the compiler exits at the first
error), all `warning` records before it. Multi-error reporting would need
parser recovery, which single-pass emission makes a research project —
explicitly out of scope, documented in the README section.

## B. Target mapper: `wtest changed`

A W program, `tools/test_map.w`, compiled to `bin/wtest` — dogfooding the
language for its own tooling, and it needs no capability W lacks (read
Makefile, read stdin, print). W could not spawn `git` or `make` at the
time, so the tool *prints* targets and a build target does the
orchestration:

```make
test_changed: w FORCE
	./bin/wv2 tools/test_map.w -o ./bin/wtest
	git diff --name-only HEAD | ./bin/wtest changed | xargs -r $(MAKE)
```

### Mapping algorithm

1. **Parse the Makefile** for target names (lines matching
   `name:` at column 0) and recipe text. This keeps the mapper honest as
   targets evolve: it never emits a target that does not exist.
2. **Literal-mention rule**: a changed file whose path appears in a
   recipe maps to that recipe's target. This covers every
   `tests/foo_test.w`, every fixture (`warning_fixture.w` →
   `warning_test`), and the parser-generator grammars for free.
3. **Directory rules** for files that recipes do not name directly:
   - `w.w`, `grammar.w`, `codegen.w`, `compiler/*`, `grammar/*`,
     `code_generator/*` → `verify self_host_warning_test` (and print a
     note recommending full `tests` before merge)
   - `lib/foo.w` → `foo_test` when that target exists, else `lib_test`;
     `lib/__arch__/*` additionally → `lib_64_test`
   - `structures/foo.w` → `foo_test`
   - `repl.w` → `repl_test`; `debugger/*` → `debug_test`
   - `libs/extras/c_import/*`, `libs/extras/c_preprocessor/*` →
     `c_import_test c_preprocessor_test c_import_errno_test
     c_import_libc_test`
   - `libs/extras/parser_generator/*`, `tools/parser_generator.w` →
     `parser_generator_test parser_generator_w_test
     parser_generator_c_test`
   - `docs/*`, `*.md`, `*.txt` → nothing
4. **Fallback**: any other file → `tests`.

Output: unique targets, one per line, in Makefile declaration order.
`--verbose` prints `file -> target` explanations to stderr. Reading file
names from arguments (`./bin/wtest changed a.w b.w`) works the same as
stdin, for MCP use.

## C. `w-toolchain-mcp`

`tools/mcp/w_toolchain_mcp.w` (built by `./wbuild wmcp` to `bin/wmcp`): a
W-native stdio MCP server (JSON-RPC 2.0 over `lib/framing.w`,
`initialize`, `notifications/initialized`, `tools/list`, `tools/call`).
The MVP shipped this server in stdlib-only Python 3 because `lib/` had
no fork/exec/wait wrappers; once `lib/process.w` landed
(docs/projects/process.md) the server was ported to W behavior-for-
behavior — subprocesses run through `process_run` with pipes and
timeouts, and the wire format is unchanged.

Tools, all executed from the repo root with `bin/` ensured and a
configurable timeout, each returning
`{exit_code, stdout, stderr, duration_ms}` (output truncated to a fixed
cap):

| Tool | Arguments | Runs |
|---|---|---|
| `build` | — | `./wbuild build` |
| `verify` | `arch?` | `./wbuild verify` / `./wbuild verify_x64` |
| `run_tests` | `targets: string[]` | `./wbuild <targets>` (names validated against `^[a-z0-9_]+$`) |
| `check` | `file, arch?` | `./bin/wv2 check --json [x64] <file>`, NDJSON parsed into a diagnostics array |
| `compile` | `file, arch?, output?` | `./bin/wv2 [x64] <file> -o <output>` |
| `run` | `path, args?, stdin?` | the binary, output captured |
| `repl_eval` | `entries: string[]` | pipes entries + `:quit` to `./bin/repl` |
| `test_changed` | `files: string[]` | `./bin/wtest changed <files>`, returns target list |
| `escape_hatch` (debug only, off by default) | `tool_call_name, parameters?, description?` | logs one NDJSON line to stderr, echoes the arguments back with an empty `result`; never dispatches to a real handler |

Convenience: tools that need `bin/wv2` trigger `./wbuild build` once when it
is missing, so a fresh clone works without ceremony.

`escape_hatch` exists to probe "what if this tool existed" for a
theoretical/not-yet-built compiler tool without wiring up a real handler
first. It is absent from `tools/list` and unreachable by name unless the
server's environment sets `W_MCP_ESCAPE_HATCH` to a non-empty value other
than `0` (`mcp_escape_hatch_enabled()` in `tools/mcp/w_toolchain_mcp.w`).
`bin/wmcp` also works as a one-shot CLI — `./bin/wmcp call <tool>
['<json-arguments>']` — which runs any tool (including `escape_hatch`,
once enabled) through the same dispatcher without a JSON-RPC client.

Registration is committed as `.cursor/mcp.json`:

```json
{"mcpServers": {"w-toolchain": {"command": "sh", "args": ["-c", "./wbuild wmcp >&2 && exec ./bin/wmcp"]}}}
```

The registration builds the server from source before launching it, so a
fresh clone works without ceremony; the build log goes to stderr because
MCP owns stdout.

## D. Documentation

- README gains a **"Tooling for agents"** section: which tool for which
  workflow (`w check --json` to diagnose a file, `./wbuild test_changed` /
  `wtest changed` to pick tests, the MCP server for programmatic access,
  `./wbuild verify` before merge as always), plus the first-error-only
  limitation of `check`.
- This document is updated per phase from plan to implemented, in the
  style of `docs/projects/repl.md`.
- `docs/mvp.txt`'s "Structured diagnostics / formatter / editor tooling"
  line splits into done/remaining parts when phases land.

## Testing

New build targets, wired into the `tests` umbrella:

- `check_json_test`:
  - `w check --json tests/warning_fixture.w` exits 0 and yields records
    grep-matching `"severity": "warning"`, `"file":`, `"line":`, and the
    known message substrings;
  - `w check --json` on an error fixture (reusing
    `tests/type_system_error_fixture.w`) exits 1 with a
    `"severity": "error"` record;
  - `w check --json tests/warning_clean_fixture.w` exits 0 with empty
    stdout;
  - dogfooding: a small W test program parses the captured NDJSON with
    `structures/json.w` and asserts field types and 1-based positions —
    the in-repo JSON parser validates the compiler's JSON writer.
- `wtest_map_test`: pipe known paths through `bin/wtest changed` and
  assert exact target lines (`grammar/promote.w` → `verify`,
  `structures/json.w` → `json_test`, unknown path → `tests`,
  `docs/todo.txt` → empty).
- `mcp_test`: a W driver (`tools/mcp/mcp_test.w`) spawns `bin/wmcp` with
  piped stdio, performs the initialize handshake, lists tools, and calls
  `test_changed` and `check` (on `tests/hello.w`, asserting zero
  diagnostics) end to end. It also asserts `escape_hatch` is absent from
  `tools/list` and unreachable by name on a default-env server, then
  spawns a second server with `W_MCP_ESCAPE_HATCH=1` and calls
  `escape_hatch` end to end.

Regression gates for every compiler-touching commit: `./wbuild verify`
(self-host fixpoint), `warning_test` + `type_system_*_test` +
`self_host_warning_test` (human text frozen), and full `./wbuild tests`
before merge.

## Sequencing (implemented)

1. `compiler/diagnostics.w` + `check` subcommand + JSON emission for the
   funnel-only messages; human output byte-identical; `check_json_test`.
2. Column tracking in the tokenizer; `column`/`token` fields; test
   assertions for positions.
3. Fragment migration for the test-asserted message set (promote,
   symbol_table, expect, postfix_expr, compiler); long-tail migrations as
   mechanical follow-ups.
4. `tools/test_map.w`, `test_changed` target, `wtest_map_test`.
5. `tools/mcp/w_toolchain_mcp.py`, `.cursor/mcp.json`, `mcp_test`
   (later ported to `tools/mcp/w_toolchain_mcp.w` / `tools/mcp/mcp_test.w`).
6. README "Tooling for agents" section; update this doc and
   `docs/mvp.txt`.

## Acceptance criteria (issue #25) vs. MVP

| Criterion | MVP coverage |
|---|---|
| Agents get machine-readable diagnostics | `w check --json` (A) |
| Editors get diagnostics + navigation via LSP | `bin/wlsp` (`tools/lsp/w_lsp.w`, see `docs/projects/lsp.md`) — diagnostics from `w check --json`, go-to-definition from `w symbols --json` |
| Target mapper recommends/runs focused tests | `wtest changed` + `./wbuild test_changed` (B) |
| MCP exposes build/verify/compile/run/warning-test/REPL | `w-toolchain-mcp` (C); warning-test runs via `run_tests(["warning_test"])` |
| Docs explain which tool to use | README section (D) |
| Semantic indexer / `w-index-mcp` | `bin/windex` (`tools/index/w_index.w`) and `bin/wimcp` (`tools/mcp/w_index_mcp.w`); see `docs/projects/semantic_index.md` |
| LSP hover/references/rename | `bin/wlsp`, see `docs/projects/lsp.md` |
| `w-debug-mcp` | `bin/wdmcp` (`tools/mcp/w_debug_mcp.w`); see `docs/projects/debug_mcp.md` |

## Out of scope for the MVP (deferred, with rationale)

- **LSP server**: since built — `bin/wlsp` (`tools/lsp/w_lsp.w`) is the
  thin adapter described here: `w check --json` on open/save translated
  to `publishDiagnostics`, plus go-to-definition over `w symbols --json`
  (globals, functions, and user types only). See `docs/projects/lsp.md`.
- **Semantic indexer / `w-index-mcp`**: since built — `bin/windex`
  (`tools/index/w_index.w`) layers cross-file references, callers/
  callees, struct fields, and imports over `w symbols --json` plus a
  textual scan, and `bin/wimcp` (`tools/mcp/w_index_mcp.w`) exposes it
  as `find_symbol`/`find_references`/`get_type`/`get_struct_fields`/
  `imports_for`/`callers`/`callees`/`changed_file_test_targets`. See
  `docs/projects/semantic_index.md` for the exact contract and known
  gaps (textual reference finding, indentation-approximated call spans).
- **`wfmt` (writing mode)**: since built (issue #716) — `bin/wfmt`
  (`tools/wfmt.w`) formats on top of the ParserGenerator W grammar's
  lossless token stream instead of the single-pass tokenizer. See
  `docs/projects/wfmt.md`.
- **`w reduce`, `w inspect`**: since built in #717; see
  [the reducer](reduce.md) and [the ELF inspector](inspect.md).
- **Tree-sitter grammar**: valuable for editors but external to this
  repo's toolchain; no other MVP piece depends on it.
- **`w-debug-mcp`**: since built — `bin/wdmcp` (`tools/mcp/w_debug_mcp.w`)
  keeps a real interactive `wdbg` session alive across MCP tool calls
  (`debug_start`/`debug_send`/`debug_stop`), unlike the one-shot
  subprocess-per-call shape of `w-toolchain-mcp`/`w-index-mcp` — needed
  once an agent workflow (diagnosing a live crash) actually wanted
  programmatic stepping. DAP proper remains out of scope; see
  `docs/projects/debug_mcp.md`.
- **`w-parsergen-mcp`**: ParserGenerator exists, but no agent workflow
  needs it programmatically yet.

## Risks and mitigations

- **Self-host fixpoint breakage**: every compiler change is gated on
  `./wbuild verify`; diagnostics code is compile-time-only and deterministic.
- **Seed compatibility**: new compiler modules are compiled by the
  committed seed `./w` on every `./wbuild build`; `compiler/diagnostics.w`
  restricts itself to constructs the existing `compiler/` modules already
  use (globals, functions, `realloc` buffers — no new syntax).
- **Frozen human output**: the human path through `warning()`/`error()`
  and `diag_part()` is byte-identical by construction; the frozen-text
  test set is the gate.
- **stdout discipline**: `check` writes NDJSON to stdout and never an
  ELF (`output_fd` = `/dev/null`), so parsers cannot receive mixed
  streams.
- **Python dependency**: eliminated. The MCP server and its test are W
  programs; the whole toolchain — compiler, `check`, `wtest`, MCP —
  is seed + make only.
