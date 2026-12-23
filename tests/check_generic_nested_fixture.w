# A generic that is called only from another generic's body, and whose
# body is only meaningful for the record it is really instantiated with
# (pair.first on an int is an error). The call is requested when the
# outer body compiles, at the end of the program, so 'w check' must
# compile the bodies the file instantiated before it picks the
# definitions nothing uses for a synthetic [int] instantiation
# (link_impl in compiler/compiler.w): the check stays clean. Asserted by
# check_generic_test (tests/check_generic_error_fixture.w.wbuild).
struct check_generic_pair:
	int first
	int second


int check_generic_first[S](S pair):
	return pair.first


int check_generic_sum[S](S pair):
	return check_generic_first(pair) + pair.second


int check_generic_nested_consumer():
	check_generic_pair* pair = new check_generic_pair
	return check_generic_sum(pair)
