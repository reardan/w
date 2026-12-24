# 'module private' (docs/projects/namespaces.md, "Module privacy"): two
# imported files that keep their helpers to themselves, so 'helper',
# 'scale' and 'cell' are declared three times without a collision, and
# the exported names are used here unqualified and through an import
# alias. This file is 'module private' itself: a root file opts in the
# same way, and its test_* functions are still run. Both front ends. The rejections are the
# module_private_*_error_fixture.w files.
# wbuild: x64
# wbuild: step="bin/wv2 x86 --strict --streaming tests/module_private_test.w -o bin/module_private_streaming_test"
# wbuild: step="bin/module_private_streaming_test"
# wbuild: step="bin/wv2 x86 --strict --ast-required tests/module_private_test.w -o bin/module_private_ast_required_test"
# wbuild: step="bin/module_private_ast_required_test"
# wbuild: step="bin/wv2 x64 --strict --streaming tests/module_private_test.w -o bin/module_private_streaming_64_test"
# wbuild: step="bin/module_private_streaming_64_test"
# wbuild: step="bin/wv2 symbols --json tests/module_private_test.w" expect_stdout="\"name\": \"tests.module_private_shapes.helper\"" expect_stdout="\"private_to\": \"tests.module_private_shapes\"" expect_stdout="\"private_to\": \"tests.module_private_other\"" expect_stdout="\"name\": \"rect_area\", \"kind\": \"function\""
# wbuild: step="bin/wv2 check --json tests/module_private_test.w" reject_stdout="severity"
import lib.testing
import tests.module_private_shapes
import tests.module_private_other
import tests.module_private_shapes as shapes
module private


# This file's own helper, scale and cell
int scale = 1

struct cell:
	char tag

int helper(int x):
	return 0 - x * scale


void test_exported_functions():
	assert_equal(10 + 5, shapes_total(5))
	assert_equal(105 + 1, other_total(5))
	assert_equal(1 + 9, shapes_mood())


void test_private_names_do_not_collide():
	assert_equal(-5, helper(5))
	assert_equal(1, sizeof(cell))
	assert_equal(1, scale)


void test_exported_struct_and_method():
	rect r
	r.w = 3
	r.h = 4
	assert_equal(24, rect_area(&r))
	assert_equal(24, r.area())
	assert_equal(2 * __word_size__, sizeof(rect))


void test_exported_enum_constant_alias_union():
	shade s = dark
	assert_equal(1, s)
	assert_equal(9, shapes_limit)
	shapes_id id = 7
	assert_equal(7, id)
	shapes_word w
	w.i = 65
	assert_equal(65, w.c)


void test_exported_global():
	shapes_counter = 0
	shapes_bump()
	shapes_bump()
	assert_equal(4, shapes_counter)


void test_exported_generic():
	assert_equal(7, shapes_pick[int](7, 8))
	assert_equal(7, shapes_pick(7, 8))


void test_import_alias():
	# An alias reaches the exported names of the module
	assert_equal(15, shapes.shapes_total(5))
	shapes.rect r
	r.w = 1
	r.h = 2
	assert_equal(4, shapes.rect_area(&r))
