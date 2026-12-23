# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

W is a small, self-hosting compiled language (C-like semantics, Python-like
tab-indented syntax). The compiler is written in W (`w.w` + its imports),
compiles itself, and is bootstrapped from `./w` — a statically linked
**x86-64 Linux ELF** seed binary that `./wbuild` downloads from the
GitHub release pinned in `SEEDS` (sha256-verified; the seeds are not
committed). It emits executables directly,
with no assembler, linker, or libc dependency: x86/x86-64 Linux ELF
(primary), plus arm64 Linux ELF, `arm64_darwin` Mach-O, win64 PE, and
wasm32/WASI backends (`./wbuild verify_wasm` / `wasm_smoke_test` run the
wasm gates via `bin/wrun wasm` (`tools/wrun.w`), needing wasmtime or node;
`wasm_extern_test` / `wasm_webgl_test` cover the host-import FFI and the
WebGL graphics path via `tools/web/`, needing node). `README.md` is the detailed orientation doc and `AGENTS.md` the
agent workflow doc; both are current and authoritative — this file is the
summary.

**Platform**: `./w` is a Linux seed; `./w_darwin` is a pinned arm64
Mach-O seed that bootstraps natively on this Mac (`./wbuild build_darwin`,
`verify_darwin`). On this macOS checkout, prefer in this order:
1. **Locally on the Mac** for anything the native darwin toolchain covers
   (`./wbuild build_darwin` self-hosts; run Mach-O binaries with
   `tools/mac/run_darwin_tests.sh` — the compiler self-signs its output).
2. **ssh host `w`** (x86_64 Linux, clone at `/home/w/w`) for
   builds/verify/tests that need Linux — everything runs directly there.
   The 32-bit dynamically linked tests additionally need `libc6:i386`
   (`/lib/ld-linux.so.2`): `dynamic_test`, `c_import_test`,
   `c_import_errno_test`, `c_import_libc_test`, `float_abi_test`,
   `varargs_test`, `extern_data_test`, `thread_local_dynamic_test`. `verify_arm64` and the arm64 run
   targets need `qemu-user-static`.
   `./wbuild --remote=w <target>` does this from the Mac: it ships the
   target's declared inputs, runs it there and brings back its outputs
   (docs/projects/wexec.md, "Remote execution").
3. **The `w-dev` Docker container** (`tools/mac/wdev.sh`, repo
   bind-mounted at `/w`) ONLY when absolutely necessary — i.e. a job
   neither of the above can do, such as natively executing aarch64-Linux
   binaries (the container is arm64 Ubuntu; `w` is x86_64). Do not
   default to it: the emulated seed makes builds very slow.

`arm64_darwin` Mach-O binaries are self-signed by the compiler and run
natively on the Mac with `tools/mac/run_darwin_tests.sh`.

## Commands

```sh
./wbuild build       # bootstrap: ./w x64 w.w -> bin/wv2 (64-bit) -> x86 wv3 -> wv4 -> wv5
./wbuild verify      # self-host fixpoint (wv3==wv4==wv5) — REQUIRED gate for any compiler change
./wbuild verify_x64  # same for the 64-bit target; run for codegen/word-size work
./wbuild verify_arm64  # same for the ARM64 target
./wbuild verify_pgo  # fixpoint of the --profile-use=profiles/self.wprof chain (wv3_pgo == wv4_pgo == wv5_pgo, x86 + x64); in tests
./wbuild profile_refresh  # regenerate profiles/*.wprof (self, self_x64, bench corpus) from instrumented runs; commit the result when hot code changed
./wbuild profile_check  # non-failing report: how much of each committed profile still matches the tree (bin/wprof stats); in tests
./wbuild tests       # full pre-merge suite
./wbuild mutate_test # curated must-break edits (tests/mutate/variants.txt): every variant must be KILLED; in tests
./wbuild update      # ONLY after verify_x64: archives seed, promotes the bin/wv3_64 fixpoint to ./w (local only; publishing = release + SEEDS bump, docs/release.md)
./wbuild wdbg        # in-process debugger (bin/wdbg file.w)
./wbuild wdbg_web    # browser debugger (bin/wdbg_web file.w prints an https URL)
./bin/wbuildd watch <target>...   # rerun on save (Linux; --changed = wtest selection per save, --check FILE = diagnostics per save); docs/projects/wbuildd.md "Watch mode"
./bin/wv2 repl.w -o bin/repl && ./bin/repl   # interactive REPL
```

`./wbuild` runs targets from the build manifest, which bin/wexec generates in
memory from `build.base.json` plus the source tree on every run (`./wbuild --list`; parallel +
content-hash cached, `--no-cache` to force, `rm -rf bin` resets). On this
Mac it bootstraps a native Mach-O executor from `./w_darwin`; only the
darwin targets run here — everything else needs Linux.

Compile and run one program: `./bin/wv2 file.w -o out && ./out`
(64-bit x86-64 by default; insert `x86` before the file for 32-bit). The AST front end is the
default; `--streaming` selects the older streaming front end (same image;
kept as a comparison oracle until it is retired), and `--ast-required`
additionally rejects any expression fallback (`./wbuild ast_expression_suite`
runs the whole suite that way; it is not in `tests`). The pinned seed
predates the flip, so `./w x64 w.w` (the bin/wv2 stage) still compiles
streaming; bin/wv2 onward compiles AST. On x86/x64, register promotion of
hot locals is on by default under either front end (`--no-regs`/`-O0`
turns it off) and `--profile-use=profiles/<name>.wprof` applies a committed
profile (docs/projects/register_allocation_pgo.md).

**Run a single/focused test**: `git diff --name-only HEAD | ./bin/wtest changed`
prints the exact build targets for your diff (build wtest with `./wbuild wtest`);
`./wbuild test_changed` runs them. Don't guess targets. Selection is
manifest-driven: wtest generates the same manifest and combines literal step
references with import closures from `bin/wv2 deps` (cached in
`bin/.wtest_deps_cache`; the first run after a build can take several
minutes — it prints progress to stderr and resumes if interrupted, so
budget for it rather than killing it at two minutes — later runs are
sub-second), plus documented residue rules in `tools/test_map.w`
(compiler tree → `verify`, any `.w` → `parser_generator_w_test`,
deleted `.w`/library trees → `metadata_check`).

**Check without compiling to a binary**: `./bin/wv2 check --json file.w`
(NDJSON diagnostics; empty stdout + exit 0 = clean). Fix warnings, not just
errors — self-host stages build with `--strict`, so any warning fails
`./wbuild build`. There is no separate linter binary; the compiler's warnings are
the always-on lint, asserted by `./wbuild warning_test`. `./bin/wv2 check --lint
file.w` adds opt-in rules (unused locals, unreachable code, shadowing, ...) for
the named files, and `check --fix` rewrites their whitespace issues in place
(docs/projects/lint.md, `./wbuild lint_test`). `bin/wfmt` (`./wbuild wfmt`)
is the rewriting formatter: `-w` rewrites files in the canonical spacing,
`--check` lists unformatted ones (docs/projects/wfmt.md). The tree is
formatted and `wfmt_check` (in `tests`) enforces it: run `bin/wfmt -w` on the
`.w` files you change; `tools/wfmt_exclude.txt` lists files that must stay
byte-exact (the `--safe` audited runtime sources, whitespace fixtures).

**Explain a diagnostic**: `./bin/wv2 explain W0005` (or `explain '<message
text>'`, `explain --list`) prints `docs/diagnostics/<code>.md`: meaning, a
minimal example, the fix. `./wbuild diagnostics_test` compiles every
example and fix and enforces the `TODO.txt` ratchets; after adding a
diagnostic or an entry run `bin/diagnostics_check --write-todo`
(docs/projects/diagnostics_explain.md).

**Find declarations**: `./bin/wv2 symbols --json file.w` instead of grepping.

**List a program's imports**: `./bin/wv2 deps file.w` prints the transitive
import closure (root, imports, auto-imported runtime), one repo-relative
path per line; `--json` emits `{"file": "..."}` NDJSON. Like `check`, it
composes with the arch selectors (`./bin/wv2 x64 deps file.w` or
`deps x64 file.w`) and resolves `lib/__arch__/` imports per target.

**Import roots**: `--import-root <dir>` (repeatable, earlier roots win)
makes compile/`check`/`deps`/`symbols` search explicit roots before the
default working-directory-upward search (docs/projects/compilation_model.md §7).

Gotcha: `bin/` is gitignored; `./wbuild` creates it, but hand-run compiles
(`./bin/wv2 ...`) need `mkdir -p bin` (or `./wbuild build`) first if you see
`bin/...: No such file or directory`. Likewise `lib/grapheme_data.w`,
`graphics/ui/font_data.w`, `libs/extras/protobuf/generated_proto_parser.w`,
`tests/protobuf/*_pb.w` and `tests/orm/generated/` are generated, not committed (issue #323):
their generator targets are tagged `generated`, and every `./wbuild`
run builds that umbrella first, so a hand-run compile of anything that
imports them needs one `./wbuild` first.

## Architecture

- **Single-pass, no module AST, no IR** (cc500 heritage): grammar rules in
  `grammar/*.w` fuse parsing and code emission, writing machine-code bytes
  through `code_generator/x86.w` (x64 reuses it via REX-prefix helpers).
  By default each root is parsed into a temporary AST (`grammar/ast_*.w`)
  and lowered immediately; the streaming rules (`--streaming`) mirror them,
  so a language change is still made in both until the streaming grammar
  is retired (docs/projects/ast_completion_plan.md P1.5).
  Language-behavior changes live in `grammar/`; instruction encoding, ELF
  layout (elf_32/elf_64/elf_dynamic), DWARF, and FFI shims live in
  `code_generator/`. `compiler/` holds the driver, tokenizer, symbol and
  type tables. `lib/` is the stdlib, `structures/` the containers.
- **Bootstrap chain**: seed compiles sources → wv2 → wv3 → wv4 → wv5; byte
  equality of wv3/wv4/wv5 (`./wbuild verify`) is the cheapest strong regression
  guard. A change can pass unit tests while corrupting self-hosting.
- **Seed constraint**: everything in `w.w`'s transitive import graph is
  compiled by the pinned seed: `w.w`, `grammar.w`, `codegen.w`,
  `compiler/`, `grammar/`, `code_generator/`, `debugger/`, the
  auto-imported container runtime (`structures/hash_table.w`,
  `structures/w_list.w`), `libs/extras/{c_import,c_preprocessor,parser_generator}`
  (pulled in by the compiler's C-import feature), and any `lib/` file those
  import. None of it may use language syntax newer than the seed until
  `SEEDS` is bumped to a release containing it (`docs/release.md`; a local
  `./wbuild update` doesn't change what other checkouts bootstrap from).
  New syntax is fine in `tests/` and other leaf consumers once `bin/wv2`
  exists.
- **Seed promotion**: land the feature PR (builds under the old pinned
  seed) → tag a release at that commit → follow-up PR bumps every `SEEDS`
  line to that tag. The single-tag pin replaces the old "refresh `./w` and
  `./w_darwin` in the same PR" rule (#128/#129) — all seeds stay
  source-consistent by construction.
- Built-in `map`/`set`/`list` lower to that runtime, which
  `compiler/compiler.w` auto-imports into every program.

## Rules when making changes

- W source is **tab-indented** (spaces are a compiler warning), blocks open
  with `:`, no semicolons, `#` comments, trailing newline required.
- Expression gotchas that repeatedly bite generated code: `|`/`&` are
  bitwise and never short-circuit — use `&&`/`||` for guards; a hex
  literal with bit 31 set sign-extends into the word-sized `int` on every
  target (`0xffffffff` is `-1` even on x64, so `x & 0xffffffff` never
  truncates — build 32-bit masks at runtime, see `lib/sha256.w`); `byte`
  is a built-in 1-byte type name, so `byte = ...` at statement position
  parses as a declaration — don't name identifiers `byte`; `T* + int` is
  a raw, unscaled byte offset for every pointee width (`int* p; p + n`
  advances `n` bytes, not `n` ints) — only indexing scales, so use
  `&p[n]` or multiply by the element width by hand, as `lib/sha256.w`'s
  `p + i * 4` does; the result of `T* + int` keeps the pointer's type,
  so `*(p + n)` / `(p + n)[i]` read at the element's width, and `int x =
  p + n` needs a `cast(int, ...)`. Prefer `&p[n]` (or `lib/ptr.w`'s
  `ptr_add(p, n)` at call sites where inlining `&p[n]` is awkward) over
  hand-scaled arithmetic in new code — both scale by `T`'s width
  automatically, so neither can repeat the `inflate.w` Huffman-table bug.
- New language syntax must also be added to the parser-generator grammar
  `tests/parser_generator/w.pg` — `parser_generator_w_test` parses every
  tracked `.w` file and fails on unknown syntax.
- Diagnostic message text is frozen by `warning_test`, the
  `type_system_*_test` targets and the other fixture targets; rewording a
  message requires updating the fixtures in the same commit. Compile-only
  diagnostic fixtures carry their expected messages as
  `# expect_stderr:` / `# reject_stderr:` / `# expect_fail` directive
  lines in their own header comments, asserted by `bin/wfixture`
  (`tools/wfixture.w`; a `<fixture>.w.expect` sidecar is the fallback
  for a fixture whose exact bytes are the test). Targets that also run
  the produced binary keep `expect_stderr`/`expect_fail` fields on their
  manifest steps.
- A new end-to-end test is just the source file: create `tests/foo_test.w`
  (use `lib/assert.w` / `lib/testing.w`), add a `# wbuild: x64` directive
  line if it should also run as a 64-bit `foo_64_test` twin. That is all:
  there is no committed `build.json` (issue #323). bin/wexec and bin/wtest
  generate the manifest in memory at startup (`tools/wbuildgen_lib.w`),
  deriving every conventional compile+run test target from the tree and
  merging it with the hand-maintained `build.base.json` (toolchain,
  fixture, and irregular targets), including `tests` / `tests_x64`
  umbrella membership. `./wbuild manifest` writes a copy to
  `bin/build.json` for reading; `./wbuild manifest_check` (part of
  `tests`) fails when generation itself fails (bad directive, name
  collision, unknown tool path). Expectations, stdin, timeouts and extra
  steps are `# wbuild:` directives in the source too (`expect_stdout=`,
  `timeout=`, and `step="cmd args"` with its own fields after it on the
  line; vocabulary in `tools/wbuildgen_lib.w`). A source can also own
  whole extra targets (`# wbuild: target=<name>` or `binary=<name>` on
  its own line, then `step=` lines), which is where tool binaries and
  fixture-driven suites live, so a hand-written `build.base.json`
  target is only for the bootstrap chain and other shapes no source
  owns; it joins `tests` (or `tests_x64`, ...) through its own
  `"tags"` field, since umbrella targets carry no member lists. `bin/wtest` picks targets up automatically
  from the manifest (literal step references + import closures); a
  `tools/test_map.w` residue rule is only needed for coupling the import
  graph cannot see (run-time data files, non-default-arch modules).
- Test functions live in `*_test.w` or fixture files: a zero-argument
  `test_*` function anywhere else is warning W0460 (and `--strict` fails
  the self-host build); mark a deliberate one `# test-gate: allow` on its
  definition line. `metadata_check` also rejects a non-test module that
  reaches `lib.testing`. On Linux the runner forks a process per test
  by default (`--test-timeout=MS`, default 300000): a failed assertion or
  a crash fails that one test and the rest still run. `--isolate=off` /
  `W_TEST_ISOLATE=0` selects the single-process runner (use it to step
  through a test; `bin/wdbg` does so itself); macOS, Windows and wasm
  keep the single-process default. Tests must not depend on definition
  order: state every test of a file needs is made by `void
  testing_file_setup()` (runs once in the runner before the first test,
  inherited by every child) and removed by `void
  testing_file_teardown()`; a file that must share one process says
  `# wbuild: argv="--isolate=off"` with the reason.
  `expect_trap(fn, text)` / `expect_exit(fn, status)` assert
  that a function traps or exits, from an ordinary test, so a trap test
  needs no fixture file and `expect_fail` step (docs/testing.md).
- Run-time checks added by docs/projects/rattle_gap_plan.md: integer
  division by zero traps with `division by zero` on every target and
  `INT_MIN / -1` wraps (`--div-check=on`, default;
  docs/projects/division_check.md); a mutex given a level
  (`mutex_init_level`, `task_mutex_new_level`, `safe_mutex_new_level`)
  traps when locks are taken out of order (docs/projects/threads.md,
  "Lock levels"). A function body may open with `requires <expr>` and
  `ensures <expr>` lines (contextual words; `result` names the returned
  value in an `ensures`), checked at entry and at every exit and reported
  as `requires failed: <text>` with the function, file, line and a stack
  trace (`--contracts=on`, default; `off` compiles as if the lines were
  empty; docs/projects/contracts.md). `--overflow=trap` (default `wrap`)
  stops the program on signed `+ - *` overflow, a value that does not fit
  a narrower integer destination, a shift count out of range and
  `INT_MIN / -1` (docs/projects/overflow_trap.md). Say that wraparound is
  intended with `wrap_add`/`wrap_sub`/`wrap_mul`, an unsigned type,
  `@wrapping`, or a `# overflow: wrap (reason)` comment directly after
  the function header's `:`. `./wbuild overflow_self_host_test` keeps the
  compiler building and running under the flag: a new hash or mask helper
  in the compiler tree needs the comment. `W_FLAGS=--overflow=trap
  ./wbuild --keep-going <test targets>` rebuilds existing targets under
  the flag (wexec keys its cache on `W_FLAGS`; do not name `build`).
  `./wbuild overflow_suite_check` (`bin/overflow_suite`; more than an
  hour, nightly, not in `tests`) runs the members of `tests` and
  `tests_x64` that way and compares the targets that stop with
  `tools/overflow_suite_stops.txt`: a new stop needs a fix, a mark,
  `--overflow=wrap` on the target's own compile steps, or a line there
  with its reason.
- Marks on functions (attributes before the definition): `@no_io`,
  `@no_alloc` and `@pure` are checked against the function's computed
  effect set (W0500-W0503; `@assume_pure` is the unchecked escape;
  `./bin/wv2 symbols --json file.w` prints every function's `effects`;
  the primitive roots are tables in `compiler/effects.w`; building a
  `map` or `set` is `alloc` only (the hash-seed draw is a trusted root),
  so `@no_io` means no system call except the allocator's and that draw;
  docs/projects/effect_marks.md). `@must_use("reason")` marks a function
  whose result must not be dropped. A call statement that drops one, or
  drops a `wresult[T]`/`result`/`option`, is the always-on warning
  `unused-result` (W0520-W0522) in every file compiled, imports
  included, so it fails a `--strict` build; `_ := f()` is the deliberate
  discard and `# nolint` silences a line. A bare call typed at a REPL,
  `bin/wsh` or `wdbg` prompt is exempt. `check --lint` adds the opt-in
  `unused-value` (W0527: `f() == 0` or `a + b` as a statement);
  `bin/unused_result_sweep` counts either rule over the tree after you
  mark a function (docs/projects/unused_result.md).
- Seed rule for all of the above: nothing in `bin/wv2 deps w.w` may use a
  contract clause, a new attribute (`@pure`, `@must_use`, `@wrapping`,
  ...) or a second `_ :=` in one block until `SEEDS` is bumped to a
  release that knows them. The comment form `# overflow: wrap` is the
  only mark the seed-compiled sources may carry today.
- These audited sources are sha256-pinned in `compiler/safe_runtime.w`
  and every `--safe` compile fails on a stale pin: `structures/w_list.w`,
  `structures/hash_table.w`, `code_generator/integer.w`, `lib/thread.w`,
  `lib/safe_thread.w`, `lib/lock_level.w`, `lib/thread_trace.w`,
  `lib/exit_hook.w`, `lib/syscalls_linux_x86.w` (and the others listed
  there). Re-pin (`sha256sum <file>`) after any edit to one.
- A rule in `compiler/safe.w`, a run-time check or a compile-time gate
  has a must-break variant in `tests/mutate/variants.txt` naming the test
  that fails without it (`./wbuild mutate_test`, `bin/wmutate --only NAME
  -v`). When you move or rewrite such code and the variant reports `ERROR
  ... the 'find:' text occurs 0 times`, update the variant's edit; when
  it reports `SURVIVED`, add the missing test. Do not delete a variant to
  get green (docs/projects/mutation_testing.md).
- A hang in threads or tasks: run the program (or `./wbuild <target>`)
  with `W_TRACE_THREADS=FILE`; the trace is written at exit, on a crash,
  on SIGQUIT, and before `wexec` kills a timed-out step. `bin/wtrace
  FILE` (`./wbuild wtrace`) prints per-thread timelines, the longest lock
  waits and holds, and any `deadlock:` cycle with both acquisition stacks
  (docs/projects/threads.md, "Tracing"). Linux x86/x64 only.
- New code in `compiler/`, `grammar/` and `code_generator/` needs a test
  that reaches it: the CI `coverage` job checks that >= 80% of changed
  executable lines ran under `tests` (`wcoverage changed`; `# coverage:
  exempt <reason>` on a function's definition line skips it) and that no
  directory drops below its floor in `tools/coverage_baseline.txt`
  (`./wbuild compiler_coverage`; docs/projects/line_coverage.md).
- The agent tooling here is dogfooded: if you hit friction or bugs in
  `w check`, `wtest`, or the other agent-facing surfaces, add an entry to
  `docs/projects/ai_tooling_next_steps.md` in the same PR. (The LSP/MCP/
  index/hook integrations built on those surfaces moved out of this repo
  in July 2026.)
- Design docs for major features live in `docs/projects/*.md`;
  `docs/todo.txt` tracks the working/missing inventory.

## Working on GitHub issues

- Before starting any work, check open PRs (including drafts) and unmerged branches for overlap, and build on or report existing work instead of duplicating it.
- When asked to implement an issue, keep working until the issue is fully
  complete. Don't stop after a first slice and don't block waiting on the
  maintainer: make reasonable calls, note them, and split independent parts
  of the work across parallel subagents so the work keeps moving.
- A PR says `Closes #N` only when nothing in the issue remains; otherwise
  use `Part of #N`.
- If the work can't be fully completed (it needs a Mac, the ssh host `w`,
  a human review, ...), post a comment on the issue that states what was
  accomplished so far, the concrete next steps, and whether the issue
  should be broken into smaller issues — suggest the breakdown when it
  should.
- Draft vs. ready for review: a PR stays **Draft** only while work on it
  is still ongoing. Once its work is complete and CI is green, the agent
  that owns it marks it ready for review itself (`gh pr ready <N>`, or
  the GitHub API / MCP `update_pull_request` with `draft: false`); do
  not leave that click to the maintainer. A non-draft PR means "ready to
  review and merge", so never mark one ready while commits, fixes or a
  red CI run are still pending, and move it back to draft
  (`gh pr ready --undo`) if new work turns up. A `Part of #N` PR is
  ready once its own planned slice is done and the status comment above
  is posted on the issue; if more of its slice is still coming, it stays
  draft.
- Never report an issue as done while it is still open.
