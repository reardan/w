# wexec: the W-native build executor

Goal: replace the Makefile with a build system written in W itself. The
chosen shape (out of the designs considered) is a two-layer, Ninja-like
split: a static JSON manifest describes targets, and a small, dumb
executor written in W runs them. The manifest stays trivially parseable
and analyzable; the executor core stays small enough to trust while
being compiled by the toolchain it is building.

## Pieces

- `tools/wexec.w` — the executor. Loads a manifest, collects the
  requested dependency closure (with cycle detection), and schedules
  targets across up to `-j` concurrent workers. Each step runs as a
  child process via `lib/process.w`'s `process_run`, so stdout/stderr
  are captured, stdin can be fed from the manifest, and timeouts are
  enforced without any shell.
- The manifest (formerly the committed `build.json`; generated in
  memory since issue #323, see "Manifest format"). Every
  prerequisite of the Makefile's `tests` aggregate is ported (plus
  `tests_x64`, the toolchain targets `wv2`/`build`/`verify`/`wdbg`/
  `wtest`/`wmcp`, and `wexec` itself), so `./wbuild tests` runs the
  full suite.
- `wbuild` — the bootstrap script, the only shell in the path. On a
  cold tree (`bin/wexec` missing) it seed-compiles the compiler and
  the executor; on a warm tree it runs the manifest's cached `wv2` and
  `wexec` targets (rebuilding either only when their input hashes
  changed) and then execs `bin/wexec "$@"`. Everything after that is
  manifest-driven. `rm -rf bin` resets the world.
- `build.base.json` + `tools/wbuildgen_lib.w` — the hand-maintained half
  of the manifest and the generator that expands it. bin/wexec, bin/wtest
  and bin/wtest_map_check import the generator (via
  `tools/manifest_source.w`) and run it at startup; `tools/wbuildgen.w`
  is the CLI that writes a copy for reading. See "Manifest format".

## Sharding and timings

Independent runners can partition any requested umbrellas, including custom
`-f` manifests, without maintaining hand-written test lists:

```sh
./wbuild --shard 0/4 --timings bin/timings-0.jsonl tests
./wbuild --list --shard 0/4 tests
./wbuild --list --json --shard 0/4 tests
```

Shard indices are zero-based. The executor validates the complete requested
dependency graph, recursively expands targets with no steps (including empty
step arrays), deduplicates the resulting runnable roots, sorts them by name,
and assigns root `i` to shard `i % N`. Thus every runnable root belongs to
exactly one shard; duplicate requests and nested umbrellas cannot lose tests
or assign a root twice. The list forms print only that shard's roots and run
no steps. An empty shard succeeds. New manifest targets automatically join
the partition.

Each selected root retains its entire dependency closure. Shared prerequisites
can therefore run on multiple runners; they execute once per invocation and
retain ordinary caching. A prerequisite that is also a requested runnable root
may run in more than one shard. The generated-source gate also remains active.
The original umbrella is not scheduled after flattening, so its unrelated
members do not leak into the shard. Each CI shard needs its own worktree/bin
directory; the executor's existing single-writer lock still protects a shared
checkout. Sharding changes distribution, not dependency semantics.

For measured balancing, concatenate prior timing reports and give every runner
the same file:

```sh
cat timings-*.jsonl > prior-timings.jsonl
./wbuild --shard 0/4 --shard-costs prior-timings.jsonl tests
```

This uses longest-first assignment to the currently lightest shard, with
lexical target names and shard indices breaking ties deterministically.
Successful uncached target durations supply the costs; cached, failed, skipped,
and summary rows are ignored. Repeated target rows use their maximum duration.
New targets receive a 1000 ms estimate. Costs describe the root's own work;
shared prerequisites retain their dependency scheduling and are not charged
twice to a root's estimate. Without a costs file, sorted round-robin assignment
is reproducible from the manifest alone. `--shard-costs` requires `--shard`.

`--timings path` truncates the named file and flushes one NDJSON row when each
target completes. A parent directory must already exist. Rows have this form:

```json
{"type":"target","target":"example_test","elapsed_ms":125,"status":"passed","cache":"none"}
{"type":"summary","elapsed_ms":500,"failed":0,"targets":12}
```

Statuses are `passed`, `failed`, `skipped` (failed prerequisite), and
`not_started` (fail-fast cancellation). Cache values are `none`, `local`, or
`remote`. Target durations use the monotonic clock, from launch preparation
(including cache lookup) to completion, including publication of cache outputs;
they exclude time waiting for prerequisites or a worker slot. Skipped and
unstarted targets have zero duration. The final summary measures the whole
scheduler run and records its failure status. Failed runs still write their
completed target rows and summary. An externally killed process can leave a
partial report without a summary. A requested report that cannot be opened or
written makes the invocation fail.

The executor also prints the ten slowest targets to stderr. Sharding and
report paths are explicit CLI options, never inherited environment settings:
nested executors keep their ordinary selection unless explicitly given their
own options, and reports from separate executors need distinct filenames.
`tests/wexec_shard_test.w` covers partition completeness, dependency retention,
invalid graphs/specifications, duration balancing, cache timing, and both
failure scheduling modes.

## Manifest format

The root object has optional `"dirs"` (created with mkdir before any
target runs; `bin/` lives here because it is gitignored) and a
`"targets"` array. Each target: `"name"`, optional `"deps"` (names run
first), optional `"steps"`, and the optional caching fields `"inputs"`
and `"outputs"` described below. Each step:

- `"cmd"` — argv array, required. `argv[0]` is resolved against PATH
  when it contains no slash (execve does no lookup itself).
- `"stdin"` — text piped to the child.
- `"expect_stdout"` / `"expect_stderr"` — substring (or array of
  substrings) the captured stream must contain; replaces the
  Makefile's `| grep -q` pipelines, arrays replacing repeated greps
  of one command's output.
- `"reject_stdout"` / `"reject_stderr"` — substring(s) that must NOT
  appear; replaces `! grep -q`.
- `"expect_fail"` — step must exit nonzero; replaces Make's `! cmd`.
- `"expect_status"` — step must exit with this exact code; replaces
  `cmd; test $? -eq N`.
- `"expect_signal"` — step must die from a signal (decoded status
  129..255); replaces `cmd; test $? -ge 128`.
- `"env"` — `["NAME=value", ...]` added to (or replacing entries of)
  the child's environment; `"NAME="` sets it empty. Replaces
  `sh -c 'NAME=value cmd'`.
- `"cwd"` — the child's working directory; argv[0] still resolves from
  wexec's own directory. Replaces `sh -c 'cd dir && cmd'`.
- `"stdout_file"` / `"stderr_file"` — save the captured stream to a
  path; replaces `> file` redirects and lets `grep -qE` regex checks
  and `diff -u` comparisons run as ordinary follow-up steps.
- `"atomic_output"` — a nonempty output path matching exactly one command
  argument after argv[0]. The executor replaces that argument with a unique
  sibling stage path (`<output>.stage.<worker-pid>.<step-index>`) and renames
  the file over the public output only after exit 0 and all step assertions
  pass. Expected failures never publish. Ordinary failure and timeout paths
  remove the stage; killing the executor itself may leave an unused stage
  file. A missing stage or failed rename fails the step. Relative paths
  follow `cwd`, if present. Only that one file is published (commands with
  sidecar outputs need their own protocol). The source directive spelling
  is `# wbuild: step="..." atomic_output=<path>`.
- `"timeout_ms"` — per-step timeout in milliseconds. Absent means the
  default, 900000 (15 minutes); an explicit `0` (or a negative value)
  disables the timeout for that step. The `WEXEC_STEP_TIMEOUT_MS`
  environment variable replaces the default for every step that does
  not set its own `"timeout_ms"` (0 disables the default entirely —
  the escape hatch for pathologically slow hosts, e.g. builds under an
  emulated seed); it is inherited by nested wexec runs. On expiry the
  child is SIGKILLed and the step fails with a distinct
  `command timed out after N ms and was killed` error naming the
  target, the step and the limit, so a deadlocked test is an
  actionable failure instead of a silent hang. The per-source front
  end is the existing `# wbuild: timeout=<ms>` directive
  (tools/wbuildgen.w), which stamps `"timeout_ms"` onto the generated
  run step.

  A last word before the kill: on expiry wexec first sends SIGQUIT and
  keeps reading the step's output for up to 500 ms more
  (`wexec_step_last_word`, through `spawn_options.on_timeout` in
  `lib/process.w`). A program run with `W_TRACE_THREADS=FILE` answers
  SIGQUIT by writing its thread and task trace and printing
  `thread trace written to FILE (read it with: bin/wtrace FILE)` on
  stderr, which wexec shows with the rest of the failed step's output
  (docs/projects/threads.md, "Tracing"). wexec never sets that
  variable itself. A program without a SIGQUIT handler dies of the
  signal at once, so its step is reported at its limit as before, with
  the same message; where core dumps are enabled (`ulimit -c`), that
  death leaves one. The outermost wexec signals the step's whole
  process group, so a traced program started by a test driver is
  reached; a nested wexec, which has no group of its own, signals the
  step's own process only.

Execution model: targets run at most once per invocation. Steps run
sequentially within a target; the first failing target stops new
launches, in-flight targets drain, and the run exits 1 (make without
`-k`).

For pure compile-diagnostic fixture targets (`warning_test`,
`type_system_*_test`, `array_error_test`, `buffer_field_assign_test`)
the `expect_stderr`/`reject_stderr`/`expect_fail` payloads moved out of
the manifest into the fixtures themselves as `# expect_stderr:`-style
header directives; the manifest step is a single `bin/wfixture`
invocation (`tools/wfixture.w`, same substring semantics as the step
fields it replaces).

## Cell sandbox steps

An explicit `"sandbox": "cell"` step runs a static x64 ELF through a running
`wvmd` daemon. Compilation remains a separate ordinary step. For example:

```json
{
  "cmd": ["bin/my_test_x64", "argument"],
  "sandbox": "cell",
  "vm_socket": "bin/wvmd.sock",
  "timeout_ms": 5000,
  "stdin": "bounded text input",
  "expect_stdout": "passed"
}
```

Source-owned targets can put the same fields after `step=` on its
`# wbuild:` line:

```w
# wbuild: target=my_cell_test dep=wv2
# wbuild: step="bin/wv2 x64 tests/my_test.w -o bin/my_test_x64"
# wbuild: step="bin/my_test_x64 argument" sandbox="cell" vm_socket="bin/wvmd.sock" timeout=5000 expect_stdout="passed"
```

An optional `vm_template=N` on that run-step line selects an existing
positive daemon handle. `sandbox=`, `vm_socket=`, and `vm_template=` are
step fields, not target-wide directives. The directive `timeout=` becomes
the JSON step's `timeout_ms`. Omit `vm_socket=` to use `WVM_SOCKET`.

`vm_socket` defaults to `WVM_SOCKET`. There is no daemon auto-start or host
execution fallback; missing/unsupported transports fail the step. An optional
positive `vm_template` reuses a previously created cell template handle,
allowing parallel build workers to share immutable pages. With no handle,
the client creates a temporary template, admits a session, revokes the handle
and destroys the session after execution. A reused handle selects the loaded
program; `cmd` supplies its argv. The daemon never compiles the source.
Targets containing sandbox steps run on every request, including when
they declare cache inputs: daemon handles do not identify immutable images
across restarts. Their dependent targets also cannot reuse cached results.

Cells have no filesystem/network capabilities or inherited environment. The
helper selects seed 0 for repeatable clock/random syscall services and a
single guest thread; CPU instructions and real-time deadlines are not
virtualized. Cwd/env/atomic_output fields and `--trace` are rejected for
sandbox steps. Unknown sandbox values fail closed. Windows builds retain a
stub that rejects sandbox execution instead of importing an unavailable
socket backend.

Sandbox timeouts must be 1..600000 ms; an absent step timeout caps the usual
default at 600000. Output is bounded to 1 MiB per stream. Stdin is text and
shares the daemon's bounded command frame with argv; oversized/embedded-NUL
requests fail. Normal expectation/status checks and host capture files
(`stdout_file`, `stderr_file`) retain their existing behavior. Guest timeout
returns 124 and execution/setup/output-limit errors return 125. Session and
handle leases bound cleanup if a build client disappears mid-operation.

See [VM control and lifetime rules](vms.md#session-daemon-and-harness-client).
`wexec_cell_test` exercises real daemon/KVM roundtrips, template reuse and
failure paths that must never execute a command on the host.

## Manifest generation

Most test targets are pure boilerplate — "compile `dir/X_test.w` to
`bin/X_test` with `bin/wv2`, run it" — and hand-writing them (112 of
the 248 targets at the time of the split) meant every new test touched
a 3000-line JSON file. `tools/wbuildgen.w` generates them instead:

- `build.base.json` (committed, hand-maintained) holds everything
  irregular: the toolchain targets (`wv2`/`wexec`/`build`/`verify`/
  `update` and the darwin triad), fixture targets, anything with
  `expect_*`/`reject_*` fields, `stdin`, `timeout_ms`, extra steps, or
  an unconventional name, plus the umbrella targets' irregular members.
- The full manifest is GENERATED in memory every time bin/wexec or
  bin/wtest starts (about 0.2s; `-f other.json` still reads a file, and
  a directory without `build.base.json` falls back to a `build.json`
  there, which is how the scratch-tree tests work). It was committed as
  `build.json` until issue #323 removed it: the committed copy was a
  merge-conflict magnet and could only ever be stale. The generator
  copies the base targets verbatim (order
  and field order preserved), walks tests/, lib/, structures/,
  graphics/, libs/ and tools/ with `lib/dir.w`'s `dir_walk_files`, the
  walk wexec uses for directory inputs, and appends one conventional compile+run
  target per `*_test.w` source, sorted by name. A `# wbuild: x64`
  directive line in a source also appends the `X_64_test` twin
  compiling the same file with the `x64` argument.
- Precedence: base wins by name (a hand-written `X_test` in base
  suppresses generation for that name — how a test with extra fixture
  steps keeps a hand-written 32-bit target while its x64 twin is
  generated), and sources listed in base's `"generate": {"exclude":
  [...]}` are skipped entirely (sources whose targets live in base
  under unconventional names — `crypto_base64_test` for
  `base64_test.w`, the pac/darwin compile-only fixtures, and the
  parser-generator outputs, which are regenerated-and-diffed and so
  cannot carry directives). The `"generate"` key is not copied into
  the manifest.
- Umbrellas: generated 32-bit targets are appended (sorted) to
  `tests`'s deps and generated twins to `tests_x64`'s, except names
  already pinned by an explicit mention in a step-less base target's
  deps — that is how `sha2_64_test`/`hmac_64_test`/`hkdf_64_test`/
  `x25519_64_test` keep their historical membership in `tests`.
- Determinism: the walk result is sorted, generated targets are
  appended sorted, and the serializer is fixed-format, so the same
  tree always produces byte-identical output (`./wbuild manifest`
  writes it to `bin/build.json` for reading or diffing).
- `./wbuild manifest_check` (a member of `tests`) runs the generator
  and fails when generation fails: a bad directive, a name collision,
  or a tool target naming an unknown `bin/` path. `tools/test_map.w`
  maps `build.base.json`, the generator, and every `*_test.w` change to
  it.
- Hosts where the generator's tree walk is not trusted yet (the darwin
  executor; `wexec_dirents_supported`) load only
  `build.base.json`'s own targets, which is where every target they can
  run lives.

Adding a plain test is therefore: create the `_test.w` file (plus the
`# wbuild: x64` line if it should run on x64 too) and commit it. The migration
that introduced the split was verified lossless: a JSON-normalizing
comparison showed the regenerated manifest identical to the hand-written
one, target for target (umbrella deps compared as sets), with the only
deltas being the three new targets and `tests` gaining
`manifest_check`.

## Caching

A target that declares `"inputs"` (files, or directory prefixes ending
in `/` that are walked recursively with `lib/dir.w`) is cached by content
hash: SHA-256 over the serialized target definition, the
dependencies' cache keys and every input file's contents. After a
successful run the key is stamped into `bin/.wexec_cache/<name>`; a
later invocation whose key matches the stamp — and whose declared
`"outputs"` files all exist — skips the target and prints
`wexec: target <name> (cached)`.

Targets without `"inputs"` keep the Makefile's FORCE semantics and
always run. A target whose dependency has no cache key is itself never
cacheable (the dependency's fresh run may have changed anything), so
an `"inputs": []` target caches purely on its definition and its
dependencies' keys — that is how `build` and `verify` piggyback on
`wv2`'s source hash. `--no-cache` forces every target to run.

### GitHub Actions caching

The Linux jobs in `.github/workflows/ci.yml` use the local composite action
[setup-w](../../.github/actions/setup-w/action.yml) to persist two small
caches between runs (issue #627):

| Cache | Key inputs | Saved files |
| --- | --- | --- |
| Seed | Host OS/architecture and `SEEDS` | `w` |
| Bootstrap | Host OS/architecture, Ubuntu release, seed pins, bootstrap scripts/manifest, compiler and executor source trees, action definition | `bin/wv2`, `bin/wexec`, and their two `.wexec_cache` stamps |

The bootstrap source hash includes root-level `*.w` files, `compiler/`, `grammar/`,
`code_generator/`, `lib/`, `structures/`, `libs/`, `debugger/`, `repl/`, and `tools/`.
Keep this list aligned with the bootstrap's imports when moving modules.
These are **content keys**, not commit IDs: a documentation or leaf-test
edit can reuse the same bootstrap across commits and across Linux CI jobs.
A compiler, executor, seed, or build-definition change gets a new key.
The seed is cached independently so compiler edits do not repeat its download.
Every restored seed is checked against `SEEDS`; a mismatch is removed so
`wbuild` downloads and verifies the pinned binary again.

Only exact bootstrap keys are used. There is no broad `restore-keys`
fallback because `wbuild` executes the restored executor before refreshing
it. `./wbuild wv2 wexec` always runs after restoration, checking the normal
content stamps and output presence and rebuilding missing outputs.
An absent or evicted cache simply takes the existing cold bootstrap path.

Successful bootstrap preparation on `main` saves immediately, before the
test workload. Pull requests (including forks) restore the base branch's
caches but do not upload them. Concurrent jobs can prepare the same key;
GitHub's immutable cache accepts one writer and the others keep running.
Saving before tests also prevents test fixtures that alter `bin/` from
entering the archive, and a later test failure does not lose the bootstrap.

The action deliberately does not archive all of `bin/`: no test binaries,
test-result or `verify` stamps, later self-host stages, generated manifests,
coverage data, daemon state, or temporary files. Fixpoint stages, tests,
coverage, and benchmarks still execute. Native Darwin keeps its artifact
handoff; release builds and the required VM gate retain their existing
bootstrap policies (the VM workflow separately caches its pinned kernel).

The cache action logs whether each restore hit and `wexec` logs `(cached)`
for reused targets. Inspect storage with `gh cache list` or the repository's
Actions **Caches** page. To force a cold CI bootstrap, delete its
`w-bootstrap-v1-...` entry; bump the action's key version when changing the
archive contract. Cache availability is an optimization, not a prerequisite.

This follows the separation of downloaded tools and build outputs used by
[bazel-contrib/setup-bazel](https://github.com/bazel-contrib/setup-bazel),
including its restore-only pull-request recommendation.
[Bazel's remote caching documentation](https://bazel.build/remote/caching)
describes the action-input/output model; W already supplies its own content
stamps, so this integration needs no Bazel dependency or remote cache server.
[GitHub's caching strategies](https://github.com/actions/cache/blob/main/caching-strategies.md)
describe content keys, separate restore/save actions, and sharing one built
tool between jobs; its [cache access rules](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching#restrictions-for-accessing-a-cache)
explain default/base-branch visibility and cache eviction.

## Remote execution

`wexec --remote=<host> [--remote-dir=<dir>] target...` (issue #487)
runs the requested targets on another machine over ssh. It turns the Mac
checkout's "ssh host `w`" habit into a build feature for targets that
need Linux, i386 libc or qemu:

```sh
./wbuild --remote=w c_import_test        # run there, bring outputs back
./wbuild --remote=w --remote-dir=w-pr42 verify
```

There is no execution service and no daemon. Each run makes three ssh
round trips (`ssh <host> 'sh -c ...'`; the host needs POSIX sh, coreutils
and tar):

1. **Sync.** wexec sends an index with one `<sha256> <mode> <path>` line
   per input file, and the host replies with the hashes missing from its
   object store.
2. **Run.** wexec sends a tar of just those objects. The host updates its
   copy of the tree from the index diff, then runs
   `./wbuild -f .wexec_remote/manifest.json <targets>` in a fresh copy
   of that tree, streaming the output back live.
3. **Fetch.** The host's `bin/wexec --write-bundle` packs the requested
   targets' declared `"outputs"` into one WBUN1 bundle (the shared-cache
   format), and wexec unpacks it locally.

**What is shipped.** The set that `--trace --hermetic` audits against
(`wexec_trace_collect_declared`): for every target in the closure, its
declared `"inputs"` (directory prefixes are walked) plus the import
closures of its compile roots. `wbuild`, `SEEDS`, and the closures of
`wv2`, `wexec` and `generated` are always included, because the remote
`./wbuild` and the generated-source gate always run those. Outputs
declared by closure targets, and generated sources, are not shipped: the
host rebuilds them. The manifest goes along as
`.wexec_remote/manifest.json`. It is the *logical* manifest, with this
host's Mac/Android planning skipped, so a target that macOS marks
unavailable still runs remotely. `wbuild` honors
`WBUILD_BOOTSTRAP_MANIFEST` so its executor refresh loads that file
instead of generating a manifest from the partial tree.

**Hermetic by construction.** Under `--remote-dir` (default
`.cache/wexec-remote/w`, relative to the remote home) the host keeps
`objects/` (every content ever shipped), `base/` (the shipped tree) and
`run/`. `run/` is a fresh copy of `base/` on every run. Only the previous
run's `bin/` and the `./w` seed carry over, as they do locally. So a step
sees only declared files. An undeclared read that works locally fails
remotely, and `wexec --trace <target> --hermetic` on a Linux checkout
names the file. Use one remote dir per checkout and one run at a time
(pass `--remote-dir` to keep checkouts apart).

**Caching.** Uploads are content addressed, so a repeat run sends only
changed files. Before connecting, wexec computes every closure target's
key exactly as a local run would. If each requested target is already
satisfied by its local stamp or `W_CACHE_URL`, nothing goes remote.
After a successful remote run, those keys stamp the fetched outputs in
`bin/.wexec_cache`. With `W_CACHE_PUSH=1`, the outputs are also pushed
to the shared cache, so a remote result fills the cache like a local
run. The keys come from the logical manifest, so they are the keys a
Linux checkout computes. The host keeps its own `bin/` cache too, so an
unchanged remote target is `(cached)` there.

**Modes.** WBUN1 records no file modes. When a bundle is unpacked (here
and on a remote-cache hit), files that start like programs (ELF,
Mach-O, PE or `#!`) are made executable, so a fetched `bin/wv3` runs.

**Transport.** `WEXEC_REMOTE_SSH` names a program that is called like
ssh (`<program> <host> <command>`). Ports, users and keys come from
`~/.ssh/config`. `--no-cache` and `--keep-going` are forwarded to the
remote run. `--remote` does not combine with `--list`, `--shard`,
`--trace` or `--explain-cache`. It needs a local compiler (`bin/wv2`, or
`bin/wv2_darwin` on macOS) to compute the import closures it ships.

`tests/wexec_remote_exec_test.w` drives the whole protocol through
`tests/wexec/fake_ssh.sh`, which runs the remote command locally. It
covers a cold upload with outputs and stamps coming back, a local-hit
rerun that opens no connection, a one-file incremental upload, and an
undeclared read failing remotely.

## Parallelism

The requested closure is collected depth-first up front (unknown
targets and dependency cycles are diagnosed before anything runs),
then targets whose dependencies have finished are launched oldest
first, up to `-j N` in flight (`-jN` also accepted; the default is one
per online CPU, and `-j 1` reproduces the serial behavior). Each
launched target is a forked wexec worker with its stdout/stderr on
pipes; the parent drains all pipes with one poll loop and prints each
target's output in start order — the oldest in-flight worker streams
live, later workers stay buffered until they reach the head — so
parallel logs never interleave. Cache keys are computed and stamps
written only by the parent; cache hits and step-less aggregate targets
complete inline without forking.

## Locking

Two overlapping invocations against the same `bin/` (a backgrounded
`./wbuild test_changed` still compiling while a foreground `./wbuild
verify` starts in the same worktree) used to both write/execute the same
`bin/wv2`, and the loser died with a bare "could not open output file"
(`docs/projects/ai_tooling_next_steps.md`, "Two ./wbuild/wexec
invocations racing in the same worktree"). `main` now takes an advisory
lock, `bin/.wexec_lock`, before running any requested target's steps:
`O_CREAT|O_EXCL` so at most one caller ever creates it, the winner's pid
written inside; a loser reads that pid back, and if `kill(pid, 0)` says
it is dead — `-ESRCH` only; `-EPERM` counts as alive, since an
unprivileged probe of another user's live process (CI runners probing
pid 1) must not read as stale — (SIGKILL, crash, or a direct `exit()`
bypassing `defer` — see `docs/projects/defer.md`'s "Possible future
work") reclaims the stale lock and retries once, otherwise prints `wexec: another build is running
in this directory (pid N); remove bin/.wexec_lock if stale` and exits 1.
The lock is scoped per `bin/` directory (relative to cwd, like
`bin/.wexec_cache/`), not global.

wexec's own test harness (`wexec_test` and friends) and suite drivers run
nested `bin/wexec` processes as steps. The outer process sets
`WEXEC_LOCK_HELD=1`, inherited through intermediate programs too; nested
runs share that ancestor's lock. This does **not** serialize sibling workers
under `-j N`. Their manifests must use disjoint outputs or publish shared
executables atomically.

The `wv2`, `build` and `build_x64` compiler steps use `atomic_output` (#548).
A nested run on a different manifest may miss its separate cache stamp and
rebuild a compiler while a sibling executes it. Each publisher writes a
unique sibling file, then renames it over the public path. Existing readers
keep the old inode; new executions see a complete binary. Failed compiles
preserve the previous executable. The AST audit suite therefore uses normal
parallel scheduling, without the former `-j 1` workaround. This is atomic
publication of individual files, not serialization of arbitrary nested
commands or a transaction spanning a whole bootstrap chain.

## Run-step timeouts and child cleanup

Two mechanisms keep a wedged or leaked run-step child from taking the
build down with it (`docs/projects/ai_tooling_next_steps.md`,
2026-07-28: a deadlocked test binary hung `./wbuild` silently, survived
the caller's own kill, and then held `bin/` binaries open so the next
compile died in a misleading `could not open output file` assert —
ETXTBSY):

- **Per-step timeout** — every step now has one (see `"timeout_ms"`
  under Manifest format above; default 900000 ms, `WEXEC_STEP_TIMEOUT_MS`
  replaces the default, explicit `0` opts a step out). `process_run`
  SIGKILLs the direct child on expiry and the step fails with a
  distinct timed-out error instead of a generic nonzero exit. SIGQUIT
  and a 500 ms wait come first, for a thread trace (see
  `"timeout_ms"`).
- **Process-group sweep** — on platforms with Unix process groups
  (the default x86 Linux build; the win64 and arm64_darwin builds
  report unsupported through `tools/__arch__/wexec_platform.w` and
  keep their pre-existing behavior) each forked worker leads a fresh
  process group, entered from both sides of the fork to close the
  race, so every step child *and grandchild* it spawns is sweepable
  as one unit. The parent SIGKILLs the worker's group right after
  reaping it — a hung or backgrounded descendant that survived its own
  step (the direct-child kill cannot reach a `sh` wrapper's children)
  dies there instead of lingering. A SIGHUP/SIGINT/SIGTERM to wexec
  itself sweeps every live worker's group and releases the `bin/`
  lock before exiting, so interrupting a build (Ctrl-C, a caller's
  `timeout`) no longer leaves test binaries running. Only the
  outermost invocation manages groups: a nested wexec (a test-harness
  step of an outer run, recognized by the same `WEXEC_LOCK_HELD`
  reentrancy marker the lock uses) leaves its workers in the outer
  worker's group, so the outer sweep still covers everything below it.

## Lessons already encoded

- A target that rebuilds a running executable (the `wexec` target
  rebuilding `bin/wexec`) must compile to a staging path and `mv` it
  into place: opening the running binary for write fails with ETXTBSY.
- The seed supports `-o`, so nothing needs the Makefile's
  `> file && chmod +x` redirect dance; wexec has no shell redirection
  on purpose.
- Parallel targets must not share scratch paths: `lib_64_test` writes
  `bin/lib_64_test` (the Makefile reused `bin/lib_test`), and
  `wexec_test` depends on `hello` because its end-to-end check
  rebuilds `bin/hello`.
- A worker's pipe write ends must be closed in the parent immediately
  after fork, or a sibling forked later would inherit them and delay
  the first worker's EOF.

## Testing

`make wexec_test` (part of `make tests`, and ported as the manifest's
`wexec_test` target) compiles the executor and drives it over the
fixture manifests in `tests/wexec/` (dependency order, run-once
semantics, `--list`, failing steps, `expect_fail`, missing-substring
failures, unknown targets, cycles, invalid JSON, missing manifest,
no-argument usage in `good.json`/`bad.json`; the extended step fields
in `features.json`; cache hits, misses on changed inputs or missing
outputs and `--no-cache` in `cache.json`; branch overlap under a
wall-clock bound, `-j 1` serialization and failure propagation in
`parallel.json`) and then runs the real `build.json` `hello` target
end to end. `tools/test_map.w` maps executor/manifest/fixture changes
to `wexec_test`.

## Makefile removal plan

Goal: delete the Makefile once `./wbuild`/`build.json` covers every target
anyone still runs, and every doc/tool that currently says `make X` says
`./wbuild X` instead. This section is the tracking checklist; each step
below should land as its own commit rather than as one large migration.

### Gap, measured

Diffing the Makefile's target names against build.json's `"name"` fields
(147 Makefile targets, 176 in build.json) finds 34 Makefile targets with
no build.json counterpart. They split into four groups:

**A. Toolchain targets** — `w`, `update`, `test_changed`.
- `w` (builds `bin/wv2` from the seed) isn't actually a gap: `wbuild`'s own
  bootstrap does this unconditionally on a cold tree, and build.json's
  `wv2` target does it warm (every ported target already depends on
  `wv2`, the same way Makefile targets depended on `w`). Nothing to port;
  the Makefile's `w` rule just gets dropped with no replacement.
- (2026-09, issue #323: `archive.sh` and the `cp`/`mv` steps below are now
  one W program, `tools/promote_seed.w`, which checks every copy.)
- `update` (archives the seed via `archive.sh`, then promotes `bin/wv2` to
  `./w`) is the highest-blast-radius target in the file: it mutates the
  committed seed. **Manifest entry ported** (`deps: ["verify"]`, then
  `./archive.sh` and `mv -f bin/wv2 w`, byte-for-byte the same two
  commands the Makefile ran) but **deliberately never invoked** —
  running `./wbuild update` for real promotes a new seed, which is a
  judgment call for whoever's doing the promotion, not something to do
  as a side effect of a build-system migration. Verified narrowly
  instead: `archive.sh` itself (which the `update` rule already ran
  as-is before this change) only worked when `./old/` already existed —
  it had no `mkdir -p`, so `cp w $filename` failed on a from-clean
  checkout while the script still printed "Backed up to ..." and exited
  0 regardless, because the `cp` failure is never checked. The darwin
  port (group B) fixed the main failure mode as a side effect:
  `archive.sh` now takes the seed filename as an argument (default `w`,
  `update_darwin` passes `w_darwin`) and does the `mkdir -p ./old` the
  Makefile's `update_darwin` rule did inline, so the backup can no
  longer no-op just because `./old/` is missing. A failed `cp` itself
  is still unchecked — same tolerance the Makefile's own
  `update_darwin` expressed with `|| true` — so a maintainer promoting
  a seed should still glance at the "Backed up to" line.
- `test_changed` (`git diff | wtest changed | xargs make`) needs the
  `wtest changed` output fed into a build run the same way. **Ported**:
  `wbuild` (the shell script, not wexec) now special-cases a
  `test_changed` first argument and runs
  the selector with `--available`, captures its output, and forwards the
  selected targets to `./wbuild` only when nonempty.

**B. Darwin toolchain** — `build_darwin`, `verify_darwin`, `update_darwin`
(the seed/verify/promote triad for the `w_darwin` Mach-O seed). **Ported
and verified on the M3**: the three targets are transcribed into
build.json, and `wbuild` grew a Darwin branch that bootstraps a native
Mach-O executor — cold, the committed `w_darwin` seed compiles
`bin/wv2_darwin` which compiles `bin/wexec_darwin`; warm, the manifest's
cached `wexec_darwin` target keeps it fresh. Once Phase 5 in-house
signing is in the seed, outputs are self-signed and no host `codesign`
step is needed (a fresh-inode copy before exec still avoids the vnode
signature-cache gotcha). `./wbuild verify_darwin` from a clean `bin/`
produces byte-identical `wv2/wv3/wv4_darwin_raw` artifacts.
`update_darwin` follows the same policy as `update`: manifest entry
ported (`./archive.sh w_darwin`, then `cp -f bin/wv3_darwin w_darwin` —
archive.sh grew that seed-name argument), and is the gate that promotes
a self-signing seed.
Native macOS planning (#620) now uses the full generated registry. Directory
listing and recursive hashing use Darwin's `getdirentries64` decoder, tested by
`mac_build_test` with sorted entries, nested files, an empty directory, a symlink,
and a cache invalidation check. The shell creates the symlink fixture because
Darwin's W `symlink()` remains a stub. The compiler dependency scan recognizes
`bin/wv2_darwin` and `./w_darwin`, so imported source changes also invalidate the
executor's cache. `build_darwin` and `verify_darwin` deliberately remain always-run.

`tools/manifest_host.w` adapts the logical manifest after generation and parsing,
before selection, execution or cache hashing. On macOS, `bin/wv2` commands use
`bin/wv2_darwin`; explicit target selectors are retained and an absent selector
still means x86 Linux. Only the build-system tools (`wtest`, `wbuildgen`, `wmeta`)
and the `generated` dependency closure acquire a native selector. Native compiler
and executor bootstrap aliases hash the actual host binaries, and compile outputs
use fresh inodes. Dependency queries, `archs --check`, `why` and `--defhash` use the
host compiler as well; failed closure entries validate its content hash, so a
cached Linux execution failure cannot mask a working native compiler.

On macOS `./wbuild tests` deliberately dispatches to `tests_darwin`, reporting the
number of step-bearing targets in the original `tests` closure excluded from the
qualified native plan. This is **not full cross-platform runtime coverage**.
The Darwin suite includes the native compiler fixpoint, optimizer regressions,
build-tooling regressions and its existing compile-only gates. Linux, Windows,
Wasm and other runtime coverage still belongs to their respective environments.
The count changes with the source tree. `./wbuild tests_darwin` explicitly requests
that same suite without the dispatch summary.

All targets stay discoverable. Compile-only targets remain usable for cross
compilation. Runtime targets outside the qualified Darwin suite (including its
dependencies and native build infrastructure) fail during planning with a platform
reason; this conservative policy also covers opaque shell steps. `--available`
reports and drops them, including targets with unavailable dependencies, rather
than executing ELF binaries or claiming they passed. Qualify additional native
runtime gates through `tests_darwin` membership. Explicit `-f` manifests retain
their own runtime policy; only their compiler executable is adapted.

`./wbuild wtest`, `bin/wtest changed --available <path>`,
`bin/wtest archs <path> --check`, and `./wbuild test_changed [flags]` work natively.
`test_changed` captures selection before execution, propagates selection errors,
and handles empty output without depending on GNU `xargs -r`. Linux planning and
its default suite are unchanged.

**C. Targets that don't fit wexec's execution model** — some because
they're genuinely interactive, some because they never terminate on
their own:
- `debug`, `net_debug`, `range_test_debug`, `simple_debug`,
  `struct_test_debug`, `threading_test_debug` (launch `ddd`/`gdb -ex run`
  against a freshly built binary) and `log_write`, `net_log`,
  `net_log_socket` (`sudo stap -e '...'`, streamed until killed): need a
  real TTY. `tools/wexec.w` always redirects a step's stdout/stderr into
  pipes it polls (`process_run` in `lib/process.w`) so it can buffer
  per-target output and check `expect_stdout`/`expect_stderr` — that's
  fundamentally incompatible with a full-screen debugger or a systemtap
  stream. The actual regression tests here (`debug_test`, `wdbg`) are
  already ported without needing a debugger UI, so there's no coverage
  gap, just a lost convenience wrapper.
- The bare `repl` target: also needs a live prompt (`repl_test` already
  covers the automated case and is ported).
- `tcp` and `whttp`: despite living in `tests/` and looking like ordinary
  test binaries, both `main()`s call a `server()` that `while (1): accept
  ...` forever — the Makefile rule never returns either, it's a "start a
  server, `curl`/connect to it by hand, Ctrl-C when done" convenience,
  not a one-shot test. Same bucket as the debuggers above.
- `graphics_demo`: opens a window and, unless invoked with `--frames N`,
  runs "until the window is closed" — also never terminates on its own
  in the Makefile's parameterless form. Same bucket.
- `asm_codegen_get_context`: not a W build/run step at all — one line
  that pipes a hardcoded snippet through `rasm2` as a lookup aid.
  Doesn't fit the "compile W, run binary" shape wexec targets have, and
  `rasm2` isn't installed in this environment. No wexec equivalent;
  drops with the Makefile with no replacement.
  Verdict for all of the above: leave as one-line manual instructions in
  README/AGENTS ("build with `./wbuild <binary-target>`, then run `ddd
  ./bin/<binary>` / `curl localhost:8080` / etc. yourself") once the
  Makefile goes away, rather than adding wexec's stdio-passthrough
  feature these would need. **Not yet done** — the manual-instructions
  doc pass is deferred to step 6 below, once the Makefile is actually
  being deleted and there's a concrete "where did this go" gap to fill.

**D. One-off dev/demo conveniences that do build, run, and terminate on
their own** — `asm_test`, `convert`, `cuda_smoke`, `elf`,
`grapheme_data`, `net`, `rewrite_c_strings`, `simple`, `testing_ground`.
**Ported** (commit alongside this doc update): each got a build.json
entry in the same idiom as the 176 pre-existing targets (compile step,
optional run step), verified by running `./wbuild <name>` for every one
of them. Two behave exactly as they already did under `make`, not as
regressions:
  - `asm_test` segfaults (exit 139) both under `make asm_test` and
    `./wbuild asm_test` — pre-existing breakage in `tests/asm_test.w`,
    unrelated to this migration, left as-is (not part of the `tests`
    aggregate either way).
  - `cuda_smoke` fails to compile (`symbol redefined: 'malloc'`) both
    under `make cuda_smoke` and `./wbuild cuda_smoke`, independent of
    GPU availability — also pre-existing, also outside `tests`.
  - `grapheme_data` regenerates `lib/grapheme_data.w`; running it
    produced no diff, confirming the checked-in file is current.
  Two Makefile targets in this same batch — `logging` (references a
  root-level `logging.w` that's now `lib/logging.w`) and `range`
  (references a root-level `range_test.w` that's now
  `tests/range_test.w`) — are **already dead**: `make logging` and
  `make range` both fail today (`file not found`, compiler search walks
  up to `/` and gives up) on an unmodified checkout. Not ported; they
  have nothing to port from.

**`clean`**: no manifest entry needed. `wbuild`'s own header comment
already documents the replacement (`rm -rf bin` resets the world); the
Makefile's extra `rm -f wv2 wv3 wv4 wv5 test test_output.txt
grammar_test` only cleans up root-level artifacts that the Makefile
itself wrote (wexec's outputs all live under `bin/`), so there's nothing
to port there beyond keeping `rm -rf bin/.wexec_cache` in the doc note.

### Functional (non-doc) dependents on `make`

Two files execute `make` at runtime, not just mention it in prose —
these block removal even after every target above is ported:
- `tools/mcp/w_toolchain_mcp.w`: `mcp_ensure_wv2`, `mcp_ensure_wtest`,
  `mcp_tool_build`, `mcp_tool_verify` and `mcp_tool_run_tests` all
  `words.push(c"make")` and shelled out to it. **Ported**: all five now
  push `c"./wbuild"` instead (the `mcp_valid_target` allowlist regex and
  JSON plumbing were unchanged — `./wbuild`'s target names are the same
  strings `make`'s were); doc comments and tool-schema description
  strings in the same file updated to match. `tools/lsp/w_lsp.w` and
  `tools/hooks/w_check_hook.w` had one cosmetic `make` mention each,
  also updated.
- `tools/test_map.w`: `wtest_add`'s dispatch has an explicit
  `strcmp(path, c"Makefile")` branch (currently falls through to the
  same `tests` catch-all as everything else, so it's behaviorally inert
  today) and a `build.json`/`wbuild` branch that adds `wexec_test` +
  `tests`. **Not yet done** — leave the Makefile branch alone until the
  Makefile is actually deleted (step 7); deleting it earlier would be
  dead-code removal for a file that still exists.

### Doc/prose references

`make <target>` phrasing to flip to `./wbuild <target>`, lowest priority
(do this pass last, once nothing is left to point at):  `README.md` (the
Quick facts / Build-verify-test / Repository-layout sections currently
present `make` as primary and `wbuild` as in-progress — invert that),
`AGENTS.md` (says commands "live in the Makefile"), `CLAUDE.md`'s
`## Commands` block, `.cursor/skills/{w-debug-wdbg,w-check-diagnostics,
w-repl-explore,w-select-tests}`, and the scattered single-line mentions in
`docs/todo.txt`, `docs/package_metadata.txt` and other `docs/projects/*.md`
files. **Not yet done** — deferred to step 6, together with group C's
manual-command notes, so both land as one coherent "here's what replaced
each `make` habit" pass instead of two.

### Sequencing

1. Port group D (mechanical, one commit, closes most of the gap). **Done.**
2. Port group B, the darwin triad — needs Mac verification, can't be
   done or verified from a Linux-only session. **Done**, authored and
   verified natively on the M3 (see group B above).
3. Land group C per the recommendation above (doc-only, no executor
   change needed). **Done**, folded into step 6: README's
   "Build, verify, test" section now carries the manual one-liners
   (REPL, graphics demo, tcp/whttp hand-testing servers, gdb/ddd,
   stap traces, rasm2 lookups).
4. Port group A's `update` and `test_changed` — `update` last and
   byte-for-byte, since it mutates the committed seed. Both **ported**:
   `test_changed` runs and was verified; `update`'s manifest entry was
   added and reasoned through (see above) but never actually invoked —
   promoting the seed is a maintainer decision, not a migration side
   effect.
5. Switch `tools/mcp/w_toolchain_mcp.w` off `make`. **Done**, see above.
6. Flip README/AGENTS/CLAUDE.md/skills to present `./wbuild` as primary;
   run a full `./wbuild tests` (plus `verify_x64`, plus the darwin triad
   on a Mac) as the parity gate before touching the Makefile itself.
   **Done**: README, AGENTS.md, CLAUDE.md, `.cursor/skills/*`,
   `.cursor/rules/*`, `.cursor/mcp.json` (its launch command shelled out
   to `make -s wmcp`) and the scattered `docs/`/`libs/` mentions all
   present `./wbuild` as the entry point; group C's manual one-liners
   landed in README. Historical records (`docs/done.txt`,
   `docs/mvp.txt`, dated design-doc narratives) intentionally keep their
   `make` phrasing.
7. Delete `Makefile`, `tools/test_map.w`'s now-dead Makefile branch, and
   this section's framing; drop the `Makefile` row from README.md's
   repository-layout table. **Done.**

Status: complete — the Makefile is deleted and `./wbuild`/`build.json`
is the only build entry point. This section stays as the record of what
moved where: groups A and D are ported (`update`/`update_darwin`
intentionally never invoked — seed promotion is a maintainer decision),
group B was authored and verified natively on a Mac, group C became
manual one-liners documented in README, and the MCP server, hook, LSP
and `.cursor/mcp.json` all bootstrap through `./wbuild`. The parity
gate ran on both hosts: a from-clean `./wbuild tests` passes on Linux
(host needs `libc6:i386` for the 32-bit dynamic-linking tests, same as
before; `asm_test`'s segfault and `cuda_smoke`'s compile error are
pre-existing and were identical under `make`), and
`./wbuild verify_darwin` matches `make verify_darwin` byte-for-byte on
the M3.

### Post-deletion audit: the gaps the group list missed

Re-diffing the deleted Makefile's full target set against the manifest
(after merging main's PAC/logpoint work) found coverage the group A–D
itemization had silently skipped, all ported now:

- **arm64 family** — `build_arm64`, `verify_arm64`, `arm64_smoke_test`,
  `dynamic_test_arm64`, `float_abi_test_arm64`, plus main's
  `pac_full_test_arm64` and `pac_corrupt_test_arm64`. The Makefile's
  `QEMU_ARM64 ?= qemu-aarch64-static -cpu max` override convention
  became `tools/run_arm64.sh`, since 2026-09 the W program `bin/wrun
  arm64` (`tools/wrun.w`; runs natively on arm64-Linux hosts like the
  w-dev container, under qemu elsewhere; `QEMU_ARM64` env still
  overrides). The corruption fixtures keep the Makefile's exact
  "died by signal" assertion via `sh -c '...; test $? -ge 128'`. All
  stay out of the `tests` umbrella (they need qemu or an arm64 host),
  exactly as under make.
- **`wdbg_x64`, `debug_test_x64`, `repl_test_x64`** — existed only in
  the Makefile; `debug_test_x64` and `repl_test_x64` were members of the
  Makefile's `tests_x64` umbrella and are members of the manifest's now.
  `repl_test_x64` follows the same porting precedent as `repl_test`
  (the `HOME=./bin` pty history assertions became a single
  `script -qc` line-editing case).
- **`debug_test` itself had drifted**: PR #36's frame-selection,
  compound-expression and watchpoint assertions, and PR #99's
  conditional-breakpoint/hit-count/logpoint assertions, were added to
  the Makefile only. Both blocks are in the manifest's `debug_test`
  (and `debug_test_x64`) now; the `grep -c ... = N` logpoint counts are
  expressed as expect/reject on the numbered "logpoint 1 hit N" lines.
- **Still dead, not ported** (reference root-level files that moved,
  broken under `make` too, or are commented-out experiments): `test1`,
  `test_debug`, `threading` (a commented-out clone() experiment, since
  deleted), joining `logging` and `range` from the group D notes.
