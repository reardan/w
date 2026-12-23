# W language reference

This is the reference for what the W compiler accepts and what the
programs it produces do. It describes **current behaviour**: every rule
below was checked by compiling and running small probe programs with
`bin/wv2` built from commit `5bbce83f` (October 2026) on the 32-bit x86
target (default), x64 (`w x64`) and arm64 Linux (`w arm64`, run under
qemu-user). Where the three differ the table says so. The other targets
were not probed: wasm32 shares x86's 4-byte word, while win64 and
arm64_darwin share x64's 8-byte word.

It is a reference, not a tutorial. Where a feature has its own design
document, this page states the rule and links to that document.
Behaviour that is surprising or arguably a bug is documented as it is,
and collected under [Known divergences](#known-divergences). Rules
marked **(#532)** are type-checking holes from issue #532. Its first
stage turned most of them into warnings (errors under `--strict`); the
rows say which, and the rest stay silent or opt-in lint rules.

The syntax itself is also written down as a grammar in
[`tests/parser_generator/w.pg`](../tests/parser_generator/w.pg), which
`parser_generator_w_test` runs over every tracked `.w` file. That
grammar describes syntax only. This page covers the semantics.

Contents: [Lexical structure](#lexical-structure) ·
[Types](#types) · [Integer model](#integer-model) ·
[Declarations](#declarations) · [Expressions](#expressions) ·
[Pointers and arrays](#pointers-and-arrays) ·
[Statements](#statements) · [Contracts](#contracts) ·
[Containers and strings](#built-in-containers-and-strings) ·
[Modules](#modules-and-programs) · [Type checking](#type-checking) ·
[Undefined behaviour](#undefined-behaviour) ·
[Reserved identifiers](#reserved-identifiers-and-prelude-names) ·
[Known divergences](#known-divergences)

For the experimental `--safe` ownership subset (`own`, `ref`, `refmut` and
`unsafe:`), see [ownership and borrowing checks](projects/safe_mode.md).

## Lexical structure

| Item | Rule |
|---|---|
| Encoding | UTF-8 source ([utf8_source.md](projects/utf8_source.md)). |
| Indentation | Tabs open blocks. Space indentation is a warning, and so an error under `--strict`. |
| Blocks | A line ending in `:` opens an indented block. A single statement may follow the `:` on the same line (`if x: return 1`). `pass` is the empty statement. |
| Statement end | End of line. `;` also separates statements on one line (`int a = 1; int b = 2`). |
| Line continuation | An expression continues onto the next line after an unclosed `(` or `[`, or after a trailing binary operator (`a +` ⏎ `b`). There is no `\` continuation. A line that **starts** with `(` at its statement's own indentation (or left of it) starts a new statement, so `(*p).x = 1` works after any line; a `(` line indented deeper than the statement continues the previous line's expression as a call and warns (`call arguments continue from the previous line`). |
| Comments | `#` to end of line. `/* ... */` block comments, which may span lines. |
| Final newline | Required; a missing one is a warning. |
| Identifiers | `[A-Za-z_][A-Za-z0-9_]*`. Some names are reserved or collide with runtime names; see [Reserved identifiers](#reserved-identifiers-and-prelude-names). |

### Literals

| Literal | Type | Notes |
|---|---|---|
| `123` | untyped integer constant | Decimal. A leading `0` is still decimal (`017` is 17); there are no octal literals. See [literal widths](#literal-widths). |
| `0x1F`, `0b101` | untyped integer constant | Hex and binary, case-insensitive digits. |
| `'a'`, `'\n'`, `'\x41'`, `'\\'` | untyped integer constant | The byte value of the character. |
| `true`, `false` | `bool` | |
| `1.5`, `1e-3` | float constant | See [float.md](projects/float.md). |
| `"text"` | `string` | UTF-8 checked at compile time. `\u`/`\U` escapes are accepted. Decays to its NUL-terminated `char*` where a `char*` is expected. `s"..."` is an older spelling of the same literal. |
| `c"text"` | `char*` | A legacy NUL-terminated C string. |
| `f"x={x:04x}"` | `string` | Template string ([template_strings.md](projects/template_strings.md)). |
| `list[int]{1, 2}`, `set[int]{1}` | container | See [Containers and strings](#built-in-containers-and-strings). |

## Types

Sizes are in bytes. "Word" is 4 on x86 and wasm32 and 8 on x64, arm64,
win64 and arm64_darwin; the compile-time constant `__word_size__` holds
it.

| Type | x86 | x64 / arm64 | Signed | Notes |
|---|---|---|---|---|
| `int` | 4 | 8 | yes | Word-sized. |
| `uint` | 4 | 8 | no | Word-sized; see [unsigned operations](projects/type_system_p0.md#unsigned-operations). |
| `char` | 1 | 1 | **yes** | `char c = 200` reads back as -56; a `char*` byte `0xff` reads as -1. |
| `byte` | 1 | 1 | **yes** | Same as `char` in arithmetic. Because `byte` is a type name, `byte = 5` cannot start a statement. |
| `int8` / `int16` / `int32` | 1 / 2 / 4 | same | yes | Loads sign-extend into the word. |
| `uint8` / `uint16` / `uint32` | 1 / 2 / 4 | same | no | Loads zero-extend into the word. |
| `int64` / `uint64` | compile error | 8 | yes / no | `int64 requires the x64 target` on x86. |
| `bool` | 1 | 1 | — | Values 0 and 1; `true` and `false`. |
| `float`, `float32` | 4 | 4 | — | |
| `float64` | compile error | 8 | — | Only on 64-bit-word targets. |
| `float16` | 2 | 2 | — | Binary16 storage; float32 computation. F16C required on x86/x64/win64. See [float.md](projects/float.md). |
| `bfloat16` | 2 | 2 | — | 8 exponent / 7 fraction bits; float32 computation, integer conversions on every backend. |
| `T*`, `pointer`, `void*` | 4 | 8 | — | |
| `string` | 4 | 8 | — | One word in a variable. `.length` is in bytes. Representation: [arrays_slices_strings.md](projects/arrays_slices_strings.md). |
| `var` | 4 | 8 | — | A dynamically typed box ([dynamic_var.md](projects/dynamic_var.md)). |
| `T[N]` | N·sizeof(T) | same | — | Fixed array: local, global or struct field. |
| `T[]` | — | — | — | Slice ([arrays_slices_strings.md](projects/arrays_slices_strings.md)). |
| `struct`, `union` | packed | packed | — | Fields have **no alignment padding**: a struct with fields `int x` and `char c` is 5 bytes on x86 and 9 on x64. A union is as large as its largest member. |
| `enum` | 4 | 4 | yes | Backed by a 32-bit integer. |
| `list[T]`, `map[K, V]`, `set[K]` | 4 | 8 | — | References to heap objects ([typed_containers.md](projects/typed_containers.md)). |
| `fn(T, ...) -> U` | — | — | — | A function type, used through an alias: `type op = fn(int, int) -> int`, then `op* f = add`. |

`sizeof(T)` is a compile-time `int` and always equals the indexing
stride of `T`.

## Integer model

### Literal widths

The compiler decodes every integer literal to a **signed 32-bit value**
and then sign-extends it into the target word.

| Literal | x86 | x64 / arm64 | Diagnostic |
|---|---|---|---|
| `2147483647` | 2147483647 | 2147483647 | none |
| `2147483648` .. `4294967295` (decimal) | wraps negative | wraps negative (`4294967295` is -1) | warning: `decimal integer literal is above 2147483647 and wraps...`; `cast(int, 4294967295)` silences it |
| `0x80000000` .. `0xffffffff` | negative | negative (`0xffffffff` is -1) | warning: `integer literal has bit 31 set...`; `cast(int, 0xffffffff)` silences it |
| more than 32 significant bits (`10000000000`, `0x100000000`) | error | error | `integer literal has more than 32 significant bits; ...` |
| `-2147483648` | -2147483648 | **+2147483648** | the decimal warning above. The literal wraps to -2³¹ and the unary minus is applied in the 64-bit word. Write `-2147483647 - 1`. |
| `int64 y = 3000000000` | n/a | -1294967296 | none |

Wide constants must be built at runtime from 32-bit pieces, by shifting
and or-ing the halves. This is also why `x & 0xffffffff`
never truncates on 64-bit targets; `lib/sha256.w` builds its 32-bit mask
at runtime.

### Arithmetic

| Operation | Rule |
|---|---|
| `+ - *` on `int`/`uint` | Two's complement, wrapping at the **word** width. No trap by default. `2147483647 + 1` (at runtime) is -2147483648 on x86 and 2147483648 on x64/arm64. A program built with `--overflow=trap` stops instead when a *signed* result leaves the word ([overflow checks](#overflow-checks)); `uint` arithmetic wraps in every mode. |
| Sub-word operands (`char`, `int8`..`int32`, `uint8`..`uint32` narrower than the word) | Loaded and widened to the word (sign- or zero-extended by type), computed in the word, and **truncated on store**. On x64, `int32 x = 2147483647` gives `x + 1 == 2147483648`, but `x = x + 1` stores -2147483648 (under `--overflow=trap` that store traps). |
| `/`, `%` | Truncate toward zero; the remainder takes the dividend's sign (`-7 / 2 == -3`, `-7 % 2 == -1`, `7 % -2 == 1`). Unsigned when either operand is an unsigned word type. |
| Division by zero | The same on every target: the program prints `division by zero` and a stack trace on stderr and exits with status 1, like a failed bounds check. The check is compiled in by `--div-check=on`, the default, before every integer `/`, `%`, `/=` and `%=`, signed or unsigned, whose divisor is not a non-zero constant ([division_check.md](projects/division_check.md)). Constant expressions: compile error. With `--div-check=off` the hardware decides: x86 and x64 die with SIGFPE (exit 136, no message), arm64 gives `a / 0 == 0` and `a % 0 == a`, and wasm traps in the host. |
| `INT_MIN / -1` | The same on every target: the quotient wraps to `INT_MIN` and `INT_MIN % -1 == 0`, as `0 - INT_MIN` wraps. `INT_MIN` is the word's most negative value; a narrower operand is widened first, so on x64 an `int32` holding -2³¹ divided by -1 is 2147483648 in the word and -2³¹ again once stored. With `--div-check=off`: x86 and x64 die with SIGFPE, arm64 wraps, and wasm traps on the quotient. Under `--overflow=trap` the minimum divided by -1 traps (`/` and `%`), with or without the division check. |
| `>>` | Arithmetic (sign-filling) on signed operands, logical when the left operand is an unsigned word type. |
| Shift count ≥ width or negative | The hardware masks the count: x86 uses `count & 31`, so `1 << 40 == 256`; x64 and arm64 use `count & 63`. Constant expressions reject counts outside 0..31. Under `--overflow=trap` a count that is negative or not below the word's width traps. |
| Signed/unsigned mixing | An operation is unsigned when either operand is `uint`, or `uint32`/`uint64` where that is the word size. Narrower unsigned types do not make it unsigned. So `uint32 a = 1; a > -1` is **false on x86 and true on x64**. Full rules: [unsigned operations](projects/type_system_p0.md#unsigned-operations). |
| Pointer comparisons | Signed word comparisons. |
| `print`/f-string of `uint` | Formatted as signed. |

### Conversions

| Conversion | Rule |
|---|---|
| Store into a narrower integer (assignment, initialisation, argument, field) | Truncates to the destination width. A bare literal outside the 1- or 2-byte type's signed and unsigned range is an error; use `char c = cast(char, 300)` to store 44 explicitly. Computed values still truncate silently **(#532)**, unless the program is built with `--overflow=trap`, which traps when the value does not fit ([overflow checks](#overflow-checks)). |
| Load of a narrower integer | Sign-extends signed types (`char`, `byte`, `intN`) and zero-extends unsigned ones. |
| `cast(T, e)` to an integer type, used as a value | Truncates to T's width and sign- or zero-extends, as C does, when T is narrower than the word: `cast(uint8, -1) + 0 == 255`, `cast(char, 255) + 0 == -1`, and on a 64-bit word `cast(uint32, -1)` is 4294967295. A cast to a word-sized type changes only the static type. A cast never traps: it is how an intended truncation is written under `--overflow=trap`. |
| Integer to `bool` | A constant is normalised to 0/1 (`bool b = 5` holds 1). A non-constant `int` (`bool b = n`) currently crashes the produced program (#525); write `n != 0`. |
| float to int | Truncates toward zero (`int i = 3.9` is 3). Out-of-range results are target-specific ([float.md](projects/float.md), "Known MVP semantic differences"). |

### Overflow checks

`--overflow=wrap|trap` (default `wrap`) is a whole-program build mode
([overflow_trap.md](projects/overflow_trap.md)). With `wrap` integers
behave as the two tables above say. With `trap` the program prints
`integer overflow: <what>` and a stack trace and exits with status 1,
like a failed bounds check, in four cases:

| Case | Rule under `--overflow=trap` |
|---|---|
| Signed `+ - *`, their compound assignments, `++`/`--` and unary minus | Trap when the result leaves the **word** (32 bits on x86 and wasm, 64 on x64 and arm64). Operands are signed when both are `int`, `char`, `byte`, `intN`, `bool`, an enum, `uint8`, `uint16` or a constant. |
| A computed value stored into a narrower integer (assignment, initialisation, argument, return, field, element) | Trap when the value does not fit: the signed range for `int8`/`int16`/`int32`, `0..2^N-1` for `uint8`/`uint16`, `-128..255` for the raw byte types `char` and `byte`. Narrower operands are computed in the word, so on a 64-bit word `int32 x = a + b` traps at this store and on a 32-bit word at the add. Literals are checked at compile time as before. |
| Shift counts | Trap when the count is negative or not below the word's width, for every `<<` and `>>`. |
| The word's minimum `/ -1` and `% -1` | Trap. |

These keep wrapping in every mode: arithmetic with an operand of an
unsigned word type (`uint`, `uint64`, and `uint32` on every target);
pointer arithmetic; `cast(T, e)`; the intrinsics `wrap_add(a, b)`,
`wrap_sub(a, b)` and `wrap_mul(a, b)`, which are the wrapping `+ - *` of
two words; and the whole body of a function, generic function or
generator defined after the attribute `@wrapping`, or whose definition
line ends in the comment `# overflow: wrap` directly after its `:`:

```w
@wrapping
int fnv1a_step(int h, int c):
	return (h ^ c) * 16777619


int mix(int h, int c): # overflow: wrap (hash mixing)
	return h * 31 + c
```

The two forms mean the same; the comment form is for sources that an
older compiler must also accept. The mode belongs to the function the
arithmetic is written in: it is not inherited by callees and does not
change when the function is inlined. A `+ - *` or unary minus of
constants that the compiler folds and that overflows is a compile error
under the flag (W0525).

### Constant expressions

Global initialisers, `const` values, parameter defaults and enum values
take a constant expression. The operators allowed are unary `-` `+` `~`,
`* / %`, `+ -`, `<< >>`, `& ^ |`, parentheses, `sizeof(T)` and other
constants. Comparisons and `&&`/`||` are **not** accepted
(`const int D = 3 > 2` is a parse error). Constant expressions are
folded in **signed 32-bit** arithmetic on every target, and these are
compile errors: overflow (`constant expression overflows 32 bits`),
division by zero, and a shift count outside 0..31. The same expression
inside a function body is computed at runtime and is not checked at
compile time: `x / 0` there compiles and stops in the division check
when it runs.

## Declarations

| Form | Example | Notes |
|---|---|---|
| Local / global variable | `int x = 1`, `int x` | Locals are block-scoped and may shadow outer names. Redeclaring a name in the same block is silently accepted and shadows the first. |
| Inferred local | `s := 0` | The type comes from the initializer ([golf_ergonomics.md](projects/golf_ergonomics.md)). |
| Discard | `_ := f()` | Evaluates `f()` and drops its value on purpose. `_` is the one name `:=` may declare again in the same block. The compiler warns about a dropped `wresult[T]`, `result` or `option` value, and a dropped result of a `@must_use` function, unless it is written this way ([unused_result.md](projects/unused_result.md)). |
| Constant | `const int PAGE = 4 * KB` | Assigning to it is an error (`assignment to const`). |
| Thread-local global | `thread_local int n` | Has no initializer and starts zeroed ([thread_local.md](projects/thread_local.md)). |
| Function | `int add(int a, int b):` | The return type comes first. `void` means no value. |
| Must-use function | `@must_use("the handle must be closed")` on the line before a function | An attribute, with an optional reason. A call statement that drops the result is an always-on warning (`unused-result`) ([unused_result.md](projects/unused_result.md)). |
| Asm function body | `int f(int a):` then `asm x86:` / `asm x64:` / `asm arm64:` blocks of string lines, then the W body | The block for the compile target replaces the W body, which every other target and `--no-asm` compile ([asm_functions.md](projects/asm_functions.md)). |
| Default arguments, variadics | `int f(int a, int b = 2)`, `int sum(int... v)` | [default_args_variadics.md](projects/default_args_variadics.md) |
| Generic function / struct | `T max[T](T a, T b):`, `struct pair[T]:` | Monomorphized. Instantiation is explicit (`max[int]`) or inferred for calls after the definition ([generics.md](projects/generics.md)). |
| Generator | `generator int count(int n):` with `yield v` | Needs `import lib.generator` ([iteration.md](projects/iteration.md)). |
| Struct | `struct point:` then one field per indented line | Packed layout. Methods are free functions named `point_move(point* p, ...)`, called as `p.move(...)` ([struct_methods.md](projects/struct_methods.md)). |
| Union | `union num:` | Untagged; every field is at offset 0. |
| Enum | `enum color:` then `red`, `green = 4`, `blue` | Enumerator names are **global** (`red`, not `color.red`) and number upward from the previous value (`blue == 5`). `enum_name(e)` returns the name. |
| Sum type | `enum shape:` then `circle(float r)`, `rect(float w, float h)`, `empty` | An enum with payload variants: a tagged union with an explicit layout (a tag word, then the payload). Built with `shape.circle(1.5)`, `shape.rect(w: 2, h: 3)` or `shape.empty`, taken apart with `match`. Generic forms work too: `enum option[T]:`, `option[int].some(5)` ([sum_types.md](projects/sum_types.md)). |
| Type alias | `type size_t = uint` | Transparent. |
| Operator overload | `vec3 operator+(vec3 a, vec3 b):` | Struct operands only ([operator_overloading.md](projects/operator_overloading.md)). |
| FFI | `c_lib "libc.so.6"`, `extern int puts(char* s)`, `c_import ...` | [c_import.md](projects/c_import.md) |
| Wasm export | `export int f(...)` | Accepted and ignored on native targets. |
| Effect mark | `@no_io`, `@no_alloc`, `@pure` before a function or its prototype | Checked against the function's computed effect set; see [Effect marks](#effect-marks). |

Initial values:

| Storage | Initial value |
|---|---|
| Globals, `thread_local` | Zero. |
| `new T[n]`, `new T(field: v)`, `T(field: v)` | Zero, apart from the named fields. |
| Locals without an initializer; `new T`; `new T()` | **Indeterminate**: reading them is [undefined](#undefined-behaviour). #530 plans to zero `new T`. |
| A container variable that was declared but never constructed (`list[int] l`) | Null: using it segfaults. Construct it with `new list[int]` or `list[int]{}`. |

### Effect marks

The compiler computes an effect set for every function: `io`, `alloc`,
`global_write`, and `asm` and `indirect`, which each count as all three
([effect_marks.md](projects/effect_marks.md)). A mark is a checked statement about
that set, and a function that breaks its mark does not compile.

| Mark | The function, and everything it calls directly, must not |
|---|---|
| `@no_io` | make a system call or call an `extern` function. The allocator's own calls, and the one draw of the hash seed that the first `map` or `set` makes, are counted as allocation, so `@no_io` code may build containers |
| `@no_alloc` | reach `malloc`, `free` or `realloc`: no `new`, no container growth, no f-string |
| `@pure` | do either, or assign to a global variable by name |

```w
@pure
int clamp(int x, int low, int high):
	if (x < low): return low
	if (x > high): return high
	return x
```

- A call through a function pointer, an `asm` body, `raw_asm` and an
  unmarked prototype count as every effect. A prototype's marks are what
  callers ahead of the definition are charged, and the definition is
  checked against them.
- Traps are not effects: an index, a division and a call of a function
  that never returns (`exit`, a `die` helper) are allowed.
- `@pure` allows reading globals and writing through parameters and
  local pointers. It is also the mark for "makes no system call at all",
  as is `@no_io` together with `@no_alloc`.
- `@assume_pure` is the unchecked escape: the body is not looked at and
  callers are charged nothing.
- Marks emit no code. `w symbols --json` reports every function's
  `effects`, and its `marks` when it has any.

## Expressions

### Precedence

Highest first. Binary operators are left-associative except where noted.
This is **C precedence**, not Python's, even though the surface syntax
looks like Python.

| Level | Operators | Notes |
|---|---|---|
| 1 | `f(x)` `a[i]` `a[i:j]` `s.f` `p.f` `e?` | `.` works through pointers too (no `->`). A postfix `?` propagates a `wresult[T]` error ([error_results.txt](error_results.txt)). |
| 2 | unary `-` `+` `!` `!!` `~` `*` `&`, `new`, `cast(T, e)`, `sizeof(T)` | `++`/`--` are statements only, not expressions ([increment_decrement.md](projects/increment_decrement.md)). |
| 3 | `*` `/` `%` | |
| 4 | `+` `-` | `+` on two `string`s concatenates. |
| 5 | `<<` `>>` | |
| 6 | `<` `<=` `>` `>=` `in` | **No chaining**: `3 > 2 > 1` parses as `(3 > 2) > 1`, which is `1 > 1`, so 0. Write `a > b && b > c`. |
| 7 | `==` `!=` | Contents comparison for two `string`s; identity for `char*`, pointers and **structs** (which compare addresses, with a warning). **(#532)** |
| 8 | `&` | Bitwise; binds looser than `==`, so `x & 1 == 0` means `x & (1 == 0)`. |
| 9 | `^` | |
| 10 | `\|` | |
| 11 | `&&` | Short-circuits; the result is 0 or 1. |
| 12 | `\|\|` | Short-circuits; the result is 0 or 1. |
| 13 | `c ? a : b` | Right-associative. |
| 14 | `=` and `+= -= *= /= %= &= \|= ^= <<= >>=` | Right-associative (`a = b = 5`). An assignment is an expression. Parallel assignment `a, b = b, a` works at statement level only ([golf_ergonomics.md](projects/golf_ergonomics.md)). |

`&` and `|` evaluate both operands and never short-circuit, so use
`&&`/`||` for guards. Comparison and logical operators yield `bool`.
Any integer or pointer is allowed as a condition, and non-zero is true.

### Evaluation order

Binary operands are evaluated left to right, and so are call arguments
(probed on all three targets). `defer` expressions are evaluated when
the function exits, not where the `defer` is written
([defer.md](projects/defer.md)).

### Other expression forms

| Form | Rule |
|---|---|
| `x.f(args)` | A method if `T_f` exists for the receiver's type; otherwise a built-in pseudo-method; otherwise uniform call syntax `f(x, args)` ([golf_ergonomics.md](projects/golf_ergonomics.md)). |
| `l.map(it * 2)` and the other `it`-expressions | Compiled as inline loops. W has no lambdas or closures ([golf_ergonomics.md](projects/golf_ergonomics.md)). |
| `new T`, `new T(a, b)`, `new T(x: 1)`, `new T[n]` | Heap allocation; see [Initial values](#declarations). |
| `cast(T, e)` | The explicit conversion. It silences the type warnings below but rejects struct-value casts and pointer-to-sub-word-integer casts. |

## Pointers and arrays

| Rule | Detail |
|---|---|
| `T* + int`, `T* - int`, `p += n`, `p++` | A **raw, unscaled byte offset** for every pointee type: `int* p; p + 1` moves 1 byte. The result keeps the type `T*`, so `*(p + n)` reads a whole `T` at byte offset `n`. |
| Indexing `p[i]`, `&p[i]` | Scales by `sizeof(T)`. This is the form to use in new code; `lib/ptr.w`'s `ptr_add(p, n)` is `&p[n]` written as a call. |
| `p - q` | A plain integer byte distance. |
| `int` ↔ pointer | Integer-to-pointer mismatches are errors; the reverse direction warns. Use `cast()` to convert explicitly. The literal `0` and `&x` are untyped constants and convert silently. |
| Indexing `&x` | `&x` stays an untyped word, but an index on it strides by `x`'s type: `(&arr[0])[4]` is `arr[4]`, and `(c ? &a : &b)[0]` reads the chosen `float64` when both arms address that type. `print` and f-strings render `&c` of a `char` as a `char*`. `&` of a literal (`&7`) is an error. |
| Indexing a non-pointer | A sized integer, `char`, `bool` or float cannot be indexed (`cannot index a value of type 'int32'`; `p[0][0]` on an `int32* p` used to segfault). Word-sized `int`/`uint` and untyped constants keep the legacy byte index (`int w; w[i]` reads byte `i` at address `w`). |
| `cast(T*, x)[i]`, `cast(T*, x).f` | A cast takes the postfix suffixes like any other operand, including a call through a cast function pointer. |
| **Fixed arrays inside structs** | A `T[N]` field is a *storage object*, not a C array: a two-word descriptor (`data`, `length`) sits **before** the payload, so `struct arr3: int64[3] a` has `sizeof` 40 on x64 with `a[0]` at offset 16, and 24 on x86. The layout is not C-compatible, and the descriptor must be initialized: `new T`, `T(...)` and declared locals do it, but a struct obtained from `malloc` (or from C) has garbage descriptors (`cast(T*, malloc(n))` warns). For C interop use separate scalar fields, a pointer field, or `c_import`, which lays imported C arrays out inline. Unions and sum-type variants cannot hold fixed arrays (`fixed array fields are not implemented in unions`), even wrapped in a struct, because another member would overwrite the descriptor. See [arrays_slices_strings.md](projects/arrays_slices_strings.md#core-design-descriptors-not-naked-pointers). |
| `void*` → `T*` | Requires `cast(T*, raw)` (`[void-pointer-conversion]`). **(#532)** |
| Bounds checks | `--bounds=on` (the default) checks indexing of fixed arrays `T[N]` and slices `T[]` (including `int[] s = new int[n]`), and traps with a stack trace. Indexing a raw `T*` is never checked, even when it holds a `new T[n]` result. `--bounds=off` removes the checks ([arrays_slices_strings.md](projects/arrays_slices_strings.md)). |
| Division checks | `--div-check=on` (the default) checks the divisor of every integer `/` and `%`: zero traps with `division by zero` and a stack trace, and a signed division by -1 yields the wrapped negation instead of faulting on `INT_MIN`. A divisor that is a constant other than 0 and -1 is not checked. `--div-check=off` removes the checks from the whole program, the runtime included, and gives the per-target behaviour in the [arithmetic table](#arithmetic) ([division_check.md](projects/division_check.md)). |
| Overflow checks | `--overflow=trap` adds four run-time checks to the whole program, the runtime included: signed `+ - *` and unary minus that leave the word, a computed value that does not fit the narrower integer it is stored into, a shift count outside the word, and the minimum divided by -1. Each traps with `integer overflow: ...` and a stack trace. The default `--overflow=wrap` compiles none of them ([overflow checks](#overflow-checks), [overflow_trap.md](projects/overflow_trap.md)). |
| Null | There is no null keyword; `0` is the null pointer. Dereferencing it is not checked (Linux delivers SIGSEGV). |

## Statements

| Statement | Notes |
|---|---|
| `if c:` / `elif c:` / `else:` | Parentheses are optional; `else if` also works. |
| `while c:` | |
| `for int i in range(end)` / `range(start, end[, step])` | The range arguments are evaluated once. |
| `for T x in container` | Built-in lists, maps and sets; any `T*` whose module provides `T_iter_begin/done/next/value`; generators ([iteration.md](projects/iteration.md)). |
| `for int cp in s` (`string`) | Iterates over code points. Needs `import lib.utf8`. |
| `switch e:` / `case a, b:` / `default:` | No fallthrough. `break` leaves the switch and `continue` goes to the enclosing loop. Case values are integers, `string` or `char*` (compared by contents). A literal or enum-constant label that repeats an earlier one is an error. **(#532)** |
| `match s:` / `case circle(r):` / `case a, b:` / `default:` | Sum types. Bindings are copies of the payload fields, and `_` skips one. Without `default` every variant must be named. `break` and `continue` act on the enclosing loop ([sum_types.md](projects/sum_types.md)). |
| `break`, `continue`, `return [e]`, `pass` | |
| `defer call(...)` | Function-scoped, runs LIFO at every exit ([defer.md](projects/defer.md)), before the function's `ensures` clauses are checked. |
| `goto name` / `name:` | Function-scoped labels written at the indentation of the statements around them. Native targets only. |
| `yield e` | Only inside a generator. |
| `debugger` | Emits a breakpoint trap (`int3`) for `wdbg` ([debugging.txt](debugging.txt)). |
| `x++`, `x--`, `++x`, `--x` | Statements only. |

## Contracts

A function body may open with `requires` and `ensures` clauses, which
the compiler turns into run-time checks
([contracts.md](projects/contracts.md)):

```w
int isqrt(int n):
	requires n >= 0
	ensures result * result <= n
	ensures (result + 1) * (result + 1) > n
	int r = 0
	while ((r + 1) * (r + 1) <= n): r = r + 1
	return r
```

| Rule | |
|---|---|
| Position | Clause lines come first in the body, before any statement. One clause per line; lines indented deeper continue it. Not in a body written on the signature's line. |
| Expression | An integer, `bool`, `char`, enum or pointer value (null fails). It may call functions; purity is not enforced. |
| `requires e` | Checked once on entry, in source order. Sees the parameters and globals. |
| `ensures e` | Checked at every exit (`return`, a propagating `?`, the end of the body), after the deferred statements have run. Sees the parameters as they are at the exit, the globals and `result`; never the body's locals. |
| `result` | The returned value, in `ensures` only, at the return type (integers of any width, floats, pointers, struct values). A parameter named `result` makes it ambiguous, which is an error; a `void` function has none. |
| Failure | `requires failed: n >= 0` (or `ensures failed: ...`, the clause text as written), then `  in <function> (<file>:<line of the clause>)` and a stack trace on stderr; exit status 1 on every target. On wasm there is no trace. |
| Contextual words | A head-of-body line starting with `requires` or `ensures` is a clause only when nothing of that name (variable, parameter, function, type, import alias) is in scope and the next token does not begin with `:` or `=`. A program that uses either word as a name is unchanged. |
| Allowed on | Functions, struct methods, operator definitions, generic functions (checked per instantiation), functions with `defer`. Not on prototypes or `extern` functions (clauses belong to the definition), functions with `asm` blocks, GPU kernels or generators. |
| `--contracts=off` | Clauses are read and skipped: the program is byte-identical to the one with its clause lines emptied. The default is `--contracts=on`. REPL and debugger sessions run with the checks off. |
| `--safe` | A clause only reads (no move, write or `refmut` borrow), an `ensures` that reads a moved parameter is a use after move, and `result` must be a plain value. |

## Built-in containers and strings

| Feature | Reference |
|---|---|
| `list[T]`: `push`, `pop`, `.length`, negative indexes, slices, `sort`, `map`/`filter`/`sum` | [typed_containers.md](projects/typed_containers.md), [golf_ergonomics.md](projects/golf_ergonomics.md) |
| `map[K, V]`, `set[K]`: `in`, `m.add(k)`, `keys()`, `values()`, defaults | [hash_maps_sets.md](projects/hash_maps_sets.md), [map_default_factory.md](projects/map_default_factory.md) |
| `string`, slices, `.length` (bytes), UTF-8 rules | [arrays_slices_strings.md](projects/arrays_slices_strings.md) |
| Iteration order | Maps and sets iterate in insertion order. |
| Errors | A missing map key, an out-of-range list index and `pop` on an empty list each trap with a stack trace. |
| Lifetime | Containers live on the heap until `.free()`. There is no garbage collection; using a container after `.free()` is undefined. |

## Modules and programs

| Item | Rule |
|---|---|
| `import a.b` | Compiles `a/b.w` once. Every top-level name it declares lands in **one global namespace** shared with the importer and with everything else imported. |
| `import a.b as m` | Adds the checked qualified spelling `m.name`. Unqualified names stay visible. |
| `namespace geo:` | An indented block of declarations (functions, globals, structs, unions, enums, sum types, aliases, nested namespaces) whose names are `geo.name`. Inside the block, unqualified names find the enclosing namespaces' members before the global ones. Any file may reopen a namespace ([namespaces.md](projects/namespaces.md)). |
| `using geo` | Makes `geo`'s members visible unqualified for the rest of the file (or of the enclosing namespace block), ahead of global names; two `using` namespaces that declare the same name make it ambiguous. |
| `import a.b unsafe "<sha256>"` | Attests `a/b.w` as an audited foreign boundary for checked code while the file hashes to the 64 lowercase hex digits. It may follow `as m`. Without checked code it changes nothing ([safe_mode.md](projects/safe_mode.md#audited-foreign-boundaries)). |
| `__arch__` path segment | Resolves to the target directory (`x86`, `x64`, `arm64`, ...). |
| Search path | The working directory and its parents, then the compiler binary's directory. `--import-root` comes first ([compilation_model.md](projects/compilation_model.md) §7). |
| Entry point | The ELF entry calls `_main`. `lib/lib.w` provides a `_main` that calls `main(argc, argv)`. A program may define `_main` itself instead. |
| Script mode | Top-level statements that are not declarations form an implicit `main` ([golf_ergonomics.md](projects/golf_ergonomics.md)). |
| Prototypes | `int f(int a);` declares a function defined later or in another module. Compiling a program in which a called prototype never gets a body is an error (`function 'f' is declared but never defined`). `w check` does not report it: a module checked alone may prototype bodies that its program's other modules supply (`scripts/check_imports.sh`-style standalone checks rely on this). |
| Compile-time constants | `__word_size__` (4 or 8); `__target_isa__` (0 for the x86 family, 1 for arm64). |

## Type checking

The checker reports some errors, some warnings (which are errors only
under `--strict`), and lets other mismatches through silently. The #532
rows are errors by default
([type_system_p0.md](projects/type_system_p0.md#unsafe-conversion-checks)
lists their limits).

| Construct | Today |
|---|---|
| Assigning to a `const` | error |
| Writing through a pointer to const | error |
| Wrong argument count | error **(#532)** |
| `int` → pointer | error **(#532)** |
| pointer → `int`, pointer ↔ unrelated pointer | warning |
| `T*` → `const T*`, and `const T*` → `T*` | warning (both directions) |
| Function value to a typed function pointer that does not match | warning |
| `cast(T*, const_ptr)` (removes const) | silent |
| Narrowing a literal store (`char c = 300`) | error; a computed value still truncates silently **(#532)** |
| `int` → `enum` (`color c = 5`, `c = i`) | error **(#532)** |
| `void*` → any `T*` | error; requires `cast()` **(#532)** |
| Struct `==` | error; compare fields or explicitly take addresses **(#532)** |
| Falling off the end of a non-void function | error when the body can complete normally **(#532)** |
| `return 5` in a `void` function | error **(#532)** |
| Calling an `int` variable (`k(1)`) | error; use a typed function pointer **(#532)** |
| Duplicate `case` labels | error for literal and enum-constant labels **(#532)** |
| Mixed signed/unsigned, bool ↔ int, float → int | silent (defined conversions) |

`w check --all-errors` reports several errors from one run.
`w check --lint` adds the opt-in lint rules ([lint.md](projects/lint.md)).

## Undefined behaviour

Behaviour is **undefined** in the cases below. The compiler does not
diagnose them, and the result can differ by target, by build and from
run to run.

| Case | What happens today |
|---|---|
| Reading an uninitialised local or `new T` memory | Stack or heap garbage. |
| Using a missing return value (falling off a non-void function) | Whatever is in the return register. |
| Dereferencing null, a dangling pointer, or memory after `free`/`.free()`; double free | Usually SIGSEGV. The release allocator detects neither double frees nor bad frees (#530). |
| Out-of-range access through a raw `T*`, or with `--bounds=off` | Reads or corrupts neighbouring memory. |
| Calling a non-function value | Jumps to that address. |
| A data race between threads | W has no memory model ([threads.md](projects/threads.md)). |
| Unbounded recursion | Stack overflow; SIGSEGV with no report (#526). |
| Casting an integer to a pointer that does not point to an object of that type | |

These are **defined** by this reference, so they are not undefined:
signed wrap-around at the word width (hash functions rely on it); the
narrowing store; the hardware shift-count masking above (all three
become traps in a program built with `--overflow=trap`, which is a
defined behaviour too); and, under the
default `--div-check=on`, integer division by zero (a trap with a
message and exit status 1 on every target) and `INT_MIN / -1` (the
wrapped `INT_MIN`, remainder 0, on every target).

Code compiled without the division check keeps the hardware's result
for those two cases, which differs by target as the arithmetic table
says (SIGFPE on x86 and x64; 0, and `a % 0 == a`, on arm64; a host trap
on wasm), so portable code must not rely on it there. That is a program
built with `--div-check=off`, an entry compiled inside a REPL or
debugger session (a fault there is caught and the entry rolled back),
and GPU kernel code. A `--freestanding` object keeps the check but has
no runtime to print the message: a zero divisor stops on `ud2` unless
the object defines `__w_div_trap()` above the code that divides.

## Reserved identifiers and prelude names

W has no keyword table. Each grammar rule recognises its own words in
the positions where it expects them, so how "reserved" a word is
depends on where it appears. Every result below was probed with a local
declaration, a function name, a struct field, an assignment statement
and a use in an expression.

| Class | Words | Behaviour |
|---|---|---|
| Fully reserved | `new`, `cast`, `sizeof` | Rejected as any declared name; only a struct field may use them. |
| Built-in constants | `true`, `false`, `__word_size__`, `__target_isa__` | A local or global declaration compiles, but every use still reads the built-in value. A function by this name compiles and the program crashes. |
| Statement and type words | `if` `while` `for` `in` `return` `break` `continue` `pass` `switch` `defer` `goto` `debugger` `const` `yield` `raw_asm` `var` `string` `byte` `char` `int` `uint` `bool` `void` `float` `float16` `bfloat16` `float32` `float64` `int8`..`int64` `uint8`..`uint64` `function` `constant` `pointer`, and every struct, union, enum or alias name in scope | Accepted as variable, function and field names, but `name = ...` cannot start a statement, because the line is parsed as that statement or declaration. Avoid them. |
| Built-in call names | `print`, `println`, `syscall`, `to_json`, `from_json`, `setjmp`, `longjmp` | Usable as locals, but not as function names (`symbol redefined`). |
| Built-in helpers | `input` `read_all` `ints` `lines` `words` `split` `join` `max` `min` `abs` `len` `any` `all` `enum_name` `mul_hi` `mul_wide` `add_carry` `wrap_add` `wrap_sub` `wrap_mul` | Usable as any name. A user function with the same name defined **before** the call replaces the built-in. See the prelude collision below. |
| Words with a built-in meaning in one position only | `range` `list` `map` `set` `it` and the container pseudo-method names (`push`, `pop`, `keys`, `add`, ...) | Usable as any name. |
| Contextual words | `elif` `else` `case` `default` `match` `import` `struct` `union` `enum` `type` `extern` `export` `c_lib` `c_import` `kernel` `generator` `thread_local` `operator` `message` `fn` `namespace` `using` `requires` `ensures` | Usable as ordinary names. `requires` and `ensures` open a [contract clause](#contracts) only while no symbol or type of that name is in scope. `result` is an ordinary name everywhere except inside an `ensures` clause. |
| Runtime-internal prefixes | `__w_*`, `__ci_*`, and any other `__`-prefixed name | Used by the compiler's runtimes and the C importer. Do not declare them. |

**Runtime-name collisions.** Every program auto-imports the container
runtime (`structures/hash_table.w`, `structures/w_list.w`) and what it
imports. Their top-level names share the program's single namespace, so
a user function or global with the same name is `symbol redefined`. A
local variable may shadow one. Certain features import further modules
on demand, after the user's files, and so reserve their names too:

| Trigger | Modules imported on demand |
|---|---|
| `print`, `println`, `input`, `read_all`, `ints`, `lines`, `words`, `split`, `join`, `max`, `min`, `abs`, `len` (unless shadowed) | `structures/prelude.w`, `lib/lib.w`, `lib/hex.w`, `lib/__arch__/<arch>/context.w` |
| f-strings | the above plus `structures/string.w` and `lib/assert.w` |
| `var` | `structures/w_dynamic.w`, `lib/lib.w`, `lib/hex.w`, `lib/__arch__/<arch>/context.w` |

So a program that calls `println` cannot also define `input`, `ints`,
`read_all`, `strlen`, `atoi` or any other `lib/lib.w` name. The
authoritative list for a given program is
`./bin/wv2 [arch] symbols --json file.w`: every record whose `file` is
not one of the program's own files is reserved for it. The lists below
are what the probe printed on x86. x64 prints the same names, and arm64
lacks the `SYS_*` constants, `linux_syscall`, `sys_futex` and
`sys_set_tid_address` but adds `arm64_at_fdcwd`, `arm64_ppoll` and
`arm64_timespec`.

<details>
<summary>Names every program reserves (x86, 318 public names)</summary>

- `structures/hash_table.w` only `__`-prefixed names (63)
- `structures/w_list.w` only `__`-prefixed names (56)
- `lib/memory.w` (15 names): `free`, `malloc`, `malloc_backend`, `malloc_backend_free`, `malloc_backend_realloc`, `malloc_debug_env_check`, `malloc_debug_mode`, `malloc_force_debug_mode`, `malloc_hook_free`, `malloc_hook_malloc`, `malloc_hook_realloc`, `malloc_hook_set`, `malloc_init_mode`, `malloc_mode_determined`, `realloc`
- `lib/memory_freelist.w` (21 names): `freelist_free`, `freelist_malloc`, `freelist_realloc`, `malloc_bin_clear`, `malloc_bin_count`, `malloc_bin_map_hi`, `malloc_bin_map_lo`, `malloc_bin_push`, `malloc_bins`, `malloc_bins_init`, `malloc_grow`, `malloc_heap_end`, `malloc_heap_extend`, `malloc_heap_ptr`, `malloc_heap_total`, `malloc_low_bit`, `malloc_mmap_mode`, `malloc_next_bin`, `malloc_oom_notice`, `malloc_scan_steps`, `malloc_size_bin`
- `lib/memory_debug.w` (24 names): `debug_alloc_report_leaks`, `debug_fatal`, `debug_free`, `debug_guard_warned`, `debug_malloc`, `debug_page_size`, `debug_pages_for`, `debug_quarantine_budget`, `debug_quarantine_bytes`, `debug_quarantine_cursor`, `debug_quarantine_reclaim_if_needed`, `debug_quarantine_reclaim_to`, `debug_realloc`, `debug_tbl_append`, `debug_tbl_capacity`, `debug_tbl_count`, `debug_tbl_ensure_capacity`, `debug_tbl_find`, `debug_tbl_freed`, `debug_tbl_mmap_failed`, `debug_tbl_ptr`, `debug_tbl_region`, `debug_tbl_region_size`, `debug_tbl_size`
- `lib/stack_trace.w` (64 names): `print_stack_trace`, `st_base`, `st_byte`, `st_call_site`, `st_chain`, `st_chain_fp`, `st_class`, `st_code_address`, `st_collect_from`, `st_cstr_eq`, `st_cursor`, `st_dline_lo`, `st_dline_size`, `st_entry_name`, `st_entry_value`, `st_file_found`, `st_file_name`, `st_find_base`, `st_func_entry`, `st_init`, `st_init_macho`, `st_int16`, `st_int32`, `st_is_main_frame`, `st_is_return`, `st_jmp_buf`, `st_line_found`, `st_line_lookup`, `st_machine`, `st_macho`, `st_macho_func_entry`, `st_mincore_vec`, `st_out_set`, `st_page_readable`, `st_prologue_len`, `st_range_readable`, `st_scan`, `st_scratch`, `st_scratch_ensure`, `st_sh_word`, `st_skip_cstr`, `st_sleb`, `st_slide`, `st_state`, `st_strtab_lo`, `st_symbol_address`, `st_symtab_count`, `st_symtab_entsize`, `st_symtab_lo`, `st_text_hi`, `st_text_lo`, `st_uleb`, `st_unwind`, `st_unwind_exact`, `st_uses_frame_pointers`, `st_word`, `st_write_cstr`, `st_write_dec`, `st_write_frame`, `st_write_hex`, `stack_trace_collect`, `stack_trace_file`, `stack_trace_line`, `stack_trace_symbol`
- `lib/syscalls_linux_x86.w` (84 names): `at_fdcwd`, `at_symlink_nofollow`, `brk`, `chdir`, `chmod`, `chown`, `clock_gettime`, `close`, `create_file`, `dup2`, `epoll_create1`, `epoll_ctl`, `epoll_event_bytes`, `epoll_event_data_offset`, `epoll_wait`, `eventfd2`, `execve`, `exit`, `fchownat`, `fdatasync`, `fork`, `fsync`, `getcwd`, `getdents`, `getgid`, `getpid`, `getuid`, `kill`, `lchown`, `linux_time`, `madvise`, `memfd_create`, `mkdir`, `mmap`, `mprotect`, `munmap`, `nanosleep`, `open`, `pipe`, `poll`, `read`, `readlink`, `rename`, `rmdir`, `rt_sigaction`, `seek`, `statx`, `symlink`, `sys_bind`, `sys_clock_gettime`, `sys_clone`, `sys_connect`, `sys_fcntl`, `sys_flock`, `sys_ftruncate`, `sys_futex`, `sys_getrandom`, `sys_getsockname`, `sys_inotify_add_watch`, `sys_inotify_init1`, `sys_inotify_rm_watch`, `sys_ioctl`, `sys_listen`, `sys_mincore`, `sys_nanosleep`, `sys_poll`, `sys_pread`, `sys_ptrace`, `sys_pwrite`, `sys_recv`, `sys_recvfrom`, `sys_recvmsg`, `sys_sendmsg`, `sys_sendto`, `sys_set_tid_address`, `sys_setsockopt`, `sys_sigaltstack`, `sys_socket`, `sys_socketpair`, `thread_exit`, `unlink`, `utimensat`, `wait4`, `write`
- `lib/__arch__/x86/syscalls.w` (79 names): `SYS_ACCEPT`, `SYS_BIND`, `SYS_BRK`, `SYS_CHDIR`, `SYS_CHMOD`, `SYS_CLOCK_GETTIME`, `SYS_CLONE`, `SYS_CLOSE`, `SYS_CONNECT`, `SYS_CREAT`, `SYS_DUP2`, `SYS_EPOLL_CREATE1`, `SYS_EPOLL_CTL`, `SYS_EPOLL_WAIT`, `SYS_EVENTFD2`, `SYS_EXECVE`, `SYS_EXIT`, `SYS_EXIT_GROUP`, `SYS_FCHOWNAT`, `SYS_FCNTL`, `SYS_FDATASYNC`, `SYS_FLOCK`, `SYS_FORK`, `SYS_FSYNC`, `SYS_FTRUNCATE`, `SYS_FUTEX`, `SYS_GETCWD`, `SYS_GETDENTS`, `SYS_GETGID`, `SYS_GETPID`, `SYS_GETRANDOM`, `SYS_GETSOCKNAME`, `SYS_GETUID`, `SYS_INOTIFY_ADD_WATCH`, `SYS_INOTIFY_INIT1`, `SYS_INOTIFY_RM_WATCH`, `SYS_IOCTL`, `SYS_KILL`, `SYS_LISTEN`, `SYS_LSEEK`, `SYS_MADVISE`, `SYS_MEMFD_CREATE`, `SYS_MINCORE`, `SYS_MKDIR`, `SYS_MMAP`, `SYS_MPROTECT`, `SYS_MUNMAP`, `SYS_NANOSLEEP`, `SYS_OPEN`, `SYS_OPENAT`, `SYS_PIPE`, `SYS_POLL`, `SYS_PREAD64`, `SYS_PTRACE`, `SYS_PWRITE64`, `SYS_READ`, `SYS_READLINK`, `SYS_RECVFROM`, `SYS_RECVMSG`, `SYS_RENAME`, `SYS_RMDIR`, `SYS_RT_SIGACTION`, `SYS_SENDMSG`, `SYS_SENDTO`, `SYS_SETSOCKOPT`, `SYS_SET_TID_ADDRESS`, `SYS_SOCKET`, `SYS_SOCKETPAIR`, `SYS_STATX`, `SYS_SYMLINK`, `SYS_TIME`, `SYS_UNLINK`, `SYS_UTIMENSAT`, `SYS_WAIT4`, `SYS_WRITE`, `linux_syscall`, `mmap_fd`, `sys_accept`, `sys_openat`
- `lib/win32_stubs.w` (16 names): `CloseHandle`, `CreateFileA`, `CreatePipe`, `CreateProcessA`, `FindClose`, `FindFirstFileA`, `FindNextFileA`, `GetExitCodeProcess`, `GetStdHandle`, `PeekNamedPipe`, `SetHandleInformation`, `TerminateProcess`, `WaitForSingleObject`, `os_windows`, `win_callback`, `win_crash_filter_install`
- `code_generator/integer.w` (14 names): `load_i`, `load_int`, `load_int16`, `load_int32`, `load_int64`, `load_int8`, `load_ptr`, `save_i`, `save_int`, `save_int16`, `save_int32`, `save_int64`, `save_int8`, `save_ptr`

</details>

<details>
<summary>Names reserved by the on-demand runtimes (x86)</summary>

- `lib/lib.w` (66 names): `GETCHAR_BUF_CAPACITY`, `GETCHAR_EOF`, `GETCHAR_MAX_FD`, `GETCHAR_READ_ERROR`, `_main`, `atoi`, `cstr_invalid_utf8`, `cstr_utf8_length_or_die`, `ends_with`, `environ_ptr`, `file_size`, `from_hex`, `getchar`, `getchar_buf_addr`, `getchar_checked`, `getchar_kernel_pos`, `getchar_limit`, `getchar_pos`, `getchar_reset`, `getchar_seek`, `getchar_unbuffered`, `getchar_unbuffered_checked`, `hex`, `hex_word`, `intstrlen`, `ip4_from_string`, `itoa`, `load_word`, `open_or_create`, `print`, `print2`, `print_char0`, `print_color`, `print_color_bg`, `print_error`, `print_hex`, `print_hex0`, `print_int`, `print_int0`, `print_int_v1`, `print_n`, `print_string`, `print_string0`, `print_words`, `println`, `println2`, `put_char`, `put_error`, `putc`, `reverse`, `reverse_n`, `save_word`, `starts_with`, `str_from_cstr`, `str_replace`, `strappend`, `strclone`, `strcmp`, `strcpy`, `strjoin`, `strlen`, `strncpy`, `translate_syscall_failure`, `utf8_scan`, `verbosity`, `write_string`
- `structures/prelude.w` (3 names, plus 20 `__`-prefixed): `input`, `ints`, `read_all`
- `structures/string.w` (14 names, plus 12 `__`-prefixed): `string_append`, `string_append_bytes`, `string_append_char`, `string_append_int`, `string_append_string`, `string_builder`, `string_builder_to_string`, `string_clear`, `string_equals`, `string_free`, `string_from`, `string_new`, `string_new_sized`, `string_reserve`
- `structures/w_dynamic.w` (1 name, plus 26 `__`-prefixed): `print_var`
- `lib/assert.w` (11 names): `assert1`, `assert_bytes_equal`, `assert_contains`, `assert_equal`, `assert_equal_hex`, `assert_has`, `assert_lacks`, `assert_strings_equal`, `assert_substring`, `assert_text`, `asserts`
- `lib/hex.w` (10 names): `hex_bytes`, `hex_decode`, `hex_decode_char`, `hex_decode_into`, `hex_decode_loose`, `hex_digit`, `hex_digit_upper`, `hex_encode`, `hex_fixed`, `hex_put_byte`
- `lib/__arch__/x86/context.w` (3 names): `print_registers`, `print_stack`, `register_context`

</details>

## Known divergences

Current behaviour that is surprising, contradicts a document, or is
arguably a bug. This reference does not change the compiler; each row
records what happens today.

| # | Divergence | Status |
|---|---|---|
| 1 | README's language snapshot lists "relational (with chaining)", but comparisons do not chain: `3 > 2 > 1` is 0. | README wording to be fixed. |
| 2 | `-2147483648` is +2147483648 on 64-bit targets, and decimal literals from 2147483648 to 4294967295 wrap negative (`2166136261` is -2128831035 even on x64). | Both now warn, like hex literals with bit 31 set; the values stay 32-bit because the 32-bit self-host defines literal semantics. Correct 64-bit values wait for typed literals (type_system_p0 milestone 1). |
| 3 | Numeric literal tokens accept trailing letters and `_`, and the decimal decoder treats them as digits: `1_000` is 57000, `0o17` is 6317, `12abc` is 17451 and `0b1_0` is 98. Hex skips non-hex characters, so `0x7FFF_FFFF` happens to work. | Should be a lexical error. |
| 4 | (Fixed) `cast(T, e)` to a narrower integer type used not to truncate or extend the value in a register (`cast(uint8, -1) + 0 == -1`), so `x < cast(uint32, -1)` was false for a `uint32 x` on x64. It now narrows as C does (`tests/cast_narrow_test.w`). | Fixed |
| 5 | `cast(T*, p)` removes `const` silently; type_system_p0 milestone 2 says it must not. | |
| 6 | `T*` → `const T*` warns; type_system_p0 milestone 6 says it is implicit. | |
| 7 | `int` → `enum` only warns; type_system_p0 milestone 10 says it needs a cast. Enumerators are global names, not `color.red`. | #532 |
| 8 | `bool b = n` for a non-constant `int` crashes the program. | #525 |
| 9 | A struct store whose size is not a multiple of the word overwrites the bytes after it (`s[0] = v` for a 5-byte struct corrupts `s[1]`). | #524 |
| 10 | `true`, `false`, `__word_size__` and `__target_isa__` can be declared as names, but every use still reads the built-in, and a function of that name crashes. | |
| 11 | Global constant expressions are checked in 32-bit arithmetic even on 64-bit targets, but the same expressions in a function body wrap at the word width without a diagnostic. | |
| 12 | A program that uses `println` cannot define `input`, `ints`, `read_all` or any `lib/lib.w` name, while a program without it can. | Module privacy is missing (fundamentals audit). A `namespace` block avoids the collision (`app.input`); privacy is stage 2 of [namespaces.md](projects/namespaces.md). |
| 13 | Redeclaring a local in the same block is silently accepted. | |
| 14 | `uint32` comparisons differ by target, because `uint32` is the unsigned word on x86 but a zero-extended sub-word type on x64. | Documented in [type_system_p0.md](projects/type_system_p0.md#unsigned-operations). |
| 15 | Division by zero and `INT_MIN / -1` trap on the x86 family but return a value on arm64. | |
