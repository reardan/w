# Must-break edits (`bin/wmutate`)

A test suite is evidence only if breaking the code breaks a test.
`bin/wmutate` (`tools/wmutate.w`, `tools/wmutate_lib.w`) breaks the code on
purpose, in a scratch copy of the tree, and says which breaks nothing
noticed. It is unit T3 of `docs/projects/rattle_gap_plan.md` and the
"operator-flip smoke run" that `docs/projects/line_coverage.md` used to list
as not started.

It has two modes with different jobs:

| Mode | What it edits | Who runs it | A survivor means |
|---|---|---|---|
| curated (`bin/wmutate`) | the hand-written list in `tests/mutate/variants.txt`: one edit per rule, each with the check that must notice | `./wbuild mutate_test`, part of `tests` | the build fails: a rule lost its test |
| automatic (`bin/wmutate auto`) | sampled covered lines, one operator flip each | by hand, and the nightly job | a line in a report to triage |

Nothing is ever written to the real tree. Each variant or mutant gets its own
scratch tree under `bin/wmutate_work/` (`--work DIR`): a directory of symlinks
to the real tree with an empty `bin/`, in which only the edited file and the
directories above it are real. Commands run there with no shell, with the
scratch tree as their working directory, and are killed with their whole
process group at their deadline.

## Curated variants

```sh
./wbuild mutate_test                 # the gate: every variant must be KILLED
./bin/wmutate --list                 # name, file, rule
./bin/wmutate --only safe-raw-pointer -v
./bin/wmutate -j 4                   # all of them
```

Output is one line per variant, in file order, then a summary:

```text
KILLED safe-use-after-move
SURVIVED toy-survives: all 1 checks still pass with the edit in toy.w
ERROR toy-drifted: the 'find:' text occurs 0 times in toy.w, expected exactly once: the code changed, update the variant
wmutate: 44 variants: 44 killed, 0 survived, 0 errors
```

- `KILLED`: a check failed on the edited tree. `-v` adds which one and how.
- `SURVIVED`: every check still passed. The rule the edit removed is not
  tested by the checks the variant names. Write the test, or point the
  variant at the test that already covers the rule. Do not delete the variant
  to get green; if no program can reach the rule, move the variant to
  `tests/mutate/open.txt` with the reason (below).
- `ERROR`: the variant could not be judged. The usual causes:
  - the `find:` text no longer occurs exactly once (the code moved or was
    rewritten): update the edit so it removes the same rule from the new
    code. A drifted variant is never skipped silently;
  - a check fails on the *unedited* tree ("on the unedited tree ... exited
    1, expected 0"): the check proves nothing, fix it first;
  - the edited compiler does not build, or a `setup:` step fails on the
    edited tree: the edit is wrong (a variant that *expects* the build to
    break says `build_failure: killed`);
  - a command ran into its deadline.

The exit status is 0 when every variant was killed, 1 when any survived or
errored, 2 for a usage problem.

### Adding a variant

Append to `tests/mutate/variants.txt`:

```text
variant safe-raw-pointer
rule: checked code may not dereference or index a raw pointer
file: compiler/safe.w
find: if (safe_validate && (safe_kind(base_type) == 0)): safe_error(id, c"safe: raw pointer access requires unsafe", -1)
replace: if (0): safe_error(id, c"safe: raw pointer access requires unsafe", -1)
build: compiler
setup: bin/wv2 tests/safe_mode_test.w -o bin/safe_mode_test
check: bin/safe_mode_test --filter test_safe_raw_pointer_access
```

1. Pick the smallest edit that removes exactly one rule: usually the
   condition of the `if` that reports it becomes `0`. `find:` must occur
   exactly once in the file; lengthen it until it does. For text with
   leading tabs or several lines, leave `find:`/`replace:` empty and write
   the lines below, each after a `|`.
2. Name the check: one step of the real suite that should notice. For a
   rule of the compiler that is a test binary with `--filter <function>` (the
   safe-mode tests compile their cases with `bin/wv2` relative to the working
   directory, so they drive the edited compiler) or a diagnostic fixture
   through `bin/wfixture` (add `tool: bin/wfixture`). For a library it is the
   library's own test compiled against the edited source. A whole build
   target is not a check: the list has to stay quick.
3. `build: compiler` for anything in the compiler's import graph: the tool
   then builds `bin/wv2` from the edited tree (`bin/wv2 x64 w.w`, about five
   seconds) before the commands run. Library variants leave it out and let
   `setup:` compile the test.
4. Run `./bin/wmutate --only <name> -v`. `KILLED by '<your check>'` is the
   goal. `SURVIVED` is a finding: the rule has no test. Add one (the three
   `test_safe_*` functions at the end of `tests/safe_mode_test.w` and
   `test_nesting_depth_limit_objects` in `structures/json_test.w` were added
   this way) and point the variant at it.

All keys are documented above `wm_parse_variants` in `tools/wmutate_lib.w`:
`rule`, `file`/`find`/`replace` (repeatable for an edit in several places),
`build`, `build_failure`, `tool`, `env`, `timeout`, `setup`, `check`, and the
outcome keys `expect_status`, `expect_fail`, `expect_signal`,
`expect_stdout`, `expect_stderr`, `reject_stdout`, `reject_stderr`, which
describe what "pass" means for the command above them. A check passes on the
real tree and must stop passing on the edit; checks with the same commands
share one run on an unedited scratch tree.

A check that names a numbered test (`--filter test_transfer_6`) depends on
the order of the cases in that test file. Inserting a case before it changes
which case the variant runs; the variant then usually reports `SURVIVED`, and
the fix is to renumber the filter.

### What the list covers

`./bin/wmutate --list` is the inventory. As of this writing: 25 variants in
`compiler/safe.w`, one per checker rule (moves, borrows, write through a
shared reference, returned references and their contracts, raw pointers,
initialization, optional presence, call-argument conflicts, global storage,
the `unsafe` boundary, guard order, the thread-transfer rules, atomic
orderings, the runtime and attested-module digests), and 19 elsewhere: the
index and range bounds checks (`grammar/postfix_expr.w`), the division traps
(`code_generator/x86.w`), W0460 (`compiler/test_registry.w`), the script
profile gate (`compiler/script_profile.w`), the argument-count check
(`grammar/ast_expression.w`), `lib/lock_level.w`, `lib/sha256.w`,
`lib/str.w`, `structures/json.w` and `lib/testing.w`.

### Open variants

`tests/mutate/open.txt` has the same format and is not run by the suite. It
holds edits to `compiler/safe.w` that survive the eight safe-mode test
programs it names, and the other 49 compile-style `tests/safe_*_test.w`
programs when checked once by hand, and for which no program that reaches
the rule was found:

| Variant | Rule removed | Why nothing notices |
|---|---|---|
| `safe-thread-raw-payload` | the final "has no audited thread-transfer contract" refusal of `safe_thread_reason` | every raw pointer, union, container or string payload tried is refused earlier by the checked type rules ("unsupported type or reference-bearing aggregate") |
| `safe-untracked-storage` | "access to global or untracked storage" in `safe_place` | globals are refused up front ("global storage is not supported"); no other untracked root was found |
| `safe-owner-returned-on-every-path` | the flow-graph check that a function returning an owner returns on every path | the type checker already refuses a body that can reach its end without returning a value |

Each is either a second line of defence or dead code. Deciding which, and
whether to delete the code or construct the program that reaches it, is a
design call for the checker's owner (A5/A7 of the Rust-gap plan), so they are
recorded instead of deleted. `bin/wmutate --variants tests/mutate/open.txt`
reproduces them; a variant that turns `KILLED` there has gained a test and
moves to `variants.txt`.

### Cost

`mutate_test` runs `bin/wmutate -j 4`. On four idle cores the 44 variants
take 43 to 59 s of wall time and about two minutes of CPU (127 s user +
system when measured with 42 variants), some 39 unedited baseline runs
among them: inside the three-minute budget. The same run takes about 325 s
when other jobs hold the machine's load average near 15, which is why a
command's default deadline is five minutes and the target's is thirty. A
compiler variant costs one compiler build (about 5 s) plus its filtered
test; keep new checks filtered.

## Automatic mode

```sh
./bin/wmutate auto --files lib/str.w --sample 60 --seed 1 --test lib/str_test.w
./bin/wmutate auto --build compiler --files compiler/safe.w --sample 60 \
    --test tests/safe_mode_test.w --test tests/safe_transfer_test.w
./bin/wmutate auto --files 'structures/*.w' --sample 40 --targets
./bin/wmutate sites --files lib/str.w      # every edit it could make
```

It builds the checks once on an unedited scratch tree with `--coverage`
(for `--build compiler`, the compiler itself is the instrumented binary),
turns the dumps into covered lines with `bin/wcoverage lines --format lcov`,
and picks `--sample` covered lines of the files that have at least one edit
site. The picks depend only on the seed, the files and the coverage, so a
run can be repeated. Each pick gets one edit from the operator table, its own
scratch tree, a rebuild, and the checks in order until one fails.

The operator table (`wm_line_sites` in `tools/wmutate_lib.w`) works on
tokens, never inside comments, strings or character literals:

| Operator (`--ops`) | Edit |
|---|---|
| `eq` | `==` ↔ `!=` |
| `rel` | `<` ↔ `<=`, `>` ↔ `>=` (not `<<`, `>>`, `->`) |
| `logic` | `&&` ↔ `\|\|` |
| `arith` | binary `+` ↔ `-` (not a sign) |
| `literal` | the integer literal `0` ↔ `1` |
| `return` | `return <expr>` → `return 0` in a function returning a scalar |
| `guard` | `if (<cond>): <statement>` → `if (0): <statement>` for a one-line guard with no `else` |

The checks are `--test FILE` (compile it against the edited tree and run
it), `--check 'COMMAND'`, `--target NAME` (every step of a build-manifest
target, with its expectations), or `--targets` (the `*_test` targets
`bin/wtest changed` selects for the files, at most `--max-targets`, default
12; the first `bin/wtest changed` after a build is slow). A check that fails
on the unedited tree stops the run with exit status 2. `--lcov FILE` supplies
covered lines from an existing report instead, and `--all-lines` drops
coverage and considers every line with an edit site.

The report goes to standard output and to `--report FILE`:

```text
wmutate auto report
files: lib/str.w
seed: 1, sample: 60, from: covered lines
checks:
  bin/wv2 lib/str_test.w -o bin/wmutate_test_0
  bin/wmutate_test_0
mutants: 60 (56 killed, 2 survived, 2 timed out, 0 did not build)

survivors: 2
SURVIVED lib/str.w:99 [literal]
  - int i = 0
  + int i = 1
...
other outcomes:
KILLED lib/str.w:11 [arith] char* result = ...  by bin/wmutate_test_0
TIMEOUT lib/str.w:224 [literal] i = i + 1  ->  i = i + 0  in bin/wmutate_test_0
```

`TIMEOUT` is an edit that made a check run past its deadline (ten times the
unedited run, at least 60 s; `--timeout MS`), which for a loop counter is the
expected way to be noticed. `NOBUILD` is an edit that no longer compiles.
Neither is a survivor. The exit status is 0 whatever survived: this mode is a
report and never fails a build.

### Reading a survivor

Each survivor is one of three things, and the triage says which:

- **Equivalent**: the edited code computes the same thing (`a > b` against
  `a >= b` in a `max`). Nothing to do; say so.
- **Untested behaviour**: the edit changes what the code does and no test
  observes it. Name the missing test; add it when it is small and clearly
  right, and consider a curated variant when the line is a rule.
- **Dead or redundant code**: the line cannot matter (a check already made
  earlier, a value always overwritten). Candidate for deletion.

## Nightly run

`bin/wmutate nightly` runs the automatic mode on one line of
`tests/mutate/nightly.txt` (`name: <auto options>`). The line is the day
number modulo the count, and the seed is the number of completed rounds, so
a scheduled job walks the list and every visit to a slice samples other
lines. `--list` numbers the slices, `--slice N` repeats a given night, `-j`
and `--report` pass through.

The scheduled workflow is not in the tree yet: it is proposed as
`.github/workflows/mutation.yml` (modelled on `fuzz.yml`: one slice a night,
the report in the step summary and as a 14-day artifact, survivors never
fail it). Until it is merged the same run is `./wbuild wmutate wcoverage &&
./bin/wmutate nightly -j 4 --report bin/wmutate_nightly/report.txt`.

## First triage

Three real runs, seed 1, 60 mutants each (December 2026). The reports are
not committed; rerun the commands to regenerate them.

### `structures/json.w` against `structures/json_test.w`

`bin/wmutate auto --files structures/json.w --sample 60 --seed 1 --test
structures/json_test.w`: 60 mutants, 58 killed, 2 survived, none timed out.

| Survivor | Edit | Verdict |
|---|---|---|
| `json.w:115` `[literal]` | `value.string_value = 0` → `1` in `json_new` | Equivalent. The field is read only for string values, and `json_string`, the one place that makes them, overwrites it. |
| `json.w:680` `[rel]` | `if ((e < -4) \|\| ...)` → `e <= -4` in `json_append_digits` | Untested behaviour: no test serialized a float at the plain/scientific boundary, so `0.0001` could have become `1e-4` unnoticed. Added `test_float_small_exponent_boundary` and the curated variant `json-small-exponent-boundary`. |

The curated pass over the same file had already found two more gaps, both
now tested and curated: an object nested past the depth limit was never
tried (only arrays were; `test_nesting_depth_limit_objects`,
`json-nesting-limit`), and neither was a pair of two low surrogates
(`test_unicode_escape_lone_surrogates`, `json-lone-low-surrogate`).

### `lib/str.w` against `lib/str_test.w`

`bin/wmutate auto --files lib/str.w --sample 60 --seed 1 --test
lib/str_test.w`: 60 mutants, 56 killed, 2 survived, 2 timed out (both
`i = i + 1` → `i = i + 0` on a loop counter).

| Survivor | Edit | Verdict |
|---|---|---|
| `str.w:99` `[literal]` | `int i = 0` → `1` in the counting pass of `replace` | Untested behaviour: a match at offset 0 was never replaced by something longer, so a result buffer sized without that match went unnoticed (the bytes written are right; the buffer is too small). Added `test_replace_match_at_start_grows`, which grows the result by a megabyte so the allocator's block check reports the overrun on free, and the curated variant `str-replace-counts-first-match`. |
| `str.w:259` `[literal]` | `while (s[i] != 0)` → `!= 1` in `str_strip_start` | Redundant condition, equivalent for every string without a `0x01` byte: at the terminator `str_strip_match` already answers no, so the loop leaves through its `return i`. No test added. |

### `compiler/safe.w` against the eight safe-mode test programs

`bin/wmutate auto --build compiler --files compiler/safe.w --sample 60
--seed 1` with `--test` for `safe_foreign_boundary_test`,
`safe_control_flow_test`, `safe_scoped_defer_test`, `safe_transfer_test`,
`safe_optional_test`, `safe_sync_test`, `safe_mode_test` and
`safe_lifetime_test`: 60 mutants, 31 killed, 29 survived, none timed out
(46 minutes at `-j 3` on a busy machine; a survivor pays for all eight
programs).

Those eight programs are not the whole safe-mode suite, so the 29 were run
again as curated variants against seventeen topical suites (the
`safe_*_test.w` programs for disjoint fields, generic hashes, keyed maps,
partial and nested moves, owned fields, the four iteration suites, aggregate
groups and lifetimes, reference fields, the three mixed-owner suites and
cursor iteration). That killed nine:

| Edit | Killed by |
|---|---|
| `safe.w:514` `ends_with(..., "/lib/safe_hash.w") == 0` → `== 1` | `safe_generic_hash_test` |
| `safe.w:1199` `kind > 3` → `kind >= 3` in `safe_owned_iteration_type` | `safe_mutable_iteration_test` |
| `safe.w:1342` `safe_add(..., -1, 0, ...)` → action `1` for a switch label | `safe_slice_iteration_test` |
| `safe.w:1501` `while (child >= 0)` → `>= 1` in `safe_path_within` | `safe_disjoint_field_test` |
| `safe.w:1559` `while (parent >= 0)` → `> 0` in `safe_set_overlap` | `safe_disjoint_field_test` |
| `safe.w:3144` `safe_kind(type) >= 2` → `> 2` for the iterator binding | `safe_keyed_map_test` |
| `safe.w:3175` `first_group = 0` → `1` for a borrowed-owner parameter | `safe_partial_move_test` |
| `safe.w:3205` `safe_parent_ref[i] = -1` → `-0` | `safe_owned_field_test` |
| `safe.w:3265` `... + component` → `- component` for the contract slot | `safe_aggregate_groups_test` |

These are tested behaviour that the sampled check set did not include: a
survivor of the `safe` slice is first a question about which suite owns the
line. The slice in `tests/mutate/nightly.txt` still runs the eight programs
measured here; adding the topical suites to it costs every survivor their
run time and is the next adjustment once a nightly has shown its duration.

Twenty edits survive all twenty-five programs:

| Survivor | Edit | Verdict |
|---|---|---|
| `safe.w:923` `[literal]` | `if ((count == 0) \|\| (count != safe_lifetime_count(field))): return 0` → `return 1` in `safe_mixed_owned_shape_walk` | **Untested behaviour.** The line runs but its refusal is never taken: no test declares a mixed-owner aggregate whose nested borrowed-owner field names no lifetime group, or a different number than the nested type has. Missing test: that shape is refused. |
| `safe.w:949` `[return]` | `if (safe_owner_mask_state[type] == 1): return -1` → `return 0` in `safe_owner_mask_at` | **Untested behaviour.** State 1 is "being computed": no test has a borrowed-owner type that reaches itself. Missing test: a self-containing borrowed owner is refused instead of getting an empty mask. |
| `safe.w:1490` `[guard]` | `if (*remaining <= 0): return` dropped in `safe_add_owned_paths` | **Untested bound.** The path budget is never exhausted inside one record's field loop. Missing test: an owned aggregate with more owned paths than the budget still checks (and stops enumerating). |
| `safe.w:1034` `[literal]` | `safe_type_check_at(id, type, 0, ...)` → depth `1` | **Untested bound**, equivalent below it: moves the nesting limit of `safe_type_check_at` by one. Missing test: a type nested exactly at the limit. |
| `safe.w:122` `[guard]` | `if (source >= safe_trusted_sources.length): return 0` dropped in `safe_trusted` | **Defensive, unreached.** The list is padded to the number of retained sources when trust is assigned; no test asks about a source retained later. Possibly dead. |
| `safe.w:489` `[logic]` | `record.kind \|\| record.pointer_level \|\| (fields.length != 10)` → `... && (...)` in `safe_keyed_map_key` | **Redundant in effect.** The next three lines (trusted source, path `/lib/safe_keyed_map.w`, name `WKeyedMap$`) already single out the type; the field count only matters if that module grows a second `WKeyedMap$` type. |
| `safe.w:2399` `[literal]` | `if (safe_carries_borrow(binding.return_type) == 0): return 0` → `return 1` in `safe_return_from` | **Redundant in effect.** Both callers ask inside a loop over the return type's lifetime groups, which is empty for a return type that carries no borrow. |
| `safe.w:3091` `[literal]` | `safe_replacing_groups = 0` → `1` in `safe_function_check` | **Dead store.** The value is read only while `safe_replacing_owner` is set, and the one place that sets the owner sets the groups first and restores both. |
| `safe.w:1458` `[literal]` | `safe_add(id, ..., -1, 0, -1, next)` → binding `-0` for a `while` guard | **Equivalent.** A flow node's binding is read only for the actions that name a local; action 0 does not. |
| `safe.w:828`, `safe.w:1099` `[literal]` | `safe_error(id, "...", -1)` → `-0` | **Equivalent for accept/reject.** The third argument is the related node of the diagnostic; the tests match message text. One fixture that pins `"related": []` for a safe-mode error in `check --json` would cover the convention. |
| `safe.w:513` `[literal]` | `record.source < 0` → `< 1` in `safe_hash_opaque` | **Equivalent in practice**: differs only if `lib/safe_hash.w` is source 0, the program's root file. |
| `safe.w:1127` `[rel]`, `safe.w:3007` `[rel]`, `safe.w:3113` `[rel]` | `scope < 0` → `<= 0`; `f.expression >= 0` → `> 0`; `block < 0` → `<= 0` | **Equivalent in practice**: each differs only for retained node 0, the root of the program, which is never a jump's parent, an initializer or a `defer`'s block. |
| `safe.w:3367` `[rel]` | `if (at < 0): at = ...root` → `<= 0` | **Equivalent in practice**: node 0 again, and it only chooses where "audited module differs from its attestation" is reported. |
| `safe.w:1259` `[literal]` | `if (iterator < 0): safe_error(...)` → `< 1` in `safe_iteration` | **Equivalent in practice**, by reading: synthetic iterators are numbered after the function's own locals, and a loop variable is one of those, so an iterator is never local 0. |
| `safe.w:653` `[literal]` | `if (type < 0): return "has no audited thread-transfer contract"` → `< 1` in `safe_thread_reason` | **Not determined.** Differs only for retained type 0; whether that type can be a thread payload was not established. |
| `safe.w:2012` `[literal]` | `int via = -1` → `-0` in the owned-aggregate initializer | **Not determined.** `via` keeps its initial value only for an owner field that carries a borrow, and is then passed to `safe_reserve_components` as the parent set; set 0 instead of no set changed no verdict in twenty-five programs. |
| `safe.w:2924` `[literal]` | `safe_eval(left, state, -1)` → `-0` for a cast operand | **Not determined.** The argument is the wanted type; type 0 instead of none changed nothing observed. |

Reading the list: twelve of the twenty are an edit at an index sentinel
(`-1` becoming `-0`, `< 0` becoming `< 1` or `<= 0`), which is equivalent
whenever index 0 cannot occur at that site. That is noise worth knowing
about before widening the sample, and a candidate for a rule in
`wm_line_sites`. Four are real gaps, all of the same kind: a refusal or a
bound whose line is executed but whose branch no test takes. None of the
four tests was added here: each needs a program built to reach a specific
corner of the checker, which is the checker owner's call (A5/A7 of the
Rust-gap plan), and they are listed in this table instead. Three are left
undetermined rather than guessed.

### The other nightly slices

Each remaining line of `tests/mutate/nightly.txt` was run once (seed 0) to
check that its tests pass unedited. Their survivors are not triaged; they
are the nightly job's first reports.

| Slice | Mutants | Killed | Survived | Timed out |
|---|---|---|---|---|
| `lib/sha256.w` / `tests/sha256_test.w` | 40 | 35 | 4 | 1 |
| `lib/path.w` / `lib/path_test.w` | 80 | 69 | 4 | 7 |
| `structures/hash_table.w` / `structures/hash_table_test.w` | 80 | 41 | 33 | 6 |
| `lib/format.w` / `lib/format_test.w` | 19 | 13 | 6 | 0 |
| `structures/bitset.w` / `structures/bitset_test.w` | 40 | 29 | 9 | 2 |

`structures/hash_table.w` stands out with 33 of 80, but the count needs a
reading before it means anything: many of those edits change the seeded
hash function or its seed, and a map works with any hash, so they are
equivalent as far as a correctness test can tell. `lib/format.w` has only
19 covered lines with an edit site, and its survivors are in the `printf`
wrappers, whose output the test does not capture.

## Tests of the tool

`./wbuild wmutate_test` runs both modes on the toy tree under
`tests/mutate/toy/` (the tool's `--root`): nine curated variants that must
come out as two `KILLED`, one `SURVIVED` and six different `ERROR`s (drifted
text, ambiguous text, a check that fails unedited, a deadline, an edit that
does not compile, an unexpected compiler build failure), the automatic mode
with coverage (uncovered lines are never edited, two runs with one seed give
byte-identical reports), without it, with a mutant that hangs, with a check
that fails unedited, the `sites` listing of `ops.w` (nothing inside comments
or strings, no `<<`, `->` or unary minus), and `nightly --list`.

## Limits

- One edit per mutant, one mutant per sampled line, x64 builds only.
- The operator table is deliberately small; `sites` shows what it would do
  to a file before a run is paid for.
- An edit that only changes how much memory is allocated or touched
  survives unless the overrun reaches the next block's header (the
  allocator then reports it on free) or crashes; small overruns hide in
  padding. Several of the untriaged survivors above are of this kind.
- `--targets` runs only single-test targets and none of the whole-tree gates
  (`verify*`, `parser_generator_w_test`, the `*_check` targets).
- Coverage comes from `--coverage` builds, so it is line coverage of the x64
  build; a line that only another target executes is never sampled.
