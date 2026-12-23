# Testing

How W's tests are written and run, and the tools around them: the
`lib/testing.w` runner (summary, filter, process per test, leak checks),
execution coverage,
compiler performance tracking, and the flaky-test policy. Issue #538
introduced the runner features, `bin/wcoverage`, the `wbench` baseline
and this policy.

Writing a test is covered in `AGENTS.md` and `CLAUDE.md`: create
`tests/foo_test.w` (or `lib/foo_test.w` next to the module), import
`lib.testing`, write zero-argument `test_*` functions, and add
`# wbuild:` directives for expectations and extra steps
(`tools/wbuildgen_lib.w` documents the vocabulary). Test functions and
the `lib.testing` import belong in `*_test.w` files and fixtures only;
[two gates](#tests-cannot-change-the-product) enforce that.

## CI partitions

The full suite (`tests tests_interop`) and required-AST suite each run in four
isolated jobs. `wexec --shard I/4` partitions the generated manifest's runnable
roots, preserving each root's dependencies. New targets enter the partition
automatically. The aggregate checks retain the names `Full test suite` and
`Required AST test suite`, and fail if any corresponding shard fails or is
cancelled. Required-AST shards use the transformed manifest, preserving the
existing no-fallback gate.

Each job uploads its log and `ci-timings.jsonl`, and summarizes the slowest
targets. Initial assignment is deterministic round-robin; `--shard-costs` can
use prior timing reports for duration-based balancing. All shards must use
the same timing input. See [executor sharding](projects/wexec.md) for local
commands and the timing format.

Compiler coverage uses a preparation job, four instrumented test jobs, and a
merge job. Its existing informational/nonblocking policy remains, but failed
or missing test runs produce a failing completeness result instead of a green
coverage report. See [parallel coverage](projects/line_coverage.md#parallel-coverage-jobs).
Sharding reduces elapsed time by using more runners; shared dependency work
can increase total runner time. Build-cache policy is unchanged.

## The runner (`lib/testing.w`)

Importing `lib.testing` provides `main()`. The compiler registers every
zero-argument `test_*` function, and the runner calls them in
definition order. Each test prints `Run: 'test_x()'` and then
`Test 'test_x()' passed!`. The run ends with a summary line and
`All tests passed!`:

```
Summary: 12 passed, 0 failed, 0 skipped
All tests passed!
```

A failing assertion (`lib/assert.w`, or `assert_near`) prints its
message and a stack trace, then the runner prints a summary and the
failing test's name before exiting 1. The summary includes earlier
passing tests, leak failures, and this assertion failure. Later tests
remain unrun; they are not counted as filtered/skipped. Assertions
remain fail-fast, while leak-check failures let the remaining tests run.
Programs importing only `lib.assert` retain their existing diagnostics
and exit behavior without a runner summary.

### Running a subset

```sh
bin/foo_test --filter parse            # tests whose name contains "parse"
bin/foo_test --filter=parse,lexer      # either substring
W_TEST_FILTER=parse bin/foo_test       # same, from the environment
bin/foo_test --list --filter parse     # print the selected names, run nothing
```

Tests that do not match are counted as `skipped`, and the summary
names the filter. If the argv form and `W_TEST_FILTER` are both set,
argv wins. A filter that matches no test fails the run with
`Tests FAILED: the filter matched no test.`, so a typo cannot pass
silently, including with `--list`. A missing value after `--filter`
exits 2 with a usage diagnostic.

`--shard I/N` (also `--shard=I/N`) partitions tests by their zero-based
index in definition order modulo `N`. For example, `--shard 0/4` runs
indices 0, 4, 8, …; the four shards together run every test exactly once.
Shard membership is determined before filtering, so adding `--filter`
does not move a test between shards. `--list --shard 0/4` lists that
shard without running it. The summary includes `[shard 0/4]`.

Both integers must be decimal, with `0 <= I < N <= 2147483647`; invalid
arguments exit 2. A shard selecting no test, including after filtering,
exits 1 in both run and list modes. This makes accidental empty CI shards
visible. The runner ignores other arguments, so a test that reads its
own argv keeps working.

The `ast_expression_test` build target schedules eight such shards,
`ast_expression_test_0` through `ast_expression_test_7`, after a shared
`ast_expression_test_prepare` builds the test binary and its REPLs. Its
scratch files use process IDs, so those runners can safely overlap.

### Process per test

By default a test file runs all its `test_*` functions in one process,
which exits at the first failed assertion. With `--isolate` (or
`W_TEST_ISOLATE=1` in the environment) the runner forks before each
test, runs that one test in the child and waits for it:

```sh
bin/foo_test --isolate                      # one forked process per test
W_TEST_ISOLATE=1 bin/foo_test               # same, from the environment
bin/foo_test --isolate --test-timeout=5000  # kill a test after 5 s
bin/foo_test --isolate=off                  # one process, whatever the environment says
```

A test passes when its child exits 0. A failed assertion (exit status
1), a fatal signal and a timeout each fail that one test, and the next
test still runs. Each failing test gets a verdict line where it ran, and
the summary lists them all again before the run exits 1:

```
Test 'test_fails_an_assertion()' FAILED: exit status 1.
...
Summary: 1 passed, 2 failed, 0 skipped [isolated]
Failed tests:
  test_fails_an_assertion: exit status 1
  test_dereferences_null: killed by signal 11 (SIGSEGV)
Tests FAILED: 2 test(s) failed under isolation.
```

The child shares the runner's stdout and stderr, so an assertion message
or a crash report (`lib/crash.w`) appears between the test's `Run:` line
and its verdict, as it does in one process.

- **Timeout.** Each test has a deadline, 300000 ms unless
  `--test-timeout MS` (also `--test-timeout=MS`) or `W_TEST_TIMEOUT_MS`
  says otherwise; `0` means no deadline. The default is a third of
  `wexec`'s 900000 ms step default, so a hung test is named before its
  step is killed, and well above the slowest test in the tree (about
  40 s alone, over 60 s on a loaded machine). At the deadline the runner
  kills the child with SIGKILL and records
  `timed out after MS ms`. Only the child is killed: processes it
  started stay in the runner's process group, where `wexec`'s own step
  timeout sweeps them. The timeout applies only under isolation.
- **A test that hangs.** Run it again with
  `W_TRACE_THREADS=$PWD/bin/hang.trace` in the environment: `wexec`
  sends SIGQUIT to a step half a second before it kills it for running
  out of time, a traced program answers by writing its thread and task
  trace, and `bin/wtrace bin/hang.trace` prints who waits for which
  lock and any `deadlock:` cycle (docs/projects/threads.md, "Tracing").
  Leave isolation off for that run: the runner's own per-test timeout
  above kills with SIGKILL, which leaves no trace.
- **State.** Every child starts from the runner's state, so a test no
  longer sees globals, heap blocks or open files that an earlier test
  left behind. A file whose tests pass only in definition order fails
  under isolation; that is a bug in the file.
- **`exit(0)` inside a test.** In one process this ends the whole run
  early and silently skips the tests after it. Under isolation it ends
  only that test, which is reported as
  `passed! (it called exit(0) before returning)`.
- **`--filter`, `--shard`, `--list`.** Selection happens in the runner
  before any fork, so they behave as they do in one process. `--list`
  forks nothing. A failing test does not turn into "the filter matched
  no test".
- **Leak checks.** With `W_TEST_LEAKS=1` the verdict needs the test's
  own heap, so the child computes it, prints the `LEAK:` report and
  tells the runner over a pipe. The summary and `Leaked:` line are the
  same as in one process.
- **Argv wins.** `--isolate` and `--isolate=off` override
  `W_TEST_ISOLATE`. `W_TEST_ISOLATE=0` and an empty value mean off.

With isolation off, the output is byte for byte what it was before the
flag existed. Isolation is not the default.

Isolation needs `fork`, which Linux (x86, x64, arm64) and macOS have.
On Windows and wasm the runner prints
`test isolation is not supported on this target (no fork): running the tests in one process`
to stderr and runs the tests as usual. Re-executing the test binary
with `--filter` on Windows is not done: the filter is a substring
match, so it would need an exact-name form first, and `lib/process.w`
would join every test's import closure.

`lib/forked_child.w` holds the supervision both this mode and
`expect_trap` use: wait for a forked child with a deadline, collect
what it writes to a pipe, and decode how it ended.
`tests/testing_isolate_test.w` drives two fixtures through the mode on
x86 and x64; `testing_isolate_arm64_test` and
`testing_isolate_wasm_test` cover arm64 and the wasm fallback.

### Tests that expect a trap

A bounds trap, a missing map key or a failed assertion ends the
process, so a test cannot simply call the code and look at the result.
`expect_trap` (in `lib/expect_trap.w`, which `lib.testing` imports)
runs a function in a forked child and checks how it ended:

```w
import lib.testing


void reads_past_the_end():
	int[4] cells
	int i = 7
	cells[i] = 1


void test_index_is_checked():
	expect_trap(reads_past_the_end, c"index out of range: index 7, length 4")
```

- `expect_trap(fn, text)`: `fn` is a zero-argument function and `text`
  a `char*` substring. The child's stdout and stderr go to a pipe. The
  check passes only if the child ended abnormally (a non-zero exit
  status or a fatal signal) **and** its output contains `text`. `c""`
  accepts any output, which is how to expect a bare signal death.
- If `fn` returns, the check fails with
  `the function was expected to trap with '...' but it returned normally`.
  If it trapped with other text, the message says how it ended
  (`exited with status 1`, `was killed by signal 11 (SIGSEGV)`). Either
  way the child's output is printed between
  `--- what the function printed (N bytes) ---` and
  `--- end of its output ---`, followed by the usual stack trace, and
  the test fails like any `lib/assert.w` assertion.
- `expect_exit(fn, status)` is the same check for a function that must
  end the process with one exact exit status. A function that returns
  counts as status 0.
- `fn` runs in a copy of the test's process, so nothing it changes is
  visible afterwards. It gets `expect_trap_timeout_ms` to finish (10000
  when the global is 0), then it is killed and the check fails. The
  newest 65536 bytes of output are kept.
- Both work with or without `--isolate`, and under `W_TEST_LEAKS=1`.
- A crash report needs the handler the runner installs
  (`lib/crash.w`: Linux x86 and x64, macOS). On arm64 Linux a null
  dereference dies of the signal with no W text, so match `c""` there.
- Windows and wasm have no `fork`: there both functions print one
  `SKIP:` line, count a capability skip and return.

`tests/expect_trap_test.w` uses it on the bounds trap of a fixed array,
a missing map key, failed assertions and a null dereference, on x86,
x64 and arm64. `tests/expect_trap_fixture.w` holds the failing side: a
function that returns, the wrong text, the wrong exit status, a hang.

### Skips by capability

A test that cannot run on this host says so with `test_skip` or
`test_skip_kvm` (`lib/ci_skip.w`). The runner counts the tests in which
such a call returned and adds the count to the end of the summary line,
only when it is not zero:

```
Summary: 3 passed, 0 failed, 2 skipped (filter 'runs,once,twice') [skipped by capability: 2]
```

Such a test still counts as passed, and the plain `skipped` number is
still the tests that `--filter` or `--shard` left out. Under
`W_CI_NO_SKIP` nothing changes: `test_skip` prints its message and
exits 1 before anything is counted. Under `--isolate` the child reports
the skip when it happens, so a test that skips and then calls `exit(0)`
is still counted. `lib/ci_skip.w` exposes the count as
`capability_skip_count` and calls `capability_skip_hook` after each
counted skip. Its strict-mode query is `capability_skip_strict()`
(formerly `test_skip_strict()`, which the runner would have registered
as a test).

### Tests cannot change the product

Importing `lib.testing` does two things to a program: it supplies
`main()`, and it makes the compiler register every zero-argument
`test_*` function it compiled, wherever the function is defined
(`compiler/test_registry.w`). Two gates keep that inside the test
files.

**A warning for a misplaced test function.** When a registered test is
defined in a file that is neither a `*_test.w` file nor a fixture (a
path containing `fixture`), the compiler warns at the definition:

```
warning: test function 'test_misplaced' is defined outside a '_test.w' or fixture file [test-outside-test-file]
 --> tests/test_gate/misplaced.w:8:6
  = help: move it to a '_test.w' file, rename it, or mark the line '# test-gate: allow'
```

The JSON code is `W0460`. It is an ordinary warning, so `--strict`
(which the self-host stages use) makes it an error. A function with
parameters is never registered and never reported. To keep a test where
it is, put `# test-gate: allow` in a comment on its definition line.
`tests/test_gate_warning_fixture.w` and `test_gate_strict_fixture.w`
(in `warning_test`) pin the text.

The warning exists because the mistake is silent: a library helper
named `test_something()` is run as a test by every test program that
imports its module. The gate found three in the tree. `lib/ci_skip.w`'s
`test_skip_strict()` is now `capability_skip_strict()`,
`compiler/test_registry.w`'s `test_registry_finish()` is now
`w_test_registry_finish()` (17 test programs import the compiler and
ran it as a test), and `tests/tile_gpu.w` and `tests/tile_ops_gpu.w`
are now `tile_gpu_test.w` and `tile_ops_gpu_test.w`.

**An import rule in `metadata_check`.** `bin/wmeta check package.wmeta`
also reads every `.w` file under the package and applies one rule
(`tools/wmeta_test_gate.w`):

> A source file that reaches `lib.testing` through its imports must be
> a test (its name ends in `_test.w`), a fixture (its path contains
> `fixture`) or a test-support module (its file is named `testing.w`).

So a module that a non-test program imports cannot import
`lib.testing`, directly or through a helper: that would hand the
program the runner's `main()`. A support module such as
`libs/extras/cache/testing.w` may import it, and then only tests,
fixtures and other support modules may import the support module. The
error names the import that leads to the runner:

```
wmeta: error: package.wmeta: helpers/util.w imports support.testing, which reaches lib.testing, but is not a '_test.w' file, a fixture or a 'testing.w' support module
```

The rule is textual. It follows `import a.b.c` lines that start in
column 0 outside a block comment and resolves them to `a/b/c.w` under
the package directory, skipping the top-level `bin/` and dot
directories. It does not run the compiler, so it also covers files no
build target compiles. `metadata_test` runs it on three small packages
under `tests/metadata/gate_fixture_*`. `bin/wtest changed` selects
`metadata_check` for every changed `.w` file.

### Heap checking with wgrind

Build the runner and rebuild the program with the current compiler:

```sh
./wbuild wgrind
bin/wv2 x64 my_program.w -o bin/my_program
bin/wgrind bin/my_program arg1 arg2
bin/wgrind --native bin/my_program arg1 arg2
```

The default runs Valgrind Memcheck on Linux x86/x64 with allocation
origins and full leak checking. It selects `W_DEBUG_ALLOC=valgrind` in
the child. W registers each requested allocation size and free with
Memcheck, which checks both reads and writes around 16-byte redzones,
use-after-free, and uses of uninitialized values. A moving `realloc`
preserves the copied bytes' initialization state and leaves growth
uninitialized. `new` retains its normal zero initialization.

Memcheck also instruments supported native C libraries in the process,
including their own allocations; it is not restricted to W's allocator.
GPU/device memory, unsupported driver operations and custom C allocators
without annotations remain outside that guarantee. See the
[Memcheck manual](https://valgrind.org/docs/manual/mc-manual.html).
W buffers obtained directly through `mmap` are not registered as heap
allocations either; the annotations cover the malloc/free/realloc API.
Diagnostics include W source file/line information; function names may
appear as `???` with the current ELF symbol metadata.

Memcheck errors and leaks produce exit status **99**; otherwise the runner
preserves the program's exit status (including native allocator errors
and fatal signals). All leak kinds, including reachable
blocks, count: W's bookkeeping itself retains live allocation pointers,
so Memcheck's reachability classification cannot establish ownership.
Intentional process-lifetime caches will therefore be reported too.
For custom options or suppressions, invoke Valgrind directly:

```sh
W_DEBUG_ALLOC=valgrind valgrind --tool=memcheck --track-origins=yes \
  --leak-check=full --show-leak-kinds=all bin/my_program
```

`--native` needs no Valgrind. It selects the existing guard-page backend
with added 16-byte prefix canaries. Overruns beyond the rounded payload
and recent use-after-free accesses fault; prefix writes and writes into
the up-to-seven-byte alignment tail are diagnosed on `free`, `realloc`,
or `debug_alloc_report_leaks()`. Native mode cannot detect uninitialized
reads, underflow reads, writes that skip the prefix, or C-owned blocks.
It does not automatically report leaks at exit; use the explicit report
or `W_TEST_LEAKS=1` below. Freed addresses can eventually be reused in
either mode, so stale pointers to a new live allocation can escape checks.

The initial Valgrind integration for [#651](https://github.com/reardan/w/issues/651) implemented:

1. Extend native checks with prefix canaries and replace linear pointer
   lookup with a hash index, retaining the existing tracking table for
   test leak snapshots.
2. Add opt-in Memcheck client requests and pool payload storage through
   the freelist backend. This removes the one-mmap-per-block cost in
   Memcheck mode; it does not remove Valgrind's execution overhead.
3. Add the runner and regressions for native checks, initialization
   propagation, reuse/splitting, leaks, libc allocations and exit status.

`./wbuild wgrind_test` covers both x86 and x64. Native cases always run;
Memcheck cases print an explicit skip if Valgrind is absent. Bookkeeping
reuses released slots and retains only 4096 recent frees in Memcheck mode; native
guard pages still consume one payload VMA per live allocation. Metadata capacity
retains its peak live-plus-quarantined size, rather than growing with lifetime
allocation count. Quarantine reclamation follows free order, including blocks
freed after newer allocations have been reclaimed. A standalone execution
checker remains unfinished; the [native checker plan](projects/wgrind_native.md)
specifies both existing-binary and compiler-assisted paths and their acceptance
gates.
Threaded W programs use the existing serialized debug allocator hooks.
Previously built executables must be rebuilt to include the annotations.

### Leak checks

With `W_TEST_LEAKS=1`, the runner switches to the guard-page debug
allocator (`lib/memory_debug.w`, the same backend `W_DEBUG_ALLOC=1`
selects) and checks each test. A test that returns while heap blocks
it allocated are still live fails:

```
LEAK: 'test_leaks_one_block()' returned with 1 heap block(s), 40 byte(s) still allocated:
  40 byte(s) at 0xf7f2afd8
...
Summary: 2 passed, 1 failed, 0 skipped [leak check]
Leaked: test_leaks_one_block
Tests FAILED: leak check.
```

The remaining tests still run, and the exit status is 1. A test's
blocks are the ones it allocated between its start and its return.
Blocks allocated earlier and freed during the test do not count, and
neither does anything the runner prints. `W_DEBUG_ALLOC=1` on its own
keeps its old meaning: it traps overflows and use-after-free, with no
leak verdict.

To check a test on every run, add a step to its source:

```
# wbuild: step="bin/hash_table_test" env="W_TEST_LEAKS=1" expect_stdout="0 failed, 0 skipped [leak check]"
```

This step runs the binary a second time under the leak check, after
the normal run. The following tests currently have this step:
`structures/hash_table_test.w`, `structures/json_test.w`,
`structures/string_test.w`, `lib/event_loop_test.w`,
`lib/byte_buf_test.w`, `lib/result_test.w` and `lib/path_test.w`.
Enable the check only for a test that passes it. Most tests don't pass
yet, mostly because they never free their own results. Fix the test
first, then add the step.

Limits:

- Only `malloc`'d blocks are tracked. Memory that is `mmap`'d directly
  is invisible to the check, for example a generator's 64 KB stack.
- A module that allocates a global cache on first use reports that
  cache as a leak in whichever test touches it first.
- A test that asserts free-list block reuse cannot run under the debug
  allocator, because it never reuses a block. `lib/lib_test.w`,
  `lib/arena_test.w` and `lib/ndarray_test.w` fail for this reason.
- Tests using native resources or allocator-specific behavior need
  their own lifecycle assertions in addition to heap accounting.

#### Ownership and retention regressions

`tests/resource_leak_test.w` runs under both `W_DEBUG_ALLOC=1` and
`W_TEST_LEAKS=1` in manifest steps on x86 and x64. It checks manual
generator cleanup before starting, after yielding and after exhaustion;
automatic generator-loop cleanup on exhaustion, continue, break, return
and error propagation; function-scoped defer cleanup; and timer teardown
with a virtual clock. Its companion `resource_leak_fixture.w` deliberately
reproduces the cases below and must produce leak verdicts and exit 1.
The suite also checks that a cleanup test runs after the reported leaks.

These cases preserve the documented ownership/defer semantics; the test
infrastructure detects them, rather than changing when resources are freed.

1. **Generators driven by hand.** Creating a generator and calling
   `gen_next(g)` with no `gen_free(g)` leaks the 24-byte generator
   object and its 64 KB + 16 KB stack mapping. The leak check sees only
   the object. Draining the generator (`while (gen_next(g)): ...`)
   releases the stack but still leaks the object. A
   `for x in gen(...)` loop frees correctly on normal exit, `break`,
   `continue`, `return` and `?` (all checked clean). The leak exists
   only when the API is driven by hand, and the language has no
   destructor that could catch it.
2. **`defer` in a loop.** `defer` is function-scoped and evaluated at
   exit (docs/projects/defer.md), so the following code frees only the
   last block and leaks the first `n - 1`:

   ```
   char* p = 0
   for i in range(n):
   	p = malloc(16)
   	defer free(p)
   ```

   This is documented semantics, but nothing warns about it. A lint
   rule for `defer` inside a loop body would catch it.
3. **`return` before `defer`.** In
   `char* p = malloc(16); if (early): return 1; defer free(p)`, the
   early return leaks `p`, because a `return` placed textually before
   the `defer` does not run it (documented caveat). `defer` together
   with `?` was checked and is clean.
4. **Cancelled timers.** `event_loop_cancel_timer` only marks the timer
   inactive. The timer stays in the heap until its deadline, so adding
   and cancelling 100 one-hour timers leaves 100 live timer blocks
   (lib/event_loop.w:470-477). `event_loop_free` releases them, so the
   leak check passes. A long-running loop that keeps cancelling
   long-deadline timers grows without bound. Fix: compact the heap
   when the number of cancelled timers passes half its length.

## Coverage

`./wbuild wcoverage_report` (or `bin/wcoverage` after
`./wbuild wcoverage`) lists the `lib/` and `structures/` modules that
no test program imports, directly or through other modules:

```
roots: 907 (203 did not compile, skipped)
uncovered modules (4 of 141):
  lib/context_aarch64.w
  lib/logging.w
  lib/pty.w
  lib/wmeta.w
reached only through the test harness (4 of 141):
  lib/crash_dump.w
  lib/float_text.w
  lib/signal.w
  structures/prelude.w
module coverage: 133/141 (94%)
```

That is the report at the time of #538.

The roots are every `.w` file under `tests/`, plus every `*_test.w` and
`*_e2e.w` under `lib/`, `structures/`, `graphics/`, `libs/` and
`tools/`. Each root's import closure comes from `bin/wv2 deps`. A root
that does not compile for x86 is retried as `x64`. The
measured modules leave out `*_test.w` files and the per-target
`__arch__/` trees. Use `--roots <dir>` and `--modules <dir>` to measure
something else, `--covered` to list the covered modules as well, and
`-j N` to change parallelism (default 4). A full run takes about two
minutes. It is a tool target, not part of `tests`. `wcoverage_test`
(in `tests`) checks the tool on the fixture tree in `tests/wcoverage/`.

Every test imports `lib/testing.w`, so without a special rule the
modules the runner itself imports (`lib/format.w`,
`lib/float_text.w`, `lib/crash_dump.w`, ...) would count as covered by
every test. A module in the harness's closure therefore counts as
covered only when some root names it in its own `import` line.
Otherwise it is listed under "reached only through the test harness"
and does not count. The rule does not apply to modules that an empty
program already pulls in (the auto-imported runtime). `--harness
<file>` changes the harness (default `lib/testing.w`) and `--harness
none` turns the rule off. The audit's earlier figure, 31 of 120
modules imported by no test, counted only `*_test.w` roots. This report
also counts the fixtures and helper programs that test steps run, plus
a root's x64 closure when it is x64-only.

This is static reachability, not execution coverage. A "covered" module
can still contain functions that no test calls.

For execution coverage, compile with `--coverage` on Linux x86 or x64,
run with `W_PROFILE_OUT` set, then report the recorded hits together with
the binary's map:

```sh
./bin/wv2 --coverage tests/stdlib_property_test.w -o bin/property_coverage
: > bin/property_coverage.raw
W_PROFILE_OUT=bin/property_coverage.raw ./bin/property_coverage
./bin/wcoverage lines --file structures/json.w \
  bin/property_coverage.wprofmap bin/property_coverage.raw
```

The report includes hit/miss for every emitted executable statement line,
including never-called functions, and a total percentage. Multiple runs
and binaries can be merged by source file/line. It measures statement
entry, plus `if`/`elif` outcomes with `--branches`; absent modules and
uninstantiated generic bodies remain outside the denominator. Normal return and `exit()` flush
data, while crashes do not. See [line execution coverage](projects/line_coverage.md)
for map/dump pairing, filtering, supported paths and limitations.

`./wbuild compiler_coverage` measures the compiler, REPL and wdbg
themselves under the whole `tests` umbrella, writes per-directory, per-file,
per-function, diagnostic, lcov and json reports under `bin/coverage/`, and
checks the floors in `tools/coverage_baseline.txt`; the CI `coverage` job
runs it on every push and PR and applies the changed-lines rule
(`wcoverage changed`). See "Compiler coverage" in
[line execution coverage](projects/line_coverage.md).

## Performance

`tools/wbench.w` benchmarks the compiler on four workloads: `prelude`
(an empty program, which still compiles the auto-imported container
runtime), `sym1000` and `sym4000` (generated programs with many
symbols) and `self` (`w.w`). For each workload it reports
`sym_lookup` calls, records visited, the output size in bytes and the
best wall time.

```sh
./wbuild wbench_compare                          # compare against tools/wbench_baseline.txt
bin/wbench --compare tools/wbench_baseline.txt   # same, by hand
bin/wbench --write-baseline tools/wbench_baseline.txt   # refresh the baseline
```

`--compare` fails (exit 1) when a workload's calls, records visited or
output bytes are more than `--tolerance` percent (default 10) above the
baseline. These three numbers are deterministic, so the check gives
the same result on any machine and under any load. Wall time is only
reported. Pass `--time-factor <x>` to also fail when the best time is
more than x times the baseline's (with 50 ms of slack). Use it only
when comparing against a baseline recorded on the same machine.
`--only <workload>` runs a single workload.

The **Performance regressions** CI job runs `wbench_compare` on every
pull request, push to `main`, and manual workflow run, using
`tools/wbench_baseline.txt`. It fails on deterministic counter/size
growth above 10%; wall time remains diagnostic because hosted runners
vary in speed. Its job summary shows the comparison, and the
`compiler-performance` artifact retains the log, measured
`bin/wbench_results.txt`, and committed baseline for 14 days, including
on failure. This baseline does not need a runner-class variant because
wall-clock measurements are not gated.

`wbench_compare` is also runnable locally and is not part of `tests`: a
deliberate compiler change shifts the counters. After an intended
change, re-run `--write-baseline` (default `-n 3` on an idle machine,
so the recorded times are meaningful) and commit the new
`tools/wbench_baseline.txt` with the change. The commit message should
say why the numbers moved. `wbench_compare_test` (in `tests`) checks
the compare logic itself against fixture baselines in `tests/wbench/`
and `tests/bench/fixtures/`.

### The benchmark corpus (run-time performance)

`tests/bench/` holds small compute-bound programs that measure the
code the compiler emits rather than the compiler itself
(docs/projects/register_allocation_pgo.md §5): `sum` (the two-local
summation loop), `sieve`, `sha256_1m` (`lib/sha256.w`), `siphash_keys`
(map inserts and lookups, the container runtime's hash table),
`map_ops` (the script-shaped map workloads of
docs/projects/scripting.md: sequential int keys, `m.add` counting,
add/remove churn, insertion-order iteration, string keys),
`inflate_corpus` (`libs/extras/compress/inflate.w` over the DEFLATE
corpus), `regex_backtrack` (`lib/regex.w`), `matmul_256` and
`strcmp_sort` (`list.sort` on strings), plus `self` (the compiler
compiling `w.w`). Each program is deterministic, takes an optional size
argument, and prints one line, `<name> size=<n> checksum=<hex>`, that
is the same on the 32-bit and 64-bit targets and from the C twin in
`tests/bench/c/<name>.c` (a port of the same algorithm and, where the
W program uses a library, of that W library code). The default sizes
run 0.4-1.1 s each on the x86 build.

```sh
./wbuild bench                 # run every program x86+x64 (checksums asserted), write bin/bench.txt
./wbuild bench_compare         # the same, then compare against tests/bench/baseline.txt
./wbuild bench_sum             # one program, both widths, full size
bin/wbench --programs --compiler bin/wv3 --write-baseline bin/bench_new.txt   # another compiler
bin/wbench --programs --only sha256_1m --no-valgrind -n 5                      # quick look
tools/bench_vs_c.sh            # W x86/x64 vs gcc -O2 / clang -O2 (markdown tables)
```

`bin/wbench --programs` compiles each program for x86 and x64 with the
given compiler (`--compiler`, default `bin/wv2`; the x64 `self` row
uses `--compiler64`, default `bin/wv2_64` from `build_x64`, and is
skipped when that does not exist), runs each `-n` times (default 3)
and reports per `<name>.<arch>` row the executable size, the callgrind
instruction count in thousands (`kIr`) with the three hottest
functions, and the best wall time. `kIr` is measured once per row when
`valgrind` is on `PATH` (`--no-valgrind` skips it); like the size it is
a deterministic property of the binary, so it is the number to gate
on and to quote. `--compare` applies the rules above to the
`bytes` and `kIr` columns (`kIr` only when both the run and the
baseline measured it: without valgrind the check is skipped, not
failed), reports wall time, and fails on a row missing from the
baseline or on an x86/x64 checksum mismatch. `bin/bench.txt` is
written in baseline format with the top functions as comments, so
refreshing `tests/bench/baseline.txt` after an intended codegen change
is copying it over (on an idle machine, so the recorded times mean
something) and saying why in the commit message. The baseline's `kIr`
column moves slightly between runs of `siphash_keys` and `self`
(the map seed is random per process), well inside the tolerance.

`bench` and `bench_compare` are local, opt-in targets outside `tests`
(they take minutes under valgrind). The CI performance job above gates
the compiler workloads with `wbench_compare`; it does not run this
run-time corpus comparison.
`bench_<name>_smoke_test` targets (in `tests`) compile and run each
program at a tiny size on both widths and assert its checksum, so the
corpus never stops compiling. Adding a program is one source file with
its own `# wbuild: target=bench_<name> tag=bench` and
`bench_<name>_smoke_test` blocks (copy an existing one), its C twin,
and a new row in the baseline; `tools/wbench.w`'s `prog_names` lists
the corpus.

`tools/bench_vs_c.sh [-c <compiler>] [-n <runs>] [-o <name>] [-V]`
builds every program but `self` with the W compiler for both widths
and its C twin with `gcc -O2`, `clang -O2` and (when the toolchain has
32-bit multilib; skipped otherwise) `gcc -O2 -m32`, checks that all of
them print the same line, and prints markdown tables of wall time and
instruction count. Note that `sum`'s loop is folded to a closed form by
both C compilers, so that row measures their optimiser, not a loop.

### Profiles (`profiles/*.wprof`)

`profiles/self.wprof`, `self_x64.wprof` (the compiler compiling `w.w`,
x86 and x64) and `bench.wprof` (the corpus above) are committed text
profiles taken with `--profile-generate` and merged by `bin/wprof`
(docs/projects/register_allocation_pgo.md §3.3). `--profile-use=<path>`
reads one explicitly — the compiler never looks for a profile on its
own — and `./wbuild verify_pgo` (in `tests`) is the self-host fixpoint
with the flag: `wv3_pgo == wv4_pgo == wv5_pgo`, the default front end
(retained emission) equal to `--streaming`, and the x64 chain. Entries are keyed by
`w defhash`, so editing a function's body only makes its entry stale
(the static heuristic applies to it) and never changes what the
compiler computes; `./wbuild profile_check` (in `tests`, never fails)
prints how much of each profile still matches the tree. A PR that
changes hot code re-runs `./wbuild profile_refresh` and commits the
result, saying why the numbers moved, with the same idle-machine
caveat as the benchmark baseline; counts of the hash-table probe loops
differ slightly between refreshes (addresses), which is expected.

## Flaky tests

A **flake** is a test target that fails and then passes on an
unchanged tree: same commit, same inputs, same machine class. Some
failures are not flakes:

- A failure that reproduces on rerun is a real failure.
- A failure that only happens on one platform or under one
  configuration is a platform bug. It needs its own issue, not the
  flake label.
- A failure caused by a missing tool or environment (no display, no
  `qemu-user-static`, no `libc6:i386`) is a setup problem. The target
  should skip or say so clearly.

**One retry, at most.** When a target fails, it may be rerun once,
locally or in CI, without changing anything (`./wbuild <target>`; the
failing target is named in `wexec: failed: <target>`). If the retry
fails too, it is a real failure: fix it before merging. Never rerun
until green. A second retry hides exactly the intermittent bugs these
tests exist to catch.

**Every flake becomes an issue.** If the retry passes, use the
[flaky-test issue form](../.github/ISSUE_TEMPLATE/flaky-test.yml) to open
a GitHub issue the same day with the `flaky-test` label. Include the target
name, the first failure's log (the full `wexec` output for that
target), the commit, the platform, and how often it has been seen. If
an issue already exists, add a comment to it instead. Mention the
issue in the PR that hit the flake. Assign an owner and keep the issue
open until a deterministic reproducer or regression test and a fix land.
CI does not automatically retry failed jobs; the single retry is an
explicit maintainer action, with both attempt logs retained.

**No quarantine.** A flaky test is not disabled, skipped, removed from
its umbrella, wrapped in a retry loop or given a looser expectation
just to get it green. Its issue is fixed: by fixing the test, fixing
the code it exposed, or making the test deterministic (fake clocks via
`lib/wclock.w`, `lib/event_sim.w`, fixed seeds, explicit
synchronization). Until then, the one-retry rule keeps merges moving
and the issue keeps the flake visible.

## Property tests

`tests/stdlib_property_test.w` runs on x86 and x64 in the full suite:

- Map and set insert/overwrite/remove sequences are checked after every
  operation against independent fixed-size array models (8 seeds,
  600 operations per seed), including membership, size and stored values.
- List sorting must preserve the input multiset, order values, and be
  idempotent (32 generated inputs).
- Generated nested JSON arrays must preserve integer, boolean, null and
  string values through stringify/parse, including control characters,
  quotes and backslashes; canonical serialization must be stable (64 seeds).

The generator uses bounded integer arithmetic and fixed seeds, so the
same cases run on both word sizes. Failures identify the seed and case
or operation. These are bounded property checks, not exhaustive proofs;
add a focused regression case for a discovered bug before extending the
seed set. Run just one family with `--filter map`, `--filter list` or
`--filter json` on `bin/stdlib_property_test`.

## macOS scripting engine

On Apple Silicon, `./wbuild tests` includes `repl_test_darwin`,
`addon_host_darwin_test` and `addon_profile_darwin_test`. The REPL gate
runs the arm64 engine transcripts natively: persistent scalar, array and
struct storage, imports, generics, function replacement, compile-error
rollback, repeated fault and stack-overflow recovery, JSON output and
session reset. The addon gate also checks host bindings, generation
rollback, reload and saved variables, high code/data addresses, writable
globals outside the JIT mapping, and recovery from writes to executable
pages and unaligned atomic accesses. The checked-provenance run and
script-profile rejection tests run separately. `symbol_address_darwin_test`
checks packed symbol addresses, forward-reference chains across a 4 GB
boundary, and the full-width `:symbols` display.

Run these three targets directly for focused validation. Linux `tests`
keeps the Darwin compile gates; native execution is required to validate
Apple Silicon W^X permissions and instruction-cache maintenance.
`tools/mac/run_darwin_tests.sh` includes an expression-mode REPL smoke
check and both addon binaries in its default set; use the native build
targets for the complete stdin and expectation checks.

## Not done yet

- Branch coverage for loops and `&&`/`||` operands, and execution coverage
  on targets beyond Linux x86/x64.
- Leak checks that also catch `mmap`-backed resources (generator
  stacks, thread stacks).
- Mutation testing and automatic shrinking of failing property cases.
- Process per test on Windows (re-executing the test binary with an
  exact-name filter), and isolation as the default in `./wbuild tests`.
