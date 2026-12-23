# Already-imported module paths, so each file is compiled only once.
char* imported_paths
int imported_count

/*
Import aliases: 'import a.b as f' binds the file-scoped name f to the
resolved module path a/b. The alias does not change how the module is
compiled (its symbols still land in the global symbol table); it adds a
checked, qualified spelling f.name whose member must have been declared
in the aliased module's file. Plain imports are recorded per file too, so
an unqualified reference to a module imported only through an alias can
be diagnosed with a warning.

Both registries are file-scoped: compile_save() saves and restores the
count and the base, so entries registered inside an imported file are not
visible to the importer and vice versa.
*/
char* import_alias_names
char* import_alias_paths
int import_alias_count
int import_alias_base

char* import_plain_paths
int import_plain_count
int import_plain_base

# The module path exactly as the user spelled it on the 'import' line
# currently being resolved, for compile_relative_path's cannot-locate
# diagnostic: a path-shaped spelling like 'lib/assert.w' mangles into
# 'lib/assert/w.w' during dots-to-slashes resolution, so the resolved
# search path is nonsense to echo back. Saved and restored around the
# nested compile in import_module, so an importer's spelling survives
# its own file's imports. 0 outside any import (top-level inputs go
# through compile_input_file, which never consults it).
char* import_current_spelling


/*
--imports (opt-in `w check --imports`): warn when an identifier resolves
to a global symbol whose declaring module is neither this file, a direct
import of this file (plain or aliased), nor the auto-imported
container-runtime closure. Off by default -- ordinary compiles rely on
transitive re-exports in 469+ places (see CLAUDE.md), so this must never
run unless asked for. See import_warn_transitive below.
*/
int check_imports_mode

# Snapshot of imported_count taken right after link_impl's cold-start
# auto-imports (structures.hash_table, structures.w_list, and everything
# those transitively pull in) finish, before any user file is compiled.
# Every path in imported_paths[0 .. auto_import_closure_count) belongs to
# that closure, which import_warn_transitive treats like a direct import.
int auto_import_closure_count


void compile_save(char* fn);


# Resolve the reserved __arch__ path segment to the target architecture:
# lib/__arch__/syscalls becomes lib/__arch__/x86/syscalls (or x64 when
# word_size is 8), so one import line binds the per-arch module for
# whichever target is being compiled. Always returns a fresh allocation.
char* import_resolve_arch(char* path):
	int i = 0
	while (path[i]):
		if (starts_with(path + i, c"__arch__")):
			# Match whole path segments only, not identifiers that merely
			# contain the sentinel
			int at_boundary = (i == 0) | (path[i - 1] == '/')
			char after = path[i + 8]
			if (at_boundary & ((after == '/') || (after == 0))):
				char* arch = c"x86"
				if (target_os == 3): arch = c"wasm"
				else if (target_os == 2): arch = c"win64"
				else if (target_isa == 1):
					arch = c"arm64"
					if (target_os == 4): arch = c"arm64_android"
					if (target_os == 1):
						arch = c"arm64_darwin"
						if (target_apple_platform == 2): arch = c"arm64_ios"
						if (target_apple_platform == 7): arch = c"arm64_ios_sim"
				else if (word_size == 8): arch = c"x64"
				# Room for the original path plus the inserted "/<arch>" and
				# the terminator; the allocation is sized from strlen(arch),
				# so longer values ("arm64_darwin") are covered.
				char* result = cast(char*, malloc(strlen(path) + strlen(arch) + 2))
				int j = 0
				while (j < i + 8):
					result[j] = path[j]
					j = j + 1
				result[j] = '/'
				char* rest = strcpy(result + j + 1, arch)
				strcpy(rest, path + i + 8)
				return result
		i = i + 1
	return strclone(path)


int import_lookup(char* path):
	int i = 0
	while (i < imported_count):
		char* p = cast(char*, load_ptr(imported_paths + i * __word_size__))
		if (strcmp(p, path) == 0):
			return i
		i = i + 1
	return -1


void import_register(char* path):
	int max_imports = 1000
	if (imported_paths == 0): imported_paths = cast(char*, malloc(max_imports * __word_size__))
	assert1(imported_count < max_imports)
	save_ptr(imported_paths + imported_count * __word_size__, cast(int, path))
	imported_count = imported_count + 1


char* import_alias_name(int index):
	return cast(char*, load_ptr(import_alias_names + index * __word_size__))


char* import_alias_path(int index):
	return cast(char*, load_ptr(import_alias_paths + index * __word_size__))


# Index of the alias in the current file's scope, or -1.
int import_alias_lookup(char* name):
	int i = import_alias_base
	while (i < import_alias_count):
		if (strcmp(import_alias_name(i), name) == 0):
			# An alias is this file's: a body that uses one cannot be
			# re-parsed in another (unit A5, compiler/inline_table.w)
			inline_hazard_count = inline_hazard_count + 1
			return i
		i = i + 1
	return -1


void import_alias_register(char* name, char* path):
	int max_aliases = 1000
	if (import_alias_names == 0):
		import_alias_names = cast(char*, malloc(max_aliases * __word_size__))
		import_alias_paths = cast(char*, malloc(max_aliases * __word_size__))
	assert1(import_alias_count < max_aliases)
	if (import_alias_lookup(name) >= 0): error3(c"duplicate import alias: '", name, c"'")
	save_ptr(import_alias_names + import_alias_count * __word_size__, cast(int, name))
	save_ptr(import_alias_paths + import_alias_count * __word_size__, cast(int, path))
	import_alias_count = import_alias_count + 1


void import_plain_register(char* path):
	int max_imports = 1000
	if (import_plain_paths == 0): import_plain_paths = cast(char*, malloc(max_imports * __word_size__))
	assert1(import_plain_count < max_imports)
	save_ptr(import_plain_paths + import_plain_count * __word_size__, cast(int, path))
	import_plain_count = import_plain_count + 1


# Does a compiled file path (e.g. "/repo/lib/testing.w") correspond to a
# resolved module path (e.g. "lib/testing")? Compiled file paths are
# absolute (compile_joined), so match on the "/<module path>.w" suffix.
int import_path_matches_file(char* module_path, char* file_path):
	char* with_ext = strjoin(module_path, c".w")
	int matches = 0
	if (strcmp(with_ext, file_path) == 0): matches = 1
	else:
		char* needle = strjoin(c"/", with_ext)
		matches = ends_with(file_path, needle)
		free(needle)
	free(with_ext)
	return matches


# Was the module holding this compiled file plain-imported (no alias) in
# the current file's scope?
int import_plain_imported(char* file_path):
	int i = import_plain_base
	while (i < import_plain_count):
		char* p = cast(char*, load_ptr(import_plain_paths + i * __word_size__))
		if (import_path_matches_file(p, file_path)): return 1
		i = i + 1
	return 0


# Generic bodies compile at the end-of-file drain, re-parsed from their
# definition's file while the current (root) file's aliases and plain
# imports are still registered. Those belong to the current file, so hide
# them for a body defined in another file (including any call it inlines
# from a third file); otherwise an inlined parameter could be reported as
# an unqualified use of an alias. A body defined in the current file keeps
# its own aliases.
int import_hidden_alias_base
int import_hidden_plain_base
int* import_hidden_namespace_scope


void import_scope_hide(char* definition_file):
	# Namespaces and 'using' never reach a re-parsed generic body
	if (import_hidden_namespace_scope == 0): import_hidden_namespace_scope = cast(int*, malloc(3 * __word_size__))
	ns_scope_hide(import_hidden_namespace_scope)
	import_hidden_alias_base = import_alias_base
	import_hidden_plain_base = import_plain_base
	if ((filename != 0) && (definition_file != 0) && (strcmp(filename, definition_file) == 0)): return
	import_alias_base = import_alias_count
	import_plain_base = import_plain_count


void import_scope_restore():
	ns_scope_restore(import_hidden_namespace_scope)
	import_alias_base = import_hidden_alias_base
	import_plain_base = import_hidden_plain_base


# Unqualified reference to a symbol whose module was imported only through
# an alias in this file: still legal (the symbol table is global), but
# probably an oversight, so warn. Cheap when no aliases are in scope.
void import_warn_unqualified(char* name):
	if (import_alias_count == import_alias_base): return
	int t = sym_lookup(name)
	if (t < 0): return
	int file_index = sym_decl_file_index(t)
	if ((file_index < 0) || (file_index == decl_file_index())): return
	char* file_path = debug_file_name(file_index)
	int i = import_alias_base
	while (i < import_alias_count):
		if (import_path_matches_file(import_alias_path(i), file_path)):
			if (import_plain_imported(file_path) == 0):
				diag_part(c"warning: unqualified use of '")
				diag_part(name)
				warning3(c"' from module imported as '", import_alias_name(i), c"'")
			return;
		i = i + 1


# Is the module holding this compiled file part of the auto-imported
# container-runtime closure (structures.hash_table, structures.w_list,
# and everything those transitively import)?
int import_in_auto_closure(char* file_path):
	int i = 0
	while (i < auto_import_closure_count):
		char* p = cast(char*, load_ptr(imported_paths + i * __word_size__))
		if (import_path_matches_file(p, file_path)): return 1
		i = i + 1
	return 0


# Was the module holding this compiled file imported directly (plain or
# aliased) in the current file's scope?
int import_directly_imported(char* file_path):
	if (import_plain_imported(file_path)): return 1
	int i = import_alias_base
	while (i < import_alias_count):
		if (import_path_matches_file(import_alias_path(i), file_path)): return 1
		i = i + 1
	return 0


# import_warn_transitive dedup: one warning per (importing file, symbol)
# pair, not per use. Parallel arrays scanned like import_plain_paths
# above; file indexes are plain ints (save_int/load_int, 4-byte stride,
# same convention as debug_line_file_indexes), names are host pointers
# (save_ptr/load_ptr, __word_size__ stride, same convention as
# import_plain_paths).
char* import_transitive_warned_files
char* import_transitive_warned_names
int import_transitive_warned_count


int import_transitive_already_warned(int file_index, char* name):
	int i = 0
	while (i < import_transitive_warned_count):
		int f = load_int(import_transitive_warned_files + i * 4)
		char* n = cast(char*, load_ptr(import_transitive_warned_names + i * __word_size__))
		if ((f == file_index) & (strcmp(n, name) == 0)): return 1
		i = i + 1
	return 0


void import_transitive_mark_warned(int file_index, char* name):
	int max_warned = 4000
	if (import_transitive_warned_files == 0):
		import_transitive_warned_files = cast(char*, malloc(max_warned * 4))
		import_transitive_warned_names = cast(char*, malloc(max_warned * __word_size__))
	assert1(import_transitive_warned_count < max_warned)
	save_int(import_transitive_warned_files + import_transitive_warned_count * 4, file_index)
	save_ptr(import_transitive_warned_names + import_transitive_warned_count * __word_size__, cast(int, strclone(name)))
	import_transitive_warned_count = import_transitive_warned_count + 1


# --imports: an unqualified reference just resolved (in identifier()); if
# it names a global symbol declared in a module this file does not import
# directly -- and that module is not part of the auto-imported
# container-runtime closure -- warn. This is the "transitive import
# reliance" failure class (#145, #147): A uses C's symbols only because B
# imports C, so removing B's import of C (or B entirely) silently breaks
# A. Guarded by check_imports_mode so ordinary compiles never pay for it.
#
# The closure's own files are never the CURRENT file under this check:
# structures/hash_table.w and friends lean on each other's transitive
# re-exports internally (that is pre-existing, compiler-internal
# plumbing, not something a --imports run against a user's file should
# ever surface), so this returns immediately while parsing any file that
# is itself part of the closure.
void import_warn_transitive(char* name):
	if (check_imports_mode == 0): return
	int cur_index = decl_file_index()
	if (cur_index < 0): return
	char* cur_file = debug_file_name(cur_index)
	if (import_in_auto_closure(cur_file)): return
	int t = sym_lookup(name)
	if (t < 0): return
	int visibility = sym_decl_visibility(t)
	if ((visibility != 'D') && (visibility != 'U')): return
	int file_index = sym_decl_file_index(t)
	if (file_index < 0): return
	if (cur_index == file_index): return
	char* def_file = debug_file_name(file_index)
	if (import_directly_imported(def_file)): return
	if (import_in_auto_closure(def_file)): return
	if (import_transitive_already_warned(cur_index, name)): return
	import_transitive_mark_warned(cur_index, name)
	diag_part(c"warning: symbol '")
	diag_part(name)
	warning3(c"' resolves through a transitive import (defined in '", def_file, c"'); import it directly")


# Type index of the type named `name` when it was declared in the
# module aliased at alias_index, or -1 (not a type, or declared
# elsewhere). Builtin types carry no declaration location, so they can
# never resolve through an alias.
int import_alias_module_type(int alias_index, char* name):
	int t = type_lookup(name)
	if (t < 0): return -1
	int file_index = type_decl_file_index(t)
	if (file_index < 0): return -1
	if (import_path_matches_file(import_alias_path(alias_index), debug_file_name(file_index)) == 0):
		return -1
	return t


# Non-consuming lookahead for the qualified type spelling
# 'alias.TypeName': the type index when the current token is an import
# alias, '.' follows immediately, and the member names a type declared
# in the aliased module's file; -1 otherwise. With require_call set the
# member must also be directly followed by '(' (the struct-constructor
# shape, grammar/unary_expression.w). Scans ahead with the reparse
# save/seek/restore trick and always rewinds, so declaration gates can
# route 'alias.TypeName ...' to the type grammar while value accesses
# ('alias.name') keep flowing through identifier().
int import_alias_type_ahead(int require_call):
	int c = token[0]
	int is_name = is_ident_start_byte(c)
	if (is_name == 0): return -1
	if (nextc != '.'): return -1
	int alias_index = import_alias_lookup(token)
	if (alias_index < 0): return -1
	char* save = generic_reparse_save()
	get_token() /* consume the alias name; the next token is the '.' */
	int found = -1
	if (peek(c".")):
		get_token() /* consume the '.'; the member is now current */
		found = import_alias_module_type(alias_index, token)
		if ((found >= 0) & require_call):
			if (nextc != '('): found = -1
	getchar_seek(file, load_ptr(save + 7 * __word_size__))
	generic_reparse_restore(save)
	return found


# Qualified TYPE reference through an import alias. The caller has just
# seen the alias identifier with '.' as the next character. Consumes
# ".TypeName", checks the member names a type declared in the aliased
# module's file (the same checked membership import_alias_member applies
# to values), and returns the type index. The type name stays the
# current token, matching type_name()'s plain identifier branch.
int import_alias_type_member(int alias_index):
	get_token() /* consume the alias name; the next token is the '.' */
	expect(c".")
	int c = token[0]
	int is_name = is_ident_start_byte(c)
	if (is_name == 0):
		error3(c"identifier expected after import alias '", import_alias_name(alias_index), c"'")
	int t = import_alias_module_type(alias_index, token)
	if (t >= 0):
		return t
	# A module value used where a type is required gets its own message;
	# anything else is an unknown type in that module.
	int sym = sym_lookup(token)
	int is_value = 0
	if (sym >= 0):
		int file_index = sym_decl_file_index(sym)
		if (file_index >= 0):
			is_value = import_path_matches_file(import_alias_path(alias_index), debug_file_name(file_index))
	if (is_value):
		if (type_lookup(token) < 0):
			diag_part(c"'")
			diag_part(token)
			error3(c"' is a value, not a type, in module imported as '", import_alias_name(alias_index), c"'")
	diag_part(c"type '")
	diag_part(token)
	error3(c"' is not defined in module imported as '", import_alias_name(alias_index), c"'")
	return -1


# Generic declarations have no ordinary symbol before specialization. Bind
# aliases to their captured declaration source, not merely the global name.
int import_alias_module_generic(int alias_index, char* name):
	int def = generic_def_lookup(name, 0)
	if (def < 0): return -1
	if (import_path_matches_file(import_alias_path(alias_index), generic_def_file(def)) == 0): return -1
	return def


char* import_spelling_dotted(char* spelling);


# Qualified access through an import alias. The caller has just seen the
# alias identifier with '.' as the next character. Consumes ".member",
# checks the member was declared in the aliased module's file, and then
# resolves it exactly like a plain identifier reference.
int import_alias_member(int alias_index):
	get_token() /* consume the alias name; the next token is the '.' */
	expect(c".")
	int c = token[0]
	int is_name = is_ident_start_byte(c)
	if (is_name == 0):
		error3(c"identifier expected after import alias '", import_alias_name(alias_index), c"'")
	int t = sym_lookup(token)
	if ((nextc == '[') || (t < 0)):
		if (import_alias_module_generic(alias_index, token) >= 0): return generic_call_expr()
	int in_module = 0
	if (t >= 0):
		int file_index = sym_decl_file_index(t)
		if (file_index >= 0):
			in_module = import_path_matches_file(import_alias_path(alias_index), debug_file_name(file_index))
	if (in_module == 0):
		# a name the aliased 'module private' file does not export
		char* module_name = import_spelling_dotted(import_alias_path(alias_index))
		if (ns_is_module(module_name)):
			if (sym_lookup_quiet(ns_join_n(module_name, strlen(module_name), token)) >= 0):
				diag_part(c"'")
				diag_part(token)
				error3(c"' is private to module '", module_name, c"'")
		free(module_name)
		diag_part(c"symbol '")
		diag_part(token)
		error3(c"' is not defined in module imported as '", import_alias_name(alias_index), c"'")
	script_profile_identifier(token)
	strcpy(last_identifier, token)
	return identifier_value(token)


/*
import_statement:
	'import' dotted_name ['as' NAME]
dotted_name:
	| dotted_name '.' NAME
	| NAME

examples:
	import file
	import directory.file
	import directory.file as alias

rejected with a hint (settled 2026-07, docs/todo.txt "directory and
build cleanup"):
	import directory/file.w    path-shaped spelling (on locate failure)
	import directory.file.*    wildcard; it always compiled exactly the
		same file as the plain import, because every import lands the
		whole module in the one global symbol table

not implemented (future):
	import a, b comma lists
	import directory.file.[func1, func2, var2] selective imports
*/
# Was the module path spelled like a filesystem path ('lib/assert.w',
# 'lib/assert') instead of a dotted module name ('lib.assert')?
int import_spelling_path_shaped(char* spelling):
	if (ends_with(spelling, c".w")): return 1
	int i = 0
	while (spelling[i]):
		if (spelling[i] == '/'): return 1
		i = i + 1
	return 0


# 'lib/assert.w' -> 'lib.assert': drop a trailing '.w' extension and
# dot the slashes, recovering the spelling import_resolve expects.
# Always returns a fresh allocation.
char* import_spelling_dotted(char* spelling):
	char* dotted = strclone(spelling)
	if (ends_with(dotted, c".w")):
		int len = strlen(dotted)
		dotted[len - 2] = 0
	str_replace(dotted, '/', '.')
	return dotted


# Dotted module path -> resolved filesystem path (dots to slashes plus the
# __arch__ substitution). Always returns a fresh allocation.
char* import_resolve(char* dotted):
	char* path = strclone(dotted)
	str_replace(path, '.', '/')
	char* resolved = import_resolve_arch(path)
	free(path)
	return resolved


# Resolve, register and compile a dotted module path (e.g. "lib.lib").
# Returns 1 when the module was compiled, 0 when it was already imported.
# Shared by import_statement() and in-process compilers (the REPL) that
# preload modules and must keep the registry consistent.
int import_module(char* dotted):
	char* resolved = import_resolve(dotted)

	# Ignore if we have already imported this path
	if (import_lookup(resolved) >= 0):
		if (verbosity >= 1):
			print2(c"Warning: ignoring duplicate import: '")
			print2(resolved)
			println2(c"'")
		free(resolved)
		return 0

	import_register(resolved)

	# Add the ".w" extension
	# Shouldnt this be done inside compile*??
	char* with_path = strjoin(resolved, c".w")
	# Bracket the nested compile with this import's spelling so a locate
	# failure can echo the line as the user wrote it; nested imports set
	# and restore their own spelling around their own compiles.
	char* old_spelling = import_current_spelling
	import_current_spelling = dotted
	char* old_retained_import = retained_pending_import
	retained_pending_import = resolved
	compile_save(with_path)
	retained_pending_import = old_retained_import
	import_current_spelling = old_spelling
	free(with_path)
	return 1


# Aliases must be plain identifiers: letters, digits and underscores, not
# starting with a digit.
void import_validate_alias(char* alias):
	int c = alias[0]
	int valid = is_ident_start_byte(c)
	int i = 1
	while (valid & (alias[i] != 0)):
		c = alias[i]
		valid = is_ident_part_byte(c)
		i = i + 1
	if (valid == 0): error3(c"invalid import alias: '", alias, c"'")


# Truncates a trailing '#' comment (and the spaces/tabs before it) off an
# import line. Import lines are read raw with read_until_end() because the
# module path is not a normal token, so get_token()'s comment skipping
# never sees them. Dotted module paths and aliases have no legal '#', so
# everything from the first '#' on is commentary. Must run before
# import_split_alias(), or a comment containing " as " would mis-split.
void import_strip_comment(char* line):
	int i = 0
	while (line[i]):
		if (line[i] == '#'):
			while (i > 0):
				int prev = line[i - 1]
				if ((prev != ' ') && (prev != 9)): break
				i = i - 1
			line[i] = 0
		else: i = i + 1


# Audited foreign boundaries (docs/projects/safe_mode.md): an import ending in
# 'unsafe "<sha256>"' attests that the module it resolves to is reviewed raw
# code. The checker trusts that file only while its bytes hash to the digest
# (safe_audit_runtime), so trust binds to the resolved implementation rather
# than to the module name. Node is the import's retained record, or -1.
list[char*] import_attested_paths
list[char*] import_attested_digests
list[int] import_attested_nodes


void import_attestation_error():
	error(c"import attestation must be unsafe \"<sha256>\" with 64 lowercase hex digits")


# Splits an optional trailing ' unsafe "<64 lowercase hex>"' clause off an
# import line, truncating the line at the clause. Returns the digest (fresh
# allocation) or 0 when the line has none.
char* import_split_attestation(char* line):
	int i = 0
	while (line[i]):
		if (starts_with(line + i, c" unsafe") && ((line[i + 7] == ' ') || (line[i + 7] == 9) || (line[i + 7] == 0))):
			int at = i + 7
			while ((line[at] == ' ') || (line[at] == 9)): at = at + 1
			if (line[at] != '"'): import_attestation_error()
			char* digest = cast(char*, malloc(65))
			for j in range(64):
				int c = line[at + 1 + j]
				if ((c < '0') || ((c > '9') && (c < 'a')) || (c > 'f')): import_attestation_error()
				digest[j] = c
			digest[64] = 0
			at = at + 65
			if (line[at] != '"'): import_attestation_error()
			at = at + 1
			while ((line[at] == ' ') || (line[at] == 9)): at = at + 1
			if (line[at] != 0): import_attestation_error()
			line[i] = 0
			return digest
		i = i + 1
	return 0


void import_attest(char* resolved, char* digest, int node):
	if (import_attested_paths == 0):
		import_attested_paths = new list[char*]
		import_attested_digests = new list[char*]
		import_attested_nodes = new list[int]
	import_attested_paths.push(strclone(resolved))
	import_attested_digests.push(digest)
	import_attested_nodes.push(node)


# coverage: exempt runs between compiles in one process; a fresh compiler starts empty
void import_attest_reset():
	if (import_attested_paths == 0): return
	for i in range(import_attested_paths.length):
		free(import_attested_paths[i])
		free(import_attested_digests[i])
	import_attested_paths.free()
	import_attested_digests.free()
	import_attested_nodes.free()
	import_attested_paths = 0
	import_attested_digests = 0
	import_attested_nodes = 0


# Splits an optional trailing " as <alias>" clause off an import line,
# truncating the line at the clause. Returns the alias (fresh allocation)
# or 0 when the line has none.
char* import_split_alias(char* line):
	int i = 0
	while (line[i]):
		if (line[i] == ' '):
			if (starts_with(line + i, c" as ")):
				line[i] = 0
				char* alias = strclone(line + i + 4)
				import_validate_alias(alias)
				return alias
		i = i + 1
	return 0


# 'w check --lint' (compiler/lint.w): a plain import of a module this
# file already imports plainly adds nothing.
void import_lint_duplicate(char* resolved, char* spelling):
	if (lint_file_active() == 0): return
	int i = import_plain_base
	while (i < import_plain_count):
		char* path = cast(char*, load_ptr(import_plain_paths + i * __word_size__))
		if (strcmp(path, resolved) == 0):
			if (lint_begin(line_number + 1, 1, c"duplicate-import")):
				warning3(c"warning: module '", spelling, c"' is already imported [duplicate-import]")
				lint_end()
			return
		i = i + 1


int import_statement():
	int retained_start = token_start_offset
	int retained_line = diag_token_line
	int retained_column = diag_token_column
	if (accept(c"import")):
		# The rest of the line is the module path plus an optional alias
		# and an optional trailing comment
		read_until_end()
		import_strip_comment(token)
		char* attestation = import_split_attestation(token)
		char* alias = import_split_alias(token)
		if (token[0] == 0): error(c"module name expected after 'import'")

		# Settled (docs/todo.txt "directory and build cleanup"): a
		# trailing .* wildcard never meant anything -- every import
		# lands the whole module in the one global symbol table, so
		# 'import grammar.*' compiled exactly the same file as
		# 'import grammar' (grammar.w), and the reference grammar
		# (tests/parser_generator/w.pg) never accepted the form. Reject
		# it with the working spelling instead of stripping it silently.
		if (ends_with(token, c".*")):
			int len = strlen(token)
			token[len - 2] = 0
			error3(c"import wildcard '.*' is not supported (an import already makes the whole module visible); use 'import ", token, c"'")

		char* resolved = import_resolve(token)
		int retained_id = -1
		if (ast_retain_mode): retained_id = retained_node_count()
		retained_import_note(token, resolved, alias, retained_start, byte_offset - 1, retained_line, retained_column)
		if (alias == 0): import_lint_duplicate(resolved, token)
		if (attestation != 0): import_attest(resolved, attestation, retained_id)

		# compile_save clobbers nextc, so only re-read it after a compile
		script_profile_gate_import()
		if (import_module(token)): nextc = get_character()
		script_profile_import_gate = 0
		if (retained_id >= 0):
			for i in range(retained_sources.length):
				char* key = retained_sources[i].import_key
				if ((key != 0) && (strcmp(key, resolved) == 0)): retained_record_at(retained_id).import_source = i
		if (alias != 0): import_alias_register(alias, resolved)
		else: import_plain_register(resolved)
		get_token()
		return 1
	return 0
