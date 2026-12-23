int parse_constant_literal(char* what, char* name);
void ast_enum_value(int binding, int value);
int enum_rodata_value(int value);   /* grammar/program.w */
int sum_declaration_ahead(int start_tab_level);   /* grammar/sum_type.w */
void sum_declaration(int start_tab_level, int defhash_start);
# Forward declaration: defhash_note is defined in compiler/compiler.w,
# which compiles after grammar/.
void defhash_note(char* name, char* kind, int file_index, int line, int column, int start_offset, int end_offset);


int enum_declaration():
	int defhash_start = token_start_offset
	if (accept(c"enum")):
		int start_tab_level = tab_level
		# A body with payload variants declares a sum type
		if (sum_declaration_ahead(start_tab_level)):
			sum_declaration(start_tab_level, defhash_start)
			return 1
		ns_qualify_token()
		char* defhash_name = strclone(token)
		int defhash_line = diag_token_line
		int defhash_column = diag_token_column
		int type_index = type_lookup_exact(token)
		if (type_index < 0): type_index = type_push_size(strclone(token), 4)
		else: type_redefine(type_index, 4)
		# a redefinition (or a type index a REPL rollback freed and
		# reused) must not keep older constants in enum_name's registry
		enum_forget_constants(type_index)
		type_set_decl_location(type_index, decl_file_index(), diag_token_line, diag_token_column)
		type_set_kind(type_index, type_kind_enum)
		int name_symbol = sym_declare_global(token, type_index, 1)
		# unless a global or function already holds the name
		if (table[name_symbol + 1] != 'D'): sym_set_enum_name(name_symbol)
		get_token()
		expect(c":")
		int value = 0
		while (tab_level > start_tab_level):
			ns_qualify_token()
			char* value_name = strclone(token)
			int value_line = diag_token_line
			int value_column = diag_token_column
			get_token()
			if (accept(c"=")):
				# a constant expression (grammar/program.w), which may
				# name the enum's earlier values
				value = parse_constant_literal(c"enum value", value_name)
			int current_symbol = sym_declare_global(value_name, type_index, 1)
			sym_set_decl_location(current_symbol, decl_file_index(), value_line, value_column)
			sym_set_enum_constant(current_symbol)
			# The constant's int32 lives at the symbol's address
			# (identifier.w loads it like a global). Inline in the code
			# stream, except on wasm, where code is not addressable
			# memory (and stray bytes between the size-prefixed function
			# units would corrupt the code section): there it goes into
			# the data segment. An object keeps it in .rodata, so its
			# code sections hold only instructions.
			if (ast_expressions_mode >= 2): ast_enum_value(current_symbol, value)
			else if (elf_object): sym_define_global_at(current_symbol, enum_rodata_value(value))
			else if (target_isa == 2):
				sym_define_global_at(current_symbol, data_offset + datapos)
				emit_data_word(value)
			else:
				# A cell of its own to the layout pass, which drops it
				# when nothing reads it (code_generator/reloc.w)
				if (reloc_mode): reloc_object_begin(current_symbol)
				sym_define_global(current_symbol)
				emit_int32(value)
				if (reloc_mode): reloc_function_end()
			enum_register_constant(type_index, value_name, value)
			value = value + 1
			pointer_indirection = 0
		defhash_note(defhash_name, c"enum", decl_file_index(), defhash_line, defhash_column, defhash_start, token_start_offset)
		return 1
	return 0
