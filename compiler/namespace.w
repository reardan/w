/*
Namespaces (docs/projects/namespaces.md): 'namespace geo:' blocks,
qualified names 'geo.area', and 'using geo'.

A namespace adds no new table. A declaration inside 'namespace geo:'
enters the one global symbol and type tables under its qualified name
'geo.area', so two namespaces can each declare 'new' or 'init' and
nothing that keys on names (the backpatch chains, ELF symbols, DWARF,
struct methods built as 'T_name', type identity by name) needs to know
namespaces exist. Three hooks make the qualified names usable:

- declaration sites call ns_qualify_token() on the declared name, which
  rewrites the token to its qualified spelling inside a namespace block;
- the tokenizer (get_token, compiler/tokenizer.w) merges 'geo.area' into
  one token when 'geo' names a namespace, so every grammar position of
  both front ends sees a single qualified name;
- sym_lookup, sym_probe and type_lookup resolve an unqualified name
  through the namespaces in scope: a local or parameter first, then the
  enclosing namespaces innermost first, then the namespaces named by
  'using' (two of which declaring the name is an error), then the global
  name.

Programs that declare no namespace never take any of these paths:
ns_count stays 0 and ns_lookup_active 0 (compiler/tokenizer.w).

Privacy (stage 2 of the doc). 'private' on a namespace member records
the member's qualified name in ns_private; the member is then visible
only to code inside the declaring namespace and its nested namespaces.
A 'module private' file is compiled inside an implicit namespace named
after its module path (ns_modules), every member of which is private to
the file; 'export' on a declaration keeps its name global instead. The
check sits where a name can reach a namespace member from outside:
- a qualified spelling, when the tokenizer has merged it
  (ns_token_absorb), rechecked when a block ends (ns_leave) because the
  token after a block is read while the block is still open;
- a 'using' resolution (ns_resolve);
- a method call, which builds its callee's qualified name from the
  receiver's type (ns_private_check, called from the two front ends).
Unqualified lookup through the enclosing namespaces needs no check: it
only ever finds members of namespaces the code is inside.
*/

# Declared namespaces by qualified name ('geo', 'geo.inner'); the map's
# value is the index of the stored name in ns_names.
map[char*, int] ns_index
list[char*] ns_names

# Qualified name of the innermost enclosing namespace block, 0 outside.
char* ns_current

# Namespaces named by 'using', file- and block-scoped like import
# aliases: entries below ns_using_base belong to an importer or to an
# outer scope that is hidden.
list[char*] ns_using
int ns_using_base

# Scratch buffer for candidate qualified names.
char* ns_scratch
int ns_scratch_size

# Qualified names declared 'private', and the implicit namespaces of
# 'module private' files (every member of one is private to its file).
map[char*, int] ns_private
int ns_private_count
map[char*, int] ns_modules
int ns_module_count

# Set by 'private' while its declaration is parsed: every name the
# declaration qualifies (an enum's constants too) is recorded private.
int ns_private_pending

# Set by 'export' in a 'module private' file while its declaration is
# parsed: the names it declares stay global.
int ns_export_pending


void ns_update_active():
	int using_count = 0
	if (ns_using != 0): using_count = ns_using.length - ns_using_base
	ns_lookup_active = (ns_current != 0) || (using_count > 0)


# Index of the namespace with this qualified name, or -1.
int ns_index_of(char* name):
	if (ns_count == 0): return -1
	return ns_index.get(name, -1)


# prefix[0 .. prefix_length) + '.' + name, in the scratch buffer (valid
# until the next call).
char* ns_join_n(char* prefix, int prefix_length, char* name):
	int name_length = strlen(name)
	int need = prefix_length + name_length + 2
	if (ns_scratch_size < need):
		if (ns_scratch != 0): free(ns_scratch)
		ns_scratch_size = need * 2
		ns_scratch = cast(char*, malloc(ns_scratch_size))
	for i in range(prefix_length): ns_scratch[i] = prefix[i]
	ns_scratch[prefix_length] = '.'
	for i in range(name_length): ns_scratch[prefix_length + 1 + i] = name[i]
	ns_scratch[prefix_length + 1 + name_length] = 0
	return ns_scratch


# Length of the enclosing namespace's prefix: 'a.b' (3) -> 'a' (1) -> 0.
int ns_parent_length(char* scope, int length):
	int i = length - 1
	while (i > 0):
		if (scope[i] == '.'): return i
		i = i - 1
	return 0


# Names that never resolve through namespaces: already qualified names,
# the compiler's internal names (a space or a '__' prefix) and empty ones.
int ns_name_skips(char* name):
	if (name[0] == 0): return 1
	if ((name[0] == '_') && (name[1] == '_')): return 1
	int i = 0
	while (name[i]):
		if ((name[i] == '.') || (name[i] == ' ')): return 1
		i = i + 1
	return 0


# 1 when the namespace with this qualified name is a 'module private'
# file's implicit namespace.
int ns_is_module(char* full):
	if ((ns_module_count == 0) || (full == 0)): return 0
	return ns_modules.get(full, 0)


# 1 while the declarations being parsed are a 'module private' file's own
# (namespace blocks are not allowed in one, so the innermost namespace
# is the module's).
int ns_in_module():
	return ns_is_module(ns_current)


# 1 when the code being compiled is inside namespace owner or one of its
# nested namespaces.
int ns_scope_within(char* owner):
	if (ns_current == 0): return 0
	if (starts_with(ns_current, owner) == 0): return 0
	int length = strlen(owner)
	return (ns_current[length] == 0) || (ns_current[length] == '.')


# The namespace that hides the qualified name from the code being
# compiled, or 0 when the name is visible: the owner of the first
# private component (the name itself, or a private namespace on the way
# to it) that the current scope is not inside. The caller frees it.
char* ns_private_owner(char* name):
	if ((ns_private_count == 0) && (ns_module_count == 0)): return 0
	char* prefix = strclone(name)
	int length = strlen(name)
	int last_dot = 0 - 1
	int i = 1
	while (i <= length):
		if ((name[i] == '.') || (name[i] == 0)):
			prefix[i] = 0
			# prefix names a private member (or private namespace): its
			# owner is the namespace it was declared in
			if ((last_dot > 0) && (ns_private_count > 0) && ns_private.get(prefix, 0)):
				prefix[last_dot] = 0
				if (ns_scope_within(prefix) == 0): return prefix
				prefix[last_dot] = '.'
			# prefix names a module's namespace and a member follows
			if ((name[i] == '.') && ns_is_module(prefix)):
				if (ns_scope_within(prefix) == 0): return prefix
			prefix[i] = name[i]
			last_dot = i
		i = i + 1
	free(prefix)
	return 0


# Error when the qualified name is hidden from the code being compiled.
void ns_private_check(char* name):
	char* owner = ns_private_owner(name)
	if (owner == 0): return
	diag_part(c"'")
	diag_part(name + strlen(owner) + 1)
	if (ns_is_module(owner)): error3(c"' is private to module '", owner, c"'")
	error3(c"' is private to namespace '", owner, c"'")


void ns_private_note(char* qualified):
	if (ns_private_count == 0): ns_private = new map[char*, int]
	if (ns_private.get(qualified, 0)): return
	ns_private[strclone(qualified)] = 1
	ns_private_count = ns_private_count + 1


void ns_ambiguous_error(char* name, char* first, char* second):
	diag_part(c"ambiguous name '")
	diag_part(name)
	diag_part(c"': declared in namespaces '")
	diag_part(first)
	error3(c"' and '", second, c"' (qualify it)")


# The kinds of lookup ns_resolve performs.
int ns_kind_symbol = 0
int ns_kind_probe = 1
int ns_kind_type = 2


int ns_exact(int kind, char* name):
	if (kind == ns_kind_symbol): return sym_lookup_quiet(name)
	if (kind == ns_kind_probe): return sym_probe_exact(name)
	return type_lookup_exact(name)


# Resolve an unqualified name through the enclosing namespaces and the
# 'using' list. Returns the record or type index, or -2 when no namespace
# declares the name (the caller then uses the global name).
int ns_resolve(int kind, char* name):
	if (ns_current != 0):
		int length = strlen(ns_current)
		# a module's namespace is flat: the dots of its path name no
		# enclosing namespaces
		int flat = ns_in_module()
		while (length > 0):
			int t = ns_exact(kind, ns_join_n(ns_current, length, name))
			if (t >= 0): return t
			if (flat): break
			length = ns_parent_length(ns_current, length)
	int found = -1
	char* found_in = 0
	if (ns_using != 0):
		for i in range(ns_using_base, ns_using.length):
			char* space = ns_using[i]
			char* candidate = ns_join_n(space, strlen(space), name)
			int u = ns_exact(kind, candidate)
			# A private member reached through 'using' from outside its
			# namespace: the committed lookup reports it (a probe must stay
			# silent, and its caller's committed lookup comes back here)
			if ((u >= 0) && (kind != ns_kind_probe)): ns_private_check(candidate)
			if ((u >= 0) && (u != found)):
				if (found >= 0):
					if (kind != ns_kind_probe): ns_ambiguous_error(name, found_in, space)
				else:
					found = u
					found_in = space
	if (found >= 0): return found
	return -2


int ns_is_local(int t):
	if (t < 0): return 0
	int visibility = table[t + 1]
	return (visibility == 'L') || (visibility == 'A')


int ns_sym_lookup(char* s):
	int global = sym_lookup_quiet(s)
	if (ns_name_skips(s) || ns_is_local(global)): return global
	int t = ns_resolve(ns_kind_symbol, s)
	if (t == -2): return global
	return t


int ns_sym_probe(char* s):
	int global = sym_probe_exact(s)
	if (ns_name_skips(s) || ns_is_local(global)): return global
	int t = ns_resolve(ns_kind_probe, s)
	if (t == -2): return global
	return t


# Types are not part of the inliner's resolved-name check (unit A5,
# compiler/inline_table.w), so a body whose type names resolve through a
# namespace never inlines, and a body being inlined resolves its type
# names globally, as its capture did.
int ns_type_lookup(char* name):
	if (ns_name_skips(name) || (inline_depth > 0)): return type_lookup_exact(name)
	int t = ns_resolve(ns_kind_type, name)
	if (t == -2): return type_lookup_exact(name)
	inline_hazard_count = inline_hazard_count + 1
	return t


# Qualified name of the namespace an unqualified or qualified spelling
# names from here (enclosing namespaces first, then 'using', then the
# global namespace), or 0.
char* ns_resolve_namespace(char* name):
	if ((ns_current != 0) && (ns_in_module() == 0)):
		int length = strlen(ns_current)
		while (length > 0):
			int i = ns_index_of(ns_join_n(ns_current, length, name))
			if (i >= 0): return ns_names[i]
			length = ns_parent_length(ns_current, length)
	if (ns_using != 0):
		for k in range(ns_using_base, ns_using.length):
			char* space = ns_using[k]
			int j = ns_index_of(ns_join_n(space, strlen(space), name))
			if (j >= 0): return ns_names[j]
	int g = ns_index_of(name)
	if (g >= 0): return ns_names[g]
	return 0


# get_token() just read an identifier with '.' next. When it names a
# namespace (and no local or parameter shadows it), take '.member' into
# the token, repeatedly while the result names a nested namespace, so
# the token becomes the fully qualified 'outer.inner.member'.
void ns_token_absorb(int after_dot):
	if (after_dot): return
	int c = token[0]
	if (is_ident_start_byte(c) == 0): return
	char* full = ns_resolve_namespace(token)
	if (full == 0): return
	if (ns_is_local(sym_lookup_quiet(token))): return
	int more = 1
	while (more):
		int length = strlen(full)
		tokenizer_set_token_text(full, length)
		token_i = length
		takechar() /* the '.' */
		if (is_ident_start_byte(nextc) == 0):
			error3(c"identifier expected after namespace '", full, c"'")
		take_ident_run()
		token[token_i] = 0
		more = 0
		if (nextc == '.'):
			int i = ns_index_of(token)
			if (i >= 0):
				full = ns_names[i]
				more = 1
	# The spelling may resolve differently at an inlined call site
	inline_hazard_count = inline_hazard_count + 1
	ns_private_check(token)


# A declaration's name is the current token: inside a namespace block it
# becomes the qualified name. No declaration may take a namespace's name.
# An exported declaration of a 'module private' file keeps its global
# name; a 'private' one is recorded under its qualified name.
void ns_qualify_token():
	if ((ns_current != 0) && (ns_name_skips(token) == 0)):
		if ((ns_export_pending == 0) || (ns_in_module() == 0)):
			char* qualified = ns_join_n(ns_current, strlen(ns_current), token)
			tokenizer_set_token_text(qualified, strlen(qualified))
			if (ns_private_pending): ns_private_note(token)
	if (ns_index_of(token) >= 0):
		error3(c"'", token, c"' is already declared as a namespace")


# A generic declaration is compiled where it is instantiated, outside
# every namespace, so it cannot be a namespace member yet. In a 'module
# private' file it has to be exported: its name is then global, and its
# body resolves global names only.
void ns_generic_check():
	if (ns_current == 0): return
	if (ns_in_module()):
		if (ns_export_pending): return
		error(c"a 'module private' file cannot hold an unexported generic declaration (write 'export' before it)")
	error(c"generic declarations are not supported inside a namespace")


# Declare (or reopen) the namespace with this qualified name.
void ns_declare(char* full):
	if (ns_index_of(full) >= 0): return
	if ((sym_lookup_quiet(full) >= 0) || (type_lookup_exact(full) >= 0)):
		error3(c"namespace '", full, c"' conflicts with an existing declaration of the same name")
	if (ns_names == 0):
		ns_names = new list[char*]
		ns_index = new map[char*, int]
	char* stored = strclone(full)
	ns_index[stored] = ns_names.length
	ns_names.push(stored)
	ns_count = ns_names.length
	ns_token_absorb_hook = cast(int, ns_token_absorb)


# Enter a namespace block; returns the outer namespace for ns_leave.
char* ns_enter(char* full):
	char* outer = ns_current
	ns_current = full
	ns_update_active()
	return outer


int ns_using_count():
	if (ns_using == 0): return 0
	return ns_using.length


void ns_using_truncate(int count):
	if (ns_using == 0): return
	while (ns_using.length > count): ns_using.pop()


void ns_leave(char* outer, int using_count):
	ns_current = outer
	ns_using_truncate(using_count)
	ns_update_active()
	# The token after the block was read (and a qualified spelling merged
	# and checked) while the block was still open: check it from outside
	int c = token[0]
	if (is_ident_start_byte(c) && (ns_private_count + ns_module_count > 0)):
		int i = 0
		while (token[i] && (token[i] != '.')): i = i + 1
		if (token[i] == '.'): ns_private_check(token)


# 'module private': the rest of the file is compiled inside the implicit
# namespace named after its module path. Namespace blocks do not nest in
# it, so the namespace is declared flat (its dotted path names no
# enclosing namespaces) and the lookup walk stops at it.
void ns_module_enter(char* module_name):
	if ((ns_index_of(module_name) >= 0) && (ns_is_module(module_name) == 0)):
		error3(c"a 'module private' file cannot take the name of an existing namespace ('", module_name, c"')")
	ns_declare(module_name)
	char* stored = ns_names[ns_index_of(module_name)]
	if (ns_module_count == 0): ns_modules = new map[char*, int]
	if (ns_modules.get(stored, 0) == 0):
		ns_modules[stored] = 1
		ns_module_count = ns_module_count + 1
	ns_current = stored
	ns_update_active()


# The end of a root file: an imported one is left by ns_scope_restore.
# The program's entry point is a global name, so a root file that keeps
# its 'main' private is told so here rather than by the linker's
# "Failed to find a _main() function".
void ns_module_leave():
	if (ns_in_module() == 0): return
	char* module_name = ns_current
	ns_current = 0
	ns_update_active()
	if (sym_lookup_quiet(c"main") >= 0): return
	if (sym_lookup_quiet(ns_join_n(module_name, strlen(module_name), c"main")) >= 0):
		error3(c"'main' is private to module '", module_name, c"'; the program's entry point needs 'export'")


void ns_using_add(char* full):
	if (ns_using == 0): ns_using = new list[char*]
	ns_using.push(full)
	ns_update_active()


# An imported file and a generic body re-parsed at the end-of-file drain
# start outside every namespace, with no 'using' in effect. The caller
# keeps the returned state in an int[3] and hands it to ns_scope_restore.
void ns_scope_hide(int* saved):
	saved[0] = cast(int, ns_current)
	saved[1] = ns_using_base
	saved[2] = ns_using_count()
	ns_current = 0
	ns_using_base = saved[2]
	ns_update_active()


void ns_scope_restore(int* saved):
	ns_using_truncate(saved[2])
	ns_current = cast(char*, saved[0])
	ns_using_base = saved[1]
	ns_update_active()


# An unqualified name that is not declared here, but that a 'module
# private' file declares without exporting it, gets the privacy message
# instead of "Cannot find symbol".
void ns_module_private_error(char* s):
	if ((ns_module_count == 0) || ns_name_skips(s)): return
	for m in range(ns_names.length):
		char* module_name = ns_names[m]
		if (ns_is_module(module_name) && (ns_scope_within(module_name) == 0)):
			char* candidate = ns_join_n(module_name, strlen(module_name), s)
			if ((sym_lookup_quiet(candidate) >= 0) || (type_lookup_exact(candidate) >= 0)):
				diag_part(c"'")
				diag_part(s)
				error3(c"' is private to module '", module_name, c"'")


# 'geo.missing': name the namespace instead of the qualified spelling.
void ns_not_found_error(char* s):
	if (ns_count == 0): return
	ns_module_private_error(s)
	int i = strlen(s) - 1
	while (i > 0):
		if (s[i] == '.'):
			char* space = strclone(s)
			space[i] = 0
			if (ns_index_of(space) >= 0):
				diag_part(c"'")
				diag_part(s + i + 1)
				error3(c"' is not declared in namespace '", space, c"'")
			free(space)
			return
		i = i - 1
