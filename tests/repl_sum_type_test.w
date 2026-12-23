# wbuild: x64
/*
Sum types at the REPL (docs/projects/sum_types.md): a sum type declared
in one entry is constructed and matched in later ones, a redefinition
replaces its variants and layout in place (the payload and variant
records are reset like a struct's), and a failed redefinition entry
rolls the earlier layout back.
*/
import lib.testing
import repl.core


int sum_repl_ready


void sum_repl_session():
	if (sum_repl_ready): return;
	repl_init()
	sum_repl_ready = 1


# Once, in the runner (docs/testing.md, "Setup and teardown for a whole
# file"): under isolation every test's process starts from this state
# instead of building it again.
void testing_file_setup():
	sum_repl_session()


int sum_repl_eval(char* text):
	repl_result r = repl_eval(text)
	assert_equal(1, r.status)
	return r.value


void sum_repl_rejected(char* text):
	repl_result r = repl_eval(text)
	assert_equal(0, r.status)


void test_declare_construct_match():
	sum_repl_session()
	sum_repl_eval(c"enum rs_shape:\n\trs_circle(int r)\n\trs_rect(int w, int h)\n\trs_empty\n")
	sum_repl_eval(c"int rs_area(rs_shape s):\n\tmatch s:\n\t\tcase rs_circle(r): return 3 * r * r\n\t\tcase rs_rect(w, h): return w * h\n\t\tcase rs_empty: return 0\n")
	assert_equal(12, sum_repl_eval(c"rs_area(rs_shape.rs_rect(3, 4))"))
	assert_equal(12, sum_repl_eval(c"rs_area(rs_circle(2))"))
	assert_equal(3 * __word_size__, sum_repl_eval(c"sizeof(rs_shape)"))


void test_redefinition_replaces_variants():
	sum_repl_session()
	sum_repl_eval(c"enum rs_token:\n\trs_number(int v)\n\trs_end\n")
	assert_equal(2 * __word_size__, sum_repl_eval(c"sizeof(rs_token)"))
	sum_repl_eval(c"enum rs_token:\n\trs_pair(int a, int b)\n\trs_number(int v)\n\trs_end\n")
	assert_equal(3 * __word_size__, sum_repl_eval(c"sizeof(rs_token)"))
	assert_equal(1, sum_repl_eval(c"rs_token.rs_number(5).tag"))
	assert_equal(9, sum_repl_eval(c"rs_token t = rs_token.rs_pair(4, 5)\nint got = 0\nmatch t:\n\tcase rs_pair(a, b): got = a + b\n\tdefault: got = -1\ngot"))


void test_failed_redefinition_rolls_back():
	sum_repl_session()
	sum_repl_eval(c"enum rs_cell:\n\trs_full(int v)\n\trs_blank\n")
	sum_repl_rejected(c"enum rs_cell:\n\trs_full(int a, int b, int c)\n\trs_blank\n\nint rs_bad = rs_missing_name\n")
	assert_equal(2 * __word_size__, sum_repl_eval(c"sizeof(rs_cell)"))
	assert_equal(7, sum_repl_eval(c"rs_cell c = rs_cell.rs_full(7)\nint v = 0\nmatch c:\n\tcase rs_full(x): v = x\n\tcase rs_blank: v = -1\nv"))
