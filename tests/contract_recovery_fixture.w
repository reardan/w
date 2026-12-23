# 'check --all-errors' rolls a failed statement back and carries on
# (compiler/analysis_state.w). A function with clauses that fails in its
# body, and one whose 'ensures' itself fails at an exit, must leave the
# clause registry as they found it: the functions after them report
# their own errors and nothing else (contract_trap_test runs the check).
int first(int n):
	requires n >= 0
	ensures result > n
	missing_one()
	return n + 1


int second(int n):
	requires n >= 0
	ensures result > missing_two
	return n + 1


int third(int n):
	requires n >= 0
	ensures result == n
	return n


int fourth(int n):
	requires missing_three > 0
	return n


int main(int argc, int argv):
	return first(1) + second(1) + third(1) + fourth(1)
