# A type argument must provide the bound's operator: reported at the
# use, with notes at the requirement and at the bound, and the generic's
# body is not compiled for the type (no error from inside it).
# expect_fail
# expect_stderr: type 'point' does not satisfy 'ordered': no 'bool operator<(point a, point b)'
# expect_stderr: bounded_generic_operator_error_fixture.w:25:25
# expect_stderr: bounded_generic_operator_error_fixture.w:11:2: 'ordered' requires 'bool operator<(T a, T b)'
# expect_stderr: bounded_generic_operator_error_fixture.w:14:14: required by 'T: ordered' of generic 'largest'
# reject_stderr: on struct values needs
interface ordered[T]:
	bool operator<(T a, T b)


T largest[T: ordered](T a, T b):
	if (a < b): return b
	return a


struct point:
	int x


int main():
	point p
	point q = largest[point](p, p)
	return q.x
# wbuild: fixture_group=interface_error_test
