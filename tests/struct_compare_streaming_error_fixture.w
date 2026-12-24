# An ordered comparison with a struct value operand is an error
# (rust_gap_plan W0.5). A struct value is used by its address, so
# 'a > b' ordered where the two structs happened to live and compiled
# without a word; '==' and '!=' were already rejected (#532). Pinned
# here: each of the four operators at its own operator token, a struct
# against a scalar, a struct returned by a call, a union, and the same
# comparison inside a generic body, which is reported at the definition
# with a note that names the instantiation and where it was requested.
# Pointers to structs are not struct values: the comparisons in
# by_address stay legal, and the reject needles are their lines. The
# --streaming twin of struct_compare_error_fixture.w.
# wfixture: --streaming
# expect_fail
# expect_stderr: error: '>' on struct values needs 'bool operator<(compare_point a, compare_point b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
# expect_stderr: error: '<=' on struct values needs 'bool operator<(compare_point a, compare_point b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
# expect_stderr: error: '<' on struct values needs 'bool operator<(compare_point a, compare_point b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
# expect_stderr: error: '>=' on struct values needs 'bool operator<(compare_point a, compare_point b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
# expect_stderr: error: '<' on struct values needs 'bool operator<(compare_point a, int b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
# expect_stderr: error: '<' on struct values needs 'bool operator<(compare_word a, compare_word b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
# expect_stderr: struct_compare_streaming_error_fixture.w:76:7
# expect_stderr:    | 	     ^
# expect_stderr: struct_compare_streaming_error_fixture.w:77:7
# expect_stderr:    | 	     ^^
# expect_stderr: struct_compare_streaming_error_fixture.w:78:9
# expect_stderr: struct_compare_streaming_error_fixture.w:78:20
# expect_stderr: struct_compare_streaming_error_fixture.w:79:7
# expect_stderr: struct_compare_streaming_error_fixture.w:80:21
# expect_stderr: struct_compare_streaming_error_fixture.w:81:7
# expect_stderr: error: '>' on struct values needs 'bool operator<(compare_point a, compare_point b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
# expect_stderr: struct_compare_streaming_error_fixture.w:58:7
# expect_stderr:    = note:
# expect_stderr: struct_compare_streaming_error_fixture.w:83:49: in instantiation 'compare_largest[compare_point]', first requested here
# expect_stderr: error: '<' on struct values needs 'bool operator<(compare_point a, compare_point b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses
# expect_stderr: struct_compare_streaming_error_fixture.w:89:7
# expect_stderr: struct_compare_streaming_error_fixture.w:94:46: in instantiation 'compare_first_less[compare_point, int]', first requested here
# reject_stderr: struct_compare_streaming_error_fixture.w:63:
# reject_stderr: struct_compare_streaming_error_fixture.w:64:
# reject_stderr: struct_compare_streaming_error_fixture.w:65:
# reject_stderr: struct_compare_streaming_error_fixture.w:82:
# reject_stderr: in instantiation 'compare_largest[int]'
import lib.lib


struct compare_point:
	int x
	int y


union compare_word:
	int i
	char* p


compare_point compare_make(int x): return compare_point(x, x)


T compare_largest[T](T a, T b):
	if a > b: return a
	return b


int by_address(compare_point* a, compare_point* b):
	if a < b: return 1
	if a >= b: return 2
	return a == b


int main():
	compare_point a = compare_point(1, 2)
	compare_point b = compare_point(3, 4)
	compare_word w
	compare_word v
	w.i = 1
	v.i = 2
	int r = compare_largest[int](1, 2)
	if a > b: r = 1
	if a <= b: r = 2
	if ((a < b) || (a >= b)): r = 3
	if a < 3: r = 4
	if compare_make(1) > a: r = 5
	if w < v: r = 6
	if &a < &b: r = 7
	compare_point c = compare_largest[compare_point](a, b)
	return c.x + r + by_address(&a, &b)


# Two type parameters: the note spells every type argument.
int compare_first_less[A, B](A a, B b):
	if a < a: return 1
	return 0


int compare_mixed(compare_point p):
	return compare_first_less[compare_point, int](p, 1)
# wbuild: fixture_group=type_system_error_test
