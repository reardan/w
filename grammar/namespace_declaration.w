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
	ns_declare(qualified)
	char* full = ns_names[ns_index_of(qualified)]
	free(qualified)
	get_token()
	expect(c":")
	if ((token_newline == 0) && (token[0] != 0)): error(c"a namespace body starts on a new, indented line")
	int using_count = ns_using_count()
	char* outer = ns_enter(full)
	while ((token[0] != 0) && (tab_level > start_tab_level)): analysis_run(cast(int, namespace_item), 1)
	ns_leave(outer, using_count)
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
