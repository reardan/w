# AGENTS.md

## Cursor Cloud specific instructions

This repo is a **self-hosting compiler + toolchain for the "W" language** (a heavily
extended fork of the `cc500` C compiler). There are **no long-running services** and
**no package manager** — everything is driven by `./wbuild` and bootstrapped from the
pinned x86-64 Linux ELF seed binary `./w`, which `./wbuild` downloads from GitHub
Releases per the sha256 pins in `SEEDS` when it is missing.

### Build / test / run
Standard commands live in `build.base.json` (targets, not duplicated here):
- `./wbuild build` — bootstrap the compiler (`bin/wv2..wv5`).
- `./wbuild verify` — self-host fixpoint check (`wv3 == wv4 == wv5`); the key regression guard.
- `./wbuild tests` — full suite (includes `verify`, x64 tests, REPL, debugger, stdlib, structures).
- `./wbuild wdbg` — build the in-process debugger (`bin/wdbg`).
- `./wbuild wdbg_web` — build the browser debugger (`bin/wdbg_web file.w` prints an https URL; its JSON API is scriptable too, see `docs/projects/wdbg_web.md`).
- `./bin/wv2 repl.w -o bin/repl && ./bin/repl` — build and launch the interactive REPL.

`./wbuild` is backed by `tools/wexec.w` and the generated manifest (see
`docs/projects/wexec.md`): target list via `./wbuild --list`, independent
targets run in parallel (`-j N` overrides the CPU-count default), toolchain
targets are content-hash-cached (`--no-cache` forces reruns; stamps live in
`bin/.wexec_cache/`, `rm -rf bin` resets everything). The manifest is
not committed: bin/wexec and bin/wtest generate it in memory on every run
from the hand-maintained `build.base.json` plus every conventional
`*_test.w` source (a `# wbuild: x64` directive in the source adds the
64-bit twin). `./wbuild manifest` writes a copy to `bin/build.json` for
reading, and `./wbuild manifest_check` (in `tests`) fails when generation
fails. To add a test: create the `_test.w` file; expectations and extra
steps are `# wbuild:` directives in it (`expect_stdout=`,
`step="cmd args" expect_fail ...`; vocabulary in `tools/wbuildgen_lib.w`).
A source can own whole extra targets too (`# wbuild: target=<name>` or
`binary=<name>` on its own line, followed by `step=` lines), so
hand-written `build.base.json` targets are only for shapes no source
owns (bootstrap chain, scripts without a W host). Tests run one process
each on Linux: do not rely on an earlier test's globals or files. Put
per-file setup in `testing_file_setup()` / `testing_file_teardown()`
(docs/testing.md, "Setup and teardown for a whole file"). Interactive
conveniences (debuggers, `stap` traces, hand-testing servers) are manual
one-liners, listed in README's "Build, verify, test" section — wexec
captures step stdio, so it cannot host a live prompt or a
serve-until-Ctrl-C process.

Compile/run an arbitrary program directly:
`./bin/wv2 file.w -o out && ./out` (prepend `x64` for 64-bit: `./bin/wv2 x64 file.w -o out`).

### Tooling for agents — the standard edit loop
Use the toolchain's structured tools instead of raw compile/test cycles:

1. **After editing a `.w` file**, check it without producing a binary:
   `./bin/wv2 check --json <file>` (add `x64` after `--json` for 64-bit). Empty
   stdout + exit 0 = clean. Fix **warnings too** — the self-host build stages
   compile with `--strict`, so warnings fail `./wbuild build`. Compiler-tree modules
   (`compiler/`, `grammar/`, `code_generator/`) don't compile standalone; check
   `w.w` instead. (An automatic post-edit check hook built on this surface
   is maintained with the external integration tools, out of this repo.)
   Each record has a stable `code`; `./bin/wv2 explain W0005` (or
   `./bin/wv2 explain '<message text>'`) prints what the diagnostic means,
   a minimal program that produces it and the fix, from
   `docs/diagnostics/`. A record's `explain` field names that file when
   it exists (`docs/projects/diagnostics_explain.md`).
2. **Pick tests from the diff**, don't guess:
   `git diff --name-only HEAD | ./bin/wtest changed` prints the focused build
   targets (`./wbuild wtest` builds it; `./wbuild test_changed` runs them directly).
   Selection is manifest-driven: wtest generates the manifest and unions targets
   whose steps name a changed path with targets whose compile roots
   transitively import a changed `.w` file (`bin/wv2 deps` closures, cached
   in `bin/.wtest_deps_cache` — the first run after a build can take
   several minutes, printing progress to stderr and resuming from its
   last checkpoint if interrupted, so budget for it instead of killing
   it at two minutes; later runs are sub-second), plus residue rules
   documented in `tools/test_map.w`. A root whose `bin/wv2 deps` run
   fails falls back to literal matching — the warning names the failing
   roots and one representative reason, and `bin/wtest why [<arch>]
   <file.w>` explains a single root's story: what the deps cache
   records for it, the live deps state, and which rule (closure /
   literal / residue) selects each of its targets.
   Compiler changes always get `verify` (+ `verify_x64` for codegen/word-size
   work); every existing `.w` change gets `parser_generator_w_test`; deleted
   `.w` files and `lib/`/`structures/`/`libs/` paths get `metadata_check`;
   docs map to nothing; paths nothing knows about fall back to `tests`.
   **Reviewing a commit range instead of the worktree?**
   `bin/wtest changed A..B` (or `A...B`, or `A..` for "`A` versus the
   worktree") takes a git revision range in place of the path list —
   any single argument containing `..` is treated as one, since no
   tracked path here ever contains `..`. The file list itself comes from
   `git diff --no-renames --name-only`, so a rename reads as an ordinary
   delete-then-add pair; add `--defhash` to compare `git show A:<path>`
   against `git show B:<path>` (or the worktree) instead of HEAD versus
   the worktree. A bare revision with no dots is never auto-detected
   (indistinguishable from a path) — spell it `A..`. No range argument
   is byte-identical to the plain path-list behavior above.
   **Editing a file compiled under more than one arch** (e.g.
   `tools/wexec.w`: default `x86`, `win64`, `arm64_darwin`)? A plain
   `w check` only proves the default target — `bin/wtest archs <file>`
   lists every `(arch, root)` pair the file's closure is compiled under
   (with the owning target(s)), and `bin/wtest archs <file> --check` runs
   `bin/wv2 [arch] check <root>` per pair, so an arch-only import gap
   (e.g. a `lib/__arch__/` module missing its `win64` counterpart) shows
   up immediately instead of at that target's next full build.
3. **Before declaring work done**, run the full suite: `./wbuild tests`.
   **New compiler code needs a test that reaches it**: the CI `coverage`
   job fails a PR when under 80% of the changed executable lines in
   `compiler/`, `grammar/` or `code_generator/` ran during `tests`
   (`./wbuild compiler_coverage`, then `git diff -U0 origin/main...HEAD >
   changed.diff && bin/coverage/wcoverage changed changed.diff
   bin/coverage/lcov.info` reproduces it locally). Mark a function that
   cannot be reached from a program (debug dumps, internal asserts) with
   `# coverage: exempt <reason>` on its definition line. When a PR adds
   tests that raise a directory's coverage, raise its floor in
   `tools/coverage_baseline.txt` too.
4. **Find declarations** with `./bin/wv2 symbols --json <file>` (functions,
   globals, types with file/line/column) instead of grepping, **answer
   language-behavior questions** by piping entries + `:quit` into `./bin/repl`,
   and **debug runtime failures** by scripting `./bin/wdbg` over stdin rather
   than adding print statements.
   **Read a function's contract and effects before its body**:
   `./bin/wv2 symbols --json file.w` lists each function's `requires` /
   `ensures` clauses, its computed `effects` (`io`, `alloc`,
   `global_write`, `asm`, `indirect`), its `marks` and `must_use`; the
   library reference prints the clauses under the signature
   (docs/projects/contracts.md, docs/projects/effect_marks.md). Trap
   tests are ordinary `test_*` functions: `expect_trap(fn, "text")`. For
   a hang in threads or tasks, rerun with `W_TRACE_THREADS=FILE` and read
   it with `bin/wtrace FILE` (docs/projects/threads.md, "Tracing").
   `./wbuild mutate_test` runs the must-break edits; `bin/wmutate auto
   --files F --test T` reports the operator flips no test noticed
   (docs/projects/mutation_testing.md).
5. **Optional warm daemon (Linux x86/x64)**: `bin/wbuildd` (build it with
   `./wbuild wbuildd`) keeps check/deps/symbols/defhash answers, the `wtest`
   closure cache and a build's manifest and content hashes warm,
   invalidated by inotify. `bin/wbuildd check --json <file>`,
   `bin/wbuildd deps|symbols|defhash ...`, `git diff --name-only HEAD |
   bin/wbuildd changed` and `bin/wbuildd build <targets>` print exactly
   what the `bin/wv2`/`bin/wtest`/`bin/wexec` commands print; the first
   one starts the daemon (`WBUILDD=0` runs the one-shot command instead),
   and `WBUILDD=1 ./wbuild ...` builds through it. `bin/wbuildd watch
   <targets>` reruns them on save, `bin/wbuildd watch --changed` runs the
   `wtest changed` selection for each batch of saved files, and
   `bin/wbuildd watch --check <file.w>` streams `check --json` diagnostics
   per save, each batch ended by one
   `{"watch":"done","file":...,"errors":N,"warnings":N}` line.
   `bin/wbuildd status`
   / `stop` manage it; see `docs/projects/wbuildd.md`.

Detailed how-tos live in `.cursor/skills/` (`w-check-diagnostics`,
`w-select-tests`, `w-debug-wdbg`, `w-repl-explore`, `w-safe-mode`, `w-contracts-effects`); path-scoped guardrails in
`.cursor/rules/`. The editor/agent integration layer built on these surfaces
(the `w-toolchain`/`w-index`/`w-debug` MCP servers, the `wlsp` LSP server,
the `windex` semantic index, and the post-edit check hook) moved out of
this repo in July 2026 — use the shell commands above directly when
working in this repo.

### What to copy
Start a new file from the one in the tree that already does the same job.
Each of these is small, current and covered by a test.

| Task | Copy from | What it shows |
| --- | --- | --- |
| A command-line tool | `tools/wvdiff.w` | Arguments, usage text, exit statuses, streams; `# wbuild: binary=` builds it |
| A tool with its own build steps | `tools/wpack.w` | `# wbuild: binary=... input=... output=` and `step=` lines; the logic in a `_lib.w` its test imports |
| A unit test | `tests/heap_test.w` | `import lib.testing`, `test_*` functions, the `# wbuild: x64` twin |
| A compile-error fixture | `tests/did_you_mean_symbol_fixture.w` | `# expect_fail`, `# expect_stderr:` and `# reject_stderr:` lines, run by `bin/wfixture` |
| An end-to-end test of a tool or the compiler | `tools/import_root_e2e.w` | Spawns `bin/wv2` through `lib/process.w`, checks status and output; owns its target with `# wbuild: target=` |
| A parser of untrusted input | `structures/json.w` | Explicit parser state, a nesting limit (`json_max_depth`), failure returned as 0 instead of a partial tree |
| A TCP server on tasks | `examples/web/task_echo_server.w` | One task per connection with `lib/task.w` and `lib/task_io.w`, framed messages |
| Work split across threads | `tests/parallel_for_test.w` | `parallel_for` from `lib/thread.w`; workers write only caller-owned cells |
| A program checked by `--safe` | `tests/safe_owned_buffer_runtime_fixture.w` | `own`/`ref` contracts, moves, a minimal `unsafe:` block around raw calls |
| An audited module behind `--safe` | `lib/safe_vector.w` | Raw storage inside, checked contracts on every function that reaches it |
| A generic container | `structures/heap.w` | `struct heap[T]`, generic functions, iteration, traps on misuse; tested by `tests/heap_test.w` |
| A sum type with `match` | `tests/sum_types_test.w` | Payload variants, construction, exhaustive `match` |
| C interop | `tests/c_import_libc_test.w` | `c_import` of system headers and calls into libc |
| A `graphics.ui` app | `graphics/ui/demo.w` | The poll, draw, swap loop around a shared form (`graphics/ui/demo_shared.w`) |
| A diagnostic explanation | `docs/diagnostics/W0005.md` | The four sections `bin/diagnostics_check` verifies |

### Non-obvious gotchas
- The `bin/` output directory is `.gitignore`d; `./wbuild` creates it itself.
  If you see a redirection/`chmod` failure like
  `bin/wv2: No such file or directory` from a hand-run compile, run
  `mkdir -p bin` (or `./wbuild build`) first.
- Heap debugging: `W_DEBUG_ALLOC=1` selects the guard-page allocator in
  `lib/memory_debug.w` (overflow/UAF fault on the guard hole, double-free /
  bad-realloc diagnostics, `debug_alloc_report_leaks()`). It is much slower
  than the freelist backend (one `mmap` per allocation). For allocation-heavy
  processes, also raise the VMA cap or UAF/overflow guards stop installing:
  `sudo sysctl -w vm.max_map_count=1048576` (default is 65530). Prefer running
  the program under test with the env var rather than a full-suite sweep of
  every `*_test` binary — large tests under debug alloc can peg the CPU for
  minutes. In the REPL and wdbg it selects the session's allocator only;
  their compiler stays on the free list.
- There is **no separate linter binary**. The compiler's own type/style warnings are
  always on and asserted by the `warning_test` target; `w check --lint` adds opt-in
  lint rules for the named files and `w check --fix` rewrites their whitespace
  issues in place (docs/projects/lint.md, asserted by `lint_test`). `bin/wfmt -w file.w`
  (`./wbuild wfmt`) is the rewriting formatter (docs/projects/wfmt.md, `wfmt_test`); the tree is formatted and `wfmt_check` fails on an unformatted `.w` file outside `tools/wfmt_exclude.txt`. Compile-diagnostic fixtures carry their
  expected messages as `# expect_stderr:`-style directive lines in their own header
  comments, run by `bin/wfixture` (`tools/wfixture.w`); see the header of that tool
  for the directive syntax.
- The seed `./w` is an **x86-64** statically-linked ELF (so `bin/wv2` is a 64-bit binary too); it runs on this x86_64 host
  without extra libc because it's static. It is not committed: `./wbuild` downloads it
  (sha256-verified) from the GitHub release pinned in `SEEDS`. Do not hand-edit it;
  `./wbuild update` (and `update_darwin` for the macOS seed `./w_darwin`) promotes a
  locally built fixpoint for local iteration only. Publishing a promotion = cut a release,
  then bump **every** `SEEDS` line to that tag in one PR (`docs/release.md`) — the
  single-tag pin is what keeps the seeds compiling the same sources (the old
  "refresh both seeds in the same PR" rule, see #128/#129, is now enforced by the format).
- W source is whitespace-significant: **tabs** for indentation (spaces trigger a warning),
  no semicolons, `#` line comments, blocks open with `:`.
- Expression gotchas: `|`/`&` are bitwise and do **not** short-circuit — a
 guarded expression like `i < n & buf[i]` still evaluates `buf[i]`; use
 `&&`/`||`. A hex literal with bit 31 set sign-extends into the word-sized
 `int` on **every** target (`0xffffffff` is `-1` even on x64, so
 `x & 0xffffffff` is a no-op, never a truncation; build 32-bit masks at
 runtime — `lib/sha256.w`'s `sha256_mask32` pattern, header comment has the
 full discipline). `byte` is a built-in 1-byte type, so an identifier named
 `byte` breaks at statement position (`byte = 5` parses as a malformed
 declaration) — don't use it as a variable/field name. `T* + int` stays a
 raw byte offset but keeps the pointer's type: `*(p + n)` / `(p + n)[i]`
 read at the element's width, and assigning the result to an `int` needs
 an explicit `cast(int, ...)`.
- Built-in containers (`map[K, V]`, `set[K]`, `list[T]`) lower to runtime helpers in
 `structures/hash_table.w` and `structures/w_list.w`, which the compiler **auto-imports
 into every program** (`import_module` calls in `compiler/compiler.w`). Those runtime
 files — like everything under `compiler/`, `grammar/`, `code_generator/`, `debugger/`,
 and `libs/extras/{c_import,c_preprocessor,parser_generator}` (pulled in by the compiler's
 C-import feature), plus any `lib/` file those import — are compiled by the pinned
 seed, so they must not use new language syntax until `SEEDS` is bumped to a release
 whose binaries include that syntax (`docs/release.md`; a local `./wbuild update` does
 not change what other checkouts or CI bootstrap from). New syntax is fine in `tests/`
 and other leaf consumers once `bin/wv2` is built. Design notes:
 `docs/projects/typed_containers.md`.
- When adding language syntax, also extend the parser-generator grammar
 `tests/parser_generator/w.pg`: the `parser_generator_w_test` target parses **every
 tracked `.w` file** with a parser generated from that grammar and fails on syntax it
 does not know.
- The optional debug/trace one-liners need tools that are **not installed** and are not
 required for build/test: `gdb`/`ddd` (hand-debugging a built binary), `radare2`
 (`rasm2` encoding lookups), `systemtap`/`stap` with sudo (syscall-trace one-liners).
- `./wbuild tests` includes targets whose binaries are **32-bit dynamically linked**
 and need the i386 loader/libc (`/lib/ld-linux.so.2`, `libc6:i386`): `dynamic_test`,
 `c_import_test`, `c_import_errno_test`, `c_import_libc_test`, `float_abi_test`,
 `varargs_test`, `extern_data_test`, and `thread_local_dynamic_test`. In the
 Cursor Cloud environment this is **baked into the VM snapshot** (installed once during
 environment setup), so `./wbuild tests` runs out of the box; the minimal update script
 intentionally does not reinstall it (an apt step on every startup would be a network
 dependency and a reliability risk). If you ever hit `./bin/dynamic_test: not found`
 (loader missing, e.g. on a non-snapshot host), install it per the README
 (`sudo dpkg --add-architecture i386 && sudo apt-get update && sudo apt-get install -y libc6:i386`).
 `./wbuild build` and `./wbuild verify` do not require it.
- ARM64 backend work needs `qemu-user-static` so ARM64 W-compiler test binaries can
 run under `qemu-aarch64`. For disassembly during development, use the in-house A64
 disassembler in `libs/asm/` (`asm_arm64_decode` + `asm_arm64_format`; see
 `docs/projects/assembler_disassembler.md`) rather than `binutils-aarch64-linux-gnu`
 — it decodes the full compiler output with zero unknown opcodes host-side, no cross
 toolchain required. Like the i386 dynamic-test support, qemu should be baked into
 the Cursor Cloud VM snapshot rather than installed ad hoc by agents. If it is
 missing, run an env setup agent from Cursor web at https://cursor.com/onboard with a
 prompt such as: "Install qemu-user-static via apt into the snapshot so ARM64
 W-compiler test binaries can run under qemu-aarch64, mirroring how libc6:i386 is
 baked in for dynamic_test."
 **On a Mac, prefer the native darwin smoke path over qemu**:
 `./wbuild arm64_darwin_smoke_test` cross-compiles the same programs as the
 qemu-based `arm64_smoke_test` to `arm64_darwin` Mach-O (the compile leg works on
 any host and runs in CI), and `tools/mac/run_darwin_tests.sh` executes them
 natively on Apple Silicon — its default set includes them, and the compiler
 self-signs its output, so no qemu or codesign step is needed (issue #210).
- The win64 PE backend (`docs/projects/windows.md`) needs `wine` to run its test
 binaries (`./wbuild tests_win64`; the win64_header_test
 structural check, plain W, works without it). The window-hosted
 accessibility test (`graphics_ui_accessibility_uia_window_test`) also needs
 an X display for wine (`xvfb-run -a ./wbuild ...`); without one it skips. On a Windows host,
 `wbuild.cmd tests_win64` / `verify_win` run natively. Like qemu for ARM64, wine should be baked
 into the Cursor Cloud VM snapshot rather than installed ad hoc; if it is missing,
 run an env setup agent from Cursor web at https://cursor.com/onboard with a
 prompt such as: "Install wine (wine64) via apt into the snapshot so win64
 W-compiler test binaries (PE32+ .exe) can run under Wine, mirroring how
 qemu-user-static is baked in for the ARM64 tests."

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
