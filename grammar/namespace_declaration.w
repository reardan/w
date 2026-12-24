/*
Namespace blocks and 'using' (docs/projects/namespaces.md; the lookup
rules live in compiler/namespace.w).

namespace_declaration:
	'namespace' NAME ':' INDENT program_item+ DEDENT
using_statement:
	'using' namespace_name

examples:
	namespace geo:
		struct rect:
			int w
			int h
		int area(rect* r):
			return r.w * r.h
	using geo

Both words are contextual: a type or symbol named 'namespace' or 'using'
keeps its ordinary meaning.
*/
void program_item();   /* grammar/program.w */


int namespace_word_ahead(char* word):
	if (peek(word) == 0): return 0
	if ((nextc != ' ') && (nextc != 9)): return 0
	if ((type_lookup_exact(token) >= 0) || (sym_lookup_quiet(token) >= 0)): return 0
	return 1


# Declarations a namespace block cannot hold yet.
void namespace_item_check():
	char* what = 0
	if (peek(c"import")): what = c"import"
	else if (peek(c"extern")): what = c"extern"
	else if (peek(c"c_lib")): what = c"c_lib"
	else if (peek(c"c_import")): what = c"c_import"
	else if (peek(c"generator") && (nextc != '*')): what = c"generator"
	else if (peek(c"kernel") && (nextc == ' ')): what = c"kernel"
	else if (peek(c"message") && (nextc == ' ')): what = c"message"
	if (what != 0): error3(c"'", what, c"' is not supported inside a namespace")


# One declaration of a block, recovered from as a unit by 'w check'
void namespace_item():
	namespace_item_check()
	program_item()


int namespace_declaration():
	if (namespace_word_ahead(c"namespace") == 0): return 0
	int start_tab_level = tab_level
	get_token()
	int c = token[0]
	if (is_ident_start_byte(c) == 0): error(c"namespace name expected after 'namespace'")
	int i = 0
	while (token[i]):
		if (token[i] == '.'): error3(c"namespace name must be a single identifier, not '", token, c"'; nest the blocks instead")
		i = i + 1
	char* qualified = 0
	if (ns_current != 0): qualified = strclone(ns_join_n(ns_current, strlen(ns_current), token))
	else: qualified = strclone(token)
	if (ns_in_module()): error(c"a 'module private' file cannot hold a namespace block")
	if (ns_is_module(qualified)):
		error3(c"a 'module private' file cannot be reopened with a namespace block ('", qualified, c"')")
	ns_declare(qualified)
	char* full = ns_names[ns_index_of(qualified)]
	free(qualified)
	# 'private namespace inner:' hides the namespace's own name; its
	# members are reached through it, so they need no mark of their own
	if (ns_private_pending): ns_private_note(full)
	ns_private_pending = 0
	get_token()
	if (peek(c":") == 0): expect(c":")
	int using_count = ns_using_count()
	char* outer = ns_enter(full)
	# Entered before the ':' is consumed, so the body's first token is
	# read (and a qualified spelling in it resolved and checked) inside
	# the namespace
	get_token()
	if ((token_newline == 0) && (token[0] != 0)):
		ns_leave(outer, using_count)
		error(c"a namespace body starts on a new, indented line")
	while ((token[0] != 0) && (tab_level > start_tab_level)): analysis_run(cast(int, namespace_item), 1)
	ns_leave(outer, using_count)
	return 1


# 'private' before a namespace member's declaration: the member is
# visible only inside the namespace and its nested namespaces
# (compiler/namespace.w). Contextual, like 'namespace'.
void program_declaration();   /* grammar/program.w */


int private_declaration():
	if (namespace_word_ahead(c"private") == 0): return 0
	if (ns_current == 0): error(c"'private' is only allowed on a declaration inside a namespace block")
	if (ns_in_module()): error(c"a 'module private' file cannot hold a 'private' declaration (every declaration without 'export' is private already)")
	get_token()
	if (peek(c"using") || peek(c"private") || peek(c"import")):
		error3(c"'private' is not supported on '", token, c"'")
	ns_private_pending = 1
	program_declaration()
	ns_private_pending = 0
	return 1


# 'module private': a file-level directive. From here to the end of the
# file, declarations are private to the file unless marked 'export'
# (ns_module_enter). The module's name is its registered import path
# with dots ('lib.geometry'; a root file named 'tests/a.w' on the command
# line is 'tests.a'), or the file's base name for a root named by an
# absolute or '..'-relative path.
char* module_private_name():
	# An imported file: the registered module path that names this file
	# (the latest match, so a nested path wins over a same-named root)
	int k = imported_count - 1
	while (k >= 0):
		char* registered = cast(char*, load_ptr(imported_paths + k * __word_size__))
		if (import_path_matches_file(registered, filename)):
			# a root file named by an absolute or dotted-relative path has
			# no module path: its base name is used below
			if ((registered[0] == '/') || (registered[0] == '.') || (registered[1] == ':')): break
			return import_spelling_dotted(registered)
		k = k - 1
	int start = 0
	int i = 0
	while (filename[i]):
		if (filename[i] == '/'): start = i + 1
		i = i + 1
	char* name = strclone(filename + start)
	if (ends_with(name, c".w")): name[strlen(name) - 2] = 0
	i = 0
	while (name[i]):
		int c = name[i]
		if ((is_ident_start_byte(c) == 0) && ((c < '0') || (c > '9'))): name[i] = '_'
		i = i + 1
	return name


int module_directive():
	if (namespace_word_ahead(c"module") == 0): return 0
	get_token()
	if (peek(c"private") == 0): error3(c"'module private' is the only module directive, found 'module ", token, c"'")
	if (ns_in_module()):
		# repeated: already in effect
		get_token()
		accept(c";")
		return 1
	if (ns_current != 0): error(c"'module private' is a file-level directive; it cannot appear inside a namespace block")
	char* name = module_private_name()
	# Entered before 'private' is consumed, so the next token is read
	# inside the module's namespace
	ns_module_enter(name)
	free(name)
	get_token()
	accept(c";")
	return 1


# 'export' in a 'module private' file: the declaration that follows
# keeps its global name. The marker is consumed here, so the declaration
# is not also a host export (docs/projects/namespaces.md, "export").
int module_export_declaration():
	if (ns_in_module() == 0): return 0
	if (namespace_word_ahead(c"export") == 0): return 0
	get_token()
	if (peek(c"using") || peek(c"private") || peek(c"import") || peek(c"export")):
		error3(c"'export' is not supported on '", token, c"'")
	ns_export_pending = 1
	program_declaration()
	ns_export_pending = 0
	return 1


int using_statement():
	if (namespace_word_ahead(c"using") == 0): return 0
	get_token()
	int c = token[0]
	if (is_ident_start_byte(c) == 0): error(c"namespace name expected after 'using'")
	char* full = ns_resolve_namespace(token)
	if (full == 0): error3(c"unknown namespace '", token, c"'")
	get_token()
	accept(c";")
	ns_using_add(full)
	return 1
