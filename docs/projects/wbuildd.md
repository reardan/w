# wbuildd: a persistent build/check daemon, and the AST question behind it

Design assessment for issue #231. Companion to
`docs/projects/build_system_next.md` (which surveys wexec's remaining
duplication and directions 1–4 for the manifest/cache layer) and
`docs/projects/parser_generator.md` (the PG milestones referenced in
§3). Follows the same survey → directions → staged-recommendation shape
as `build_system_next.md`.

Status: design 2026-07-16; stage-1 prerequisites (§5.1) landed
2026-08-04 — `lib/inotify.w` (per-arch `sys_inotify_*` shims for
x86/x64/arm64 Linux, stubs elsewhere, record parsing, mask constants;
`tests/inotify_test.w`) and `lib/net.w`'s AF_UNIX surface
(`sockaddr_un_init`, `socket_bind_unix`/`socket_connect_unix`,
stale-file-aware `socket_bind_unix_replacing_stale`,
`socket_listen_unix_path`/`socket_connect_unix_path`;
`tests/unix_socket_test.w`). Stage 2's first read-only milestone
landed 2026-09-25 as `tools/wbuildd.w` (`bin/wbuildd`, target
`wbuildd`) with its byte-identity gate `tests/wbuildd_test.w`; §6
records the maintainer's decisions that scoped it and §8 describes
what was built. The next milestone (issue #483) landed the same day:
the `build` RPC, client auto-start and the `verify_warm` gate
(`tests/wbuildd_build_test.w`), described at the end of §8. Watch
mode (`bin/wbuildd watch`, rattle gap plan unit V1) landed 2026-12-22
with its gate `tests/wbuildd_watch_test.w`; §8 "Watch mode" describes
it. The REPL server and the darwin dirent fix remain unimplemented.

The #488 `wc2` experiment is complete and retired. Its
[ownership, cache and benchmark findings](wc2.md) remain available; ongoing
AST work is exclusively in the [production compiler migration](ast_migration.md).
That migration is opt-in and self-hosts with zero expression fallbacks, but
has no retained module trees or resident AST cache yet. It remains separate
from wbuildd's existing cache. The option (b)/stage-4 discussion below records
the original experiment proposal; it is not a recommendation to revive wc2.

## 0. Summary

wbuild/wexec are deliberately one-shot (`docs/projects/wexec.md`): every
invocation re-hashes its inputs and, because the compiler is
single-pass with no AST or IR, every compile re-parses its whole import
closure from scratch. §1 below measures what that actually costs on
this tree. The costs are real but concentrated in a few specific
operations — `wv2 deps`/`w check` on the compiler's own closure, and the
first `wtest changed` after a build — not everywhere. That shapes the
recommendation: **the daemon (issue #231 proposal 1) is cheap,
low-risk, and buys most of the win by itself; the AST work (proposal 2)
is a separate, much bigger bet that the daemon does not require.**
wlsp/windex moving back in-tree (proposal 3) is a corollary of the
daemon, not an independent project.

## 1. Current-state cost measurements

Measured on this checkout (`x86_64` Linux, 4 cores), 2026-07-16, after
`git fetch origin claude/github-issues-sonnet-waves-pg24mh && git merge`.
Three runs each where variance mattered; the numbers below are
representative, not best-case.

| Operation | Cold | Warm | Notes |
|---|---|---|---|
| `./wbuild build` (bootstrap wv2→wv3→wv4→wv5) | 50.0–50.8s (`rm -rf bin` first) | 0.53–0.54s | Warm run is two `wexec_cache` hits (`wv2`, `build`); see §1.1. |
| `w check --json w.w` (whole compiler closure) | 7.0–7.2s every time | — | No warm/cold distinction: `check` always re-parses from the file, there is no cache layer between invocations at all. |
| `w check --json tests/hello.w` (leaf) | 0.054–0.056s | — | Same story, just a much smaller closure. Confirms `build_system_next.md`'s "leaf compiles are already effectively instant." |
| `bin/wv2 deps w.w` | 7.1–7.2s every time | — | Costs the same as a full `check` — deps is derived by actually compiling, there is no memoization at this layer. |
| `bin/wv2 deps tests/hello.w` | 0.054–0.055s | — | Leaf case, for scale. |
| `git diff \| wtest changed` (real diff touching `lib/env.w`) | **140–147s** (`rm -f bin/.wtest_deps_cache` first) | 0.13s | ~1080x. This is the single sharpest before/after number on the whole tree — see §1.2. |
| `./wbuild tests` (436 targets, fully cached, no-op) | — | see §1.3 | Pure re-hash/re-stat overhead with zero recompilation. |

### 1.1 `./wbuild build`: cold vs warm

Cold (`rm -rf bin`) is a full four-stage self-compile plus the wexec
bootstrap itself: ~50s (two independent runs, ~50.0s and ~50.8s — the
second additionally re-downloaded the pinned seed binary since a fresh
worktree does not carry it). Warm (immediately rerun) is 0.53–0.54s —
two `wexec_cache` hits reported as `wexec: target wv2 (cached)` /
`wexec: target build (cached)`. This is wexec's existing on-disk
`bin/.wexec_cache` stamp mechanism (`tools/wexec.w:180`–`196`) already
doing its job: the ~0.5s here is *not* daemon territory, it is mostly
process-spawn and stat/hash overhead for a target whose steps didn't
run. `build_system_next.md`'s "~4.6s full self-compile" figure is
lower than this session's ~50s cold number; the gap is plausibly
sandbox/host variance (this run includes the wexec-from-seed bootstrap
step folded into the same cold measurement, on a shared/throttled
sandbox host), not a regression — the warm number is the one that
matters for day-to-day iteration, and it is already sub-second.

### 1.2 The real cost: deps/closure computation has zero cross-invocation memory

`w check` and `wv2 deps` on `w.w` cost ~7.1s **on every single
invocation**, cold or warm, because there is no cache between them at
all — each is a fresh process that tokenizes and parses the whole
closure from nothing. This is issue #231's "every compile re-parses its
whole import closure" claim, precisely measured.

`bin/wtest`'s own deps-closure cache (`bin/.wtest_deps_cache`,
documented in `CLAUDE.md` and `tools/test_map.w`) is the one place this
is already solved at the file level: the first `wtest changed` after a
build computes and caches import closures for every target root, and
warm runs read that cache instead of re-deriving. The measured
before/after here — **~143s cold (avg of two runs), 0.13s warm** — is
the empirical shape of what a resident daemon buys for free everywhere
else `wv2 deps`/`w check` are called repeatedly (agent edit→check
loops, `wtest changed` variants, a future LSP): the daemon is
functionally "make `bin/.wtest_deps_cache`'s trick apply to every
deps/check/symbols call, kept warm in memory instead of re-read from
disk each time, and invalidated by file events instead of recomputed by
full re-walk."

### 1.3 `./wbuild tests`: re-hash overhead on a no-op run

A no-op `./wbuild tests` still re-hashes: every cacheable target's key
is `SHA-256(target definition + dependency keys + every input file's
bytes)` (`tools/wexec.w:180`–`296`), recomputed from scratch each
invocation and compared against the stamp in `bin/.wexec_cache/<name>`
— there is no persistent in-memory hash cache, only the on-disk stamp
the freshly-recomputed key is checked against. Deps-driven targets
additionally re-validate `bin/.wexec_deps_cache`'s `H` line by
re-hashing every file in the cached closure (`tools/wexec.w:420`–`460`).
A fully-built, fully-cached `./wbuild tests` (436 targets) run for this
doc took noticeably longer than a "pure re-hash, zero work" run should
— it did not finish inside a 300s budget even against an already
fully-built `bin/`, which itself is informative: **hashing/re-validating
436 targets' full input closures is not free even when nothing
changed**, and some portion of the umbrella (`parser_generator_w_test`'s
whole-repo sweep and other FORCE-style targets with no declared
"inputs", per `build_system_next.md`'s duplication-class notes) is not
cacheable at all and re-runs its real work every time regardless. The
qualitative point holds either way: **the cost scales with total input
bytes (and, for FORCE targets, total re-execution time) across all 436
targets, every single invocation**, even when nothing changed and
nothing needed recompiling. A daemon that watches files and keeps
validated hashes resident turns the cacheable majority into "0 files
changed since last check" — an O(inotify events since last run)
operation instead of an O(total input bytes) one — though it does
nothing for FORCE-style targets, which are a separate, orthogonal cost
(see `build_system_next.md`'s direction 1 on tightening "inputs"
declarations, which is the actual fix for those).

## 2. The daemon design

### 2.1 Protocol sketch

JSON-RPC 2.0 over a unix-domain socket, using the existing
`lib/json_rpc.w` + `lib/event_loop.w` stack as-is (both have tests:
`lib/json_rpc_test.w`, `lib/event_loop_test.w`, `lib/poll_test.w`).
`jsonrpc_serve_listener` (`lib/json_rpc.w:328`) already accepts clients
from an arbitrary listening fd on an `event_loop` and multiplexes
requests with timers — it does not care what address family the fd
came from, so the daemon's listener setup is the only new plumbing (see
§2.3 gap). Sketch of the method surface, modeled on `w check --json`
/ `wv2 deps` / `wv2 symbols --json` / `wtest changed`'s existing CLI
contracts so a thin client can mostly reformat existing flags into a
request:

```
build(target: string[], keep_going?: bool, jobs?: int)
  -> { ok: bool, targets: [{name, status: "ok"|"cached"|"failed"|"skipped", stderr?}] }

check(file: string, arch?: string)
  -> { diagnostics: [{severity, message, file, line, column}] }   # w check --json, unchanged shape

deps(file: string, arch?: string)
  -> { files: string[] }        # wv2 deps, unchanged shape

symbols(file: string)
  -> { symbols: [...] }         # wv2 symbols --json, unchanged shape

test_changed(diff_paths: string[])
  -> { targets: string[] }      # bin/wtest changed, unchanged shape

status()
  -> { pid, version, uptime_ms, warm_files: int, cache_hit_rate, watching: bool }

shutdown() -> {}
```

Every method's response shape matches what the existing CLI already
prints (or its `--json` variant), on purpose: a thin `wbuild`/`wexec`/
`wtest`/`w` client can try the daemon first and fall back to the exact
current one-shot code path with no format translation, and no existing
consumer (a human, a script, the moved-out wlsp/windex) has to change
its parsing to benefit. Framing is `lib/framing.w`'s Content-Length
scheme (issue #231's own "or the simpler `lib/framing.w` protocol?"
open question is really "JSON-RPC already *is* framing.w plus a
method-dispatch envelope" — `lib/json_rpc.w:1`–`10` builds directly on
`lib/framing.w`, so this isn't an either/or).

### 2.2 Lifecycle

*(The first milestone started the daemon explicitly (decision 1 in
§6); issue #483 added client auto-start as sketched below, for the
`bin/wbuildd` client commands and, opt-in, `WBUILDD=1 ./wbuild`.
Staleness as implemented is described in §8.)*

- **Who starts it**: `wbuild`/`wexec`/`w`/`wtest` each try to connect to
  a well-known socket path first (`bin/.wbuildd.sock`, next to the
  existing `bin/.wexec_cache`); on `ECONNREFUSED`/socket-missing, the
  client spawns the daemon detached (fork + `setsid`-equivalent) and
  retries the connection with a short backoff, then falls through to
  the one-shot path if the daemon still isn't answering (§2.6). No
  separate "start the daemon" step for a human to remember — this
  mirrors how `wbuild` already bootstraps `bin/wexec` from the seed on
  first run.
- **Staleness / self-re-exec**: the daemon must detect that its own
  binary is older than the source tree it would serve queries against —
  otherwise a `wbuildd` built before a compiler change silently serves
  stale `check`/`deps` results forever. Concretely: on startup (and on
  every N minutes or every file-watch event touching its own transitive
  closure), compare the daemon binary's recorded build cache key (the
  same `wv2`-target key `wexec_cache_key` already computes,
  `tools/wexec.w`) against a freshly computed one; on mismatch, finish
  in-flight requests, `exec()` a freshly-built daemon binary in place
  (same pid, clients' connections survive an `exec`, in-flight
  unfinished requests do not), or exit and let the next client respawn
  it if a rebuild is needed first. This needs its own state — nothing
  in the current cache format tracks "am I, the currently running
  process, still fresh" — the closest existing precedent is
  `wexec_cache_fresh`'s stamp-comparison logic, generalized to compare
  against the running binary instead of a target's declared outputs.
- **Multiple daemons / lock file**: the socket path itself is the lock
  — `bind()` on a unix socket whose path already exists as a socket
  fails; a client that gets `ECONNREFUSED` against an existing path
  should unlink and retry once (stale socket from a killed daemon)
  before giving up and running one-shot.

### 2.3 File watching on Linux

**No inotify wrapper exists in `lib/` today** *(landed 2026-08-04 as
`lib/inotify.w`, per the recommendation below; the paragraph is kept
as the design rationale)* — confirmed by search
(`inotify` matches nothing under `lib/`, `libs/`, or `tests/`). This is
exactly the gap issue #231 flags as an open question ("inotify shim in
`lib/__arch__/*/syscalls.w` (none exists today), or mtime polling
first?") and it is a real prerequisite, not a nice-to-have: without it,
"warm state invalidated by file watching" degrades to either (a) mtime
polling — cheap to build, but reintroduces exactly the kind of
full-tree stat sweep the daemon exists to avoid, just done resident
instead of per-invocation, or (b) blocking on every request until a
fresh hash check — defeats the purpose. Recommend adding a minimal
`lib/inotify.w` (`inotify_init1`, `inotify_add_watch`,
`inotify_rm_watch`, `read()`-and-parse the `inotify_event` struct
array) as a per-arch syscalls addition next to the existing
`lib/__arch__/*/syscalls.w` shims, wired into `event_loop` as one more
watched fd (`event_loop_add_fd`, `lib/event_loop.w`) — the daemon's
main loop then reduces to "run the event loop; on an inotify event,
invalidate the affected file's hash and everything whose closure
includes it; on a JSON-RPC request, answer from resident state,
recomputing only what inotify marked dirty." `IN_MODIFY`/`IN_CREATE`/
`IN_DELETE`/`IN_MOVED_FROM`/`IN_MOVED_TO` per watched directory covers
the common editor-save case; watching every directory in the repo
individually (no recursive inotify on Linux) is a few hundred `fd`s at
this repo's size — fine for one process, needs an explicit
add-watch-on-new-directory hook for directories created after the
daemon starts.

**Second, smaller gap in the same neighborhood** *(landed 2026-08-04:
`lib/net.w` grew the AF_UNIX helpers, including the §2.2 stale-socket
unlink-and-retry as `socket_bind_unix_replacing_stale`)*: `lib/net.w`
has no unix-domain-socket *bind*/*listen* helper. `af_unix()`
(`lib/net.w:18`) exists and is used today only for `socket_pair`
(`lib/net.w:143`, an anonymous connected pair via `sys_socketpair`),
not for a path-bound listening socket — there is no `sockaddr_un`
struct or `socket_bind_unix`/`socket_listen_unix` alongside the
existing `sockaddr_in`/`socket_bind_ipv4`/`socket_listen`
(`lib/net.w:9`–`115`). This is a small, mechanical addition (one struct
+ `sys_bind`/`sys_connect` with an `AF_UNIX` sockaddr whose path is a
NUL-padded 108-byte field on Linux) — worth listing as a second
concrete prerequisite alongside inotify, since `jsonrpc_serve_listener`
itself is already address-family-agnostic (it just watches an fd) and
needs nothing else changed. A loopback TCP socket on a fixed local
port is a viable fallback if this is deprioritized, at the cost of a
port-collision story a unix socket path doesn't have.

### 2.4 Cache invalidation strategy

Two layers, matching the two existing on-disk caches this replaces the
*repeated-recomputation* of (not their format):

- **Deps/closure layer** (replaces `bin/.wtest_deps_cache` /
  `bin/.wexec_deps_cache`'s "recompute and re-validate every
  invocation" behavior): resident map from file path → (content hash,
  parsed import list, last-checked mtime). An inotify event on a
  watched file invalidates that file's entry and every closure entry
  that transitively includes it (the daemon already holds the reverse
  edges once it has computed a closure once). A `deps`/`check` request
  against a file whose closure is still valid answers from memory with
  no filesystem re-read at all; against a dirty one, re-parses only the
  invalidated files, not the whole closure.
- **Target/output layer** (replaces `bin/.wexec_cache`'s
  "recompute-key-then-stat-compare every invocation" behavior):
  resident cache key per target, seeded from the on-disk stamp at
  daemon startup, invalidated the same way. `build`/`test_changed`
  requests reuse `wexec`'s exact key formula (SHA-256 over target
  definition + dependency keys + input bytes,
  `tools/wexec.w:180`–`296`) so the daemon and a one-shot fallback
  agree on cache hits byte-for-byte — the daemon must not become a
  second source of truth for what a target's key *is*, only a place
  that avoids recomputing an unchanged one.

Both layers are pure accelerants over the existing formats: a daemon
that crashes or is killed loses only its warm state, not correctness —
the next one-shot invocation (or a freshly spawned daemon) rebuilds the
same answer from the on-disk stamps exactly as today.

### 2.5 Concurrency model

`lib/event_loop.w` is single-threaded `poll(2)` — one fd/timer table,
one `event_loop_run_once` call per iteration
(`lib/event_loop.w:1`–`10`). That is the only realistic choice today,
not a simplification made for this doc: `lib/thread.w`'s documented MVP
constraints (`lib/thread.w:30`–`38`) are that *only the main thread* may
call `thread_spawn`/`thread_join`/`parallel_for` (the handoff globals
and the brk allocator are unsynchronized), worker functions **must not
allocate** (no `malloc`/`new`/`list`/`map`/print formatting), and
there is no thread pool — every spawn pays a fresh 4MB-stack `clone`
that is never reclaimed on join. None of that composes with "handle N
concurrent JSON-RPC requests, each of which parses W source and builds
a symbol table" — request handling allocates constantly. A thread-pool
daemon is not a smaller version of the event-loop daemon; it is
blocked on `lib/thread.w` growing a real pool with an allocator story,
which is out of scope here.

Practical consequence: **wbuildd is single-threaded**, serving one
request to completion before the next, same as `wexec`'s own
single-process model today minus the process-spawn overhead. This is
fine for the target workload (an agent's edit→check loop, an LSP's
hover/diagnostic requests) which is latency-bound on a single client,
not throughput-bound across many — `-j N` parallel *target* execution
(compiling several `.w` roots as child processes) still works exactly
as `wexec` does it today, forked as subprocesses the event loop watches
via `event_loop_add_fd` on their pipes, same pattern `lib/task.w`
already uses for its coroutine scheduler (`lib/task.w:44`, `:181`).
Parallelism across *build steps* is unaffected; only "handle two
unrelated `check` RPCs at the exact same instant" is serialized, which
is unlikely to matter at this repo's single-developer/single-agent
usage pattern.

### 2.6 Failure / fallback

Every client (`wbuild`, `wexec`, `w`, `wtest`) must work with the
daemon dead, absent, or misbehaving — same non-negotiable invariant
`tools/wexec.w`'s remote-cache section already documents for
`W_CACHE_URL` ("a cache outage ... must never be able to break a
build, only slow it back down to as if this feature didn't exist",
`tools/wexec.w:1354`–`1362`). Concretely: connection refused, connect
timeout (a few hundred ms, not seconds — this must not make an
uncached cold path slower than it already is), a malformed response,
or an explicit `WBUILDD=0`/`--no-daemon` opt-out all fall through to
today's one-shot code path with no behavior change and at most one
"daemon unreachable" warning per process (mirroring
`wexec_remote_warn`'s one-line-then-silent pattern,
`tools/wexec.w:1425`–`1432`). The daemon is purely additive: deleting
`bin/.wbuildd.sock` and killing the process must be equivalent to the
daemon never having existed.

## 3. AST options (a) / (b) / (c)

All three are framed against the same four axes: self-host fixpoint
risk (`./wbuild verify`, wv3==wv4==wv5 byte equality), the seed
constraint (what must stay compilable by the pinned 32-bit seed), the
REPL/wdbg in-process coupling, and what the PG's just-landed milestones
change about option (b)'s cost.

### 3.1 (a) Cache below the AST — resident token streams + import graph + symbol tables

Codegen stays exactly single-pass; nothing about `grammar/`'s
parse-and-emit fusion changes. This is precisely what §2.4's "deps/
closure layer" already is — option (a) is not really a separate AST
option, it is the daemon's own cache design. **Self-host risk: none**
(no compiler behavior changes). **Seed constraint: none** (no new
syntax, no new seed-graph modules — the daemon's cache lives in
`wbuildd`, outside `w.w`'s import closure). **REPL/wdbg: unaffected**
— `repl/core.w` and `debugger/eval.w` keep compiling through the
production `compiler.compiler` exactly as now; the daemon's cache is a
different process. **Unlocks**: fast `deps`/`symbols`/`check` from
warm state (§1.2's ~1080x number), nothing else — no multi-error
reporting (the compiler still calls `error()` and longjmps/exits on the
first problem), no incremental recompile (codegen still has to replay
the whole target from tokens even if tokenizing is memoized), no
resident *semantic* index beyond what `symbols --json` already exposes
today. This is the "cheapest, limited win" the issue itself names it.

### 3.2 (b) Reuse the ParserGenerator as the AST producer

`libs/extras/parser_generator` + `tests/parser_generator/w.pg` already
parse every tracked `.w` file today (`parser_generator_w_test`,
enforced on every PR touching a `.w` file per `wbuildgen`'s residue
rule), producing a full `pg_ast_node` tree
(`libs/extras/parser_generator/ast_node.w`) — this is not hypothetical,
it exists and is exercised now. A leaf tool (`bin/wc2`, per the issue's
own naming) walking that tree for codegen is architecturally separable
from `w.w`: it would live under `tools/`, not `compiler/`/`grammar/`,
so **it does not enter the seed's transitive import closure** unless
and until it is promoted — same seed-safety story any new leaf tool
gets today. **Self-host risk: none while it stays a leaf tool** — `wc2`
producing wrong output fails its own tests, not `./wbuild verify`,
because `verify`'s fixpoint is defined over `w.w`'s existing
single-pass path, untouched. Risk appears only if/when `wc2` is
proposed as a *replacement* front end, which is a different, much
later decision with its own promotion path (mirroring `./wbuild
update`'s seed-promotion discipline).

**Does M1/M2 change the calculus?** Meaningfully, yes, but not enough
to change the recommendation on its own. `docs/projects/parser_generator.md`'s
"Since 2026-07 (issue #329 milestone 2)" section documents LL(1)
committed dispatch landing: FIRST/FOLLOW analysis
(`libs/extras/parser_generator/analysis.w`) replaces blind
backtracking for 109/118 of `w.pg`'s rules, cutting the whole-repo
`parser_generator_w_test` sweep from 78s to 19s (~4x) and — just as
relevant for a codegen consumer — eliminating the leaked/garbage
partially-built `pg_ast_node`s that backtracking used to produce on
every failed alternative (issue #329's design doc, §3 point 1). A
codegen walking this AST today gets a cleaner, faster-to-produce tree
than it would have before M1/M2 landed. **What M1/M2 does *not* give
option (b)**: `w.pg` is still explicitly a *syntax-shaped* validator,
not a semantic one — issue #329's own assessment is blunt about this:
"a context-free `.pg` can't decide [context-sensitive parses]", citing
`variable_declaration()`'s `type_lookup(token) >= 0` gate
(`grammar/variable_declaration.w:77`) and the generic re-parse pattern
(`grammar/generic.w`) as things `w.pg` "papers over ... with
backtracking and over-acceptance. Fine for syntax validation;
disqualifying for emit-as-you-parse." A `wc2` built on today's `w.pg`
AST would need to re-derive every one of those semantic decisions
itself (type table, declaration-before-use symbol resolution) — the
AST gives it *shape*, not *meaning*. **Milestone 3** (streaming mode:
listener callbacks, `mode streaming`, actions/predicates) is a design
doc only as of this writing (issue #329 comment, not yet implemented)
and is explicitly scoped as *not* a compiler-replacement path (issue
#329 §2 "Non-goals": "Replacing the production compiler front-end...
its semantics... would merely relocate into action blocks"). It targets
streaming *tooling* (formatters, validators), which is a different
consumer than a codegen backend wanting a materialized tree — so M3
landing would not directly help option (b) either; if anything, a
codegen backend wants the *opposite* of streaming (a full tree to walk
and re-walk), making M3's investment orthogonal rather than a
prerequisite.

**Unlocks**: multi-error reporting (the AST mode can report every
`recover`-marked repetition's errors in one pass — `w.pg` already does
this for its own syntax, per `docs/projects/parser_generator.md`'s
"Error recovery" section), a resident index queryable without
shelling out (a `wc2`-backed daemon endpoint could answer `symbols`/
`deps`-shaped queries off the AST directly instead of re-deriving from
`compiler.compiler`'s side-effecting pass), and a proving ground for
whether AST-based codegen is even viable for this language's semantics
before touching the seed graph at all. **Does not unlock**: a verified
drop-in replacement for `w.w`'s compile path — that requires
re-implementing every semantic decision `grammar/*.w` currently makes
inline, which is most of the actual compiler.

### 3.3 (c) A real AST in the compiler proper

`grammar/` rules build nodes, `code_generator/` walks them. This is the
"real end-state" the issue names it, and the biggest risk by a wide
margin on every axis:

- **Self-host fixpoint**: `./wbuild verify`'s wv3==wv4==wv5 byte
  equality is defined over the *current* single-pass emission path.
  Introducing an AST changes what "the compiler" computes at every
  intermediate stage; the issue's own open question — "how does
  warm-state compilation interact with the verify gate — daemon-produced
  binaries must be byte-identical to cold builds (add a `verify_warm`
  target?)" — applies in sharper form here: an AST-based codegen must
  produce byte-identical output to the single-pass path for the entire
  transition, staged per grammar rule with the single-pass path kept as
  a verified fallback (the issue's own phrasing), which means running
  *two* front ends in parallel and diffing output for as long as the
  migration takes.
- **Seed constraint**: `grammar/`, `code_generator/`, and `compiler/`
  are all in `w.w`'s transitive import closure (per `CLAUDE.md`'s "Seed
  constraint" section) — every line of a new AST layer here must be
  seed-syntax-safe until a `SEEDS` bump, same discipline that already
  governs every compiler-tree change. This is not a blocker (the whole
  compiler already lives under this constraint) but it rules out
  reaching for any convenience syntax the AST work might otherwise
  want.
- **REPL/wdbg interactions — the sharpest concrete risk this doc can
  point to**: `repl/core.w` (`import compiler.compiler`,
  `repl/core.w:41`) and `debugger/eval.w` both link the *entire*
  production compiler in-process and run it against a live, mapped
  executable buffer. `repl/core.w`'s header is explicit that a compile
  error "checkpoints the compiler's globals" and rolls them back via
  `repl_setjmp`/`repl_longjmp` (`repl/core.w:1`–`33`); `debugger/eval.w`
  says outright "the whole compiler is already in this process, and the
  debuggee's code buffer, symbol table and type table are all live —
  the same in-process model the REPL runs on"
  (`debugger/eval.w:1`–`12`). Any AST introduced into `compiler/`/
  `grammar/` becomes new mutable state that this checkpoint/rollback
  machinery must also snapshot and restore on every failed REPL entry
  or `wdbg` breakpoint expression — today that machinery only has to
  reason about the symbol table, type table, and code buffer. Getting
  this wrong doesn't fail loudly in `verify`; it corrupts REPL/wdbg
  session state in ways that would only surface as flaky
  multi-entry-session bugs, exactly the failure mode `repl/core.w`'s
  fault-recovery design was built to eliminate for runtime faults, not compiler-state ones.
- **Unlocks**: everything — multi-error reporting for the *production*
  compiler (today's actual limitation, not just `w.pg`'s), true
  incremental recompile (patch a definition's machine code without
  replaying the whole target — though `build_system_next.md`'s
  direction 4d already flags that single-pass direct byte emission
  makes *patching* binaries specifically hard even with an AST, since
  every definition's address depends on everything emitted before it),
  and a resident index that is the actual source of truth rather than
  a derived approximation. This is the only option that changes what
  the compiler itself can do, not just what tooling built around it can
  do.

### 3.4 Assessment

(a) is not really optional — it's what the daemon's cache layer already
is, ships with §2, and has no self-hosting exposure. (b) is a real,
separable experiment: cheap to attempt (leaf tool, no seed exposure),
now meaningfully cheaper to build well thanks to M1/M2's cleaner/faster
AST output, but bounded — it proves whether AST-based codegen is
viable for W's semantics without answering whether it's viable *inside*
the actual compiler, because `w.pg`'s permissive syntax-only stance
means the hard part (context-sensitive decisions) isn't in scope for
it. (c) is the only option that delivers what issue #231's title
actually promises ("AST-based codegen") but carries self-hosting risk
and REPL/wdbg blast radius disproportionate to what's needed to unblock
the daemon, which does not require it at all.

## 4. Interaction with the remote build cache (`W_CACHE_URL`)

The daemon and the remote cache (`tools/wexec.w:1350`–`1432`, landed as
part of the current wave — issue #251 D3-2) solve different layers and
should compose, not duplicate:

- **Remote cache** = a dumb content-addressed HTTP store keyed by the
  same SHA-256 target key wexec already computes
  (`GET/PUT <W_CACHE_URL>/objects/<key>`, bundle format documented at
  `tools/wexec.w:1364`–`1399`), populated by CI, read by every
  developer/agent checkout. It answers "has *anyone* already built this
  exact target." It is stateless per request — no daemon, no resident
  process, gated entirely on an env var so its absence is a no-op
  (`wexec_cache_url()`, `tools/wexec.w:1405`–`1414`).
- **wbuildd's warm cache** = an in-process, single-checkout-local
  answer to "did *this tree, since I started watching it,* actually
  change." It answers a cheaper and different question — not "does
  this key exist anywhere" but "do I even need to recompute the key."

Composition, not duplication: `wbuildd`'s target-layer cache (§2.4)
should call exactly the same `wexec_cache_remote_try`/
`wexec_cache_remote_push_if_enabled` path wexec already has
(`tools/wexec.w:1683`–`1730`) on an actual miss, unchanged — the daemon
short-circuits *before* that path only when its resident state already
knows nothing changed, which is strictly upstream of "check local
stamp, then check remote." Concretely: `wbuildd`'s per-target flow
becomes (1) inotify says nothing touched this target's closure since
last check → answer from memory, done; (2) something touched it →
recompute the key the same way `wexec_cache_key` does today → check
local stamp → check `W_CACHE_URL` → build. Steps 2 onward are
literally `wexec`'s existing code, reused rather than reimplemented,
which also means the daemon and a one-shot `wexec` fallback (§2.6)
never disagree about whether a target is cacheable or what its key is
— the daemon is a memoization layer in front of `wexec`'s existing
logic, not a parallel implementation of it. The CAS wire format
(`libs/extras/vcs/cas.w`'s `cas_object_path` loose-object layout,
already what the remote cache's server fixture in
`tests/wexec_remote_cache_test.w` speaks) is shared infrastructure
either way; nothing here proposes a second protocol.

## 5. Staged recommendation

1. **Stage 1 — prerequisites** (small, independent PRs, no daemon yet)
   *(the first two landed 2026-08-04, issue #231; the dirent fix is
   still open, Mac-gated)*:
   `lib/inotify.w` (§2.3), a unix-domain-socket bind/listen helper in
   `lib/net.w` (§2.3), and — if the daemon is meant to serve macOS
   agents too, not just Linux — validating the darwin dirent decoding
   `docs/projects/ai_tooling_next_steps.md` flags for
   `wexec_collect_dir` (issue #231's own open question calls this out). Each is a self-contained,
   low-risk library addition with its own tests, landable independently
   of everything else in this doc.
2. **Stage 2 — `wbuildd` MVP** *(read-only milestone landed
   2026-09-25, §8; `build` still open)*: single-threaded event-loop daemon,
   unix-socket JSON-RPC (§2.1), serving `check`/`deps`/`symbols` first
   (the highest-value, lowest-risk endpoints — read-only, no target
   execution, directly answers §1.2's ~1080x opportunity), with the
   full lifecycle/staleness story (§2.2) and transparent fallback
   (§2.6) from day one, not bolted on later — a daemon that can
   silently serve stale answers is worse than no daemon. `build`/
   `test_changed` (target execution, §2.1) follow once the read-only
   surface is proven, reusing `wexec`'s existing cache-key and
   remote-cache code paths unchanged (§4).
3. **Stage 3 — wlsp back in-tree**: once stage 2's `check`/`symbols`/
   `deps` endpoints exist, moving `wlsp` back in (the 2026-07 plan's
   framing: "the server and its first consumer co-evolve in one repo")
   becomes a thin
   protocol adapter PR, not a design decision — this is a corollary of
   stage 2, not new scope. The REPL websocket server
   (the 2026-07 plan's deferred item 15, "couples to #231") should be
   designed against the *same* `event_loop`/`json_rpc` stack at this point too, per that doc's
   explicit note — likely as a second listener (`jsonrpc_serve_listener`
   or a raw websocket upgrade over `libs/standard/web/http_server.w`,
   which landed this wave) on the same daemon process rather than a
   separate one, since both are "expose live in-process compiler state
   over a socket" problems. *(Decided in §6, item 3: the REPL server
   will be a separate process.)*
4. **Stage 4 — completed and retired AST option (b) experiment**:
   `wc2` tested AST code generation and resident queries without entering
   the seed graph. Its [findings](wc2.md) are preserved; its compiler,
   service and build targets have been removed. Do not schedule more work
   on this separate implementation.
5. **AST option (c) — underway in the production compiler**:
   continue the [production migration](ast_migration.md), retaining
   self-host fixpoints, cross-backend differential checks, and REPL/debugger
   recovery gates. Owned semantic traversal trees, opt-in isolated multi-error
   checking and native scalar-function incremental sessions now exist. Complete
   emission-independent module trees and general incremental compilation remain
   open in #489; the retired experiment's #488 remains closed. Neither its
   prototype cache nor the new incremental session API is integrated into wbuildd.

## 6. Decisions

The maintainer's answers to the open questions this section used to
list (2026-09-25). They scope the first milestone (§8).

1. **Lifetime: explicit.** `bin/wbuildd start|stop|status`, plus
   `serve` to run it in the foreground. Clients never spawn a daemon;
   with none running they fall back to the one-shot command. No
   auto-spawn in this milestone (§2.2's sketch stays as rationale for
   a later one). *(Issue #483, the next milestone, added auto-start;
   see §8.)*
2. **Read-only surface:** `check`, `deps`, `symbols`, and
   `test_changed` target selection (the same output as
   `bin/wtest changed`). `test_changed` rides with the read-only
   endpoints because it computes a target list and runs nothing. No
   build/execution RPCs yet; `wtest changed --run` is never served.
3. **REPL server: out of scope.** It will be a separate process later,
   not a second listener on `wbuildd` — a read-only query daemon and a
   server that mutates live compiler state for eval are different risk
   profiles.
4. **A verify gate is required:** a test asserting that every
   daemon-served response is byte-identical (stdout, stderr, exit
   status) to the one-shot command's output — `bin/wv2 check --json`,
   `bin/wv2 deps`, `bin/wv2 symbols --json`, `bin/wtest changed` — for
   a handful of inputs, including after editing files, so the inotify
   invalidation is exercised. That is `tests/wbuildd_test.w`
   (`wbuildd_test`, in `tests`).
5. **macOS: not in this milestone.** `wbuildd` is Linux-only for now.
6. **Windows/wasm: one-shot path, indefinitely.** Stated explicitly:
   the first milestone supports **Linux x86 and x86-64 only**
   (inotify + AF_UNIX sockets + fork/exec). darwin, win64 and wasm
   consumers keep using the one-shot commands (`bin/wv2 check`,
   `bin/wtest changed`, ...) — not as a temporary gap to wait out.
   arm64 Linux has the inotify shims and would likely work, but is not
   tested or claimed.

## 7. Note on the `--keep-going` open question

Issue #231's "Scheduling: fold in the backlog's `--keep-going` mode
while the executor is being reworked?" is stale as of this wave:
`wexec --keep-going` already exists and is documented
(`tools/wexec.w:52`, `:104`, `:1239`–`1292`, `:1831`–`1843`) — a target
whose dependency failed or was itself skipped is tracked and reported
in a summary epilogue rather than aborting the run. Nothing in this
design needs to fold it in; `wbuildd`'s `build` RPC (§2.1) exposes it
as a boolean flag that maps straight onto the existing behavior.

## 8. The first read-only milestone, as built

`tools/wbuildd.w` is one binary acting as both daemon and client
(`./wbuild wbuildd` builds `bin/wbuildd`; compiled to a `.stage` file
and `mv`'d into place like `bin/wexec`, since a running executable
cannot be overwritten in place).

**Commands.** `bin/wbuildd [--socket P] [--no-daemon|--require-daemon]
<command>`: `serve` (foreground), `start` (spawns `serve --detach` —
`setsid`, output to `bin/.wbuildd.log` — and waits until it answers),
`stop`, `status [--json]`, `affected PATH...` (the memoized queries an
edit to PATH would invalidate; it asks a running daemon and never
starts one), `watch ...` (rerun on save, "Watch mode" below), and the
queries `check|deps|symbols
ARGS` (≡ `bin/wv2 check|deps|symbols ARGS`), `defhash ARGS` (≡ `bin/wv2
defhash ARGS`, issue #485) and `changed ARGS`
(≡ `bin/wtest changed ARGS`, including a path list on stdin). The
socket is `bin/.wbuildd.sock` relative to the checkout root; `serve`
options are `--prewarm-manifest M`, `--no-prewarm`, `--no-refresh`
(no background re-check, below), `--log FILE` and
`--idle-timeout-ms N` (exit after N ms without a request — what the
test uses so a failed run cannot leave a daemon behind).

**Protocol.** JSON-RPC 2.0 over `lib/framing.w` Content-Length frames
(`lib/json_rpc.w`, §2.1), methods `check`, `deps`, `symbols`,
`defhash`, `test_changed`, `affected`, `status`, `shutdown`, and the
long-lived `build` and `watch` (protocol 4). A query's params are
`{protocol, cwd, args, stdin?}`; its result is `{stdout, stderr,
status, cached}` — the one-shot command's raw output bytes rather than
re-parsed diagnostics, so byte-identity with the one-shot path holds by
construction and no consumer changes its parsing. `{error}` results
(protocol mismatch, a client in another working directory, a flag that
writes files such as `-o`/`--ptx`, `--run`) make the client fall back.
The listener is the daemon's own rather than `jsonrpc_serve_listener`:
that one makes accepted sockets non-blocking, and `write_all` then
truncates any answer bigger than the socket buffer at the first
`EAGAIN` (`symbols --json w.w` is ~740KB) — accepted sockets stay
blocking with a send timeout instead, and `SIGPIPE` is ignored.

**Client fallback (§2.6).** No socket, connection refused, a malformed
or error response, `WBUILDD=0` or `--no-daemon` → the client `execve`s
the one-shot command (replaying stdin through a pipe if it already
consumed it). `--require-daemon` turns fallback into exit 2, which is
how the gate proves an answer came from the daemon.

**Warm state and invalidation.**

- *check/deps/symbols:* each answer is memoized under its exact
  argument list together with the import closure of its single root
  file — the output of `bin/wv2 deps [arch] <root>`, itself memoized.
  A repeat request is answered with no compiler run until inotify
  reports a change to a file in that closure (`check --json w.w`:
  ~1.2s → ~2ms on the x86_64 host this was built on). Which answers an
  event drops is decided by a module graph (below); only a C header
  (`.h`/`.c`, the compiler's only non-`.w` inputs via `import c`)
  edited, a file in `docs/diagnostics/` changed (a record's `explain`
  field says which explanations exist), `bin/wv2` or `bin/wtest`
  replaced, or an inotify queue
  overflow (which also re-walks the watches) still drops the whole
  memo. Requests whose closure cannot be pinned down — several roots,
  an absolute, `..` or dot-directory path, a root whose `deps` fails
  (syntax errors) — are never cached, so they always run the compiler. Every request first drains pending
  inotify events, so an edit that finished before the request was sent
  is always seen. The memo is bounded (256 answers, oldest evicted
  first).
- *test_changed:* runs `bin/wtest changed` per request (fast whenever
  `bin/.wtest_deps_cache` is warm). The daemon keeps that cache warm:
  at startup and, debounced by 1.5s, after any `.w` edit or directory
  change outside `bin/` (scratch sources there are never manifest
  roots) or a compiler rebuild, it runs `bin/wtest cache [-f manifest]` in
  the background, so the cold closure walk (§1.2's ~143s) is paid off
  the agent's critical path. A query arriving mid-prewarm waits for it,
  keeping one writer of the cache file. Replacing the subprocess with
  an in-memory closure index (§2.4's "deps/closure layer" proper) is
  follow-up work; it would change latency, not answers.
- *Watches:* one inotify watch per directory under the root (dot
  directories such as `.git`/`.claude` skipped; new directories added
  as they appear). Under `bin/`, only `.w` files and the `wv2`, `wtest`
  and `wbuildd` binaries matter; other build outputs are ignored.

**Staleness (§2.2).** Compiler rebuilds are seen as `bin/wv2` /
`bin/wtest` events and clear the memo. When `bin/wbuildd` itself is
replaced the daemon exits (clients fall back until the next `start`),
so an old daemon never serves with outdated logic; requests also carry
a protocol number the daemon must match.

**Known limits.** Single-threaded: one request at a time, and a cold
`test_changed` or a big `check` blocks other clients until it finishes
(§2.5). The daemon's environment, not the client's, is what the
compiler subprocesses see (the compiler reads no environment
variables today). C headers outside the tree (`/usr/include`) are not
watched; restart the daemon after changing system headers. The
build RPC (below) now covers §2.4's target layer; wiring `wtest` and
`w` themselves to try the daemon first is still open.

### Module-graph invalidation and background re-check (completion plan C3.4)

**The graph.** The memo's closures form a graph built with
`compiler/module_graph.w`, the compiler-free half of
`compiler/module_dependencies.w`. It is the same graph type and the
same `module_dependencies_invalidate` walk. There is one node per file
any closure named and one node per memoized answer, with an edge from
the answer to every file it read. "Which answers does this edit affect"
is `module_dependencies_invalidate` over the edited paths, and
`bin/wbuildd affected PATH...` prints exactly that set without dropping
anything. When an answer goes, `module_dependencies_forget` detaches its
node, and the next stored answer reuses the node, so the graph does not
grow with churn. The graph is reset with the memo.

The snapshot is the import closure that `bin/wv2 deps` printed, not the
compiler's retained binding/type edges. A check's output depends on
every file it read, including warnings in an imported module whose
bindings the root never uses. So the file-level closure is the precise
set here, and the narrower per-binding edges would be unsound for it.

**Resolution events, narrowed.** Before C3.4, a `.w` file created,
deleted or renamed anywhere, or a directory created or moved, dropped
the whole memo, because it could change what an import resolves to.
Under the compiler's search order (the working directory, then its
parents, then the compiler binary's directory and its parents,
`compile_relative_path`), a cached closure resolved every import at
its first candidate inside the checkout. An import found in a parent
directory prints an absolute path, and such closures are never cached.
So a path P appearing can only redirect imports that fell through to
`bin/P`. A `.w` event at P now drops the answers that read P, plus, for
a create or a rename onto P, the answers that read `bin/P`. A directory
event drops the answers that read a path under it or under its `bin/`
twin. One consequence: an editor that saves by writing a temporary file
and renaming it over the original (IN_MOVED_TO) used to drop every
answer, and now drops only the answers that read that file. A test
creating scratch `.w` files under `bin/` now drops nothing.

**Background re-check.** Dropped answers are queued and re-computed in
the background:

- debounced 200 ms, and one compiler run at a time;
- at most 8 per burst (`wbd_refresh_limit`), most recently used first,
  with a `deps` query that a queued `check` brings along evicted first;
- a check's missing closure runs its `deps` alongside it, so a re-check
  costs the longer of the two runs, not their sum.

While a re-check runs, a stand-in answer node carries the dropped
answer's closure. An event touching any of those files marks the run
stale and kills it, and it is queued again (up to three times). A run
that read a file outside the old closure is stored only if no event
arrived while it ran. A request for an answer being re-checked waits
for that run instead of starting a second one. `status` reports
`refresh` (idle/pending/running/disabled), `refreshed`,
`refresh_discarded`, `graph_modules`, `memo_clears` and `last_clear`
(the cause of the latest whole-memo drop). `serve --no-refresh` or
`WBUILDD_REFRESH=0` turns the re-check off; invalidation is unchanged.

**Measured.** The setup: 18 roots (every 20th `tests/*_test.w` plus
`module_dependencies_test`, `ast_retained_memory_test`,
`did_you_mean_test`, `sha256_test`, `tools/wbuildd.w` and
`tools/deps_cache.w`) were checked through one daemon (36 memo entries:
each check plus its deps). Then a one-line comment was appended to a
file, either written in place or saved by rename. "Dropped" counts memo
entries; "re-checked" counts compiler runs for roots. "To all warm" is
the time from the edit until all 18 roots had been answered again: the
background re-check plus a query of every root.
`compiler/tokenizer.w` is read by 2 of the roots; `lib/sha256.w`, a
leaf with no imports, by 6. The host was the 4-core box, lightly
loaded.

| Edit | Save | main: dropped / re-run on next query / to all warm | C3.4: dropped / re-checked in background / next round (misses) / to all warm |
| --- | --- | --- | --- |
| `compiler/tokenizer.w` | in place | 4 / 2 roots / 2.85 s | 4 / 2 roots / 0.05 s (0) / 1.63 s |
| `compiler/tokenizer.w` | rename | 36 / 18 roots / 6.07 s | 4 / 2 roots / 0.04 s (0) / 1.72 s |
| `lib/sha256.w` | in place | 12 / 6 roots / 4.29 s | 12 / 6 roots / 0.05 s (0) / 2.91 s |
| `lib/sha256.w` | rename | 36 / 18 roots / 5.96 s | 12 / 6 roots / 0.05 s (0) / 3.38 s |

If the agent queries immediately after the save, without waiting for
the background run, the round takes 1.4-2.3 s with C3.4 (1-3 misses;
the rest were refreshed while it queried), against 2.9-6.1 s on main.

**What it does not do.** It does not make builds incremental. A
re-check is a full `bin/wv2 check` of that root; it reuses no compiled
code. Per-definition reuse needs relocatable definition records
([incremental_compilation.md](incremental_compilation.md), "Per-definition
relocation"). The answer/file graph is rebuilt from `deps` output; the
compiler's retained graph is not shipped to the daemon. A new file in a
*parent* of the checkout that shadows a `bin/` fallback is outside the
watched tree, as before.

### Build RPC, auto-start and `verify_warm` (issue #483)

**`bin/wbuildd build ARGS` ≡ `bin/wexec ARGS`.** The executor is
compiled into the daemon: `tools/wexec.w` no longer holds `main()`
(`bin/wexec`'s entry point is now `tools/wexec_main.w`), so
`tools/wbuildd.w` imports it and calls `wexec_main`. A build request
carries the client's argument list, working directory (it must be the
daemon's root), environment and umask, and its stdin, stdout and
stderr travel with the request as `SCM_RIGHTS` descriptors
(`lib/unix_fds.w`, over the new `sys_sendmsg`/`sys_recvmsg` shims).
The daemon forks a child that `dup2`s them onto 0/1/2, closes every
other descriptor, restores `SIGPIPE`, and runs `wexec_main`, so output
streams live into the caller's terminal exactly as a one-shot run's
would, and the child's exit status becomes the answer. Every argument
`bin/wexec` takes works (`--keep-going`, `-j`, `-f`, `--list`, ...,
§7). The daemon answers a `build_started` notification with the
child's pid first; the client then forwards SIGINT/SIGTERM/SIGHUP to
it (wexec's own handler tears the build down and exits 128+signal) and
never falls back to the one-shot command after that point, which would
run the build twice. The event loop keeps serving queries while builds
run; concurrent builds meet wexec's own `bin/.wexec_lock`, as one-shot
runs do.

**Warm state a build reuses** (answering §2.4's two layers):

- *The generated default manifest*, already parsed
  (`wexec_warm_manifest`, used by `wexec_load_manifest` when no `-f`
  is given): the first build generates it in its child with stderr
  captured, replays that stderr, and reports the text back; later
  builds replay the same stderr and skip generation (~0.3s here).
  Dropped by any inotify event outside `bin/` — generation reads
  sources, `# wbuild:` directives, sidecars and `build.base.json`, never
  `bin/`.
- *Content hashes* (`wexec_file_hashes`, the memo behind the
  import-closure checks of the deps-driven cache keys): each child
  reports the hashes it computed; the daemon keeps one unless an event
  touched that path after the fork. An event drops a path's hash (a
  directory created, deleted or moved drops every hash under it, a
  queue overflow all of them), and before
  every fork each kept hash is re-checked against the file's size,
  inode, mtime and ctime, so a write inotify cannot see still rehashes.
- *Import closures* stay in `bin/.wexec_deps_cache`, which each child
  loads as a one-shot run does; with warm hashes their validation is
  the cheap part.

Cache keys, stamps and the deps cache format are wexec's own, computed
by the same code, so a daemon build and a one-shot build agree on every
cache hit — the daemon is only a place that avoids recomputing unchanged
inputs, never a second definition of a key. A no-op `build wv2` here:
~0.53s one-shot, ~0.18s through a warm daemon.

**Staleness.** The build RPC runs the executor this binary was compiled
with, so a replaced `bin/wexec` (like a replaced `bin/wbuildd`) makes the
daemon stop listening, finish the builds in flight and exit; the next
client starts a fresh one.

**Auto-start (§2.2).** When nothing answers on the socket, a client
command (`check`, `deps`, `symbols`, `defhash`, `changed`, `build`; never `status`
or `stop`) spawns `serve --detach` itself and retries for up to 15s
before falling back. It prints nothing of its own, so answers stay
byte-identical. Only a working directory holding `build.base.json`
auto-starts a daemon. An auto-started daemon exits after an hour
without requests (`WBUILDD_IDLE_TIMEOUT_MS`), logs to
`bin/.wbuildd.log` (`<socket>.log` for another `--socket`), and skips
the `test_changed` prewarm when `WBUILDD_PREWARM=0`. `--no-autostart`
or `WBUILDD_AUTOSTART=0` disables it; `WBUILDD=0` still bypasses the
daemon entirely. `./wbuild` itself stays one-shot unless `WBUILDD=1`
is set, which refreshes `bin/wbuildd` and runs `bin/wbuildd build`
(falling back to `bin/wexec` if `wbuildd` cannot be rebuilt).

**The gate.** `verify_warm` (`tests/wbuildd_build_test.w`, in `tests`)
builds a scratch manifest's targets — a root with an imported helper
for x86 and x64, the compiler self-compiled from `w.w`, a root that
does not compile, a `sleep` — one-shot and through its own daemon, and
asserts identical stdout, stderr and exit status for cold
(`--no-cache`), cached, failing and `--keep-going` runs and for the
default manifest (`--list`, generated cold and then served warm), and
that every output binary of a daemon build is byte-identical to the
cold build's, including after an edit inside an import closure. It
also checks signal forwarding (SIGTERM to the client → 143) and
auto-start.

**Limits.** `tools/wexec.w` builds only for the default x86 target
(it has no `x64` platform files), so `bin/wbuildd` is a 32-bit binary
now; it runs on x86-64 Linux hosts like the rest of the toolchain. A
build's children see the client's environment, but the check/deps/
symbols subprocesses still see the daemon's.

### Save-time defhash index (issue #485)

`bin/wbuildd defhash ARGS` is memoized like `check`: the answer is
kept with the root's import closure and dropped, then re-computed in
the background, when a file in that closure changes. Those memoized
`defhash <path>` answers are the resident index.

**Save-time rehash.** When inotify reports a `.w` file outside `bin/`
finished (`IN_CLOSE_WRITE`, or renamed into place), the daemon queues
`defhash <path>` on the background re-check queue, whether or not
anyone asked for that file before. It is queued behind every answer a
request has used (`used_ms` 0), so it never delays one, and it is
bounded and debounced like the rest of the queue. Until it has run, the
only file it is known to read is the saved file, so an event anywhere
during the run makes the daemon redo it (up to three times) rather
than store it. `status` reports `defhash_indexed` (index entries),
`defhash_rehashes` (save-time runs queued) and `defhash_index_served`
(records handed to `bin/wtest`). `--no-refresh` turns the save-time
rehash off with the rest of the re-check.

**Serving it to `wtest changed --defhash`.** A `test_changed` request
with `--defhash` first waits for a defhash re-check in flight, then
writes the index to `bin/.wbuildd_defhash_index.<pid>`: one NDJSON
record per memoized single-path answer, `{path, digest, status,
stdout}`, where `digest` is the SHA-256 of the file's content now (all
pending events were drained first, so the answer matches it). bin/wtest
gets `--defhash-index FILE` appended to its arguments, and
`wtest_defhash_collect` uses the record for a path in place of running
`bin/wv2 defhash` only while the file still has that digest. A missing
record, a different digest, or an unreadable or malformed index runs
the compiler as before. The record holds the one-shot command's exact
stdout and status, so the selection, the `--verbose` notes and the exit
status are the same with or without it; `wbuildd_test` compares
`changed --defhash` through the daemon with the one-shot run, and
`wtest_defhash_test` checks that a matching record is used and a stale,
failed or malformed one is not. A client may not pass
`--defhash-index` itself; such a request falls back to the one-shot
command.

**Limits.** Only the worktree side of the comparison is served. The
other side is a revision's content (`git show HEAD:<path>`), staged to
a scratch file and hashed per run, as before. A query arriving inside
the 200 ms debounce after a save finds no record yet and runs the
compiler itself, which is correct but not warm. Selection itself still
runs in `bin/wtest` with its own closure cache; moving it into the
daemon is the in-memory closure index that §8's `test_changed` notes
leave open.

### Watch mode (rattle gap plan, unit V1)

Nothing in W rebuilt on save before this. `bin/wbuildd watch` runs
something once, then again whenever a save concerns it, until Ctrl-C.
It has three forms:

```sh
bin/wbuildd watch [-f M] [-j N] [--keep-going] [--no-cache] [--ordered-output] TARGET...
bin/wbuildd watch --changed [-f M] [-j N] [--keep-going] [--ordered-output]
bin/wbuildd watch --check [ARCH] [--lint ...] FILE.w...
```

- **`watch TARGET...`** runs the targets as `bin/wbuildd build
  TARGET...` does (the arguments are `bin/wexec`'s, including the
  direct-file form `watch [x64] tests/foo_test.w`), with the run's
  output in the caller's terminal. It then waits. A save of a file in
  the input closure of any named target runs them again; wexec's
  content-hash cache decides which of them actually rerun, so the
  rerun is what `bin/wexec TARGET...` would do at that moment.
- **`watch --changed`** waits for a save, then runs the targets
  `bin/wtest changed --available` selects for the files saved since
  the last run. That is the selection `./wbuild test_changed` makes for
  a diff, restricted to the saved files. It does not run anything at
  the start. A batch that selects no target prints `passed, 0 targets
  (nothing selected)`.
- **`watch --check FILE...`** is the plan's `check --watch`. It prints
  `check --json FILE` for each FILE at the start, and again for a FILE
  after each save of a file in that FILE's import closure. Each batch
  ends with a terminator record (below). The words before the files
  are `bin/wv2 check`'s own (`x64`, `--lint`, ...).

Each form also takes `--debounce-ms N` (default 100) and
`--once-after=N`, which makes the client exit with status 0 after N
runs (or N check batches), whether they passed or not. `--once-after`
is a test aid: it is how a script gets a watch that ends by itself.

**What the caller sees.** Before each run the client writes a note to
stderr, and after it one status line to stdout:

```
wbuildd watch: watching (Ctrl-C to stop)
wbuildd watch: run 1
wbuildd watch: run 1: passed, 11 targets (1 ran, 9 cached, 1 aggregate), 1733 ms
wbuildd watch: run 2: saved lib/inotify.w; started after 104 ms
wbuildd watch: run 2: failed (status 1), 2 of 3 targets finished (1 ran, 1 cached), 412 ms
```

`N targets` is the size of the run's dependency closure. A cache hit
counts as cached and a target without steps (an umbrella) as an
aggregate. The rest ran. The note names up to eight saved files, then
`(and K more)`. `started after` is the time from the first save of the
burst to the fork, as the daemon measured it. The run's own output
sits between the note and the status line, exactly as a `build`
prints it.

**The terminator record of `--check`.** A batch is the bytes `check
--json FILE` printed (its NDJSON diagnostics on stdout, its stderr on
stderr), then one line on stdout:

```json
{"watch":"done","file":"tests/foo_test.w","run":2,"status":1,"errors":1,"warnings":0,"cached":false,"elapsed_ms":284,"latency_ms":100}
```

| Field | Meaning |
|---|---|
| `watch` | Always `"done"`. No compiler diagnostic has a `watch` key, so this is how a reader tells the terminator from a diagnostic. |
| `file` | The FILE this batch checked, as named on the command line. |
| `run` | The batch's number, counted from 1 across all FILEs of this watch. |
| `status` | The exit status of `check --json FILE`, or -1 when the check could not be run (the reason is on stderr). |
| `errors`, `warnings` | How many records of the batch have that `severity`. |
| `cached` | Whether the daemon answered from its memo. |
| `elapsed_ms` | How long the check took in the daemon. |
| `latency_ms` | Time from the first save of the burst to the start of the check. 0 for the first batch. |

The diagnostics and the terminator of one batch go out in one write,
so a reader never sees a terminator before its diagnostics. A clean
batch is the terminator alone, with `"status":0,"errors":0,"warnings":0`.

**Why the loop is in the daemon.** The alternative was a client that
watches the tree itself and calls `build` after each save. The daemon
already holds what the loop needs: the inotify watches over the whole
tree (a client loop would set up a second set), the event that drops a
warm hash or the warm manifest (so a run forks from exactly the state
that event left, with no round trip between the event and the fork),
and the build RPC's forked executor. It also sees the client die as an
end of file on the socket. So `watch` is one more long-lived request:
the client sends `{mode, args, files, env, umask, debounce_ms, runs}`
with its stdin, stdout and stderr as `SCM_RIGHTS` descriptors, and the
daemon sends notifications, which the client only prints:
`watch_started`, `watch_run {run, pid, latency_ms, saved, saved_count}`,
`watch_done {run, status, elapsed_ms, total, completed, cached,
aggregates, selected}`, `watch_check {file, run, stdout, stderr,
status, cached, errors, warnings, elapsed_ms, latency_ms}` and
`watch_end {reason, restart}`. A request the daemon refuses is
answered `{error}` and the client exits 2. `status` reports `watches`
(registered now), `watch_runs` and `watch_probes`.

**Which saves count.** A save is a file closed after writing, renamed
into place, created, deleted or moved.

- `watch TARGET...`: each run's child reports every file its cache
  keys read (the import closures of the compile roots and the declared
  `inputs`) and the keys themselves. A save of one of those files runs
  again. Any other save outside `bin/` forks a silent *probe*: a child
  that regenerates the manifest as a build would and recomputes the
  keys, without running anything. A key that differs from the last
  run's means run again, and equal keys mean do nothing. That is how a
  new file that joins a closure is picked up: a new file under a
  declared input directory, a new test that an umbrella now contains
  and an edited `# wbuild:` directive all change a key. A probe costs
  one manifest generation and the key hashing, and prints nothing.
- While the inputs are not known, every save outside `bin/` runs
  again. That is the case for a target with steps and no cache key
  (`force` without `inputs`), for `--no-cache`, and after a failed run
  that did not reach every target or whose compile root no longer
  compiles (`bin/wv2 deps` prints no closure for a root with a compile
  error, so the key covers only the declared inputs).
- `watch --changed`: every save outside `bin/` counts, and its path
  goes to `bin/wtest changed`.
- `watch --check`: a save of a file in FILE's import closure, which is
  the closure of the memoized `deps` answer the check ran beside. A
  FILE that does not compile has no known closure, so until it compiles
  again any `.w` save re-checks it. A `.h` or `.c` save and a replaced
  `bin/wv2` re-check every FILE.

**Ignored.** Dot directories such as `.git/` (the daemon never watches
them), editor swap and backup files (`.name`, `name~`), and everything
under `bin/`. The one exception under `bin/` is a file that a cache
key or an import closure names, such as a scratch source, and the `-f`
manifest. When the inotify queue overflows, every watch but
`--changed` runs again, since any file may have been saved.

**Debounce and one run at a time.** A save that counts starts a timer.
The run starts once `--debounce-ms` (100) pass without another such
save, and at the latest ten times that after the first, so a tool that
keeps writing cannot hold a run off forever. A watch has one child at
a time. Saves that arrive while it runs only mark the watch, and when
the child has reported, the timer starts again. A save during a run
therefore costs exactly one more run, however many saves there were,
and the last save is never dropped. The rerun sees the content of the
last save because the daemon drains its inotify queue before it forks.

**Idle cost.** An idle watch uses no CPU. The daemon blocks in its
event loop's `poll`, and its one periodic timer, the
`--idle-timeout-ms` check, is paused while a watch is registered (a
watch keeps the daemon alive). The client blocks in a `poll` on the
socket and a self-pipe that its signal handler writes to.
`wbuildd_watch_test` reads both processes' CPU ticks from
`/proc/<pid>/stat` across 1.5 s of idling and requires 0 for the
client and at most 1 for the daemon.

**Ending it.** Ctrl-C (SIGINT) ends the watch with exit status 0 and
leaves the daemon running. SIGTERM and SIGHUP end it with 128 + the
signal. When a run is in flight the client forwards the signal to it,
as `build` does, and waits up to three seconds for the run's status
line (`failed (status 130)` after Ctrl-C). A second signal ends the
wait. `bin/wbuildd stop` ends every watch: the client prints `wbuildd
watch: the daemon stopped` and exits 1. A watch with a run in flight
ends when that run has finished, as the daemon waits for a build. A daemon that stops because its own binary or `bin/wexec` was
rebuilt tells the client to connect again: the client prints `wbuildd
watch: the daemon's binary was replaced; connecting again`, starts the
new daemon, and goes on with the same run numbers. `watch TARGET...`
then runs once more, which is a cache hit unless something changed.
The client gives up after three sessions in a row that produced no
run.

**Hosts.** Linux only, like the daemon. On another host the client
prints `wbuildd watch: not supported on this host: it needs the
wbuildd daemon, which needs Linux inotify` and exits 2. The plan's row
said the Mac falls back to polling. That was not built: there is no
daemon on the Mac to poll for, and a polling watcher could not be an
idle one. `--no-daemon` and `WBUILDD=0` are refused the same way,
since there is no one-shot command to fall back to.

**Measured** (`wbuildd_watch_test`, 4 cores): from a save to the start
of the rerun is 100 to 104 ms, which is the debounce plus 0 to 4 ms.
That held with two copies of the test and four busy loops running at a
load average of 16. From a save to the end of a `--check` batch for a
small file is 300 to 580 ms, nearly all of it the compiler. In this
checkout, `watch inotify_test` started its rerun 119 to 133 ms after a
save.

**The gate.** `./wbuild wbuildd_watch_test`
(`tests/wbuildd_watch_test.w`) builds a miniature checkout under
`bin/`, with its own daemon and socket, and checks: the first run and
its status line; idle CPU; a save inside the closure starts a rerun
within one second (the best of up to five tries, so a loaded machine
does not fail it) and the rerun shows the new content; a save outside
the closure costs a probe and no run; a new file under an input
directory is picked up; SIGINT exits 0 and the daemon survives; two
saves during a run produce exactly one more run, which sees the second
save; `--changed` selects by saved file; `--check` prints a diagnostic
then the terminator for an introduced error, a clean batch after the
fix, and nothing for an unrelated file; `stop` ends a watch; and a
replaced `bin/wexec` makes the client connect again.

**Limits.**

- A run takes `bin/.wexec_lock`, as every build does, so a `./wbuild`
  in another terminal and a watch's run wait for each other.
- A target that rewrites one of its own inputs outside `bin/` reruns
  forever, and while the inputs are not known, so does a target that
  writes any file outside `bin/`. The events a run causes are applied
  before its status line, so they are seen as saves made during the
  run.
- Under `bin/` only files a key or closure names count. A watch whose
  inputs are not known does not react to other saves there, because a
  failing run's own scratch files would then rerun it forever.
- Files outside the checkout root are not watched.
- A `--check` batch runs the compiler inside the daemon's single
  thread, as a `check` request does, so other requests wait for it.
- `watch --changed` passes at most 4096 saved paths per batch to
  `bin/wtest`.
- `watch --changed` runs whatever `bin/wtest changed` selects, however
  long it takes. In this checkout a save of any file under `tests/`
  selects `wfuzz_c_import`, which fuzzes for up to an hour, because
  that target declares `tests/` as data. Ctrl-C stops the run.
- The first `watch --changed` batch after a build pays for `bin/wtest
  changed`'s import-closure cache, which can take minutes
  (`bin/.wtest_deps_cache`). Later batches are fast.
