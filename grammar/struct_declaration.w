/*

struct_declaration identifier :
	type_name identifier
	...

*/
# Forward declaration: defhash_note is defined in compiler/compiler.w,
# which compiles after grammar/.
void defhash_note(char* name, char* kind, int file_index, int line, int column, int start_offset, int end_offset);
# Defined in grammar/type_redefine.w (it needs the descriptor caches and the
# enum registry, which compile later); the union, enum and message
# declarations use it too.
void type_redefine(int type_index, int size);
void incomplete_global_complete(int type_index);   /* grammar/program.w */


int struct_declaration():
	int current_symbol
	int num_fields = 0
	int type_index = 0
	int defhash_start = token_start_offset
	# parent_expression()
	if (accept(c"struct")):
		int start_tab_level = tab_level
		# 'struct name[T, ...]:' declares a generic struct: record the
		# span and skip it; instantiations re-parse it (grammar/generic.w).
		# generic_register_struct() records its own defhash entry (kind
		# 'generic_struct', wave plan C task 4f) over that same span, so
		# this branch does not call defhash_note itself.
		if (nextc == '['):
			if (ns_current != 0): error(c"generic declarations are not supported inside a namespace")
			generic_register_struct()
			return 1
		if (verbosity >= 1):
			print_int(c"start_tab_level: ", start_tab_level)
			print_string(c"struct accepted name: ", token)
			println2(c"")

		ns_qualify_token()
		char* defhash_name = strclone(token)
		int defhash_line = diag_token_line
		int defhash_column = diag_token_column
		# emit struct type with token name; size starts at 0 and grows per
		# field. A repeated name (REPL redefinition) reuses and resets the
		# existing record in place instead of pushing an unreachable
		# duplicate — see type_reset_for_redefinition.
		type_index = type_lookup_exact(token)
		if (type_index < 0): type_index = type_push_size(strclone(token), 0)
		else: type_redefine(type_index, 0)
		type_set_decl_location(type_index, decl_file_index(), diag_token_line, diag_token_column)
		current_symbol = sym_declare_global(token, type_index, 1)
		# type_print_all()

		get_token()
		# print_string("token_colon: ", token)
		expect(c":")
		while (tab_level > start_tab_level):
			if (verbosity >= 1):
				print2(c"type_token: ")
				print2(token)
			int field_type = type_name()
			seg_storage_check(field_type, c"a struct field")
			if (verbosity >= 1):
				print_int0(c"[", field_type)
				println2(c"]")

			type_add_arg(type_index, strclone(token), field_type)
			# A field embedding its own struct by value has infinite layout:
			# every consumer that walks the shape recurses endlessly (wfuzz
			# found the stack overflow, minimized to two lines, in
			# type_has_array_field, init_array_field_descriptors_at and
			# global_storage_ast_build). The struct name pre-registers before
			# its fields parse, so the field type lookup succeeds and only
			# this completion-time check can stop it. Pointer fields already
			# returned 0 inside the walk.
			if (type_embeds_depth(field_type, type_index, 0)):
				error(c"recursive struct type: a field embeds the struct by value")
				return 1
			if (verbosity >= 1):
				print_int(c"num_fields: ", num_fields)
				print_string(c"field: ", token)
				print_error(c"\x0a")

			get_token()
			num_fields = num_fields + 1
			pointer_indirection = 0


		incomplete_global_complete(type_index)
		defhash_note(defhash_name, c"struct", decl_file_index(), defhash_line, defhash_column, defhash_start, token_start_offset)
		return 1

	return 0
