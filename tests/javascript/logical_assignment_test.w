# wbuild: name=javascript_logical_assignment_test
# wbuild: target=javascript_logical_assignment_test tag=tests dep=javascript_parser
# wbuild: step="bin/wv2 x64 tests/javascript/logical_assignment_test.w -o bin/javascript_logical_assignment_test"
# wbuild: step="bin/javascript_logical_assignment_test" expect_stdout="javascript_logical_assignment_test: OK"
# wbuild: step="bin/javascript_logical_assignment_test memory" expect_stdout="javascript_logical_assignment_test: OK"
import lib.assert
import lib.args
import lib.str
import libs.extras.javascript.runtime
import libs.extras.javascript.parser
import libs.extras.javascript.lower
import libs.extras.javascript.printer


# A fresh runtime per case keeps top-level `let` bindings from colliding.
void js_logic_number(char* source, float64 expected):
	js_runtime* rt = js_runtime_new()
	js_completion* result = js_runtime_eval(rt, source, strlen(source), 10000)
	assert_equal(0, result.status)
	assert_equal(3, result.value.kind)
	assert1(result.value.number == expected)
	js_runtime_free(rt)


# The printer accepts &&= ||= ??= and a program using them round-trips.
void js_logic_roundtrip(char* source):
	pg_parse_result* parsed = js_parse_script(source, c"logic.js")
	assert1(parsed.success)
	js_node* tree = js_lower(parsed)
	assert1(tree != 0)
	char* printed = js_print(tree, parsed.diagnostics)
	assert1(printed != 0)
	pg_parse_result* reparsed = js_parse_script(printed, c"logic_printed.js")
	assert1(reparsed.success)
	js_node* other = js_lower(reparsed)
	assert1(other != 0)
	assert1(js_node_equal(tree, other))
	js_node_free(tree)
	js_node_free(other)
	free(printed)
	pg_parse_result_free(parsed)
	pg_parse_result_free(reparsed)


void js_test_logical_assignment_eval():
	# &&= assigns only when the current value is truthy.
	js_logic_number(c"let a = 1; a &&= 2; a;", 2.0)
	js_logic_number(c"let a = 0; a &&= 2; a;", 0.0)
	# ||= assigns only when the current value is falsy.
	js_logic_number(c"let a = 0; a ||= 5; a;", 5.0)
	js_logic_number(c"let a = 7; a ||= 5; a;", 7.0)
	# ??= assigns only when the current value is null or undefined.
	js_logic_number(c"let a = null; a ??= 9; a;", 9.0)
	js_logic_number(c"let a; a ??= 9; a;", 9.0)
	js_logic_number(c"let a = 3; a ??= 9; a;", 3.0)
	js_logic_number(c"let a = 0; a ??= 9; a;", 0.0)
	# The right operand is not evaluated when the operator short-circuits.
	js_logic_number(c"let calls = 0; function f() { calls++; return 1; } let a = 0; a &&= f(); calls;", 0.0)
	js_logic_number(c"let calls = 0; function f() { calls++; return 1; } let a = 1; a &&= f(); calls;", 1.0)
	js_logic_number(c"let calls = 0; function f() { calls++; return 1; } let a = 2; a ||= f(); calls;", 0.0)
	js_logic_number(c"let calls = 0; function f() { calls++; return 1; } let a = null; a ??= f(); calls;", 1.0)
	# Member targets: the base is evaluated and, on short-circuit, not written.
	js_logic_number(c"const o = {x: 0}; o.x ||= 5; o.x;", 5.0)
	js_logic_number(c"const o = {x: 8}; o.x ||= 5; o.x;", 8.0)
	js_logic_number(c"let hits = 0; const o = {x: 3}; function base() { hits++; return o; } base().x &&= 4; hits * 10 + o.x;", 14.0)
	# The whole assignment expression yields the stored or short-circuited value.
	js_logic_number(c"let a = 1; (a &&= 6);", 6.0)
	js_logic_number(c"let a = 0; (a &&= 6);", 0.0)


void js_test_logical_assignment_print():
	js_logic_roundtrip(c"let a = 1; a &&= 2; a ||= 3; a ??= 4;")
	js_logic_roundtrip(c"const o = {}; o.x ??= 1; o[y] ||= 2;")


int main(int argc, int argv):
	args_init(argc, argv)
	if (argc > 1): malloc_force_debug_mode()
	js_test_logical_assignment_eval()
	js_test_logical_assignment_print()
	if (argc > 1): assert_equal(0, debug_alloc_report_leaks())
	println(c"javascript_logical_assignment_test: OK")
	return 0
