# Discarded results: the `unused-result` rule and `@must_use`

Unit K4 of [rattle_gap_plan.md](rattle_gap_plan.md). A function that can
fail says so in what it returns, and W lets a caller drop that value
without a word:

```w
parse_config(path)        # the error, if any, is gone
task_mutex_try_lock(m)    # the lock may or may not be held
```

`check --lint` now reports both lines. The rule is `unused-result`, one
of the opt-in lint rules of [lint.md](lint.md).

```
warning: result of 'parse_config' is discarded; it returns wresult[config*]* [unused-result]
  --> app.w:12:2
   |
12 | 	parse_config(path)
   | 	^
   = help: write '_ := parse_config(...)' to discard it on purpose
```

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
release that has it. The sha-pinned runtime sources of
`compiler/safe_runtime.w` are left alone for the same wave: marking
`mutex_try_lock` in `lib/thread.w` means re-pinning it.

The first set of marked functions, all outside the seed graph:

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

## Discarding on purpose

| Spelling | Reported | Notes |
| --- | --- | --- |
| `_ := f()` | no | The spelling to use. `_` is the one name `:=` may declare again in the same block, so a function can drop several results; before this unit the second `_ := ...` was error W0008 |
| `T _ = f()` | no | A typed declaration of `_`. It may repeat too, and the `shadow` rule does not report it |
| `_ = f()` | no | An ordinary assignment, so it needs a `_` of the right type declared earlier. Nothing is wrong with it, and nothing recommends it |
| `f()  # nolint` | no | `nolint` on the line silences every lint rule there |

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
| `f() + 1`, `-f()`, `f() == 0`, `a && f()`, `c ? f() : g()` | no | The value is used by a larger expression. That expression is itself dropped, which is a different mistake and a different rule (there is none yet) |
| `defer f()` | no | `defer` takes a call, so there is no place to write `_ :=` |
| A call of a built-in (`print`, `xs.push(v)`, `m.remove(k)`) | no | Built-ins are not functions with a declared return type |

### Under `--safe`

A function that returns an owner (`own T*`) and has it dropped is
already an error of the checker (`safe: checked pointers cannot escape
into raw or scalar values`), at the same statement. The lint rule stays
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

The rule emits no code, and none of this runs without `--lint`: the
image of a program is byte-identical with the compiler before the unit.

## Tests

| Target | What it holds |
| --- | --- |
| `lint_unused_result_test` | `tests/lint_unused_result_fixture.w` (every reported shape, message text, codes, positions, `help`), the AST, `--streaming` and `--ast-required` records compared with `cmp`, the x86, arm64 and wasm targets, `--strict`; `lint_unused_result_clean_fixture.w` (every shape that stays quiet); `lint_unused_result_sum_fixture.w` (`result[T, E]` and `option`); `lint_unused_result_safe_fixture.w` (`--safe` owners); `w symbols --json`; the four `must_use_*_error_fixture.w` files under both front ends; `--lint-closure` on `lint_unused_result_closure_fixture.w`, whose finding is in the file it imports; `bin/unused_result_sweep` (its report, a baseline that passes, one that fails, `--closure-root`, a root that does not compile, an unknown option) |
| `unused_result_compiler_check` | No finding in the compiler's import closure ("The ratchet" below) |
| `diagnostics_test` | The examples of `docs/diagnostics/W0520.md` to `W0524.md` |

## The sweep

### The tool

`bin/unused_result_sweep` (`tools/unused_result_sweep.w`) counts the
rule's findings over a set of files:

```sh
git ls-files '*.w' > bin/files.txt
bin/unused_result_sweep --closure-root=w.w --files-from=bin/files.txt \
	--baseline=tools/unused_result_baseline.txt
```

It checks each file as a root with `check --lint-closure --json
--quiet` and counts each finding once, however many roots reach it.
`--lint-closure` is `--lint` with the "named files only" limit lifted
for the semantic rules ([lint.md](lint.md), "Scope"). The sweep needs
it because 623 of the tree's files do not compile on their own
(platform modules, fragments that rely on their importer, fixtures that
are meant to fail); a plain `--lint` sweep reaches those only up to
their first error, and with `--lint-closure` each is also linted
through every program that imports it. `--closure-root=w.w` checks the
compiler once and skips the other 281 files of its import closure,
which would each compile `w.w` again.

The report is the total, the findings by top directory, the 20 most
frequent callees and one line per finding. With `--baseline` it exits 1
when a file has more findings than the baseline allows.

### What the tree had

Swept on 2026-12-23, with the 21 `@must_use` marks of this unit in
place: 3,494 `.w` files, 3,213 roots (the compiler's closure counts as
one), about an hour of one core.

| Directory | Findings |
| --- | --- |
| `tests/` | 5 |
| `libs/standard/` | 2 |
| `compiler/`, `grammar/`, `code_generator/`, `debugger/`, `lib/`, `structures/`, `graphics/`, `tools/`, `examples/`, `repl/`, `libs/extras/` | 0 |

| Callee | Findings | Why it is reported |
| --- | --- | --- |
| `file_ops_open` | 2 | `@must_use` |
| `deferred`, `deferred_twice`, `deferred_return`, `deferred_if`, `deferred_loop` | 1 each | return `wresult[int]*` |

Seven findings, six callees: there is no list of 20 to give. What was
done with them:

- `libs/standard/distributed/storage_io.w` (`storage_open`) and
  `sstable.w` (`sstable_open_report`) dropped the status of
  `file_ops_open` and tested the descriptor instead. Every adapter in
  the tree leaves the descriptor at -1 when it fails, so neither was
  wrong today, but both trusted an injected adapter to do so. They now
  test the status, as `storage_close` and `storage_seek` beside them
  already did.
- `tests/wllvm_propagate_fixture.w` calls five functions for what their
  `defer` blocks do and drops the results on purpose. Those calls are
  now `_ := deferred(a)` and so on.

After that the tree has no finding outside the rule's own fixtures
(25, in four files).

The number is small because the rule is narrow, not because nothing is
dropped. 95 functions in 29 files return `wresult[T]`; most of the
tree reports failure through an `int` status or a null pointer, and
the rule sees those only where a function is marked. The 21 marks are
a start. A discarded call of an unmarked status function is not
counted here, and nobody has counted them.

### The ratchet

| Target | In `tests` | What it checks |
| --- | --- | --- |
| `unused_result_compiler_check` | yes | `w.w` and the 281 files it imports: one compile, about 15 seconds |
| `unused_result_sweep_check` | no | every tracked `.w` file as a root, against `tools/unused_result_baseline.txt`: about an hour |

`tools/unused_result_baseline.txt` holds `<path> <count>` lines; a
file not listed is allowed no finding. Today it lists the rule's four
fixtures and nothing else.

The whole-tree target is not in `tests` because of what it costs: it
compiles 3,213 programs to learn what the compiler would say for free
once the rule is a warning. Run it before a release, and after marking
functions.

### Recommendation for promotion

1. Make the rule an always-on warning in one step, both halves
   (returned `wresult`/`result`/`option`, and `@must_use`). The tree is
   clean, so the `--strict` self-host build and
   `self_host_warning_test` stay green. The change is the gate in
   `lint_unused_result_check` and `lint_note_call` (`lint_mode`,
   `lint_file_active()`), plus `warning_test` fixtures. Keep the
   `[unused-result]` suffix and the three codes, so that `# nolint` and
   the `--json` consumers keep working.
2. That step does not need a new seed. The seed compiles the compiler
   without the rule; `bin/wv2` and later stages compile it with the
   rule. Two things in the compiler's import closure do wait for
   `SEEDS` to name a release that has this unit: an `@must_use` mark
   (the seed rejects the attribute), and a second `_ := ...` in one
   block (the seed reports W0008). A single `_ := f()` per block
   compiles with any seed.
3. Then mark functions, a library at a time, with the sweep run before
   each batch to see what it would report. The functions worth marking
   first are the ones whose result is the only sign of failure:
   `file_open` and its relatives in `lib/file.w` (in the compiler's
   closure, so after the seed bump), `mutex_try_lock` in `lib/thread.w`
   (sha256-pinned in `compiler/safe_runtime.w`, so with a re-pin), the
   socket and process calls. Expect the hit count to rise with every
   batch: that is the point of the batch.
4. Remove `unused_result_sweep_check` and the baseline once the rule
   is always on. Every compile is then the ratchet.

## Gaps

- A type named `result` cannot be declared in a program that uses the
  print runtime: `structures/prelude.w` has statements that start with
  `result[`, which read as a declaration once `result` names a type.
  `lint_unused_result_sum_fixture.w` imports nothing for that reason.
  Renaming those locals needs the file re-pinned in
  `compiler/safe_runtime.w`; it is not part of this unit.
- No rule reports an expression statement whose value is dropped after
  an operator used it (`try_lock(m) == 0` as a statement).
- `defer f()` drops `f`'s result with no way to say so.
- A mark seen after a call is compiled does not reach that call. Mark
  the prototype when there is one.
- Operator overloads take no attributes, so an overload cannot be marked.
