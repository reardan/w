# W versus Rust: plan to close the gaps

Status: in progress. [Progress](#progress) records what has landed and what
it measured; the rest of the doc is the plan as written on 2026-12-22. It follows a measured audit of the W compiler against
Rust taken on 2026-12-15 at `main` `2b24192` (rustc 1.97.0, gcc and clang
from the same cloud image, one 4-core x86_64 Linux VM); the audit's
numbers are summarised in [Baseline](#baseline) so this doc stands on its
own. The maintainer's decisions of 2026-12-16 are recorded under
[Decisions](#decisions). Tracking issues: #932 (Wave 0), #933 and #934
(safety), #935 to #937 (language), #938 and #939 (back end), #940
(compiler speed).

## Progress

As of 2026-12-23. Numbers are from the same 4-core cloud machine as the
audit unless a line says otherwise.

| Unit | State | Result |
| --- | --- | --- |
| W0.1 budgets | Done | `wbench_budget_test` enforces `tools/wbench_budgets.txt`: allocator high-water mark, peak RSS, and lines per 10^9 instructions for the self-compile. The CI job is a patch to apply by hand. |
| W0.2 crash report | Done | x86/x64 Linux programs print the signal and a stack trace by default; the exit status is unchanged. `--no-crash-handler` leaves it out. arm64 Linux has none yet. |
| W0.3 related locations | Done | Human diagnostics print `= note:` lines for the related locations the JSON already carried. |
| W0.4 arity location | Done | The wrong-arity error points at the call. `return type mismatch` still points at the next statement. |
| W0.5 struct comparison | Done | Ordered comparison of struct values is error W0440 unless the type defines `operator<` (B5). |
| W0.6 argument types | Done | W0004 (call-argument type mismatch) is an error. Address-of arguments are not checked yet. |
| W0.7 PIE | Done | x64 Linux output is position-independent by default; `--no-pie` keeps fixed addresses. |
| W0.8 debug-allocator run | Done here | `./wbuild --debug-alloc-only --keep-going tests` puts 1,396 targets on the debug allocator; it found four real defects, fixed in the same change. The nightly job is a patch to apply by hand. |
| A1 pilot | Partly | `lib/framing.w` and the JSON scanners compile under `--safe` with checked readers. The JSON value tree is not ported. |
| A2 adoption record | Done | `docs/projects/safe_mode_adoption.md` holds the friction entries and the cost of each port. |
| A3 checked entry point | Done | `lib/safe_args.w`: `int safe_main(ref WArgs* args)`. |
| A4 parsers | Done | inflate, png, jpeg, bzip2, xz, and the request and response reading of http_server and http_client compile under `--safe`, each with a checked reader and a differential test against the unchecked parser (197,090 inputs for HTTP responses, 166,707 for requests). The checked build costs 1.1 to 1.5 times the instructions on headers and small messages, and 2 to 9 times on megabyte bodies, where it copies byte by byte. |
| A5 soundness fuzzing | Done here | `bin/wsafefuzz`: 14,723 accepted programs run three ways, no finding; with one checker rule turned off it finds the hole. The nightly job is a patch to apply by hand. |
| A6 checked share | Done | `bin/wsafe_share`: 74 files and 13,767 lines compile under `--safe`, 26 of the files libraries and tools (5,029 lines) with no `unsafe:` block. |
| A7 second reader | Open | Waits on the maintainer's decision. |
| B2 privacy | Done | `private` namespace members, and `module private` files with `export`. |
| B3 bounds | Mostly | `interface ordered[T]:` declarations, bounds `[T: ordered + equatable]`, the check at each instantiation, and the check of a fully bounded function's body at its definition (on by default where unreached functions are dropped, and under `w check`). `lib/interfaces.w` holds the shared interfaces. Not done: methods on built-in receivers, the `unbounded-generic` lint, the definition check on other targets and under `--safe`. The design doc's open questions were taken at its own recommendations and are for the maintainer to confirm. |
| B5 comparison operators | Done | `operator<` and `operator==` on structs, with the derived forms and `list.sort()`. |
| C1 wllvm oracle | Done here | 983 test programs built both ways: 945 identical, 38 listed with reasons, none a native miscompilation. Native x64 executes 1.56 times the LLVM build's instructions on the bench set. The scheduled job is a patch to apply by hand. |
| C2 relocation records | Done | Per-definition records, checked by `--reloc-selfcheck`. |
| C3 dead functions and data | Done | Unreached functions, and the globals, enum cells and symbols only they used, are dropped from x86/x64 Linux executables. Hello world x64 is 37,096 bytes with the default crash report and 8,224 with `--no-crash-handler`, from 220,040. |
| D1, D3 profiles | Done | `--memory-profile`, and three lookup fixes from the time profile. |
| D2 release trees | Done | Function-body trees are freed once lowered. Self-compile peak memory went from 243 MB to 39 MB, and from 20.28 to 16.08 x 10^9 instructions. |
| D4 cheaper `check` | Partly | `check` costs 78% of a full compile; the target is 60%. |

Not started: B4, B6, C4 to C6, D5, E1 to E5.

Gate 0 is met once the W0.1 workflow patch is applied. Gate 1 is met:
self-compile peak memory is 39 MB against 80 MB, and hello world is
37 KB against 40 KB. Of Gate 3, all nine parsers have checked readers;
the JSON value tree is the part of them that is not ported.

Workflow patches (this environment cannot push workflow files) are kept
outside the repository and listed on the tracking issues: performance
budgets (W0.1), checked share (A6), debug-allocator nightly (W0.8),
soundness-fuzz nightly (A5), scheduled wllvm oracle (C1).

## Goal and scoreboard

The audit found W ahead of Rust on build speed, binary size and
dependencies, close on run time, and behind on safety in practice,
abstraction, optimisation depth and diagnostics. This plan keeps the leads
and closes the gaps that matter most, in an order where each wave pays for
the next.

Three choices shape it:

- **Use what exists before building more.** The borrow checker and the
  crash handler are in the tree and mostly switched off. Turning them on
  is cheaper than any new feature and moves more rows of the scoreboard.
- **Protect the leads with absolute budgets.** Self-compile went from
  about 0.5 s and 10 MB in October to 2.1 s and 242 MB in December, and no gate
  failed, because the gate compares against a baseline that is refreshed
  with each change.
- **Build on open work.** Safe mode already has issues #697, #698, #699
  and #712. Namespaces landed in #931 and stage their own next steps. The
  optimiser has an unstarted Wave B in
  `docs/projects/codegen_gap_plan.md`. Each workstream below names what it
  extends.

The targets are proposals to tune after the first unit of each workstream,
measured on the same 4-core cloud machine as the audit.

| Measure | Today | Target | Workstream |
| --- | --- | --- | --- |
| Parsers of untrusted input compiled under `--safe` | None. Checked pointers appear in about a dozen of roughly 1,370 non-test source files | All nine named modules, about 7,200 lines | A |
| Run time against `rustc -O`, native x64 | Geometric mean 1.17, worst 1.60 | Mean at or below 1.10, none above 1.25 | C |
| Run time against `rustc -O`, through `bin/wllvm` | Mean 0.86, measured as a yardstick | Not a build mode. Kept as a test oracle and a measure of headroom | C |
| Self-compile, 113,702 lines | 2.1 s, 242 MB peak | Within 1.25 times the streaming front end's time, and under 80 MB | D |
| Hello world | 216 KB, 457 functions | Under 40 KB | C |
| Null dereference, divide by zero, stack overflow in default mode | Exit on a signal with no message | A report with a stack trace | Wave 0 |
| Pointer passed where an integer is expected | Warning | Error | E |
| Human-readable diagnostics | One location | Primary and related locations, as the JSON already carries | Wave 0 |
| Compile-speed gate | Relative to a refreshed baseline, no memory | Absolute floor for lines per second and ceiling for peak memory | Wave 0 |
| Reviews on compiler changes | None on the last eight merged pull requests | A second reader on every change to the checker | A |

## Baseline

What the audit measured, so later runs have something to compare with. Run
times are the best of five, in milliseconds, with equal checksums across
all compilers.

| Program | W native x64 | `bin/wllvm` (clang -O2) | `rustc -O` | `gcc -O2` | W / `rustc -O` |
| --- | --- | --- | --- | --- | --- |
| `tests/bench/sum.w` | 225.4 | 0.3 | 1.2 | 157.3 | not compared; LLVM folds the loop |
| `tests/bench/sieve.w` | 306.0 | 249.9 | 274.1 | 232.9 | 1.12 |
| `tests/bench/matmul_256.w` | 172.5 | 123.9 | 134.9 | 130.3 | 1.28 |
| `tests/bench/sha256_1m.w` | 128.2 | 93.4 | 95.9 | 87.9 | 1.34 |
| `tests/bench/strcmp_sort.w` | 215.6 | 152.7 | 253.2 | 149.9 | 0.85 |
| hash map benchmark (written for the audit) | 405.5 | 293.6 | 401.0 | | 1.01 |
| binary trees (written for the audit) | 168.5 | 118.7 | 105.4 | | 1.60 |

The geometric mean of the six ratios is 1.17 for the native back end and
0.86 through `bin/wllvm`.

| Measure | W | Rust | Note |
| --- | --- | --- | --- |
| Compile 1,000 generated functions | 0.30 s, 44 MB | debug 0.67 s, 150 MB; `-O` 6.3 s, 174 MB | `clang -O0`: 0.31 s |
| Compile 10,000 generated functions (121K lines of W) | 2.3 s, 277 MB | debug 4.9 s, 653 MB | `clang -O0`: 1.6 s |
| Self-compile, 113,702 lines | 2.1 s, 242 MB | | October 2026: 58K lines, about 0.5 s, 10 MB, on a different machine |
| Hello world | 216 KB static, 4 system calls, 457 functions | 4.36 MB default, 64 system calls | Rust tuned for size: 304 KB |
| Toolchain | `bin/wv2` 4.3 MB, no linker or libc | 624 MB | |

In default mode an out-of-range array or list index traps with a stack
trace and a double free is detected, but a raw-pointer overrun and a use
after free are silent, a null dereference and a divide by zero exit on a
signal with no message, and a two-thread increment of a global compiles
and loses updates. Under `--safe` the checker rejected every one of the
audit's ownership and borrowing probes.

## Roadmap

Every lane starts now, and each wave ends on a measured gate.

| Lane | Wave 0: start now | Wave 1: unlock the big units | Wave 2: the big units | Wave 3: finish and widen |
| --- | --- | --- | --- | --- |
| Guardrails | W0.1 to W0.8: budgets and reports | E3: fix lines in errors | E2: warnings to errors | E5: lock files |
| Safety | A1 to A3: pilot on framing and json | A5 to A7: fuzzing, review rule | A4: HTTP and inflate | A4 continues: images, bzip2, xz |
| Language | B1: namespaces (done, #931) | B2, B3 design: privacy, bounds doc | B3, B5, E1: bounds, comparisons | B4, B6: dispatch, sum types |
| Back end | C1: LLVM as yardstick | C2, C3: drop dead functions | C4, C5: optimiser Wave B | C6, E4: allocator, arm64 |
| Compiler speed | D1, D3: measure time and memory | D2, D4: free trees early | W0.1 gate: hold the budget | D5: retire streaming |

Every lane has a unit it can start today without a decision from anyone.
Waves are ordered by dependency, not by calendar. A wave ends when its
gate is met, and each gate is a number from the scoreboard.

| Gate | Opens | Met when |
| --- | --- | --- |
| Gate 0 | Wave 1 | The benchmark gate enforces absolute time and memory budgets, and CI is green under them |
| Gate 1 | Wave 2 | Hello world is under 40 KB and self-compile peak memory is under 80 MB |
| Gate 2 | Wave 3 | Native run time averages 1.10 of `rustc -O` or better, and a generic's bound is checked at its definition |
| Gate 3 | The next audit | All nine parsers compile under `--safe`, and every scoreboard target is met or has a written reason |

Gate 1 sits before the optimiser work on purpose. Whole-function trees and
new passes both cost compile time and memory, so the budget has to be
enforced and the memory recovered before they land.

## Wave 0: guardrails and quick wins

Eight small units with no design questions and no dependence on each
other, tracked in #932. Each is one pull request. Together they stop the
erosion the audit measured and remove its most visible rough edges.

| Unit | Change | Where | Done when |
| --- | --- | --- | --- |
| W0.1 | Add peak memory to the benchmark gate, plus absolute limits that a baseline refresh cannot move | `tools/wbench.w`, `tools/wbench_baseline.txt` | A 10% loss in self-compile lines per second or a 10% rise in peak memory fails CI |
| W0.2 | Install the crash handler at start-up by default, with a flag to leave it out | `lib/crash.w`, where `crash_handler_install()` is called only by programs that opt in | The audit's null dereference, divide by zero and deep recursion probes each print a report and a stack trace |
| W0.3 | Print the related locations in human-readable diagnostics | The diagnostic printer in `compiler/` | A borrow conflict shows both the borrow and the conflicting use, as its JSON form does today |
| W0.4 | Fix the wrong-arity error (W0005), which points at the line of the next statement | Call checking in `grammar/` | A fixture pins the line and column of the call |
| W0.5 | Reject comparison operators on struct values, in plain code and in generic bodies. Both compile silently today | Binary operator checks in `grammar/` | `a > b` on two structs is an error, and `largest[point]` reports it with the instantiation named |
| W0.6 | Make W0004 (a pointer passed as an integer, or the reverse) an error | Type checks in `grammar/`, fixtures | The tree builds clean. The compiler's own sources already do, because the self-host stages build with `--strict` |
| W0.7 | Make `--pie` the default on x64 Linux, with `--no-pie` to opt out | `code_generator/`, `docs/projects/pie_aslr.md` | `verify_x64` and the debugger tests pass with position-independent output |
| W0.8 | Run the test suite nightly under the debug allocator | A scheduled workflow, delivered as a patch | The nightly run is green, or each failure has an issue |

Notes on three of them:

- **W0.2 costs size.** The handler and its stack walker are linked into
  every program until dead-function elimination lands (C3). Measure hello
  world before and after. If the cost is more than a few kilobytes, land
  C3 first and switch the default after it.
- **W0.6 needs a sweep first.** Tests and libraries outside the compiler
  tree do not build with `--strict`, so count the W0004 sites before
  flipping the default. The count decides whether this is a day or a week.
- **W0.8 depends on two allocator fixes.** The October audit recorded two
  debug-allocator defects, an unaligned `malloc(13)` and a shrinking
  `realloc` that faults on its own guard page. Check whether they are
  fixed and fix them first if not. The workflow file itself has to be
  applied by hand, because cloud sessions cannot push to
  `.github/workflows`.

## Workstream A: safety that is used

The checker is real. In the audit it rejected use after move, aliased
mutable borrows, a reference returned to a local and a raw pointer outside
`unsafe:`. Its weakness against Rust is that almost nothing is compiled
with it, so the guarantee covers almost no shipped code. Feature work for
the checker is tracked in the four issues still open from the closed
umbrella #644: generic containers and checked iteration (#697), foreign
boundaries and typed arenas (#698), transfer, share and concurrency
(#699), and more checked targets (#712). This workstream adds the missing
half: real code that uses it, which also tells those issues what to build
next.

| Unit | Change | Done when |
| --- | --- | --- |
| A1 | Port `lib/framing.w` (262 lines) to `--safe` as a warm-up, then `structures/json.w` (774 lines) | Both compile under `--safe`, their existing tests pass, and every `unsafe:` block is counted and justified in a comment |
| A2 | Keep a friction log from A1 and turn each entry into a fix or a comment on the issue that owns it | The log is in `docs/projects/` and each entry links a pull request or an issue |
| A3 | Give checked programs a way to read their arguments. `main(int argc, char** argv)` is rejected under `--safe` today | A checked command-line tool compiles without `unsafe:` |
| A4 | Port the remaining parsers of untrusted input, in order of exposure: `http_server.w`, `http_client.w`, `inflate.w`, `png.w`, `jpeg.w`, `bzip2.w`, `xz.w` | All nine modules are checked and the build compiles them with `--safe` |
| A5 | Fuzz the checker for soundness. Generate programs it accepts that contain no `unsafe:`, run them under the debug allocator, and treat any invalid access as a checker bug | The generator runs in the nightly fuzz workflow and its first week of findings is triaged |
| A6 | Publish the checked share as a number in CI: files and lines compiled under `--safe`, and `unsafe:` blocks per thousand lines | The number appears in the CI summary and cannot fall without a note in the pull request |
| A7 | Add a second-reader rule for `compiler/safe.w` and the audited `lib/safe_*.w` files | Branch protection or a CODEOWNERS entry requires one review that is not from the author |

Order and dependencies:

- A1 to A3 need nothing new and can start with Wave 0.
- A4 depends on generic containers and checked iteration (#697), because
  parsers build lists and maps. If A1 shows that json cannot be ported
  without #697, port the tokeniser half and stop there until it lands.
- A5 is independent and is the cheapest substitute for the outside
  scrutiny Rust's checker has had. A7 is the other substitute. The checker
  is 3,514 lines that every safety claim rests on, and the last eight
  merged pull requests had no review.
- Making `--safe` the default is not in this plan. It becomes a fair
  question once A6 shows most new code already compiles under it.

## Workstream B: abstraction

Rust's traits, closures and module privacy are the largest gap in the
language itself. W has monomorphised generics, struct methods, arithmetic
operator overloading, sum types with exhaustive `match`, and typed
function pointers. It has no way to say what a generic parameter must
support, no private names, and no closures. Closures stay out of this
plan, because #107 was closed as not planned. The cost of that choice is
that callbacks carry their state by hand, and bounded generics (B3) take
over most of the remaining uses.

| Unit | Change | Builds on | Done when |
| --- | --- | --- | --- |
| B1 | Namespaces | #931 | Done: merged 2026-12-16 |
| B2 | Private namespace members, then the opt-in `module private` directive with `export` (#935) | Stage 2 of `docs/projects/namespaces.md` | A use of a private member from outside its namespace is an error, and one library in the tree opts in |
| B3 | Bounded generics: a named set of functions a type parameter must provide, checked when the generic is defined | `docs/projects/generics.md`, which today checks each instantiation like a C++ template | A generic body that calls an operation outside its bound fails at the definition, and a type argument that lacks the bound fails at the call with both locations |
| B4 | Dynamic dispatch through the same interfaces, as a pointer pair of data and function table | B3 | A list of mixed shapes calls `area()` through one interface type, and the cost is one indirect call |
| B5 | Comparison and equality operators for structs | `docs/projects/operator_overloading.md`, which stages them after arithmetic | `sort` and `largest[T]` work on a struct that defines `operator<` |
| B6 | The staged sum-type items: inferred constructors, `?` on `result[T, E]`, `match` as an expression | `docs/projects/sum_types.md` staging list | Each item has its tests and its line in the language reference |

Order and dependencies:

- B1 came first, because B2 attaches privacy to namespace members and
  every later unit adds names that want a home.
- B3 (#936) is decided in outline (2026-12-16): a type satisfies a bound
  by having the functions, with no declaration on the type. A short design
  doc that settles the syntax is still the first deliverable, before any
  code.
- B5 pairs with W0.5. Once a comparison on a plain struct is an error,
  `operator<` is the way to get it back.
- New syntax in B2 to B6 has to be added to `tests/parser_generator/w.pg`
  and to both front ends, and the compiler's own sources cannot use it
  until a release is tagged and `SEEDS` is bumped.

## Workstream C: generated code

W's own back end runs the audit's benchmarks at 0.85 to 1.60 times the
time of `rustc -O`, with a geometric mean of 1.17. The same programs
through `bin/wllvm` average 0.86, which shows that the language and the
front end are not the limit. The gap is in the native back end. The fast
path must not depend on Clang (decided 2026-12-16), so this workstream
closes the gap natively, keeps the LLVM result as a yardstick and a test
oracle, and removes the dead code that every binary carries.

| Unit | Change | Builds on | Done when |
| --- | --- | --- | --- |
| C1 | Keep `bin/wllvm` as a yardstick and a test oracle, not a build mode. Run its differential corpus and the benchmark comparison on a schedule | `docs/projects/llvm.md`. In October, 795 of 801 test programs behaved identically under both back ends | The scheduled job lists its known differences, and each C5 unit reports the distance left to the LLVM result |
| C2 | Per-definition relocation records, so a function's bytes can be moved or dropped after emission | The unbuilt design in `docs/projects/incremental_compilation.md` | A function can be emitted, relocated and still pass `verify` on x86 and x64 |
| C3 | Dead-function elimination from the roots: `main`, exports, address-taken functions and `@used` | C2. `docs/projects/object_files.md` notes that W never drops an unreferenced function today | Hello world drops from 457 functions to what it calls, and its size target is met |
| C4 | Finish whole-function parse before emission | Checkpoint B in `docs/projects/ast_completion_plan.md` | Every function body is a tree before its first byte is emitted, on the default front end |
| C5 | Wave B of the codegen plan: loop-invariant hoisting, subscript strength reduction, profile-driven inlining with cold splitting, and a linear-scan allocator with register arguments between W functions | §5.2 of `docs/projects/codegen_gap_plan.md`, not started. C4, and C2 for cold splitting | Geometric mean at or below 1.10 against `rustc -O` on the audit's six compared programs |
| C6 | Allocation fast path | A profile of the binary trees benchmark, the worst ratio at 1.60 | Binary trees at or below 1.25 |

Order and dependencies:

- C1 is a measuring unit and starts in Wave 0 alongside C2, which needs
  nothing before it.
- C2 unlocks three things at once: dead-function elimination here, cold
  splitting in C5, and the per-definition reuse that incremental
  compilation is waiting on.
- C4 gates C5. The codegen plan says the same, and the audit's "no IR"
  finding is really this: a pass can only see what has been parsed before
  bytes go out.
- C6 should start with a profile, not a design. Through `bin/wllvm` the
  same benchmark runs at 1.13, so most of the gap is code quality that C5
  addresses and the remainder is the allocator's design.
- The run-time target now rests on C4 to C6 alone, which makes it the most
  ambitious number on the scoreboard. A pass that does not fit the compile
  budget goes behind a native `-O2`, so the default build stays fast.
- The existing profile path is not a shortcut. Built with the committed
  profile (`--profile-use=profiles/bench.wprof`), four of the benchmarks
  moved by between minus 6% and plus 6%, which is inside run-to-run noise.
- Vectorisation and whole-function scheduling stay out of the native back
  end, as the codegen plan already decided. With no LLVM release mode,
  programs that depend on them stay slower than Rust. The audit's `sum`
  loop is the clearest case: 225 ms natively against about 1 ms from
  either LLVM-based compiler. That is the accepted cost of a toolchain
  with no dependencies.

## Workstream D: compile speed and memory

Compile speed is W's clearest lead over Rust and the one that is eroding.
The compiler still carries its older streaming front end as a comparison
oracle, which gives a measured floor for the same source on the same
machine. Five modes of the self-compile were timed for this plan on
2026-12-16, twice each, on a machine that was running slower than during
the audit:

| Mode | Wall time | Peak memory |
| --- | --- | --- |
| Default (tree front end, optimiser on) | 2.7 to 3.0 s | 242 MB |
| `check` only, no output file | 2.5 to 2.6 s | 242 MB |
| `-O0` | 2.4 s | 242 MB |
| `--no-inline` | 2.5 to 2.9 s | 241 MB |
| `--streaming` | 1.5 to 1.6 s | 23 MB |

Three things follow. The tree front end costs about 0.9 s and 219 MB over
streaming before any optimisation runs. The optimiser adds roughly 0.3 to
0.5 s on top. And `check` saves almost nothing, so an editor or an agent
asking only for diagnostics pays for a full compile.

| Unit | Change | Done when |
| --- | --- | --- |
| D1 | Attribute the 242 MB. Record allocations by call site through the allocator hooks during a self-compile | A table of the top allocation sites covers 90% of peak memory |
| D2 | Release each declaration's tree and side tables once it is lowered, keeping only what inlining and the checker still need | Peak memory under 80 MB with `verify` and `verify_x64` unchanged |
| D3 | Profile the tree front end's extra 0.9 s with callgrind, the method that found a 19 times speed-up in August (`docs/projects/compiler_performance.md`) | The top five functions are named and each has a fix or a reason |
| D4 | Make `check` stop before lowering and emission | `check` on the compiler's own sources takes at most 60% of a full compile |
| D5 | Retire the streaming front end only after D2 and D3 meet their targets | The scoreboard row for self-compile is green on the release that removes it |

Order and dependencies:

- W0.1 lands first, so every unit here is measured by the gate that will
  hold the result.
- D1 and D3 are measurement and cost a day each. D2's size depends on what
  D1 finds. If most of the memory is trees that are never freed, it is an
  arena per declaration. If it is retained bodies for inlining, the fix is
  to keep only bodies under the inlining size limit.
- D5 is a caution more than a unit. The streaming front end is the only
  proof that this source compiles in 1.5 s and 23 MB. Once it is gone the
  comparison goes with it, so the absolute budget from W0.1 has to be in
  place and met first.
- This workstream and C4 pull in opposite directions. Whole-function trees
  are needed for optimisation and cost memory. Freeing per declaration,
  not per statement, satisfies both.

## Workstream E: type checker, diagnostics, platforms, packages

Four smaller gaps from the audit. None blocks another workstream, so these
fill lanes that are waiting on a review or a release.

| Unit | Change | Builds on | Done when |
| --- | --- | --- | --- |
| E1 | A literal takes the width of its destination. Today `int64 y = 3000000000` stores -1294967296, and `x & 0xffffffff` never masks on x64 | Milestone 1 of `docs/projects/type_system_p0.md`. #931 added the warning for the decimal case | Both examples give the mathematically expected value, after a sweep of the code that relies on the old meaning |
| E2 | Promote one class of type warning to an error per release, starting with W0.6, then a function value assigned to a mismatched function pointer | The warning rows in `docs/language_reference.md` | Each release note lists the class promoted and the tree builds clean |
| E3 | Diagnostics that show the full span and, where the compiler knows the fix, say it | W0.3. The JSON form already carries end columns and related locations | The ten most common errors in the fixture set each have a fix line |
| E4 | Register promotion on arm64, which today is x86 and x64 only | The arm64 register table already in `docs/projects/register_allocation_pgo.md` | `verify_arm64` passes with promotion on, and the Mac target is qualified on a Mac |
| E5 | Lock files, and a fetch step that pins a dependency by content hash | Stage 5 of `docs/package_metadata.txt`, the one stage not built, and `--import-root` | A project with one external dependency builds the same bytes on two machines |

Notes:

- **E1 changes the meaning of existing programs**, so it ships at a
  release boundary with the warning from #931 in the release before it.
  `lib/sha256.w` and other code that builds 32-bit masks at run time keeps
  working either way.
- **E4 is the platform gap that users feel.** The Mac is a first-class
  development host for W, and arm64 is the least optimised of the native
  back ends. The Linux half can be done under qemu in a cloud session. The
  Mac half needs a Mac run.
- **E5 does not need a registry.** A git address plus a hash covers
  reproducible builds, and it keeps W's zero-dependency toolchain. A
  registry can wait until there are outside packages to list.

## How to run it

### Lanes

The workstreams touch different parts of the tree, so five lanes can run
at once. Sizes are in pull requests, not dates: S is one, M is two to
four, L is a wave of about nine like #588.

| Lane | Units | Main files | Size |
| --- | --- | --- | --- |
| Guardrails and diagnostics | Wave 0, E2, E3, E5 | `tools/wbench.w`, `lib/crash.w`, the diagnostic printer | M |
| Safety adoption | A1 to A7 | The nine parser modules, `tools/wfuzz.w` | L |
| Language | B1 to B6, E1 | `grammar/`, both front ends, `tests/parser_generator/w.pg` | L |
| Back end | C1 to C6, E4 | `code_generator/`, `tools/wllvm.w` | L |
| Compiler performance | D1 to D5 | `compiler/`, `grammar/ast_*.w` | M |

### Rules

- One unit per pull request, with its measurement in the description. A
  unit that moves a scoreboard number updates the number in this doc.
- `./wbuild verify` and `verify_x64` on every compiler change, and the 80%
  changed-line coverage rule as today.
- `compiler/safe.w` has one writer at a time. Whoever is working #697 and
  #698 keeps that role, and the adoption lane sends them findings, not
  patches.
- New syntax follows the seed rule: land it, tag a release, bump `SEEDS`,
  and only then use it inside the compiler.
- A pull request says "Part of" its issue until nothing in the issue
  remains.

### Existing work each lane extends

| Lane | Already open or written | Tracking issue |
| --- | --- | --- |
| Safety adoption | #697, #698, #699 and #712, the issues still open from the closed umbrella #644 | #933 for adoption (A1 to A4, A6), #934 for soundness fuzzing (A5) |
| Language | #931 (merged), `docs/projects/namespaces.md`, `generics.md`, `sum_types.md`, `operator_overloading.md` | #935 privacy (B2), #936 bounded generics and dispatch (B3, B4), #937 struct comparison (B5) |
| Back end | `docs/projects/codegen_gap_plan.md` Wave B, `llvm.md` next steps, `incremental_compilation.md` | #938 scheduled oracle run (C1), #939 relocation records and dead-function elimination (C2, C3) |
| Compiler performance | `docs/projects/compiler_performance.md`, and the closed #714 for the checker's compile cost | #940 memory and time (D1 to D4); the gate itself is W0.1 in #932 |
| Guardrails and diagnostics | `docs/projects/pie_aslr.md`, `lint.md` | #932, Wave 0 as a checklist |

### Decisions

Answered by the maintainer on 2026-12-16.

1. **Bounded generics (B3): yes, structural.** A type satisfies a bound by
   having the functions. A short design doc settles the syntax before any
   code.
2. **Release mode through Clang (C1): no.** The fastest build stays the
   native back end with no dependencies. `bin/wllvm` remains a yardstick
   and a test oracle, and the unit that would have taken it to macOS and
   Windows is dropped.
3. **Breaking changes (W0.5, W0.6, W0.7, E1): allowed when they improve
   the language or the compiler.** Each one says in its pull request what
   it improves. Struct comparison, pointer-integer mixing and
   position-independent output change at the next release.
   Destination-typed literals follow one release later, after the warning
   from #931 has shipped in a release.
4. **Review of the borrow checker (A7): open.** Proposed way to settle it:
   run the first three checker changes through a separate review session
   with a written checklist, then keep or drop the rule based on what
   those reviews catch. Nothing else in the plan waits on this.

### Risks

- **The optimiser costs compile time.** Each Wave B unit in C5 is measured
  by the W0.1 gate, and a unit that cannot fit the budget goes behind
  `-O2` instead of into the default.
- **The safe-mode pilot stalls on a missing feature.** The fallback is a
  partial port and a friction log entry, which is still the evidence the
  open safe-mode issues need.
- **Language work waits on releases.** Three releases have been tagged so
  far, the latest in September. B2 to B6 each want one, so a release per
  wave should be part of the plan.
- **Lanes collide in shared files.** `grammar/` is touched by the
  language, back end and performance lanes. Rebase onto `main` before each
  unit and keep units small enough to merge the day they are opened.
