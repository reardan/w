# REPL-hosted thread stops (#878)

How a `debugger` stop on a thread an entry started is handled in the
interactive REPL, so it can be inspected and resumed without ending the
process.

Status: **implemented** for Linux x86 and x86-64, the targets with REPL
thread support (`repl_threads_enable`, `docs/projects/threads.md`).
Covered by `safe_repl_thread_stop_test` (+ 64-bit twin) and the updated
`debugger`-stop case in `safe_repl_session_test`.

## Background

The interactive REPL runs each entry in-process in its own JIT buffer
(`repl/core.w`). Since #713 an entry may spawn `lib/thread.w` /
`lib/safe_thread.w` threads that outlive it, and `debugger` statements
already trap into wdbg's command loop on the **main** thread
(`repl/frontend.w` installs `wdbg_trap` for SIGTRAP; `dbg_thread_stops`
is left 0, so wdbg's per-thread stop path from #853 is off in the plain
REPL). A `debugger` stop on a thread an entry *started* had nowhere to
go — the command loop and stdin belong to the main thread, which owns
the prompt between entries — so it ended the whole process
(`exit(128 + sig)`). This is the REPL-hosted analogue of the per-thread
stops wdbg debuggees already support.

## The three design questions

**1. Who owns the terminal while an entry's thread is stopped — preempt
the prompt, or queue the stop until the next prompt?**

Queue it. The main thread is the single owner of stdin and the compiler
between entries; preempting a half-typed line, or running a second
command loop on the stopped thread, would contend for stdin and the
compiler globals. So the stopped thread **parks**: it records its stop
(pc, esp, sig) and blocks inside its own signal handler
(`repl_thread_park`, `repl/core.w`). Control stays with the main thread,
which reports the stop at its next prompt (`repl_thread_announce`) and
drives inspection itself. Nothing on the parked thread runs while it is
parked, so the main thread reads its frame against the saved pc/esp.

Commands at the prompt:

- `:threads` — list the parked background thread (tid and location).
- `:thread` — inspect it read-only at its frame. Its locals and the
  session's checked values bind exactly as at a main-thread `debugger`
  stop (`debugger/eval.w`, `dbg_eval_entry` against the saved pc/esp);
  `:end` returns to the prompt leaving the thread parked, `:resume`
  continues it.
- `:resume` — continue the parked thread.

One thread parks at a time; a second that stops meanwhile waits for the
slot (a CAS on `repl_parked_tid`), so stops queue rather than race.

The stop is asynchronous to the prompt (an entry spawns a thread and
returns; the thread traps a moment later), so the park only happens once
the main thread is idle — `repl_eval_depth == 0`, i.e. it is not inside
`repl_eval`. If the spawning entry is still running, the thread waits
briefly for it to return to the prompt. If it never does — the entry is
**joining the stopping thread in the same entry**, so the main thread is
blocked and there is no prompt to hand the stop to — parking would
deadlock the join, so after ~5s the stop **fails closed**: it ends the
process with a clear message, exactly as a REPL-entry thread stop with
nowhere to go did before. (Resume a stopped thread before joining it.)

**2. How checked session bindings, loans and rollback interact with a
stop on another thread mid-entry.**

Inspection is read-only and runs on the main thread, so it neither
creates nor moves checked bindings: `:thread` evaluates through
`dbg_eval_entry`, the same path a main-thread stop uses, which binds the
frame's locals and the session's checked values for reading only and
rolls back anything an inspection entry fails to complete. The parked
thread itself runs no checked code while parked. A checked
`WSafeThread` handle a session binding holds is untouched by the stop;
it is simply not joined until the thread is resumed.

**3. What happens to the stopped thread when the session ends or the
entry rolls back.**

The main thread always **releases** any parked thread (resume it and
wait for it to leave its handler) before it joins, rolls back, or ends
the session (`repl_parked_release`, called from `repl_session_end`,
which runs on `:quit`, end of input and `:reset`). This matters for two
reasons:

- Destroying a checked owner that holds the thread's `WSafeThread`
  handle *joins* the thread. Joining a thread still blocked in its stop
  would deadlock, so the release resumes it first and lets it run to
  completion, and the join then reclaims it.
- Rollback of checked bindings must not free storage a parked thread
  still references. Releasing before the rollback lets the thread finish
  on the storage it owns (its payload, lent frames); once it is running
  again it is an ordinary live thread, so `:reset`'s existing rule keeps
  the code, globals and `thread_local` offsets reserved while it runs
  (`repl_reset_to_genesis`, `repl_keep_code`). Nothing is freed under a
  thread that is still parked.

## Implementation

- `repl/core.w`: the park slot and its handshake —
  `repl_thread_park` / `repl_parked_release` / `repl_thread_wait_parked`
  and the `repl_thread_parked` / `repl_parked_thread_*` accessors — plus
  the `repl_parked_release()` call at the top of `repl_session_end`.
- `debugger/wdbg.w`: `wdbg_trap` calls `repl_thread_park` for a
  background-thread stop in the plain REPL instead of exiting, and only
  exits when parking reports it could not hand off.
- `repl/frontend.w`: the `:threads` / `:thread` / `:resume` commands,
  the read-only inspect loop, and the once-per-stop prompt announcement.

Both `repl/core.w` and `debugger/wdbg.w` are in the compiler's seed
import graph (`compiler/cli.w` imports `debugger/wdbg.w`), so the change
uses only seed-compatible syntax and passes `./wbuild verify` and
`verify_x64`.

## Not covered / follow-ups

- x86/x64 Linux only, like the rest of REPL threading.
- A parked thread's stop address is reported as a raw code address: the
  thread function lives in the JIT entry buffer, which carries no image
  symbols (the same reason `repl_fault_trace` skips those frames), so
  function/line symbolization is unavailable there.
- Only a `debugger` statement triggers a stop in the plain REPL. wdbg's
  registered breakpoints are a wdbg-only feature (`dbg_thread_stops`);
  parking a thread stopped on a registered breakpoint (disarm / rewind /
  re-arm) is not wired here.
- A later entry that joins an already-parked thread without resuming it
  still deadlocks; the prompt tells the user to `:resume` first.
