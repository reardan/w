# wbuild: target=effects_test tag=tests dep=wv2 dep=wfixture data=tests/effects_probe.w data=tests/effects_probe.h data=structures/prelude.w data=structures/string.w data=structures/w_dynamic.w data=structures/json_codec.w data=structures/print_float.w data=structures/template_float.w data=structures/template_float64.w
# wbuild: step="bin/wv2 tests/effects_test.w -o bin/effects_test"
# wbuild: step="bin/effects_test"
# wbuild: step="bin/wfixture --streaming bin/wv2 tests/effects_alloc_error_fixture.w tests/effects_asm_error_fixture.w tests/effects_asm_native_error_fixture.w tests/effects_c_abi_error_fixture.w tests/effects_generic_error_fixture.w tests/effects_io_error_fixture.w tests/effects_mark_extern_error_fixture.w tests/effects_mark_global_error_fixture.w tests/effects_pure_error_fixture.w"
/*
Computed effect sets (compiler/effects.w, docs/projects/effect_marks.md), as
'w symbols --json' reports them: runs bin/wv2 on tests/effects_probe.w
and asserts every function's "effects", "marks" and "effects_from".

- The AST and the streaming front end print the same records, byte for
  byte, on x64 and on x86.
- A set follows the target where the source does: an 'asm x86:' /
  'asm x64:' body is every effect there and nothing on arm64.
- The helpers behind f-strings, print, var and JSON are compiled after
  their callers, so the compiler charges them from a table
  (effects_lazy_bits); the last test recomputes each helper's set from
  its source and fails if the table has fallen behind.

The last step runs the mark-violation fixtures through the streaming
front end; the effects_error_test group runs them through the default
one.
*/
import lib.testing
import lib.process
import lib.utf8
import structures.string


# The first occurrence of needle in text, or 0.
char* effects_find(char* text, char* needle):
	int i = 0
	while (text[i] != 0):
		int j = 0
		while ((needle[j] != 0) && (text[i + j] == needle[j])): j = j + 1
		if (needle[j] == 0): return &text[i]
		i = i + 1
	return 0


# stdout of 'bin/wv2 [arch] symbols --json <path> [flag]'.
char* effects_symbols(char* arch, char* path, char* flag):
	char** args = strv_new(7)
	int at = 0
	strv_set(args, at, c"bin/wv2")
	at = at + 1
	if (arch != 0):
		strv_set(args, at, arch)
		at = at + 1
	strv_set(args, at, c"symbols")
	strv_set(args, at + 1, c"--json")
	strv_set(args, at + 2, path)
	if (flag != 0): strv_set(args, at + 3, flag)
	process_result* result = process_run(args[0], args, 0, 0, 120000)
	free(cast(void*, args))
	assert1(result != 0)
	assert_equal(0, result.status)
	char* out = strclone(result.stdout_text)
	process_result_free(result)
	return out


# The function record named name: what follows its "arch" field, up to
# the closing brace. 0 when there is no such record.
char* effects_record_tail(char* text, char* name):
	char* needle = cstr(f"\{\"name\": \"{name}\", \"kind\": \"function\"")
	char* line = effects_find(text, needle)
	free(needle)
	if (line == 0): return 0
	char* tail = effects_find(line, c", \"effects\": ")
	assert1(tail != 0)
	int length = 0
	while ((tail[length] != 0) && (tail[length] != '}')): length = length + 1
	char* out = cast(char*, malloc(length + 1))
	for i in range(length): out[i] = tail[i]
	out[length] = 0
	return out


void effects_expect(char* text, char* name, char* want):
	char* got = effects_record_tail(text, name)
	if (got == 0):
		asserts(name, 0)
		return
	if (strcmp(want, got) != 0): asserts(name, 0)
	assert_strings_equal(want, got)
	free(got)


# The named function's record mentions member ("\"global_write\"").
void effects_expect_has(char* text, char* name, char* member):
	char* got = effects_record_tail(text, name)
	if (got == 0):
		asserts(name, 0)
		return
	if (effects_find(got, member) == 0): asserts(name, 0)
	free(got)


char* effects_none():
	return c", \"effects\": []"


char* effects_base_set():
	return c", \"effects\": [\"io\", \"alloc\", \"global_write\"]"


# Everything in the probe whose set is the same on every target.
void effects_expect_common(char* text):
	char* none = effects_none()
	char* io = c", \"effects\": [\"io\"]"
	char* alloc = c", \"effects\": [\"alloc\"]"
	char* global_write = c", \"effects\": [\"global_write\"]"
	char* indirect = c", \"effects\": [\"io\", \"alloc\", \"global_write\", \"indirect\"]"
	char* machine = c", \"effects\": [\"io\", \"alloc\", \"global_write\", \"asm\"]"
	char* pure = c", \"effects\": [], \"marks\": [\"pure\"]"

	# no effect: arithmetic, trapping operations, recursion, reads
	effects_expect(text, c"probe_add", none)
	effects_expect(text, c"probe_index", none)
	effects_expect(text, c"probe_recursive", none)
	effects_expect(text, c"probe_reads_global", none)
	effects_expect(text, c"probe_writes_parameter", none)
	effects_expect(text, c"probe_local_pointer", none)
	effects_expect(text, c"probe_larger", none)

	# io: the system-call built-in, through callees, extern, by address
	effects_expect(text, c"probe_write", io)
	effects_expect(text, c"probe_via", io)
	effects_expect(text, c"probe_chain", io)
	effects_expect(text, c"abs", c", \"effects\": [\"io\"], \"effects_from\": \"extern\"")
	effects_expect(text, c"probe_calls_extern", io)
	effects_expect(text, c"probe_takes_address", io)
	effects_expect(text, c"printf", c", \"effects\": [\"io\"], \"effects_from\": \"extern\"")
	effects_expect(text, c"probe_calls_variadic", io)
	effects_expect(text, c"effects_probe_c_function", c", \"effects\": [\"io\"], \"effects_from\": \"extern\"")
	effects_expect(text, c"probe_calls_c_import", io)
	effects_expect(text, c"probe_input", effects_base_set())

	# alloc: the allocator, new, container growth, an f-string
	effects_expect(text, c"probe_malloc", alloc)
	effects_expect(text, c"probe_new", alloc)
	effects_expect(text, c"probe_push", alloc)
	effects_expect(text, c"probe_insert", alloc)
	effects_expect(text, c"probe_builds_tables", alloc)
	effects_expect(text, c"__w_hash_seed_init", c", \"effects\": [\"alloc\"], \"effects_from\": \"roots\"")
	effects_expect(text, c"probe_fstring", alloc)

	# global_write
	effects_expect(text, c"probe_bump", global_write)
	effects_expect(text, c"probe_field", global_write)
	effects_expect(text, c"probe_calls_bump", global_write)
	effects_expect(text, c"probe_map_store", c", \"effects\": [\"alloc\", \"global_write\"]")
	effects_expect_has(text, c"probe_map_compound", c"\"global_write\"")
	effects_expect_has(text, c"probe_nd_store", c"\"global_write\"")

	# indirect and raw machine code: every effect
	effects_expect(text, c"probe_through", indirect)
	effects_expect(text, c"probe_hello", indirect)
	effects_expect(text, c"probe_raw_asm", machine)

	# prototypes: unmarked is the base set, a mark narrows it
	effects_expect(text, c"probe_uses_forward", effects_base_set())
	effects_expect(text, c"probe_uses_forward_pure", none)
	effects_expect(text, c"probe_forward", none)
	effects_expect(text, c"probe_forward_pure", pure)
	effects_expect(text, c"probe_declared_only", c", \"effects\": [\"alloc\", \"global_write\"], \"marks\": [\"no_io\"], \"effects_from\": \"declaration\"")
	effects_expect(text, c"probe_even", pure)
	effects_expect(text, c"probe_odd", pure)

	# marks
	effects_expect(text, c"probe_marked_no_io", c", \"effects\": [\"alloc\"], \"marks\": [\"no_io\"]")
	effects_expect(text, c"probe_marked_no_alloc", c", \"effects\": [\"io\", \"global_write\"], \"marks\": [\"no_alloc\"]")
	effects_expect(text, c"probe_marked_pure", pure)
	effects_expect(text, c"probe_two_marks", c", \"effects\": [\"global_write\"], \"marks\": [\"no_io\", \"no_alloc\"]")
	effects_expect(text, c"probe_assumed", c", \"effects\": [], \"marks\": [\"assume_pure\"], \"effects_from\": \"assume_pure\"")
	effects_expect(text, c"probe_uses_assumed", pure)

	# a call that never returns is not charged
	effects_expect(text, c"probe_die", io)
	effects_expect(text, c"probe_checked", pure)

	# generics: callers are charged from the definition's marks, each
	# instance has its own computed record
	effects_expect(text, c"probe_uses_generic", effects_base_set())
	effects_expect(text, c"probe_uses_generic_pure", none)
	effects_expect(text, c"probe_generic$int", none)
	effects_expect(text, c"probe_generic_pure$int", pure)
	effects_expect(text, c"probe_uses_late_generic", effects_base_set())
	effects_expect(text, c"probe_late$int", none)

	# a generator's body runs on its own stack, through the context
	# switch: every effect
	effects_expect(text, c"probe_count", indirect)
	effects_expect(text, c"probe_noisy", indirect)
	effects_expect(text, c"main", none)


void test_effects_probe_x64():
	char* text = effects_symbols(0, c"tests/effects_probe.w", 0)
	effects_expect_common(text)
	effects_expect(text, c"probe_asm", c", \"effects\": [\"io\", \"alloc\", \"global_write\", \"asm\"]")
	free(text)


void test_effects_probe_x86():
	char* text = effects_symbols(c"x86", c"tests/effects_probe.w", 0)
	effects_expect_common(text)
	effects_expect(text, c"probe_asm", c", \"effects\": [\"io\", \"alloc\", \"global_write\", \"asm\"]")
	free(text)


# No 'asm arm64:' block, so the portable body is what arm64 compiles.
void test_effects_probe_arm64():
	char* text = effects_symbols(c"arm64", c"tests/effects_probe.w", 0)
	effects_expect_common(text)
	effects_expect(text, c"probe_asm", effects_none())
	free(text)


void effects_same_under_streaming(char* arch):
	char* ast = effects_symbols(arch, c"tests/effects_probe.w", 0)
	char* streaming = effects_symbols(arch, c"tests/effects_probe.w", c"--streaming")
	assert1(effects_find(ast, c"\"effects\": [") != 0)
	assert_strings_equal(ast, streaming)
	free(ast)
	free(streaming)


void test_effects_front_ends_agree():
	effects_same_under_streaming(0)
	effects_same_under_streaming(c"x86")
	effects_same_under_streaming(c"arm64")


# The mark-violation messages bin/wv2 prints for fixture under the
# given front-end flags, in order ("error: function '...' is marked").
char* effects_violations(char* arch, char* fixture, char* flag1, char* flag2):
	char** args = strv_new(8)
	int at = 0
	strv_set(args, at, c"bin/wv2")
	strv_set(args, at + 1, arch)
	at = at + 2
	if (flag1 != 0):
		strv_set(args, at, flag1)
		at = at + 1
	if (flag2 != 0):
		strv_set(args, at, flag2)
		at = at + 1
	strv_set(args, at, fixture)
	strv_set(args, at + 1, c"-o")
	strv_set(args, at + 2, c"bin/effects_test_fixture_out")
	process_result* result = process_run(args[0], args, 0, 0, 120000)
	free(cast(void*, args))
	assert1(result != 0)
	assert1(result.status != 0)
	string_builder* out = string_new()
	char* line = result.stderr_text
	while (line[0] != 0):
		int length = 0
		while ((line[length] != 0) && (line[length] != 10)): length = length + 1
		if (starts_with(line, c"error: function '")):
			for i in range(length): string_append_char(out, line[i])
			string_append_char(out, 10)
		if (line[length] == 0): break
		line = &line[length + 1]
	process_result_free(result)
	char* text = strclone(out.data)
	string_free(out)
	return text


# Every front-end mode reports the same violations for a fixture: the
# default AST front end, --ast-required, the retained emitter, the
# streaming grammar, and the streaming grammar with AST expression
# groups (whose assignment targets take the AST emitter's path).
void effects_modes_agree(char* arch, char* fixture):
	char* want = effects_violations(arch, fixture, 0, 0)
	assert1(effects_find(want, c"is marked @") != 0)
	char* got = effects_violations(arch, fixture, c"--ast-required", 0)
	assert_strings_equal(want, got)
	free(got)
	got = effects_violations(arch, fixture, c"--ast-emit-retained", 0)
	assert_strings_equal(want, got)
	free(got)
	got = effects_violations(arch, fixture, c"--streaming", 0)
	assert_strings_equal(want, got)
	free(got)
	got = effects_violations(arch, fixture, c"--streaming", c"--ast-expressions")
	assert_strings_equal(want, got)
	free(got)
	free(want)


void test_effects_violations_same_in_every_mode():
	effects_modes_agree(c"x86", c"tests/effects_io_error_fixture.w")
	effects_modes_agree(c"x86", c"tests/effects_alloc_error_fixture.w")
	effects_modes_agree(c"x86", c"tests/effects_pure_error_fixture.w")
	effects_modes_agree(c"x86", c"tests/effects_generic_error_fixture.w")
	effects_modes_agree(c"x86", c"tests/effects_asm_error_fixture.w")
	effects_modes_agree(c"x64", c"tests/effects_pure_error_fixture.w")
	effects_modes_agree(c"x64", c"tests/effects_asm_native_error_fixture.w")
	effects_modes_agree(c"arm64", c"tests/effects_pure_error_fixture.w")
	effects_modes_agree(c"arm64", c"tests/effects_io_error_fixture.w")


# What compiler/effects.w's effects_lazy_bits charges a caller of the
# helper, as bits: 1 io, 2 alloc, 4 global_write, 16 indirect.
int effects_lazy_charge(char* name):
	if (starts_with(name, c"__w_template") || starts_with(name, c"__w_var_")): return 2
	if ((strcmp(name, c"__w_max") == 0) || (strcmp(name, c"__w_min") == 0) || (strcmp(name, c"__w_abs") == 0) || (strcmp(name, c"strlen") == 0)): return 0
	if ((strcmp(name, c"__w_any") == 0) || (strcmp(name, c"__w_all") == 0)): return 0
	if ((strcmp(name, c"__w_split") == 0) || (strcmp(name, c"__w_join") == 0) || (strcmp(name, c"__w_enum_name") == 0)): return 2
	if (starts_with(name, c"__w_print") || (strcmp(name, c"__w_json_encode") == 0)): return 23
	return 7


int effects_tail_bits(char* tail):
	int bits = 0
	if (effects_find(tail, c"\"io\"") != 0): bits = bits | 1
	if (effects_find(tail, c"\"alloc\"") != 0): bits = bits | 2
	if (effects_find(tail, c"\"global_write\"") != 0): bits = bits | 4
	if (effects_find(tail, c"\"asm\"") != 0): bits = bits | 8
	if (effects_find(tail, c"\"indirect\"") != 0): bits = bits | 16
	return bits


# Every helper named in names is defined in module, and its computed
# set is inside what the table charges.
void effects_lazy_module(char* arch, char* module, char* names):
	char* text = effects_symbols(arch, module, 0)
	int at = 0
	while (names[at] != 0):
		int length = 0
		while ((names[at + length] != 0) && (names[at + length] != ' ')): length = length + 1
		char* name = cast(char*, malloc(length + 1))
		for i in range(length): name[i] = names[at + i]
		name[length] = 0
		char* tail = effects_record_tail(text, name)
		if (tail == 0): asserts(name, 0)
		else:
			int computed = effects_tail_bits(tail)
			int charged = effects_lazy_charge(name)
			if ((computed & ~charged) != 0): asserts(name, 0)
			assert_equal(0, computed & ~charged)
			free(tail)
		free(name)
		at = at + length
		while (names[at] == ' '): at = at + 1
	free(text)


void effects_lazy_modules(char* arch):
	effects_lazy_module(arch, c"structures/prelude.w", c"__w_print_int __w_print_cstr __w_print_str __w_print_list __w_print_nl input read_all ints __w_max __w_min __w_abs strlen __w_print_char __w_any __w_all __w_lines __w_words __w_split __w_join __w_enum_name")
	effects_lazy_module(arch, c"structures/print_float.w", c"__w_print_float32")
	effects_lazy_module(arch, c"structures/string.w", c"__w_template_new __w_template_bytes __w_template_cstr __w_template_int __w_template_str __w_template_finish __w_template_fmt")
	effects_lazy_module(arch, c"structures/template_float.w", c"__w_template_float")
	# float64 formatting is 64-bit only
	if (arch == 0): effects_lazy_module(arch, c"structures/template_float64.w", c"__w_template_float64")
	effects_lazy_module(arch, c"structures/w_dynamic.w", c"__w_var_box_int __w_var_box_cstr __w_var_box_str __w_var_unbox_int __w_var_unbox_cstr __w_var_unbox_str __w_var_add __w_var_sub __w_var_mul __w_var_div __w_var_eq __w_var_cmp __w_var_to_cstr")
	effects_lazy_module(arch, c"structures/json_codec.w", c"__w_json_encode __w_json_decode")


void test_effects_lazy_table_covers_helpers():
	effects_lazy_modules(0)
	effects_lazy_modules(c"x86")
