# The sorted() twin of list_sort_struct_error_fixture.w, through the
# --streaming front end.
# wfixture: --streaming
# expect_fail
# expect_stderr: error: list sorted on struct elements needs 'bool operator<(lsd_pt a, lsd_pt b)'; define it, or pass a comparator to sorted_by
import lib.lib


struct lsd_pt:
	int x


int main():
	list[lsd_pt] points = new list[lsd_pt]
	points.push(lsd_pt(1))
	list[lsd_pt] ordered = points.sorted()
	return ordered.length
# wbuild: fixture_group=list_sorted_error_test
