# wbuild: binary=wllvm_test tag=tests dep=wllvm data=tests/wllvm_scalar_fixture.w data=tests/wllvm_memory_fixture.w data=tests/wllvm_float_fixture.w data=tests/wllvm_registry_fixture.w data=tests/wllvm_runtime_fixture.w data=tests/wllvm_math_fixture.w data=tests/wllvm_half_fixture.w data=tests/wllvm_asm_fixture.w data=tests/tile_ptx.w data=tests/crash_deep_chain_fixture.w data=tests/crash_div_zero_fixture.w data=tests/wllvm_generic_fixture.w data=tests/wllvm_extern_fixture.w data=tests/wllvm_container_fixture.w data=tests/wllvm_slice_fixture.w data=tests/wllvm_generator_fixture.w data=tests/wllvm_forms_fixture.w data=tests/wllvm_codec_fixture.w data=tests/wllvm_operator_fixture.w data=tests/debug_fixture.w data=tests/wllvm_control_fixture.w
# wbuild: step="bin/wllvm_test"
# LLVM is deliberately optional: structural/rejection checks always run,
# and the fixtures are executed through W and through wllvm's clang build
# at O0/O2 when clang is available on PATH. No shell or external tool is
# needed to emit the IR itself.
import lib.testing
import lib.process
import lib.file
import lib.utf8
import lib.stat
import lib.path
import lib.str


int wllvm_test_serial


char* wllvm_test_path(char* suffix):
	wllvm_test_serial = wllvm_test_serial + 1
	return cstr(f"bin/wllvm_test_{getpid()}_{wllvm_test_serial}{suffix}")


process_result* wllvm_test_run(list[char*] args):
	char** vector = strv_new(args.length)
	for i in range(args.length): strv_set(vector, i, args[i])
	process_result* result = process_run(args[0], vector, 0, 0, 60000)
	free(cast(void*, vector))
	assert1(result != 0)
	return result


void wllvm_test_success(process_result* result):
	if result.status:
		print2(result.stdout_text)
		print2(result.stderr_text)
	assert_equal(0, result.status)
	process_result_free(result)


void wllvm_test_emit(char* source, char* output):
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", source, c"-o", output}))


void test_wllvm_deterministic_ir():
	char* first = wllvm_test_path(c".ll")
	char* second = wllvm_test_path(c".ll")
	wllvm_test_emit(c"tests/wllvm_scalar_fixture.w", first)
	wllvm_test_emit(c"tests/wllvm_scalar_fixture.w", second)
	char* a = file_read_text(first)
	char* b = file_read_text(second)
	assert1(a != 0 && b != 0)
	assert_strings_equal(a, b)
	assert_contains(a, c"define void @__wllvm_start(")
	assert_contains(a, c"module asm \"_start:\"")
	assert_contains(a, c"sdiv i64")
	assert_contains(a, c"srem i64")
	assert_contains(a, c"icmp slt i64")
	assert_contains(a, c"br i1")
	unlink(first)
	unlink(second)
	free(a)
	free(b)
	# Memory, globals and the library runtime it prints through.
	wllvm_test_emit(c"tests/wllvm_memory_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"internal global")
	assert_contains(a, c"getelementptr i8, ptr")
	assert_contains(a, c"call void @llvm.memcpy.p0.p0.i64(")
	assert_contains(a, c"asm sideeffect \"syscall\"")
	assert_contains(a, c"private unnamed_addr constant [11 x i8] c\"globals ok\\00\"")
	assert_contains(a, c"call i32 @llvm.fshl.i32(")
	unlink(first)
	free(a)
	# Generic instances are ordinary functions under their mangled names;
	# checked owners lower to plain pointers plus their implicit drops.
	wllvm_test_emit(c"tests/wllvm_generic_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"icmp ne i64")
	unlink(first)
	free(a)
	# Imports keep the C ABI and name the libraries to link dynamically;
	# an alias shares its import's one declaration.
	wllvm_test_emit(c"tests/wllvm_extern_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"; C imports; link with: clang -nostartfiles -l:libc.so.6 -l:libm.so.6")
	assert_contains(a, c"declare i64 @\"printf\"(ptr, ...)")
	assert_contains(a, c"call i64 (ptr, i64, ptr, ...) @\"snprintf\"(ptr ")
	assert_contains(a, c"declare i32 @\"abs\"(i32)")
	assert_contains(a, c"declare double @\"sqrt\"(double)")
	assert_contains(a, c"declare float @\"sqrtf\"(float)")
	assert_contains(a, c"fpext float ")
	assert_contains(a, c"@\"stdout\" = external global [8 x i8]")
	assert_contains(a, c"define internal i64 @wllvm.cthunk.")
	int puts = index_of(a, c"declare i64 @\"puts\"(ptr)")
	assert1(puts >= 0)
	assert_equal(-1, index_of(a + puts + 1, c"declare i64 @\"puts\""))
	unlink(first)
	# Containers lower to calls into the auto-imported runtime.
	wllvm_test_emit(c"tests/wllvm_container_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"phi i64")
	unlink(first)
	free(a)
	# Floats ride in the word as bit patterns; f-strings call the runtime.
	wllvm_test_emit(c"tests/wllvm_float_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"bitcast i64 ")
	assert_contains(a, c"fdiv double")
	assert_contains(a, c"fcmp ueq double")
	assert_contains(a, c"sitofp i64 ")
	assert_contains(a, c"fpext float ")
	assert_contains(a, c"call i64 @llvm.fptosi.sat.i64.f64(")
	assert_contains(a, c"c\"specs [\\00\"")
	unlink(first)
	free(a)
	# Runtime stubs in module asm; W symbol names; DWARF 2 line tables.
	wllvm_test_emit(c"tests/wllvm_runtime_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"declare i64 @__wllvm_repl_setjmp(i64) returns_twice")
	assert_contains(a, c"module asm \"__wllvm_thread_create:\"")
	assert_contains(a, c"define internal i64 @\"main\"(")
	assert_contains(a, c"!{i32 7, !\"Dwarf Version\", i32 2}")
	assert_contains(a, c"\"frame-pointer\"=\"all\"")
	assert_contains(a, c"load volatile i64")
	assert_contains(a, c"vcvtps2ph")
	unlink(first)
	free(a)
	# Indirect calls pass their words in registers and, in native order, on
	# the stack, with rbx clobbered (natively generated code uses it).
	wllvm_test_emit(c"tests/wllvm_calls_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"asm sideeffect alignstack \"pushq %rdi; pushq %rsi; callq *$3; addq $$16, %rsp\"")
	assert_contains(a, c"~{rbx}")
	unlink(first)
	free(a)
	# Generators: module-assembly gen_switch and realigning entry thunks.
	wllvm_test_emit(c"tests/wllvm_generator_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"module asm \"__wllvm_gen_switch:\"")
	assert_contains(a, c"call ptr @llvm.addressofreturnaddress.p0()")
	assert_contains(a, c"\"stackrealign\"")
	unlink(first)
	free(a)
	# raw_asm bytes become inline .byte directives.
	wllvm_test_emit(c"tests/wllvm_forms_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"call void asm sideeffect \".byte 144,144\"")
	unlink(first)
	free(a)
	# Codec descriptors are private i64 array constants.
	wllvm_test_emit(c"tests/wllvm_codec_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c" = private unnamed_addr constant [37 x i64] [i64 7, i64 57, ")
	assert_contains(a, c"call i64 @\"pb_from_data\"(")
	unlink(first)
	free(a)
	# The debugger statement's int3 is llvm.debugtrap.
	wllvm_test_emit(c"tests/debug_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"call void @llvm.debugtrap()")
	unlink(first)
	free(a)
	# Records by value: hidden result buffers, parameter copies, headers.
	wllvm_test_emit(c"tests/wllvm_control_fixture.w", first)
	a = file_read_text(first)
	assert1(a != 0)
	assert_contains(a, c"(i64 %ret")
	assert_contains(a, c"ret i64 %ret")
	assert_contains(a, c" = alloca [48 x i8], align 8")
	unlink(first)
	free(a)
	free(first)
	free(second)


# A rejected program must not replace a previously usable output file.
# These are valid production W programs; rejection belongs to the bounded
# LLVM subset, and must identify the source instead of silently dropping
# declarations or generating native instructions in the IR.
void wllvm_test_reject(char* source):
	char* input = wllvm_test_path(c".w")
	char* output = wllvm_test_path(c".ll")
	assert1(file_write_text(input, source))
	assert1(file_write_text(output, c"preserve existing output\n"))
	process_result* result = wllvm_test_run(list[char*]{c"bin/wllvm", input, c"-o", output})
	if result.status == 0:
		println2(source)
	assert1(result.status != 0)
	assert_contains(result.stderr_text, input)
	char* text = file_read_text(output)
	assert_strings_equal(c"preserve existing output\n", text)
	free(text)
	process_result_free(result)
	unlink(input)
	unlink(output)
	free(input)
	free(output)


void test_wllvm_rejects_unsupported_programs():
	# the native backend leaves the element headers of this array zeroed
	wllvm_test_reject(c"struct holder:\n\tint[2] items\nint main():\n\tholder[2] all\n\treturn 0\n")
	# natively an array field of a call's result has no defined value
	wllvm_test_reject(c"struct holder:\n\tint[2] items\nholder make():\n\tholder h\n\treturn h\nint main():\n\treturn make().items[1]\n")
	wllvm_test_reject(c"int main():\n\traw_asm(c\"\\u00e9\")\n\treturn 0\n")
	wllvm_test_reject(c"int main():\n\treturn missing_name\n")
	# a called prototype without a body fails as the native link does
	wllvm_test_reject(c"int missing(int x);\nint main():\n\treturn missing(1)\n")
	wllvm_test_reject(c"int main():\n\treturn 0\n\traw_asm(c\"\\u00e9\")\n")
	wllvm_test_reject(c"int main():\n\tint[2] values\n\tint[2] other\n\treturn get_context(0)\n")
	wllvm_test_reject(c"int helper():\n\treturn 1\n")


void test_wllvm_cli_errors():
	process_result* result = wllvm_test_run(list[char*]{c"bin/wllvm", c"--help"})
	assert_equal(0, result.status)
	assert_contains(result.stdout_text, c"wllvm")
	process_result_free(result)
	result = wllvm_test_run(list[char*]{c"bin/wllvm"})
	assert1(result.status != 0)
	process_result_free(result)
	result = wllvm_test_run(list[char*]{c"bin/wllvm", c"tests/wllvm_scalar_fixture.w"})
	assert1(result.status != 0)
	process_result_free(result)
	result = wllvm_test_run(list[char*]{c"bin/wllvm", c"--unknown"})
	assert1(result.status != 0)
	process_result_free(result)
	result = wllvm_test_run(list[char*]{c"bin/wllvm", c"tests/wllvm_scalar_fixture.w", c"-o", c"bin/wllvm_unused.ll", c"--cc"})
	assert1(result.status != 0)
	process_result_free(result)
	result = wllvm_test_run(list[char*]{c"bin/wllvm", c"tests/wllvm_scalar_fixture.w", c"-o", c"bin/wllvm_unused", c"-O9"})
	assert1(result.status != 0)
	process_result_free(result)
	# A compiler that does not exist fails the build after emission.
	char* output = wllvm_test_path(c"")
	result = wllvm_test_run(list[char*]{c"bin/wllvm", c"tests/wllvm_scalar_fixture.w", c"-o", output, c"--cc", c"bin/wllvm_no_such_clang"})
	assert1(result.status != 0)
	assert_contains(result.stderr_text, c"clang not found")
	assert1(path_exists(output) == 0)
	process_result_free(result)
	free(output)


void test_wllvm_cli_file_errors():
	char* input = wllvm_test_path(c".w")
	char* output = wllvm_test_path(c".ll")
	char* source = c"int main():\n\treturn 0\n"
	assert1(file_write_text(input, source))
	list[list[char*]] invalid = list[list[char*]]{
		list[char*]{c"bin/wllvm", input, c"-o"},
		list[char*]{c"bin/wllvm", input, c"-o", output, c"-o", output},
		list[char*]{c"bin/wllvm", input, input, c"-o", output},
		list[char*]{c"bin/wllvm", output, c"-o", c"bin/wllvm_missing_input.ll"},
		list[char*]{c"bin/wllvm", input, c"-o", c"bin"},
		list[char*]{c"bin/wllvm", input, c"-o", input},
		list[char*]{c"bin/wllvm", input, c"-o", strjoin(c"./", input)},
	}
	for args in invalid:
		process_result* result = wllvm_test_run(args)
		assert1(result.status != 0)
		process_result_free(result)
	char* preserved = file_read_text(input)
	assert_strings_equal(source, preserved)
	free(preserved)
	# Both aliases point to the same input inode. The symlink target is
	# relative to bin/, while ln receives ordinary cwd-relative paths.
	char* target = strjoin(c"../", input)
	assert_equal(0, file_symlink(target, output))
	process_result* result = wllvm_test_run(list[char*]{c"bin/wllvm", input, c"-o", output})
	assert1(result.status != 0)
	process_result_free(result)
	preserved = file_read_text(input)
	assert_strings_equal(source, preserved)
	free(preserved)
	unlink(output)
	char* ln = process_which(c"ln")
	assert1(ln != 0)
	wllvm_test_success(wllvm_test_run(list[char*]{ln, input, output}))
	result = wllvm_test_run(list[char*]{c"bin/wllvm", input, c"-o", output})
	assert1(result.status != 0)
	process_result_free(result)
	preserved = file_read_text(input)
	assert_strings_equal(source, preserved)
	free(preserved)
	unlink(output)
	unlink(input)
	free(ln)
	free(target)
	free(input)
	free(output)


# The production x64 backend and wllvm's clang build must agree on the
# exit status and both output streams.
void wllvm_test_differential(char* clang, char* fixture, int expected):
	char* native = wllvm_test_path(c".native")
	char* reference = wllvm_test_path(c".reference")
	# bin/wllvm has no --overflow option and wraps: the reference is built
	# in the same mode whatever W_FLAGS says (docs/projects/overflow_trap.md)
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wv2", c"x64", c"--overflow=wrap", fixture, c"-o", reference}))
	process_result* baseline = wllvm_test_run(list[char*]{reference})
	assert_equal(expected, baseline.status)
	list[char*] options = list[char*]{c"-O0", c"-O2"}
	for optimization in options:
		wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", optimization, c"--cc", clang, fixture, c"-o", native}))
		process_result* result = wllvm_test_run(list[char*]{native})
		assert_equal(baseline.status, result.status)
		# lib/testing.w output names each test's address, which differs.
		if (ends_with(fixture, c"_test.w") == 0):
			assert_strings_equal(baseline.stdout_text, result.stdout_text)
			assert_strings_equal(baseline.stderr_text, result.stderr_text)
		process_result_free(result)
	options.free()
	process_result_free(baseline)
	unlink(native)
	unlink(reference)
	free(native)
	free(reference)


void test_wllvm_native_differential():
	char* clang = process_which(c"clang")
	if clang == 0:
		println(c"wllvm: clang unavailable; optional native comparison skipped")
		return
	wllvm_test_differential(clang, c"tests/wllvm_scalar_fixture.w", 73)
	wllvm_test_differential(clang, c"tests/wllvm_memory_fixture.w", 12)
	wllvm_test_differential(clang, c"tests/wllvm_generic_fixture.w", 185)
	wllvm_test_differential(clang, c"tests/wllvm_extern_fixture.w", 54)
	wllvm_test_differential(clang, c"tests/wllvm_container_fixture.w", 14)
	wllvm_test_differential(clang, c"tests/wllvm_float_fixture.w", 34)
	wllvm_test_differential(clang, c"tests/wllvm_registry_fixture.w", 117)
	wllvm_test_differential(clang, c"tests/wllvm_runtime_fixture.w", 21)
	wllvm_test_differential(clang, c"tests/wllvm_math_fixture.w", 0)
	wllvm_test_differential(clang, c"tests/wllvm_half_fixture.w", 50)
	wllvm_test_differential(clang, c"tests/wllvm_asm_fixture.w", 18)
	# tile programs: the launch ABI and the embedded PTX module
	wllvm_test_differential(clang, c"tests/tile_ptx.w", 0)
	wllvm_test_differential(clang, c"tests/wllvm_slice_fixture.w", 9)
	wllvm_test_differential(clang, c"tests/wllvm_generator_fixture.w", 69)
	wllvm_test_differential(clang, c"tests/wllvm_forms_fixture.w", 11)
	wllvm_test_differential(clang, c"tests/wllvm_codec_fixture.w", 10)
	wllvm_test_differential(clang, c"tests/wllvm_operator_fixture.w", 7)
	wllvm_test_differential(clang, c"tests/wllvm_control_fixture.w", 23)
	wllvm_test_differential(clang, c"tests/wllvm_propagate_fixture.w", 44)
	wllvm_test_differential(clang, c"tests/wllvm_calls_fixture.w", 78)
	# Callee after its arguments, var casts and conditionals, array decay in
	# switch cases and conditional arms, narrow-float list slots, and calls
	# into lib/dlcall.w's native-ABI trampolines.
	list[char*] corpus = list[char*]{c"tests/ast_callback_expression_fixture.w", c"tests/ast_var_expression_fixture.w", c"tests/array_decay_test.w", c"tests/bfloat16_test.w", c"tests/dlcall_test.w"}
	for fixture in corpus: wllvm_test_differential(clang, fixture, 0)
	corpus.free()
	# Checked slices, borrowed records and records holding owners by value,
	# under the guard-page allocator's leak count (0 = no leak, no fault).
	list[char*] safe_fixtures = list[char*]{c"tests/safe_slice_runtime_fixture.w", c"tests/safe_aggregate_runtime_fixture.w", c"tests/safe_owned_field_runtime_fixture.w", c"tests/safe_mutable_slice_runtime_fixture.w", c"tests/safe_extension_runtime_fixture.w"}
	for fixture in safe_fixtures: wllvm_test_differential(clang, fixture, 0)
	safe_fixtures.free()
	free(clang)


# The lib/crash.w reporter in a wllvm build: the same frames and lines as
# the native crash_trace_x64_test expects, from an exact frame-pointer
# walk (no heuristic note), and SIGFPE for a division by zero.
void wllvm_test_crash(char* clang, char* fixture, int signal, list[char*] expected):
	char* native = wllvm_test_path(c".native")
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"-O2", c"--cc", clang, fixture, c"-o", native}))
	process_result* result = wllvm_test_run(list[char*]{native})
	assert_equal(128 + signal, result.status)
	for text in expected: assert_contains(result.stderr_text, text)
	assert1(contains(result.stderr_text, c"heuristic") == 0)
	process_result_free(result)
	unlink(native)
	free(native)


void test_wllvm_crash_traces():
	char* clang = process_which(c"clang")
	if clang == 0: return
	list[char*] chain = list[char*]{c"fatal signal: SIGSEGV", c"build-id: ", c"stack trace (most recent call first):\n  at crash_level6 (", c"crash_deep_chain_fixture.w:29)\n  at crash_level5 (", c"crash_deep_chain_fixture.w:33)\n  at crash_level4 (", c"crash_deep_chain_fixture.w:37)\n  at crash_level3 (", c"crash_deep_chain_fixture.w:41)\n  at crash_level2 (", c"crash_deep_chain_fixture.w:45)\n  at crash_level1 (", c"crash_deep_chain_fixture.w:49)\n  at main (", c"crash_deep_chain_fixture.w:55)\nterminating with the default action for signal 11"}
	wllvm_test_crash(clang, c"tests/crash_deep_chain_fixture.w", 11, chain)
	chain.free()
	list[char*] divide = list[char*]{c"fatal signal: SIGFPE (arithmetic exception)", c"at crash_divide (", c"crash_div_zero_fixture.w:13)\n  at main (", c"terminating with the default action for signal 8"}
	wllvm_test_crash(clang, c"tests/crash_div_zero_fixture.w", 8, divide)
	divide.free()
	free(clang)


# IR text builds by hand with the documented freestanding flags.
void test_wllvm_ir_builds_with_clang():
	char* clang = process_which(c"clang")
	if clang == 0: return
	char* ir = wllvm_test_path(c".ll")
	char* native = wllvm_test_path(c".native")
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"--emit-llvm", c"tests/wllvm_scalar_fixture.w", c"-o", ir}))
	wllvm_test_success(wllvm_test_run(list[char*]{clang, c"-O2", c"-static", c"-nostdlib", ir, c"-o", native}))
	process_result* result = wllvm_test_run(list[char*]{native})
	assert_equal(73, result.status)
	process_result_free(result)
	unlink(ir)
	unlink(native)
	free(ir)
	free(native)
	free(clang)


void test_wllvm_native_division_traps():
	char* clang = process_which(c"clang")
	if clang == 0: return
	list[char*] sources = list[char*]{
		c"int quotient(int a, int b):\n\treturn a / b\nint main():\n\treturn quotient(17, 0)\n",
		c"int remainder(int a, int b):\n\treturn a % b\nint main():\n\tint n = 1\n\tn = n << 63\n\treturn remainder(n, -1)\n",
		c"int main():\n\tint[2] values\n\tint i = 2\n\treturn values[i]\n",
	}
	for source in sources:
		char* input = wllvm_test_path(c".w")
		char* native = wllvm_test_path(c".native")
		assert1(file_write_text(input, source))
		wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"-O2", c"--cc", clang, input, c"-o", native}))
		process_result* result = wllvm_test_run(list[char*]{native})
		assert1(result.status != 0)
		process_result_free(result)
		unlink(input)
		unlink(native)
		free(input)
		free(native)
	free(clang)


# A library function outside the subset becomes a trap with a note; the
# rest of the program still builds and runs.
void test_wllvm_library_trap_stub():
	char* clang = process_which(c"clang")
	if clang == 0: return
	char* input = wllvm_test_path(c".w")
	char* native = wllvm_test_path(c".native")
	assert1(file_write_text(input, c"import lib.lib\nimport lib.context_x86_64\nint main(int argc, int argv):\n\tif (argc > 1): print_registers()\n\treturn 5\n"))
	process_result* built = wllvm_test_run(list[char*]{c"bin/wllvm", c"--cc", clang, input, c"-o", native})
	assert_equal(0, built.status)
	assert_contains(built.stderr_text, c"wllvm: note: print_registers traps if called")
	process_result_free(built)
	process_result* result = wllvm_test_run(list[char*]{native})
	assert_equal(5, result.status)
	process_result_free(result)
	result = wllvm_test_run(list[char*]{native, c"trace"})
	assert1((result.status != 0) && (result.status != 5))
	process_result_free(result)
	unlink(input)
	unlink(native)
	free(input)
	free(native)
	free(clang)


# A c_lib missing at build time still links, and the program fails at load
# naming it (status 127), as the native image's DT_NEEDED entry does.
void test_wllvm_missing_library_fails_at_load():
	char* clang = process_which(c"clang")
	if clang == 0: return
	char* input = wllvm_test_path(c".w")
	char* native = wllvm_test_path(c".native")
	assert1(file_write_text(input, c"import lib.lib\nc_lib \"libc.so.6\"\nc_lib \"libwllvm_missing.so.1\"\nextern int wllvm_missing_call(int x)\nextern int wllvm_getuid() = \"getuid\"\nint main():\n\tif (wllvm_getuid() < 0): return wllvm_missing_call(1)\n\treturn 3\n"))
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"--cc", clang, input, c"-o", native}))
	process_result* result = wllvm_test_run(list[char*]{native})
	assert_equal(127, result.status)
	assert_contains(result.stderr_text, c"libwllvm_missing.so.1")
	process_result_free(result)
	char* stub = strjoin(native, c".wllvm.0.so")
	assert_equal(0, path_exists(stub))
	free(stub)
	unlink(input)
	unlink(native)
	free(input)
	free(native)
	free(clang)


# AArch64 Linux: the arch selector runs the front end for arm64 (its
# lib/__arch__/arm64 syscall numbers) and emits svc #0 syscalls. With
# clang, ld.lld and qemu-aarch64 the fixtures must match bin/wv2 arm64's
# build.
void test_wllvm_arm64_target():
	char* ir = wllvm_test_path(c".ll")
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"arm64", c"tests/wllvm_memory_fixture.w", c"-o", ir}))
	char* text = file_read_text(ir)
	assert1(text != 0)
	assert_contains(text, c"target triple = \"aarch64-unknown-linux-gnu\"")
	assert_contains(text, c"asm sideeffect \"svc #0\"")
	assert_contains(text, c"module asm \"  bl __wllvm_start\"")
	assert_equal(-1, index_of(text, c"\"syscall\""))
	free(text)
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"--target", c"arm64", c"tests/wllvm_scalar_fixture.w", c"-o", ir}))
	# float16 converts with fcvt, and C math lowers inline rather than
	# through an AArch64 libm.
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"arm64", c"tests/wllvm_half_fixture.w", c"-o", ir}))
	text = file_read_text(ir)
	assert_contains(text, c" to half")
	assert_equal(-1, index_of(text, c"vcvtps2ph"))
	free(text)
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"arm64", c"tests/wllvm_math_fixture.w", c"-o", ir}))
	text = file_read_text(ir)
	assert_contains(text, c"call double @llvm.sqrt.f64(")
	assert_equal(-1, index_of(text, c"declare double @\"sqrt\""))
	free(text)
	# Generators switch stacks with an AArch64 gen_switch called from inline
	# asm, and setjmp saves the callee-saved registers to a caller area.
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"arm64", c"tests/wllvm_generator_fixture.w", c"-o", ir}))
	text = file_read_text(ir)
	assert_contains(text, c"module asm \"__wllvm_gen_switch:\"")
	assert_contains(text, c"bl __wllvm_gen_switch")
	assert_contains(text, c"module asm \"  ldp x29, x30, [sp], #16\"")
	assert_equal(-1, index_of(text, c"pushq"))
	free(text)
	wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"arm64", c"tests/setjmp_test.w", c"-o", ir}))
	text = file_read_text(ir)
	assert_contains(text, c"declare i64 @__wllvm_repl_setjmp(i64, ptr) returns_twice")
	free(text)
	unlink(ir)
	free(ir)
	char* clang = process_which(c"clang")
	char* lld = process_which(c"ld.lld")
	char* qemu = process_which(c"qemu-aarch64-static")
	if (qemu == 0): qemu = process_which(c"qemu-aarch64")
	if ((clang == 0) || (lld == 0) || (qemu == 0)):
		println(c"wllvm: clang, ld.lld or qemu-aarch64 unavailable; arm64 run skipped")
		return
	# Generators (gen_switch), setjmp/longjmp and stack traces too; the
	# trace names main at its line (the file is the DWARF base name).
	list[char*] fixtures = list[char*]{c"tests/wllvm_scalar_fixture.w", c"tests/wllvm_memory_fixture.w", c"tests/wllvm_generic_fixture.w", c"tests/wllvm_float_fixture.w", c"tests/wllvm_half_fixture.w", c"tests/wllvm_container_fixture.w", c"tests/wllvm_slice_fixture.w", c"tests/wllvm_generator_fixture.w", c"tests/setjmp_test.w", c"tests/stack_trace_test.w"}
	for fixture in fixtures:
		char* native = wllvm_test_path(c".arm64")
		char* reference = wllvm_test_path(c".arm64ref")
		wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wv2", c"arm64", c"--overflow=wrap", fixture, c"-o", reference}))
		wllvm_test_success(wllvm_test_run(list[char*]{c"bin/wllvm", c"arm64", c"--cc", clang, fixture, c"-o", native}))
		process_result* baseline = wllvm_test_run(list[char*]{qemu, reference})
		process_result* result = wllvm_test_run(list[char*]{qemu, native})
		assert_equal(baseline.status, result.status)
		# lib/testing.w output names each test's address, which differs.
		if (ends_with(fixture, c"_test.w")): assert_contains(result.stdout_text, c"passed")
		else: assert_strings_equal(baseline.stdout_text, result.stdout_text)
		if (ends_with(fixture, c"stack_trace_test.w")):
			assert_contains(result.stderr_text, c"  at main (stack_trace_test.w:58)")
		process_result_free(baseline)
		process_result_free(result)
		unlink(native)
		unlink(reference)
		free(native)
		free(reference)
	fixtures.free()
