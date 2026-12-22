# The human-readable form of a --safe borrow conflict shows both ends
# (rust_gap_plan W0.3): the conflicting use is the primary location, and
# the borrow it conflicts with follows the source context as a
# '= note: file:line:column: message' line. That is the entry the --json
# record already carried in its "related" array; before this the plain
# output named only the use, and the borrow had to be found by reading
# upwards.
# wfixture: --safe
# expect_fail
# expect_stderr: error: safe: conflicting access while a borrow is live
# expect_stderr: related_note_borrow_fixture.w:22:19
# expect_stderr: 22 | 	int seen = *value
# expect_stderr:    = note:
# expect_stderr: related_note_borrow_fixture.w:21:14: ownership or borrow originates here
import lib.lib


int main():
	own int* value = new int
	*value = 1
	refmut int* writer = value
	int seen = *value
	*writer = 2
	return seen
# wbuild: fixture_group=error_caret_test
