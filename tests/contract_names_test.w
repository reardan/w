# wbuild: x64
# wbuild: arch=arm64
# 'requires' and 'ensures' are contextual (docs/projects/contracts.md):
# a program that has a function, variable, parameter, type or field of
# either name keeps its meaning. A clause is only read where the word
# is free: 'guarded' below is defined before the function named
# 'requires', so its first line is a clause; after that definition the
# same line is a call. The streaming front end reads it the same way.
# wbuild: step="bin/wv2 x86 --streaming tests/contract_names_test.w -o bin/contract_names_test_streaming"
# wbuild: step="bin/contract_names_test_streaming" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 --contracts=off tests/contract_names_test.w -o bin/contract_names_test_off"
# wbuild: step="bin/contract_names_test_off --filter=contextual" expect_stdout="1 passed"
import lib.testing


int names_calls


# 'requires' is free here: a clause
int guarded(int x):
	requires x > 0
	ensures result > 1
	return x + 1


int requires(int x):
	names_calls = names_calls + 1
	return x + 1


# ... and here it is the function: a call as the body's first statement,
# with or without a blank before the parenthesis
int uses_requires_function(int x):
	requires(x)
	return requires(x) + 1


int uses_requires_spaced(int x):
	requires (x)
	return x


# A type named 'ensures'
struct ensures:
	int value


int ensures_as_type(int x):
	ensures e
	e.value = x
	return e.value


int words_as_parameters(int requires, int ensures):
	requires = requires + ensures
	return requires


struct clause_names:
	int requires
	int ensures


int clause_fields(clause_names* c):
	return c.requires + c.ensures


int requires_as_local():
	int requires = 4
	requires = requires + 1
	return requires


void test_contextual_words():
	assert_equal(4, guarded(3))
	names_calls = 0
	assert_equal(5, uses_requires_function(3))
	assert_equal(2, names_calls)
	assert_equal(3, uses_requires_spaced(3))
	assert_equal(3, names_calls)
	assert_equal(6, ensures_as_type(6))
	assert_equal(9, words_as_parameters(4, 5))
	clause_names c
	c.requires = 2
	c.ensures = 3
	assert_equal(5, clause_fields(&c))
	assert_equal(5, requires_as_local())


void fail_guarded():
	guarded(0)


void test_clause_before_the_name_exists():
	expect_trap(fail_guarded, c"requires failed: x > 0\n  in guarded (")
