# Discarded results: the `unused-result` warning and `@must_use`

Unit K4 of [rattle_gap_plan.md](rattle_gap_plan.md). A function that can
fail says so in what it returns, and W let a caller drop that value
without a word:

```w
parse_config(path)        # the error, if any, is gone
task_mutex_try_lock(m)    # the lock may or may not be held
```

The compiler now warns about both lines, in every compile:

```
warning: result of 'parse_config' is discarded; it returns wresult[config*]* [unused-result]
  --> app.w:12:2
   |
12 | 	parse_config(path)
   | 	^
   = help: write '_ := parse_config(...)' to discard it on purpose
```

## An always-on warning

The rule began as an opt-in lint rule (`check --lint`). It is now one of
the compiler's ordinary warnings.

| Question | Answer |
| --- | --- |
| When does it run | In every compile and every `check`, with no flag. `--lint` adds nothing to it |
| Which files | Every file the compiler compiles: the files named on the command line and everything they import, the auto-imported runtime included. A library's dropped result is reported to every program that imports it, as its type mismatches are |
| How often | Once for each place in the source. A generic function's body is reported once, not once for each instance; a function inlined at several call sites is reported once, where it is defined |
| `--strict` | Counts it, like every warning: a `--strict` build fails on a dropped result. The self-host stages build with `--strict`, so the compiler's own sources cannot drop one |
| `--json` | One record for each finding, with code W0520, W0521 or W0522 and the `_ := ...` advice in `help` |
| Interactive entries | Quiet: see "At a prompt" below |

### What this changes for you

A program that compiled without warnings can now print some, and a
`--strict` build that passed can now fail. Both happen only where a
statement calls a function and drops a `wresult[T]`, a `result` or
`option` sum type, or the value of a function its author marked
`@must_use`.

What it buys: the error a function reported can no longer be lost by
leaving out an `if`. In this tree the rule found a TLS key update whose
failed send was followed by a key change anyway, an undo planner that
read an unparsed key as row 0, and a build executor that reported a
written file as good when its mode could not be set ("What the marks
found" below).

To silence one finding, say that the drop is meant:

```w
_ := parse_config(path)      # preferred: it stays visible in the code
parse_config(path)  # nolint
```

There is no flag that turns the rule off for a whole compile. A library
that reports a finding in every program that imports it is fixed in the
library.

### At a prompt

The REPL, `bin/wsh` and `bin/wdbg` compile what is typed into them in
process (`repl/core.w`). A call typed at a prompt is run to see its
value or for its effect, so there is nothing to warn about:

| Where | Reported |
| --- | --- |
| A bare call at a prompt (`reserve(1)`), which echoes its value | no |
| A statement of an entry (`if ready: reserve(2)`, a loop) | no |
| `p reserve(1)` in `bin/wdbg` | no |
| The body of a function defined at the prompt | yes: it is a function like any other |
| A file the session loads (`repl file.w`, `:load`, `bin/wsh script.w`, the program `bin/wdbg` debugs), and any file an entry imports | yes: a file is compiled as a file |

The exemption is the entry's own statements, found by the function they
are compiled into (`lint_interactive_function`). An embedding host that
calls `repl_eval` gets the same behaviour.

## What is reported

An expression statement that is a call, when nothing reads the call's
value and either of these holds.

**The return type is a result.** The test is made on the function's
declared return type, after `const` and other qualifiers are dropped,
by value or behind one pointer:

| Return type | Counts | How it is recognized |
| --- | --- | --- |
| `wresult[T]*`, `wresult[T]` | yes | An instance of the generic struct `wresult` of `lib/result.w`: its type-table name starts with `wresult$`, which no source identifier can spell |
| `option[T]`, `result[T, E]` | yes | A generic sum type (an `enum` with payload variants) named `option` or `result`: the instance's name starts with `option$` or `result$` |
| `option`, `result` | yes | A sum type declared with exactly that name and no type parameters |
| A sum type with another name (`outcome`, `parse_result`) | no | The variants' names are not looked at. Mark the functions `@must_use` |
| A plain `enum`, `int`, `bool`, a pointer | no | An `int` status is not known to be a status. Mark the function `@must_use` |
| A pointer to a pointer to one of the above | no | That is a table of results, not a result |

**The function is marked `@must_use`.** See the next section. When both
hold, the message names the mark, because it can carry a reason.

The message has three shapes, each with its own code:

| Code | Message |
| --- | --- |
| W0520 | `result of 'f' is discarded; it returns wresult[int]* [unused-result]` |
| W0521 | `result of 'f' is discarded; 'f' is marked @must_use: <reason> [unused-result]` (the colon and reason only when the mark has one) |
| W0522 | `result of this call is discarded; it returns wresult[int]* [unused-result]` (a call through a function pointer has no name) |

The position is the first token of the statement. `--json` carries the
code, and the `_ := ...` advice in `help`. Types are printed the way the
source spells them (`wresult[config*]*`), not as their type-table names.
A generic function is named without its type arguments.

## `@must_use`

```w
@must_use
int open_log(char* path):
	...

@must_use("the lock is held only when this returns 1")
int task_mutex_try_lock(task_mutex* m):
	...
```

`@must_use` is an attribute, parsed with `@section` and `@weak` in
`grammar/object_attributes.w`. The optional argument is a string, shown
after the message.

| Where | Effect |
| --- | --- |
| A function definition | Marks the function |
| A prototype (`@must_use` then `int f(int x);`) | Marks the function. Put the mark on the first declaration: a call compiled before the mark is seen is not reported |
| An `extern` function | Marks the import |
| A generic function (`T first[T](T a, T b):`) | Marks every instance. It is the only attribute a generic function takes |
| A method (`int parser_done(parser* p)`) | Marks it for `p.done()` and for `parser_done(&p)` alike: a method is a function |
| A function in a `namespace` | Marks the qualified name |
| A function declared `void` | Error W0523: `'@must_use' on 'f', which returns no value` |
| A global | Error W0524: `'@must_use' on 'g', which is not a function` |
| An operator overload, a generator, a kernel | The existing error for a misplaced attribute (W0430): those declarations take no attributes |

The mark belongs to the function's name. A call through a function
pointer does not know which function it reaches, so it is reported only
for its return type.

`w symbols --json` adds a `must_use` member to a marked function's
record: `true`, or the reason string. Other records are unchanged, byte
for byte.

```json
{"name": "try_lock", "kind": "function", "type": "int", "file": "a.w", "line": 52, "column": 5, "arch": "x64", "must_use": "the lock is held on success"}
```

The seed rejects an attribute it does not know, so nothing in
`bin/wv2 deps w.w` may carry `@must_use` until `SEEDS` is bumped to a
release that has it, and the sha-pinned runtime sources of
`compiler/safe_runtime.w` need a re-pin when one is marked. "Marked
functions" below lists what is marked, and what waits for the bump.

A mark typed at a REPL prompt is not accepted: an entry takes no
attributes. Put the function in a file.

## Discarding on purpose

| Spelling | Reported | Notes |
| --- | --- | --- |
| `_ := f()` | no | The spelling to use. `_` is the one name `:=` may declare again in the same block, so a function can drop several results; before this unit the second `_ := ...` was error W0008 |
| `T _ = f()` | no | A typed declaration of `_`. It may repeat too, and the `shadow` rule does not report it |
| `_ = f()` | no | An ordinary assignment, so it needs a `_` of the right type declared earlier. Nothing is wrong with it, and nothing recommends it |
| `f()  # nolint` | no | `nolint` on the line silences this warning, and every lint rule there |

`_` is an ordinary local: each `_ := f()` takes a stack slot, as any
`:=` does. `unused-local` never reports a name that starts with `_`.

## Which statements discard a result

| Statement | Reported | Why |
| --- | --- | --- |
| `f(x)` | yes | |
| `p.next()`, `parser_next(&p)` | yes | Method sugar and the spelled-out call are the same call |
| `first_of[int](1, 2)`, `first_of(3, 4)` | yes | Explicit and inferred generic calls |
| `net.resolve(7)` | yes | A call through a namespace; the message shows the qualified name |
| `callback(6)` | yes, for the return type | A call through a function pointer |
| `(f(x))` | yes | Parentheses do not use a value |
| `if c: f(x)`, a loop body, a generic function's body | yes | A generic body is reported once, not once per instance |
| `x = f()`, `g(f())`, `return f()`, `if f():` | no | The value is used |
| `f().ok = 0`, `f().field`, `f()?` | no | The value is used by the access |
| `f() + 1`, `-f()`, `f() == 0`, `a && f()`, `c ? f() : g()` | no | The value is used by a larger expression. That expression is itself dropped, which is a different mistake and a different rule: the opt-in `unused-value` below reports the operator forms |
| `defer f()` | no | `defer` takes a call, so there is no place to write `_ :=` |
| A call of a built-in (`print`, `xs.push(v)`, `m.remove(k)`) | no | Built-ins are not functions with a declared return type |

### Under `--safe`

A function that returns an owner (`own T*`) and has it dropped is
already an error of the checker (`safe: checked pointers cannot escape
into raw or scalar values`), at the same statement. The warning stays
out: it does not report a call whose return type is an owner whenever
checking is on (`--safe`, or a source that uses the checked types), with
or without `@must_use`. `lint_unused_result_safe_fixture.w` pins that.

## How it decides

The compiler is single-pass with two front ends, and a rule that looked
at syntax would need writing twice. This one looks at the code instead.

- Both call emitters call `lint_note_call(name, symbol, return type)` at
  the end of every call sequence they emit: `finish_call`, the C
  variadic path and the inferred generic call in the streaming grammar,
  and the matching arms of `code_generator/expression_ast.w`. It records
  the code position. A method call's receiver cleanup extends it
  (`lint_note_call_tail`).
- After an expression statement's expression is emitted,
  `lint_unused_result_check` asks whether the statement's last byte is
  that call's last byte. An assignment stores after the call, an
  operator computes after it, a call used as an argument is followed by
  the outer call; a bare call is followed by nothing.
- The finding is reported at the end of the statement
  (`lint_unused_result_report`, from `statement()`'s tail), after the
  terminator is lexed, so that it lands at the same point of the output
  under either front end.

The two front ends are required to emit identical images, so they agree
on every statement without a second implementation, including a
statement the AST front end declines and hands to the streaming rules.
`lint_unused_result_test` compares their `--json` output byte for byte,
and runs `--ast-required` too.

One construct needed help. On most targets the last arm of `c ? f() :
g()` ends the statement's code; on wasm a block end follows it. Both
emitters therefore clear the note where the arms join
(`lint_note_join`), and the conditional is not reported anywhere. The
fixtures give the same findings on x86, x64, arm64, arm64_darwin, win64
and wasm.

The rule emits no code: the image of a program is byte-identical with
the compiler before the unit. It is not gated by `--lint`
(`lint_note_call` and `lint_unused_result_check` run in every compile);
what it costs is one position and one short name copied for each call
the compiler emits. A `check` of `w.w` takes the same time with it as
with the compiler before it (2.11 s and 2.10 s of user time, the mean
of five runs each).

## Tests

| Target | What it holds |
| --- | --- |
| `lint_unused_result_test` | `tests/lint_unused_result_fixture.w` with no `--lint` (every reported shape, message text, codes, positions, `help`); the AST, `--streaming`, `--ast-required` and `--lint` records compared with `cmp`; the x86, arm64 and wasm targets; `--strict` and its count of 21; `lint_unused_result_clean_fixture.w` (every shape that stays quiet); `lint_unused_result_sum_fixture.w` (`result[T, E]` and `option`); `lint_unused_result_safe_fixture.w` (`--safe` owners); `w symbols --json`; the four `must_use_*_error_fixture.w` files under both front ends; `lint_unused_result_closure_fixture.w`, whose finding is in the file it imports (reported by a plain `check`; `--lint-closure` adds the import's unused local); a REPL session under both front ends, a `bin/wsh` session, `bin/wsh file.w` and `bin/wdbg file.w` ("At a prompt"); `bin/unused_result_sweep`; the `unused-value` fixture |
| `warning_test` | `tests/unused_result_warning_fixture.w`: an ordinary `--strict` compile under each front end, with a finding in an imported file, a generic body with three instances and a function inlined at three call sites. The count in the `--strict` line (4) pins "once for each place"; `_ :=` and `# nolint` are in the file and not counted |
| `self_host_warning_test`, `repl_warning_test`, every `--strict` self-host stage | The compiler and the REPL have no finding |
| `diagnostics_test` | The examples of `docs/diagnostics/W0520.md` to `W0524.md` and `W0527.md` |

## Marked functions

### Wave 2: 21 functions

| File | Functions |
| --- | --- |
| `lib/task_chan.w` | `task_chan_try_send`, `task_chan_try_recv` |
| `lib/task_runtime.w` | `task_xchan_try_send`, `task_xchan_try_recv` |
| `lib/task_sync.w` | `task_mutex_try_lock`, `task_semaphore_try_acquire` |
| `lib/executor.w` | `executor_try_submit` |
| `lib/fs.w` | `fs_open`, `fs_openat` |
| `lib/file_ops.w` | `file_ops_open` |
| `lib/pty.w` | `pty_open` |
| `lib/dbus.w` | `dbus_open` |
| `lib/dlcall.w` | `dl_open` |
| `lib/cuda.w` | `gpu_try_set_device`, `gpu_try_alloc`, `gpu_try_device_alloc`, `gpu_try_memcpy_to`, `gpu_try_memcpy_from`, `gpu_try_sync` |
| `lib/inotify.w` | `inotify_event_parse` |
| `lib/vmm/qmp.w` | `box_qmp_open` |

### Wave 3: 109 more

All outside `bin/wv2 deps w.w` and outside the sha-pinned files. Each
mark carries a reason, shown in the message.

| Kind | File | Functions |
| --- | --- | --- |
| Sockets | `lib/net.w` | `socket_ipv4`, `socket_tcp_ipv4`, `socket_udp_ipv4`, `socket_unix_stream`, `socket_ipv6`, `socket_tcp_ipv6`, `socket_udp_ipv6`, `socket_bind_ipv4`, `socket_bind_ipv6`, `socket_bind_unix`, `socket_bind_unix_replacing_stale`, `socket_connect_ipv4`, `socket_connect_ipv6`, `socket_connect_unix`, `socket_connect_unix_path`, `net_connect_timeout`, `socket_listen`, `socket_listen_unix_path`, `socket_accept_connection`, `socket_accept_connection_from`, `socket_accept_connection_from_ipv6`, `socket_getsockname_ipv4`, `socket_getsockname_ipv6`, `socket_pair`, `socket_send`, `socket_send_to_ipv4`, `socket_send_to_ipv6`, `socket_recv`, `socket_recv_from_ipv4`, `socket_recv_from_ipv6` |
| | `lib/task_io.w` | `task_read`, `task_read_exact`, `task_write_all`, `task_accept`, `task_accept_from`, `task_connect_ipv4` |
| | `lib/unix_fds.w` | `unix_send_fds`, `unix_recv_fds` |
| | `lib/dbus.w` | `dbus_connect_unix`, `dbus_connect_address`, `dbus_send`, `dbus_call` |
| | `libs/standard/net/tls.w` | `tls_send_record`, `tls_parse_server_hello` |
| | `libs/standard/web/http_server.w` | `server_write_response` |
| Opens | `lib/fs_at_linux.w`, `lib/darwin/fs_at.w` | `fs_at_open_beneath`, `fs_at_open_regular` (each defined in both files) |
| | `lib/vmm/*.w`, `lib/wvm_client.w` | `box_session_open`, `box_snapshot_open`, `cell_fs_open`, `registry_open`, `workspace_open`, `wvm_client_open` |
| | `libs/standard/distributed/storage_io.w` | `storage_open`, `storage_seek`, `storage_read`, `storage_write` |
| Durable writes | `libs/standard/distributed/lsm.w` | `lsm_put`, `lsm_delete`, `lsm_sync`, `lsm_flush`, `lsm_compact` |
| | `libs/standard/distributed/wal.w`, `sstable.w` | `wal_sync`, `sstable_writer_finish` |
| | `lib/stat.w` | `file_chmod` |
| Jobs | `lib/executor.w` | `executor_submit`, `executor_post` |
| Constructors, where a dropped result is a leak | `lib/transport.w`, `lib/transport_tls.w` | `transport_new`, `transport_from_socket`, `transport_from_socket_owned_peer`, `transport_tcp_connect`, `transport_tcp_accept`, `transport_unix_connect`, `transport_unix_accept`, `transport_tls_connect`, `transport_tls_accept` |
| | nine files | `task_scheduler_new`, `task_chan_new`, `executor_new`, `frame_reader_new`, `fake_fs_new`, `event_sim_new`, `wclock_virtual_new`, `ag_tape_new`, `bitset_new` |
| Parsers that return an error flag | `libs/standard/net/dns.w` | `dns_parse_response`, `dns_parse_response_aaaa`, `dns_parse_ipv4_literal`, `dns_parse_ipv6_literal` |
| | `libs/standard/sql/values.w`, `libs/standard/orm/load.w` | `sql_parse_int`, `sql_parse_bool`, `sql_parse_datetime`, `sql_parse_date`, `orm_parse_int`, `orm_parse_bool` |
| | `libs/standard/web/http_client.w`, `grpc.w` | `http_parse_status_line`, `http_parse_content_length`, `http_parse_chunk_size`, `grpc_timeout_parse` |
| | seven more files | `datetime_parse_rfc3339`, `datetime_parse_http`, `x509_parse_time`, `ftp_parse_epsv_reply`, `ftp_parse_pasv_reply`, `ipv4_parse_range`, `ipv6_parse_range`, `tar_parse_number`, `ini_read_string`, `file_mode_parse_octal` |

### What the marks found

The importers of each batch were swept with `bin/unused_result_sweep`
before the marks were kept. A function with no row had no discarded
call.

| Function | File of the function | Discards | Bugs | What was done |
| --- | --- | --- | --- | --- |
| `tls_send_record` | `libs/standard/net/tls.w` | 1 | 1 | The reply to a peer's KeyUpdate was sent unchecked and the write keys were rotated whatever happened. A failed send now fails the connection and leaves the keys alone. Every other call of the function already tested it |
| `orm_parse_int` | `libs/standard/orm/load.w` | 4 | 4 | `libs/standard/orm/history/history.w` read history ids, user ids and primary keys with it and ignored a failed parse, so an unparsable key was planned as row 0. Each is now a failed load or a failed undo plan |
| `file_chmod` | `lib/stat.w` | 3 | 1 | `tools/wexec.w` (`wexec_bundle_write_file`) reported a restored file as written when its mode could not be set, so an output that should run might not. It now fails. The other two are test set-up steps, now asserted |
| `socket_listen` | `lib/net.w` | 1 | 1 | `tests/openssl_tls_interop.w` checked `bind` and `getsockname` and not the `listen` between them |
| `socket_pair` | `lib/net.w` | 1 | 1 | `examples/web/task_bench.w` asserted one `socket_pair` and not the next |
| `socket_getsockname_ipv4`, `socket_getsockname_ipv6` | `lib/net.w` | 4 | 1 | `examples/web/task_echo_server.w` reported a port read from an address that was never filled. Three tests did the same in their set-up; they now assert |
| `socket_send`, `socket_send_to_ipv4` | `lib/net.w` | 7 | 0 | Test code: four unasserted sends in `http_server_task_test.w` (now asserted) and three in forked test servers (now `exit(1)` on failure) |
| `dbus_call` | `lib/dbus.w` | 1 | 0 | A test's fake registry; now asserted |
| `task_read`, `task_read_exact`, `task_write_all` | `lib/task_io.w` | 5 | 0 | `examples/web/task_bench.w`'s ping-pong loop, on purpose: `_ :=` |
| `sql_parse_int`, `sql_parse_bool` | `libs/standard/sql/values.w` | 2 | 0 | `orm_ser_apply` parses text that validation already parsed: `_ :=` |
| `server_write_response` | `libs/standard/web/http_server.w` | 1 | 0 | `server_write_error` is best effort on a connection being dropped: `_ :=` |
| `lsm_flush` | `libs/standard/distributed/lsm.w` | 1 | 0 | A fault-injection test flushes into a fault on purpose: `_ :=` |
| `ini_read_string` | `libs/standard/formats/ini.w` | 1 | 0 | `ini_parse` keeps the status in the config for `ini_error`: `_ :=` |
| `fake_fs_inode_new` | `lib/fake_fs.w` | 1 | 0 | The mark was wrong and was withdrawn: the file system keeps the inode in its own table, so the result is not the only pointer |
| Total | | 33 | 9 | 13 more were unasserted steps in tests, 10 are `_ :=`, 1 mark withdrawn |

The whole tree was swept again after the marks and fixes (2026-12-23:
3,566 `.w` files, 3,282 roots with the compiler's closure as one, 662
of which do not compile on their own). It found one more discard,
which had arrived with another unit since the first sweep:
`tests/contract_test.w` called `broken_digits('x')` for its trap and
dropped the `wresult[int]*`; it is now `_ :=`. The tree has no finding
left outside the rule's own fixtures (29 findings in six files under
`tests/`).

### Considered and not marked

A mark is for a function whose result it is always a bug to ignore.
These are not that, or not yet. The counts are statement-position calls
found by text search, so they are estimates.

| Function | Calls that drop the result | Why it stays unmarked |
| --- | --- | --- |
| `socket_set_nonblocking`, `socket_set_recv_timeout`, `socket_set_send_timeout`, `socket_set_reuseaddr`, `socket_set_nosigpipe` (`lib/net.w`) | 49, 47, 28, 9, 7 | Options set on a socket the caller just made; the tree treats a failure as harmless |
| `task_spawn` (`lib/task.w`) | 99 | The scheduler owns the task; the handle is wanted only to join it |
| `storage_close` (`libs/standard/distributed/storage_io.w`), `transport_close` | 17, 4 | Closing on an error path |
| `ip_address_parse`, `uuid_parse` (`libs/standard/`) | 15, 14 | Tests and namespace constants parse literals that cannot fail |
| `wal_append`, `raft_tcp_send`, `ws_send_text`, `grpc_call_send`, `h2_fd_write_all` | 9, 2, 6, 3, 3 | All in tests that send and then assert on what arrives. Worth marking with those tests changed to assert the send |
| `jsonrpc_write_value`, `jsonrpc_write_notification` (`lib/json_rpc.w`) | 7, 3 | Replies to a peer that may be gone; the read loop finds out |
| `connection_context_write_all`, `ftp_read_reply`, `h2_send_rst`, `h2_write_frame` | 4, 4, 2, 1 | The status is kept in the connection (`c.error`) and the callers are `void` paths that give up on it |
| `shell_commands_*` (`lib/shell_commands.w`) | 3 to 7 each | An exit status, as a shell's; tests look at the output |
| `event_loop_add_timer`, `event_loop_add_watch` | 8, 3 | The loop owns the timer; the id is wanted only to cancel it |
| Functions that take an `io_result*` (`transport_write_all`, `storage_sync`, `storage_rename`, `fs_pwrite_all`, `wal_rewrite_commit`, ...) | | The status is also in the `io_result`, which is what some callers test |

### After the `SEEDS` bump

Nothing in `bin/wv2 deps w.w` can be marked until the pinned seed knows
the attribute, and a sha-pinned file needs its pin in
`compiler/safe_runtime.w` renewed in the same commit. When `SEEDS`
names a release with this unit, mark these, sweep
(`bin/unused_result_sweep --closure-root=w.w --files-from=...`), and
fix what turns up. The counts are the same text-search estimates.

| File | Seed graph | Pinned | Functions to mark | Drops today |
| --- | --- | --- | --- | --- |
| `lib/syscalls_linux_x86.w`, `lib/arm64/syscalls.w`, `lib/darwin/syscalls.w` | yes (the first) | yes | `open`, `fork`, `pipe`, `mmap`, `fsync`, `sys_socket` | 0 |
| `lib/thread.w` | no | yes | `mutex_try_lock`, `thread_spawn` | 0 |
| `lib/process.w` | yes | no | `process_spawn`, `process_run`, `process_run_bytes`, `process_make_pipe`, `process_try_wait`, `process_wait_timeout` | 0 |
| `lib/file.w` | yes | no | `file_read_text`, `file_read_lines`, `file_write_text_checked` | 0 |
| `lib/stream.w` | yes | no | `stream_open_read`, `stream_open_write`, `stream_reader`, `stream_writer`, `stream_read`, `stream_read_line` | 0 |
| `lib/lib.w` | yes | yes | `strclone`, `strjoin`, `itoa` (a dropped result is a leak) | 0 |
| `lib/memory.w` | yes | yes | `malloc`, `realloc` | 7, all in memory-debugging tests that allocate to provoke a report |
| `structures/string.w`, `structures/json.w`, `lib/path.w`, `lib/utf8.w` | yes | no | `string_new`, `json_parse`, `path_join`, `cstr` | 0 |
| `lib/float_text.w` | yes | no | `float_text_parse` | 1, in its test |

`lib/file.w` has no `file_open`: files are opened with the `open`
system call wrapper, which is the first row.

Not these, in the same files: `write` (130 drops), `unlink` (629),
`mkdir` (131), `file_write_text` (102), `dup2` (53), `process_wait`
(25), `process_kill` (21), `thread_join` (18), `getcwd` (17), `execve`
(16, and it returns only when it failed). Each would need its callers
read first.

## The sweep tool

Every compile is the ratchet now, for the files some build or test
compiles. `bin/unused_result_sweep` (`tools/unused_result_sweep.w`)
stays for the question a compile cannot answer: over the whole tree,
files no test compiles included, which calls drop a result. It is run
by hand, after marking functions.

```sh
git ls-files '*.w' > bin/files.txt
bin/unused_result_sweep --closure-root=w.w --files-from=bin/files.txt
```

It checks each file as a root with `check --json --quiet` and counts
each finding once, however many roots reach it. A library file that
does not compile on its own (a platform module, a fragment that relies
on its importer, a fixture that is meant to fail: 662 of the tree's
files) is covered up to its first error and through every program that
imports it. `--closure-root=w.w` checks the compiler once and skips the
other files of its import closure, which would each compile `w.w`
again.

The report is the total, the findings by top directory, the 20 most
frequent callees, one line for each finding, and the roots that did not
compile on their own. The exit status is 0 whatever it finds.

`--rule=<name>` counts another bracketed rule instead, and runs an
opt-in lint rule with `check --lint-closure` so that the imports are
covered too (`--rule=unused-value`, `--rule=unused-local`).
`--lint-closure` is kept for that: it is the only way to run a lint
rule over a file that does not compile on its own.

A whole-tree run is about an hour of one core. It has no build target:
`unused_result_sweep_check`, `unused_result_compiler_check` and
`tools/unused_result_baseline.txt` were removed with the promotion,
because the `--strict` self-host build now fails on a finding in the
compiler and any other compile prints it.

For a batch of marks there is a quicker way than the whole tree: sweep
the files that name the marked functions (`git grep -l`), then add the
importers of any that the report lists as not compiling on their own.

## A dropped larger expression: `unused-value`

```w
try_lock(m) == 0      # compared, and the answer dropped
total + n             # '+=' was meant
```

`unused-result` says nothing about these: the call's value was used, by
the operator. The statement as a whole still computes a value and
drops it. The opt-in lint rule `unused-value` (`check --lint`, code
W0527) reports it:

```
warning: the value of this expression is computed and dropped [unused-value]
  --> app.w:27:2
   = help: assign it, test it or delete the statement; '==' here is often a mistyped '='
```

| Statement | Reported | Why |
| --- | --- | --- |
| `a + b`, `a - 1`, `a * b`, `a / b`, `a % b` | yes | |
| `a << 2`, `a >> 1`, `a & b`, `a \| b`, `a ^ b` | yes | |
| `a < b`, `a >= b`, `a != b`, `f() == 0`, `f() + 1` | yes | |
| `(a + b)` | yes | Parentheses do not use a value |
| `if c: a == b`, a loop body | yes | |
| `x = a + b`, `x += 1`, `x++`, `xs.push(a + b)` | no | The value is stored or passed |
| `(a = b) + 1` | no | A statement that holds an assignment anywhere is left alone |
| `f()` | no | `unused-result`, when the result must not be ignored |
| `a && f()`, `a \|\| f()`, `c ? f() : g()` | no | An arm may be written for its effect |
| `(k in m)` | no | A membership test is a runtime call |
| `x`, `p.field`, `xs[0]`, `-f()`, `!f()` | no | No binary operator. Not covered |

It is decided the way `unused-result` is. Both operator emitters note
the code position after a binary operator's code (`lint_note_operator`:
the eight streaming rules from `multiplicative_expr` to
`bitwise_or_expr`, and `emit_expression_ast_node` for the same nodes).
An expression statement whose last bytes are an operator's computed a
value that nothing read. One more condition keeps it honest: the
statement must hold no assignment (`expression_is_assignment`, which
both front ends already set where they emit one), because a store into
a local that lives in a register need not emit a byte after the
operator.

It stays opt-in. It is a rule about a statement that is useless, not
about an error that is lost, and it is new.

`tests/lint_unused_value_fixture.w` holds 20 reported statements and
the quiet shapes; `lint_unused_result_test` requires the same records
from the AST, `--streaming` and `--ast-required` front ends, the same
count on x86, x64, arm64 and wasm, and silence without `--lint`.

### What the tree has

`bin/unused_result_sweep --rule=unused-value` over the 2,620 roots that
compile on their own, each with its imports (`check --lint-closure`),
found two statements, both in `tests/lint_unused_result_clean_fixture.w`
(`try_lock(&lock) + 1` and `try_lock(&lock) == 0`, written there to show
that `unused-result` leaves them alone). The compiler's own closure has
none. So the rule has no cleanup to wait for, and nothing in the tree
today is the mistyped `=` it is meant to catch; the files that do not
compile on their own were not checked as roots.

## Gaps

- A type named `result` cannot be declared in a program that uses the
  print runtime: `structures/prelude.w` has statements that start with
  `result[`, which read as a declaration once `result` names a type.
  `lint_unused_result_sum_fixture.w` imports nothing for that reason.
  Renaming those locals needs the file re-pinned in
  `compiler/safe_runtime.w`; it is not part of this unit.
- `unused-value` sees binary operators only: a dropped unary operator,
  a bare read and a membership test are not reported.
- `defer f()` drops `f`'s result with no way to say so.
- A mark seen after a call is compiled does not reach that call. Mark
  the prototype when there is one.
- Operator overloads take no attributes, so an overload cannot be
  marked. A REPL entry takes none either.
- No flag turns `unused-result` off for a whole compile. `# nolint` and
  `_ :=` work on one statement.
- An `int` status is reported only where the function is marked, and
  130 functions are. The seed-graph list above is the next batch.
