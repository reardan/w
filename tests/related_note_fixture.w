# Related locations in human-readable diagnostics (rust_gap_plan W0.3):
# every entry of a --json record's "related" array is also printed by
# the plain printer, as one '= note: file:line:column: message' line
# under the source context and above any '= help' line. Pinned here for
# the declaration an argument mismatch and a return mismatch were
# checked against and for the name a "Cannot find symbol" suggests. The
# arity error between them has no related entry and prints no note
# line; the needles are checked in order, so each note is pinned to its
# own diagnostic.
# expect_fail
# expect_stderr: warning: function 'note_scale' argument 1 type mismatch: expected 'int', got 'char*'
# expect_stderr:    = note:
# expect_stderr: related_note_fixture.w:24:5: function 'note_scale' is declared here
# expect_stderr: error: function 'note_scale' expects 1 arguments, got 2
# expect_stderr: warning: return type mismatch: expected 'int', got 'char*'
# expect_stderr: related_note_fixture.w:27:5: function 'note_text' is declared here
# expect_stderr: error: Cannot find symbol: 'totl'
# expect_stderr:    = note:
# expect_stderr: related_note_fixture.w:34:2: 'total' is declared here
# expect_stderr:    = help: did you mean 'total'?
import lib.lib


int note_scale(int n): return n * 2


int note_text(char* s):
	note_scale(s)
	note_scale(1, 2)
	return s


int main():
	total := note_text(c"x")
	return totl
# wbuild: fixture_group=error_caret_test
