# Experimental ownership and borrowing checks

The compiler accepts `--safe` on Linux x86/x64/ARM64, Windows x64 (`win64`)
and macOS ARM64 (`arm64_darwin`):

```sh
./bin/wv2 --safe app.w -o app
./bin/wv2 check --json --safe app.w
```

This is a bounded subset whose only concurrency is the audited
[spawn/join API](#thread-transfer-and-spawnjoin) with its
[guarded mutexes and atomics](#synchronization-guarded-mutexes-and-atomics), tracked by
[issue #644](https://github.com/reardan/w/issues/644). It does not make arbitrary
legacy W code memory-safe. Unsupported operations produce errors. The broader
design, including richer aggregates and broader lifetime contracts, is
tracked in the [ownership and borrowing roadmap](safe_mode_roadmap.md).
Library code already compiled under `--safe`, and the friction met porting
it, is recorded in [safe mode adoption](safe_mode_adoption.md).

## Pointer contracts

| Type | Meaning |
| --- | --- |
| `own T*` | A non-null, uniquely owned allocation; assignment, arguments and return transfer ownership. |
| `optown T*`, `optown[a,b] Record*` | An optional unique owner; zero is absence, and a present value transfers and drops like `own`. |
| `own[a,b] Record*` | A unique allocation carrying borrowed fields; labels bind their external data groups. |
| `ref T*` | A non-null shared borrow; readers may coexist. |
| `refmut T*` | A non-null exclusive borrow; other access to the backing storage is suspended while it is live. |
| `optref T*`, `optrefmut T*` | An optional shared/exclusive borrow; dereference requires a presence check. |
| `ref T[]` | An immutable checked slice with an inline descriptor and a borrowed data lifetime. |
| `refmut T[]` | An exclusive checked slice with writable elements and an inline descriptor. |
| `ref[a] Record` | An inline struct value whose shared-reference fields borrow for one named lifetime. |
| `refmut[a] Record` | An inline exclusive borrowed struct; copies are reborrows of its one lifetime group. |
| `T*` | A legacy raw pointer; checked code may access it inside an explicit `unsafe:` block. |

Qualifiers are contextual: existing identifiers named `own`, `optown`, `ref`, `refmut`,
`optref` or `optrefmut`
retain their meaning. Type aliases preserve qualifiers. A checked pointer has
the same size and calling convention as a raw pointer. The pointee must be
sized and contain no references, raw pointers, unions or containers, except
for the explicitly supported aggregate forms below. Owned-field partial moves follow the initialization rules below; checked
pointers stored in globals remain rejected.

```w
int read_value(ref int* p):
	return *p

own int* make_value(int value):
	own int* p = new int
	*p = value
	return p

int main():
	own int* p = make_value(7)
	ref int* r = p
	int value = read_value(r)
	# r's last use is above; p can now move.
	q := p
	return *q - value
```

`new T` zero-initializes its allocation and traps on allocation failure. It
must initialize an owner in checked code. Owners and references require
initializers. Checked references cannot be null or fabricated by casts, pointer
arithmetic, raw-pointer conversion or an integer. Explicit optional references
use `optref` or `optrefmut`, described below; ordinary references remain non-null.

An owner's declaration, move and destruction have the same meaning without
`--safe`. Any function that uses a checked type is analyzed, together with its
called implementations. Removing the flag does not permit copying an owner,
using a moved owner or mutating a live shared borrow. Unannotated legacy
functions retain their existing behavior by default. Application semantic
records are retained before parsing, so a later imported ownership contract
cannot erase earlier binding identities.

### Optional owners

`optown T*` uses one pointer word and zero for absence. It must be explicitly
initialized with zero, new storage or an ownership transfer. Ordinary `own`
remains non-null. A named optional owner may be tested directly, with `!`,
or against zero; dereference, field access and conversion to non-null `own`
or `ref`/`refmut` require a proven-present value. New storage is known present;
nullable call results require a test. Joins, loops and replacement invalidate
stale presence evidence.

Copy-looking assignment, arguments and returns transfer an optional owner,
including an absent one: the source becomes moved and cannot be read or tested.
The destination retains the value's presence state. Reassignment evaluates the
replacement once, clears a transferred source slot, destroys any previous
payload and installs the replacement. Assigning zero ends ownership and its
external loans; existing independently extracted borrows still prevent a
conflicting destruction. Cleanup skips absent or moved slots on every supported
exit. No tag word, allocation or reference count is added to this representation.

Owned records may contain optional owner fields. Complete constructors must
supply those fields explicitly, including zero for absence. Extract an optional
child into a named owner before testing it; projected fields have no presence
refinement. Nested projection through an unproven optional child is rejected.
Partial moves and replacement use the same tracked field paths and recursive
conditional destruction as non-null owners. `optown[a,b] Record*` carries the
same external lifetime groups as its non-null counterpart. A proven-absent
transfer carries no external loans, even when the binding previously held a
borrowed payload. Imports, concrete generics and quantified callbacks preserve
the optional/required distinction.

Optional inline borrowed-record wrappers and optional checked slices remain
unsupported. Admitting them would require a separate representation and
construction contract; the pointer-sized optional contracts above do not
imply optional inline values.

## Lifetimes and calls

A shared or mutable reference can borrow a named owner, another reference, or
an initialized stack place (`ref int* r = &value`). A reborrow suspends
conflicting access through its parent until the child reference's last use.
Nonoptional reference bindings cannot be reassigned. Optional reference
bindings support replacement as described below.

Reference liveness follows branches and loop backedges. Ownership state must
be valid on every incoming path where a value is used. An early return does
not contaminate the state of a continuing branch. Field and index projections
conservatively borrow their whole backing value; this release does not prove
that different fields or indices are disjoint.

Function parameters express the call contract: `own` consumes an allocation,
`ref` reads it, and `refmut` may mutate it. A function returning an unannotated
`ref` or `refmut` must have exactly one borrowed parameter (`ref`, `refmut`, or a
slice). Its result borrows from that parameter's backing storage. This
signature rule supplies an implicit lifetime contract; scalar and owned
parameters do not contribute a lifetime. A mutable result requires a
`refmut` parameter. The body must return a reference with that provenance on
every normal path: returning a local, an owned parameter, or a fresh owner
is rejected even when its type matches.

```w
ref int* view(ref int* p):
	return p

int main():
	own int* p = new int
	*p = 7
	ref int* r = view(p)
	int value = *r
	# The returned borrow ends at its last use above.
	own int* q = p
	return *q - value
```

Returned references can select fields or array elements, pass through nested
calls, and reborrow references. Callers retain the original backing storage
and reborrow ancestry, so a live result prevents conflicting access, moves,
replacement or destruction. Projections still borrow the whole backing
value. Bind a result before dereferencing it; direct dereference of a call
result remains unsupported. Nonoptional references cannot be reassigned or fabricated
from a temporary owner. Multiple borrowed inputs require the named lifetime
contracts described below. Returned slices use the explicit checked slice
type described under arrays and slices.
Borrow initialization cannot interchange slice and scalar-reference
representations, even when ordinary warnings are nonfatal.
Buffer metadata (`.length` and `.data`) cannot be borrowed: a slice descriptor
can be local even when its elements outlive the function, and mutable access
to length metadata could invalidate bounds checks. Reading `.length` as a
scalar and borrowing slice elements remain supported. Ordinary struct fields
named `length` follow the usual field-borrow rules.

### Named lifetime contracts

Annotate a reference with `ref[a] T*` or `refmut[a] T*` to name its lifetime
relationship within a function signature. Without an outlives clause, the result's label must occur on
at least one borrowed input. The result may borrow from any input with that
label, and the caller conservatively keeps **all** those inputs borrowed
until the result's last use. Inputs with other labels do not contribute to
the result's lifetime.

```w
ref[a] int* choose(ref[a] int* left, ref[a] int* right, int first):
	if first: return left
	return right

int main():
	own int* left = new int
	own int* right = new int
	*left = 7
	*right = 9
	ref int* selected = choose(left, right, 1)
	int value = *selected
	# Both owners can be changed after the selected view's last use.
	*right = 10
	return value - 7
```

Moving, replacing or mutating either owner before `*selected` is read fails,
even when a particular call's scalar argument makes its result predictable.
A named mutable result requires every input sharing its result label to be
`refmut`; a shared input cannot supply exclusive access. A body returning
an input with another label, an owned parameter or local storage fails.

Labels are compile-time contracts and do not change pointer size or calling
convention. They are local to each signature: a forward declaration can
rename labels if it preserves the same relationships between result and
parameters. Aliases preserve labels. Annotating a local reference does not
extend its backing storage's lifetime. Ordinary references stay non-null;
`own` does not take a lifetime label.

### Explicit outlives clauses

Direct and concrete generic function signatures may add `where a > b` after the parameter list.
The clause says lifetime `a` outlives `b`; it permits a result labeled `b`
to borrow from an input labeled `a`. Separate multiple relationships with
commas. Relationships are transitive, and every label must occur on a borrowed
parameter or result. A result-only label is valid when an input outlives it.

```w
ref[shorter] int* shorten(ref[longer] int* value) where longer > shorter:
	return value

ref[c] int* choose_shorter(ref[a] int* left, ref[b] int* right, int first) where a > b, b > c:
	if first: return left
	return right
```

The caller retains **all** possible backing inputs whose labels outlive the
result, including transitive predecessors, until the result's last use.
The body cannot return an unrelated input or local storage. Mutable results
still require every contributing input to be mutable; the clause does not
change pointee types or permit mutation through shared references. Slices,
optional references and the existing single-group borrowed records use the
same result-provenance rule.

Forward declarations may consistently rename labels, reorder clauses and
add redundant transitive edges. The normalized relationship between signature
positions must agree, including on unused and later declarations. Self-edges
are redundant; cycles require both directions and do not extend any actual
storage lifetime. Contracts apply with or without `--safe`.

Direct functions and concrete generic specializations support at most ten
parameters. For example:

```w
ref[b] T* generic_shorten[T](ref[a] T* value) where a > b:
	return value
```

Explicit calls (`generic_shorten[int](input)`) and calls inferred from a typed
checked reference (`generic_shorten(input)`) preserve the same contract. An
untyped address expression alone does not infer `T`; use a named checked
reference or explicit type arguments. Each instantiated body and its retained
call signature must agree, including through aliases, imports and recursion.
Unused generic templates retain the ordinary deferred-instantiation behavior.
Explicit generic specializations also accept borrowed record and slice
arguments/results. Signatures can use `ref[a,b] T`, `refmut[a] T` or
`ref[a] T[]`, and an explicit type argument can itself be a checked aggregate
or an alias. Concrete fields, labels, ownership effects and the ordinary
aggregate calling convention are preserved; the specialized body is checked
against that concrete contract. For example:

```w
ref[a] T[] tail[T](ref[a] T[] values, int start):
	return values[start:]
```

Pass a checked slice for a subrange expression; raw-array slicing retains its
existing restriction. Complete construction, presence checks, lifetime groups,
return reservations and mutable reborrow rules apply as for direct calls.
Inferred whole-parameter calls such as `echo(value)` where `T echo[T](T value)`
now preserve checked aggregate arguments and return their concrete layouts.
The retained emitter reserves the result buffer before evaluating arguments,
compacts nested argument temporaries, and reuses signatures across nested calls.
The streaming emitter retains its explicit-type-argument requirement for aggregate
results. Inference also inverts `ref[a,b] T`, `refmut[a] T` and `ref[a] T[]`
parameters. Borrowed records supply their plain template and checked slices
or fixed arrays supply their element type. The concrete signature rechecks
qualifiers, group arity, outlives relationships and argument conflicts. A bare
`T` parameter retains the entire checked type instead of stripping its wrapper.
Checked generic method calls support both `receiver.function[T](...)` and
`receiver.function(...)`. The receiver is the first argument of the specialized
call, evaluated once before the remaining arguments. Record-prefixed definitions
retain precedence; see [generic methods](generics.md#generic-method-calls).

Check mode keeps its synthetic `int` instantiation for unused scalar, pointer
and slice templates. A bare `ref T` or `refmut T` constraint requires a record,
so an unused template with that constraint waits for concrete specialization
instead of being checked against an invalid `int` substitute. Every used
specialization is checked. Runtime representation, allocation and destruction
order are unchanged.

### Shared-reference structs

A struct may declare scalar fields and shared pointer fields bearing one
common lifetime label. `ref[a] Record` binds that group at each use site;
it is an inline value with the ordinary struct layout, not a pointer to the
record. Complete construction is required:

```w
struct Tagged:
	ref[item] int* value
	int tag

ref[a] Tagged tagged(ref[a] int* value):
	return Tagged(value, 7)

ref[a] int* contents(ref[a] Tagged item):
	return item.value
```

Copies and returned values preserve the borrowed data's lifetime. If several
fields borrow different values, the checker conservatively keeps every value
borrowed for every extracted reference. Earlier constructor arguments remain
borrowed while later arguments evaluate. Positional and named constructors
must initialize each field exactly once; null references and omitted fields
fail.

Shared-reference fields can be extracted from named values or returned
temporaries. Addresses of the inline record's fields cannot escape: its
local storage has a different lifetime from the data its references borrow.
Checked slice fields (`ref[item] T[]`) use the same group and copy their
inline descriptors. Bind an extracted slice before indexing it; direct
`record.values[0]` is not yet supported. Field mutation, wrapper reassignment, unqualified record
storage, heap construction and mutable-reference fields remain unsupported in
this shared form. Nested wrappers and independent groups are described below.

### Mutable-reference structs

`refmut[a] Record` extends the inline record form to mutable-reference fields.
Its template may contain scalars, shared pointers, mutable pointers and shared
checked slices, all reference fields using one common named group:

```w
struct ExclusiveView:
	refmut[field] int* item
	int amount

refmut[a] ExclusiveView exclusive_view(refmut[a] int* value):
	return ExclusiveView(value, 3)

void increase(refmut ExclusiveView view):
	int amount = view.amount
	refmut int* item = view.item
	*item += amount
```

Construction supplies every field and reserves each earlier reference while
later arguments evaluate. Copying, passing or returning the wrapper creates
a reborrow: the parent is suspended while a conflicting child remains live.
The checker conservatively borrows the entire lifetime group, so different
fields do not provide disjoint mutable access. Shared fields cannot become
mutable references. An extracted field view keeps the group's backing values
alive, independently of the wrapper's inline descriptor storage.

Scalar metadata may be changed. Reference-field replacement, wrapper
reassignment, descriptor-field addresses, mixed owned/borrowed
fields and partial moves remain rejected for these borrowed wrappers. Nullable
reference fields follow the explicit construction rules below. Independent groups use the explicit
multi-label form described below.

### Nested borrowed structs

A borrowed field may itself be an inline borrowed record:

```w
struct Cell:
	ref[item] int* value
	int tag

struct View:
	ref[group] Cell cell
	int tag

ref[a] View make_view(ref[a] int* value):
	return View(Cell(value, 3), 5)
```

The nested wrapper renames its inner group into the enclosing group. Here
`Cell` owns the label `item`, its field in `View` uses `group`, and `ref[a] View`
binds that outer group to `a`. Fields sharing a template label remain one
conservative group. Multiple labels introduce independent groups as below.

Construct every field at every level. Copies, imported functions, returned
records and quantified callbacks preserve the complete union of backing roots
and reborrow parents. `view.cell.value` can initialize a reference, and
`view.cell.tag` reads inline scalar metadata. Bind an extracted pointer or
slice before dereferencing or indexing it. Nested descriptor-field addresses
cannot escape, including addresses of scalar metadata.

Shared wrappers admit shared nested wrappers. Mutable wrappers additionally
admit mutable nested wrappers; a shared outer value cannot expose exclusive
inner access. Extracting any view conservatively keeps the whole enclosing
group borrowed, including sibling fields. Mutable scalar metadata projection
uses the containing place; it does not create a new exclusive data borrow
merely to read metadata. Reference-field replacement and wrapper reassignment
remain rejected.

Nested shapes are bounded to depth 32 and 256 expanded record nodes. Cyclic
or larger shapes fail validation. Plain unwrapped nested records, optional
fields and mixed ownership remain unsupported. Layout and calling conventions
are unchanged; nesting introduces no
runtime allocation or destructor.

### Independent aggregate lifetime groups

A borrowed record may declare several groups. Bind them with `ref[a,b] Record`
or `refmut[a,b] Record`, in the order their labels first occur in the template's
fields:

```w
struct Pair:
	refmut[left] int* first
	refmut[right] int* second

refmut[a] int* first(refmut[a,b] Pair pair):
	return pair.first

int main():
	int x = 3
	int y = 4
	refmut[a,b] Pair pair = Pair(&x, &y)
	refmut int* p = first(pair)
	y = 9
	*p = 5
	return x + y - 14
```

The result keeps only the first group's origins alive. Returning `pair.second`
under this contract fails checking. Borrowing both fields through the same
mutable wrapper permits disjoint access; fields with the same template label
still retain their combined origins. Whole-record use reserves all groups.
A wrapper that remains live for later whole-value use can therefore keep every
group borrowed, even after one field has been extracted.

Nested annotations map the inner template's groups into the containing
record. For example, a field `ref[x,y] Pair pair` contributes `x` and `y` to
its enclosing template; `ref[x,x] Pair pair` deliberately combines both into
one enclosing group. Renaming at a use site does not change field layout or
component identity. Repeated labels in a function contract constrain every
corresponding input/output position; the caller retains all possible origins.

Every multi-group wrapper needs exactly one explicit label per template group.
The one-group form retains its existing omitted-label inference. Pointer and
slice types still take one label. Quantified signatures and explicit
outlives clauses retain their ten-parameter limit. Checked contracts allow at
most 32 expanded slots, counting one for each aggregate group and one for each
other parameter or result. Outlives clauses,
forward declarations and quantified callbacks use these expanded positions.
Each borrowed result component must derive from its permitted input components.

Construction evaluates each field once, preserving argument reservations.
Copies, control-flow joins, calls and returns retain every origin and ancestor
within each group. Mixed owners and direct field replacement are described
below. Borrowed wrapper reassignment remains a separate requirement.
There is no new runtime representation or allocation for group metadata.

### Owned structs

An owner can contain other owners. The struct must contain pointer-free
fields and `own T*` fields whose pointees recursively meet the same rule.
Audited buffer and byte-string owners are also permitted as fields.

```w
struct Pair:
	own int* first
	own int* second
	int tag

own Pair* make_pair():
	own int* first = new int
	own int* second = new int
	*first = 7
	*second = 9
	return new Pair(first, second, 3)
```

Each constructor must initialize every field once. Moving an owner argument
clears its source slot immediately; later arguments cannot read the moved
allocation. They may reinitialize the source binding with a new owner. Bare
`new Pair`, missing fields, null owners and raw `Pair` value copies fail.
Whole owners can move through bindings, calls and returns. Replacement
evaluates the new value, destroys the old value, then installs the new one.
Destruction recursively drops owned fields in reverse declaration order,
then frees the containing allocation. Moved source slots are skipped.

Borrowing a child owner borrows the whole containing owner. `ref Pair*` and
`refmut Pair*` parameters can lend child payloads; a shared parent cannot
supply an exclusive child borrow. Partial field moves and owner-field
assignment remain rejected. Recursive ownership type cycles are not supported.
Borrowed fields use the labeled form below. Allocation failure
and other traps terminate the process; cleanup during termination is not
promised.

Owned type graphs are bounded to depth 32 and at most 256 allocation nodes
per expanded destructor. Larger graphs produce errors instead of unbounded
compiler work.

### Owners carrying borrowed fields

`own[a,b] Record*` owns its allocation and retains the borrowed data named by
its field groups. Each label binds one template group, ordered by first
occurrence, just as for borrowed records. Even a one-group mixed owner must
supply its label explicitly. Its fields may be plain values, supported owned
children, shared/exclusive pointers, shared slices or nested borrowed records. An owned
child with borrowed data carries its own mapped labels.

```w
struct StoredView:
	own int* stored
	ref[item] int* item
	ref[data] int[] data

own[a,b] StoredView* store(ref[a] int* item, ref[b] int[] data):
	return new StoredView(new int, item, data)

ref[b] int[] take_data(own[a,b] StoredView* view):
	return view.data
```

Construction initializes every field once, moves owned arguments, and reserves
earlier borrowed data while evaluating later arguments. The owner moves through
bindings, direct/generic/quantified calls and returns; each external component
keeps its origins and reborrow parents. Every returned component must satisfy
the declared input contract. Local data cannot escape inside a returned owner.
A live owner prevents writes or invalidation of its shared data and reserves
exclusive groups against other reads too.

`take_data` consumes and destroys the descriptor and its owned child, but the
returned slice keeps the external data alive. Its inline descriptor is copied
before cleanup. By contrast, borrowing `view.stored` keeps the owner's allocation
alive and cannot be returned under an external-data label. Labels never stand
for the descriptor allocation. The same separation holds through nested owned
children, imports and aliases.

Whole-binding replacement drops the old owner exactly once. The checker joins
old and new borrowed origins conservatively, including across loops; replacing
an owner does not necessarily release its old external loans before its last
use. Borrowing an owned child prevents moves and destruction of its containing
allocation; distinct owned children can be borrowed independently as described
below.
Optional borrowed fields, and whole mixed-owner `refmut Record*` views remain rejected
pending their separate implementation gates. Shared whole-owner views are
described below. Raw/unannotated mixed
owner forms, self-reference and checked globals remain rejected too.

The runtime pointer layout, recursive cleanup order, allocation-failure policy
and depth/work bounds are unchanged. Borrowed fields require no extra allocation
or destruction; their component metadata exists only during compilation.

### Exclusive fields in mixed owners

An owner may carry `refmut[group] T*` or `refmut[group] Record` fields. A group
containing any exclusive field retains exclusive access; other groups can remain
shared. Nested owned children map their access kinds into the enclosing groups.
Borrowed exclusive wrappers retain their existing conservative access rules.

```w
struct Editor:
	own int* scratch
	refmut[item] int* item
	ref[context] int* context

own[a,b] Editor* editor(refmut[a] int* item, ref[b] int* context):
	return new Editor(new int, item, context)

refmut[a] int* take_item(own[a,b] Editor* editor):
	return editor.item
```

Moving this owner transfers its exclusive data loans. The move fails if a child
view of an exclusive group remains live: a callee could mutate that data. A
returned mutable field can outlive destruction of its descriptor, but its
contract must come from an exclusive input group. Shared fields cannot be
upgraded, including through aliases, callbacks and shared whole-owner views.

Constructors and calls reserve shared/exclusive groups separately while evaluating
later arguments. Deferred work cannot read or write an exclusive returned group;
it can still read an unrelated shared group. Whole-owner replacement may release
the overwritten loan before evaluating its replacement only when the right-hand
expression does not read the old binding. Child views still prevent conflicting
replacement. A replacement cannot borrow through the old owner or a view derived
from it: that would create a cycle in borrow ancestry. Provenance joins remain
conservative across replacement and loops.

### Replacing an owned field

A direct owned field of a named unique owner can be replaced:

```w
struct Pair:
	own int* first
	own int* second

int main():
	own Pair* pair = new Pair(new int, new int)
	pair.first = new int
	return 0
```

The destination address and replacement are evaluated once. The old field and
its owned descendants are destroyed before the replacement is installed. The
containing allocation stays reserved throughout evaluation, so an argument
cannot consume it and leave a dangling destination. A live borrow of the replaced child or whole owner prevents replacement.
A borrow of a distinct owned sibling can remain live.

Replacing an owned child that carries external references joins its origins
into the enclosing lifetime groups. A group retained by a sibling field remains
reserved. A group belonging only to the replaced field can release its old loan
during evaluation when the replacement does not read the containing owner.
Origins join conservatively across branches and loops. A replacement cannot
borrow its containing allocation or introduce a cycle through a view derived
from that owner.

Replacement through a borrowed receiver, a temporary, or a nested owned-field
receiver remains rejected; direct partial moves are described below.

### Replacing a borrowed field in an owner

A direct `ref` or `refmut` pointer, slice, or borrowed-record field of a named
unique owner can be replaced. Slice and record descriptors are copied by value;
no allocation or destruction is added. The replacement must match the field's
access kind and every lifetime component. Shared references cannot initialize
an exclusive field.

The containing allocation stays reserved during evaluation. New external origins
join the owner's groups, with the same conservative sibling and loop rules as
owned-field replacement. Replacing a shared external pointer does not invalidate
an existing view of its old backing data; that view retains its own lifetime
obligation. A live view of the containing allocation still prevents mutation.
Replacements cannot borrow their containing allocation or create reborrow cycles.
Returned owners and extracted fields must continue to meet their declared input
contracts, including reservations for deferred work.

A checked field can be rebound through a stable unique owning path, including
the nested paths described below. Borrowed receivers and standalone borrowed
wrapper reassignment remain rejected. This restriction prevents a helper from
silently changing a caller's backing-storage obligations through a borrowed
receiver without an effect contract.

### Disjoint owned-child borrows

Distinct owned children have separate checked allocation identities:

```w
refmut int* first = pair.first
refmut int* second = pair.second
*first = 7
*second = 8
```

A live child view blocks a whole-parent move, replacement, borrow, or destruction
when the accesses conflict. Reborrowing the same child conflicts too. A child can
be replaced while a distinct sibling is borrowed; the containing allocation
remains reserved during replacement evaluation.

Projection preserves all possible roots through aliases, calls, branch joins
and nested named child views. Inside a function, an owned-child projection from
a borrowed parameter can be returned under that parameter's lifetime. At call
sites, the declared result contract remains conservative about which child a
helper selects. A local or consumed owner's child cannot escape under an
unrelated borrowed-input label.

Known owned-child and pointer-free scalar fields have disjoint identities.
Uncertain array indices retain overlap within their containing array. Expansion is
bounded to 32 levels and 256 children per binding; a projection beyond the bound
keeps its containing root. This fallback may reject a disjoint access but never
assumes it is independent. Partial moves require an explicit tracked child
identity and follow the initialization rules below.

### Disjoint scalar fields and plain record values

Known scalar fields, nested pointer-free records and distinct array fields have
separate storage identities too. A borrow of `pair.first` can coexist with a
write or mutable borrow of `pair.second`. Whole-record access still overlaps
both. Two indices into the same array remain conservative even when their
source expressions differ; distinct array fields can be borrowed separately.

Pointer-free record value constructors are checked for complete initialization,
duplicate fields and nominal type agreement. Fields evaluate once in source
order, including named arguments. The same rules cover stack records, nested
record values and returned records. Their ordinary by-value representation is
unchanged. Raw-pointer or borrowed fields require their existing checked wrapper
contracts; this plain-value form cannot bypass those contracts.

Field projection preserves every possible root after aliases and control-flow
joins. Returned field references may use their borrowed parameter's contract;
callers still retain the whole input group unless a more precise contract is
available. Bounded path expansion falls back to the containing root, and partial
moves still apply only to tracked owned fields.

### Partial moves of owned children

A direct owned child of a named unique owner can be transferred:

```w
own int* first = pair.first
refmut int* second = pair.second
*second = 8
pair.first = first
own Pair* complete = pair
```

Moving a child leaves that field uninitialized. Its initialized siblings and
scalar descriptor fields remain usable. Reading or moving that child again
fails until it is replaced. A whole-owner move, return, or borrow requires all
owned descendants to be initialized on every incoming control-flow path.
Reinitializing the moved field restores its subtree; whole-owner replacement
restores all children. Branch and loop joins retain possible moved states.

The emitter clears exactly the transferred child slot while preserving its
value. Recursive cleanup already skips null slots, so scope exit, early return,
break, continue, parent replacement and destruction drop only the remaining
children. No runtime ownership table or allocation is added. Field replacement
reserves the destination allocation while allowing transfers between its child
slots, including self-replacement. Consuming the parent during RHS evaluation
still fails because it would invalidate that saved address.

Transfers retain mixed-child external lifetime groups and access kinds. Reading
external data through a moved child's old path fails, including nested
projections. Whole-owner provenance remains conservative: moving one child does
not discard backing-storage obligations retained by the parent metadata.

Transfers support direct children and stable nested ownership paths rooted in
named unique owners. Borrowed receivers, effectful receivers, uncertain indices
and untracked paths cannot transfer ownership. Broader replacement forms remain
required under #695.

### Nested owned-child transfers

`own int* item = outer.left.first` transfers a nested owned child when every
intermediate receiver is owned and the chain starts at a named unique owner.
The checker tracks the selected path and every ancestor. Initialized siblings
remain usable; moving or borrowing any entire ancestor requires all of its
owned descendants to be initialized. Passing a partially moved child to a
helper is rejected even when the helper would otherwise accept that type.

The emitter preserves the transferred value, recomputes the stable field
address, and clears that slot before cleanup. Only named variables and owned
field projections are admitted in this chain, so address recomputation has no
user effects. Nested constructors, calls, generic transfers, returns and mixed
external lifetime groups preserve the same ownership and cleanup obligations.
A direct replacement of an ancestor restores its subtree. Rebinding a field
through a nested receiver retains its separate replacement gate.

### Shared views of mixed owners

`ref[a] Record*` can borrow a mixed owner whose fields meet the rules above. Helpers can inspect an owner without consuming it:

```w
ref[a] int[] inspect_data(ref[a] StoredView* view):
	return view.data
```

The single view lifetime conservatively retains the descriptor allocation and
all external data groups. Copies, calls, returned views and nested owned-child
projections preserve that union. An extracted field through this shared view
keeps the descriptor alive too, including when the field itself points to
external data. Moving or replacing the owner, or changing any retained backing
data, fails while the extracted view remains live. A direct extraction through
an owning binding can still retain just its external field group.

Shared views cannot lend mutable fields or owned children. Returning the whole
view of a local/consumed owner remains an escape error even if its external data
outlives the call. Mutable and optional whole-owner views follow the rules below. There is no new runtime descriptor,
allocation or cleanup work.

### Mutable views of mixed owners

`refmut[a] Record*` can borrow a mixed owner without consuming it. The view
conservatively retains the descriptor allocation and every external group under
one lifetime. Checked helpers, concrete generics and quantified callbacks may
receive or return that mutable view. Returning a view of a local or consumed
owner remains an escape error.

Scalar fields may be mutated, and owned children or mutable-reference fields
may lend mutable views. Shared fields remain shared even through a mutable
receiver. A shared view cannot be promoted to a mutable view. Shared projections
through nested owned children preserve shared access, so multiple shared views
can coexist; conflicting mutable access remains rejected. Borrowing the whole
mixed owner remains conservative across its external groups.

Field rebinding and partial moves still require a stable unique owning path;
a mutable borrowed receiver does not transfer ownership or replace its stored
lifetime contract. Optional whole-owner views require the presence rules below.
No pointer layout, descriptor, allocation or cleanup representation changes.

### Optional mixed-owner views

`optref Record*` and `optrefmut Record*` use the existing nullable checked-pointer
representation to view a mixed owner. A present view retains the allocation and
all external groups, just like a nonoptional whole-owner view. A proven-absent
view carries no live storage obligation. Copies, assignments, generic calls,
quantified callbacks and returned views preserve the existing optional contract.

A dominating presence check is required before every scalar, owned-child or
borrowed-field projection. Assignments, branch joins and loop edges invalidate
stale presence proofs. Making the optional view absent does not release a field
view that was previously extracted from it; that field view keeps its own
origins and reborrow ancestry. Mutable promotion from shared views, local-owner
escapes and reborrow cycles remain errors.

Optional owners and optional inline borrowed-record wrappers remain rejected.
Nullable reference fields follow the construction rules below. Whole-owner
views reuse the existing nullable pointer and add no allocation, runtime
descriptor or cleanup representation.

### Nullable reference fields

Borrowed records and mixed owners may declare named `optref[group] T*` or
`optrefmut[group] T*` fields with pointer-free pointees. An exclusive field
requires an exclusive borrowed wrapper or an owning record. Every constructor
must still initialize every field explicitly; use `0` to initialize absence.
An absent pointer contributes no backing root. Present pointers preserve the
field's declared lifetime group and ordinary shared/exclusive reservations.

Read a nullable field into a named optional local, then test that local before
dereferencing it. Presence refinement currently tracks named bindings, so a
condition on a projected field does not establish a reusable field proof.
Copies, nested group mapping, checked callbacks and returns retain optionality.
A mutable receiver cannot promote a shared nullable field to exclusive access.

Unique owning paths may replace nullable fields with a compatible view or `0`.
Historical origins remain conservatively joined, and previously extracted views
keep their own backing-storage obligations after replacement. Borrowed-wrapper
field rebinding remains rejected. Optional owners, optional inline record
wrappers and optional slice descriptors require separate representation rules;
this extension uses ordinary nullable pointer fields and adds no drop action.

### Replacement through nested unique owners

A checked field may be replaced through a stable chain of owned fields rooted
in a named unique owner, for example `outer.middle.child = new Child(...)` or
`outer.middle.child.view = data`. Every receiver along the chain must remain
initialized. Calls, indexed receivers and borrowed receivers do not establish
this unique path and remain rejected.

The destination is evaluated once before the right-hand side. Its receiver and
ancestors cannot be moved or destroyed during that evaluation; separate sibling
owners may move. Assigning a moved owned child restores only that child's
initialization state. Siblings that remain moved still prevent a whole-owner
borrow or transfer. Self-assignment transfers and clears the old source slot
before installing the value, with no duplicate destruction.

External lifetime components map through the declared field labels at every
ownership level. Only groups held exclusively by the replaced field may be
suspended during right-hand-side evaluation; siblings at every ancestor retain
their obligations. Incoming and historical origins remain conservatively joined
at the containing owner. Local escapes, incompatible return lifetimes,
self-reference and reborrow cycles remain rejected. This adds no allocation or
new descriptor representation; existing field-assignment lowering handles
recursive and opaque destruction.

### Call checking

Owned returns must transfer an owner on every normal path. Recursion,
forward declarations and imported functions use the same signature contract;
the implementation is checked even without `--safe`. Checked methods and UFCS
calls use the receiver's explicit first-parameter contract and evaluate it
before the remaining arguments. An owned receiver transfers ownership;
shared/mutable receivers borrow with the ordinary call rules.
Forward declarations resolve to a checked implementation and must agree with
its parameter and return contracts.

Direct generic calls check their concrete specialized signature and body.
Scalar and sized-pointer type arguments, including inferred whole-parameter
types, preserve checked qualifiers; an `own` argument transfers exactly once. Pointer-qualified
generic signatures also support named lifetimes:

```w
ref[a] T* generic_view[T](ref[a] T* value):
	return value
```

The result keeps the same backing roots as an ordinary reference-returning
call. Generic syntax does not bypass the checker. Checked slices and borrowed
records retain their concrete layouts and contracts in explicit and inferred
calls, including generic method syntax. Inside a specialization, `new T` and
`new T(arguments)` resolve `T` through its active type substitution. Default
allocation still requires a pointer-free sized value; record construction
checks every concrete field, transfers owners once and preserves borrowed
field lifetimes. Generic records follow the same rules once applied:

```w
struct Box[T]:
	own T* value

struct View[T]:
	ref[a] T* item

own Box[T]* wrap[T](own T* value):
	return new Box[T](value)

ref[x] T* item_of[T](ref[x] View[T] view):
	return view.item
```

`new Box[int](value)` moves `value` into the instance and the owner is
destroyed recursively, `View[int](&n)` builds a borrowed record value whose
group borrows `n`, and `item_of(view)` infers `T` from the instance under its
`ref`/`refmut` wrapper. `new Box[int]` without arguments is rejected like any
default allocation of an owner-bearing record. Function pointers use explicit
quantified contracts; owned callback objects can pair them with an
environment as described below.

### Quantified function pointers

A checked function type binds its lifetime labels explicitly:

```w
type View = fn[a](ref[a] int*) -> ref[a] int*

ref[x] int* view(ref[x] int* value):
	return value

int main():
	View* callback = view
	int value = 7
	ref int* result = callback(&value)
	return *result - 7
```

Each invocation instantiates the contract independently. The result borrows
from the inputs specified by that invocation; storing the function address
does not capture any storage. `fn[]` marks a checked signature without named
lifetimes. Unnamed borrowed results retain sole-input inference. An explicit
`where a > b` clause follows the result type. Every named borrowed slot must
be bound and every binder must be used. Nested function types bind their own
labels independently.

Values use the existing `View*` representation. Locals and parameters may
hold them, ordinary functions may return them, and a returned callable may
be invoked directly. Assignment and argument passing require exact contract
agreement after consistent lifetime renaming, including nested signatures,
mutability, optionality and normalized outlives relations. There is no
function-contract subtyping. The implementation body is checked even when
its address is never called. Forward and imported definitions use the same
rules as direct calls.

Indirect calls preserve argument evaluation order, backing roots, reborrow
parents and owner transfers. An owning argument moves once; owning results
participate in normal replacement and scope cleanup. Checked slices and the
currently supported borrowed records keep their ordinary by-value ABI.

Null, uninitialized, raw or cast-forged callables are rejected, as are raw
escapes, global callable storage and const-qualified callable
forms. These contracts describe ordinary W entry points; generators, kernels,
variadic entry points and unaudited foreign functions cannot become checked
function values. Signatures admit at most ten parameters; nested validation is
bounded to depth 32 and 256 expanded type visits.

### Owned callback environments

An owned record may store quantified function pointers alongside its owned
environment. Construction supplies every field explicitly; default, missing,
null, forged and incompatible callable fields are rejected. A callback object
uses ordinary record syntax rather than an implicit environment or lambda:

```w
struct Environment:
	own int* value

type Invoke = fn[](ref Environment*, int) -> int

struct Callback:
	Invoke* code
	own Environment* environment

int invoke(ref Environment* environment, int extra):
	ref int* value = environment.value
	return *value + extra

own Callback* capture(int number):
	own int* value = new int
	*value = number
	own Environment* environment = new Environment(value)
	return new Callback(invoke, environment)
```

The returned owner can escape its construction scope. Invoke it by borrowing
its environment and passing that borrow to its `code` field. The function
pointer is a static code address and may be copied independently; the
environment remains governed by its own owner or borrow. Lifetime-bearing
results keep the invocation's backing roots, so a live returned view prevents
replacement or destruction of its environment. A shared receiver does not
permit mutation through an incompatible mutable callback contract.

Environment fields may themselves borrow external storage using the existing
named ownership groups. Such a callback cannot outlive those external roots.
Moving a callback transfers its owned environment once; replacing it or leaving
scope, including an early failure return, recursively destroys initialized
owned fields. Moving the environment out leaves the code field readable and
prevents a second destruction of that environment. Replacement of the code
field requires the same quantified contract.

This representation adds no hidden environment allocation or reference count:
the source chooses its ordinary owned records and allocations. Callable fields
do not make a record pointer-free, so zero initialization, unqualified stack
aggregate storage and unchecked copying do not become admissible. Raw function
fields, erased signatures, implicit captures and anonymous lambda syntax are
not part of this storage form.

### Argument effects

Argument evaluation is included in checking: an earlier mutable argument
cannot coexist with a later read of the same storage, including a read or
write hidden inside a nested call. A projected store keeps its destination
borrowed while evaluating the right-hand expression; indexing likewise keeps
the receiver borrowed while evaluating the index. Nested moves, replacement
or mutation of that backing storage are rejected. Reading the same storage
for an update, or replacing an owner in a separate statement, remains valid.

## Optional references

`optref T*` and `optrefmut T*` are nullable shared and mutable references.
They have the same one-pointer representation as `ref T*` and `refmut T*`,
with the integer literal `0` representing absence. Ordinary references remain
non-null. Optional references accept the same named lifetime spelling:
`optref[a] T*` and `optrefmut[a] T*`.

```w
int optional_value(optref int* value):
	if value == 0: return 0
	return *value

optref int* maybe_value(ref int* value, int present):
	if present: return value
	return 0
```

Dereferencing, projecting a field or passing an optional value to a nonoptional
reference parameter requires proof of presence. Initializing with an address or
nonoptional reference establishes that proof. Tests `value`, `!value`,
`value == 0` and `value != 0` refine the appropriate branch, including an early
return and a `while` guard. Short-circuit `&&`/`||` and scalar ternaries preserve
these proofs. Bitwise `&`/`|` do not. Branch joins and loop backedges retain all
possible absence states; an assignment invalidates the previous proof. Compound
tests containing optional assignments conservatively do not establish a final
branch proof.

An initialized optional local can be assigned `0`, a compatible checked pointer,
or a borrowed call result. Origins and reborrow parents conservatively include
all values ever assigned in that function. This can retain a borrow longer than
necessary, but replacement cannot discard a backing-storage obligation. Clearing
a parent does not clear a copied child's borrow. Replacements that create a
reborrow ancestry cycle are rejected. Nonoptional locals, slices and aggregate
wrappers retain their existing reassignment restrictions.

Optional parameters and results use the existing inferred or named lifetime
contracts. Returning `0` is permitted; returning a view of local storage is not.
A returned optional view conservatively borrows every candidate input even when
the callee may choose absence. An unannotated optional result without borrowed inputs may return absence only;
its body still cannot return a view of local or owned storage. Optional slices,
reference fabrication through casts and arbitrary pointer arithmetic remain
unsupported. All these rules apply with or without `--safe`.

## Arrays, slices and control flow

Fixed arrays of pointer-free values are initialized by the existing array
runtime. Array and slice indices retain runtime bounds checks. A slice made
with `array[start:end]` is an immutable shared view in checked code; subviews
retain the original backing storage's lifetime. A slice parameter borrows for
the call. Array storage cannot be copied or returned by value; pass a slice.
Raw `.data` access requires an unsafe boundary.

Use `ref T[]` for a checked slice whose descriptor is stored inline. It can
borrow a fixed array or another checked slice. Functions return these views
using `ref[a] T[]` with the same named lifetime rules as reference returns:

```w
ref[a] int[] view(ref[a] int[] values):
	ref int[] local = values
	return local

int main():
	int[3] values
	values[0] = 7
	ref int[] result = view(values)
	return result[0] - 7
```

Checked descriptors are copied by value into parameters, local storage and
the caller's result buffer. Copying or returning a descriptor does not
allocate or copy the backing elements. The data must outlive every derived
view. Ranges of checked slices also use inline descriptors:
`ref int[] tail = result[1:]`, `result[:]` and `result[0:0]` are supported.
Their bounds are evaluated once, checked at runtime and included in borrow
checking. A bound expression cannot invalidate the data being sliced. Bind
a temporary view before indexing it or reading its length; direct scalar
projections from unnamed temporaries remain rejected.

`refmut T[]` uses the same inline descriptor ABI and borrows the backing
storage exclusively. Its elements may be read and written. A shared reborrow
temporarily freezes mutation until the shared view's last use; a shared slice
cannot be upgraded to a mutable slice. Mutable subranges keep the complete
backing-storage loan, so even nonoverlapping ranges do not establish disjoint
access. Named return contracts, quantified callbacks and explicit/inferred
generic calls preserve the access kind and lifetime. Borrowed mutable records
may contain mutable-slice fields under the existing group rules.

Ordinary `T[]` keeps its legacy pointer-to-descriptor ABI; implicit
mixing with the inline checked representation is rejected. Explicit descriptor
construction, metadata borrowing and reassignment remain unsupported.
Slice elements must be pointer-free sized values. To obtain a
checked subrange of a fixed array, first bind a checked full view; slicing
the array directly still produces the legacy representation.

The supported control flow is blocks, `if`/`else`, `while`, range `for`, scalar
`switch`, `break`, `continue`, returns, short-circuit Boolean expressions and
scalar conditional expressions. Range bounds and step evaluate once in source
order; `continue` reaches the implicit index update. Switch labels retain
their evaluation order and W's no-fallthrough behavior. Checked slices,
audited owned buffers and maps/sets, and checked user cursor protocols
support iteration as described below. Generators, arbitrary `goto`, GPU
operations and legacy container operations remain unsupported. The audited
storage APIs below provide the supported growable-container interface.
Declarations require a lexical block, including inside conditionals and
loops. Executable assembly bodies are rejected.

### Checked slice iteration

`for item in view` and `for int item in view` accept `ref T[]` with scalar
elements. The iterable can be a local, borrowed record field, checked subrange
or a function/generic call. It evaluates exactly once; the loop captures its
inline data/length descriptor by value and copies one element into the loop
variable per iteration. Neither capture nor traversal allocates heap storage.

The checker keeps a synthetic loan for implicit condition and element reads,
so invalidating the backing owner is rejected even when the body never names
the slice. Implicit loop-variable writes also participate in borrow checking.
Nested loops keep independent loans. `continue` advances the cursor; `break`,
return and ordinary completion release the loop's slots and run the existing
lexical defer/owner cleanup for exited scopes. Mutation resumes after the last
possible iterator read, including on a path that immediately breaks.

For a plain record element, `for item in view` infers `ref Record*`;
`for ref Record* item in view` states the same contract explicitly. Each
iteration borrows the stored record at its element stride without copying it.
The reference and any borrowed fields retain the backing slice's origins.
They can be saved or returned subject to the ordinary lifetime contract;
reallocation, clearing and owner transfer are rejected while a saved reference
is live. Record fields cannot be mutated through the shared reference.

A record loop variable becomes initialized only on entry to the body. Reading
it after the loop is rejected because the slice may be empty. Use an optional
reference initialized before the loop when retaining an element across the
loop. Nested loops, subranges, generic calls and lexical defer preserve these
same rules. A reference to a previous element remains valid when the cursor
advances because it points into the nonmutated backing storage.

Mutable checked slices also support direct iteration. Scalar inferred variables
still receive copies; `for ref T* item in view` borrows an element shared, and
`for refmut T* item in view` lends it exclusively. Record elements of a
`refmut T[]` infer `refmut T*`; an explicit `ref T*` requests shared iteration.
The exclusive form requires a mutable slice, and both forms require the exact
element type. The descriptor snapshot and traversal allocate no heap storage.

Exclusive iteration is a lending contract: an element or reborrow must reach
its last use before the next implicit iterator read. Saving an element and
immediately breaking, or returning it under the source lifetime, is allowed;
keeping it live across cursor advancement is rejected conservatively. The
checker does not prove that distinct cursor values designate disjoint elements.
The iterator excludes accesses through other aliases while it is live, and
ordinary shared reborrows temporarily exclude writes through its element.
Nested iteration over independent storage, scoped defer, `continue`, `break`
and `return` preserve these rules. Checked user cursor protocols are described below.
Legacy raw iteration retains its existing behavior outside checked functions.

The mutable iteration contract suite checks and compiles 33 positive/negative
cases on x86/x64 with and without `--safe`, executes accepted programs and
verifies rejected programs leave no binary. Its runtime fixture covers nested
exclusive owned-buffer loops, recursive owned elements, scoped cleanup and
saved references across `break`. Linux optimization variants, required-AST
lowering, ARM64/qemu and Wine execute the fixture; native guards and Memcheck
report balanced cleanup (2,360 allocations/frees, zero errors/leaks per Linux
word size). The fixture also participates in the optimization differential
sweep.

A development-host x64 smoke measurement of 50,000 passes over 1,024 integers
(51.2 million increments) took 0.055 s with exclusive iteration versus 0.070 s
with a checked indexed loop, using five-run medians and default optimization.
The loop's descriptor is captured once per pass; it adds no allocation,
reference counting or per-element ownership transfer. These timings are a
local cost check, not a performance guarantee.

### Owned-storage iteration

`for ref T* item in values` and `for item in values` iterate an audited
`WOwnedBuffer[T]` (see "Generic owned-element buffers") reached through
`own`, `ref` or `refmut`: a local owner, a borrowed parameter or an owned
record field. Each iteration lends one stored element as `ref T*`; ownership
never moves, so no element is dropped by the loop. The container is borrowed
shared once, for the whole loop: the iterable evaluates exactly once and the
loop captures the element array and length by value, without allocation.

The synthetic iterator loan covers the implicit condition and element reads,
so insertion (even with spare capacity), replacement, pop, clear, moving or
replacing the owner, and destruction are rejected while the loop can still
read. A path that has finished with the element and then leaves the loop
(`break`) may mutate, as for slices. Element references retain the
container's origin: one saved in an outer `optref` or returned under the
container's lifetime keeps blocking invalidation until its last use, and a
local container's element cannot escape. Fields are read-only through the
reference, and owned children cannot be moved out of it. Nested loops,
nested owned buffers, `continue`, `break`, `return`, scoped `defer`, imports
and aliases follow the ordinary rules; the loop variable is uninitialized
after a possibly empty loop.

`for refmut T* item in values` lends owned-buffer elements exclusively when
`values` is an owner or an exclusive borrow. Its iterator borrows the whole
container exclusively and uses the lending rule above. A shared container
cannot produce exclusive elements. Element ownership remains in the buffer;
scalar fields and owned children may be mutated through ordinary reborrows,
while moving or replacing owned fields retains the existing unique-owner-path
requirements.

Rejected explicitly: owning loop variables (`own T*`), raw element variables,
mismatched element types, optional containers (test and
bind them first) and owning temporaries such as `for x in make_buffer()`,
which would leave the container without an owner to destroy it.

The runtime fixture iterates owner-valued elements through nested loops with
`break`, `continue`, an early `return` and scoped `defer`, then replaces and
clears the container, and checks the W_DEBUG_ALLOC allocation balance across
x86/x64 optimization variants, Wine and ARM64. Both Linux word sizes also
run the `--ast-required` variant, including the generic function-reference
used for the owned buffer's element destructor.

### Checked cursor protocols and hash iteration

Checked user containers use the ordinary four-function cursor convention:

```w
int Bag_iter_begin(ref Bag* bag)
int Bag_iter_done(ref Bag* bag, int cursor)
int Bag_iter_next(ref Bag* bag, int cursor)
ref[a] Item* Bag_iter_value(ref[a] Bag* bag, int cursor)
```

The value function may instead return a word-sized scalar. All four operations
must take the same nonoptional shared container reference; begin, done and
next return `int`. A reference result borrows from that container's declared
lifetime. Generic containers specialize these functions with the container's
actual type arguments, including multiple arguments and nested applications.
The compiler checks the resolved implementations and signatures of these
implicit calls, including forward declarations, imported aliases and generic
bodies. Raw, owning or exclusive operation parameters, owning/exclusive/raw
results, and a mismatched loop variable fail explicitly. These contracts apply
with and without `--safe`.

A loop evaluates its iterable once and holds a shared backing loan across
begin, done, value and next. Each nested loop has its own cursor. `continue`
advances it; `break` and `return` end its implicit reads. A saved or returned
shared value extends the backing lifetime independently of the loop. The
container must have an owner or be borrowed: an owning call result or bare
allocation needs a named owner before iteration, so ordinary scope cleanup
releases it exactly once on every exit. The cursor is an integer, not a
separately allocated resource; the protocol performs no hidden allocation.
User operations remain responsible for traversal order and termination, but
their checked bodies cannot use an arbitrary cursor to bypass bounds checks.

`for key in map` iterates an audited `WMap[K,V]` or `WSet[K]`, copying each
integral key. `for key, value in map` additionally lends each map value as
`ref V*`, including scalar values. `WKeyedMap[K,V]` uses the same forms and
lends its owned keys as `ref K*`; ownership remains in the map. Explicit
reference variables must be shared. Traversal skips empty and deleted slots;
order is unspecified. Live iterators or saved references block insertion,
replacement, removal, clear and destruction, even with spare capacity.
Mutation resumes after the last possible read. Traversal allocates no
snapshot and scans the table capacity once, with constant stack storage.

`safe_cursor_iteration_test` checks accepted and rejected programs on x86 and
x64, with/without `--safe`, through both check and compile; rejections leave
no binary. Its runtime fixture covers nested loops, every ordinary loop exit,
scoped cleanup and recursively owned keys with debug-allocator balance.

## Checked buffers and byte strings

Import `lib.safe_buffer` for two concrete, opaque owner types:
`own WIntBuffer*` holds word-sized integers and `own WByteString*` holds
bytes. These are distinct from legacy `list[T]` and string-builder values.
Metadata, raw allocation, casts and private runtime helpers are unavailable
to checked callers.

| Operation | Integer buffer | Byte string |
| --- | --- | --- |
| Construct empty owner | `int_buffer_new()` | `byte_string_new()` |
| Length | `int_buffer_length(value)` | `byte_string_length(value)` |
| Push an element | `int_buffer_push(value, element)` | `byte_string_push(value, element)` |
| Indexed read | `int_buffer_get(value, index)` | `byte_string_get(value, index)` |
| Indexed replacement | `int_buffer_set(value, index, element)` | `byte_string_set(value, index, element)` |
| Pop by value | `int_buffer_pop(value)` | `byte_string_pop(value)` |
| Clear | `int_buffer_clear(value)` | `byte_string_clear(value)` |
| Shared view | `int_buffer_view(value)` → `ref int[]` | `byte_string_view(value)` → `ref byte[]` |

Read operations borrow shared; every mutation borrows exclusive access to
the whole container, even when spare capacity would avoid relocation. A
live view prevents push, set, pop, clear, replacement, moves and destruction.
Mutation is available again after the view's last use. Views returned from
other functions or stored in borrowed structs preserve this relationship.
Drop is automatic; there is no public manual-free function.

```w
import lib.safe_buffer

int main():
	own WIntBuffer* values = int_buffer_new()
	int_buffer_push(values, 7)
	ref int[] view = int_buffer_view(values)
	int first = view[0]
	# Moving this push before view[0] would fail the borrow check.
	int_buffer_push(values, 9)
	return first - 7
```

`byte_string_from(view)` copies a `ref byte[]` into a new owner.
`byte_string_append(destination, view)` copies a bounded view onto an
existing string. Ordinary self-append is rejected because the shared view
conflicts with the exclusive destination borrow. Strings have explicit
lengths, preserve embedded NUL bytes and impose no UTF-8 or terminator
invariant. Empty strings and empty views are supported.

Negative or out-of-range indices, empty pop, size overflow and allocation
failure trap. Growth checks arithmetic before allocation and reads only the
initialized prefix. The exact library source is pinned by the compiler;
changed implementations do not inherit its audited contract. The following
sections describe the generic buffers, owned-element containers, maps and
sets; the concurrency section specifies their transfer/share rules.

### Buffers of owned integers

`own WOwnedIntBuffer*` owns its `own int*` elements. Construct it with
`owned_int_buffer_new()`. `owned_int_buffer_push(buffer, owner)` consumes an
owner; `owned_int_buffer_set(buffer, index, owner)` consumes the replacement
and destroys the previous element. `owned_int_buffer_pop(buffer)` transfers
the last owner to the caller and traps on an empty buffer.

`owned_int_buffer_get(buffer, index)` returns a shared `ref int*` tied to the
buffer. Every mutation, move, replacement and destruction is forbidden while
that view remains live. After popping an owner, that allocation is independent
of the buffer and survives its clear, replacement or destruction.
`owned_int_buffer_length` reads the length; `owned_int_buffer_clear` destroys
remaining elements in reverse order. Automatic buffer destruction clears the
elements, frees slot storage, then frees metadata. Owned records may contain
this buffer. Metadata and raw slot helpers remain inaccessible.

This concrete API stores owned integers. Use the generic owned-element
buffers and checked collection APIs below for other element types.

### Checked byte arena

`own WByteArena*` is a separate, opaque arena with compiler-checked reset and
destruction lifetimes. `byte_arena_new()` creates an empty owner.
`byte_arena_copy(arena, source)` copies a `ref byte[]` and returns a shared
view whose lifetime is tied to the arena, independently of the source. The
source may therefore be a local array or temporary view. Empty copies and
embedded NUL bytes are supported; no UTF-8 invariant is imposed.

Copying into the arena requires exclusive access, even when no growth would
occur. A live returned view prevents another copy, `byte_arena_reset`,
`byte_arena_release`, owner movement, replacement or destruction. Reset
retains capacity and resets the used length; release also frees storage.
`byte_arena_length` reports the used byte count. The owner remains usable
after reset or release, and normal owner cleanup frees it automatically.

This API uses ordinary lifetime contracts and audited copying; it does not
trust manual borrow-registration counters in the legacy `lib.arena` API.
Typed arenas, attached budgets and allocation with live views are described
below, and raw/foreign-to-checked conversions under "Audited foreign
boundaries".

### Generic pointer-free buffers

`import lib.safe_vector` provides the distinct checked owner
`own WBuffer[T]*`. `T` may be a sized pointer-free scalar or record without
fixed-array fields. Raw pointers, references, owners, zero-sized elements
and records containing fixed arrays are rejected. Legacy `list[T]` keeps
its existing behavior.

`buffer_new[T]()` creates an empty buffer. `buffer_length[T]`,
`buffer_get[T]` and `buffer_view[T]` borrow it shared; `buffer_push[T]`,
`buffer_set[T]`, `buffer_pop[T]`, `buffer_clear[T]` and
`buffer_view_mut[T]` borrow it exclusively. Explicit method calls such as
`values.buffer_push[int](7)` and module aliases are accepted. Type
arguments are explicit where a concrete buffer specialization cannot
uniquely invert its generic argument shape.

Shared and mutable views are checked inline slices tied to the buffer's
borrow. A live view blocks every exclusive operation, including a push
that would fit spare capacity. Mutation resumes after the last use.
Moving the owner transfers the descriptor and allocation together; its
scope-exit destructor releases both. Metadata is opaque and cannot be
constructed, copied or modified from checked code. Get/set bounds, empty
pop and allocation overflow are fatal checks. Allocation failure currently
traps. Recoverable insertion of owned elements is provided by
`WOwnedBuffer[T]` below.

This is an audited runtime boundary: the compiler binds the accepted API
and destructor to the exact resolved `lib/safe_vector.w` contents. The
runtime uses private raw storage and descriptor construction; checked
callers cannot invoke its private helpers. Explicit contracts have the
same semantics without `--safe`.

Pointer-free buffers are one part of the checked-container APIs in #697.
Owned storage, maps/sets, iteration and recoverable owner insertion have
separate contracts described in this document.

### Generic owned-element buffers

`import lib.safe_owned_vector` provides `own WOwnedBuffer[T]*`, an opaque
container of unique `own T*` elements. `owned_buffer_new[T](maximum)` uses
`-1` for unbounded storage or a nonnegative insertion limit. `T` can contain
other unique owners, fixed arrays and checked callable fields. Recursive
type cycles and externally borrowed fields remain rejected. Nested owned
buffers preserve the generated destructor for each element specialization.

`owned_buffer_push[T]` consumes an element; `owned_buffer_set[T]` consumes
its replacement and destroys the old value recursively. `owned_buffer_pop[T]`
returns ownership. `owned_buffer_clear[T]` and scope-exit destruction release
elements in reverse order. `owned_buffer_get[T]` returns a shared reference
tied to the buffer; a live reference blocks every exclusive operation,
including insertion with spare capacity or an insertion that would fail.
`owned_buffer_length[T]` borrows shared. Element addresses remain private.

`owned_buffer_try_push[T]` consumes the argument and returns `optown T*`:
absence means insertion succeeded, and presence returns the original element
on limit, overflow or allocation failure. A failed growth preserves all
existing elements, length, capacity and storage. The returned owner can be
retried or destroyed by its scope. Bind and handle this result; discarding
an owner-valued call is rejected by the existing checked-call contract.
Infallible push traps on failure; new descriptor allocation and out-of-range
get/set/pop also trap.

The exact resolved runtime implementation is pinned. Private raw slots are
cleared at every transfer, including the failed-insertion return path, and
a per-specialization destructor uses generated recursive owner cleanup.
User code cannot access metadata, forge the destructor or call private
runtime helpers through a checked contract. These guarantees also hold
without `--safe`.

Thread rules see through the sealed descriptor: an owned buffer crosses to
another thread, or is shared with one, exactly when its element type could
(`safe_thread_reason` recurses into `T`). A thread-affine or unshareable
marker anywhere in the element graph is reported under the containing field
path, for example `thread payload field 'items.affinity' is explicitly
thread-affine`.

This supplies the owned sequential-container API in #697. Maps/sets and
checked iteration are described in their own sections.

### Checked generic maps and sets

`lib.safe_hash` supplies opaque `WMap[K, V]` and `WSet[K]` owners. Keys are
`int`, `uint`, `byte`, `char`, `bool`, or enums (including aliases). Map values
are sized, pointer-free scalars or records without fixed arrays. Raw/checked
pointer keys and values, borrowed records, floats as keys, and user hashing or
equality are rejected by this initial closed contract; maps keyed by owned
values with checked user hashing and equality are `WKeyedMap` below.

`map_new[K,V]`/`set_new[K]` construct owners. Length, contains, map get/get-or,
and snapshots borrow shared; set/add, remove and clear require an exclusive
receiver. Replacement copies pointer-free values. Missing `map_get` keys trap;
`map_get_or` copies the fallback. `map_find` returns `optref[a] V*` tied to its
receiver's lifetime and requires a presence check before access. A live result
blocks every invalidating mutation, including insertion with spare capacity.
Mutation resumes after its last use. All metadata stays private; ordinary
`new`, field access and raw container aliases cannot create checked identity.

`map_keys`, `map_values` and `set_values` return owned `WBuffer` snapshots.
Their elements are copies, so they survive clearing or destroying the original.
Range loops over their checked slices and direct checked container iteration
are available. Snapshot order follows the table and has no
stability guarantee. Scope exits, owner replacement and recursive destruction
free the wrapper and table exactly once, including maps nested in owned buffers.

The audited implementation and destructor are source-pinned. Changed/shadowed
runtime sources cannot inherit the contract. Allocation follows the existing
fatal-out-of-memory table policy; recoverable insertion is not claimed for
this API. Legacy `map[K,V]`/`set[K]` retain their raw aliasing semantics.

### Keyed maps with checked user hashing and equality

`import lib.safe_keyed_map` provides `own WKeyedMap[K, V]*`, a map whose keys
are owned values of any type admitted by `own K*` without a lifetime (plain
records, owned record graphs, nested checked storage) and whose values are
sized pointer-free `V`. Hashing and equality are user functions supplied at
construction as checked function values:

```w
type NameHash = fn[](ref Name*) -> int
type NameEqual = fn[](ref Name*, ref Name*) -> int

own WKeyedMap[Name, int]* map = keyed_map_new[Name, int, NameHash, NameEqual](name_hash, name_equal)
```

The compiler requires exactly `fn[](ref K*) -> int` and
`fn[](ref K*, ref K*) -> int` for the specialization's key type: owning,
exclusive, optional, raw or other-key signatures are rejected with `safe:
keyed map operations must be fn[](ref K*) -> int and fn[](ref K*, ref K*) ->
int for its key type`. Both bodies are ordinary checked code, so they can only
read the keys lent to them; checked code has no global or captured path back
to the map, so they cannot re-enter it.

`keyed_map_insert[K, V]` consumes its key and returns `optown K*`: absent when
the key was new, or the argument itself when an equal key is already stored
(the stored key is kept and its value replaced). `keyed_map_take` removes an
entry and returns its key's ownership; `keyed_map_remove` removes and destroys
it; `keyed_map_clear` and scope-exit destruction drop every key recursively.
`keyed_map_length`, `contains`, `get` (trapping on a missing key), `get_or` and
`find` borrow the map shared and take the probe as `ref K*`. `find` returns
`optref[a] V*` tied to the map; a live result blocks insertion (even with
spare capacity), removal, clearing, moving and destruction. Mutation resumes
after its last use.

Memory safety never depends on the user functions being consistent. Every
probe sequence is bounded by the capacity, rehashing reuses stored hashes
without calling user code, and the user code runs only while the map is
consistent, before any slot changes. A nondeterministic hash or an equality
that is never true makes lookups miss or equal keys repeat, as the runtime
fixture's colliding, never-equal map shows; it cannot read freed or
uninitialized storage. Growth and allocation failure trap; recoverable
insertion is not claimed for this API.

The map's metadata, slots, key destructor and the two stored code addresses
are private. Trust binds to the pinned contents of `lib/safe_keyed_map.w` and
its runtime closure: a changed or shadowed copy fails with `runtime
implementation differs`, and private helpers are not checked contracts.
Thread rules recurse into `K`, so a thread-affine key keeps the map on its
thread. Iteration lends stored keys and values shared, as described above.

## Synchronous foreign byte I/O

`import lib.safe_foreign` exposes two audited entry points:

```w
int foreign_read(int descriptor, refmut byte[] destination)
int foreign_write(int descriptor, ref byte[] source)
```

Both calls borrow initialized storage for the duration of the synchronous OS
operation. `foreign_read` requires exclusive access; `foreign_write` permits
shared reads. The wrappers neither retain a pointer nor transfer ownership.
The descriptor remains the caller's responsibility. Results preserve the
underlying byte count, EOF and error behavior, including partial transfers;
callers must check the returned count. Empty slices return zero without
accessing their data pointer or calling the OS, even for an invalid descriptor.

Checked subslices preserve their bounds and backing lifetime across these
calls. Live shared views reject a write into their backing storage; live
exclusive views reject access through another path. After the last use of a
borrow, the owner can be used again. Element conversions require exactly the
same byte type, including when warnings are nonfatal and without `--safe`.
Quantified callback signatures preserve the same mutable/shared contract.

Trust binds to the resolved implementation and the pinned runtime closure.
A changed or shadowed `safe_foreign.w` fails the runtime audit; a user wrapper
with the same spelling receives no special privilege. Foreign adoption,
ownership transfer and assembly contracts are the audited foreign boundaries
below; typed arenas are described above.

Validation: 16 positive/rejection contracts plus implementation-integrity tests
pass on x86/x64 with and without `--safe`. The complete run passes 1,438 ordinary
targets and 1,436 instrumented targets plus six API harnesses, with a COMPLETE
receipt and 3/3 changed compiler lines reached. All 56 distinct architecture/root
checks pass. Linux optimization variants and Wine execute the fixture; three
ARM64 variants cross-compile locally and require runtime CI. Native guard and
Memcheck runs report 30 allocations/frees and zero errors/leaks per Linux target.
Seven alternating compiles of fixed parent `8a3a0c79` measure median 1.66/1.67
seconds and 116,704/116,704 KiB peak RSS. Compiler output and prior checked fixture
bytes are identical. Every tracked W source stayed identical across the rebase
onto the prerequisite's final proof commit. Existing coverage floors pass.

## Command-line arguments

A checked program cannot declare `main(int argc, char** argv)`: the
argument vector is a raw pointer. `import lib.safe_args` supplies the entry
point instead. The module defines `main`, copies each argument into a
checked byte string, and calls the function the program defines:

```w
import lib.safe_args
import lib.safe_buffer
import lib.safe_owned_vector

int safe_main(ref WArgs* args):
	# Entry 0 is the program name.
	for i in range(1, owned_buffer_length(args)):
		ref byte[] text = byte_string_view(owned_buffer_get(args, i))
		for j in range(text.length): put_char(text[j])
		put_char('\n')
	return 0
```

`WArgs` is `WOwnedBuffer[WByteString]`: one byte string per argument, with
the bytes the process received, no terminator and no encoding guarantee. The
arguments are lent for the duration of the call. `safe_main` can read them
and copy what it keeps; it cannot add, remove or take them. Its result is
the exit status. The program contains no `unsafe:` block for any of this.

`safe_main` must have exactly this contract. A definition that takes
ownership, a mutable or optional borrow, another type or no parameter is
rejected with `safe: definition disagrees with its audited declaration`,
with or without `--safe`, wherever the import stands in the file. A program
that imports `lib.safe_args` cannot define `main` (`symbol redefined:
'main'`) or call it (`safe: runtime call has no audited ownership
contract`), and one that does not define `safe_main` does not build
(`function 'safe_main' is declared but never defined`).

Separately from this module, `main` cannot take or return a checked pointer
(`safe: main cannot take or return checked pointers`): the startup code
passes it two integers. `int main()` and `int main(int argc, int argv)`
remain accepted; in the second form `argv` is an address that checked code
cannot read.

Trust binds to the pinned implementation, as for the other audited runtime
sources: a changed or shadowed `safe_args.w` fails the runtime audit. The
environment is not exposed yet.

Validation: `safe_args_test` (x86 and x64) compiles the checked tool
`tests/safe_args_tool.w` with `--safe`, runs it under the debug allocator
with 14 argument vectors including empty arguments, spaces and bytes above
127, and checks 5 accepted and 17 rejected entry forms with and without the
flag, one form rejected only under `--safe`, and the pin.
`safe_args_runtime_test` compiles the tool for x86, x64, win64,
arm64_darwin, arm64 and wasm and runs the x86 and x64 builds with arguments;
`safe_args_wasm_runtime_test` and `safe_args_arm64_runtime_test` run the
wasm and arm64 builds.

## Typed object arenas

`lib.safe_typed_arena` supplies opaque `own WTypedArena[T]*` owners. An arena
owns individually allocated, nonmoving objects and a growable array of their
addresses. `T` may be a sized plain value or a supported recursive owner shape,
including owned buffers, nested arenas and checked callback capture records.
Raw pointers, external borrowed fields and recursive ownership cycles are not
accepted element shapes. Arena metadata and generated destructor pointers are
private to the audited implementation.

| Operation | Contract |
| --- | --- |
| `typed_arena_new[T](maximum)` | Create an empty arena; `-1` allows unlimited slots, `0` refuses insertion. |
| `typed_arena_alloc[T](arena, initial)` | Allocate and initialize a plain `T`; return an exclusive reference borrowing the arena. |
| `typed_arena_alloc_shared[T](arena, initial)` | Allocate and initialize a plain `T` under a shared borrow; return a shared reference borrowing the arena. |
| `typed_arena_insert[T](arena, owner)` | Consume an object owner and return its position. |
| `typed_arena_try_insert[T](arena, owner)` | Consume the input; return absent on success or the original owner on capacity, overflow or allocation failure. |
| `typed_arena_length[T](arena)` / `typed_arena_slots[T](arena)` | Count live objects / positions assigned since the last reset. |
| `typed_arena_get[T](arena, index)` / `typed_arena_get_mut[T](arena, index)` | Return an optional shared / exclusive reference; out-of-range or destroyed positions return absent. |
| `typed_arena_destroy[T](arena, index)` | Destroy that object recursively once; return one for a live object, zero otherwise. |
| `typed_arena_reset[T](arena)` | Destroy every remaining object and retain the slot allocation for reuse. |
| `typed_arena_release[T](arena)` | Destroy every remaining object and free slot storage; the arena stays usable. |

Insertion, exclusive allocation, per-object destruction, reset and release
require exclusive borrowing, even when there is spare slot capacity. Live object
references therefore block them, and arena transfer and drop. Mutation resumes
after the last dependent use. Shared/exclusive returns and saved field
references retain the arena's lifetime through ordinary functions, generics,
branches and loops, with the same checking without `--safe`.

**Allocation with live views.** `typed_arena_alloc_shared` needs only a shared
borrow, so it can run while other shared views into the arena are live: earlier
allocations, `typed_arena_get` results, or a shared parameter. Two facts make
this sound:
- Storage is nonmoving. Slot growth reallocates only the private address
  array, which never escapes, and each object keeps its own allocation.
- Initialization is disjoint. The new object is written before its address
  is published, and no other view can reach it before that.

The result is a shared view of a plain `T`. Destruction still needs an
exclusive borrow, so it waits for every view. An exclusive view (`alloc`,
`get_mut`) still excludes shared allocation. Because the allocation mutates
through a shared borrow, a typed arena is never shared across threads
(`has unsynchronized interior mutation`); transferring an owned arena is
unaffected.

Destroyed positions become holes; other positions remain stable until reset or
release. Holes do not restore the `maximum` slot allowance. Positions are
indices, not identity tokens across reset or between arenas. The maximum is a
slot quota; byte budgets are the budget arenas below.

Each live object has one generated destructor. Reset, release, early returns,
lexical defer and arena destruction free nested owners exactly once. Failed
`try_insert` preserves the input owner and existing slots. Infallible insertion
and plain-value allocation trap on failure. There is no object relocation,
implicit reference count or garbage collector. Costs are one allocation per
object, a six-word arena descriptor and geometrically grown pointer slots;
reset retains only those slots. Trust binds to resolved source content, so a
changed or shadowed implementation cannot inherit the contract. Arenas are not
iterable: destroyed positions are holes, so loops index with
`typed_arena_slots` and `typed_arena_get`.

### Budget arenas

`own WArenaBudget*` is an opaque byte budget, created with
`arena_budget_new(limit)`. `arena_budget_limit`, `arena_budget_used` and
`arena_budget_remaining` read it. `budget_arena_new[T](budget, maximum)` borrows
the budget shared and returns `own[b] WBudgetArena[T]*`, a typed arena that
charges `sizeof(T)` bytes per live object to that budget.

- It has the same operations under the `budget_arena_` prefix: `insert`,
  `try_insert`, `alloc`, `get`, `get_mut`, `destroy`, `reset`, `release`,
  `length`, `slots`.
- `budget_arena_try_alloc[T]` returns `optrefmut[a] T*`. It is absent, with
  nothing charged, when the budget or the slots refuse the object.
- `budget_arena_remaining[T](arena)` reads the budget through the arena while
  the arena holds it.
- `try_insert` returns the owner when the budget is exhausted. `insert` and
  `alloc` trap.
- Destroy, reset, release and drop refund exactly what was charged. The budget
  therefore records the sum of `sizeof(T)` for every live object in every
  attached arena; it is whole again once all arenas are gone.
- Only the object itself is charged: slot storage and storage that its fields
  own are not.

The budget arena is a labeled owner whose one group is its budget, so the mixed
owner rules apply. Several live arenas may borrow the same budget, and direct
shared budget reads observe their combined charges. Each arena may mutate or
lend its own objects independently, including simultaneous exclusive object
views in different arenas. The checker separates writable storage from shared
external lifetime dependencies: a mutable arena view does not acquire exclusive
access to its budget. The budget cannot move, be replaced or be borrowed
exclusively until every dependent arena is gone. An unlabeled `own WBudgetArena[T]*` is
rejected, and so is any attempt to return the arena past the function that
owns the budget. Dropping the arena refunds the budget, so its drop counts as a
use of the budget at every exit. A budget declared after the arena's home,
directly or through a holder record, is rejected with `safe: budget arena
outlives the budget it borrows`. That is the same rule that keeps a lock guard
from outliving its mutex.

A spawned thread could outlive the budget, so the arena never crosses to one
(`carries a borrowed lifetime`). Scoped threads also reject budget arenas
(`has an unsynchronized shared budget`), and shared budget references cannot
cross threads (`has unsynchronized interior mutation`). Charging is deliberately
single-threaded; independent owners of separate budgets may transfer between
threads. Budget arenas are not iterable. The descriptor
is eight words. Charging and refunding are one compare and one add or subtract
per object.

Contracts: `tests/safe_typed_arena_test.w` covers typed arenas and shared
allocation, and `tests/safe_budget_arena_test.w` covers budgets. Each case runs
on x86 and x64, with and without `--safe`. The runtime fixtures check the
allocation balance under W_DEBUG_ALLOC across every exit path:
`tests/safe_typed_arena_runtime_fixture.w` and
`tests/safe_budget_arena_runtime_fixture.w`.

## Audited foreign boundaries

Raw code reaches checked code through audited modules. An audited module is
ordinary W source that may use raw pointers, foreign calls and assembly. It is
not checked; its function signatures are the contract that checked callers
rely on. The stdlib's pinned runtime files are audited modules. A program
attests one of its own by naming the file's SHA-256 on the import:

```w
import tests.safe_foreign_boundary_module unsafe "6ef6a19a7598bda552d3a607d1483eb7585d583f3fe34f99b2dc4eb3f7bca57d"
```

The digest is `sha256sum tests/safe_foreign_boundary_module.w`. The clause is `unsafe` followed by 64 lowercase hex digits in quotes, after the
module path and any `as` alias. Anything else is rejected with `import
attestation must be unsafe "<sha256>" with 64 lowercase hex digits`.

**Trust binds to the resolved file.** Whenever checked code is compiled, the
checker hashes the file the import resolved to. If the bytes differ from the
digest, compilation fails at the import with `safe: audited module differs
from its attestation`. This covers an edited module, another file that
shadows the module name under an earlier `--import-root`, and a digest copied
from a different module. Trust follows the file, not the name, and does not
extend to the module's own imports: each raw file an audited module relies on
needs its own attestation or a runtime pin. A pinned runtime file keeps its
pin; attesting it with another digest fails. An attestation changes nothing
when no checked code is compiled, and the streaming front end parses it
unchanged.

**What checked code may call.** A function of an attested module is callable
from checked code when every parameter and its result is a plain scalar or
plain record, a checked pointer, slice or view, or a quantified function
contract. Any other signature carries raw values, and checked code calling it
fails with `safe: audited module function has a raw signature; call it inside
an unsafe block`. Inside an `unsafe:` block it is an ordinary raw call. Without
an attestation, the module is checked like any other code, so its raw
operations, global storage and assembly bodies are rejected under `--safe`.

**Obligations of an audited module.** The checker trusts every value an
audited function returns or stores through a checked parameter:
- *Non-null and aligned:* `own`, `ref` and `refmut` results point at a live
  object aligned for its type. Optional results are null or such a pointer.
- *Initialized:* every field of a returned object holds a valid value of its
  type, and owned fields are themselves valid owners.
- *Provenance:* an `own T*` result comes from the W allocator (`new`), because
  its drop calls the W allocator's free and its fields' destructors. A foreign
  allocation is wrapped in `WForeign[T]` or a nominal opaque type with its
  own attested destructor instead. Runtime checks enforce the top-level
  allocation provenance described below.
- *Aliasing:* no other path writes through a `ref` result while it is live,
  and no other path reads or writes through a `refmut` result. A result keeps
  the lifetime its signature names, and the module retains no checked pointer
  past the call that lent it.
- *Ownership:* an owner passed in is consumed exactly once. The module either
  keeps it, hands it to foreign code, or returns it, as `try_insert` does. It
  never drops and returns the same owner.

### Foreign owners

`import lib.safe_foreign_owner` provides `own WForeign[T]*`, a checked owner
of one object that foreign code allocated, together with the foreign function
that releases it.

| Operation | Signature | Who may call it |
|---|---|---|
| `foreign_adopt[T](raw, release)` | `(T*, WForeignRelease*) -> optown WForeign[T]*` | audited code |
| `foreign_raw[T](owner)` | `(ref WForeign[T]*) -> T*` | audited code |
| `foreign_disown[T](owner)` | `(own WForeign[T]*) -> T*` | audited code |
| `foreign_close[T](owner)` | `(own WForeign[T]*) -> void` | checked code |

`WForeignRelease` is `fn(void*) -> void`. Adoption takes ownership of the raw
object on every path. A null pointer owns nothing and yields an absent owner.
A pointer misaligned for `T` is released at once and yields an absent owner.
The alignment is the largest power of two that divides `sizeof(T)`, up to the
word size. Otherwise the owner holds the object until it is dropped, closed
or disowned. Every drop path runs the release function exactly once: scope
exits, early returns, loop iterations, replacement, assigning zero, owned
record fields, and parameters a callee consumes. `foreign_raw` lends the object
to one synchronous foreign call. `foreign_disown` hands it back to foreign
code without releasing it.

The owner is opaque. Checked code can move, lend, close or drop it, but cannot
read its fields, construct one, take its raw pointer, adopt or disown. Those
three calls have raw signatures, so only audited code makes them. A foreign
transfer that can fail takes the owner and returns `optown WForeign[T]*`,
which is present when the foreign side refused it. Foreign libraries state their own threading rules. A foreign owner remains
thread-affine unless its attested payload module declares the explicit
thread contracts described below. Unmarked owners retain the diagnostic
`is a foreign object without a thread contract`, for spawned payloads and
scoped arguments alike.

Each adopted object costs one two-word descriptor allocation. Its drop is one
indirect call to the release function and one free. On the x86-64 host, a
million adopt, read and drop cycles take 0.06 s, against 0.02 s for the same
objects allocated, read and freed by raw code: about 40 ns per object. The
attestation check hashes each attested file once per checked compile.

Contracts: `tests/safe_foreign_boundary_test.w` has 26 cases, each checked
and compiled on x86 and x64 with and without `--safe`, and each rejected
program leaves no binary. They cover attested adoption and release, failed
transfers, null and misaligned adoption, edited, shadowed and foreign digests,
a wrong attestation of a pinned file, malformed attestations, aliases,
unattested raw modules and assembly, raw signatures inside and outside unsafe
blocks, raw access, disowning and adoption from checked code, private fields,
forged owners, use after close, threads, owned W results and attested
assembly, and imports that trust does not follow.
`tests/safe_foreign_owner_runtime_fixture.w` attests
`tests/safe_foreign_boundary_module.w` and runs 20 rounds of every drop path,
checking that each object is released exactly once and the W_DEBUG_ALLOC
allocation balance. It runs under the loop, register and inlining variants
on x86 and x64, Wine and arm64/qemu, and is a `safe_opt_diff_test` input.

## Cleanup and unsafe boundaries

Every live owner is destroyed in reverse declaration order at its normal
scope exit. Function exits also destroy owned parameters. Return values are
evaluated and ownership transferred before other owners are destroyed.
Replacement assignment evaluates and transfers the new owner, destroys the
previous live allocation, and installs the replacement. Moving an owner clears
its stack slot; cleanup tests the slot before freeing it. This accounts for
branch-dependent transfers without reference counting or garbage collection.
There is no cleanup promise after process termination or a trap.

Checked `defer expression` registrations remain restricted to the outer
function block. `defer: expression` is an explicit checked, lexical registration:
it runs on departure from its enclosing block, including fall-through,
`return`, `break` and `continue`. A conditional block registers work only on the
path entering that block; a loop body runs its cleanup on each iteration.
Both forms accept one simple expression on the same source line and evaluate
it against exit-time bindings, including later declarations and shadowing.
They do not capture argument values at registration.

Deferred expressions run in reverse registration order before automatic owner
destruction. A return evaluates and transfers its result first; scoped defers
in exited inner blocks and outer function defers then execute in LIFO order.
A loop jump runs only scoped defers in the blocks it exits (`continue` crosses
an intervening switch); it does not run outer function defers. Deferred reads
extend borrow liveness, deferred moves cannot reuse transferred owners, and
returned references remain protected while deferred work runs.

The colon form selects checked analysis even without `--safe` and requires the
default retained emitter. It does not admit raw operations, unsafe-block
registration, `goto`, generators, multi-statement defer bodies or deferred
control transfer. Legacy unqualified function-scoped registration semantics
are unchanged. There is no guarantee of cleanup after a trap or process exit.

An explicit boundary permits raw operations:

```w
int main():
	unsafe:
		int value = 1
		int* raw = &value
		*raw = 2
	return 0
```

Unsafe code is responsible for valid pointers, aliasing, foreign-call contracts
and all raw memory operations it performs. It must not invalidate storage
used by checked code. An unsafe block cannot manipulate checked pointers,
call checked-pointer contracts, transfer control out of the block or defer
work. Raw interoperation therefore does not bypass the compiler's owner
transfer and cleanup rules. It also cannot establish that a previously
uninitialized checked binding is initialized.

The audited runtime exposes scalar `put_char`, `put_error` and `exit` calls,
the concrete storage APIs above, and compiler-generated allocation,
destruction and bounds operations. Import
`lib.safe` for checked `safe_print_int` and `safe_println_int` formatting.
Other runtime calls need an unsafe boundary. Attested modules add their own
checked contracts ("Audited foreign boundaries"). Source
hashes in `compiler/safe_runtime.w` bind these contracts to their resolved
implementations. A changed runtime or shadow import fails checking until its
contract is reviewed and its pin updated. Merely importing a library does not
grant permission to call arbitrary raw interfaces.

## Linux ARM64 runtime contract

Linux `arm64` accepts the same checked contracts as x86/x64 and win64.
Sized references remain one pointer word; checked slices retain their inline
pointer/length descriptor. Owner transfers clear source slots, and normal
exits use the same conditional recursive cleanup as the other targets.

The audited runtime pins the ARM64 architecture shims, Linux syscall and
stat implementations, AArch64 context layout and filesystem flags. The
syscall boundary uses Linux AArch64 argument/result registers and signed
error returns. Allocation uses the existing page-size discovery and guard
allocator; page size is not assumed to be 4 KiB. These pins do not expose
additional raw calls to checked application code. Modified or shadowed
runtime implementations fail the audit.

`safe_arm64_contract_test` checks and cross-compiles accepted/rejected
programs with and without `--safe`, validates ELF machine headers, and
checks unsupported targets and runtime-pin invalidation. The ordinary suite
also cross-compiles the cleanup/lifetime runtime corpus in three optimization
modes. `./wbuild tests_arm64` executes the accepted matrix and runtime corpus
through `wrun` under QEMU, including guard-allocator runs. Runtime execution
is a required target-admission gate. Android and iOS checked applications
remain rejected.

## ARM64 Darwin runtime contract

The macOS target (`arm64_darwin`) uses the checked pointer, borrowed aggregate
and inline-slice representations of Linux ARM64. Admission requires the macOS
platform discriminator, so the separate iOS device and simulator targets keep
their own gates. Bounds checks remain mandatory and explicit contracts apply
without `--safe`.

Five runtime pins bind the Darwin arch shims, AArch64 context wrapper and XNU
syscall implementation. The allocator falls back from unsupported `brk` to
anonymous `mmap`; the Darwin wrapper translates mapping flags, and page-size
probing supplies the guard allocator's alignment. No additional raw syscall
becomes callable from checked application code. Runtime changes or shadowed
imports invalidate the audit.

`safe_darwin_contract_test` checks and cross-compiles accepted/rejected
contracts with both flag modes, verifies Mach-O headers and rejection without
artifacts, and exercises changed-runtime rejection. Its cross-built native
host reruns the matrix with the self-hosted Darwin compiler and executes
accepted programs on Apple Silicon. `safe_darwin_runtime_compile_test` builds
91 ownership/borrow/cleanup variants, including an explicit `--safe` variant.
The Darwin CI job executes them with the guard allocator and verifies the
Darwin compiler fixpoint. Native execution is a required completion gate for
#712; Linux cross-compilation alone does not complete that deliverable.

## WebAssembly runtime contract

The `wasm` target (wasm32 + WASI preview1) accepts the same checked
contracts as Linux x86. It shares that target's checked representation:
4-byte words, one-word sized references and the two-word inline
pointer/length slice descriptor. Owner transfers clear source slots and
normal exits run the same conditional recursive cleanup. Bounds checks stay
mandatory and trap through the existing `index out of range` path; explicit
contracts apply without `--safe`. Callable contracts, captured callback
storage, buffers and byte arenas need no wasm-specific rules: function
values are table indices called through `call_indirect`, whose null slot
traps, and arenas allocate through the ordinary heap.

Three runtime pins bind `lib/__arch__/wasm/{android,context,syscalls}.w`.
The syscall module implements the W runtime surface on the fixed WASI import
set. `brk` returns 0, so the allocator switches to `mmap`, which bump-allocates
linear memory above the data segment and shadow stack, rounding mappings to
4 KiB and growing memory in 64 KiB wasm pages; a failed `memory.grow`
returns -1, the allocator's out-of-memory path.
`munmap` is a no-op, so released memory is never handed back to the host or
reused by `mmap`; the free-list backend still reuses blocks. Iovec and
out-parameter scratch lives at fixed addresses in the reserved low page and
assumes the target's single thread. `exit` is WASI `proc_exit`, which, like
Linux `exit_group`, runs no cleanup. The WASI import stubs (`wasi_*`) are not
on the checked call allowlist, and no other raw call becomes callable from
checked code. Modified or shadowed runtime implementations fail the audit.

Linear memory has no unmapped pages and no page protection, so the guard
allocator cannot fault. Its wasm substitute in `lib/memory_debug.w` keeps the
bookkeeping table (leak reports, double-free and invalid-free detection) and
turns faults into deferred checks. The guard page stays resident and is
filled with canaries. A freed payload is filled with the poison byte `0x6b`
instead of being protected. Canary and poison checks run on free, realloc,
quarantine release and every leak report. Stray writes past a block, before
it or into a freed block are therefore reported at the next check, not at the
faulting instruction. Reads of freed memory are not detected; they observe
poison rather than stale data. Address 0 is in the reserved low kilobyte, so
an unchecked null dereference reads zeros instead of faulting. Checked code
reaches optional references only after a presence check, and owners are
never null after a successful allocation.

`safe_wasm_contract_test` checks and compiles accepted and rejected
contracts for `wasm` with both flag modes. It requires the same first
diagnostic as the default x86 target and verifies the wasm module header.
It also checks that rejection leaves no artifact, that WASI import stubs are
rejected, that Android and iOS stay rejected, and that a changed runtime pin
fails the audit. `safe_wasm_runtime_compile_test` builds every checked
runtime fixture in default, `--no-regs --no-inline` and `--inline` modes,
plus one explicit `--safe` variant. `tests_wasm` executes the contract
matrix (`safe_wasm_contract_runtime_test`), that corpus
(`safe_wasm_runtime_test`) and the guard substitute's positive and fault
scenarios (`safe_wasm_guard_test`) under `bin/wrun wasm` (wasmtime, else
node's WASI). Execution under a WASI host is a required admission gate;
cross-compilation alone does not admit the target.

`safe_wasm_browser_test`, also in `tests_wasm`, runs the same modules in
headless Chromium: the contract matrix's accepted programs in both flag
modes (kept under `bin/safe_wasm_browser_contract/` by
`safe_wasm_contract_runtime_test`), every runtime fixture in its three builds
plus the explicit `--safe` variant, and the guard substitute's positive run and six fault scenarios
with their arguments. `tools/web/run_browser_wasi.mjs` reads the module list
and expectations from the `bin/wrun wasm` step lines of
`tests/safe_wasm_runtime_test.w` and `tests/safe_wasm_guard_fixture.w`, runs
each module under `bin/wrun wasm` as the reference, then instantiates it in
the page against `tools/web/wasi_lite.mjs` (the browser WASI subset, with
argv). The browser run must reproduce the reference's stdout, stderr and
exit status exactly and meet each step's `expect_fail`/`expect_stderr`. A
trap, whose host message differs between engines, must match a nonzero
reference whose stderr begins with the program's own output. The browser is
`$CHROMIUM`, a `chromium`/`google-chrome` binary on `PATH`, or a globally
installed Playwright's Chromium (`tools/web/headless_chromium.mjs`; nothing
is downloaded). Without one the target prints `safe_wasm_browser SKIP` and
passes, so CI's skip report shows it; `W_REQUIRE_BROWSER=1` makes a missing
browser fail instead.

## Thread transfer and spawn/join

Checked code can move owned work to another thread and lend borrows to a
thread that is joined before the call returns. Import `lib.safe_thread`;
like `lib/thread.w` underneath, it supports Linux x86 and x64 only, and other
targets fail to compile it. This is part of
[issue #699](https://github.com/reardan/w/issues/699). Shared mutation
goes only through the [synchronized types](#synchronization-guarded-mutexes-and-atomics).

### Transfer and share eligibility

W has no `Send`/`Sync` traits. The compiler derives eligibility from the
shape of the type. A value is **transferable** if it may move to another
thread. A value is **shareable** if two threads may read it through shared
references at the same time.

| Reachable part | Transferable | Shareable |
| --- | --- | --- |
| Scalars, enums and pointer-free records/arrays | yes | yes |
| `own T*` / `optown T*` | if `T` is | if `T` is |
| `own[a] Record*`, `optown[a]`: owner carrying borrowed groups | only to scoped work, if the record is | if the record is |
| `ref T*`, `ref T[]`, `ref[a] Record` | only to scoped work, if `T` is shareable | if `T` is |
| `refmut T*`, `refmut[a] Record` | only to scoped work, if `T` is transferable | if `T` is |
| Quantified `fn[...]` pointers (static code addresses) | yes | yes |
| Audited buffers, strings, arenas and `WSafeThread` handles | yes | yes |
| Fields of type `WThreadAffine` | no | no |
| Fields of type `WThreadUnshared` | yes | no |
| Raw pointers, unions, containers, unaudited resources | no | no |

The rules apply to every field, nested owned child and array element.
Ownership alone does not make a value transferable. For example, an
`own[a] Job*` whose record holds `ref[a] int*` still borrows external
storage, so it cannot go to detached work. A shared reference to stack data
can never become a detached payload. The two marker records are plain data,
so a struct can opt out of transfer or sharing without changing its checked
layout. The current audited types offer no way to mutate through a shared
reference. `WThreadUnshared` reserves that case (interior mutation) for
future synchronized types. Analysis is bounded at 32 levels and 256 expanded
records or arrays; scalar fields do not count toward that limit.

### Detached spawn and join

```w
import lib.safe_thread

struct Job:
	own int* value
	int scale

type Worker = fn[](own Job*) -> int

int run_job(own Job* job):
	ref int* value = job.value
	return *value * job.scale

int main():
	own int* value = new int
	*value = 6
	Worker* entry = run_job
	optown WSafeThread* thread = safe_thread_spawn(entry, new Job(value, 7))
	if (!thread): return 1
	own WSafeThread* started = thread
	return safe_thread_join(started) - 42
```

`safe_thread_spawn[E, T](E* entry, own T* payload)` requires a transferable `T`.
It also requires `E` to be exactly `fn[](own T*) -> int`. A bare function name
has no value type for inference, so either bind it to a typed local first or
supply both type arguments (`safe_thread_spawn[Worker, Job](run_job, job)`).

- **Spawn** always consumes the payload; the source binding becomes moved.
- **Success** returns a present handle. The child passes the payload to
  `entry` exactly once, and `entry`'s parameter cleanup destroys it on the
  child.
- **Failure** returns an absent handle. This happens when 64 checked threads
  are already live (spawned but not joined) or when the thread's stack
  `mmap` or its `clone` fails. The payload never reached a thread; the
  runtime destroys it before returning (`tests/thread_spawn_failure_test.w`).
  The handle must be tested before it can be joined.
- **Join** (`safe_thread_join(own WSafeThread*)`) consumes the handle, waits for
  the child to finish and returns `entry`'s result.
- **Dropping a present handle** waits for the child; this includes scope
  exit, replacement and an early return. No checked thread outlives every
  owner of its handle. Handles are transferable, so another checked
  thread may join one.

Handles are opaque. Checked code cannot construct them, read their fields or
call the runtime's raw helpers.

### Scoped fork-join

```w
struct Chunk:
	int start
	int total

type Sum = fn[](refmut Chunk*) -> int

int fill(refmut Chunk* chunk):
	chunk.total = chunk.start + 1
	return chunk.total

int split(refmut Chunk* first, refmut Chunk* second):
	Sum* entry = fill
	return safe_thread_fork_join(entry, first, second)
```

`safe_thread_fork_join[E, T](E* entry, T left, T right)` runs `entry(left)` on
a new thread and `entry(right)` on the caller. It joins the child before
returning the sum of both results. `T` must be a non-optional `ref` or `refmut`
pointer, and `E` must be `fn[](T) -> int`. The borrows last for the whole call,
so the lent storage outlives the child. This is the scoped-borrowing contract:
the join is proven before the backing storage expires. The left argument must
satisfy the scoped rules in the table, which permit borrowed lifetimes.
Ordinary call checking rejects lending the same exclusive storage twice and
conflicts with a live view. If no thread can be started, both entries run on
the caller in order and the result is the same.

### Limits

- Shared mutation only through `WSafeMutex` guards and `WSafeAtomic`
  operations (below). There are no condition variables, and globals keep
  their separate gate. Checked code
  running on a thread is checked like any other function. However, legacy
  code that a checked thread calls under an `unsafe:` boundary can race,
  and that remains unsafe code's responsibility.
- Results are a single `int`. Other data comes back through `refmut`
  arguments of fork-join; detached payloads are consumed by the child.
- Diagnostics: `thread payload [field 'path'] ...` (detached),
  `scoped thread argument [field 'path'] ...` (fork-join),
  `thread entry must be fn[](own T*) -> int ...` and
  `fork-join entry must be fn[](T) -> int ...`. All use family `W0413`.

## Synchronization: guarded mutexes and atomics

`lib.safe_thread` also provides the only checked shared mutation: a generic
mutex whose payload is reachable only while a guard is held, and an atomic integer
whose every operation names its memory ordering. Both use the same Linux
x86/x64 runtime as spawn/join. The memory-ordering argument is in
[the contracts document](safe_mode_contracts.md#synchronization-and-memory-ordering).

### Mutexes and guards

```w
import lib.safe_thread

struct Account:
	int balance
	own int* history

type Deposit = fn[](ref WSafeMutex[Account]*) -> int

int deposit(ref WSafeMutex[Account]* mutex):
	for i in range(1000):
		own[a] WSafeGuard[Account]* guard = safe_mutex_lock(mutex)
		refmut Account* account = safe_guard_value(guard)
		account.balance = account.balance + 1
	return 0

int main():
	own WSafeMutex[Account]* mutex = safe_mutex_new(new Account(0, new int))
	ref WSafeMutex[Account]* shared = mutex
	Deposit* entry = deposit
	safe_thread_fork_join(entry, shared, shared)
	own[a] WSafeGuard[Account]* guard = safe_mutex_lock(shared)
	refmut Account* account = safe_guard_value(guard)
	return account.balance - 2000
```

| Call | Contract |
| --- | --- |
| `safe_mutex_new(own T* value) -> own WSafeMutex[T]*` | Consumes the payload. Dropping the mutex destroys the payload once, with its owned fields, then the mutex. |
| `safe_mutex_lock(ref[a] WSafeMutex[T]*) -> own[a] WSafeGuard[T]*` | Blocks until the mutex is free. |
| `safe_mutex_try_lock(ref[a] WSafeMutex[T]*) -> optown[a] WSafeGuard[T]*` | Returns an absent guard when the mutex is held. |
| `safe_guard_value(refmut[a] WSafeGuard[T]*) -> refmut[a] T*` | The payload view; it borrows the guard. |
| `safe_guard_unlock(own[a] WSafeGuard[T]*)` | Consumes the guard and releases the mutex early. |

`T` is inferred from the payload or from the mutex and guard arguments
(`safe_mutex_lock(m)`); explicit arguments (`safe_mutex_lock[int](m)`) are
equivalent. Inference matches a `Name[T]*` parameter against the argument's
generic struct instance, for any generic function
([generics](generics.md#type-argument-inference)). `T` is any type a
lifetime-free `own T*` admits: a sized scalar or an owned record graph
with no borrowed fields. A payload with a borrowed lifetime, a raw pointer or
a lock guard is rejected (`unsupported type or reference-bearing aggregate`,
or the guard-lifetime error). A payload may itself be a mutex
(`WSafeMutex[WSafeMutex[int]]`); each level has its own guard.

The lifetimes do the work:

- **The guard borrows the mutex.** `own[a] WSafeGuard*` carries the shared
  borrow `a` of the mutex. A guard owner must name it; plain
  `own WSafeGuard*` is rejected. The mutex cannot be moved, consumed,
  replaced or dropped while a guard may still exist, and a guard of a local
  mutex cannot be returned, even inside another owner.
- **Dropping the guard unlocks.** This happens at scope exit, `return`,
  `break`, `continue`, replacement, early unlock and optional-owner cleanup.
  The checker counts each drop as a use of the guard's borrow. A guard
  released on only some paths still pins the mutex until its scope ends. A
  guard cannot leave the block in which its mutex is declared
  (`lock guard outlives the mutex it borrows`). Locals are dropped in
  reverse declaration order, so a guard (or an owner holding one) declared
  *before* its mutex in the same block is rejected the same way, at the
  block's end and at every `return`.
- **The view borrows the guard.** A `refmut T*` from `safe_guard_value`
  ends before the guard can be unlocked, moved or dropped. Using it after
  `safe_guard_unlock` or after the guard's block is a use of a moved value.
  A shared `ref WSafeGuard*` cannot open the view, and two live views of
  one guard conflict.
- **A guard stays on its locking thread.** It is neither transferable nor
  shareable, at any depth of a payload or lent argument. Unlocking always
  happens on the thread that locked.
- **The mutex is opaque.** There is no field access, partial move or
  checked allocation outside `safe_mutex_new`, and no plain construction.
  The untyped storage record behind every `WSafeMutex[T]` has no checked
  shape either.

### Atomics

```w
int publish(ref WSafeAtomic* data, ref WSafeAtomic* ready):
	safe_atomic_store(data, 42, memory_order_relaxed)
	safe_atomic_store(ready, 1, memory_order_release)
	return 0

int consume(ref WSafeAtomic* data, ref WSafeAtomic* ready):
	while (safe_atomic_load(ready, memory_order_acquire) == 0): pass
	return safe_atomic_load(data, memory_order_relaxed)
```

`safe_atomic_new(int) -> own WSafeAtomic*` allocates a word. Every access
goes through one of these calls, with a `WMemoryOrder` argument:

| Operation | Admitted orders |
| --- | --- |
| `safe_atomic_load(ref WSafeAtomic*, order) -> int` | `relaxed`, `acquire`, `seq_cst` |
| `safe_atomic_store(ref WSafeAtomic*, int value, order)` | `relaxed`, `release`, `seq_cst` |
| `safe_atomic_fetch_add(ref WSafeAtomic*, int delta, order) -> int` (old value) | all five |
| `safe_atomic_compare_exchange(ref WSafeAtomic*, int expected, int desired, success, failure) -> int` (observed value) | success: all five; failure: `relaxed`, `acquire`, `seq_cst` |

Orders are spelled `memory_order_relaxed`, `memory_order_acquire`,
`memory_order_release`, `memory_order_acq_rel` and `memory_order_seq_cst`,
with C++ meanings; the failure order of a compare-exchange follows C++17,
which admits a failure order stronger than the success order. The argument must be one of those constants, so every
call's ordering is known when it is compiled. A runtime `WMemoryOrder`
value or a cast integer is rejected, as is an order that the operation
cannot have. The compare-exchange succeeded exactly when its result equals
`expected`. There is no separate fence operation.

### Thread rules

| Type | Transferable | Shareable |
| --- | --- | --- |
| `own WSafeMutex[T]*` | if `T` is | if `T` is transferable |
| `own[a] WSafeGuard[T]*` | no | no |
| `own WSafeAtomic*` | yes | yes |

A mutex is shareable even though its payload is only transferable: the lock
lends the payload to one thread at a time. Pass `ref WSafeMutex[T]*` or
`ref WSafeAtomic*` (or a record holding them) to fork-join for concurrent
use. Move the owner into a spawn payload to hand it over. Detached threads
cannot share one mutex or atomic: there is no shared ownership.

### Limits and costs

- `WSafeMutex[T]` and `WSafeGuard[T]` are ordinary generic records of the
  pinned file, recognized by the checker per instance. Checked code still
  has no `new Generic[T]` form, so mutexes come only from `safe_mutex_new`.
  A payload with borrowed lifetimes (`own[a] T*`) is not supported: the
  mutex type has no lifetime parameter to carry them.
- Locking the same mutex twice on one thread, locking two mutexes in
  opposite orders on two threads, holding a guard across a fork-join that
  locks the same mutex, or replacing a guard with a new lock of the same
  mutex (`g = safe_mutex_lock(m)`, whose right side runs first) deadlocks.
  Deadlock is not memory unsafety, and the checker does not prevent it.
- A guard adds no allocation: its owner is the mutex's address. Every
  `WSafeMutex[T]` has one layout (a lock word and one owner word) and one
  set of audited operations per instance, so `T` costs nothing at run time.
  Waiting uses futexes. Each atomic call is a function call around one
  instruction. A `seq_cst` store adds a fence.
- Measured costs (Linux x86_64 container shared with other builds; Valgrind
  callgrind instruction counts per iteration over 100,000 iterations,
  including the loop's 4 instructions, and best-of-5 wall time over 10
  million uncontended iterations; x86 / x64):

  | Operation | Instructions | ns |
  | --- | --- | --- |
  | lock, view, increment, guard drop (`int` payload) | 95 / 97 | 13.5 / 14.0 |
  | the same with a record payload | 95 / 97 | 13.2 / 13.6 |
  | raw `mutex_lock` + `mutex_unlock` (`lib/thread.w`) | 45 / 48 | 14.2 / 13.2 |
  | `try_lock` and drop | 60 / 59 | 12.2 / 12.2 |
  | `load` acquire | 31 / 31 | 1.5 / 1.4 |
  | `store` release | 32 / 32 | 1.5 / 1.5 |
  | `store` seq_cst | 37 / 37 | 7.4 / 7.7 |
  | `fetch_add` | 30 / 29 | 6.1 / 6.4 |
  | `compare_exchange` | 51 / 51 | 6.1 / 6.1 |

  The checked guard path executes about 50 more instructions than the raw
  mutex (calls, the guard's optional-owner bookkeeping and drop dispatch),
  but uncontended time is dominated by the two locked instructions and is
  the same. Compiling with the mutex API adds about 1-8 ms over an empty
  program that imports it (110 ms); `--safe` adds 10-30 ms for the runtime
  fixture (161 ms to 189 ms).
- Memory checking: `tests/safe_sync_runtime_fixture.w` and
  `tests/safe_thread_runtime_fixture.w` run clean under
  `W_DEBUG_ALLOC=1` (zero leaked allocations in the measured round) and
  under Memcheck with `W_DEBUG_ALLOC=valgrind` on both widths (0 errors;
  220 and 1,126 allocations, all freed; Memcheck only sees the main
  heap's pooled blocks, not the per-thread heaps). Helgrind and DRD run on
  these static binaries but report every futex handshake (4,168 and
  551,905 errors): the runtime uses raw futexes and `clone`, with no
  pthread calls or happens-before annotations, so those tools see no
  synchronization at all and their reports are not evidence either way.
- New diagnostics (family `W0413`): `lock guard outlives the mutex it
  borrows`, `a lock guard owner must name its mutex lifetime`,
  `... is a lock guard bound to its locking thread`,
  `atomic memory order must be a memory_order_* constant`,
  `atomic load cannot use release or acq_rel ordering`,
  `atomic store cannot use acquire or acq_rel ordering` and
  `compare-exchange failure ordering cannot be release or acq_rel`.

`tests/safe_sync_test.w` checks the accepted and rejected contracts on x86
and x64, including generic payloads and guard declaration order.
`tests/safe_sync_runtime_test.w` covers lock release on every exit
path, exact counts under fork-join and spawned-thread contention (with
`int` and record payloads, nested mutexes and a spawned mutex owner),
release/acquire publication, and exactly-once cleanup with `W_DEBUG_ALLOC=1`.

## Soundness fuzzing

The tests above show that the checker rejects programs with ownership
and borrowing errors. `bin/wsafefuzz` (`tools/wsafefuzz.w`, issue #934)
tests the converse: a program that `--safe` accepts and that has no
`unsafe:` block must never perform an invalid memory access.

`tools/fuzz/safe_gen.w` generates small programs in the checked subset:
owned integers and optional owners, shared, exclusive and optional
borrows of them and of stack integers, fixed arrays with checked
slices, subranges and slice iteration, the audited containers
(`WIntBuffer`, `WByteString`, `WOwnedIntBuffer`, `WBuffer[int]`,
`WMap[int, int]`) and views into them, records with owned, optional and
borrowed fields, partial moves and field replacement, `if`/`else`,
`for` and `while` loops with `break`/`continue`, early returns, and
calls to generated functions that take and return `own`, `ref`,
`refmut`, `optown` and slice values. The generator keeps a model of
every binding, so most programs are valid. About a third of the
programs are "risky": there it sometimes draws against the model (it
reads a moved owner, replaces an owner and then reads a borrow of the
old value, keeps a view across a `push`, returns a borrow of a local),
and marks each such draw with a `# drawn against the model` comment.
The compiler alone decides what is accepted.

Every accepted program runs three times: on the free-list allocator,
with `W_DEBUG_ALLOC=1`, and under `bin/wgrind` (Valgrind Memcheck). It
may end in exactly two ways: its entry returns 0, or a checked trap
(index out of range, pop from an empty buffer, missing key: exit status
1 and the runtime's trap message). Anything else is a finding: a
signal, a `memory_debug:` diagnostic, a Memcheck invalid read, write or
free or an uninitialised read, a block still allocated after a return
of 0, a run that prints different lines or traps differently from the
others, any other exit status, a hang, or a compiler crash. A finding
is saved as `<out>/findings/<sha256>.w` with a `.log` naming the seed,
the case, the compile command and the three runs.

```sh
./wbuild wsafefuzz
bin/wsafefuzz --out bin/sf --seed 1 --cases 2000 --jobs 4
bin/wsafefuzz --print 4711 --seed 1            # one program again
bin/wsafefuzz --out bin/sf --minimize bin/sf/findings/<sha256>.w
```

Case `i` of seed `s` is always the same program, and the compile flags
are a function of the batch number (plain, `--no-regs --no-inline`,
`--inline`, or the 32-bit `x86` target), so a run with `--cases` is
reproducible whatever `--jobs` is. Programs are compiled eight to a
source file (`--batch`), because a compile costs far more than a run;
a batch the compiler rejects is compiled again without the programs
its errors point into, and a finding is confirmed on the program
compiled alone. `--minimize` shrinks a finding with `bin/wv2 reduce`,
using the fuzzer's own `--check --expect <kind>` as the predicate.

The summary reports the acceptance rate and, for each of the
generator's 53 constructs, how many generated and accepted programs
used it. A generator whose programs are mostly rejected tests nothing,
so `--min-accept 50` fails a run that falls below that.

`./wbuild wsafefuzz_smoke` (in `tests`) runs 240 programs of seed 7
with `--fail-on-findings`, checks that two smaller runs with different
`--jobs` give the same verdicts, and checks the oracle on four
fixtures under `tests/safe_fuzz/`: a clean program, a checked trap,
and, compiled without `--safe`, a dangling view and a leak that must
be reported. `./wbuild wsafefuzz_campaign` (in no umbrella) fuzzes for
`$WFUZZ_SECONDS` (default 300) into `bin/wsafefuzz_campaign/` and fails
on a finding; it is the nightly job.

Campaigns of 2026-12-23 on x86-64 Linux, `bin/wsafefuzz --seed <s>
--cases 8000 --jobs 2 --min-accept 50 --fail-on-findings`, each about
20 minutes of wall time on a shared four-core machine:

| | Seed 1 | Seed 2 | Both |
| --- | --- | --- | --- |
| Programs generated | 8,000 | 8,000 | 16,000 |
| Accepted by `--safe` | 6,323 (79%) | 6,272 (78%) | 12,595 |
| Rejected | 1,677 | 1,728 | 3,405 |
| Accepted programs that returned 0 | 6,033 | 5,991 | 12,024 |
| Accepted programs that ended in a checked trap | 290 | 281 | 571 |
| Memcheck processes | 1,290 | 1,281 | 2,571 |
| Findings | 0 | 0 | 0 |

Every one of the 53 constructs occurs in accepted programs of either
seed; the rarest in seed 1 is a byte string view (245 accepted
programs), then an index that may be out of range (259) and a mutable
generic view (331). Of the 3,458 programs that drew against the model,
256 were accepted (124 and 132): in the ones read by hand the model
was stricter than the checker (a borrow nobody reads again, an optional
the checker knows is present), and all 256 ran clean. The rejections of
seed 1 were `use of uninitialized or moved value` (688), `conflicting
access while a borrow is live` (355), `returned reference must borrow
from the function's borrowed parameter` (305), `conflicting call
arguments` (249), `optional reference requires a presence check` (75)
and three others; seed 2 has the same eight messages in the same
order. No checker bug, audited-runtime bug or code generation bug was
found, so there is nothing to reproduce here.

Two checks that the fuzzer can find what it looks for, each a scratch
build of the compiler with one diagnostic of `compiler/safe.w` turned
off (never committed), 400 programs of seed 7:

| Check turned off | Findings |
| --- | --- |
| `safe: use of uninitialized or moved value` | 10 (SIGSEGV under the debug allocator: a moved owner read or freed again) |
| `safe: conflicting access while a borrow is live` | 1 (SIGSEGV: an optional borrow read after its owner was replaced) |

`--minimize` reduced the second one's 280-line program to 14 lines
(`optref int* o = a`, `a = fz_box(4)`, `*o`) in 1,377 predicate runs.
The second row is the weaker result: most programs that the borrow
conflict check alone rejects only alias two integers and do nothing
invalid when run, so one program in 400 showed it. The generator reads
a retired borrow right after the statement that should have retired it
for that reason; more shapes of that kind (a view read after `clear` or
`pop`, a field borrow read after the field's owner moved) would raise
the rate.

What the fuzzer does not cover: threads and the synchronization API,
arenas, foreign boundaries, callbacks and quantified function
pointers, keyed maps with user hashing, cursors, command-line
arguments, and every target but x86 and x64 Linux. Programs are
straight-line integer code around the ownership operations, so a
checker bug that needs a particular aggregate shape or a deep call
graph is outside its reach.

## Persistent REPL and debugger sessions

The REPL (`repl.w`) and wdbg (`debugger/debugger.w`) run checked code in
process (#713). A loaded file (`repl file.w`, `:load`, the wdbg debuggee)
runs the ordinary whole-program analysis before any of its code executes,
including the redefinition rule below. Every prompt entry is checked before
it runs; the session logic lives in `compiler/safe_session.w`.

**Session transcript.** Top-level persistent declarations and statements
execute as before, but the checker sees them through a transcript: one
function, `__w_repl_session`, that replays every committed entry item that
names a checked session binding, in order, followed by the pending entry.
Each declaration becomes a local renamed `name__wsN` (one generation per
declaration), so ownership, initialization, moves, borrows and reborrow
ancestry carry across entries exactly as they do between statements of one
function. Plain persistent variables an item reads become parameters of the
transcript function (their spelling comes from the declaration, or from the
type when it can be spelled back). Items that name no checked binding are
checked as separate functions and are not replayed. The transcript is
compiled after the entry, checked, and rolled back; it never executes. A
transcript diagnostic carries a note mapping its line back to the entry
file and line.
The entry itself has already passed the call-argument type check
(`W0004`, an error) against the real bindings, so the transcript skips
that check: a view type that differs from the binding's own (the shared
twin of a record with exclusive fields at a debugger stop) is the
ownership checker's to reject, with its own message.

**State and end of an entry.** After the check, the flow state at the end
of the transcript's outer block is recorded per generation. A checked owner
must be held or moved on every path of the entry (`safe: a checked session
owner must be held or moved on every path of an entry`). A successful entry
commits: the moved owners' globals are cleared, and the new generations and
states become the session state the next entry starts from.

**Replacement.** Redeclaring a checked name in a later entry retires the
old generation. If it still held an owner, the transcript destroys it at the
redeclaration (so a live borrow of it conflicts like a drop in a function),
and commit destroys it once at run time. Redeclaring a checked name twice in
the same entry is rejected. Redefining a function whose signature mentions a
checked type with a different checked contract is rejected (`safe:
redefinition changes a checked function contract that existing callers rely
on`), at the prompt or from a loaded file, because existing callers were
checked against the old contract.

**Cross-entry borrows.** A `ref`/`refmut` declared at the prompt borrows a
session owner exactly as a local would: the owner cannot be moved,
replaced or mutated incompatibly while a later entry still uses the
borrow, and a borrow cannot be used after its owner moved. Functions,
templates and nested forms cannot capture a checked session binding (`safe:
functions, templates and nested forms cannot use a checked session binding;
pass it as an argument`); the binding has to be passed as an argument.

**Failure and rollback.** An entry that fails to compile or to check rolls
back like any REPL error: no new generation, state change or replayed item
is published, and dangling loans or stale contracts never reach the next
entry. Checker caches keyed by retained type IDs are cleared before each
check, and trusted-runtime records are truncated with their sources on
rollback, so success-failure-success sequences check against the committed
state only. An entry that faults at run time is rolled back as well; the
checked bindings it replaced or whose state its analysis changes on some
path are discarded (`note: checked session bindings were discarded after
the fault; their owners are leaked, not dropped`), and later uses report
`safe: this checked session binding was discarded after a runtime fault`.
Other checked bindings keep their committed state. A leak is the safe
outcome: the session can no longer prove which of the owner's moves ran.

**Session end.** `:quit`, end of input, `-c`/`-e` exits and `:reset`
destroy every held session owner once, newest first, through the same
destructor `cleanup` emits (owned records recursively; the audited helper
for runtime-owned records). Moved, discarded and already-replaced owners are
not destroyed again. `:reset` then forgets all session state, so the next
entry starts from an empty transcript and re-imports re-read their sources:
an edited imported module is checked afresh, including its new contracts.
Options and the target are fixed for the life of a process, so there is no
option-change path to invalidate.

**Lifetime-labeled bindings.** Bindings whose checked types carry lifetime
labels are session bindings like any other: labeled references and slices
(`ref[a] cell* r = q`), inline borrowed records (`ref[x] holder h =
holder(a, 3)`, `refmut exclusive e = exclusive(a, 1)`, copies such as
`ref holder k = h`) and owners carrying borrowed groups (`own[y] stored* s
= store(a)`). The transcript replays each declaration as a labeled local,
so the loan ties a binding to the bindings it borrows across entries
exactly as within one function: the borrowed owner cannot be mutated,
moved or replaced incompatibly while a later entry still uses the labeled
binding, and once the owner was replaced or moved a later use reports the
checker's own diagnostic. A struct-valued initializer is copied into the
binding's persistent storage. Borrowed records have no destructor; an owner
carrying borrowed groups is destroyed like any session owner (its owned
fields, never the borrowed data) at replacement, `:reset` and exit, newest
first, so it is always retired before or with the owners it borrows.
Replacing such an owner is checked as a use of it (the transcript moves
it into its destruction), so it is rejected once an earlier entry changed
the data it borrows, which is conservative: the destruction itself does
not read that data. Fault discard applies unchanged. An inferred `h :=
holder(a, 3)` is rejected by the checker (`safe: unsupported type or
reference-bearing aggregate`), as it is for a local.

**Lock guards and threads.** The REPL gives each session per-thread
storage (docs/projects/threads.md, "In the REPL"), so `lib/safe_thread.w`
imports in process and its owners are session bindings. A guard
(`own[a] WSafeGuard[T]* g = safe_mutex_lock(m)`) is an owner carrying the
mutex's loan. It follows the labeled-binding rules above: the mutex
cannot be replaced, moved or destroyed while a later entry still uses the
guard, and `:reset` and exit destroy newest first, so a guard is always
released before or with its mutex. Releasing a guard unlocks its mutex
exactly once:

- `safe_guard_unlock(g)` moves the guard;
- a redeclaration of a held guard unlocks the old generation where the
  transcript destroys it, at the redeclaration and before the new
  initializer runs. That initializer may lock the same mutex again, so
  waiting for commit would deadlock. The entry calls the session's own
  destruction (`safe_session_replace_now`), which marks the generation
  dropped, so commit, `:reset` and exit skip it;
- `:reset` and exit release the guards still held and report them
  (`note: released N held lock guard(s) of the session`).

A guard the entry has already released is never unlocked a second time.
If an entry faults after taking a lock, the session follows fault discard:
it does not know whether the entry's unlock ran, so it leaks the guard
instead of unlocking it again. A replaced guard that was already released
is discarded with nothing leaked. A leaked guard leaves its mutex locked,
so `safe_mutex_try_lock` on that mutex reports it held and
`safe_mutex_lock` blocks forever. This loses liveness but not safety: no
second unlock can let two holders in, and nothing reads the payload
without a guard. Destroying the mutex later frees a locked lock word that
no checked thread can be waiting on. A checked thread can reach a mutex
only through a scoped `safe_thread_fork_join` loan, and the fault rules
below end the process when such a thread is still running. As in a
function, an entry that locks a mutex its own session guard holds waits
forever. Use `safe_mutex_try_lock` to probe.

Checked thread handles (`optown WSafeThread*`) held by session bindings are
joined when replaced, at `:reset` and at exit. A thread an entry starts can
outlive the entry, so the thread rules in threads.md apply. A fault on the
main thread while a thread started by the same entry is still running ends
the process, because that thread may borrow the abandoned entry frame. A
fault on another thread also ends the process. A fault or `:reset` while
older threads still run keeps the code and storage they may use. These
forms are rejected and nothing is replaced:
- a `thread_local` that does not fit the session's 64KB per-thread block
  (W0416);
- loading `lib/thread.w` again while threads still run on a copy a rollback
  kept.

`W_DEBUG_ALLOC` selects the session's allocator only: the session image
links its own `lib/memory.w`, and the REPL and wdbg keep the compiler that
hosts it on the free list (`malloc_host_freelist_mode`), so thread and
lock-guard sessions are tested under the guard allocator like the rest.

wdbg gives its debuggee the same per-thread block, so a debuggee may
declare `thread_local` and run `lib/thread.w` and `lib/safe_thread.w`
threads (other in-process compiles still reject `thread_local`, W0324).
Every debuggee thread can stop: a `debugger` statement, a breakpoint, a
step, a watchpoint or a fault stops the thread that reached it, and the
command loop runs on that thread, so `print`, conditions and `repl`
entries see its checked locals, its `thread_local` copies and its stack,
and a fault inside such an evaluation rolls back only that evaluation
(`tests/safe_session_debugger_threads_fixture.w`). The prompt names the
thread (`[thread N]`) when it is not the main one. Stops are serialized:
the compiler and the command loop keep their state in globals, so one
thread at a time owns a stop and a stop on another thread waits until the
owner resumes. A resume that single-steps (a step, a breakpoint re-arm, a
watchpoint scan) keeps ownership, so a step finishes on the thread that
started it. Consequences:
- other threads keep running while one is stopped;
- a thread that reaches a breakpoint deleted while it waited runs on
  without stopping;
- an evaluation that waits for a thread stopped behind the current one
  (joining it, or locking a mutex it holds) deadlocks.

The REPL keeps its rule: a stop on a thread an entry started ends the
process, because its command loop belongs to the main thread.

**Unsupported forms.** These fail explicitly instead of being
approximated: `--safe` on in-process entry points; checked declarations in
an entry that does not run (`:type`, `safe: an entry that is not run cannot
declare checked session bindings`); declaring, replacing or naming a checked
session binding from a nested entry (a stop inside a running entry, or any
debugger evaluation); `return`, `goto`, `defer` and `yield` in an item that
names a checked session binding; and the thread forms above. Owner assignment
to an existing persistent binding is rejected by the existing `owner
assignment requires a plain local or parameter` rule; declare a new
generation instead.

**Debugger evaluation.** wdbg checks its debuggee before running it. At a
stop, `print`, breakpoint conditions, logpoints and `repl` entries are the
same in-process entries, so they follow the same rules (breakpoint and
evaluation parity). When the selected frame has checked locals, the checker
re-analyzes that frame's function and reads its flow state:

- in the innermost frame, at the stop's statement;
- in an outer frame (`up`, `frame <n>`), which is suspended inside a call
  its statement makes, both before and after that statement, so moves the
  statement makes count (an owner moved into the call in progress is not
  held), while every borrow the statement uses -- including those the
  callee holds -- counts as in use and must still have every root it
  borrows held;
- a checked owner, reference, optional owner or reference, inline checked
  slice (`ref T[]`, `refmut T[]`) or inline borrowed record, labeled or
  not, that is definitely initialized there (and, for a borrow or an owner
  carrying borrowed groups, still used later by the program or known
  absent, so its loans are valid) is presented as a read-only view, a
  parameter of the entry's own check that never joins the replayed
  session: `ref T*` for owners (including `own[a] R*` owners carrying
  borrowed groups) and references, `optref T*` for optional ones
  (dereferencing still requires a presence check in the entry), `ref T[]`
  for slices (element writes are `safe: write through a shared
  reference`), and `ref[labels] R` for a borrowed record, `ref` or
  `refmut` (fields read through it, field writes are `safe: write through
  a shared reference`). A shared view of a record with `refmut` fields is
  not a valid checked type, so such a record (directly or through a nested
  `refmut[g] Inner` field) is viewed as `ref[labels] __wdbg_shared_R`: a
  twin of R's template with the same layout, field names and labels, every
  exclusive field made shared (`refmut` to `ref`, `optrefmut` to `optref`,
  a nested exclusive record to its own twin). The twin is defined ahead of
  the entry's checked transcript only; the entry still compiles against
  the frame's real local. Passing the view where `refmut R` is expected
  reports `safe: cannot make a mutable borrow from a shared reference`
  (after a type-mismatch warning naming the twin). Labels of pointers and
  slices are dropped: the view only reads, and its loans end with the
  entry;
- other checked locals are hidden; naming one reports why (`safe: this
  checked local is not definitely initialized and live at this debugger
  stop`; in an outer frame, `safe: this checked local is lent exclusively
  to the call this frame is suspended in` for a local, or the root of a
  reborrow, that the statement passes as `refmut` or as an owned record's
  exclusive group; `safe: arrays of checked values cannot be viewed at a
  debugger stop`, which is defensive: checked code cannot declare such an
  array (`safe: unsupported type or reference-bearing aggregate`); `safe:
  this checked
  local's type has no read-only view spelling at a debugger stop (generic
  or redefined target)`; `safe: checked locals are only available in
  analyzed functions at a debugger stop` when the frame is not in an
  analyzed function);
- assigning a view (`safe: checked debugger locals are read-only views at a
  stop; assign them in the program`) or moving out of it (`safe: owner
  requires new storage or an ownership transfer`) is rejected, and frame
  writes of checked locals are never copied back;
- `set` refuses checked locals and globals (`set: checked variables cannot
  be written by the debugger; their ownership state would go stale`), in
  process and in attach mode.

Plain locals are presented by value as before and still write back.
Attach mode (`--attach`) evaluates with its own read-only interpreter over
ptrace and runs no checked code in the target.

The hooks into the checker are two optional callbacks, zero outside
sessions: `safe_function_end_hook`, which `compiler/safe.w` calls with each
analyzed function before releasing its flow graph, and
`safe_call_argument_hook`, which sees each call argument's contract, roots
and reborrow parents while an outer frame's call statement is re-run.
`tests/safe_repl_session_test.w` and `tests/safe_session_debugger_test.w`
(each with an x64 twin) cover persistence, replacement, reset and exit
destruction counted under `W_DEBUG_ALLOC=1`, success-failure-success,
diagnostic recovery, fault discards, lifetime-labeled bindings (borrowed
records, owners carrying borrowed groups), lock guards
(`tests/safe_repl_thread_fixture.w`): locking and unlocking across entries,
replacement unlocking exactly once, a failed redeclaration, mutex
replacement rejected while a guard borrows it, fault discard, and the
releases `:reset` and exit report. They also cover checked thread handles
joined by replacement and `:reset`, `thread_local` and spawned threads at
the prompt, the parallel_for pool and redefinition, the capacity limit,
threads that outlive their entry across faults and `:reset`, faults and
stops on entry threads, wdbg's `thread_local` rejection, every other
unsupported form above, an imported-source edit across `:reset`, and the
debugger views (innermost and outer frames, optional, slice, record and
labeled views), conditions and rejections.

## Entry points, diagnostics and costs

`--bounds=off` and the streaming frontend are incompatible with checked
pointers, with or without `--safe`. Targets other than Linux x86/x64/arm64,
win64, arm64_darwin and wasm reject checked pointers. The in-process REPL
and debugger admit them under the session rules in "Persistent REPL and
debugger sessions" below; a requested `--safe` is still rejected by
in-process entry points, and the incremental compile API admits only scalar
functions. Compilation and structured checking run the same analysis before
an output file is published.

Ownership errors use diagnostic family `W0413`, with source spans and related
ownership/borrow locations. The plain output prints each related location as
a `= note: file:line:column: ownership or borrow originates here` line under
the error's source context, and `--json` carries it in the record's `related`
array. Safety errors do not depend on `--strict`.
Compiler sessions reset mode state; incremental option fingerprints include
`safe_mode`. Existing source closures and compiler-content hashes invalidate
build results when a contract, implementation or compiler changes.

Ownership graphs and borrow state are allocated only when checking is needed.
Application semantic retention also runs in ordinary retained compilation to
support flag-independent qualifier semantics. Its symbol lookup keeps a
bounded cache of 4,096 symbol-index positions. Each hint is checked against
the synchronized live table before reading the current name; source version,
owner, scope, name and declaration location still determine binding identity.
Scope rollback and reset cannot turn a recycled raw slot into an old binding.
The cache costs 16 KiB on x86 or 32 KiB on x64 per compiler session and is
released with retained semantic state. Runtime costs include
allocation, bounds checks and conditional destruction; moved slots are
cleared. Checked pointers add no reference counts or extra pointer words.
Functions with checked pointer parameters, results or locals are excluded
from the current inliner so optimization cannot erase a transfer or cleanup.

### Retained symbol-position cache validation

Retained semantic binding repeatedly searches the symbol table for an unchanged declaration position. Cache validated positions in a bounded 4,096-entry table, checking bounds and offsets after synchronization and retaining fresh name lookup and identity checks. Reset and release the cache with its owning state.

Production retained-AST regressions cover 24 functions with differing parameter lengths, error rollback and reset. Full validation passed 1,362 ordinary targets and 1,361 instrumented targets plus six compiler/API harnesses. Both Linux fixpoints, 48 architecture/root checks, native allocator guards and existing coverage floors pass. The coverage receipt is COMPLETE; all 14 changed executable compiler lines ran.

Seven alternating compiles of fixed `6b450a80` sources measured 1.62/1.62 seconds and 112,480 KiB median peak RSS before/after. Compiler output and prior callable/Windows-contract fixtures were byte-identical and executed on x86/x64. Fixed-corpus Callgrind instruction counts fell from 17,153,421,073 to 17,084,245,179 on x86 (0.40%) and 9,267,476,404 to 9,217,102,517 on x64 (0.54%). Both baseline and candidate used the same allocator fallback under Callgrind. The bounded cache reserves 16 KiB on x86 and 32 KiB on x64; these measurements establish only this corpus's result, not a general performance guarantee.

Part of #714 under #700/#644. Those issues remain open for their remaining acceptance gates.

### Measured costs

Measurements on a Linux x86_64 development host compare fixed-point x86
compilers from main `0ccebf65` and this implementation, using the same current
input sources and default optimization. Compile figures are medians of 11
alternating runs after warmup; wall time includes process startup and output
writing, and peak RSS comes from `/usr/bin/time`.

| Ordinary compilation | Main time | This branch time | Main peak RSS | This branch peak RSS |
| --- | ---: | ---: | ---: | ---: |
| `tests/safe_cost_manual_fixture.w` | 38.56 ms | 38.29 ms | 4,416 KiB | 4,896 KiB |
| `w.w` | 871.39 ms | 1,078.03 ms | 77,216 KiB | 106,592 KiB |

The larger corpus shows a real default-compilation cost: about 24% more time
and 38% more peak memory. Retaining application bindings before discovering
later contracts is necessary for the current flag-independent implementation;
reducing that retention cost is future work. The small legacy fixture's
executable is byte-identical between the two compilers.

Progress (2026-10-24, #714): a keyed `type_lookup_pointer`, debug line
tables that compare file names by pointer, cached interned file names and a
cheaper `retained_intern` comparison cut self-compile Ir by 14.3% on x86 and
9.8% on x64, with byte-identical output. They also make the count almost
independent of the checkout path. The retention work itself remains;
`safe_mode_instruction_growth.md` has the measurements.

On this branch, compiling the manual fixture took 38.69 ms / 4,672 KiB;
compiling `tests/safe_cost_fixture.w` with `--safe` took 48.56 ms / 6,464 KiB.
These equivalent programs allocate, use and destroy one integer a million
times and verify the same accumulated result. Median runtime over 21
alternating runs was 28.88 ms manual / 28.87 ms checked on x86, and
31.33 ms / 31.82 ms on x64. These small differences are host-sensitive, not
a general performance guarantee. Both reported 264 KiB peak RSS at the
measurement tool's resolution. Checked cleanup adds 26 bytes to `.text` on
x86 and 32 on x64; alignment leaves total ELF sizes unchanged at 114,952 and
135,696 bytes respectively.

The committed fixtures make the corpus repeatable:

```sh
bin/wv3 --quiet w.w -o bin/safe_measure_compiler
bin/wv3 --quiet tests/safe_cost_manual_fixture.w -o bin/safe_cost_manual
bin/wv3 --quiet --safe tests/safe_cost_fixture.w -o bin/safe_cost
bin/safe_cost_manual
bin/safe_cost
```

Use a fixed-point compiler from main for the baseline, from this same source
directory. Add `x64` for the 64-bit runtime comparison. The ordinary
`./wbuild wbench_compare` gate also passes without changing its baseline.

The returned-reference extension was also compared against main `4b3d7fbd`
on the same current sources, using fixed-point x86 compilers. The following
are medians of seven alternating runs after warmup on a shared Linux host;
wall time includes startup and output, and RSS comes from `/usr/bin/time`.

| Existing corpus | Main time | Extended time | Main peak RSS | Extended peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Manual cost fixture | 37.26 ms | 40.01 ms | 4,992 KiB | 4,896 KiB |
| Checked cost fixture (`--safe`) | 47.50 ms | 50.24 ms | 6,784 KiB | 6,464 KiB |
| `w.w` | 1,080.19 ms | 1,079.44 ms | 106,704 KiB | 106,816 KiB |

Both existing cost fixtures produce byte-identical executables before and
after the extension on x86 (114,952 bytes) and x64 (135,696 bytes), and all
four binaries execute successfully. The benchmark regression gate also
passes. These measurements cover the existing corpus; broader returned-view
workloads still need measurement.

### Named lifetimes, aggregates and storage

The following measurement compares the fixed-point x86 `wv3` compiler from
`origin/main` at `e44be9c7` with the implementation at `b28642e4`. Both compiled
the same current source corpus with default optimization. After one warmup,
five alternating baseline/current runs supplied the medians below. Elapsed
time includes process-launch measurement overhead; `/usr/bin/time` supplied
peak RSS. No team builds or tests ran during this measurement window;
unrelated shared-host load remained possible.

| Corpus / emitted target | Baseline time | Current time | Baseline peak RSS | Current peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Manual cleanup / x86 | 64.23 ms | 81.37 ms | 5,120 KiB | 5,120 KiB |
| Manual cleanup / x64 | 73.61 ms | 75.18 ms | 5,120 KiB | 5,120 KiB |
| Checked cleanup / x86 | 108.36 ms | 96.57 ms | 6,912 KiB | 6,912 KiB |
| Checked cleanup / x64 | 123.21 ms | 120.91 ms | 6,912 KiB | 6,912 KiB |
| `w.w` / x86 | 2,117.76 ms | 2,198.00 ms | 107,712 KiB | 108,832 KiB |

On `w.w`, this sample is about 3.8% slower with 1.0% more peak memory.
Short-fixture timing remains noisy and does not establish a general overhead
bound. Both manual and checked fixtures produce byte-identical executables
across the two compilers on each architecture: 123,200 bytes on x86 and
144,000 bytes on x64. All eight binaries execute successfully. The plain
owner cleanup path preserves its previous instruction sequence; aggregate
destruction and growable storage incur their explicit allocation/drop costs.
These existing fixtures do not characterize every new aggregate or
collection workload.

## Validation

`safe_mode_test` exercises accepted and rejected programs on x86 and x64,
with and without the flag. `safe_runtime_test` uses the guard allocator to
observe leaks and duplicate destruction across transfer, replacement,
parameters, return, break, continue and fall-through cleanup.
`safe_cli_test` covers option order, structured conflicts and in-process
`--safe` rejection. The parser-generator grammar includes the contextual qualifiers
and unsafe blocks. Self-host fixpoints, the full suite, cross-architecture
compiler checks and changed-line coverage remain the release gates.

Returned-reference regressions additionally cover shared and mutable views,
nested calls and reborrows, field and array-element views, recursion, aliases,
imports and forward declarations. Negative cases cover local/owner escapes,
ambiguous signatures, mutable upgrades, live-borrow mutation and moves,
branch and loop paths, conflicts during argument evaluation, pointer/slice
representation confusion with nonfatal warnings, and buffer-metadata
borrows that could escape or corrupt bounds. The guard
allocator also checks destruction after a returned mutable borrow ends.

The original implementation passed all 1,193 full-suite targets, both
self-host fixpoints, 43 architecture/root checks and the performance gate.
Coverage completed the same 1,193 targets and reached 835 of 862 changed
executable compiler lines (96%, above the 80% floor). Compiler line/branch
coverage reached 95.1% / 84.9%; coverage floors were raised to retain the gain.

The returned-reference extension adds 59 regression cases and passes all
1,205 full-suite targets, both self-host fixpoints, 46 architecture/root
checks and the benchmark gate. The instrumented suite also passes all
1,205 targets and reaches 46 of 46 changed executable compiler lines (100%).
Compiler line/branch coverage is 95.1% / 85.0%; the compiler branch floor
was raised from 84.2% to 84.3%. These are regression measurements, not a proof
of soundness or Rust-level language coverage.

The lifetime/aggregate/storage extension adds matrices for 84 named-lifetime
programs (including 24 deterministically generated interactions), 61 slice
programs, 65 borrowed-aggregate programs, 63 owning-aggregate programs and
69 collection programs. They run on x86 and x64 through compilation and
structured checking, with and without `--safe`; rejected cases must leave
no output artifact. Additional tests cover runtime source pins, erased or
mismatched declarations, large raw type graphs and allocation arithmetic.

The runtime fixtures include 100,000 repeated view/record copies, returned
and nested views, empty views, byte strings with embedded NULs, constructor
argument ordering, reverse field destruction and replacement/exit paths.
Twenty-six guard-allocator runs cover default, inline and register-disabled
configurations where applicable. Ten Memcheck runs cover the five runtime
fixtures on both architectures: zero errors, zero outstanding blocks, and
130 allocations matched by 130 frees. Slice descriptor stress performs no
heap allocations. The
[collection example](../../tests/safe_collection_runtime_fixture.w) combines
growable storage, returned views, borrowed slice fields, whole-owner moves
and recursive destruction in one program.

The pre-CI-fix implementation at `b28642e4` passed all 1,237 targets from
`./wbuild -j 6 tests verify_x64 wbench_compare`, including both self-host
fixpoints and the benchmark gate. Its instrumented full suite passed all
1,236 of its targets and reaches 636 of 653 changed executable compiler
lines (97%). Compiler line/branch coverage is 95.3% / 85.5%; code-generator
coverage is 97.0% / 88.5%. Coverage floors retain the measured gains.
Compiler checks pass for x86, x64, win64, arm64 and arm64_darwin, along with
six manifest-selected architecture/root checks. These checked compiler
portability; that release supported checked applications only on Linux
x86/x64. The follow-on implementation adds win64 as described above.
Independent review found an evaluation-order lifetime hole in
projected stores and indices; temporary backing-storage reservations and
15 positive/negative regression cases cover the fix. These results remain
regression evidence, not a proof of soundness or Rust-level maturity.

The separate required-AST CI suite exposed missing parsing for checked-pointer
casts and legacy slice-descriptor casts in the audited runtime. The AST parser
now handles these types transactionally, including lifetime-label storage.
Buffer and collection runtime tests explicitly compile with `--ast-required`
in the ordinary suite too. Parser regressions cover both compiler hosts and
target architectures, contextual qualifier names, nested aliases, lifetime
arena growth, and unsafe casts that must still reach the safe-mode checker.

### Follow-on extension validation

The combined optional-reference, control-flow, defer, method, generic,
mutable-record, owned-buffer, arena and win64 changes passed 1,288 targets
from `tests`, `verify_x64`, `wbench_compare` and the six explicit safe-mode
win64 runtime targets. This includes both self-host fixpoints and the
performance regression gate. All 48 manifest-selected architecture/root
checks passed, along with direct win64 and ARM64 compiler checks. Compiler
portability checks do not admit checked applications on unsupported targets.
The separate `tests_win64` suite also passed all 20 targets under Wine,
including its self-host fixpoint.

The isolated instrumented `tests` suite passed all 1,281 targets and every
compiler/API harness, with a COMPLETE receipt. Changed executable compiler
coverage from the follow-on baseline `666ccd52` was 477/497 lines (95%, above
the 80% gate); the complete branch diff against `origin/main` reached
521/541 lines (96%). Compiler line/branch
coverage reached 95.4% / 85.8%, code-generator coverage 97.1% / 88.7%, and
diagnostic-site coverage 51.5%. Coverage floors were raised to retain those
gains. The ordinary 1,288-target run additionally includes the performance
gate and six win64 runtime targets, accounting for the count difference.

The new source matrices exercise compilation and structured checking on
x86/x64 with and without `--safe`; accepted cases execute, and rejected cases
must leave no output artifact. The mutable-record matrix includes 43 cases,
the generic matrix 20 cases, and a separate 12-case generic interaction
matrix checks aliasing, argument order, recursive calls and optional results.
Required-AST and optimization variants cover the admitted paths.

Independent review found two interaction defects during implementation:
`break` could bypass checker scope invalidation, and a new loop iteration
could revive a stale reference by reinitializing its backing binding. Jump
paths now invalidate every exited lexical scope, and ending a backing
lifetime invalidates surviving borrowed values before that binding can be
reused. Permanent tests cover copied references, helper returns, nested
switches, range/while loops, mutable reborrows and valid cleared-reference
controls.

Eight rebuilt runtime fixtures ran on both Linux architectures through
`wgrind --native` with explicit leak reports and through Memcheck: 32 runs,
zero errors or outstanding blocks, and 1,894 allocations matched by 1,894
frees in the 16 Memcheck runs. Win64 guard-allocator tests run under Wine
with default, register-disabled/inlining-disabled and inline modes where
applicable. These results cover the documented bounded subset; issue #644
remains open for the remaining roadmap.

#### Follow-on measured costs

Fixed-point x86 compilers from baseline `666ccd52` and the implementation
at `aac4ceaf` were compared after one warmup using seven alternating measured
runs. No team builds or tests ran during the measurement window; unrelated
shared-host load was still possible. Times include process startup/output,
and peak RSS is from `/usr/bin/time`.

| Input / emitted target | Baseline time | Current time | Baseline peak RSS | Current peak RSS |
| --- | ---: | ---: | ---: | ---: |
| Manual cleanup / x86 | 40.52 ms | 39.11 ms | 4,896 KiB | 5,120 KiB |
| Manual cleanup / x64 | 47.04 ms | 44.90 ms | 5,120 KiB | 4,896 KiB |
| Checked cleanup / x86 | 50.80 ms | 51.68 ms | 6,892 KiB | 6,688 KiB |
| Checked cleanup / x64 | 58.71 ms | 56.65 ms | 6,688 KiB | 6,688 KiB |
| `w.w` / x86 | 1,119.48 ms | 1,117.04 ms | 110,400 KiB | 110,624 KiB |

Manual cleanup and `w.w` use the same current source corpus. The checked
fixture source is unchanged, but each compiler uses its own checkout's
audited runtime: the baseline correctly rejects the updated guard allocator
because its implementation hash differs. Consequently the checked columns
are not a byte-equivalence comparison. Both manual executables are identical
across compilers, at 123,200 bytes on x86 and 144,000 on x64. Checked binaries
have those same file sizes, and all eight fixture executables run correctly.

The compiler input shows about 0.2% less elapsed time and 0.2% more peak
memory in this sample; this does not establish a general performance bound.
These existing cost fixtures measure compatibility and basic owner cleanup,
not the throughput of every new container or generic workload.

### Direct outlives contracts (Wave 1)

The first step of [#695](https://github.com/reardan/w/issues/695) adds 35
accepted/rejected cases to the lifetime matrix, checked and compiled on
x86/x64 with and without `--safe`. Accepted programs execute; rejected
programs leave no executable. Cases cover transitive constraints, cycles,
result-only labels, aliases, renamed/reordered/redundant forward contracts,
unused and later declarations, imports, recursion, optional/mutable results,
loop liveness and conflicting mutations or moves.

The ordinary suite, Linux x86/x64 self-host checks, Windows runtime fixture
and benchmark gate passed together: 1,330 targets. The inherited `NO_COLOR`
setting was removed for color-diagnostic tests; Windows execution used an
isolated Wine prefix because the host's shared prefix lacked a repository
drive mapping. All 48 manifest-selected architecture/root checks passed.

The instrumented full suite passed 1,328 targets and every compiler/API
harness, with a COMPLETE receipt. Tests reached 54/56 changed executable
compiler lines (96%); existing directory coverage floors passed unchanged.

The new aggregate/slice runtime fixture preserves owner replacement and
cleanup across 100 iterations. Native guard checks and Memcheck passed on
both Linux architectures with explicit leak reports; each Memcheck run
observed three allocations and three frees, zero outstanding blocks and
zero errors. The same fixture passed under Wine.

Seven alternating runs compared the pinned-seed-built baseline compiler at
`46b096f1` with the updated compiler, both compiling that baseline's `w.w`
from the same checkout. Median elapsed time was 1.62 s before and 1.63 s
after; median peak RSS was 111,504 KiB before and 111,584 KiB after. Emitted
binaries were byte-identical. These `/usr/bin/time` measurements include
startup/output and overlapped shared-host test activity; they establish
neither a speedup nor a general performance bound. Outlives clauses add
compiler metadata only, with no new runtime allocation or representation.

This step does not complete #695 or the broader #644 roadmap. Higher-ranked
contracts and richer aggregate ownership retain their separate implementation
gates. The following step extends these clauses through concrete generics.

### Generic outlives contracts (Wave 1)

Concrete specialization extends the direct contract rules through explicit,
inferred, imported, nested and recursive generic calls. Nineteen additional
accepted/rejected lifetime cases exercise these paths on x86/x64, checking and
compiling with and without `--safe`. A metadata regression checks independent
snapshots after raw-contract changes and retained-arena rollback/reuse.
The imported generic runtime fixture also preserves replacement and cleanup
under default, disabled and enabled optimization, including Windows execution.

Native guards and Memcheck pass on both Linux architectures. Each Memcheck
run observes three allocations and three frees, no outstanding blocks and
zero errors. This uses `wgrind` to expose W allocator operations to Memcheck.

Seven alternating compiles of baseline `d35422c7` produced byte-identical
binaries with the baseline and current compilers. Median elapsed time was
3.57 s before and 3.01 s after; median peak RSS was 111,584 KiB for both.
These runs overlapped other shared-host workloads, so the timing difference
is not evidence of a speedup. Raw and retained type descriptors each gain a
metadata pointer; constrained signatures additionally own their normalized
rows, and retained snapshots copy them. Constrained generic headers use the
retained-source reparse path. Application ABI, allocation and cleanup are
unchanged. Higher-ranked contracts and the remaining #695 deliverables are
still required.

### Quantified callable contracts (Wave 1)

The callable extension adds 47 accepted/rejected programs. The matrix checks
and compiles each with and without `--safe` on x86/x64, executes accepted
programs and verifies rejected programs leave no executable. It covers
independent nested scopes, alpha-equivalent aliases and forwards, imported
factories, outlives bounds, initialization, raw escapes, conflicting arguments,
owner transfers and checked slice/record calling conventions.

Ordinary validation passed 1,340 targets: the full suite, both Linux fixpoints,
the Windows runtime fixture and the CI compiler benchmark gate. All 48
manifest-selected architecture/root checks passed. The runtime fixture also
passes default, disabled and enabled optimization modes. Native heap guards
and Memcheck pass on x86/x64 with 153 allocations/frees, no outstanding blocks
and zero errors; the fixture also executes under Wine.

Seven alternating compiles of baseline `792fefbb` produced byte-identical
binaries with both compilers. Median elapsed time was 1.65 s before and 1.71 s
after; median peak RSS was 111,360 and 111,584 KiB. Shared-host timing is
diagnostic, not a general performance bound.

The additional program benchmark's self-compile rows exceed its older
`tests/bench/baseline.txt` limits on both baseline main and this change. Main's
x86/x64 self compiles measured 17,142,654/9,237,500 kIr and emitted
2,867,908/3,376,520 bytes; this change measured 17,766,652/9,591,969 kIr and
2,876,100/3,384,712 bytes. Thus this step adds about 3.6%/3.8% instructions and
0.3%/0.2% output size to that workload. Every application workload passed.
The separate CI compiler benchmark (`wbench_compare`) passed its committed
limits. The older program baseline remains unchanged; its existing self
regression still needs investigation in the performance workstream.

A raw callable signature and each retained snapshot store normalized relation
rows; retained binding metadata gains an entry-protocol flag. Function values
remain ordinary code pointers, with no closure environment, reference counting
or per-call allocation. Owners use the existing move/drop protocol, and
checked slices and records keep their inline ABI. Capturing environments and
the remaining aggregate work retain separate gates under #695/#696/#644.

Instrumented validation passed 1,338 targets and every compiler/API harness
with a COMPLETE receipt. Tests reached 172/176 changed executable compiler
lines (97%). Compiler branch coverage increased from 85.8% to 86.0%; its
floor rose from 85.1% to 85.3%, preserving the existing margin. Other
directory floors remain unchanged.


### Callable compatibility fast paths (#714)

Quantified-callable alias matching now follows the existing equal-type,
scalar, pointer-depth, GPU-domain and ordinary pointer-name fast paths.
Distinct checked callable aliases still reach contract-aware matching;
the retained safety pass still proves the exact normalized contract before
publishing code. This changes compiler work, not application semantics.

A fixed corpus at `89bf96d2` compares the original compiler with this change.
Both compilers emit byte-identical `w.w` binaries: 2,876,100 bytes on x86 and
3,384,712 on x64. Fresh paired Callgrind runs measured 17,753,467 versus
17,053,777 kIr on x86 and 9,588,565 versus 9,224,395 kIr on x64, reductions
of about 3.9% and 3.8%. Seven alternating native compiles measured median
elapsed time of 1.67 s versus 1.66 s and median peak RSS of 112,256 KiB for
both. Shared-host wall time does not establish a general speedup.

The checked/manual allocation corpus and callable owner/slice/record fixture
also emit byte-identical binaries for both Linux architectures under default,
`--no-regs --no-inline`, and `--inline` modes: 18 before/after comparisons.
Every binary executes successfully. Five alternating default-mode runs give
these median times; identical machine code makes the small differences noise,
not an application optimization claim:

| Fixture | x86 before/after (ms) | x64 before/after (ms) |
| --- | --- | --- |
| Checked allocation | 33.23 / 32.34 | 32.94 / 31.30 |
| Manual allocation | 32.30 / 32.47 | 31.80 / 31.30 |
| Callable runtime | 0.23 / 0.26 | 0.18 / 0.17 |

This is one bounded step under #714/#700. Retention costs, the accumulated
self-compile baseline gap and broader ownership-preserving optimization
remain required. No benchmark baseline is refreshed by this change.

The full suite, both Linux fixpoints, Windows runtime and CI compiler benchmark
passed together: 1,340 targets. All 48 architecture/root checks and the
existing 47-case callable matrix pass. Native guards and Memcheck pass on
x86/x64 with 153 allocations/frees and zero leaks/errors. Focused compiler
instrumentation runs both callable matrices and reaches the single changed
executable line (1/1, 100%); full aggregate coverage remains a CI gate.

### Nested borrowed records (Wave 1)

Twenty-seven accepted/rejected programs exercise nested construction, aliases,
imports, renamed forward contracts, returned records, checked callbacks,
shared/mutable projections, sibling origins, branch-selected returns, local
escapes, descriptor addresses and shape bounds. Every case is checked and
compiled on x86/x64 with and without `--safe`; accepted programs execute and
rejections leave no executable.

The full suite, both Linux fixpoints, Windows runtime and CI compiler benchmark
passed together: 1,343 targets. All 48 manifest-selected architecture/root
checks passed. The runtime fixture covers nested records and slices across
returned temporaries, callback copying, stack clobbers, owner replacement and
mutable loop reborrows. It passes the Linux optimization variants and Wine.
Native guards and Memcheck pass on both Linux architectures with 102
allocations/frees, no outstanding blocks and zero errors.

Seven alternating compiles of the callable baseline `89bf96d2` produced
byte-identical compiler output. Median elapsed time was 1.66 s for both
compilers; median peak RSS was 112,032 KiB before and 112,256 KiB after.
The existing checked callable runtime fixture also produced byte-identical
x86/x64 executables, and both versions execute successfully. These shared-host
measurements do not establish a general performance bound. Nested validation
uses bounded compile-time recursion; application layout, allocation and
cleanup are unchanged.

This step implements nested single-group support. Multiple independent groups,
mixed ownership, replacement and partial moves remain required under #695;
this step does not close #695 or #644.

Instrumented validation passed all 1,341 targets and every compiler/API harness
with a COMPLETE receipt. Tests reached all 24/24 changed executable compiler
lines (100%). The measured directory percentages and existing floors remain
unchanged from the callable baseline.

### Independent borrowed-record groups (Wave 1)

Forty accepted/rejected programs exercise positional groups, disjoint mutable
fields, shared extraction through mutable wrappers, named-result selection,
wrong-group returns, nested/repeated mappings, aliases, forwards, quantified
callbacks, optional results, branch joins, loops and expanded-slot bounds.
Each is checked and compiled with and without `--safe` on x86/x64; accepted
programs run and rejected programs leave no executable. A compiler API test
mutates the last expanded relation row, rolls back and reuses the retained
arena, and verifies that raw labels/rows and prior snapshots stay independent.

Validation passed 1,346 ordinary targets (full suite, both Linux fixpoints,
Windows runtime and compiler benchmark), all 48 architecture/root checks, and
1,344 instrumented targets plus all six compiler/API harnesses. The receipt is
COMPLETE; 320/321 changed executable compiler lines are reached (99%). Compiler
line/branch coverage rises to 95.5/86.1%, with floors raised to 94.7/85.4%.

The runtime fixture covers imported factories, multi-group callback copies,
owned allocation replacement and nested disjoint mutable access across Linux
optimization modes and Wine. Native guards and Memcheck on both Linux targets
report 103 allocations/frees, zero outstanding blocks and zero errors.

Seven alternating compiles of the same `c74f3152` corpus produce byte-identical
compiler output. Median time is 1.67/1.70 s and median peak RSS is
112,224/112,400 KiB before/after; shared-host timing is not a general bound.
Existing callable runtime fixture binaries are also byte-identical on x86/x64
and execute successfully. Lifetime-group metadata is compile-time only.
Mixed owned/borrowed fields, replacement and partial moves remain required
under #695/#644; this step closes neither issue.

### Owners carrying shared borrowed groups (Wave 1)

Forty-two accepted/rejected cases exercise explicit owner lifetime groups,
construction, aliases, forwards, direct/generic/quantified calls, nested owned
children, shared borrowed records, replacement joins, scope exit, deferred return
reservations and escape rejection. The matrix checks and compiles each program
with and without `--safe` on x86/x64, runs accepted programs, and requires no
artifact after rejection. Fresh multi-label generic arguments force speculative
type storage to grow. A metadata test verifies independent owning labels after
retained rollback and arena reuse.

Validation passed 1,349 ordinary targets (full suite, both Linux fixpoints,
Windows runtime and compiler benchmark), all 48 architecture/root checks,
pinned-seed bootstrap and parser generation. Instrumented validation passed
1,347 targets and all six compiler/API harnesses, with a COMPLETE receipt.
Changed compiler-line coverage is 242/246 (98%). Compiler line coverage reaches
95.6%; its floor rises to 94.8%. Existing branch floors remain unchanged.

The runtime fixture covers imported factories, owner and slice callbacks,
nested extraction, whole replacement and return/break/continue cleanup. It
passes Linux optimization variants and Wine. Native guards and Memcheck on
x86/x64 report 337 allocations/frees, no outstanding blocks and zero errors.

Seven alternating compiles of the fixed `8abe5b62` corpus measure 1.69/1.68 s
median and 113,152/113,376 KiB median peak RSS for baseline/new compilers. Compiler
output is byte-identical, as are the prior callable runtime fixtures on x86/x64;
all fixture binaries execute. These shared-host timings do not establish a
general performance bound. No runtime layout or allocation changes are needed
for external lifetime metadata.

This step covers shared fields. Exclusive fields, whole-owner views, field
replacement and partial moves retain their separate required gates under #695;
#695 and #644 remain open.

### Shared mixed-owner views (Wave 1)

Twenty-three additional accepted/rejected cases validate nonconsuming mixed-owner
views, direct/generic/quantified calls, nested owned children, multi-group inline
records, loop liveness and descriptor/data escape rejection on x86/x64 with and
without `--safe`. Moving or replacing a viewed owner, mutating retained backing
data, or upgrading shared access is rejected without producing an executable.

Validation passed 1,352 ordinary targets (full suite, both Linux fixpoints,
Windows runtime and compiler benchmark), all 48 architecture/root checks,
pinned-seed bootstrap and parser generation. Instrumented validation passed
1,350 targets and all six compiler/API harnesses with a COMPLETE receipt.
Changed compiler-line coverage is 29/29 (100%). Directory coverage and floors
remain unchanged, including the inherited 94.8% compiler line floor.

The runtime fixture checks imported shared helpers, callbacks, once-only
receiver evaluation, nested extraction and replacement after views expire. Linux
optimization variants and Wine pass. Native guards and Memcheck on x86/x64
report 406 allocations/frees, zero errors and no outstanding blocks.

Seven alternating compiles of the fixed `c5d27a6f` source corpus measure 1.68 s
median and 113,824 KiB median peak RSS for both compilers. Compiler output and
prior callable/mixed-owner runtime fixtures are byte-identical on x86/x64;
all fixture binaries execute. These shared-host measurements do not establish
a general performance bound. Shared views add no runtime allocation or layout.

### Exclusive mixed-owner fields (Wave 1)

Thirty-four accepted/rejected programs exercise per-group shared/exclusive
access, nested owned children, mutable return contracts, callbacks, deferred
work, moves, replacement, scope exits and reborrow-cycle rejection. Every case
is checked and compiled on x86/x64 with and without `--safe`; accepted programs
execute and rejected programs leave no executable. A type-table API regression
reuses retained type IDs with changed field access kinds and verifies cache reset.

The full suite, both Linux fixpoints, Windows runtime and compiler benchmark
pass 1,355 targets. All 48 architecture/root checks pass. Instrumented validation
passes 1,353 targets and all six compiler/API harnesses with a COMPLETE receipt;
85/86 changed executable compiler lines are reached (98%). Compiler coverage is
95.6/86.0% line/branch, preserving the existing 94.8/85.4% floors.

Linux optimization variants and Wine pass. Native guards and Memcheck on both
Linux architectures report 232 allocations/frees, no outstanding blocks and
zero errors. Seven alternating compiles of the fixed shared-view baseline
sources produce byte-identical compiler output, with median time 1.94 s and
peak RSS 113,824 KiB for both compilers. Previous callable and mixed-owner runtime
fixtures are byte-identical on x86/x64 and execute successfully. Shared-host
measurements do not establish a general performance bound.

Field replacement, disjoint child borrowing and partial moves retain separate
required gates under #695/#644; this step closes neither issue.

### Direct owned-field replacement (Wave 1)

Thirty-one accepted/rejected programs exercise direct replacement, named owner
requirements, child borrows, callbacks, generics, mixed-child group mapping,
loops, local escapes, containing-owner self-reference and reborrow cycles.
Every case is checked and compiled on x86/x64 with and without `--safe`;
accepted programs execute and rejected programs leave no executable.

The full suite, both Linux fixpoints, Windows runtime and compiler benchmark
pass 1,358 targets. All 48 architecture/root checks pass. Instrumented validation
passes 1,356 targets plus all six compiler/API harnesses with a COMPLETE receipt;
85/86 changed executable compiler lines are reached (98%). Existing compiler
and code-generator line/branch floors remain satisfied, with unchanged rounded
directory percentages from the exclusive-owner baseline.

The imported runtime fixture covers repeated recursive and opaque-buffer drops,
once-only factories, callback results, source-owner transfers, shared/exclusive
mixed children, return, break and continue. Linux optimization variants and
Wine pass. Native guards and Memcheck on both Linux architectures report 537
allocations/frees, no outstanding blocks and zero errors.

Seven alternating compiles of the fixed `69d5ed0a` compiler sources produce
byte-identical output. Median elapsed time is 1.72/1.68 s and peak RSS is
113,728/114,048 KiB before/after. Previous callable and mixed-owner runtime
fixtures are byte-identical on x86/x64 and execute successfully. Shared-host
measurements do not establish a general performance bound. Borrowed-field
replacement, disjoint borrowing and partial moves retain separate required
gates; this step closes neither #695 nor #644.

### Borrowed-field replacement through unique owners (Wave 1)

Thirty-three accepted/rejected programs cover shared/exclusive pointers, slices,
inline borrowed records, independent and repeated groups, aliases, generic and
indirect calls, branches, loops, deferred returns, local escapes, parent moves,
sibling obligations and reborrow cycles. Each case is checked and compiled on
x86/x64 with and without `--safe`; accepted programs execute and rejected ones
leave no executable. Older mixed-owner and borrowed-wrapper tests assert the
new acceptance boundary and retained unique-owner requirement.

Validation passes 1,361 ordinary targets (full suite, both Linux fixpoints,
Windows runtime and compiler benchmark), all 48 architecture/root checks, and
1,359 instrumented targets plus all six compiler/API harnesses. The coverage
receipt is COMPLETE; 10/11 changed executable compiler lines are reached (90%).
Compiler coverage remains 95.6/86.0% line/branch and existing floors pass.

Linux optimization variants and Wine pass. Native guards and Memcheck on both
Linux architectures report six allocations/frees, no outstanding blocks and
zero errors. Seven alternating compiles of fixed `2d1e82d3` sources produce
byte-identical compiler output; previous callable and mixed-owner runtime
fixtures are also byte-identical and execute on x86/x64. Median time is
2.18/1.87 s and peak RSS is 113,824/114,048 KiB before/after. These shared-host
measurements are not a general performance bound. Disjoint borrowing and partial
moves retain separate required gates; this step closes neither #695 nor #644.

### Disjoint owned-child paths (Wave 1)

Twenty-six accepted/rejected cases cover sibling child borrows and replacement,
ancestor conflicts, shared and exclusive views, callbacks, loops, cleanup,
opaque collection siblings and conservative fallback. Every case is checked
and compiled on x86/x64 with and without `--safe`; accepted programs execute
and rejected programs leave no executable.

Validation passes 1,364 ordinary targets, both Linux fixpoints, Wine and the
compiler benchmark, all 48 architecture/root checks, and 1,362 instrumented
targets plus six compiler/API harnesses. The coverage receipt is COMPLETE;
76/76 changed executable compiler lines are reached (100%). Compiler branch
coverage rises to 86.1%; its floor rises from 85.4% to 85.5% to preserve the gain.

Linux optimization variants and Wine pass. Native guards and Memcheck report
119 allocations/frees with zero errors or outstanding blocks on both Linux
architectures. Seven alternating compiles of fixed `4dcda820` sources produce
byte-identical compiler output; prior callable and mixed-owner fixtures are
byte-identical and execute on x86/x64. Median time is 3.79/3.56 s and peak RSS
114,048/113,888 KiB before/after on the shared host. These measurements do not
establish a general performance bound. Partial moves and scalar field paths
retain separate gates; neither #695 nor #644 closes.

### Direct owned-child partial moves (Wave 1)

Forty-three accepted/rejected programs cover direct child extraction, missing
children, branches, loops, callbacks, generic calls, replacement, parent borrows
and moves, mixed-group provenance and cleanup exits. Every case is checked and
compiled on x86/x64 with and without `--safe`; accepted programs execute and
rejections leave no executable. The emitted move clears its source slot before
cleanup can observe it; initialized siblings retain their separate state.

Validation passes 1,367 ordinary targets, both Linux fixpoints, Windows runtime
and compiler benchmark, all 48 architecture/root checks, and 1,365 instrumented
targets plus six compiler/API harnesses. The coverage receipt is COMPLETE;
61/62 changed executable compiler lines are reached (98%). Rounded directory
coverage is unchanged from the disjoint-field prerequisite and retains its
raised compiler branch floor.

Linux optimization variants and Wine pass. Native guards and Memcheck report
21 allocations/frees with zero errors or outstanding blocks on both Linux
architectures. Seven alternating compiles of fixed `37477e19` sources produce
byte-identical compiler output; prior callable and mixed-owner fixtures are
byte-identical and execute on x86/x64. Median time is 3.26/3.19 s and peak RSS
113,888/113,984 KiB before/after on the shared host. These measurements do not
establish a general performance bound. Scalar disjointness and nested moves
retain separate gates; neither #695 nor #644 closes.

### Disjoint scalar fields and plain construction (Wave 1)

Twenty-seven accepted/rejected programs plus an explicit nonfatal-warning
nominal-type rejection cover scalar and inline-record siblings, arrays,
ancestors, mutable borrows, callbacks, loops and complete pointer-free record
construction. Every matrix case is checked and compiled on x86/x64 with and
without `--safe`; accepted programs execute and rejections leave no executable.

Validation passes 1,370 ordinary targets, both Linux fixpoints, Windows runtime
and compiler benchmark, all 48 architecture/root checks, and 1,368 instrumented
targets plus six compiler/API harnesses. The coverage receipt is COMPLETE;
29/30 changed executable compiler lines are reached (96%). Compiler branch
coverage rises to 86.2%; the floor rises to 85.6%, preserving the prior margin.

Linux optimization variants and Wine pass. Native guards and Memcheck report
six allocations/frees with zero errors or outstanding blocks on both Linux
architectures. Seven alternating compiles of fixed `ada3ddb9` sources produce
byte-identical compiler output; prior callable and mixed-owner fixtures are
byte-identical and execute on x86/x64. Median time is 1.73/1.72 s and peak RSS
114,208 KiB for both compilers on the shared host. These measurements do not
establish a general performance bound. Nested moves and replacement retain
separate gates; neither #695 nor #644 closes.

### Nested owned-child partial moves (Wave 1)

Twenty-three accepted/rejected programs cover stable nested extraction,
initialized siblings, whole-child and parent borrows, callbacks, generics,
external groups, branches, loops and cleanup exits. Each case is checked and
compiled on x86/x64 with and without `--safe`; accepted programs execute and
rejections leave no executable. Whole-child borrowing verifies all descendants,
so a missing grandchild cannot be hidden behind a borrowed child pointer.

Validation passes 1,373 ordinary targets, both Linux fixpoints, Windows runtime
and compiler benchmark, all 48 architecture/root checks, and 1,371 instrumented
targets plus six compiler/API harnesses. The coverage receipt is COMPLETE;
21/23 changed executable compiler lines are reached (91%). Existing coverage
floors pass, including the preceding 85.6% compiler branch floor.

Linux optimization variants and Wine pass. Native guards and Memcheck report
332 allocations/frees with zero errors or outstanding blocks on both Linux
architectures. Seven alternating compiles of fixed `9200791f` sources produce
byte-identical compiler output; prior callable and mixed-owner fixtures are
byte-identical and execute on x86/x64. Median time is 2.90/2.96 s and peak RSS
114,208 KiB for both compilers on the shared host. These measurements do not
establish a general performance bound. Nested replacement and broader views
retain separate gates; neither #695 nor #644 closes.

### Nested checked-field replacement (Wave 1)

Thirty-one accepted/rejected programs cover nested owned and borrowed fields,
restored grandchildren, sibling borrows and moves, receiver invalidation,
reordered lifetime labels, ancestor sibling obligations, local escapes,
return contracts, loops and defer. Every case is checked and compiled on
x86/x64 with and without `--safe`; accepted programs execute and rejections
leave no executable.

Validation passes 1,376 ordinary targets, both Linux fixpoints, Windows runtime
and compiler benchmark, all 48 architecture/root checks, and 1,374 instrumented
targets plus six compiler/API harnesses. The coverage receipt is COMPLETE;
56/59 changed executable compiler lines are reached (94%). Existing directory
line/branch floors pass.

Linux optimization variants and Wine pass. Native guards and Memcheck report
242 allocations/frees with zero errors or outstanding blocks on both Linux
architectures. Seven alternating compiles of fixed `de24c72e` sources produce
byte-identical compiler output; prior callable and mixed-owner fixtures are
byte-identical and execute on x86/x64. Median time is 1.70/1.71 s and peak RSS
114,208/114,432 KiB before/after on the shared host. These measurements do not
establish a general performance bound. Broader mixed-owner views and optional
fields retain separate gates; neither #695 nor #644 closes.

### Mutable mixed-owner views (Wave 1)

Thirty-one accepted/rejected programs cover mutable whole-owner views, shared
and exclusive fields, nested child projections, alias conflicts, escaped
allocations, generic and quantified calls, returned references, loops and defer.
Every case is checked and compiled on x86/x64 with and without `--safe`;
accepted programs execute and rejected programs leave no executable. A nested
shared-projection regression ensures provenance lookup preserves shared access
instead of reacquiring an exclusive receiver borrow.

Validation passes 1,379 ordinary targets, both Linux fixpoints, Windows runtime
and compiler benchmark, all 48 architecture/root checks, and 1,377 instrumented
targets plus six compiler/API harnesses. The coverage receipt is COMPLETE;
15/15 changed executable compiler lines are reached (100%). Existing directory
line/branch floors pass.

Linux optimization variants and Wine pass. Native guards and Memcheck report
nine allocations/frees with zero errors or outstanding blocks on both Linux
architectures. Seven alternating compiles of fixed `3dc9c312` sources produce
byte-identical compiler output; prior callable and mixed-owner fixtures are
byte-identical and execute on x86/x64. Median time is 2.11/1.71 s and peak RSS
114,656/114,432 KiB before/after on the shared host. These measurements do not
establish a general performance bound. Optional whole-owner views and nullable
fields retain separate gates; neither #695 nor #644 closes.


### Optional mixed-owner view validation

Validation: 27 accepted/rejected cases on x86/x64, check/compile with and without `--safe`, accepted execution and rejected-artifact suppression. The ordinary suite, both Linux fixpoints, Wine and benchmark passed 1,382 targets; all 48 architecture/root checks passed. Instrumented validation passed 1,380 targets and all six API harnesses with a COMPLETE receipt; changed compiler coverage is 2/2 lines (100%), and existing floors pass. Linux optimization variants and Wine passed. Native guards/Memcheck reported six allocations/frees and zero errors/leaks per Linux architecture. Seven alternating compiles of the fixed `80828260` source corpus measured 1.72/1.72 s and 114,432 KiB peak RSS before/after. Compiler output and prior checked runtime fixture binaries were byte-identical. The implementation rebased unchanged onto the prerequisite validation commit.


### Optional reference-field validation

Validation: 32 accepted/rejected cases on x86/x64 with and without `--safe`, check/compile parity, accepted execution and rejected-artifact suppression. The full suite, both Linux fixpoints, Wine and benchmark passed 1,385 targets; all 48 architecture/root checks passed. Instrumented validation passed 1,383 targets and all six API harnesses with a COMPLETE receipt, reaching 2/2 changed compiler lines (100%). Compiler line/branch coverage remains 95.6/86.2%, preserving existing floors. Linux optimization variants and Wine passed. Native guards/Memcheck reported 12 allocations/frees and zero errors/leaks per Linux target. Seven alternating compiles of fixed `9f4bead3` measured 1.70/1.70 s and 114,432 KiB median peak RSS before/after; compiler and prior checked fixture binaries were byte-identical. The implementation rebased unchanged onto the optional-view validation commit.


### Optional unique-owner validation

Optional unique owners use pointer-sized zero for absence. `optown T*` supports presence-checked access, transfer into required owners, complete optional owned-field construction and recursive cleanup. Move state remains separate from presence, including for known-zero transfers. Mixed optional owners retain every external lifetime group; known-absent transfers do not retain former loans. Nullable inline records and slices remain outside this pointer representation contract.

Speculative optional-owner type names now preserve their qualifier and lifetime labels through commit. A type-table regression compares generic argument identities before and after commit, preventing optional owners from colliding with required owners.

Validation: 52 accepted/rejected cases on x86/x64 with and without `--safe`, check/compile parity, accepted execution and rejected-artifact suppression. Final full ordinary validation passed 1,410 targets, both Linux fixpoints, Wine and the benchmark gate. Architecture validation passed all 48 root/target checks. Selected integration passed 19 targets, including three ARM64 runtime cross-compiles. The final instrumented run passed 1,408 targets and six API harnesses with a COMPLETE receipt, reaching 24/24 changed compiler lines (100%). Compiler line/branch coverage is 95.6/86.2%; the branch floor rises to 85.7%.

An earlier instrumented run failed the existing VM socket-close cancellation test (guest exit status 1). Its isolated rerun and subsequent complete instrumented runs passed; the final complete run supplies the coverage evidence.

Linux optimization variants and Wine pass. Native guards/Memcheck report 113 allocations/frees and zero errors/leaks per Linux target. Seven alternating compiles of fixed `ac74928d` sources measured 1.65/1.64 s and 114,464/114,688 KiB median peak RSS before/after. Compiler and prior callable/mixed-owner fixture binaries are byte-identical. These measurements describe that corpus on the shared host, not a general performance guarantee.

This implements the optional-owner representation step under #695/#644. The issues remain open until their required PRs merge. No listed capability is deferred.


### Checked lexical defer validation

Checked `defer: expression` registers one lexical deferred expression. Conditional and nested registrations run in LIFO order on the exits that leave their scope, including break, continue and return. Return values are evaluated and transferred before deferred expressions, then automatic owner cleanup runs. Deferred expressions use exit-time bindings, and their reads/moves participate in liveness checks. Legacy `defer expression` retains its existing behavior. The new form requires the retained emitter and selects checked semantics without `--safe`.

The 36-case contract matrix covers nested/conditional scopes, loops, switch exits, returned values, owner cleanup, conflicting loans/moves, generic deferred calls, later declarations and shadowing. Compile/check outcomes agree on x86/x64 with and without `--safe`, and rejected programs leave no executable. The parser-generator grammar includes the lexical form.

Validation passed 1,413 ordinary targets including both Linux fixpoints, Wine runtime and benchmark, all 48 architecture/root checks, and 1,411 instrumented targets plus six compiler/API harnesses. The coverage receipt is COMPLETE; tests reach 74/76 changed executable compiler lines (97%). Compiler line/branch coverage is 95.7/86.3%; their floors rise to 94.9/85.8%.

Linux optimization variants and Wine execute the runtime fixture; three ARM64 variants cross-compile and have required guard-allocator execution gates in CI. Native guards and Memcheck report 17 allocations/frees and zero errors/leaks on both Linux architectures. Seven alternating compiles of fixed `b4588eb0` sources measure 1.65/1.65 seconds and 114,688/115,136 KiB median peak RSS before/after. Compiler output and prior callable/mixed-owner fixture bytes are identical. The measurements describe this corpus on the shared host, not a general performance guarantee.

Depends on #780. Part of #696 under #644; those issues remain open for broader generic and capturing-callback work. No listed capability is deferred.


### Explicit generic borrowed-shape validation

Explicit specialization preserves borrowed-record and checked-slice layouts,
qualifiers and lifetime groups. Speculative derived records live in the
expression arena until commit; metadata survives arena growth and is rebuilt
with independent ownership when committed. Pointer alias requalification keeps
its existing behavior, including `sizeof(ref Alias)` when Alias is already a
checked pointer alias.

Validation passed 33 contract cases on x86/x64 with and without `--safe`,
transactional metadata growth/commit/rollback API regressions, all 48
architecture/root checks and 1,416 ordinary targets including both Linux
fixpoints, Wine runtime and benchmark. The instrumented run passed 1,414
targets plus six API harnesses with a COMPLETE receipt; 168/171 changed
executable lines were reached (98%). Grammar branch coverage rises from
85.2% to 85.3%, retained by raising its floor to 84.7%. No floor is lowered.

Linux optimization variants and Wine execute the runtime fixture; three ARM64
variants cross-compile and have guard-allocator execution gates in CI. Native
guards and Memcheck report 30 allocations/frees and zero errors/leaks on both
Linux architectures. Seven alternating compiles of fixed `1aac2c8e` sources
measure 1.68/1.68 seconds and 114,880/114,912 KiB median peak RSS before/after.
Compiler output and prior callable/mixed-owner fixture bytes are identical.
These measurements describe that corpus on the shared host.

Depends on #782. This completes the explicit borrowed-shape step of #696;
inferred results, qualified inference, generic methods and capturing callback
storage have separate implementation and merge gates. #696/#644 remain open.


### Inferred aggregate result validation

Inferred generic calls reserve aggregate result storage before evaluating their
arguments, copy expanded arguments without overwriting an enclosing call's
state, and return the caller-owned descriptor or record. Completed signatures
are shared across nested explicit/inferred calls regardless of tree order.
Checked qualifiers, lifetime groups and owner transfers remain intact.

Validation passed 27 contract cases on x86/x64, both compile/check modes with
and without `--safe`, all 48 architecture/root checks and 1,419 ordinary targets
including both Linux fixpoints, Wine and benchmark. Retained AST modes 2/3/4
also check, compile and execute ignored and nested aggregate results with both
compiler host widths; the streaming emitter still explicitly rejects them.
The instrumented run passed 1,417 targets plus six API harnesses with a COMPLETE
receipt. Tests reach 9/9 changed executable lines (100%); existing coverage
floors pass without changes.

Linux optimization variants and Wine pass. Three ARM64 variants cross-compile
and have guard-allocator execution gates in CI. Native guards and Memcheck
report 30 allocations/frees with zero errors/leaks on both Linux widths. Seven
alternating compiles of fixed `a407a1f4` sources measure 1.68/1.68 seconds and
116,256 KiB median peak RSS for both compilers; compiler and prior callable/
mixed-owner fixture output is byte-identical. These measurements describe
that corpus on the shared host.

Depends on #783. Part of #696/#644; qualified inference, generic methods,
capturing callback storage and later work remain separately gated.


### Qualified generic inference validation

Generic parameters under `ref T`, `refmut T` and checked-slice wrappers infer
the underlying record or element type. Whole `T` inference retains the full
qualifier. The resolved concrete signature then checks access and lifetime
effects; array arguments lower to inline descriptors using the inferred
parameter representation.

Validation passed 35 contract cases on x86/x64 with and without `--safe`,
all 48 architecture/root checks and 1,422 ordinary targets including both
Linux fixpoints, Wine runtime and benchmark. Instrumented validation passed
1,420 targets plus six API harnesses with a COMPLETE receipt, reaching 24/25
changed executable lines (96%). Existing coverage floors pass unchanged.
Native guards and Memcheck report 30 allocations/frees and no errors/leaks
per Linux architecture. Optimization variants and Wine execute, with three
ARM64 variants cross-compiled and runtime-gated in CI.

Seven alternating compiles of the fixed #784 parent corpus measured
1.68/1.69 seconds and 116,256/115,944 KiB median peak RSS before/after.
Compiler and prior checked fixture output bytes are identical. Measurements
are specific to that corpus on the shared host. The implementation rebased
unchanged onto the prerequisite validation commit. #696/#644 remain open
for subsequent generic-method, callback-storage and remaining gates.


### Checked generic method validation

Explicit and inferred generic methods pass the checked receiver before explicit
arguments. Borrowed nominal wrappers resolve against their underlying record;
completed signatures enforce the same lifetime and ownership contracts as free
calls. Resolution preserves existing ordinary-method and UFCS precedence.

Validation passed 78 contract cases on both Linux widths with and without
`--safe`, all 48 architecture/root checks and 1,425 ordinary targets including
both fixpoints, Wine runtime and benchmark. Instrumented validation passed
1,423 targets plus six API harnesses with a COMPLETE receipt and reached all
66 changed executable lines. Existing coverage floors pass unchanged. Native
guards and Memcheck report 30 allocations/frees and zero errors/leaks on each
Linux width. Optimization variants and Wine execute; three ARM64 variants
cross-compile with runtime gates in CI.

Seven alternating compiles of the fixed #786 parent corpus measured
1.68/1.69 seconds and 116,160/116,032 KiB median peak RSS before/after.
Compiler and prior checked fixture output bytes are identical. Measurements
are specific to that corpus on the shared host. The implementation rebased
unchanged onto the prerequisite validation commit. #696/#644 remain open
for capturing callback storage and subsequent gates.


### Captured callback storage validation

An owned record can store quantified callable fields beside its owned or
borrowed environment. Code and environment retain distinct field identities;
projection, replacement, partial environment moves and invocation preserve
the callable signature and captured lifetimes. Complete construction and
recursive owner cleanup govern escaping owned captures. Borrowed captures
cannot outlive their backing roots. This representation uses explicit records
and callable fields; it does not introduce closure-expression syntax.

Validation passed 33 contract cases on x86/x64 with and without `--safe`, all
48 architecture/root checks and 1,428 ordinary targets including both Linux
fixpoints, Wine runtime and benchmark. Instrumented validation passed 1,426
targets plus six API harnesses with a COMPLETE receipt and reached all six
changed executable lines. Existing coverage floors pass unchanged. Linux
guard allocation and Memcheck report 360 allocations/frees and zero errors
or leaks on each width. Optimization variants and Wine execute; ARM64
variants cross-compile with runtime execution gates in CI.

Seven alternating compiles of the fixed #787 parent corpus measured
1.70/1.69 seconds and 116,032/116,256 KiB median peak RSS before/after.
Compiler and prior checked fixture bytes are identical. Measurements are
specific to that corpus on the shared host. The implementation rebased
unchanged onto the prerequisite validation commit. #696/#644 remain open
until the dependent merges and integrated completion gates pass.


### Ownership-preserving optimization validation (#714)

`safe_opt_diff_test` (x86) and its `safe_opt_diff_64_test` twin (x64)
compare every optimization configuration the x86/x64 back ends offer
against an unoptimized reference. Each program is compiled with
`-O0 --no-inline` as the reference and again with the defaults, `-O0`,
each single opt-out (`--no-regs`, `--no-inline`, `--no-cond-branch`,
`--no-loop-rotate`, `--no-expr-regs`, `--no-addr-modes`,
`--no-direct-calls`, `--no-narrow-regs`, plus `--no-x86-budget` on x86 or
`--no-ivopts`/`--no-reg-args` on x64), all opt-outs together, `--inline`,
`--ast-opt`, and `--inline` with a `--profile-use` profile marking every
function of the program hot. The profile is synthesized from
`bin/wv2 defhash`, because `--profile-generate` cannot instrument a checked
program: the injected `lib/profile.w` has no audited runtime contract.
Every binary runs under `W_DEBUG_ALLOC=1`. Exit status, stdout and stderr
(stack-trace frames removed, since inlining removes frames) must equal the
reference.

The corpus is every `tests/safe_*runtime_fixture.w` (39 programs, found by
listing `tests/`; each must be declared as a `deps=` input so wtest and the
build cache see edits), plus three new programs:

- `tests/safe_opt_order_fixture.w` covers reverse-declaration drops, early
  return with function and scoped defers, per-iteration owners with
  `continue`/`break`, transfer into calls and out of returns, replacement,
  nested owners, branch-dependent moves, a hot owner-per-iteration loop and
  checked slice reads. `tests/safe_opt_log.w` hooks `free` and prints
  `drop n` for each tagged owner it destroys and `mark n` at transfer points
  and deferred actions. Stdout therefore records the exact order of drops,
  deferred work and transfers. This program also compiles with `--safe`, and
  the `--safe`, `--safe -O0 --no-inline` and `--safe --inline` hot builds must
  print the plain reference's log.
- `tests/safe_opt_order_manual_fixture.w` does the same work with raw
  pointers, explicit `free()` and hand-ordered deferred calls. Under every
  configuration it must print the checked program's reference log, including
  the leak count. Hand-written and checked cleanup are observably identical.
- `tests/safe_opt_bounds_fixture.w` selects one of six out-of-range accesses
  through `SAFE_OPT_CASE`: a hot `for` loop over a checked slice, a
  checked-slice accessor, a subslice, a fixed-array fill loop, a descending
  `while` reaching index -1 and an inlinable scalar leaf. Each case must exit
  nonzero with `index out of range` after the same marks and drops. Owners
  still live at the trap are not destroyed, as documented. Case 0 runs every
  access in range and must exit 0.

The test also checks the inliner restriction directly from
`-v -v -v --inline` output with the hot profile. Every function with an
`own`, `ref` or `refmut` parameter, an `own` result, or a checked local
declaration is refused (`inline_body_end(..., ok=0`) and never inlined. The
manual twin's raw versions of the same functions are recorded. Parameter
and result types are refused in `compiler/inline_table.w`. Checked
declarations count as inlining hazards in `code_generator/statement_ast.w`.
`--streaming`, which has no such hazard, is rejected for checked programs.

Bodies whose only checked operations are temporaries remain inlinable. Two
examples are a scalar wrapper that moves `opt_box(n)` straight into
`opt_consume(...)` and a scalar leaf indexing its own fixed array. The test
asserts that both are actually inlined under the hot profile. The transfer
and drop remain inside the refused callees, and the inlined copy keeps its
bounds check. Logs match the reference. The restriction was not relaxed.

At the first full run, the x86 run made 745 comparisons and the x64 run
made 793, with no mismatch. These figures come from 42 compiled programs:
39 existing fixtures, the logging and bounds fixtures, and the manual twin.
Exploratory probes also found no divergence in bounds checks inside
`--ivopts` loops on x86/x64. The same held for `--ast-opt` on checked
programs and hot-inlined bodies that pass fresh owners or borrowed locals
across calls. No optimization pass was found to erase or reorder a check,
transfer, deferred action or drop.

A mutation check that swapped two `free()` calls in the manual twin produced
16 reported mismatches. These are regression results for the passes and
fixtures listed above, not a proof. ARM64 and win64 optimization variants
remain covered by each runtime fixture's own cross-compile and execution
targets, not by this harness.

### Generic allocation validation

`new T` resolves the active template substitution before ordinary type lookup
in both compiler paths. The resulting concrete allocation retains sized-value,
initialization and checked-owner requirements. This does not admit construction
of opaque runtime metadata or add a `new Generic[T]` application form.

Validation passed 20 contract cases on both Linux widths with and without
`--safe`, all 48 architecture/root checks and 1,431 ordinary targets including
both fixpoints, Wine runtime and benchmark. Instrumented validation passed
1,429 targets plus six API harnesses with a COMPLETE receipt and reached all
four changed executable lines. Existing floors pass unchanged. Linux guard
allocation and Memcheck report 180 allocations/frees and zero errors/leaks
per width. Optimization variants and Wine execute, with ARM64 runtime gates
in CI.

Seven alternating compiles of the fixed #788 parent corpus measured
1.68/1.68 seconds and 116,480/116,160 KiB median peak RSS before/after.
Compiler and prior checked fixture bytes are identical. Measurements describe
that corpus on the shared host. The implementation rebased unchanged onto
the prerequisite validation commit; #696/#644 retain their completion gates.


### Generic record application validation

`new Name[T]`, `new Name[T](arguments)`, `new Name[T][n]` and the value
constructor `Name[T](arguments)` name a generic record instance in both
front ends (the retained parser instantiates a declined expression's first
applications, then retries it once). In checked code the instance is an
ordinary record: owner fields transfer once and are destroyed recursively,
including nested instances and early failure returns; borrowed fields keep
their lifetime groups through construction, returns and inference through
`ref[a] Name[T]`/`refmut[a] Name[T]` parameters; default allocation of an
owner-bearing instance stays rejected. `tests/safe_generic_record_test.w`
(27 accepted/rejected contracts, x86/x64, with and without `--safe`, no
executable on rejection) and `tests/safe_generic_record_runtime_test.w`
(guard-allocator leak counts across optimization variants and ARM64/win64
cross builds, plus the unchecked forms under `--streaming` and
`--ast-required`) cover it. Part of #696.

### Checked mutable-slice validation

`refmut T[]` retains exclusive access and its backing lifetime through local
bindings, subranges, generic calls, methods and quantified callbacks. Shared
reborrowing uses `ref T[]`; shared input cannot become mutable. The inline
pointer/length representation stays distinct from legacy slices. Incompatible
element or descriptor conversions are fatal even when warnings are nonfatal.

Validation passed 44 accepted/rejected contract cases on x86/x64 with and
without `--safe`, 1,435 ordinary targets including both Linux fixpoints,
Windows runtime and benchmark, and all 60 distinct architecture/root checks
selected by the complete change. Instrumented validation passed 1,433 targets
plus six compiler/API harnesses with a COMPLETE receipt; all 47 changed
executable compiler lines were reached. Existing coverage floors pass.

Linux optimization variants and Wine execute the runtime fixture; three ARM64
variants cross-compile locally and have required runtime CI gates. Native guards
and Memcheck report 30 allocations/frees and zero errors/leaks on each Linux
target. Seven alternating compiles of fixed parent `53c6fe88` sources measured
1.66/1.66 seconds and 116,384/116,480 KiB median peak RSS before/after. Compiler
output and prior callable/mixed-owner fixture binaries are byte-identical and
execute. These measurements describe this corpus on the shared host.

The first full run exposed one stale diagnostic assertion after slice conversion
errors moved earlier; its updated rejection test and the subsequent complete
ordinary/instrumented runs pass. Every tracked W source is identical before
and after rebasing onto the prerequisite's final validation commit. This step
supports #697/#698 under #644; their remaining deliverables stay open.

### Nominal foreign types and thread contracts

An attested module can expose its own opaque record `Resource` by defining
`void __w_foreign_drop_Resource(Resource* value)` in the same file. The hook declaration
must precede owning uses of the type; its matching definition may follow
and is required by the final contract check. It releases the complete object,
including its descriptor; generated cleanup does not also free that object.
The compiler checks the exact nominal parameter, void result, defining file,
and resolved function. A local or parameter with the same spelling cannot
replace a compiler-inserted cleanup call. Ordinary records without this hook
retain their existing structural semantics.

Checked callers use `own Resource*`, `ref Resource*`, and `refmut Resource*`
through the module's checked signatures. They cannot construct the record,
copy it by value, or access any field, even pointer-free fields. Owners may
be nested in checked owning records and containers; every supported cleanup
exit calls the hook exactly once. The module's attestation covers the hook
and its private representation. These names are ordinary W functions, so
there is no new declaration syntax or legacy pointer ABI.

Two additional same-file hooks declare audited thread obligations:

```w
void __w_foreign_send_Resource(Resource* value):
	pass

void __w_foreign_sync_Resource(Resource* value):
	pass
```

These declaration bodies are never called by the thread checker. `send`
asserts that exclusive ownership, access and destruction can move to another
thread. `sync`, together with `send`, asserts that all operations exposed
through shared references are safe concurrently. Exclusive mutation still
requires `refmut`. Omitting either hook retains the corresponding rejection.
For `WForeign[T]`, the hooks belong to `T`'s attested defining module and also
cover the recorded release function. An unrelated module, a same-spelled
record, a wrong signature, or an unattested helper grants no permission.

### Runtime allocator provenance at foreign boundaries

Programs with attested imports enable an exact live-allocation registry in
their initial data image. Owner-valued call results, including checked
function-pointer and generic calls, are checked before use: a nonoptional
result cannot be null, and a normal `own T*` must identify the start of a
live W allocation containing at least `sizeof(T)` bytes. Interior, freed,
foreign-allocator, undersized and arbitrary unmapped addresses fail with a
`foreign owner:` diagnostic without reading through the returned pointer.
Optional null results remain valid. A nominal foreign type with its own
destructor instead checks nullness and alignment; its custom allocator is
part of the audited contract.

The registry tracks malloc/free/realloc, including failed realloc recovery
and allocations transferred between threads. Bookkeeping uses mmap storage
and a separate lock when thread heaps are installed; it never recurses into
the allocator. Lookup is expected constant time. The table holds two words
per slot, grows with peak live allocations and compacts tombstones under
churn. It is process-lifetime metadata, not an allocation owned by a program
value. Standalone programs without attestations leave registration disabled.
Persistent REPL/debugger sessions enable their session allocator registry
before the first allocation, because a later entry may attest a foreign
module. Reset and failed entries retract attestation declarations and stale
allocator/registry callbacks; the compiler host allocator remains separate.

These checks establish allocator provenance and extent, not initialization,
uniqueness, type identity, or recursive validity of fields. Those remain
explicit obligations of audited code; source attestation is not a proof of
its implementation. Raw legacy calls retain their existing representation.

On this Linux x64 host, seven-run medians for one million malloc/write/free
cycles were 0.0291 s with registration disabled and 0.0499 s enabled, about
21 ns per cycle for bookkeeping. This microbenchmark isolates registration;
it does not include the additional owner-result lookup or a foreign call.
Tombstone reuse keeps repeat-address churn constant-time. The contract and
runtime tests exercise invalid results, indirect and inferred-generic calls,
helper shadowing, failed realloc, hash collisions, growth, and concurrent
allocation/transfer under both Linux word sizes.

A separate ten-million-cycle owner-return benchmark (`x64 --no-inline`,
eight post-warmup CPU-time medians with rotating run order) measured
28.25 ns/cycle before these checks, 32.82 ns without attestation, and
60.57 ns with attestation. Each cycle allocates an owner in a function,
returns it, reads it and drops it. The disabled-path delta includes the
allocator enablement branches and no-op result helper; the enabled delta
includes registration and result lookup. Whole-program costs depend on
allocation and owner-return frequency.
