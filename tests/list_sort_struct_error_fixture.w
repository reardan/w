# list.sort() orders struct elements with their type's operator<
# (docs/projects/operator_overloading.md, rust_gap_plan B5). A struct
# with no operator< has no order: the error names the definition to
# write and the comparator-taking sort_by.
# expect_fail
# expect_stderr: error: list sort on struct elements needs 'bool operator<(lss_pt a, lss_pt b)'; define it, or pass a comparator to sort_by
import lib.lib


struct lss_pt:
	int x


int main():
	list[lss_pt] points = new list[lss_pt]
	points.push(lss_pt(1))
	points.sort()
	return 0
# wbuild: fixture_group=list_sorted_error_test
