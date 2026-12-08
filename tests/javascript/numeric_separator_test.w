# wbuild: name=javascript_numeric_separator_test
# wbuild: target=javascript_numeric_separator_test tag=tests dep=javascript_parser
# wbuild: step="bin/wv2 x64 tests/javascript/numeric_separator_test.w -o bin/javascript_numeric_separator_test"
# wbuild: step="bin/javascript_numeric_separator_test" expect_stdout="javascript_numeric_separator_test: OK"
# wbuild: step="bin/javascript_numeric_separator_test memory" expect_stdout="javascript_numeric_separator_test: OK"
import lib.assert
import lib.args
import lib.str
import libs.extras.javascript.runtime
import libs.extras.javascript.parser
import libs.extras.javascript.lower
import libs.extras.javascript.printer


void js_sep_number(js_runtime* rt, char* source, float64 expected):
	js_completion* result = js_runtime_eval(rt, source, strlen(source), 10000)
	assert_equal(0, result.status)
	assert_equal(3, result.value.kind)
	assert1(result.value.number == expected)


void js_sep_truthy(js_runtime* rt, char* source):
	js_completion* result = js_runtime_eval(rt, source, strlen(source), 10000)
	assert_equal(0, result.status)
	assert1(js_runtime_truth(result.value))


# A rejected separator placement is a SyntaxError, not a parseable program.
void js_sep_reject(char* source):
	pg_parse_result* parsed = js_parse_script(source, c"reject.js")
	assert_equal(0, parsed.success)
	pg_parse_result_free(parsed)


void js_sep_roundtrip(char* source):
	pg_parse_result* parsed = js_parse_script(source, c"sep.js")
	assert1(parsed.success)
	js_node* tree = js_lower(parsed)
	assert1(tree != 0)
	char* printed = js_print(tree, parsed.diagnostics)
	assert1(printed != 0)
	pg_parse_result* reparsed = js_parse_script(printed, c"sep_printed.js")
	assert1(reparsed.success)
	js_node* other = js_lower(reparsed)
	assert1(other != 0)
	assert1(js_node_equal(tree, other))
	js_node_free(tree)
	js_node_free(other)
	free(printed)
	pg_parse_result_free(parsed)
	pg_parse_result_free(reparsed)


void js_test_numeric_separator_values():
	js_runtime* rt = js_runtime_new()
	# Separators are ignored when the literal value is computed.
	js_sep_number(rt, c"1_000;", 1000.0)
	js_sep_number(rt, c"1_000.000_1;", 1000.0001)
	js_sep_number(rt, c"0xDE_AD_BE_EF;", 3735928559.0)
	js_sep_number(rt, c"0b1010_0001;", 161.0)
	js_sep_number(rt, c"0o7_7;", 63.0)
	js_sep_number(rt, c"1_0e1_0;", 100000000000.0)
	# BigInt literals carry separators and ignore them too.
	js_sep_truthy(rt, c"1_000n === 1000n;")
	js_sep_truthy(rt, c"0xDE_AD_BE_EFn === 3735928559n;")
	js_runtime_free(rt)


void js_test_numeric_separator_syntax():
	js_sep_reject(c"1_;")
	js_sep_reject(c"1__0;")
	js_sep_reject(c"1_.0;")
	js_sep_reject(c"1._0;")
	js_sep_reject(c"0_1;")
	js_sep_reject(c"0x_1;")
	js_sep_reject(c"1_000_n;")
	js_sep_roundtrip(c"1_000 + 0xDE_AD_BE_EF + 0b1010_0001 + 0o7_7 + 1_000.000_1;")
	js_sep_roundtrip(c"1_000n;")


int main(int argc, int argv):
	args_init(argc, argv)
	if (argc > 1): malloc_force_debug_mode()
	js_test_numeric_separator_values()
	js_test_numeric_separator_syntax()
	if (argc > 1): assert_equal(0, debug_alloc_report_leaks())
	println(c"javascript_numeric_separator_test: OK")
	return 0
