# A program (a root that defines main) whose called prototype has no
# body: compilation rejects it. 'w check' stays lenient (a standalone
# check cannot see bodies other modules of the program supply).
# Run by diagnostics_suite.w's translator_diagnostic_test.
int proto_missing(int a);


int main():
	return proto_missing(1)
