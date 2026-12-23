# Threat model

What W promises, what it does not, what you have to trust to use it, and
which holes are known. Written against the tree at the commit that added
this file (December 2026) and checked there: every statement below was
read out of the code, run, or asked of the GitHub API. Nothing in W is
proved. Where a claim has a test, the test's build target is linked
(`./wbuild <target>` runs it); where it has none it says **not tested**.

## 1. What the gates establish

W has no formal semantics, no verified compiler and no proof of any
checker. What stands in for them is a set of gates, all but the fuzzer
run on every pull request. They establish less than their names suggest.

| Gate | What it shows | What it does not |
| --- | --- | --- |
| Self-host fixpoint: `verify` (x86: `wv3 == wv4 == wv5`), `verify_x64`, `verify_pgo` in `tests`; `verify_arm64` (under qemu), `verify_win` (under wine), `verify_wasm` and `verify_darwin` (on a macOS runner) in their own CI jobs ([build.base.json](../build.base.json)) | The compiler reproduces itself byte for byte on each target, so a change that breaks code generation for code the compiler itself uses is caught | That the code is correct. A miscompile that the compiler's own source does not exercise, or one that reproduces itself, passes. It says nothing about a seed that was already wrong (section 2) |
| Test suite: `./wbuild tests` (2,046 targets in the manifest closure at this commit), in four CI shards, once per front end | Each target's assertions hold on x86 and x64 Linux; smaller arm64, win64, wasm and macOS subsets run in their own jobs | Anything no test asserts. Tests that need a facility the host lacks skip locally; CI sets `W_CI_NO_SKIP=1` |
| Coverage: [tools/coverage_baseline.txt](../tools/coverage_baseline.txt), checked by the CI `coverage` job. Line floors: `code_generator/` 96.8%, `compiler/` 96.3%, `grammar/` 97.0%, `repl/` 92.0%, `debugger/` 82.1%; branch floors 67.9% to 89.1%; 80% of a pull request's changed executable lines | The suite executes most of the compiler | That executed lines are checked. The `diagnostics` floor is 50.8%: about half the diagnostic sites are never triggered by a test |
| Nightly fuzzing: [fuzz.yml](../.github/workflows/fuzz.yml) runs `wfuzz_compiler` for 20 minutes, comparing the AST front end against `--streaming`; parser harnesses run as `wfuzz_*_smoke` in `tests` ([wfuzz_test](../tools/wfuzz.w)) | Crashes, hangs and front-end differences the fuzzer happens to reach | Findings never fail the workflow, so a red night needs a person to look. Nothing fuzzes the `--safe` checker for soundness ([#934](https://github.com/reardan/w/issues/934)) |
| Heap checking: `bin/wgrind` (Valgrind Memcheck, or the native guard-page allocator), `W_TEST_LEAKS=1` ([wgrind_test](../tests/wgrind_test.w), [resource_leak_test](../tests/resource_leak_test.w)) | Heap errors in the tests that run under it | It is opt-in per target. Most of the suite runs on the release allocator (section 8) |

## 2. Trust roots

Using W means trusting each of these.

**The seed binaries.** The compiler is built by a previous compiler.
`SEEDS` pins three binaries by sha256, all from release v0.3.0. A seed
that carried a backdoor which re-inserts itself would pass every gate in
section 1. `tools/seed_chain.w` checks the next best thing: that each
pinned seed is byte for byte what its tagged source produces when built
with the seed that tag pinned ([release.md](release.md#seed-chain) has
the method and the full table; the comparison logic is tested by
[seed_chain_test](../tests/seed_chain_test.w), the rebuild itself is a
release-time run, not a test). The run of 2026-12-22 found:

| Pinned seed | Result |
| --- | --- |
| `w` (v0.3.0 `w-x86_64-linux`) | Rebuilt from the v0.3.0 source with v0.1.0's `w-x86-linux`: identical |
| `w_darwin` (v0.3.0 `w-arm64-macos`) | Cross-compiled on Linux by that same chain: identical to the binary the macOS runner published |
| `w.exe` (v0.3.0 `w-x86_64-windows.exe`) | Cross-compiled on Linux: identical once the embedded checkout path is respelled from `/Z/home/...` to wine's `Z:/home/...` |
| v0.1.0 `w-x86-linux`, the seed of v0.3.0 | Rebuilt from the v0.1.0 source with the `w` binary committed in that tree: identical |

So the chain from the current pins ends at one binary: the `w` file
committed in the repository at tag v0.1.0. That file is the last of 22
committed seeds, each built by hand from its predecessor. Those earlier
links are **not checked**, and no second implementation of W exists to
bootstrap from source alone. v0.2.0 is not on the path: v0.3.0 was
bootstrapped from v0.1.0, not from the release before it.

**Release hosting and the download.** `./wbuild` downloads a missing
seed with `curl -fsSL` (or `wget`) from
`github.com/reardan/w/releases/download/<tag>/<asset>` and refuses to
run it if its sha256 differs from the pin (`wbuild.cmd` does the same on
Windows). So for a checkout, GitHub's release storage is not trusted for
integrity; the `SEEDS` file in the repository is. The refusal path is
**not tested**. A seed file that is already present and differs from its
pin is run anyway, with a one-line notice (that is how local seed
promotion works), so whoever can write the checkout can replace `./w`.
A person who downloads a release binary directly has only `SHA256SUMS`,
which sits in the same release and is not signed.

**Generated sources.** Eight targets under the `generated` umbrella
write `.w` files that are not committed (Unicode tables, the UI font
atlas, the protobuf parser, ORM fixtures). Every `./wbuild` run builds
them first, from committed inputs, with generators compiled by
`bin/wv2`. They fetch nothing. Their output is trusted as source by
whatever imports it and is reviewed by nobody.

**The build cache and `bin/`.** `bin/wexec` skips a target when the
sha256 of its definition, inputs and dependencies matches the stamp in
`bin/.wexec_cache/` and its declared outputs exist. Outputs are not
hashed. Anyone who can write `bin/` can replace `bin/wv2` or any tool,
and later builds will use it without notice ([wexec_test](../tests/wexec/wexec_e2e.w.wbuild)
covers the cache, not this). `rm -rf bin` is the reset. With
`W_CACHE_URL` set, outputs are fetched by input key from that server and
files that look like programs are made executable: the cache server is
trusted completely ([wexec_remote_cache_test](../tests/wexec_remote_cache_test.w)
covers the protocol). In CI, restored `bin/wv2` and `bin/wexec` are
executed before they are refreshed; pull requests can read that cache
but not write it.

**`./wbuild --remote=<host>`.** The target's declared inputs, `wbuild`,
`SEEDS` and the compiler's sources are sent over ssh; the host runs the
build and its outputs come back, are stamped as if built locally and are
made executable. The remote host is trusted completely, and so is the
ssh configuration that names it ([wexec_remote_exec_test](../tests/wexec_remote_exec_test.w)
covers the protocol through a fake ssh).

**`wbuildd`.** The build daemon listens on the unix socket
`bin/.wbuildd.sock` and runs builds for whoever connects, with the
streams, environment, umask and arguments the client sends. The protocol
has no authentication. Access is whatever the socket file's permissions
allow; the daemon does not set them, so they follow its umask (**not
tested**). `wvmd`'s socket is created mode 0600.

## 3. Language-level guarantees

W is a C-like language. The language reference is the contract, and two
of its tables are the security-relevant part:
[undefined behaviour](language_reference.md#undefined-behaviour) and
[type checking](language_reference.md#type-checking).

- **Undefined:** reading an uninitialised local; dereferencing null or a
  dangling pointer; use after `free`; out-of-range access through a raw
  `T*`; a data race; unbounded recursion; calling a non-function value.
  None is diagnosed at compile time.
- **Checked by default:** `--bounds=on` checks indexing of fixed arrays
  `T[N]` and slices `T[]` and traps with a stack trace
  ([bounds_trap_test](../tests/bounds_trap_test.w)); `--bounds=off`
  removes those checks. Indexing a built-in `list` is checked by its
  runtime under either setting.
- **Not checked by any flag:** indexing a raw `T*`, even one that holds a
  `new T[n]` result, and pointer arithmetic. 159 of the 224 files in
  `lib/` have a function that takes a raw pointer.
- **Arithmetic:** signed overflow wraps at the word width, a computed
  value stored into a narrower type is truncated silently, and shift
  counts are masked by the hardware. These are defined, not checked.
- **Type checking:** the mismatches promoted to errors in #532 are
  errors; pointer-to-`int`, unrelated pointer conversions and const
  removal are warnings or silent, and warnings fail the build only under
  `--strict` (`warning_test`, a fixture group run by
  [wfixture](../tools/wfixture.w)).
- **Threads:** W has no memory model ([threads.md](projects/threads.md)).
  Nothing detects a race outside the `--safe` subset.

## 4. `--safe`

`--safe` turns on an ownership and borrow checker
([safe_mode.md](projects/safe_mode.md),
[safe_mode_contracts.md](projects/safe_mode_contracts.md)). The document
that describes it calls it experimental and "a bounded subset", and says
it "does not make arbitrary legacy W code memory-safe".

**What the checker claims.** In a source checked under `--safe`, code
outside `unsafe:` blocks uses `own`, `ref`, `refmut` and their optional
forms, checked slices and the audited containers. For that code the
checker is designed to reject use after move, use after free, double
free, a borrow that outlives its storage, aliasing of an exclusive
borrow, dereference of an absent optional, and sending a non-transferable
value to a thread. Bounds checks cannot be turned off under `--safe`.
Targets: Linux x86, x64 and arm64, win64, `arm64_darwin`, and wasm.

**What the claim rests on.**

- The checker itself, `compiler/safe.w` (3,514 lines), which has no
  proof and no specification other than its tests. Its own guide says of
  those tests: "regression evidence, not a proof of soundness".
- The audited runtime: 57 source files pinned by sha256 in
  `compiler/safe_runtime.w`, among them the allocator, `lib/lib.w`, the
  syscall layers, `lib/thread.w`, the built-in containers and the nine
  `lib/safe_*.w` libraries. They are raw-pointer W, trusted and not
  checked. A changed file fails checking until its pin is updated, which
  shows that someone edited the pin, not that the change was reviewed.
- Every `unsafe:` block and every module attested as an audited foreign
  boundary, which the checker assumes keep its invariants; and the code
  generator, like everything else.

**Out of scope.** Deadlock ("not memory unsafety, and the checker does
not prevent it"). Leaks: owners are dropped at scope exit, but nothing
is cleaned up after a trap or process exit, and a faulted REPL entry
leaks its owners by design. Resource exhaustion. Races in legacy code
that a checked thread calls through `unsafe:`.

**How much code uses it.** Of 3,453 tracked `.w` files, 180 use a
checked qualifier in a type (counted with a pattern over the tree): 171
are under `tests/`, and the other nine are the `lib/safe_*.w` files of
the audited runtime itself. No compiler source, library module, tool or
example outside those is written in checked W. Manifest steps compile 22
sources with `--safe`, all under `tests/`; the remaining fixtures are
compiled by the test drivers. The parsers that read untrusted input are
raw W ([#933](https://github.com/reardan/w/issues/933)).

**How the checker is tested.** 290 `safe_*` targets, 198 of them in
`tests`, the rest in the other targets' umbrellas:
[safe_mode_test](../tests/safe_mode_test.w) (accepted and rejected
programs, x86 and x64), [safe_runtime_test](../tests/safe_runtime_test.w)
(leaks and double destruction under the guard allocator),
[safe_cli_test](../tests/safe_cli_test.w),
[safe_foreign_boundary_test](../tests/safe_foreign_boundary_test.w)
(pins and attested modules). One independent review is on record; it
found a lifetime hole in projected stores, which was fixed with 15
regression cases. There is no soundness fuzzing
([#934](https://github.com/reardan/w/issues/934)), no test that deletes a
rule and expects a fixture to fail, and no standing second reader.

## 5. `--profile=script`

The script profile ([scripting.md](projects/scripting.md#5-script-profile-phase-p),
`compiler/script_profile.w`) restricts what an addon source may name. Its
own documentation says: "P2 is API gating, not a sandbox."

An addon compiled under it cannot use `asm` blocks or `raw_asm`, call a
raw built-in such as `syscall`, declare `extern`, `c_lib` or `c_import`,
open an `unsafe:` block, cast to a pointer type, use the `debugger`
statement, import a module outside its import roots, or name the
runtime's system-layer functions (`open`, `write`, `mmap`, `exit` and
the rest). Tests: [script_profile_error_test](../tests/script_profile_syscall_error_fixture.w)
(one fixture per diagnostic), [script_root_test](../tools/script_root.w)
(both front ends), [script_profile_repl_test](../tests/script_profile_repl_test.w),
[addon_profile_test](../tests/addon_profile_test.w).

It does not stop:

- **Memory corruption.** Pointer arithmetic and indexing through `T*`
  are unchanged, so an addon can read or write any address it can
  compute from a pointer it holds, in the host's process.
- **Resource exhaustion.** Loops, recursion and allocation are unbounded.
- **Other addons.** All addons share one global namespace with the host.
- **Bugs in trusted code.** Every imported module and every function the
  host binds is trusted, and runs with the addon's arguments.

Untrusted scripts belong in the wasm tier or a cell, not behind this
profile. The memory-safe variant (P3) is not started.

## 6. `wvm` cells and `wvmd`

A cell ([vms.md](projects/vms.md)) runs one static x64 W executable as a
KVM guest with no guest kernel; the host answers a fixed table of
syscalls. A box is a Linux guest under QEMU. The stated threat model is
"an agent's mistakes stay in the VM", and "running untrusted code on a
multi-tenant host" is a named non-goal.

What is claimed for a cell: no filesystem unless a root is granted; no
network unless an exact IPv4/TCP destination is granted; unsupported
syscalls return `-ENOSYS`; budgets on output, descriptors, syscalls and
wall time. Tests: [wvm_policy_test](../tests/wvm_policy_test.w),
[wvm_fs_test](../tests/wvm_fs_test.w), [wvm_net_test](../tests/wvm_net_test.w),
[wvmd_cell_test](../tests/wvmd_cell_test.w). These need `/dev/kvm`: they
skip in an ordinary `./wbuild tests` on a host without it, and
[vm.yml](../.github/workflows/vm.yml) is the workflow that refuses skips.

Assumptions: the host kernel and KVM are correct; the hardware does not
leak across the guest boundary (shared copy-on-write pages "leak timing
between clones"); QEMU is correct, for boxes; and the cell runtime's
syscall handlers, which are raw W parsing guest-controlled registers and
memory, have no memory-safety bug. That last assumption is **not
tested** adversarially: none of the fuzz harnesses in `tools/fuzz/`
drives the handlers. Compiling the guest's source is not sandboxed.

## 7. Foreign code

`c_lib`, `extern`, `c_import` and `--emit=obj` cross into code W did not
compile. Past that line no check in this document applies: not bounds
checks, not `--safe` (checked code reaches foreign code only through
`unsafe:` or an audited boundary whose contract is asserted, not
verified), not the allocator's checks for memory the foreign side owns.
A dynamically linked W program also trusts the system loader and every
library it loads. `c_import` runs W's own C preprocessor and parser over
header files, which are input like any other
([c_import_test](../tests/c_import_test.w) tests the feature; the
`wfuzz_c_smoke` harness in `tests` replays a small corpus through it).

## 8. Run-time defaults of generated binaries

Measured on a freshly built hello program for x86 and x64 Linux, with
`readelf` and `bin/wv2 inspect`, and by running small probes.

| Property | Today |
| --- | --- |
| Linking | Static, no libc, unless the program uses `c_lib` |
| Position independence | None by default: `ET_EXEC` at a fixed base (`0x08048000`), so code and data addresses are the same on every run. `--pie` exists for x64 and arm64 ELF ([elf_pie_test](../tests/elf_pie_test.w)) |
| Segments | One R+X and one R+W load; nothing writable and executable ([elf_wx_segment_test](../tests/elf_wx_segment_test.w)) |
| Stack | Not executable (`PT_GNU_STACK` RW) |
| RELRO | Static images have no GOT. Dynamic images carry `PT_GNU_RELRO` over the GOT ([elf_relro_test](../tests/elf_relro_test.w)) |
| Stack overflow, main thread | SIGSEGV, exit status 139, no message |
| Thread stacks | One `PROT_NONE` guard page below each ([thread_guard_test](../tests/thread_guard_test.w)). ELF targets get no stack probes, so a frame larger than a page could step over it (**not tested**) |
| Stack canaries, control-flow integrity | None on x86 and x64. arm64 signs return addresses by default (`--pac=ret`; off on Android) |
| Null dereference | SIGSEGV, exit status 139, no message |
| Integer division by zero | x86 and x64: SIGFPE, exit status 136, no message. arm64: the result is 0 and the program continues |
| Crash report | Off. `lib/crash.w` prints a symbolised report only if the program calls `crash_handler_install()`; `lib/testing.w` and the compiler do ([crash_install_test](../tests/crash_install_test.w), [crash_stack_overflow_test](../tests/crash_stack_overflow_fixture.w)) |
| `new T` | Zeroed, and traps on out of memory instead of returning null ([alloc_safety_test](../tests/alloc_safety_test.w)) |
| Debug info | Symbols and DWARF are included, with the absolute path of every source on the build machine |

The release allocator (`lib/memory_freelist.w`) rejects a negative or
overflowing size, a `free` of a pointer whose header is not a block
size, and a `free(p); free(p)` with nothing freed in between
([alloc_safety_test](../tests/alloc_safety_test.w)). It does not detect
a double free after another free, a use after free, or a write past a
block: in a probe all three ran to completion with exit status 0. Its
metadata sits next to user data and is not hardened. `W_DEBUG_ALLOC=1`
selects the guard-page allocator, which catches most of those at the
faulting access or at `free`, at a cost of one mapping per allocation.

Work in progress as this is written will change three rows: crash
reports and PIE on by default (the Rust-gap plan), and `--div-check`,
which makes division by zero the same trap on every target.

## 9. The repository's own supply chain

- **Who writes the code.** Of the latest 300 commits on `main` on
  2026-12-22, 233 carry a `Co-Authored-By: Claude` trailer (200 of the
  221 non-merge commits), and 53 of the 79 merge commits have the
  `claude` login as their author. Most of the compiler, libraries and
  tests were written by an AI model, and how much of that a person has
  read is not recorded anywhere. This document was written the same way.
- **Branch rules.** Asked of the GitHub API: classic branch protection
  on `main` answers "Branch not protected". One repository ruleset,
  `MergeApproval`, is active on the default branch and holds two rules:
  no deletion and no force push. No rule requires a pull request, a
  review or a passing check before a merge, and two repository roles may
  bypass the ruleset. The collaborator list could not be read (the API
  path was refused where this was written).
- **CI.** [ci.yml](../.github/workflows/ci.yml) runs on every push to
  `main` and every pull request: the full suite on x86 and x64 Linux
  under both front ends, coverage, a code-generation differential sweep,
  and arm64 (qemu), win64 (wine), wasm and macOS jobs. Third-party
  actions are pinned by commit hash. No rule makes a merge wait for it.
- **Releases.** Built by [release.yml](../.github/workflows/release.yml)
  on GitHub-hosted runners. The runner images, the pinned actions and
  the account that pushes the tag are trusted.

## 10. Known holes

Rule: a soundness bug found in `compiler/safe.w` gets a line here, with
its issue, until it is fixed. None is open today.

1. **`SHA256SUMS` is not signed**, and release binaries carry no
   signature or attestation. A compromised release or account can
   replace a binary and its checksum together. No open issue.
2. **The seed chain ends at a committed binary.** The `w` file at tag
   v0.1.0 and the 21 seeds before it are not reproducible (section 2).
3. **Release binaries embed the checkout path**, so the same source
   built elsewhere gives different bytes, and the Windows binary matches
   a rebuild only after its path is respelled. No open issue.
4. **Neither the macOS release leg nor CI bootstraps from the pinned
   `w_darwin`.** Both start from a compiler cross-built on Linux, because
   the v0.1.0 `w_darwin` crashed compiling v0.2.0. The published binary
   is reproducible from the Linux chain; the seed itself runs only on
   developers' Macs.
5. **The release allocator misses most heap misuse**, and most of the
   suite runs on it (section 8).
6. **Raw pointer indexing is unchecked** (section 3).
7. **No memory model and no race detection** outside `--safe`.
8. **`--safe` protects no production code**, and its checker has not
   been fuzzed (section 4; [#933](https://github.com/reardan/w/issues/933),
   [#934](https://github.com/reardan/w/issues/934)).
9. **The script profile is not a sandbox** (section 5).
10. **Cells are not hardened against a hostile guest** (section 6).
11. **Binaries are not position independent by default**, have no stack
    canaries on x86 and x64, and die without a message on a fault
    (section 8; [#932](https://github.com/reardan/w/issues/932)).
12. **Division by zero continues with 0 on arm64** (section 8).
13. **`bin/` and the remote cache are trusted without verification**,
    and `wbuildd` has no authentication of its own (section 2).
14. **Merges to `main` need neither review nor a green CI run**
    (section 9).
15. **Fuzzing findings do not fail anything** (section 1).
16. **The seed download's refusal path has no test** (section 2).

## 11. Reporting

Report a vulnerability privately, as [SECURITY.md](../SECURITY.md)
describes. That includes a hole above that is worse than stated here.
