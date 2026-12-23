# Rattle comparison: plan for the bounded additions

Status: plan, 2026-12-22, with implementation under way on the pull request
that adds this file. It follows a comparison of W with Anthropic's Rattle
(github.com/anthropics/rattle, a Rust-like language whose build proves
programs correct down to x86-64 machine code). The proof assistant, the
formal machine model and everything that depends on them are out of scope
by the maintainer's decision of 2026-12-22. Unit letters K, F, T, V and S
are chosen not to clash with A to E in
[rust_gap_plan.md](rust_gap_plan.md).


## Summary

This plan turns the 23 bounded items from the comparison into 18 units in five workstreams and four waves. Fifteen items are built directly, three get a design document before any code, two are already covered by the Rust-gap plan, and three stay out. The proof assistant, the formal machine model and everything that depends on them are excluded.

The idea carried over from Rattle is that a function should state what it needs and what it may do, and that the toolchain should stop the program at the first violation. Rattle proves those statements. W checks them when the program runs, and reports them through the surfaces agents already read.

- **Workstream K, contracts and checks:** `requires` and `ensures` clauses, a trapping-arithmetic build mode, one division-by-zero behaviour on every target, and a warning for discarded results.
- **Workstream F, effects and locks:** `@no_io` and `@no_alloc` marks that the compiler checks through the call graph, and lock levels checked at run time.
- **Workstream T, tests:** a process per test, tests that expect a trap, curated and automatic must-break edits.
- **Workstream V, loop and trust:** watch mode, a thread tracer, a threat model, `w explain`, and a check that each pinned seed can be rebuilt from its predecessor.
- **Workstream S, staged designs:** compile-time evaluation, SIMD kernels and field reflection, each as a design first.

Two constraints shape the order. The test-runner units come first, because every later unit needs a test that says "this must trap with this message", which today takes a separate fixture file and build step. New syntax cannot be used in the compiler's own sources until a release is tagged and `SEEDS` is bumped, so the language units land in wave 2 and their adoption inside the seed-compiled tree waits for wave 3.



## Scope

Every one of the 23 items has a disposition. The W-sized form is what gets built; it is never the proved form Rattle has.

| Item from the comparison | W-sized form | Unit |
| --- | --- | --- |
| Function contracts | `requires` and `ensures` clauses checked at run time | K1 |
| Trapping arithmetic | `--overflow=trap` with a spelling for intended wraparound | K2 |
| One division-by-zero behaviour | The same trap, message and exit status on every target | K3 |
| Must-consume values | A warning when a result or owner returned by a call is discarded | K4 |
| Effect marks on functions | `@no_io`, `@no_alloc`, `@pure`, checked through direct calls | F1 |
| Lock ordering | Mutex levels checked on every acquisition | F2 |
| Test isolation | One forked process per test function | T1 |
| Expected-failure tests | `expect_trap(fn, message)` and skip accounting | T2 |
| Must-break edits | Curated variants plus a nightly operator-flip run | T3 |
| Tests cannot change the product | A gate on where `test_*` functions and `lib.testing` may appear | T4 |
| Watch mode | `wbuildd watch` reruns affected targets on save | V1 |
| Thread tracer | Event rings in the thread and task libraries, rendered by `bin/wtrace` | V2 |
| Threat model | `docs/threat_model.md` with claims linked to tests and a known-holes list | V3 |
| Skill reference files | `w explain CODE`, a "what to copy" table, two new skills | V4 |
| Source-only bootstrap | Reduced to a check that each pinned seed rebuilds from the previous release | V5 |
| Compile-time function evaluation | Design first: an interpreter for functions with no effects | S1 |
| Portable SIMD | Design first: buffer kernels as `asm` bodies, then a vector type | S2 |
| Declarative macros and derives | Design first: compile-time field iteration instead of macros | S3 |
| Generics compiled once | Covered by interface dispatch in the Rust-gap plan (B4), where a generic function takes its methods at run time | none |
| Whole-program optimization | Covered by dead-function elimination and the codegen wave in the Rust-gap plan (C3, C5) | none |
| Closures | Out. Issue #107 is closed as not planned, and Rattle does not change its reasons | none |
| Async syntax | Out. W's tasks are stackful, so sequential code needs no `async` marking; `async.md` keeps syntax deferred | none |
| Rust source on-ramp | Out of this repository. The translators live in w-private | none |

A full source-only bootstrap would need a second implementation of W in another language. V5 buys the part of its value that is cheap: evidence that no seed in the chain was built from anything but its tagged source.

## Waves

| Workstream | Wave 1: no language change | Wave 2: language units | Wave 3: sweep and adoption | Wave 4: defaults and builds |
| --- | --- | --- | --- | --- |
| K contracts and checks | K3 | K1, K4, K2 mode | K2 sweep, contracts in `lib/` | Flip chosen defaults |
| F effects and locks | F2 | F1 | Marks on library APIs | |
| T tests | T1, T2, T4 | T3 | Nightly mutation run | |
| V loop and trust | V1, V3, V4, V5 | V2 | | |
| S staged designs | | | S3, S1, S2 design docs | Approved designs |
| Gate that ends the wave | G1: traps testable, threat model merged | G2: release tagged, `SEEDS` bumped | G3: nightly green with checks on | G4: defaults flipped |

Read each row left to right. Wave 1 changes no language rule, so it can start at once and gives every later unit a way to test a trap. Wave 2 holds the units that add syntax; gate G2 is a release and a `SEEDS` bump, after which the compiler's own sources and the seed-compiled libraries may use the new clauses and marks. Wave 3 is the sweep under `--overflow=trap` and the adoption of contracts and marks in the library, alongside the three design documents. Wave 4 flips the defaults Wes chooses and builds the designs he approves.

## Workstream K: contracts and checks

K makes a function's assumptions part of its signature and makes arithmetic that leaves its type's range stop the program. It follows the pattern `--bounds=on` already set: a compiler flag, an inline check, and a call to a trap helper that prints a message and a stack trace.

| Unit | What | Where | Done when |
| --- | --- | --- | --- |
| K1 | `requires` and `ensures` clauses at the head of a function body, checked at entry and at every exit | `grammar/program.w` and `grammar/ast_function.w` for the clauses, the exit hook in `grammar/defer.w`, a `--contracts=on\|off` flag beside `bounds_mode` in `compiler/compiler.w`, `tests/parser_generator/w.pg`, `tools/wfmt_lib.w` | A failed clause prints its source text, location and a stack trace on x86, x64, arm64 and wasm. With `--contracts=off` the output is byte-identical to the same source with the clauses deleted |
| K2 | `--overflow=trap`: signed `+ - *` that overflows, a computed value that does not fit its narrower destination, and a shift count outside the width all trap | `alu_add`, `alu_sub`, `alu_imul` and the shifts in `code_generator/x86.w`, their arm64 and wasm counterparts, `coerce_narrow_integer` in `grammar/promote.w` | The audit's `overflow.w` probe traps with a message on three back ends, `./wbuild tests` passes under the flag with every wraparound mark reviewed, and the cost on the benchmark corpus is measured |
| K3 | Division by zero traps with one message and one exit status on every target. `INT_MIN / -1` traps under `--overflow=trap` and wraps otherwise | A zero check before `sdiv` on arm64, the crash handler's SIGFPE report on x86 and x64, the table in `docs/language_reference.md` | The `divzero.w` probe prints the same line on x86, x64, arm64 and wasm |
| K4 | A diagnostic when a call's result is discarded and its type is `wresult[T]`, a `result` or `option` sum type, or its function is marked `@must_use` | The expression-statement path in `grammar/statement.w`, a new rule in `compiler/lint.w` | Ships as the opt-in lint rule `unused-result`. The tree is swept, then the rule becomes an always-on warning |

### K1: the clause form

Clauses are lines at the head of the body, before any statement, in the position `asm x86:` blocks occupy today.

```w
int isqrt(int n):
	requires n >= 0
	ensures result * result <= n
	ensures (result + 1) * (result + 1) > n
	int r = 0
	while ((r + 1) * (r + 1) <= n): r = r + 1
	return r
```

- `requires` and `ensures` are contextual, as `own` and `ref` are: a program that already has a symbol with either name keeps its meaning.
- `requires e` is checked after the prologue. `ensures e` is registered through the machinery `defer` uses, so it is emitted at every `return` and at the fall-through end, with `result` bound to the value being returned.
- A failure calls a `noreturn` helper, `__w_contract_trap`, which prints `requires failed: n >= 0` with the function, file and line, then the stack trace. The inliner already discounts calls to `noreturn` helpers, so a function with clauses can still be inlined.
- `w symbols --json` gains `requires` and `ensures` arrays holding each clause's source text, and the generated library reference prints them under the signature. This is the part agents use: the contract is readable without opening the body.
- Left for a second stage: `old(expr)` snapshots in `ensures`, struct `invariant` clauses, and reporting a `requires` that a literal argument violates at compile time.

### K2: where wraparound stays legal

The language reference defines signed wraparound today and says hash functions rely on it, so the flag needs a way to say "wrap here on purpose".

- Unsigned word types (`uint`, `uint32`, `uint64`) keep wrapping under the flag. That covers most hashing and checksum code once it is typed as unsigned.
- `wrap_add(a, b)`, `wrap_sub` and `wrap_mul` are intrinsics that parse as ordinary calls, the way `mul_hi` and `add_carry` do, and lower to the bare instruction.
- `@wrapping` on a function restores wraparound for its whole body, for code such as SHA-256 rounds. The attribute syntax exists in `grammar/object_attributes.w`.
- On x86 and x64 the check is a `jo` to a shared out-of-line stub, on arm64 a flag-setting add and `b.vs`. The induction-variable pass (`compiler/ivopt.w`) is switched off under the flag until it can show its rewritten arithmetic cannot overflow where the original did not.

The sweep is the real cost of K2. Every trap the test suite hits under the flag is either a bug or a place that needs a mark, and the compiler's own sources cannot carry `@wrapping` until the seed is bumped, so the sweep covers libraries and tests first and the compiler tree in wave 3.

### K4: discarding on purpose

`_ := f()` is the spelling for an intended discard; it compiles today, and names that start with `_` are already exempt from `unused-local`. Under `--safe`, owners are already tracked by the checker and stay outside this rule.

## Workstream F: effects and locks

F gives a function a checked statement of what it may do, and gives locks an order that is checked on every acquisition. Rattle's `#[never_panics]` and `#[total]` are left out, because neither can be decided without proofs.

| Unit | What | Where | Done when |
| --- | --- | --- | --- |
| F1 | The compiler computes an effect set for every function and checks it against the function's marks: `@no_io`, `@no_alloc`, and `@pure` for both plus no writes to globals | A new `compiler/effects.w` holding one record per function beside the inliner's (`compiler/inline_table.w`), fed from hooks in the symbol and call emitters (`sym_emit_value`, `sym_emit_call`, `direct_call_record_aux`); marks parsed in `grammar/object_attributes.w`; the raw built-in and system-layer name lists that `compiler/script_profile.w` already keeps | A marked function that reaches a system call fails to compile and the error names the call that brought the effect in. `w symbols --json` reports `effects` for every function. `verify` is byte-identical, because the unit emits no code |
| F2 | Mutex levels: `mutex_init_level(m, level)`, and a per-thread record of held levels. Taking a lock whose level is not below every level already held traps with both acquisition stack traces | `mutex_lock` and `mutex_unlock` in `lib/thread.w`, `lib/task_sync.w`, the guarded mutex in `lib/safe_thread.w`; thread-local storage from `docs/projects/thread_local.md` | A test that takes two locks in the wrong order traps on a single thread, with no deadlock needed to see it. The suite passes with levels assigned in the task runtime, the executor and the thread pool |

### F1: how the set is computed in a single pass

W requires a function to be defined or declared before its first use, which is what makes this cheap.

- The set has five members: `io` (a raw system-call built-in, an `extern` call), `alloc` (`new`, the allocator, growth of a built-in container), `global_write`, `asm` (an `asm` body or `raw_asm`, treated as every effect) and `indirect` (a call through a function pointer, treated as every effect).
- A direct call adds the callee's set. A callee defined earlier has a computed set. A callee known only by a prototype contributes what the prototype's marks allow, or every effect when it has none; its definition is checked against those marks when it arrives.
- A generic or inlined body is computed where it is instantiated, as the script profile already does for its checks.
- Marks are attributes, and the seed rejects an attribute it does not know (`error: unknown attribute`), so sources the seed compiles can carry marks only after the release in gate G2. Libraries outside that set, tests and tools can use them at once.

The computed set is useful without any marks. An agent can ask `w symbols --json` which functions in a module reach the network or allocate, and the script profile can later gate per function where today it gates per file.

### F2: what the level check catches

The safe-mode guide states that the checker does not prevent deadlock. A level check does not prevent it either, but it turns a deadlock that needs an unlucky schedule into a trap on the first run that takes the locks in the wrong order. A mutex with level 0 is unleveled and is never checked, so existing code is unaffected until levels are assigned. The same record catches a thread that exits while holding a lock and an unlock of a lock the thread does not hold.

## Workstream T: tests

T comes first because K and F are made of traps, and a trap is awkward to test today. A W test file runs all its `test_*` functions in one process that exits at the first failed assertion, so "this call must trap with this message" needs its own fixture file and a build step with `expect_fail`.

| Unit | What | Where | Done when |
| --- | --- | --- | --- |
| T1 | `--isolate` and `W_TEST_ISOLATE=1`: the runner forks before each test, waits with a per-test timeout, records pass, fail or signal, and carries on. The summary names every failing test | `__w_run_tests` in `lib/testing.w`, `fork` from `lib/syscalls_linux_x86.w` and its per-architecture siblings; on Windows the runner re-executes itself with `--filter`; wasm stays sequential | A fixture with a passing test, a failed assertion and a null dereference reports one pass and two failures and exits 1. The whole suite is green under the flag and its wall time moves by less than 5% |
| T2 | `expect_trap(fn, text)` runs a function in a forked child and passes only if it dies by a W trap whose report contains the text. `test_skip` calls are counted in the summary | `lib/assert.w`, `lib/testing.w`, `lib/ci_skip.w` | The traps of K1, K2, K3 and F2 are each tested by an ordinary `test_*` function, with no new fixture files |
| T3 | `bin/wmutate`. Curated variants: a list of edits that must each make a named target fail. Automatic run: flip one operator or constant on sampled covered lines and report the edits no test notices | A new `tools/wmutate.w` over the scratch-tree support in `tools/wtest_scratch.w`, target selection from `bin/wtest changed`, covered lines from `tools/wcoverage_lines.w` | Twenty curated variants are in `tests`, at least ten of them in `compiler/safe.w`, one per checker rule. The automatic run is a nightly report that never fails the build, and its first list of survivors is triaged |
| T4 | A gate: a zero-argument `test_*` function outside a `*_test.w` or fixture file is reported, and so is an import of `lib.testing` from a module that a non-test program imports | `compiler/test_registry.w` for the warning, `metadata_check` for the import rule | The tree is clean. Today eight non-test files import `lib.testing`; each is a fixture or is renamed |

### T1: what isolation will turn up

Tests in one file that depend on an earlier test's leftover state pass today and fail under a fork per test. Each of those is a finding, and the unit's sweep fixes them. Isolation is default-on in `./wbuild tests` once the sweep is done; `--isolate=off` keeps the single-process mode for stepping through a test under `wdbg`.

### T3: why curated variants start in the checker

The Rust-gap plan asks for soundness fuzzing of the borrow checker (A5) and a second reader for `compiler/safe.w` (A7). A variant that deletes one rule and names the fixture that must then fail is the cheapest evidence that each rule is tested. The line-coverage plan already lists an operator-flip smoke run as not started; the automatic half of T3 is that item.

## Workstream V: loop and trust

V holds the units that change no language rule: two tools, two documents and one check. None of them touches the compiler's code generation, so they can run beside any other lane.

| Unit | What | Where | Done when |
| --- | --- | --- | --- |
| V1 | `bin/wbuildd watch TARGET...` reruns the named targets when a file in their input closure is saved. With `--changed` it runs what `wtest changed` selects. `check --watch FILE` streams diagnostics per save | `tools/wbuildd.w`, which already holds inotify watches, a warm manifest and content hashes; `lib/inotify.w` | An end-to-end test saves a file and sees the rerun start within one second. An idle watcher uses no CPU. Linux only; the Mac falls back to polling |
| V2 | Thread and task tracing. With `W_TRACE_THREADS=FILE` set, the libraries record spawn, exit, lock wait, lock acquired, unlock, condition wait, task park and task resume into per-thread rings. `bin/wtrace` prints a per-thread timeline, the longest waits, and any wait cycle with both stacks | `lib/thread.w`, `lib/task.w`, `lib/task_sync.w`, a dump on exit and from `lib/crash.w`, a new `tools/wtrace.w`. `wexec` sends SIGQUIT before killing a step that times out, so a hung test leaves a trace | A test that deadlocks two threads on purpose yields a report naming both locks. With the variable unset, the thread benchmarks move by less than 1% |
| V3 | `docs/threat_model.md`: what W promises and does not, the trust roots (seed binaries, release hosting, the build cache, remote execution), exactly what `--safe`, `--profile=script` and `wvm` cells claim, the run-time defaults, and a known-holes list | A new document linked from `README.md` and `SECURITY.md` | Every claim links to the test target that backs it or is marked untested. Wes has read it |
| V4 | `w explain W0005` prints what a diagnostic means, a minimal example and the fix. `AGENTS.md` gains a "what to copy" table from task to exemplar file. Two skills are added: one for `--safe`, one for contracts and effect marks | One markdown file per code under `docs/diagnostics/`, a ratchet file of codes still without one, `compiler/cli.w` for the subcommand, `.cursor/skills/`, `tools/skills_check.w` | The 40 codes most frequent in the fixture suites and every `safe:` message have an entry. The ratchet count can only fall |
| V5 | A seed-chain check: rebuild each pinned seed from the source at its tag with the previous release's seed, and compare the sha256 with the pin | A new `tools/seed_chain.w`, a step in the release workflow delivered as a patch, a section in `docs/release.md` | The chain from the first published release to the current pin is verified, or each break is written down in V3's known-holes list |

### V2: how it differs from Rattle's tracer

Rattle's tracer adds probes to a copy of a finished executable. W's blocking primitives live in a handful of library files, so the events can be recorded there with no compiler work and no binary rewriting. The cost when tracing is off is one predictable branch per event site. Output is a text report first; a trace-event JSON export for a timeline viewer is a later option.

### V3: what the document has to admit

Rattle's threat model is credible because it lists its own holes. The W version has material for the same honesty: the Linux seed's lineage is a chain of binaries, `SHA256SUMS` is not signed, the macOS release leg does not cold-bootstrap from the pinned `w_darwin` seed (`docs/release.md`), the release allocator detects only an immediate double free outside its debug mode, and `--safe` covers about a dozen source files. Any soundness bug found in `compiler/safe.w` gets a line there until it is fixed.

### V4: why per-code files

`compiler/diagnostics.w` has 441 code rows. Keeping the explanations as files outside the compiler keeps the seed-compiled tree unchanged and lets an agent read one without building anything. The JSON diagnostic gains an `explain` field with the file's path.

## Workstream S: staged designs

S holds the three items that are too large to commit to from a comparison table. Each gets a design document under `docs/projects/` with a small prototype, and Wes decides from that whether it is built.

| Unit | Design question | Depends on | The design is done when |
| --- | --- | --- | --- |
| S1 | Compile-time function evaluation. `const` initializers and array lengths may call functions whose effect set is empty, run by an interpreter over the retained tree with a step limit | F1 for the effect set; checkpoint B of the AST plan (C4 in the Rust-gap plan), so a whole function is a tree before it is needed | A prototype computes a CRC table at compile time and the bytes match the run-time table on x86 and x64, from both a 32-bit and a 64-bit host compiler |
| S2 | SIMD in two stages. Stage 1: `lib/simd.w`, buffer kernels (add, multiply, dot product, sum, min, max, byte search) as `asm x64` and `asm arm64` bodies with a portable W body as fallback and test oracle. Stage 2: a `simd[T, N]` value type with lane-wise operators | Stage 1 needs packed SSE2 and NEON encodings in `libs/asm/`, which has none today. Stage 2 waits for the register allocator in C5, because `code_generator/sse.w` uses XMM registers only inside a single operation | Stage 1 is specified with its kernel list and measured on `lib/tensor.w`'s CPU fallback. Stage 2 has a written go or no-go |
| S3 | Field reflection in place of derives: a compile-time `for f in fields(T):` inside a generic function, expanded once per field at instantiation. It would generate equality, ordering, hashing, printing and the JSON codec from one mechanism | B3 (bounded generics) and B5 (struct comparison) in the Rust-gap plan, which decide what a generated `==` plugs into | The document shows `equals[T]`, `hash[T]` and `to_json[T]` written with it, and says whether `grammar/json_builtin.w`'s special case can be retired |

### Why an interpreter for S1

The REPL already compiles and runs code inside the compiler's process, so running a function at compile time looks free. It is not, because W cross-compiles: the x64-hosted compiler builds x86, arm64 and wasm programs, and a constant must have the value the target would compute. `verify_x64` exists to prove that output does not depend on the host word size, and native execution would break that. An interpreter that follows the target's word size keeps it.

### Why not macros for S3

A macro system multiplies the cost of every surface that reads W source: the second grammar in `tests/parser_generator/w.pg`, `wfmt`, the frozen diagnostic fixtures and `wlsp`. W already generates tables and code with ordinary W programs run as build steps. The remaining need is per-field boilerplate, and reflection answers that with one construct that existing tools can parse.

## Gates and rules

Each wave ends at a gate, and the second gate is a release, because that is the only way new syntax reaches the sources the seed compiles.

| Gate | Ends | Condition |
| --- | --- | --- |
| G1 | Wave 1 | `expect_trap` and `--isolate` are in `lib/testing.w` and the suite is green under isolation. The threat model is merged |
| G2 | Wave 2 | K1, K4, F1 and the K2 attribute and intrinsics are merged with `verify`, `verify_x64`, `verify_arm64` and `verify_pgo` green. A release is tagged at that commit and a follow-up pull request bumps every `SEEDS` line to it |
| G3 | Wave 3 | A nightly run of `tests` with `--overflow=trap`, contracts on and lock levels assigned is green, or each failure has an issue. The measured cost of each check is in the plan |
| G4 | Wave 4 | The defaults Wes chose are flipped, each in its own release with a note saying what it improves |

Rules for every unit that changes the language:

- It is made in both front ends, streaming and AST, until the streaming one is retired, and `--ast-required` passes.
- It is added to `tests/parser_generator/w.pg`, and `bin/wfmt` formats it and is idempotent on it.
- Its diagnostics get codes in `compiler/diagnostics.w` and fixtures with `# expect_stderr:` lines in the same commit.
- It has a test that reaches at least 80% of its changed executable lines in `compiler/`, `grammar/` and `code_generator/`.
- Its own implementation uses only syntax the pinned seed (v0.3.0) accepts.
- A check that emits code has an off switch, and off is byte-identical to the source without the construct.

Dependencies on the Rust-gap plan (`docs/projects/rust_gap_plan.md`, PR #941):

| This plan | Needs | Why |
| --- | --- | --- |
| K3 | W0.2 | The x86 SIGFPE report comes from the crash handler being installed by default. Today the probe dies with exit status 136 and no message |
| K4 | E2 | The promotion from lint rule to warning follows the one-class-per-release cadence |
| T3 | A5, A7 | Curated variants in `compiler/safe.w` are evidence for the checker's soundness work |
| S1 | C4 | A function must be a whole tree before it can be interpreted |
| S2 stage 2 | C5, extended | A vector type needs the register allocator, and more than C5 as written: unit B4 of `codegen_gap_plan.md` allocates scalar and pointer locals only, so a float/XMM register class has to be added to it first (`docs/projects/simd.md`, "What is actually missing") |
| S3 | B3, B5 | Generated comparison plugs into bounds and struct operators |

Files where the two plans will collide if run in parallel: `grammar/statement.w`, the flag block in `compiler/compiler.w`, `compiler/inline_table.w` and `lib/testing.w`.

## Decisions

Five choices change what gets built. The maintainer asked for the plan to be
implemented on 2026-12-22 without changing any of them, so the implementation
proceeds on the option each one assumes. Options 1, 3, 4 and 5 are reversible
by a flag or a rename. Option 2 (the default flip in wave 4) is a breaking
change and is not made until the wave 3 sweep has produced its cost numbers
and the maintainer has seen them.


1. **Are contract checks on by default?** Assumed yes, like `--bounds=on`, with `--contracts=off` to strip them. The alternative is opt-in, which risks the outcome the Rust audit found for `--safe`: present and unused.
2. **Does trapping arithmetic become the default after the sweep?** Assumed yes for signed arithmetic, with unsigned types still wrapping and `--overflow=wrap` to opt out. This is a breaking change to a behaviour the language reference defines today. The alternative keeps wraparound as the default and runs the trapping build only in the nightly job.
3. **Clause spelling.** Assumed body-leading `requires EXPR` and `ensures EXPR` lines. The alternative is attributes, `@requires(EXPR)`, which need no contextual keywords but put expressions inside attribute syntax that today holds only literals.
4. **Effect marks: three names or one?** Assumed `@no_io`, `@no_alloc` and `@pure`. A smaller start is the computed set in `w symbols --json` with no marks at all, which costs no syntax and can ship before G2.
5. **Which S designs to write.** Assumed all three, in the order S3, S1, S2, since S3 feeds work already planned and S2 is furthest from W's current back end.

Closures and async syntax stay out under the existing decisions (#107 and `async.md`). If either should be reopened in light of Rattle, that is a sixth decision.

## Implementation notes

Changes made to the plan while implementing it:

- **K3 does not wait for W0.2.** Every native back end emits an explicit
  zero-divisor check that calls a trap helper, the way `--bounds=on` does,
  so the message and exit status are the same on every target whether or
  not the crash handler is installed. `--div-check=off` removes the check.
- **K2 has a comment form for seed-compiled sources.** The seed rejects an
  attribute it does not know, so `@wrapping` cannot appear in the
  compiler's own sources before gate G2. A `# overflow: wrap` comment on a
  function's definition line means the same and is invisible to the seed.
- **V5 runs in wave 1** beside V3, because the threat model cites its
  result.
- **K3's `INT_MIN / -1` wrap is part of `--div-check=on`.** With
  `--div-check=off` the x86 family keeps SIGFPE, so that off stays
  byte-identical. The flag is whole-program (it covers the runtime),
  unlike `--bounds`. REPL and debugger sessions, GPU kernels and
  `bin/wllvm` do not carry the check.
- **V1 spells `check --watch FILE` as `bin/wbuildd watch --check FILE`**,
  and the Mac prints an unsupported message instead of polling.
- **V5 follows the SEEDS file at each tag, not release order.** v0.3.0 was
  bootstrapped from v0.1.0, and v0.1.0 from a seed committed in its tree.
  Release binaries embed their checkout path, so `tools/seed_chain.w`
  rebuilds inside a mount namespace at the runner's path.
- **V4 has entries below a code.** Every `safe:` message shares W0413, so
  each has its own `W0413-<slug>.md` file and `w explain '<message>'`
  finds it.
- **T1's default per-test deadline is 300000 ms**, not 60000: one real
  test takes 40 s alone and crossed 60 s under load.
- **K1 emits `ensures` at every exit after the deferred statements**, not
  through the `defer` list itself. Clauses belong to the definition: a
  prototype or extern declaration cannot carry them (W0486), and
  generators, asm functions and GPU kernels reject them. `--contracts=off`
  is byte-identical to the source with the clause lines emptied, not
  deleted, because an executable records every statement's line.
- **K2 does not check a constant shift count at compile time**, because
  `if (__word_size__ == 8): x = y << 40` is how W code selects by target.
  `uint32` wraps on every target; `char`/`byte` destinations accept -128
  to 255. `$W_FLAGS` adds compiler options to plain compiles so existing
  targets can be rebuilt under the flag.
- **K4 lets `_` be declared again by `:=` in one block** (it was W0008),
  or the deliberate-discard spelling would work once per block. It also
  adds `check --lint-closure`, because a tree-wide sweep cannot lint the
  623 files that are not valid roots.
- **F1 treats a call to a function that never returns as no effect**, or
  nothing with an index or a division could be `@no_io`. Reading `m[key]`
  is every effect (a default-factory map calls a function pointer), and
  constructing a map is `io` and `global_write` as well as `alloc`.
- **V2 hooks `exit()`** (`lib/exit_hook.w`), the one place that sees a
  return from main, a failed assert and a run-time trap.
- **Gate G2 needs the maintainer.** Tagging a release and bumping `SEEDS`
  happens after the wave 1 and wave 2 pull request is merged.

## Status

Waves 1 and 2 landed on 2026-12-23, wave 3 (the sweeps, adoption and the
three designs) later the same day. Gate G1 is met on Linux: the suite is green
with a process per test, which is now the runner's default there. Gate G2
(release and `SEEDS` bump) waits for the maintainer, and so do wave 4's
choices: the `--overflow` default and which of the S designs to build.

| Unit | State |
| --- | --- |
| K1 | done: clauses on plain functions, methods, generics, with `defer` and under `--safe`; W0480 to W0492; `--contracts=on\|off`; first adoption in `lib/window.w`. A `requires` on a small hot function costs about 30% in a 300M-iteration loop (504 to 654 ms on x64); the self-compile is unchanged. Left for the second stage as planned: `old(expr)`, struct invariants, compile-time refutation. Second adoption: 111 functions in 20 library files (168 `requires`, 39 `ensures`), each file with an `expect_trap` test; no caller broke a clause |
| K2 | done: all four checks on x86, x64, arm64 and wasm in both front ends (`docs/projects/overflow_trap.md`); the compiler self-hosts under the flag for both word sizes (`overflow_self_host_test`); on the merged tree, of the 1,960 members of `tests` and `tests_x64` that do not depend on a bootstrap stage, 1,953 pass under `W_FLAGS=--overflow=trap`, three stop and are listed with a reason in `tools/overflow_suite_stops.txt`, and four stop with or without the flag on the machine of the sweep (`bin/overflow_suite`, `./wbuild overflow_suite_check`; the nightly workflow is a patch). The sweep added marks to 112 functions and found six defects, three of them in the default build (trap helpers called before their definition jumped to address 0; `st_write_dec` wrote in front of its buffer on x64; 16.16 products in `libs/extras/mermaid/rough.w` were wrong on x86). Cost on the x64 self-compile: +3.65% instructions, +1.76% size; on the benchmark corpus +5.6% to +118% (the top is `matmul_256`, where the flag also turns the induction-variable pass off). The default stays `wrap` until the maintainer decides; the arm64, wasm, win64 and darwin suites are not swept |
| K4 | done: `unused-result` is an always-on warning in every file compiled (W0520 to W0522), with `@must_use` and `_ := f()` (W0523, W0524); interactive entries exempt; 130 library functions marked (21 + 109); the marks found 33 discards, 9 of them bugs, all fixed; whole tree swept, findings only in the rule's fixtures; opt-in `unused-value` (W0527) for a dropped `f() == 0` or `a + b`. Next: mark the seed-graph and sha-pinned functions listed in docs/projects/unused_result.md after the `SEEDS` bump |
| K3 | done: `--div-check=on\|off`, default on; `docs/projects/division_check.md`. x64 self-compile: +0.019% instructions, +2.2 KB of code |
| F1 | done: `compiler/effects.w`, W0500 to W0503, 19 `@pure` library helpers, `@assume_pure` as the one trust escape; self-compile +0.35% instructions, +480 KB peak memory. The design doc is `docs/projects/effect_marks.md` (`effects.md` is the graphics effects doc). Adoption: 223 marks in 29 library files. `__w_hash_seed_init` is now a trusted root that is `alloc` only (109 library functions lose `io`; 241 once `lib/container.w`'s three generics are marked after the seed bump). Of 11,673 library functions 36% have an empty set, 30% only allocate, 15% do I/O and 19% are `indirect`. S1 should key on the empty set |
| F2 | done: `mutex_init_level`, `task_mutex_new_level`, `safe_mutex_new_level`; levels assigned in the executor and the task runtime (the thread pool has no mutex to level). An unleveled lock/unlock pair is unchanged at 17 ns; a leveled pair costs about 50 ns (x64) to 60 ns (x86) |
| T1 | done on Linux: process per test is the runner default (`--isolate=off` / `W_TEST_ISOLATE=0` turn it off; macOS, Windows and wasm stay single-process), with per-file `testing_file_setup` / `testing_file_teardown` hooks. 2101 of 2109 umbrella targets pass under it (the 8 others fail for reasons outside the unit); 1348 run steps measured +1.3% wall, +0.4% CPU. One opt-out (`resource_leak_fixture`). Open: Windows re-exec, the default on macOS |
| T2 | done: `expect_trap`, `expect_exit` (`lib/expect_trap.w`), capability skips counted |
| T3 | done: `bin/wmutate` (curated, `auto`, `sites`, `nightly`); `mutate_test` runs 44 variants in `tests` (25 in `compiler/safe.w`), about one minute on four cores; first automatic runs triaged in `docs/projects/mutation_testing.md` (safe.w, 60 mutants: 31 killed, 9 more by topical suites, 4 untested refusals named, 3 undetermined). The nightly workflow is a patch; three surviving checker edits are in `tests/mutate/open.txt` |
| T4 | done: warning W0460, `metadata_check` import rule |
| V1 | done: `bin/wbuildd watch` (`TARGET...`, `--changed`, `--check FILE...`), gate `wbuildd_watch_test`; save-to-rerun 100 to 104 ms; Linux only, the Mac prints an unsupported message instead of polling |
| V2 | done on Linux x86/x64: recording, dump (exit, crash, SIGQUIT), `bin/wtrace`, the wexec SIGQUIT grace period. Cost with the variable unset: a lock/unlock pair 16.84 to 16.80 ns (x64), inside noise. Not done: other targets, Chrome trace export |
| V3 | written (`docs/threat_model.md`) and linked from `SECURITY.md`; waiting for the maintainer's read |
| V4 | done except "every `safe:` message has an entry": 34 of about 196 are written, the rest are ratcheted in `docs/diagnostics/TODO-W0413.txt`; 53 of 441 codes have a file. The contracts and effect marks skill is `.cursor/skills/w-contracts-effects/SKILL.md`; the entries for W0480 to W0492, W0500 to W0503 and W0520 to W0526 were reread and 15 rewritten |
| V5 | done: 16 of 16 release assets reproduce byte for byte (`docs/release.md`, "Seed chain"); the workflow step is delivered as a patch |
| S3 | designed: `docs/projects/field_reflection.md`, with a source-to-source prototype (`tools/wreflect.w`, `field_reflection_test`). `equals`, `hash`, `compare`, print, `to_json` and `from_json` are written with `for f in fields(T):`; the flat equality expansion is the same size as the hand-written function (62 and 440 bytes on x64). No `w.pg`, `wfmt` or `wlsp` change. `grammar/json_builtin.w` could be retired but the recommendation is to ship a library codec beside it first. Waiting for the maintainer's decisions (10 open questions, each with a recommendation) |
| S1 | designed: `docs/projects/compile_time_evaluation.md`, with an evaluator prototype (`tools/const_eval_core.w`, `tools/wconsteval.w`, `const_eval_test`). A CRC-32 table and two word-size-sensitive tables evaluated for a 4-byte and an 8-byte word by a 32-bit and a 64-bit build of the evaluator equal the run-time tables on x86 and x64. Recommended: implicit evaluation where a constant is already required, gated by an empty effect set, callee re-parsed from its span on demand (68 KB) instead of keeping effect-free trees (about 32 MB). Stage 0 (array lengths as constant expressions) needs no evaluator; stages 2 and 3 follow C4's function record. Waiting for the maintainer's decisions (10 open questions) |
| S2 | designed: `docs/projects/simd.md`. Prototype: `tests/simd_proto.w` (dot, axpy, byte search; SSE2 on x64, NEON dot on arm64), measured at 28 to 52x on kernels and 29 to 33x on `lib/tensor.w`'s fallback matmuls. Packed SSE/SSE2 encodings landed in `libs/asm/x86_encode.w` (`asm_enc_packed`, encode side); NEON is not in the A64 assembler. Recommendation: build stage 1; stage 2 no-go until the allocator has a float register class, which unit B4 of `codegen_gap_plan.md` (what C5 points to) does not include as written. Ten decisions pending |

### Waiting for the maintainer

- **Gate G2**: tag a release at the merge commit and bump `SEEDS`. Until
  then nothing in `bin/wv2 deps w.w` may use a contract clause, a mark
  or a second `_ :=`; the lists of what to mark afterwards are in
  `docs/projects/unused_result.md` ("After the `SEEDS` bump") and
  `docs/projects/effect_marks.md` (the three generics of
  `lib/container.w`).
- **The `--overflow` default.** It is still `wrap`. The numbers for the
  decision are in `docs/projects/overflow_trap.md` ("Should `trap` be the
  default?"): +3.65% instructions and +1.76% size on the self-compile,
  +5.6% to +118% on the benchmark corpus, 112 functions marked, six
  defects found, the arm64, wasm, win64 and darwin suites not swept.
- **Two behaviour changes that landed and can be reverted singly**:
  `unused-result` is an always-on warning (an error under `--strict`),
  and the test runner forks a process per test on Linux.
- **The S designs**: ten questions each, with a recommendation, at the
  end of `docs/projects/field_reflection.md`,
  `docs/projects/compile_time_evaluation.md` and `docs/projects/simd.md`.
- **Three workflow patches** that a cloud session cannot push: the seed
  chain step for the release workflow, the nightly mutation run and the
  nightly `overflow_suite_check` run.
- **`docs/threat_model.md`** wants a read; it notes that `main` has no
  branch protection.
- **macOS**: isolation is off by default there because the suite has
  never run isolated on a Mac. `W_TEST_ISOLATE=1 ./wbuild tests_darwin`
  on a Mac is the check before turning it on.
