# A program (a root that defines main) whose called prototype has no
# body: compilation rejects it, and 'w check' now reports the same
# error instead of passing (compiler/compiler.w, check_root_is_program).
# Run by diagnostics_suite.w's translator_diagnostic_test.
int proto_missing(int a);


int main():
	return proto_missing(1)
