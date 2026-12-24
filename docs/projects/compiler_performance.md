# Compiler performance: where self-compile time actually goes

Status: measurement report, 2026-08-08. Companion to
`docs/projects/optimization.md`, which is about making the *emitted*
code faster; this one is about making the *compiler* faster.

**Update 2026-08-08: §6 is implemented — self-compile 14.7 s → 0.82 s,
a 19.2× speedup, and the quadratic is gone. See §8 for what landed and
what the profile looks like now.** The report below is left as written
so the before-picture and the reasoning stay legible; §8 is the after.
**§10 is the round after that**: `load_i`/`save_i`, the 35% §9 pointed
at, replaced with native-width loads and stores.

Every number below was taken on one machine, one checkout: a 4-core
Intel Xeon @ 2.80GHz, 16 GB RAM, x86_64 Linux container, seed `v0.1.0`
per `SEEDS`, at commit `60e2e14`. The compiler under test is `bin/wv3`
(the self-host fixpoint), targeting 32-bit x86 unless stated. Wall
times are the minimum of 5 runs after a warmup, taken with a
`fork`/`wait4` harness; instruction counts are callgrind (valgrind
3.22) `Ir`; addresses are resolved through the compiler's own DWARF
with `addr2line`.

## 0. Summary

One function, `sym_lookup` (`compiler/symbol_table.w:67`), is
**90.5% of all instructions executed during a `w.w` self-compile**.
It is a full linear scan of the symbol table, run on every symbol
reference, with no early exit. That makes compile time quadratic in
the number of declared symbols, which is why the compiler runs at
35,500 lines/s on a 3k-line program and 3,900 lines/s on itself.

The quadratic term is ~87% of the 14.7 s self-compile. Because
`./wbuild build` runs five self-compiles and `verify` three, this
single scan sets the pace of the entire developer loop, and it is the
long pole of the test suite as well (`check_roots_test`, 63 s, is four
`w check` runs over `w.w`).

Codegen is not the bottleneck: x86, x64 and arm64 self-compiles are
within 1.5% of each other, and `check` — which writes no output at all
— is within noise of a full compile. Memory is not a concern either
(8.9 MB peak RSS). The compiler is 100% CPU-bound; a small compile
issues 155 syscalls total.

## 1. Headline timings

| workload | time |
| --- | --- |
| `wv3 w.w -o out` (x86; 154 files, 57,406 lines) | 14.66 s |
| `wv3 x64 w.w -o out` | 14.72 s |
| `wv3 arm64 w.w -o out` | 14.85 s |
| `wv3 check --json w.w` (writes nothing) | 14.63 s |
| `wv3 symbols --json w.w` | 14.74 s |
| `wv3 deps w.w` (prints 154 paths) | 14.78 s |
| 2-line `int main(): return 0` | 83.7 ms |

Bootstrap stages, each a full self-compile: `wv2`→`wv3` 15.47 s,
`wv3`→`wv4` 14.67 s, `wv4`→`wv5` 14.72 s. `./wbuild build` from a
clean `bin/` is 100.5 s (101.8 s including the seed download);
`./wbuild verify` is 1.2 s only because `build` already produced the
three stages it compares.

That `check`, `symbols` and `deps` all cost the same as a full compile
is the first result worth pausing on: essentially none of the time is
parsing-to-machine-code or ELF/DWARF emission. In the 1000-function
profile below, `dwarf.w` is 0.07% and `code_emitter.w` 0.35%.

## 2. What scales, and what does not

Synthetic programs, varying one dimension at a time. The figure is
wall time; the ratio is the cost multiplier per doubling of `n` (2.0
would be linear, 4.0 quadratic), computed after subtracting the 84 ms
fixed floor from §4:

| n | `stmts` | `funcs` | `locals` | `globals` | `structs` |
| --- | --- | --- | --- | --- | --- |
| 250 | 96 ms | 101 ms | 108 ms | 91 ms | 95 ms |
| 500 | 111 | 120 | 134 | 100 | 109 |
| 1000 | 139 | 170 | 202 | 123 | 157 |
| 2000 | 192 | 315 | 401 | 193 | 320 |
| 4000 | 299 | 769 | 1028 | 420 | 925 |
| ratio at n=4000 | **1.99** | 2.97 | 2.98 | 3.07 | **3.57** |

`stmts` adds statements to one function without adding symbols, and it
is flatly linear (1.99 per doubling, across the whole range). Every
dimension that adds *names* — functions, locals, globals, struct types
— is superlinear and heading for 4.0. Code volume is not the problem;
symbol count is.

Cross-validated against real code: a least-squares fit of
`ms = a + b·L + c·L²` over the 172 test files whose import closure `L`
ranges from 2,992 to 21,862 lines gives

    ms = -28.2 + 2.579e-2·L + 3.887e-6·L²     (Pearson r = 0.871)

Extrapolating that fit — built entirely from small test files — to
`w.w`'s 57,406-line closure predicts **14,261 ms** against **14,700 ms**
measured, a 3.0% error over a 2.6× extrapolation in `L`. A linear fit
on the same data predicts 5,499 ms, low by 2.7×. At `L` = 57,406 the
quadratic term is 12.8 s of the 14.3 s. The two terms cross at
`L` ≈ 6,600 lines, and 30 of the 172 test closures are already past it.

## 3. The cause

`callgrind` on the `w.w` self-compile, 95,446,254,617 instructions:

| Ir | share | function |
| --- | --- | --- |
| 86,362,830,806 | **90.48%** | `sym_lookup` (`compiler/symbol_table.w:67`) |
| 2,363,018,245 | 2.48% | `load_i` (`code_generator/integer.w:56`) |
| 2,036,158,692 | 2.13% | `next_token` (`compiler/symbol_table.w:36`) |
| 540,018,864 | 0.57% | `strcmp` (`lib/lib.w:335`) |
| 509,065,677 | 0.53% | `symbol_data_size` (`compiler/symbol_table.w:32`) |
| 403,600,770 | 0.42% | `__w_list_addr` (`structures/w_list.w:124`) |
| 380,075,159 | 0.40% | `peek` (`compiler/tokenizer.w:548`) |
| 229,491,233 | 0.24% | `type_lookup` (`compiler/type_table.w:348`) |

The same profile on a 1000-function program puts `sym_lookup` at
61.94%. The share climbing from 62% to 90% as the input grows is the
quadratic, visible directly in the profile.

The mechanism is in the data structure. The symbol table is a stack of
variable-length records — name bytes, a NUL, then a fixed 142-byte
block — packed forward and truncated by assigning `table_pos` on scope
exit. Because the records are variable-length and forward-packed, there
is no way to walk the table backwards, and because an inner declaration
must shadow an outer one, `sym_lookup` has to return the *last* match.
So it scans from offset 0 to `table_pos` on every single lookup and
never breaks early, even on a hit:

```
	while (t <= table_pos - 1):
		...
		if (s[i] == table[t]):
			current_symbol = t     # found it, but keep scanning
		...
		t = next_token(t)
```

Instrumenting `sym_lookup` with counters (patch applied, measured,
reverted) gives the cost in records visited, and — by recording where
the winning match sat — what a backwards scan with an early exit would
have cost instead:

| workload | calls | records scanned | per call | backwards | per call | ratio |
| --- | --- | --- | --- | --- | --- | --- |
| 2-line program | 3,775 | 779,420 | 206 | 130,366 | 35 | 6.0× |
| 1000 functions | 5,777 | 2,430,064 | 421 | 957,868 | 166 | 2.5× |
| 4000 functions | 11,777 | 19,380,064 | 1,646 | 9,440,368 | 802 | 2.1× |
| `tests/vcs_pack_test.w` | 16,877 | 9,398,632 | 557 | 1,963,434 | 116 | 4.8× |
| `w.w` self-compile | 87,043 | **169,929,944** | **1,952** | 40,721,025 | 468 | **4.2×** |

87,043 lookups cost 170 million record visits. Only 4,336 of those
lookups (5.0%) are misses, so the scan is almost always walking past
the answer rather than failing to find one.

There is a second, independent cost riding on top. The loop's step is
`t = next_token(t)`, which calls `symbol_data_size()`, which returns
the constant 142 — two non-inlined calls per record visited. In the
1000-function profile `sym_lookup` was entered 5,777 times and
`next_token` 2,448,729 times.

## 4. The fixed 84 ms floor

Every W program auto-imports the container runtime, and the smallest
possible program pays for all of it: 9 modules, 2,987 lines,
**83.7 ms**, 3,775 symbol lookups and 779,420 record visits before a
line of user code is compiled. That floor is the minimum wall time of
any compile in the tree, and it is visible as the `min 84 ms` in §5.

Across a suite run it is not small: 356 test targets × 84 ms ≈ 30 s of
recompiling the identical prelude, and it recurs in each of the five
bootstrap stages. Note that removing it is architectural, not a tweak
— "single-pass, no AST, no IR" means there is no compiled-module
artifact to cache. Fixing §3 shrinks this floor too, since 779,420 of
its record visits are the same linear scan.

## 5. Test suite

`build.json` has 643 targets; the `tests` umbrella pulls 356 and
`tests_x64` 204.

- Full suite from a clean `bin/`, `-j 4 --keep-going`: **625 s**, 646
  targets executed.
- Re-run with a warm content-hash cache: 270 s.
- 7 failures, and they are exactly the seven tests `CLAUDE.md`
  documents as needing `libc6:i386` — `dynamic_test`, `c_import_test`,
  `c_import_errno_test`, `c_import_libc_test`, `float_abi_test`,
  `varargs_test`, `extern_data_test`. All fail with exit 127,
  "ELF interpreter /lib/ld-linux.so.2 does not exist". This container
  has no 32-bit loader; nothing here is a regression.

Compile cost across the 186 `tests/*_test.w` files (`check --json`,
one run each): total 48.4 s, mean 260 ms, median 183 ms, p90 438 ms,
p95 718 ms, p99 1,832 ms, min 84 ms, max 2,357 ms
(`wvc_sync_e2e_test.w`, a 21,862-line closure). Import closures run
10–56 files and 2,992–21,862 lines, median 4,949.

### Parallelism

The suite parallelizes poorly, but not because of the scheduler. On a
fixed 40-target subset: `-j 1` 131.3 s, `-j 2` 103.3 s, `-j 4` 88.5 s
— only 1.48× on 4 cores. A control run with the toolchain pre-warmed
reproduced it (132.2 s → 86.0 s).

The cause is one long pole. Timed individually, those 40 targets sum
to 103.2 s, of which **`check_roots_test` alone is 63.0 s (61%)** — it
runs `w check` over `w.w` and other roots four times, so it is §3's
quadratic, billed four times, in a single unsplittable target. No
amount of `-j` gets that subset below 63 s.

Raw parallelism on this machine is fine: four independent compiles
take 3.405 s sequentially and 0.890 s concurrently, a 3.83× speedup on
4 cores (96% efficiency), with 8 concurrent taking exactly twice the 4
concurrent time. The scheduling is not the problem; the target
granularity and the compile speed are.

## 6. What to do about it

In rough order of payoff per unit of risk. The first is a one-line
change; the last two are the real fix. All of `compiler/` is inside
`w.w`'s import closure, so any of this must compile under the pinned
seed — no new syntax (see the seed constraint in `CLAUDE.md`).

1. **Inline the record stride in the scan loop.** Replace
   `t = next_token(t)` with the addition it expands to, so the inner
   step stops making two function calls to obtain the constant 142.
   Worth ~2.7% of total instructions on its own, and it is local,
   mechanical, and semantics-preserving.

2. **Scan backwards with an early exit.** Keep a side array of record
   offsets, pushed in `sym_declare` and truncated wherever `table_pos`
   is already restored on scope exit (`grammar/statement.w`,
   `grammar/program.w`, and the seven other sites). Then walk it from
   the top and stop at the first hit — which is by construction the
   innermost declaration, so the shadowing semantics are preserved
   exactly. Measured at 4.2× fewer record visits on the self-compile.

3. **Index by name.** A hash map from name to a stack of offsets,
   popped with the scope, turns the lookup into expected O(1) and
   removes the scan rather than shortening it.

To size 2 and 3: the scan and its two helpers are 93.14% of
instructions at self-compile scale. *If* cost stays proportional to
records visited — a model, not a measurement, since neither fix is
implemented — the 4.2× reduction of option 2 puts the self-compile at
roughly 29% of its current instruction count, so ~3.4× faster, and
option 3's ceiling is ~14×, which real hashing costs will erode.
Either way the win multiplies straight through `verify` (3 stages) and
`build` (5), and takes `check_roots_test` down with it.

Two further items, smaller but real:

4. **`w deps` should not run the whole compiler.** It costs a full
   compile (14.8 s for `w.w`) because it *is* one — `deps_mode` just
   records each path as the compiler opens it
   (`compiler/compiler.w:83`). It only needs import lines, which is a
   tokenizer-level scan, linear in source size. This is what makes
   `bin/.wtest_deps_cache` "take several minutes" to populate, as
   `CLAUDE.md` warns.

5. **The type table is next.** `type_lookup` and friends are also
   linear scans (`compiler/type_table.w:347`, and eight more
   `type_lookup_*` variants), and they are only ~1% today because
   programs declare far fewer types than symbols. But `structs` is the
   steepest curve in §2 (3.57 per doubling), so this becomes the
   bottleneck once §3 is fixed. `type_lookup_pointer` also evaluates a
   `verbosity >= 1` test inside its scan loop.

## 7. Reproducing

The synthetic generators, the `fork`/`wait4` timing harness and the
`sym_lookup` instrumentation patch are not committed — they are ~120
lines of Python and a 20-line patch, all described precisely enough
above to rebuild. The profiles come from:

```sh
valgrind --tool=callgrind --callgrind-out-file=cg.out ./bin/wv3 --quiet w.w -o /tmp/o
callgrind_annotate cg.out
addr2line -f -e bin/wv3 <address>     # the compiler's own DWARF resolves it
```

Note the flag-order trap when scripting this: `w --quiet check f.w`
does not work. Selectors may precede a subcommand but option flags may
not, so `check` is taken as a filename and the run dies with
`no such file: 'check' in check:1`.

## 8. What shipped (2026-08-08)

Five commits, in the order they landed. Each was gated on `verify` and
measured with `bin/wbench`, which this work added.

| | self-compile | records visited |
| --- | --- | --- |
| before | 15,811 ms | 169,820,252 |
| stride hoisted out of the scan loop | 14,943 ms | unchanged |
| offset array + newest-first scan | 3,228 ms | 40,871,895 |
| name index | 1,060 ms | 82,901 |
| type table | **823 ms** | 82,922 |

**19.2× on the self-compile, and 2,048× fewer records visited.** The
quadratic is gone: 4× the symbols cost 9.3× the time before and 4.4×
now (net of the prelude floor).

Downstream, all measured on the same machine as §1:

| | before | after |
| --- | --- | --- |
| `./wbuild build` (5 self-compiles, cold) | 100.5 s | 36.7 s |
| `./wbuild tests -j 4` (cold) | 625 s | 151 s |
| `check_roots_test` (the §5 long pole) | 63.0 s | 5.3 s |
| `w deps w.w` | 14.8 s | 0.85 s |
| trivial 2-line program (the §4 floor) | 91 ms | 42 ms |

### How it works

The symbol table is still the same packed blob of variable-length
records — `t` offsets are stable handles threaded through backpatch
chains, GOT slots and debug bookkeeping, so the blob itself could not
move (`docs/projects/typed_containers.md:190-200` anticipated exactly
this constraint). What changed is that it now carries an index beside
it: an array of record offsets, a same-name chain, and a
`map[char*, int]` from name to newest live record.

The part worth remembering is that **scope exit needed no cooperation
from anything**. `table_pos` is only ever raised by `sym_declare`, and
all eleven other assignments restore a smaller saved value, so the index
can discard truncated records lazily on next use. Not one of the eleven
truncation sites in `grammar/` and `repl/` changed, and neither did any
of the direct table walkers.

Two hazards drove the design and are worth not re-discovering:

- `debugger/eval.w` retires a wdbg scratch binding by corrupting the
  first byte of its name *in place*, because the bindings cannot be
  popped (persistent definitions from the same entry live above them).
  A name-keyed index keeps resolving those names unless told not to, and
  popping such a record later would read a name that is now a lie and
  repair the wrong map entry. Hence `sym_index_unbind()` and the `-2`
  chain sentinel.
- That same path had a latent bug predating this work: after a REPL
  rollback the recorded offset can belong to an unrelated live symbol,
  and the old code corrupted it anyway. `sym_index_unbind()` now reports
  whether a live record really starts there, and the caller only writes
  the sentinel byte if so.

### Checking it

`verify` is the load-bearing gate — lookup results feed addresses, types
and backpatch chains straight into codegen, so byte-identical
wv3/wv4/wv5 means every lookup in a full self-compile resolved exactly
as before. It does not cover the REPL and debugger, so:

- `w --stats-selfcheck` computes every lookup both through the index and
  through a linear scan and aborts on disagreement. A self-compile under
  it is an exhaustive equivalence proof over all 87,255 lookups.
- The wdbg bind/unbind paths were diffed directly against a build from
  the previous commit — `p` at a stop, `repl` mode with a definition
  persisting above the bindings, and re-eval after both — byte-identical.

`w --stats` prints the counters. Records visited is deterministic for a
given input, so it is the figure to quote and the one a test can assert;
wall time is not.

## 9. Where the time goes now

Re-profiled after the above (callgrind, `w.w` self-compile). Total
instructions fell from 95,446,254,617 to **8,359,097,015** — 11.4×.
`sym_lookup` is no longer in the profile at all.

| share | function |
| --- | --- |
| 35.26% | `load_i` (`code_generator/integer.w:57`) |
| 7.59% | `strcmp` (`lib/lib.w:336`) |
| 6.68% | `__w_list_addr` (`structures/w_list.w:125`) |
| 5.08% | `peek` (`compiler/tokenizer.w:549`) |
| 4.09% | `getchar_checked` (`lib/lib.w:497`) |
| 3.39% | `type_lookup` (`compiler/type_table.w:349`) |

**`load_i` is the next thing to look at, and it is a big one.** It and
its counterpart `save_i` read and write integers a byte at a time in a
loop (`while (n > 0): result = (result << 8) + (p[n - 1] & 255)`), and
between them they are ~38% of the compiler. Every symbol-table field
access, every type-record slot, every code-emitter patch goes through
them. They are written that way to be byte-order- and width-portable
across five backends, so the fix is not free — either unrolling the
common widths, or exposing a native word load/store the codegen can emit
directly. Nothing here has attempted it; the 35% figure is the case for
looking. **Done — see §10**: the native-width route, −31.8% off the
whole self-compile.

Two things deliberately *not* done:

- **`w deps` was not rewritten as a tokenizer-level import scan**, which
  §6 item 4 proposed. It is expensive because it *is* a full compile, so
  the work above took it from 14.8 s to 0.85 s and the `bin/.wtest_deps_cache`
  pain it caused is gone. A standalone scanner would have to duplicate
  `__arch__` resolution, the upward directory search and its `argv[0]`
  fallback, two layers of import dedup, the compiler-internal root
  substitution rule, and the four *use-triggered* deferred runtime
  imports that the grammar decides — a second resolver that can silently
  diverge from the real one, for a benefit that has already evaporated.
- **`deps_dump`'s O(n²) dedupe was left alone.** The largest import
  closure in the tree is `w.w`'s own 154 paths, so it does ~12,000 short
  `strcmp`s — microseconds inside an 850 ms run. Changing it would be
  unmeasurable.

## 10. The integer accessors (2026-08-08)

§9 named `load_i` as the next thing to look at, at 35% of the profile.
This is what happened when it was looked at.

`code_generator/integer.w` serialized every integer a byte at a time:

```
int load_i(char* p, int n):
	int result = 0
	while (n > 0):
		result = (result << 8) + (p[n - 1] & 255)
		n = n - 1
	return result
```

Every symbol-table field, every type-record slot and every code-emitter
patch went through that loop and its `save_i` counterpart, so a 4-byte
field read cost a call plus four iterations of shift/mask/add. It is
now a single machine load:

```
int load_i(char* p, int n):
	if (n == __word_size__):
		return *cast(int*, p)
	if (n == 4):
		return *cast(uint32*, p)
	...
```

with the same treatment for the sized wrappers (`load_int32`,
`save_ptr`, and the rest), which now deref directly instead of
delegating down two more calls.

### Why this is allowed

The loops encoded three things, and only the first one was portability:

- **Byte order.** Every target is little-endian, so an n-byte field is
  by definition what a width-n machine load reads. The loop was not
  buying portability the language did not already have.
- **Extension.** The loop zero-extends (it builds the value up from
  zero), except `load_int32`, which explicitly sign-extended on a 64-bit
  host. The replacements match slot for slot: `int32*` where the loop
  sign-extended, `uint32*`/`uint16*`/`uint8*` where it did not.
- **Width.** A store must touch exactly n bytes and no neighbours —
  the symbol table packs 4-byte fields at offset 2 (see the record
  layout in `compiler/symbol_table.w`), so anything wider corrupts the
  next field. The sized pointer types store exactly their width.

Two widths keep the loop, and both matter on a 32-bit host: 3/5/6/7
have no machine type, and `save_int64` on a 32-bit host must sign-fill
the upper four bytes the way `v >> 8` did, which a 4-byte store would
not reproduce.

**Unaligned access is a hard requirement here, not an accident** — the
symbol table's fields start at offsets 2, 6, 10, ... x86, x64 and arm64
all take unaligned normal loads, and wasm treats the encoded alignment
as a hint rather than a constraint. `verify_wasm` is the interesting
gate for this: it self-compiles *under* the wasm engine, so a full
compile's worth of unaligned sized accesses runs there.

### Measured

Callgrind `Ir`, `bin/wv3 --strict w.w`, at commit `d50ccc0`, same
machine as §1. The two compilers differ only in `integer.w`.

| | before | after |
| --- | --- | --- |
| whole self-compile | 5,138,561,073 | **3,506,425,167** (−31.8%) |
| all of `integer.w` | 1,681,861,567 | 49,725,661 (−97.0%) |
| `load_i` | 1,396,499,377 | below threshold |
| `save_i` | 169,066,033 | 10,915,427 |
| `load_ptr` | 64,585,392 | 26,910,580 |

`bin/wbench`, best of 15:

| workload | before | after |
| --- | --- | --- |
| prelude | 19 ms | 18 ms |
| sym1000 | 36 ms | 27 ms |
| sym4000 | 86 ms | 70 ms |
| self | 404 ms | **294 ms** |

Symbol-lookup counters are unchanged in every workload, as they should
be — this touches no lookup logic.

(§9's absolute total, 8.36 G`Ir`, does not reproduce as the "before" of
this table; the pair above was taken as a matched before/after in one
sitting on one machine, which is the comparison that carries the claim.
The share it attributes to `load_i` does reproduce: 27.2% of the
before-total here, plus 3.3% for `save_i`.)

### Checking it

`verify`, `verify_x64` and `verify_wasm` all hold, which is the real
gate: every field these accessors read feeds addresses, types and
backpatch chains straight into codegen, so a byte-identical fixpoint
means every access in a full self-compile returned exactly what it used
to. `build_arm64`'s cross-compile step passes; its run step needs
`qemu-user-static`, absent on this box, so the arm64 fixpoint is
unverified here.

`tests/integer_accessor_test.w` is the unit-level guard: it keeps the
original byte loops as an oracle and checks all eight accessors against
them over 4,000 pseudo-random trials, at every width and at eight
offsets each, comparing whole 64-byte buffers so an over-wide store
fails as a neighbour mismatch rather than passing unnoticed.

### What is next

The accessors are no longer the top of the profile, but the *call* to
them is now most of what is left of them — `load_ptr` costs 26.9 M`Ir`
for a three-instruction body. Two follow-ups, in order of value:

1. **Index the record tables instead of calling an accessor.**
   `type_get_*` and friends spell a slot as
   `load_ptr(t + 218 * __word_size__)`. Written as
   `cast(int*, t)[218]` it is one scaled load with no call, and
   `type_table.w` has 169 such sites. Mechanical, and it also sidesteps
   the next item.
2. **Fold literal × literal.** `218 * __word_size__` is two constants
   and still emits a runtime `imul` (both operands materialized and
   pushed), because there is no constant folding — a general win beyond
   these tables, and squarely `optimization.md`'s v0 territory.

**Both done — see §11 and §12.** Item 1's proposed spelling turned out
not to parse, and a struct beat it anyway.

## 11. The record tables (2026-08-08)

§10's item 1, with one correction to its premise: **`cast(int*, t)[218]`
does not parse.** `cast` is handled in `grammar/unary_expression.w` and
returns without entering `postfix_expr`'s `[` suffix loop, so a cast
result takes no postfix suffix. Making it parse would be new syntax, and
`type_table.w` is compiled by the pinned seed, so it could not use it
until a `SEEDS` bump anyway.

A struct is the better answer regardless. Member access emits
`add_eax_int32(type_get_field_offset(...))` — one add against a constant
offset — where indexing would still emit a `mov` for the index and an
`imul` for the scale, and would therefore *depend on* §12 to become
optimal. Measured on this checkout, instructions to read one slot:

| form | caller | call | total |
| --- | --- | --- | --- |
| `load_ptr(t + 5*ws + 2*ws*i)` (was) | 24 | +6 | ~31 |
| `r.field_types[i]` | 22 | — | **22** |
| `load_ptr(t + 205*ws)` (was) | ~15 | +6 | ~21 |
| `r.kind` | 4 | — | **4** |

So the record is `struct type_rec` now, with **array fields for the two
runtime-strided regions** rather than a hand-indexed tail. The array
field wins including its bounds check (~9 of those 22 instructions), and
the bounds check is a correctness gain — a bad field index read garbage
before. An earlier draft of this work rejected array fields on a guessed
cost; the measurement said otherwise, which is the only reason the
numbers above are in this doc.

`type_alloc` uses `new` rather than `malloc`, because only `new`
initializes the array descriptors — and those descriptors point into the
record itself, which is also why a record must never be byte-copied or
stored in a `list[type_rec]`. `type_size()` is gone: the compiler
computes the size instead of a constant duplicating the declaration.

Two latent word-size bugs fell out of the sweep, both hand-computed
offsets that were correct only on a 32-bit host: `debugger/locals.w`
spelled the field-name slot `load_int(t + 16 + 8 * i)` (right at 4-byte
words, wrong at 8), and `type_table_test.w` read `num_fields` as
`load_int(t + 4)`. Both go through the accessors now.

### Measured

Callgrind `Ir`, `--quiet w.w`, matched input — both compilers given the
*same* source tree, which matters once a change alters the compiler's own
line count:

| | before | after |
| --- | --- | --- |
| whole self-compile | 3,524,504,479 | **3,440,550,863** (−2.38%) |
| `load_ptr` | 27,468,280 | 914,790 (−96.7%) |
| `type_get_alias_target` | 115,232,670 | 93,283,590 |
| `type_lookup_pointer` | 77,672,508 | 61,920,680 |
| `type_get_const_target` | 47,667,249 | 38,587,773 |
| `type_get_kind` | 24,188,010 | 18,910,626 |

The largest *increase* is `type_alloc`, 0 → 1.2 M, which is `new`
zeroing the record where `malloc` did not.

`bin/wbench` self, interleaved best-of-7 over three rounds: 309/307/305
ms before, 311/308/306 after — flat. The instructions removed were the
cheap ones (a call, a `ret`, an `imul` on constants), which is worth
stating plainly rather than quoting a wall-clock win that is not there.
A first non-interleaved pair read 299 → 316 ms and was pure noise.

## 12. Constant folding (2026-08-08)

§10's item 2. The mechanism is the one already shipped for
comparison-branch fusion (`optimization.md` §1.3): a note of
`(start, end, value)`, valid only while nothing has been emitted since
(`note_end == codepos`), consumed by rolling `codepos` back and
re-emitting.

`mov_eax_int` sets the note; `push_eax` carries it across a push;
`pop_ebx` arms a two-operand fold when the pushed constant and the
accumulator constant are adjacent; the ALU op consumes it.
`imul_eax_int32` and `add_eax_int32` fold their own immediate straight
into a current note, which is what collapses a constant array index and
its scale into a single `mov`.

**Only `mov_eax_int` sets the note, and that is the safety argument.**
The other producer of a `mov $imm32,%eax` is `be_addr_slot_emit`, whose
immediate is a backpatch slot rewritten later — and it emits its own
bytes without coming through here. Everything else is fail-closed: any
emission the fold did not expect advances `codepos` and the `==` check
stops matching. `be_imm_note_reset()` joins `be_cmp_note_reset()` at all
five sites where `codepos` moves backward.

A fold that overflows the compiler's own word is declined, because the
constant must come out the same whether this compiler is the 32-bit or
the 64-bit self-host or `verify` and `verify_x64` stop agreeing. `-1`
operands are declined rather than probed: the division check would have
to evaluate `INT_MIN / -1`, which traps on x86 rather than wrapping.

### Measured

**Matched input is not optional here.** Comparing each compiler against
its own tree charges this change for its own ~120 lines of new source and
reports roughly ten times its real cost (+0.26% instead of +0.045%) — the
extra source is more tokens, so `peek`, `strcmp` and `getchar_checked`
all rise about 0.25% while their machine code is byte-identical.

| | before | after |
| --- | --- | --- |
| compile cost (same `w.w`) | 3,440,698,982 | 3,442,231,944 (+0.045%) |
| `repl.w` emitted instructions | 436,927 | 436,001 (−0.21%) |
| `tools/wexec.w` emitted instructions | 163,494 | 162,837 (−0.40%) |
| `imul` with immediate in `bin/wv3` | 2,206 | 2,131 |

The compiler pays about a twentieth of a percent to take a fifth to two
fifths of a percent of the instructions out of everything it emits, once,
for every later run of that program.

Note the ordering interaction: §11 removed essentially every
`N * __word_size__` from the compiler's own source, so the `alu_imul`
fold no longer fires much on `w.w` itself. Most of what it now earns
comes from `imul_eax_int32` folding constant index scales — which is the
shape §11 introduced.

### Checking it

`verify`, `verify_x64` and `verify_wasm` hold for both sections.
`tests/const_fold_test.w` pins the fold behaviorally, in the shape of
`tests/comparison_branch_test.w`: every folded operator, `__word_size__`
operands, negative and `-1` operands, constant array and word-strided
pointer indices, products that overflow 32 bits (which must decline and
let the runtime instruction define the answer), and side-effect
preservation. **It passes identically under the pinned seed, which has
no folding at all** — an unfolded oracle for every assertion in it.

### What is next

- **`alu_add`/`alu_sub`/`alu_and`/`alu_or`/`alu_xor` are folded too**,
  but division and modulo are not: they pop their own operand rather
  than going through `pop_ebx`, so arming them needs a second protocol.
  Low value, non-zero risk.
- **The fold is x86-family only**, like `cmp_fuse`. arm64 and wasm
  materialize constants through variable-length or stateful sequences
  that a byte rollback would not undo cleanly. arm64 is the one worth
  revisiting: its constant materialization is up to four instructions.
- **The other word-strided tables are untouched** — `grammar/generic.w`
  (68 sites), `compiler/compiler.w` (24),
  `grammar/import_statement.w` (12), `structures/hash_table.w` (10),
  `code_generator/dwarf.w` (7). All are flat `char**` vectors rather
  than fixed-slot records, so they want a different treatment than §11's.
  `compiler/symbol_table.w` is deliberately excluded: its fields are
  4-byte packed at odd offsets, and word-scaled access would silently
  widen them on the 64-bit targets.
- **The 100-field cap** (`assert1(num_fields < max_fields)`) is still
  there, and still exists only because the field region is a fixed-size
  inline array — every type, including `int`, pays the whole record. A
  growable field vector would lift the cap and shrink the average
  record, but it changes allocation on a hot path and wants its own
  measurement.

## 13. Local-slot load fusion and the register shuttle (2026-09-25)

Same mechanism as §12 (an emission-time note valid only while
`note_end == codepos`), applied to the most common instruction pairs in
the compiler's own output (`code_generator/x86.w`, x86/x64 only):

- `lea eax,[esp+N]; mov eax,[eax]` — every local/argument read. The lea
  notes itself; each loader (`promote_eax` and the int8/int16/int32/
  uint8/uint16/uint32 extending forms, with their REX.W variants) folds
  a current lea into one `[esp+N]` load, disp8 when it fits.
  `mov_eax_esp_plus` also uses disp8 now.
- `add eax,0` is not emitted, and `add_eax_int32` folds a constant offset
  into a current lea (struct fields of a local).
- `push eax; <one simple instruction>; pop ebx` (a binary operator whose
  right operand is a constant or a folded local load) becomes
  `mov ebx,eax; <instruction>`, with the load's displacement reduced by
  one word because the push is gone.
- `push eax; mov eax,imm; mov ecx,eax; pop eax; shl/sar eax,cl` becomes
  `shl/sar eax,imm8` (`0xd1` for a count of 1). libs/asm's decoder and
  encoder learned the `0xc1` group-2 form for `asm_x64_test`'s
  encode-identity check.

Every rollback goes through `peep_rollback`, which drops every note that
ended past the new `codepos`. Notes are also cleared wherever a jump can
land (`be_ctrl_end`, `be_ctrl_loop`, `be_blob_end`, goto labels), at every
statement start (line table / wdbg breakpoints), and at each local's
debug record. The region-end reset also fixes two existing miscompiles:
before it, `(c ? 1 : 2) + 3` folded the `+ 3` into the else arm only
(`c` true gave 1), and `if (c ? a < b : a > b)` fused the else arm's
compare into the branch shared by both arms.

| `bin/wv3` (x86) | before | after |
| --- | --- | --- |
| instructions (objdump) | 447,144 | 398,412 (−10.9%) |
| file size | 1,821,404 | 1,596,164 (−12.4%) |
| self-compile cost, same `w.w` (callgrind) | 5,566,777,686 | 4,443,199,038 (−20.2%) |
| self-compile wall time (hyperfine -N) | 708 ms | 619 ms (1.14× faster) |

x64 (`bin/wv3_64`): 448,320 → 398,969 instructions, 2,160,072 →
1,918,488 bytes, 635 → 587 ms. Remaining sites in `bin/wv3`: 0 lea+load
pairs (was 30,267), 254 push/pop shuttles (was 13,850; the rest have a
multi-instruction right operand or read the pushed temporary), 0
`add eax,0` (was 573), 0 shift-by-`cl` of a constant (was 320).
`tests/local_load_fold_test.w` pins the behavior.

## 14. Where the memory goes (2026-12-22)

§0 called memory "not a concern (8.9 MB peak RSS)". That was August. By
December the self-compile peaked at 242 MB, 27 times more, while the
same source through the older streaming front end (`--streaming`) still
peaked at 23 MB. Nothing failed, because the benchmark gate compared
against a baseline that was refreshed with each change and did not
measure memory. `tools/wbench_budgets.txt` now holds absolute limits
(docs/testing.md, "Budgets"); this section says what the memory was.

### Method

`w --memory-profile[=<depth>[,<rows>]]` installs
`lib/malloc_profile.w` on the allocator's hooks (`malloc_hook_set`,
`lib/memory.w`) before the first file is read, and prints, when the
compile ends, what each allocation site held when the heap was at its
largest. A site is the chain of `<depth>` callers of `malloc` (default
4, at most 8), read off the frame-pointer chain and named from the
compiler's own symbol table and line table. Bytes are heap footprint:
the payload rounded up to 8 plus the allocator's two-word header.

The retained forest is a pooled allocator (`retained_arena_alloc`,
1 MB chunks), so its chunks alone would show as one site. The arena
reports each of its allocations to the profiler
(`malloc_profile_sub`), and the report adds a second table that splits
the arena by who filled it.

```sh
./wbuild build
bin/wv2 x64 --quiet --stats --memory-profile=8,100000 w.w -o /tmp/out 2> profile.txt
```

The run takes about 100 s (a per-site copy at each new peak, then the
symbol lookups of the report). The profile accounted for 260,847,744
of the 261,058,976 bytes of heap high-water mark `--stats` printed for
the same run (99.9%): the rest was allocated before the profile
started. `tests/malloc_profile_test.w` pins the accounting on a
program with known allocations, and `compiler_cli_test` runs the flag.

### What the 242 MB is

Peak live heap of `bin/wv2 x64 w.w` (114,483 lines, 281 files), by
what it holds. The first two columns are the profile's own figures;
sites are grouped by the first caller outside the allocator and the
container runtime.

| Bytes at peak | Share | Cumulative | What | Where it is allocated |
| --- | --- | --- | --- | --- |
| 166,730,128 | 63.9% | 63.9% | The retained forest's arena (161 chunks of 1 MB), split below | `retained_arena_alloc`, `compiler/retained_ast.w` |
| 34,673,376 | 13.3% | 77.2% | Semantic snapshot records of types: 52,037 `retained_type` records with three lists each (fields, parameters, constants), and the field records | `retained_type_note`, `grammar/retained_ast.w:82`, `:113` to `:115`, `:136` |
| 15,154,728 | 5.8% | 83.0% | Semantic snapshot records of bindings (29,403 `retained_binding` records, two lists each) | `retained_binding_note`, `grammar/retained_ast.w:258`, `:260`, `:304` |
| 8,388,624 | 3.2% | 86.2% | Node ID table: one word per node, 540,516 nodes, doubled to 1,048,576 entries | `retained_node_push`, `compiler/retained_ast.w:313` |
| 7,844,048 | 3.0% | 89.2% | A copy of every source file read, and its line starts | `retained_source_reserve`, `retained_source_window`, `compiler/retained_ast.w` |
| 7,439,512 | 2.9% | 92.1% | DWARF line, block and local tables | `code_generator/dwarf.w`, `dwarf_info.w` |
| 5,802,344 | 2.2% | 94.3% | Expression arena slabs (the temporary trees expressions are parsed into) | `expression_ast_allocate`, `compiler/expression_ast.w:218` |
| 4,197,552 | 1.6% | 95.9% | Code buffer | `resize_code`, `code_generator/code_emitter.w:143` |
| 4,095,272 | 1.6% | 97.5% | Symbol table and its name index | `sym_declare`, `compiler/symbol_table.w` |
| 4,522,160 | 1.7% | 99.2% | Everything else (about 3,500 sites, none above 1.8 MB) | |

The arena, 166,630,384 bytes handed out, by who filled it:

| Bytes | Share of the arena | Count | What | Where |
| --- | --- | --- | --- | --- |
| 56,224,960 | 33.7% | 77,745 groups | Expression operand columns: 22 words for each of 318,040 operands (176 bytes an operand on x64) | `retained_expression_note`, `grammar/retained_ast.w:372` |
| 41,115,352 | 24.7% | 223,453 | Node records, 184 bytes each: every statement, local, declaration, function and expression group | `retained_record_new`, `compiler/retained_ast.w:527` |
| 33,158,216 | 19.9% | 159,936 | Statement parse records, 207 bytes each: the statement as parsed, kept for its retained walk | `retained_parse_record`, `compiler/statement_ast.w:77` |
| 24,740,720 | 14.8% | 75,214 groups | Semantic columns: 10 more words per operand | `retained_expression_semantics`, `grammar/retained_ast.w:391` |
| 9,329,400 | 5.6% | 77,745 | Expression group headers, 120 bytes each | `retained_expression_note`, `grammar/retained_ast.w:347` |
| 2,061,736 | 1.2% | | Copied literal text, token locations, initializers | `retained_text_copy` and others |

Three things follow.

- **The forest is never released.** Every function's tree stays until
  the process exits: 541 K nodes at about 300 bytes each. A function's
  tree is read once, when it is lowered, a statement at a time. After
  that only two things read it: a retaining session (`w tree`, the
  REPL, the debugger and the other in-process users of the forest), and
  the ownership checker (`compiler/safe.w`, `safe_check_finish`), which
  walks the whole forest at the end of a compile that used `--safe` or
  a checked pointer.
- **A third of the memory is for a check that does not run.**
  `link_impl` turns `retained_semantic_mode` on for every compile after
  the runtime prelude ("a later imported signature may introduce checked
  pointers into an earlier body"), so every compile builds the semantic
  columns (24.7 MB), the type records (34.7 MB) and the binding records
  (15.2 MB) the checker would read. The compiler's own sources use no
  checked pointers, so `safe_check_finish` returns on its first line.
  There are 52,037 type records for a type table that allocated 5,254
  entries: a record is rebuilt whenever its cached copy no longer
  matches, and each new record allocates three lists, most of them
  empty.
- **What is left is small.** Without the forest and the semantic
  records, the compile needs the source copies, the DWARF tables, the
  expression slabs, the code and the symbol table: about 30 MB, close to
  the streaming front end's 23 MB.

So unit D2 of docs/projects/rust_gap_plan.md is a release of each
function's tree once it is lowered, in compiles where neither reader
can run, and not building the semantic records there.

## 15. What the tree front end costs in time (2026-12-22)

The same source compiles through two front ends: the default one, which
parses each expression and statement into a tree, retains it and lowers
from the retained forest, and `--streaming`, the older one that emits
while it parses. Both produce the same image, so the difference between
their profiles is the cost of the trees. Measured with callgrind on
`bin/wv2 x64 --quiet w.w` (114,481 lines), `bin/wv2` being the stage the
pinned seed builds:

| Mode | Instructions | CPU time |
| --- | --- | --- |
| Default | 20,279,952,534 | 2.55 to 2.63 s |
| `check` (no output file) | 19,094,617,762 | 2.34 to 2.48 s |
| `-O0` | 17,844,000,486 | 2.27 to 2.29 s |
| `--streaming` | 13,105,877,490 | 1.44 s |

The default costs 7,174,075,044 instructions more than streaming, 55%.

### Method

```sh
valgrind --tool=callgrind --callgrind-out-file=cg.default   bin/wv2 x64 --quiet w.w -o /tmp/a
valgrind --tool=callgrind --callgrind-out-file=cg.streaming bin/wv2 x64 --quiet --streaming w.w -o /tmp/b
callgrind_annotate --threshold=100 --inclusive=yes cg.default     # and cg.streaming
nm -n bin/wv2                                                     # names for the addresses
```

callgrind does not read the compiler's symbol table, so its function
column is an address; `nm -n` gives the function that contains it. The
table subtracts each function's inclusive cost under `--streaming` from
its cost under the default. Inclusive costs are exact for the functions
listed, none of which is recursive.

### Where the extra 7.2 G goes

| Function | Extra instructions (inclusive) | Share of the extra | What it does | Fix or reason |
| --- | --- | --- | --- | --- |
| `retained_expression_semantics` | 1,361,886,308 | 19.0% | Builds ten semantic columns for every operand of every expression: four `retained_type_note` calls, a binding note and up to three interned strings each | Fix, in D2: these records are read only by the ownership checker and by tree queries. A compile where neither can run does not build them |
| `ast_expression_replay_recorded` | 1,119,382,423 | 15.6% | After an expression has parsed into its tree, replays its tokens through the streaming lexer's actions for identifier diagnostics and literal decoding. 528 M of it is `sym_lookup`, 145,304 calls at 3,600 instructions each | Partly fixed here: a lookup hashed its name twice (below). The replay itself goes when the streaming grammar is retired (D5): it exists so both front ends report the same diagnostics |
| `retained_function_parameters`, `retained_function_prototype_parameters` | 869,142,162 | 12.1% | Semantic binding records for each function's parameters | Fix, in D2, as the first row |
| `retained_local_note` | 506,047,473 | 7.1% | A node and a semantic binding record for every local | Fix, in D2: the binding record is not built |
| `ast_expression_boundary` (352 M of it `ast_expression_root_end`) | 448,810,400 | 6.3% | Scans the bytes of each expression to find where it ends before it is parsed | Reason: the tree parser needs the extent to snapshot the lexer and bound its arena. It goes with the streaming grammar, when the tree parser no longer has to hand a failed root back |
| `retained_expression_note`, less its semantics | 432,162,897 | 6.0% | Copies each expression's 22 node columns from the temporary arena into the retained arena | Reason: the retained copy is what emission reads. D2 releases it per function, which bounds the memory but not this copy |
| `retained_walk_phase`, `retained_emit_point_current`, `retained_emit_point_save` | 480,112,551 | 6.7% | Bookkeeping of the retained statement walk: where emission stands in the source for each walked statement | Reason: needed by retained emission. 74 M of it is `strcmp` on file names in `retained_emit_point_current`, a candidate for an interned comparison |
| `malloc` | 438,676,786 | 6.1% | 420,559 more `__w_alloc` calls, mostly the three lists of each retained type record and the two of each binding record | Fix, in D2, with the semantic records |
| `retained_emit_semantic_check` | 226,668,199 | 3.2% | Compares each expression group's columns against its semantic copy before emitting | Fix, in D2 |
| `retained_declaration_note` | 225,934,846 | 3.1% | A node and a semantic binding for every top-level declaration | Fix, in D2, for the binding |
| `retained_source_window` | 186,718,978 | 2.6% | Copies every source byte read and records line starts | Reason: retained re-parses (generics, rotated loops) read this copy instead of reopening the file |

The rows marked D2, leaving out `malloc` (their inclusive costs already
count it), sum to 3,189,678,988 instructions, 44.5% of the extra: close
to half of what the tree front end costs over streaming is building
records for a check that does not run in that compile.

### Fixes that are not specific to the tree front end

The same profiles showed three costs both front ends pay. Each is fixed
in the commit that added this section; `verify` and `verify_x64` hold
(the images are byte-identical fixpoints).

| Change | Before | Why it was slow |
| --- | --- | --- |
| `sym_probe_exact`, `sym_lookup_quiet` and `sym_record_live` read the name index with one `get` instead of `in` followed by an index | 1,381,123 key hashes at 946 instructions each (SipHash on the seed's code generator), 6.4% of the compile | Every lookup hashed its name twice |
| `type_canonical` walks the alias chain itself instead of calling `type_get_alias_target` per hop | 11.6 million calls, 1.48 G between the two functions | Nearly every call ends on its first record, so the call and its repeated `type_real` were the cost |
| `ivopt` classifies each interned name as a keyword once | 4,775,763 `iv_keyword_kind` calls, 242 M of `strcmp` | A token's kind was found by comparing its text against 44 keywords on every query |

| Mode | Before | After | Change |
| --- | --- | --- | --- |
| Default | 20,279,952,534 | 18,924,463,518 | -6.7% |
| `--streaming` | 13,105,877,490 | 12,134,747,010 | -7.4% |

Two more were found and left:

- **The build ID is 1.19 G, 5.8% of a default compile and 9% of a
  streaming one.** `elf_fill_build_id` hashes the 4 MB image with SHA-256
  (63,619 blocks at 18,600 instructions a block; `rotr` is a call per
  rotation on the seed's code generator). A faster hash would change
  every binary's build ID; a faster `lib/sha256.w` would not. Neither is
  done here. `check` should not hash at all (D4).
- **`rs_scan_body` is 1.8 G in both modes**, the register allocator's
  pre-scan of each function body. It is the largest single item left
  and has not been looked at.

## 16. Releasing the trees (2026-12-22)

§14 found the retained forest and the ownership checker's semantic
records holding 83% of the self-compile's 261 MB, for readers that do
not run in an ordinary compile. Unit D2 of
docs/projects/rust_gap_plan.md removes both from that compile.

### What a plain compile does now

- **A function body's nodes are released when the body is lowered.**
  `ast_function_body` (`grammar/ast_function.w`) captures the forest's
  high-water mark after it opens the function node
  (`retained_body_begin`, `code_generator/retained_emit.w`) and retracts
  to it after the node is closed (`retained_body_end`), with the same
  `retained_rollback` a failed REPL entry uses. The function node
  itself stays, so the declaration that adopts it still finds it. The
  arena's chunks and the node ID table are reused by the next function:
  the forest holds 21,087 nodes at most (the largest body plus the
  17,169 top-level nodes) where it held 543,827.
- **No semantic records are built.** `link_impl` leaves
  `retained_semantic_mode` off for the application sources too.
- A body is kept when it cannot be retracted safely: a nested body
  (a generic instance or a lambda compiled inside another function is
  released with the outermost one), a body during which a source was
  opened (an on-demand runtime import: its nodes lie inside the range),
  and a body with a statement walk that has not run. The script-mode
  `main` and `kernel` bodies are not released at all.

`--stats` prints `Released function bodies: N peak AST nodes: M` under
the retained-node counts when the compile released. Its `Immediate
statements:` line counts statement nodes, so under `--stats` each
released body's statements are counted just before the release
(`retained_released_statements`); a compile without `--stats` skips the
count.

### Who still needs the trees

The consumers of the forest after lowering, and what each one gets:

| Reader | What it needs | What happens |
| --- | --- | --- |
| `--safe` | Every application body and its semantic records, at the end of the compile (`safe_check_finish`) | The flag sets `retained_semantic_mode` before the first file; the compile keeps everything, as before |
| The ownership checker without `--safe` | The same, as soon as the program uses a checked pointer type, a scoped `defer:`, a `fn[...]` contract or a `where` clause, which can be in the last import | See "The restart" below |
| `w tree` (`compiler/retained_query.w`), `tools/wllvm.w` | The whole forest | They set `retained_query_mode`; kept |
| `--ast-retain` | An explicit request | Kept |
| `check --all-errors` | Recovery rolls the forest back to a checkpoint and continues | Kept |
| The REPL, `wdbg`, `bin/wdbg`, the embedding API (`repl/embed.w`) | Their own retaining sessions | They do not go through `compiler_main`'s compile path, which is the only place that turns the release on; kept |
| `check`, `deps`, `symbols`, `defhash` | Diagnostics, the import list, the symbol and type tables: none of them reads the forest | Released |
| The inliner, generic instantiation, rotated loops, deferred statements | Source text: the retained copy of each file's bytes, not nodes | Unaffected; the source copies are not released |
| `--keep-trees` | The pre-D2 behaviour, for comparing | Kept |

### The restart

The ownership checker is the one reader that cannot be known in
advance. `type_safe_note` (`compiler/type_table.w`) is called at every
construct that selects it; while bodies are being released it calls
`keep_trees_required` (`compiler/compiler.w`), which runs the compiler
again (`execve` of `/proc/self/exe` with the same arguments and an
internal first argument). The second run keeps everything and sends its
stdout and stderr to `/dev/null` until it is back at the same
construct, so each diagnostic prints once and the image is the one a
`--keep-trees` compile writes. Such a program pays for its prefix twice
and holds its whole forest, as every program did before.

Three limits follow from that mechanism:

- **Linux and Android hosts only.** Without `/proc/self/exe` (macOS,
  Windows and wasm hosts) the compile keeps its trees. Next step for
  macOS: the path from `lib/__arch__/arm64_darwin/self_exe.w`, tested
  on a Mac.
- **A source that is not a regular file** (`/dev/stdin`, a pipe) can
  only be read once. As the first application source it makes the
  compile keep its trees from the start. Opened later, the compile
  restarts right there, before reading it.
- **Embedders never restart.** `link_impl` releases only when
  `compiler_main` recorded the process's arguments.

`tests/keep_trees_test.w` pins this from outside: same image and same
diagnostics with and without `--keep-trees`, a warning before the first
checked construct printed once, the checker's rejection still reported,
and both pipe cases.

### Result

`bin/wv2 x64 --quiet w.w` (115,204 lines, 282 files), `bin/wv2` being
the stage the pinned seed builds. Instructions are callgrind's; the
"before" column is §15's table, measured before that section's fixes.

| Mode | Instructions before | After D2 | Change |
| --- | --- | --- | --- |
| Default | 20,279,952,534 | 16,061,916,905 | -20.8% |
| `check` | 19,094,617,762 | 14,868,932,983 | -22.1% |
| `-O0` | 17,844,000,486 | 13,972,092,245 | -21.7% |
| `--streaming` | 13,105,877,490 | 12,137,948,438 | -7.4% (§15's fixes) |

The tree front end now costs 3,923,968,467 instructions more than
streaming (32%), down from 7,174,075,044 (55%).

| | Before | After D2 |
| --- | --- | --- |
| Heap high-water mark (`--stats`) | 261,058,976 bytes | 43,340,688 bytes |
| Peak RSS | 243 to 249 MB | 40 MB |
| Retained AST nodes at the end | 543,827 | 17,169 |
| Retained arena | 166,964,520 bytes | 3,159,528 bytes (5 chunks at the peak) |

The target was under 80 MB. `tools/wbench_budgets.txt` now holds the
self-compile to 47,500 kB of heap, 44,500 kB of RSS and 7,250 lines per
10^9 instructions: each about 9% from the measurement, so that a 10%
regression fails.

### What holds the remaining 41 MB

`--memory-profile=8,100000` on the same compile (41,422,896 bytes at
the peak):

| Bytes at peak | Share | What |
| --- | --- | --- |
| 7,853,264 | 19.0% | A copy of every source file read, and its line starts (`retained_source_window`): what generics, the inliner and rotated loops re-read |
| 7,440,808 | 18.0% | DWARF line, block and local tables |
| 5,802,344 | 14.0% | Expression arena slabs |
| 5,243,120 | 12.7% | The retained arena: five 1 MB chunks, the top-level nodes plus the largest body |
| 4,194,880 | 10.1% | Code buffer |
| 4,094,256 | 9.9% | Symbol table and its name index |
| 1,783,232 | 4.3% | 55,726 small blocks allocated by `emit_block_ast_walk` and never freed |
| 1,354,808 | 3.3% | Interned spellings |
| 3,656,184 | 8.8% | Everything else |

None of these grows with the number of nodes any more. The next
candidates, should the ceiling need to come down further, are the
source copies (a file whose last generic, inline candidate and loop
have been compiled is not read again), the DWARF tables in modes that
write no image, and the leaked block records.

## 17. What `check` skips (2026-12-22)

`w check` compiles like a build and discards the image. Before this
section it differed from a build by one step: it did not hash and
write the image (`elf_fill_build_id`, 1.19 G instructions of SHA-256 on
the self-compile). Unit D4 of docs/projects/rust_gap_plan.md asked for
`check` to stop before lowering and emission where its diagnostics do
not depend on them, with a target of 60% of a full compile.

### What it leaves out now

`check_main` and `deps_main` call `analysis_skip_optimizers`
(`compiler/compiler.w`) before the compile:

| Left out | Instructions saved on the self-compile | Why it is safe |
| --- | --- | --- |
| The register-promotion scan of every function body (`regalloc_function_scan`, `rs_scan_body`), expression registers, induction variables, condition chains | about 2,060 M | They choose how a value is held, not whether the program is valid; their only messages are internal errors and `--stats` lines |
| The DWARF sections (`emit_debugging_symbols`) | 250 M | They describe an image that is not written. Skipped for every `check_mode` command (`symbols` and `defhash` too) |

Together 2,310,815,061 instructions. `--regs`, `--expr-regs` and
`--ivopts` on a `check` command line still turn their pass back on,
since `link_impl` applies flags afterwards. `symbols` and `defhash`
keep the passes: only `check` and `deps` were compared.

Two passes that `-O0` and `--no-inline` would also turn off stay on,
because what `check` prints depends on them:

- **Rotated loops.** A rotated `while` lowers its condition after its
  body, so a warning that is reported once per symbol
  (`check --imports`: "resolves through a transitive import") names the
  use in the body, and without rotation it names the use in the
  condition, one line earlier. The message is the same and the position
  moves. `tests/check_position_fixture.w` pins the position, and the
  `--stats` lines that show the register scan is off under `check` and
  on in a build.
- **Inlining.** A body inlined into another file is checked against
  that file's imports: `check --imports lib/stream_checked_test.w`
  reports `IO_OK` at `lib/stream.w:122`, inside `stream_clear_error`,
  only because that function is inlined into the test. That is a
  diagnostic an optimization decides, and worth fixing on its own
  (suppress the import check at `inline_depth != 0`, as `lint` does);
  until then leaving the inliner out would drop it. It costs `check`
  about 145 M instructions.

### How it was checked

The requirement was that every diagnostic `check` prints stays as it
is. Beyond the fixture targets, the old and the new compiler were run
over every tracked `.w` file under `tests/`, `lib/`, `tools/`,
`examples/`, `libs/extras/`, `structures/` and `graphics/` (2,786
files) with `check --json --lint --imports` and with `x86 check
--quiet`, comparing exit status, stdout and stderr byte for byte. With
all of `-O0` 35 files differed, all of them the loop position above;
with inlining off one more did, the `IO_OK` warning. With both kept,
none differ. `deps` was compared the same way on 62 files for three
targets.

### Result, and why it is not 60%

`bin/wv2 check x64 --quiet w.w` against `bin/wv2 x64 --quiet w.w -o
...`, callgrind instructions:

| | Full compile | `check` | Ratio |
| --- | --- | --- | --- |
| Before D2 (§15) | 20,279,952,534 | 19,094,617,762 | 94.2% |
| After D2 (§16) | 16,061,916,905 | 14,868,932,983 | 92.6% |
| After D4 | 16,061,916,905 | 12,558,117,922 | 78.2% |

`check`'s heap high-water mark on the same input is 43.1 MB.

The remaining 12.6 G is the front end, and both of its halves report
diagnostics:

| Inclusive instructions | What | Diagnostics it produces |
| --- | --- | --- |
| 5,980 M | Parsing each expression into its tree (`ast_expression_prepare_at`): the lexer, the extent scan, the token replay (882 M), symbol lookups, the copy into the retained arena | Unknown names, argument counts, literal diagnostics, most warnings |
| 2,720 M | Lowering the retained statements (`retained_walk_drain`); 1,749 M of it is `emit_expression_ast` | Type mismatches: `coerce` and the conversion warnings are called from the same functions that encode the instruction |
| 1,553 M | `type_canonical`, called 10.8 million times from both halves | |
| 1,764 M | The lexer (`get_token`), part of the first row | |

So `check` cannot stop before lowering today: the type checks live in
the lowering. Encoding itself is small (`emit`, `emit_i` and `save_i`
are about 190 M together), so a lowering that checked without encoding
would not reach 60% either. What would:

- A cheaper `type_canonical` (a per-index cache of the resolved index,
  invalidated where an alias target is set): about 1 G off both
  commands.
- Retiring the token replay and the extent scan with the streaming
  grammar (D5): 1.3 G off both.
- Type checks as a pass over the tree, separate from encoding: the
  design change that would let `check` skip lowering.
