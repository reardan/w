# wbuild: x64 arch=arm64 arch=arm64_darwin
# wbuild: deps=examples/scripting/
# wbuild: deps=tests/addon_codec_fixture.w
# wbuild: step="env W_ADDON_CHECKED=1 bin/addon_host_test --filter provenance,bind_and_load" expect_stdout="All tests passed"
# wbuild: step="bin/wv2 x64 examples/scripting/addon_host.w -o bin/addon_host_example"
# wbuild: step="bin/addon_host_example examples/scripting/addon_v1.w examples/scripting/addon_v2.w examples/scripting/addon_bad.w" expect_stdout="addon host OK" expect_stdout="demo:2: error: Cannot find symbol: 'no_such_symbol'" expect_stdout="function on_recurse"
# The addon engine API (repl/embed.w, docs/projects/scripting.md Phase E):
# bind, load, reload with repatching, rejected reloads with captured
# diagnostics, fault and stack-overflow recovery, generation rollback,
# provenance off by default. One engine per process; every test uses its
# own addon names. The engine compiles lib/ and structures/ from source at
# run time, found from the working directory (the repository root under
# wexec). The extra steps build and run examples/scripting/addon_host.w.
import lib.testing
import repl.embed
import lib.env


int host_calls
int host_value


void host_note(int v):
	host_calls = host_calls + 1
	host_value = v


int host_twice(int v):
	return v * 2


int addon_test_ready


void assert_true(int condition):
	asserts(c"expected true", condition)


# W_ADDON_CHECKED=1 (the extra step below) starts the engine with
# engine_checked, which keeps allocation provenance on.
int addon_test_checked():
	char* v = env_get(c"W_ADDON_CHECKED")
	return (v != 0) && (strcmp(v, c"1") == 0)


void addon_test_engine():
	if (addon_test_ready): return;
	int flags = 0
	if (addon_test_checked()): flags = engine_checked
	asserts(c"engine_init", engine_init(0, flags))
	asserts(c"bind host_note", engine_bind(c"host_note", c"fn(int) -> void", cast(int, host_note)))
	asserts(c"bind host_twice", engine_bind(c"host_twice", c"fn(int) -> int", cast(int, host_twice)))
	addon_test_ready = 1


# No testing_file_setup() here: the engine remembers the thread that
# initialized it (engine_tid) and recovers a faulting addon call only on
# that thread, so an engine set up in the runner cannot recover a fault
# in a test's forked process. Every test starts its own engine.


# Call a session function that must not fault.
int addon_test_call(char* name, int arg):
	int ok = 0
	int address = engine_symbol(name)
	asserts(name, address != 0)
	int v = engine_call1(address, arg, &ok)
	asserts(c"call returned", ok == 1)
	return v


int addon_test_global(char* name):
	int at = engine_symbol(name)
	asserts(name, at != 0)
	return load_word(cast(char*, at))


void test_provenance_off_by_default():
	addon_test_engine()
	assert_equal(addon_test_checked(), engine_provenance_enabled())


void test_bind_and_load():
	addon_test_engine()
	engine_result r = engine_load(c"bind_addon", c"int ba_seen\nint ba_tick(int f):\n\tba_seen = ba_seen + 1\n\thost_note(f + 100)\n\treturn host_twice(f)\n")
	assert_equal(engine_ok, r.status)
	assert_equal(0, r.errors)
	assert_strings_equal(c"", r.diagnostics)
	int calls = host_calls
	assert_equal(42, addon_test_call(c"ba_tick", 21))
	assert_equal(calls + 1, host_calls)
	assert_equal(121, host_value)
	assert_equal(1, addon_test_global(c"ba_seen"))
	assert_equal(engine_symbol(c"ba_tick"), engine_addon_symbol(c"bind_addon", c"ba_tick"))
	# a bind with a bad signature or an empty address is refused
	assert_equal(0, engine_bind(c"bad_sig", c"int", cast(int, host_note)))
	assert_equal(0, engine_bind(c"bad_addr", c"fn() -> void", 0))
	assert_equal(0, engine_bind(c"bad name", c"fn() -> void", cast(int, host_note)))


void test_load_error_diagnostics_captured():
	addon_test_engine()
	int pos = codepos
	engine_result r = engine_load(c"broken_addon", c"int bk_fn(int f):\n\treturn f + bk_missing\n")
	assert_equal(engine_error, r.status)
	assert_equal(1, r.errors)
	assert_contains(r.diagnostics, c"\"file\": \"broken_addon\"")
	assert_contains(r.diagnostics, c"\"line\": 2")
	assert_contains(r.diagnostics, c"Cannot find symbol: 'bk_missing'")
	assert_equal(0, engine_symbol(c"bk_fn"))
	assert_equal(pos, codepos)
	# the name was never loaded, so it can be loaded fresh
	engine_result ok = engine_load(c"broken_addon", c"int bk_fn(int f):\n\treturn f + 1\n")
	assert_equal(engine_ok, ok.status)
	assert_equal(8, addon_test_call(c"bk_fn", 7))


void test_reload_repatches_callers():
	addon_test_engine()
	# rp_base's rp_summary calls rp_value; rp_over (loaded later) redefines
	# rp_value, and late binding repatches rp_summary to it
	assert_equal(engine_ok, engine_load(c"rp_base", c"int rp_value(int f):\n\treturn f + 1\n\nint rp_summary(int x):\n\treturn rp_value(1000)\n").status)
	assert_equal(1001, addon_test_call(c"rp_summary", 0))
	assert_equal(engine_ok, engine_load(c"rp_over", c"int rp_value(int f):\n\treturn f + 2\n").status)
	assert_equal(1002, addon_test_call(c"rp_summary", 0))
	# reloading rp_over releases its old rp_value (rp_summary's site is
	# pointed back at rp_base's, then at the new one)
	int pos = codepos
	for i in range(10): assert_equal(engine_ok, engine_reload(c"rp_over", c"int rp_value(int f):\n\treturn f + 3\n").status)
	assert_equal(pos, codepos)
	assert_equal(1003, addon_test_call(c"rp_summary", 0))
	# engine_load of a loaded name is a reload
	assert_equal(engine_ok, engine_load(c"rp_over", c"int rp_value(int f):\n\treturn f + 4\n").status)
	assert_equal(1004, addon_test_call(c"rp_summary", 0))
	# each addon's own definition stays reachable
	assert_true(engine_addon_symbol(c"rp_base", c"rp_value") != engine_addon_symbol(c"rp_over", c"rp_value"))


void test_reload_resets_state_and_replays_later_units():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"rs_first", c"int rs_count\nint rs_bump(int x):\n\trs_count = rs_count + x\n\treturn rs_count\n").status)
	assert_equal(engine_ok, engine_load(c"rs_second", c"int rs_use(int x):\n\treturn rs_bump(x) * 10\n").status)
	assert_equal(50, addon_test_call(c"rs_use", 5))
	assert_equal(5, addon_test_global(c"rs_count"))
	# reloading rs_first (same source) resets its globals and recompiles
	# rs_second after it
	engine_result r = engine_reload(c"rs_first", 0)
	assert_equal(engine_ok, r.status)
	assert_equal(0, addon_test_global(c"rs_count"))
	assert_equal(10, addon_test_call(c"rs_use", 1))
	assert_true(engine_addon_symbol(c"rs_second", c"rs_use") != 0)


void test_rejected_reload_keeps_running_version_and_state():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"rj_addon", c"int rj_state\nint rj_tick(int f):\n\trj_state = rj_state + 1\n\treturn f * 2\n").status)
	addon_test_call(c"rj_tick", 1)
	addon_test_call(c"rj_tick", 1)
	int pos = codepos
	engine_result r = engine_reload(c"rj_addon", c"int rj_state\nint rj_tick(int f):\n\treturn f * rj_nope\n")
	assert_equal(engine_error, r.status)
	assert_equal(1, r.errors)
	assert_contains(r.diagnostics, c"\"file\": \"rj_addon\"")
	assert_contains(r.diagnostics, c"Cannot find symbol: 'rj_nope'")
	assert_equal(pos, codepos)
	assert_equal(2, addon_test_global(c"rj_state"))
	assert_equal(10, addon_test_call(c"rj_tick", 5))


void test_reload_with_faulting_top_level_falls_back():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"ff_addon", c"int ff_fn(int x):\n\treturn x + 1\n").status)
	engine_result r = engine_reload(c"ff_addon", c"int ff_fn(int x):\n\treturn x + 2\n\nint* ff_p = cast(int*, 0)\nff_p[0] = 1\n")
	assert_equal(engine_faulted, r.status)
	assert_contains(engine_fault_text, c"SIGSEGV in addon 'ff_addon' function <top level>")
	assert_equal(2, addon_test_call(c"ff_fn", 1))


void test_segfault_recovery():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"sf_addon", c"int sf_crash(int x):\n\tint* p = cast(int*, 0)\n\treturn p[x]\n\nint sf_lib(int x):\n\treturn strlen(cast(char*, 0))\n\nint sf_div(int x):\n\treturn 10 / x\n").status)
	int ok = 1
	assert_equal(0, engine_call1(engine_symbol(c"sf_crash"), 0, &ok))
	assert_equal(0, ok)
	assert_contains(engine_fault_text, c"SIGSEGV in addon 'sf_addon' function sf_crash")
	# a fault in a library routine names the addon frame that called it
	engine_call1(engine_symbol(c"sf_lib"), 0, &ok)
	assert_equal(0, ok)
	assert_contains(engine_fault_text, c"in addon 'sf_addon' function sf_lib (in strlen)")
	# AArch64 sdiv returns 0 for a zero divisor instead of trapping
	if (__target_isa__ != 1):
		engine_call1(engine_symbol(c"sf_div"), 0, &ok)
		assert_equal(0, ok)
		assert_contains(engine_fault_text, c"SIGFPE in addon 'sf_addon' function sf_div")
	# the engine keeps working
	assert_equal(5, addon_test_call(c"sf_div", 2))


void test_stack_overflow_recovery():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"so_addon", c"int so_deep(int n):\n\tif (n == 0): return 0\n\treturn so_deep(n - 1) + 1\n").status)
	int ok = 1
	engine_call1(engine_symbol(c"so_deep"), 100000000, &ok)
	assert_equal(0, ok)
	assert_contains(engine_fault_text, c"SIGSEGV in addon 'so_addon' function so_deep")
	# twice: the alternate stack is usable again after the long jump
	engine_call1(engine_symbol(c"so_deep"), 100000000, &ok)
	assert_equal(0, ok)
	assert_equal(1000, addon_test_call(c"so_deep", 1000))


int host_reenter(int x):
	int ok = 1
	engine_call1(engine_symbol(c"ne_crash"), x, &ok)
	asserts(c"inner fault caught", ok == 0)
	return 7


void test_nested_calls_keep_outer_window():
	addon_test_engine()
	asserts(c"bind host_reenter", engine_bind(c"host_reenter", c"fn(int) -> int", cast(int, host_reenter)))
	assert_equal(engine_ok, engine_load(c"ne_addon", c"int ne_crash(int x):\n\tint* p = cast(int*, 0)\n\treturn p[x]\n\nint ne_outer(int x):\n\treturn host_reenter(x) + 1\n").status)
	assert_equal(8, addon_test_call(c"ne_outer", 0))
	# the outer window still catches a fault after the nested call
	int ok = 1
	engine_call1(engine_symbol(c"ne_crash"), 0, &ok)
	assert_equal(0, ok)


void test_generation_rollback():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"gr_base", c"int gr_value(int f):\n\treturn f + 1\n\nint gr_summary(int x):\n\treturn gr_value(x)\n").status)
	engine_generation* g = engine_checkpoint()
	int pos = codepos
	int tab = table_pos
	assert_equal(engine_ok, engine_load(c"gr_over", c"int gr_value(int f):\n\treturn f + 50\n").status)
	assert_equal(engine_ok, engine_load(c"gr_more", c"int gr_extra(int f):\n\treturn f * 3\n").status)
	assert_equal(60, addon_test_call(c"gr_summary", 10))
	engine_rollback(g)
	assert_equal(pos, codepos)
	assert_equal(tab, table_pos)
	assert_equal(0, engine_symbol(c"gr_extra"))
	assert_equal(0, engine_addon_symbol(c"gr_over", c"gr_value"))
	# gr_summary's call site points at gr_base's gr_value again, even once
	# new code overwrites the released region
	assert_equal(11, addon_test_call(c"gr_summary", 10))
	assert_equal(engine_ok, engine_load(c"gr_filler", c"int gr_f1(int a):\n\treturn a + a + a + a + a + a + a + a\n\nint gr_f2(int a):\n\treturn gr_f1(a) * gr_f1(a + 1)\n").status)
	assert_equal(11, addon_test_call(c"gr_summary", 10))
	# the same generation can be rolled back to again
	engine_rollback(g)
	assert_equal(pos, codepos)
	engine_generation_free(g)


# Session helper returning a char* (a JSON string, say).
char* addon_test_text(char* name):
	return cast(char*, addon_test_call(name, 0))


void test_struct_redefinition_rolls_back():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"sr_base", c"import structures.json\nstruct sr_pt:\n\tint x\n\nsr_pt* sr_v = new sr_pt(5)\nchar* sr_json(int unused):\n\treturn json_stringify(to_json(sr_v))\n").status)
	assert_strings_equal(c"{\"x\":5}", addon_test_text(c"sr_json"))
	engine_generation* g = engine_checkpoint()
	# a later addon redefines the struct (in place in the type table) and
	# encodes it
	assert_equal(engine_ok, engine_load(c"sr_over", c"struct sr_pt:\n\tint x\n\tint y\n\nsr_pt* sr_w = new sr_pt(1, 2)\nchar* sr_json2(int unused):\n\treturn json_stringify(to_json(sr_w))\n").status)
	assert_strings_equal(c"{\"x\":1,\"y\":2}", addon_test_text(c"sr_json2"))
	engine_rollback(g)
	engine_generation_free(g)
	# the original layout is back for new compiles, codec included
	assert_equal(engine_ok, engine_load(c"sr_after", c"char* sr_json3(int unused):\n\treturn json_stringify(to_json(sr_v))\n").status)
	assert_strings_equal(c"{\"x\":5}", addon_test_text(c"sr_json3"))
	# a rejected reload that redefines the struct leaves it alone too
	engine_result bad = engine_reload(c"sr_after", c"struct sr_pt:\n\tint q\n\nchar* sr_json3(int unused):\n\treturn sr_missing\n")
	assert_equal(engine_error, bad.status)
	assert_equal(engine_ok, engine_load(c"sr_last", c"char* sr_json4(int unused):\n\treturn json_stringify(to_json(sr_v))\n").status)
	assert_strings_equal(c"{\"x\":5}", addon_test_text(c"sr_json4"))


void test_saved_vars_survive_reload_with_layout_change():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"sv_addon", c"struct sv_db:\n\tint kills\n\tchar* name\n\nsv_db* sv_state = new sv_db(0, c\"fresh\")\nint sv_kill(int n):\n\tsv_state.kills = sv_state.kills + n\n\treturn sv_state.kills\n").status)
	asserts(c"register", engine_saved_vars(c"sv_addon", c"sv_state"))
	addon_test_call(c"sv_kill", 5)
	addon_test_call(c"sv_kill", 2)
	# v2 adds a field in front and renames nothing: kills carries over by
	# name, level keeps v2's initializer
	engine_result r = engine_reload(c"sv_addon", c"struct sv_db:\n\tint level\n\tint kills\n\tchar* name\n\nsv_db* sv_state = new sv_db(9, 0, c\"fresh\")\nint sv_kill(int n):\n\tsv_state.kills = sv_state.kills + n\n\treturn sv_state.kills * 100 + sv_state.level\n")
	assert_equal(engine_ok, r.status)
	assert_strings_equal(c"", r.diagnostics)
	assert_equal(809, addon_test_call(c"sv_kill", 1))
	assert_contains(saved_vars_get(c"sv_addon.sv_state"), c"\"kills\":7")
	# a plain reload of the same source keeps it as well
	assert_equal(engine_ok, engine_reload(c"sv_addon", 0).status)
	assert_equal(909, addon_test_call(c"sv_kill", 1))


void test_saved_vars_value_struct_and_files():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"sw_addon", c"struct sw_cfg:\n\tint volume\n\tint muted\n\nsw_cfg sw_settings\nsw_settings.volume = 50\nint sw_set(int v):\n\tsw_settings.volume = v\n\treturn sw_settings.volume\n\nint sw_get(int unused):\n\treturn sw_settings.volume\n").status)
	asserts(c"register", engine_saved_vars(c"sw_addon", c"sw_settings"))
	addon_test_call(c"sw_set", 77)
	# store on demand and persist, as a host does at exit
	assert_equal(1, engine_saved_vars_store(c"sw_addon"))
	char* path = c"bin/addon_host_saved_vars.json"
	assert_equal(1, saved_vars_write_file(path))
	addon_test_call(c"sw_set", 1)
	saved_vars_forget(c"sw_addon.sw_settings")
	# ... and loads it back at the next start, after the addon loaded
	assert_equal(1, saved_vars_read_file(path))
	unlink(path)
	assert_equal(1, engine_saved_vars_restore(c"sw_addon"))
	assert_equal(77, addon_test_call(c"sw_get", 0))
	# a reload stores the live value first, then restores it (a value
	# struct global is assigned by copy)
	addon_test_call(c"sw_set", 64)
	assert_equal(engine_ok, engine_reload(c"sw_addon", 0).status)
	assert_equal(64, addon_test_call(c"sw_get", 0))


void test_cached_json_descriptors_after_rollback():
	addon_test_engine()
	engine_generation* g = engine_checkpoint()
	int cached = json_codec_count
	char* source = c"import structures.json\nstruct cj_leaf:\n\tint value\n\nstruct cj_tree:\n\tcj_leaf leaf\n\tlist[int] values\n\ncj_tree* cj_state = new cj_tree\ncj_state.leaf.value = 7\ncj_state.values = new list[int]\ncj_state.values.push(3)\nchar* cj_json(int unused):\n\treturn json_stringify(to_json(cj_state))\n"
	for i in range(2):
		assert_equal(engine_ok, engine_load(c"cj_addon", source).status)
		assert_strings_equal(c"{\"leaf\":{\"value\":7},\"values\":[3]}", addon_test_text(c"cj_json"))
		int filled = json_codec_count
		assert_equal(engine_ok, engine_load(c"cj_again", c"char* cj_json_again(int unused):\n\treturn json_stringify(to_json(cj_state))\n").status)
		assert_equal(filled, json_codec_count)
		assert_strings_equal(c"{\"leaf\":{\"value\":7},\"values\":[3]}", addon_test_text(c"cj_json_again"))
		engine_rollback(g)
		assert_equal(cached, json_codec_count)
	engine_generation_free(g)


void test_cached_protobuf_descriptors_after_rollback():
	addon_test_engine()
	assert_equal(engine_ok, engine_load(c"pc_types", c"import tests.addon_codec_fixture\n").status)
	engine_generation* g = engine_checkpoint()
	int cached = protobuf_desc_count
	# Each builtin after the first proto_descriptor reuses its cached
	# descriptor. The nested message and label exercise pointer fields.
	char* source = c"int pc_roundtrip(int value):\n\taddon_codec_record* p = cast(addon_codec_record*, pb_message_new(proto_descriptor(addon_codec_record)))\n\tp.child = cast(addon_codec_leaf*, pb_message_new(proto_descriptor(addon_codec_leaf)))\n\tp.child.value = cast(int32, value)\n\tp.label.data = c\"native\"\n\tp.label.length = 6\n\tpb_bytes* wire = to_proto(p)\n\taddon_codec_record* back = from_proto(addon_codec_record, wire)\n\tint result = cast(int, back.child.value) + back.label.length\n\tpb_free_message(proto_descriptor(addon_codec_record), cast(char*, back))\n\tpb_bytes_free(wire)\n\tfree(cast(char*, p.child))\n\tfree(cast(char*, p))\n\treturn result\n"
	for i in range(2):
		assert_equal(engine_ok, engine_load(c"pc_addon", source).status)
		assert_equal(48, addon_test_call(c"pc_roundtrip", 42))
		assert_true(protobuf_desc_count > cached)
		engine_rollback(g)
		assert_equal(cached, protobuf_desc_count)
	engine_generation_free(g)


# Darwin executes code above 4 GB, with mutable globals outside MAP_JIT.
# Exercise actual writes and faults as well as the compiler arena layout.
void test_darwin_write_protection_and_data_rollback():
	addon_test_engine()
	if (target_os != 1 || target_isa != 1): return
	assert_true((code_offset >> 16) > 65535)
	assert_true((data_offset >> 16) > 65535)
	assert_equal(1, data_split)
	assert_true(data_offset + data_size <= code_offset || data_offset >= code_offset + code_size)
	# wx_unaligned loads a word that straddles a 16-byte boundary. An
	# unaligned load-acquire inside one 16-byte block does not fault on
	# Apple silicon (LSE2), and whether &words[0] + 1 crossed one depended
	# on how deep the caller's stack happened to be.
	char* source = c"int wx_value\nint wx_change(int x):\n\twx_value = x\n\treturn wx_value\n\nint wx_write_code(int x):\n\tchar* p = cast(char*, wx_change)\n\tp[0] = 0\n\treturn x\n\nint wx_unaligned(int x):\n\tint[4] words\n\twords[0] = x\n\tint a = (cast(int, &words[0]) | 15) - 3\n\treturn atomic_load(cast(int*, a))\n"
	assert_equal(engine_ok, engine_load(c"wx_addon", source).status)
	assert_equal(42, addon_test_call(c"wx_change", 42))
	int address = engine_symbol(c"wx_value")
	assert_true(address >= data_offset && address < data_offset + datapos)
	int pos = datapos
	for i in range(5):
		assert_equal(engine_ok, engine_reload(c"wx_addon", source).status)
		asserts(c"a reload keeps the data position", pos == datapos)
		asserts(c"a reload zeroes the addon's globals", addon_test_global(c"wx_value") == 0)
		assert_equal(i + 1, addon_test_call(c"wx_change", i + 1))
	int ok = 1
	for i in range(2):
		engine_call1(engine_symbol(c"wx_write_code"), 0, &ok)
		asserts(c"a write into code faults", ok == 0)
		assert_contains(engine_fault_text, c"function wx_write_code")
		assert_equal(42, addon_test_call(c"wx_change", 42))
		ok = 1
		engine_call1(engine_symbol(c"wx_unaligned"), 0, &ok)
		asserts(c"an unaligned atomic load faults", ok == 0)
		assert_contains(engine_fault_text, c"SIGBUS in addon 'wx_addon' function wx_unaligned")
		assert_equal(43, addon_test_call(c"wx_change", 43))

# Native run leg; the generated Darwin twin stays compile-only on Linux.
# wbuild: target=addon_host_darwin_test tag=tests_darwin dep=addon_host_test_darwin
# wbuild: step="bin/addon_host_test_darwin" expect_stdout="All tests passed"
# wbuild: step="env W_ADDON_CHECKED=1 bin/addon_host_test_darwin --filter provenance,bind_and_load" expect_stdout="All tests passed"
# wbuild: step="bin/wv2 arm64_darwin examples/scripting/addon_host.w -o bin/addon_host_example_darwin"
# wbuild: step="bin/addon_host_example_darwin examples/scripting/addon_v1.w examples/scripting/addon_v2.w examples/scripting/addon_bad.w" expect_stdout="addon host OK" expect_stdout="function on_recurse"
